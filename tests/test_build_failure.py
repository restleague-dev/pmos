import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).parents[1]


class BuildFailureTests(unittest.TestCase):
    def test_missing_image_password_fails_with_report_and_exit_status(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            output_dir = Path(temp_dir) / "output"
            env = os.environ.copy()
            env.pop("PMOS_IMAGE_PASSWORD", None)
            env["PMOS_OUTPUT_DIR"] = str(output_dir)
            env["RUNNER_TEMP"] = temp_dir
            result = subprocess.run(
                ["bash", "scripts/build-santoni-pmos.sh"],
                cwd=ROOT,
                env=env,
                capture_output=True,
                text=True,
                timeout=10,
            )

            self.assertEqual(result.returncode, 1)
            report = (output_dir / "build-report.md").read_text()
            self.assertIn("Result: **FAILED**", report)
            self.assertIn("Missing repository Actions secret PMOS_IMAGE_PASSWORD", report)
            self.assertNotIn("PMOS_IMAGE_PASSWORD=", report)


if __name__ == "__main__":
    unittest.main()
