"""Regression tests for the existing volume backup job."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "deploy" / "backup.sh"


@unittest.skipIf(os.name == "nt", "Run this POSIX backup test under WSL or Linux")
class BackupScriptTests(unittest.TestCase):
    @staticmethod
    def shell_path(path):
        value = str(path)
        if os.name == "nt":
            drive, tail = os.path.splitdrive(value)
            return f"/mnt/{drive[0].lower()}{tail.replace(os.sep, '/') }"
        return value

    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = Path(self.temp_dir.name)
        self.backup_dir = self.root / "backups"
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        self.docker_log = self.root / "docker.log"
        self.script_copy = self.root / "backup.sh"
        self.script_copy.write_bytes(SCRIPT.read_bytes().replace(b"\r\n", b"\n"))
        docker = fake_bin / "docker"
        docker.write_bytes((
            "#!/bin/sh\n"
            "printf '%s\\n' \"$*\" >> \"$DOCKER_LOG\"\n"
            "if [ \"$1\" = volume ] && [ \"$2\" = inspect ]; then\n"
            "  [ \"$3\" != \"$BK_TEST_MISSING_VOLUME\" ]\n"
            "  exit $?\n"
            "fi\n"
            "if [ \"$1\" = run ]; then\n"
            "  for arg in \"$@\"; do\n"
            "    case \"$arg\" in\n"
            "      *:/backup) target=\"${arg%:/backup}\" ;;\n"
            "      /backup/bk-backup-*.tgz) archive=\"$arg\" ;;\n"
            "    esac\n"
            "  done\n"
            "  : > \"$target/${archive##*/}\"\n"
            "  exit 0\n"
            "fi\n"
            "exit 2\n"
        ).encode("utf-8"))
        docker.chmod(0o755)
        self.env = os.environ.copy()
        path_prefix = self.shell_path(fake_bin)
        shell_path = f"{path_prefix}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
        self.env.update(
            {
                "PATH": shell_path,
                "DOCKER_LOG": self.shell_path(self.docker_log),
                "BK_BACKUP_DIR": self.shell_path(self.backup_dir),
                "BK_BACKUP_KEEP": "14",
                "BK_TEST_MISSING_VOLUME": "",
            }
        )

    def tearDown(self):
        self.temp_dir.cleanup()

    def run_backup(self, *, missing_portfolio=False):
        if missing_portfolio:
            self.env["BK_TEST_MISSING_VOLUME"] = "bk-ai-workers_portfolio_state"
        return subprocess.run(
            ["bash", self.shell_path(self.script_copy)],
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_backs_up_application_and_existing_portfolio_volumes(self):
        result = self.run_backup()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(list(self.backup_dir.glob("bk-backup-????-??-??_????.tgz"))), 1)
        self.assertEqual(len(list(self.backup_dir.glob("bk-backup-portfolio-*.tgz"))), 1)
        calls = self.docker_log.read_text(encoding="utf-8")
        self.assertIn("bk-ai-workers_bkdata:/data:ro", calls)
        self.assertIn("bk-ai-workers_portfolio_state:/data:ro", calls)

    def test_skips_optional_portfolio_volume_when_absent(self):
        result = self.run_backup(missing_portfolio=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(list(self.backup_dir.glob("bk-backup-????-??-??_????.tgz"))), 1)
        self.assertEqual(len(list(self.backup_dir.glob("bk-backup-portfolio-*.tgz"))), 0)
        self.assertIn("Volume des agents absent", result.stdout)


if __name__ == "__main__":
    unittest.main()
