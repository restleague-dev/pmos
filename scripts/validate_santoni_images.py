#!/usr/bin/env python3
"""Discover and validate the exported Santoni boot and root filesystem images."""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Sequence


class ImageValidationError(Exception):
    """Raised when an export does not meet the expected image contract."""


def discover_images(artifact_dir: Path) -> tuple[Path, Path]:
    if not artifact_dir.is_dir():
        raise ImageValidationError(f"artifact directory does not exist: {artifact_dir}")

    files = sorted(path for path in artifact_dir.rglob("*") if path.is_file())
    boot_candidates = [
        path
        for path in files
        if "boot" in path.name.lower() and path.suffix.lower() == ".img"
    ]
    root_candidates = [
        path
        for path in files
        if "root" in path.name.lower() and path.suffix.lower() == ".img"
    ]
    if not root_candidates:
        root_candidates = [
            path
            for path in files
            if path.suffix.lower() == ".img"
            and "boot" not in path.name.lower()
            and "lk2nd" not in path.name.lower()
        ]

    if len(boot_candidates) != 1:
        raise ImageValidationError(
            f"expected exactly one boot image; found {len(boot_candidates)}"
        )
    if len(root_candidates) != 1:
        raise ImageValidationError(
            f"expected exactly one root filesystem image; found {len(root_candidates)}"
        )
    if boot_candidates[0] == root_candidates[0]:
        raise ImageValidationError("boot and root filesystem images resolve to the same file")
    for path in (boot_candidates[0], root_candidates[0]):
        if path.stat().st_size == 0:
            raise ImageValidationError(f"exported image is empty: {path.name}")
    return boot_candidates[0], root_candidates[0]


