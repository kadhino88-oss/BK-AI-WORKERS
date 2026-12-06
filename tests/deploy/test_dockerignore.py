"""Keep local recovery artifacts out of Docker build contexts."""

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class DockerIgnoreTests(unittest.TestCase):
    def test_vps_backup_artifacts_are_excluded(self):
        patterns = set((ROOT / ".dockerignore").read_text(encoding="utf-8").splitlines())

        self.assertIn("**/*.bak-*", patterns)
        self.assertIn("**/.backup-*", patterns)


if __name__ == "__main__":
    unittest.main()
