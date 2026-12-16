import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))

import validate_santoni_images


class ImageDiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.artifacts = Path(self.temp_dir.name) / "artifacts"
        self.artifacts.mkdir()

    def tearDown(self):
        self.temp_dir.cleanup()

    def add_image(self, name, contents=b"image"):
        path = self.artifacts / name
        path.write_bytes(contents)
        return path

    def test_discovers_named_boot_and_root_images(self):
        boot = self.add_image("santoni-boot.img")
        root = self.add_image("santoni-rootfs.img")
        self.assertEqual(validate_santoni_images.discover_images(self.artifacts), (boot, root))

    def test_discovers_root_fallback_without_selecting_lk2nd(self):
        boot = self.add_image("boot.img")
        root = self.add_image("santoni.img")
        self.add_image("lk2nd.img")
        self.assertEqual(validate_santoni_images.discover_images(self.artifacts), (boot, root))

    def test_rejects_ambiguous_boot_images(self):
        self.add_image("boot-a.img")
        self.add_image("boot-b.img")
        self.add_image("rootfs.img")
        with self.assertRaisesRegex(
            validate_santoni_images.ImageValidationError, "exactly one boot image"
        ):
            validate_santoni_images.discover_images(self.artifacts)

    def test_rejects_empty_images(self):
        self.add_image("boot.img", b"")
        self.add_image("rootfs.img")
        with self.assertRaisesRegex(
            validate_santoni_images.ImageValidationError, "empty"
        ):
            validate_santoni_images.discover_images(self.artifacts)

    @patch("validate_santoni_images.subprocess.run")
    def test_validates_filesystem_formats_and_required_boot_entries(self, run):
        boot = self.add_image("boot.img")
        root = self.add_image("rootfs.img")

        def fake_run(command, **_kwargs):
            if command[:2] == ["file", "-b"]:
                kind = (
                    "ext2 filesystem"
                    if Path(command[2]) == boot
                    else "ext4 filesystem"
                )
                return subprocess.CompletedProcess(command, 0, kind, "")
            if command[2] == "cat /etc/apk/arch":
                return subprocess.CompletedProcess(command, 0, "aarch64\n", "")
            if command[2].startswith("dump /lib/apk/db/installed "):
                destination = Path(command[2].rsplit(" ", 1)[1])
                destination.write_text(
                    "P:device-qcom-msm89x7\nV:1-r0\n\n"
                    "P:linux-postmarketos-qcom-msm89x7\nV:7.1.3-r1\n"
                )
                return subprocess.CompletedProcess(command, 0, "", "")
            return subprocess.CompletedProcess(
                command, 0, "Inode: 17 Type: regular", ""
            )

        run.side_effect = fake_run
        evidence = self.artifacts.parent / "image-evidence.txt"
        logs = self.artifacts.parent / "logs"
        result = validate_santoni_images.validate_images(
            self.artifacts,
            expected_dtb="qcom/msm8940-xiaomi-santoni.dtb",
            evidence_path=evidence,
            logs_dir=logs,
        )
        self.assertEqual(result["boot_image"], "boot.img")
        self.assertEqual(result["rootfs_image"], "rootfs.img")
        self.assertEqual(result["rootfs_architecture"], "aarch64")
        self.assertEqual(result["device_package_version"], "1-r0")
        self.assertEqual(result["kernel_package_version"], "7.1.3-r1")
        self.assertIn("/dtbs/qcom/msm8940-xiaomi-santoni.dtb", evidence.read_text())
        self.assertEqual(run.call_count, 7)

    @patch("validate_santoni_images.subprocess.run")
    def test_rejects_missing_required_boot_files(self, run):
        boot = self.add_image("boot.img")
        self.add_image("rootfs.img")

        def fake_run(command, **_kwargs):
            if command[:2] == ["file", "-b"]:
                kind = (
                    "ext2 filesystem"
                    if Path(command[2]) == boot
                    else "ext4 filesystem"
                )
                return subprocess.CompletedProcess(command, 0, kind, "")
            if command[2] == "cat /etc/apk/arch":
                return subprocess.CompletedProcess(command, 0, "aarch64\n", "")
            if command[2].startswith("dump /lib/apk/db/installed "):
                destination = Path(command[2].rsplit(" ", 1)[1])
                destination.write_text("P:unrelated\nV:1-r0\n")
                return subprocess.CompletedProcess(command, 0, "", "")
            return subprocess.CompletedProcess(command, 0, "File not found", "")

        run.side_effect = fake_run
        with self.assertRaisesRegex(
            validate_santoni_images.ImageValidationError,
            "missing /lk2nd.img",
        ):
            validate_santoni_images.validate_images(
                self.artifacts,
                expected_dtb="qcom/msm8940-xiaomi-santoni.dtb",
                evidence_path=self.artifacts.parent / "image-evidence.txt",
                logs_dir=self.artifacts.parent / "logs",
            )


if __name__ == "__main__":
    unittest.main()
