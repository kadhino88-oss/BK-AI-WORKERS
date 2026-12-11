"""Run the two-volume backup regression with synthetic archives under Linux."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipIf(os.name == "nt", "Run this POSIX backup test under WSL or Linux")
class BackupScriptTests(unittest.TestCase):
    def test_archive_validation_rotation_and_optional_volume(self):
        with tempfile.TemporaryDirectory() as tmp:
            process = subprocess.run(
                ["bash", str(ROOT / "tests" / "test_backup_archive.sh")],
                env={**os.environ, "TMPDIR": tmp},
                capture_output=True,
                text=True,
                timeout=30,
            )
        self.assertEqual(process.returncode, 0, process.stdout + process.stderr)
        self.assertIn("publication_failure preserves previous archive and publishes nothing", process.stdout)
        self.assertIn("both volumes verified, restore OK, no overwrite", process.stdout)


if __name__ == "__main__":
    unittest.main()
