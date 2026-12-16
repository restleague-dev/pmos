#!/usr/bin/env python3
"""Validate the generic Qualcomm deviceinfo against the Santoni build target."""

from __future__ import annotations

import fnmatch
import re
import shlex
import sys
from pathlib import Path

TARGET_DTB = "qcom/msm8940-xiaomi-santoni"


class DeviceInfoError(Exception):
    """Raised when deviceinfo does not describe the expected build target."""


def read_deviceinfo(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in path.read_text(errors="replace").splitlines():
        match = re.match(r"^\s*(deviceinfo_[A-Za-z0-9_]+)\s*=\s*(.*?)\s*$", line)
        if not match:
            continue
        try:
            parts = shlex.split(match.group(2), comments=True)
        except ValueError as exc:
            raise DeviceInfoError(f"invalid quoting for {match.group(1)}") from exc
        values[match.group(1)] = " ".join(parts)
    return values


def validate_deviceinfo(path: Path) -> dict[str, str]:
    values = read_deviceinfo(path)
    required = {
        "deviceinfo_codename": "qcom-msm89x7",
        "deviceinfo_arch": "aarch64",
        "deviceinfo_flash_method": "fastboot",
        "deviceinfo_boot_filesystem": "ext2",
        "deviceinfo_generate_extlinux_config": "true",
    }
    for key, expected in required.items():
        actual = values.get(key, "")
        if actual != expected:
            raise DeviceInfoError(f"{key} must be {expected!r} (found {actual or 'missing'!r})")

    patterns = values.get("deviceinfo_dtb", "").split()
    candidates = (TARGET_DTB, TARGET_DTB + ".dtb")
    if not patterns or not any(
        fnmatch.fnmatchcase(candidate, pattern)
        for pattern in patterns
        for candidate in candidates
    ):
        raise DeviceInfoError(
            "deviceinfo_dtb selection does not include "
            f"{TARGET_DTB} (or its .dtb filename); found {patterns or 'nothing'}"
        )
    return values


def main(argv: list[str]) -> int:
    if len(argv) != 1:
        print("Usage: validate_deviceinfo.py <deviceinfo>", file=sys.stderr)
        return 2
    try:
        values = validate_deviceinfo(Path(argv[0]))
    except (DeviceInfoError, OSError) as exc:
        print(f"ERROR: generic Qualcomm deviceinfo validation failed: {exc}", file=sys.stderr)
        return 1
    for key, value in sorted(values.items()):
        print(f"{key}={value}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