def _file_type(path: Path) -> str:
    result = subprocess.run(
        ["file", "-b", str(path)],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def _debugfs_stat(image: Path, internal_path: str, log_path: Path) -> str:
    result = subprocess.run(
        ["debugfs", "-R", f"stat {internal_path}", str(image)],
        check=False,
        capture_output=True,
        text=True,
    )
    output = result.stdout + result.stderr
    log_path.write_text(output)
    if not re.search(r"^Inode: [1-9][0-9]*", output, re.MULTILINE):
        raise ImageValidationError(
            f"boot filesystem is missing {internal_path}"
        )
    return output


def _rootfs_architecture(image: Path, log_path: Path) -> str:
    result = subprocess.run(
        ["debugfs", "-R", "cat /etc/apk/arch", str(image)],
        check=False,
        capture_output=True,
        text=True,
    )
    output = result.stdout.strip()
    log_path.write_text(result.stdout + result.stderr)
    if output != "aarch64":
        raise ImageValidationError(
            f"root filesystem architecture is not aarch64 (found {output or 'nothing'})"
        )
    return output


def _installed_packages(image: Path, log_path: Path) -> dict[str, str]:
    with tempfile.TemporaryDirectory(prefix="santoni-apkdb-") as temp_dir:
        destination = Path(temp_dir) / "installed"
        result = subprocess.run(
            [
                "debugfs",
                "-R",
                f"dump /lib/apk/db/installed {destination}",
                str(image),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        if (
            result.returncode != 0
            or not destination.is_file()
            or destination.stat().st_size == 0
        ):
            raise ImageValidationError(
                "root filesystem is missing /lib/apk/db/installed"
            )
        database = destination.read_text(errors="replace")

    packages = {}
    inventory = []
    for record in database.split("\n\n"):
        name_match = re.search(r"^P:(.+)$", record, re.MULTILINE)
        version_match = re.search(r"^V:(.+)$", record, re.MULTILINE)
        if not name_match or not version_match:
            continue
        name = name_match.group(1).strip()
        version = version_match.group(1).strip()
        packages[name] = version
        inventory.append(f"{name} {version}")

    required = {
        "device-qcom-msm89x7",
        "linux-postmarketos-qcom-msm89x7",
    }
    missing = sorted(required - packages.keys())
    if missing:
        raise ImageValidationError(
            f"root filesystem package database is missing {', '.join(missing)}"
        )
    log_path.write_text("\n".join(sorted(inventory)) + "\n")
    return packages


def validate_images(
    artifact_dir: Path,
    *,
    expected_dtb: str,
    evidence_path: Path,
    logs_dir: Path,
) -> dict[str, str]:
    boot, rootfs = discover_images(artifact_dir)
    boot_format = _file_type(boot)
    rootfs_format = _file_type(rootfs)
    if not re.search(r"ext2 filesystem", boot_format, re.IGNORECASE):
        raise ImageValidationError(
            f"boot image is not ext2 (identified as {boot_format})"
        )
    if not re.search(r"ext4 filesystem", rootfs_format, re.IGNORECASE):
        raise ImageValidationError(
            f"root filesystem image is not ext4 (identified as {rootfs_format})"
        )

    logs_dir.mkdir(parents=True, exist_ok=True)
    internal_paths = (
        "/lk2nd.img",
        "/extlinux/extlinux.conf",
        f"/dtbs/{expected_dtb}",
    )
    for name, internal_path in zip(
        ("boot-lk2nd-stat.txt", "boot-extlinux-stat.txt", "boot-santoni-dtb-stat.txt"),
        internal_paths,
    ):
        _debugfs_stat(boot, internal_path, logs_dir / name)
    architecture = _rootfs_architecture(
        rootfs, logs_dir / "rootfs-apk-architecture.txt"
    )
    packages = _installed_packages(
        rootfs, logs_dir / "rootfs-installed-packages.txt"
    )

    boot_relative = boot.relative_to(artifact_dir).as_posix()
    root_relative = rootfs.relative_to(artifact_dir).as_posix()
    evidence = [
        "File and boot-filesystem-content checks only; these do not demonstrate device bootability.",
        f"boot_partition_image: {boot_relative}",
        f"boot_partition_format: {boot_format}",
        f"root_filesystem_image: {root_relative}",
        f"root_filesystem_format: {rootfs_format}",
        f"root_filesystem_architecture: {architecture}",
        f"device_package_version: {packages['device-qcom-msm89x7']}",
        f"kernel_package_version: {packages['linux-postmarketos-qcom-msm89x7']}",
        f"expected_dtb: /dtbs/{expected_dtb}",
        "required boot filesystem entries: /lk2nd.img, /extlinux/extlinux.conf, "
        f"/dtbs/{expected_dtb}",
        "all_exported_files:",
    ]
    evidence.extend(
        f"{path.relative_to(artifact_dir).as_posix()} {path.stat().st_size} bytes"
        for path in sorted(artifact_dir.rglob("*"))
        if path.is_file()
    )
    evidence_path.parent.mkdir(parents=True, exist_ok=True)
    evidence_path.write_text("\n".join(evidence) + "\n")

    return {
        "boot_image": boot_relative,
        "boot_format": boot_format,
        "rootfs_image": root_relative,
        "rootfs_format": rootfs_format,
        "rootfs_architecture": architecture,
        "device_package_version": packages["device-qcom-msm89x7"],
        "kernel_package_version": packages["linux-postmarketos-qcom-msm89x7"],
        "lk2nd_image": f"{boot_relative}:/lk2nd.img",
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifacts", type=Path, required=True)
    parser.add_argument("--dtb", required=True, help="DTB path relative to /dtbs/")
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--logs", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        metadata = validate_images(
            args.artifacts,
            expected_dtb=args.dtb,
            evidence_path=args.evidence,
            logs_dir=args.logs,
        )
    except (ImageValidationError, OSError, subprocess.SubprocessError) as exc:
        print(f"ERROR: image validation failed: {exc}", file=sys.stderr)
        return 1
    json.dump(metadata, sys.stdout, sort_keys=True)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
