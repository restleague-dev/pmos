import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "scripts"))

import validate_deviceinfo


class DeviceInfoValidationTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.path = Path(self.temp_dir.name) / "deviceinfo"

    def tearDown(self):
        self.temp_dir.cleanup()

    def write_deviceinfo(self, dtb):
        self.path.write_text(
            "deviceinfo_codename=qcom-msm89x7\n"
            "deviceinfo_arch=aarch64\n"
            "deviceinfo_flash_method=fastboot\n"
            "deviceinfo_boot_filesystem=ext2\n"
            "deviceinfo_generate_extlinux_config=true\n"
            f"deviceinfo_dtb='{dtb}'\n"
        )

    def test_accepts_msm8940_wildcard_covering_santoni(self):
        self.write_deviceinfo("qcom/msm8917-* qcom/msm8937-* qcom/msm8940-* qcom/qm215-*")
        values = validate_deviceinfo.validate_deviceinfo(self.path)
        self.assertEqual(values["deviceinfo_codename"], "qcom-msm89x7")

    def test_accepts_exact_santoni_dtb_without_extension(self):
        self.write_deviceinfo("qcom/msm8940-xiaomi-santoni")
        validate_deviceinfo.validate_deviceinfo(self.path)

    def test_accepts_exact_santoni_dtb_with_extension(self):
        self.write_deviceinfo("qcom/msm8940-xiaomi-santoni.dtb")
        validate_deviceinfo.validate_deviceinfo(self.path)

    def test_rejects_selection_that_does_not_cover_santoni(self):
        self.write_deviceinfo("qcom/msm8917-* qcom/msm8937-*")
        with self.assertRaisesRegex(validate_deviceinfo.DeviceInfoError, "does not include"):
            validate_deviceinfo.validate_deviceinfo(self.path)

    def test_keeps_architecture_and_boot_configuration_strict(self):
        self.write_deviceinfo("qcom/msm8940-*")
        content = self.path.read_text().replace("deviceinfo_arch=aarch64", "deviceinfo_arch=armhf")
        self.path.write_text(content)
        with self.assertRaisesRegex(validate_deviceinfo.DeviceInfoError, "deviceinfo_arch"):
            validate_deviceinfo.validate_deviceinfo(self.path)


if __name__ == "__main__":
    unittest.main()
