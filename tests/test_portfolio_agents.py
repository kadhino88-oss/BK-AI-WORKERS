import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("portfolio", Path(__file__).resolve().parents[1] / "deploy/portfolio_agent.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class PortfolioTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.projects = [{"id": "one", "name": "One", "enabled": True},
                         {"id": "two", "name": "Two", "enabled": True}]
        self.cfg = {"mode": "observe", "interval_seconds": 3600, "max_per_agent_day": 2, "projects": self.projects}
        self.db = m.db_open(self.root / "db.sqlite")
        self.addCleanup(self.db.close)

    def save(self):
        (self.root / "config.json").write_text(json.dumps(self.cfg))

    def test_observe_no_key_needed(self):
        self.save()
        cfg, projects = m.config_read(self.root)
        self.assertEqual(cfg["mode"], "observe")
        self.assertEqual(len(projects), 2)

    def test_live_requires_approval(self):
        self.cfg["mode"] = "live"
        self.save()
        with self.assertRaisesRegex(ValueError, "live_not_approved"):
            m.config_read(self.root)

    def test_duplicate_credentials_rejected(self):
        self.cfg.update(mode="live", budget_and_permissions_verified=True)
        (self.root / "keys").mkdir()
        for p in self.projects:
            p["isolated_account_verified"] = True
            (self.root / "keys" / (p["id"] + ".key")).write_text("a" * 32)
        self.save()
        with self.assertRaisesRegex(ValueError, "reused_project_key"):
            m.config_read(self.root)

    def test_unsafe_id_rejected(self):
        self.projects[0]["id"] = "../other"
        self.save()
        with self.assertRaisesRegex(ValueError, "invalid_project_id"):
            m.config_read(self.root)

    def test_rotation_interval_and_cap(self):
        self.assertEqual(m.next_project(self.db, self.projects, 100000, 3600, 2)["id"], "one")
        job = m.claim(self.db, "one", 100000)
        m.finish(self.db, job, "SUCCESS", "TASK-1", "report")
        self.assertIsNone(m.next_project(self.db, self.projects, 100001, 3600, 2))
        self.assertEqual(m.next_project(self.db, self.projects, 104000, 3600, 2)["id"], "two")
        m.claim(self.db, "two", 104000)
        self.assertIsNone(m.next_project(self.db, self.projects, 108000, 3600, 2))

    def test_crash_marks_unknown(self):
        m.claim(self.db, "one", 100000)
        second = m.db_open(self.root / "db.sqlite")
        self.addCleanup(second.close)
        self.assertEqual(second.execute("SELECT status FROM missions").fetchone()[0], "unknown_after_restart")

    def test_roles_and_project_scope(self):
        self.assertEqual(len(m.ROLES), 6)
        for role in m.ROLES:
            req = m.objective(role, self.projects[0])
            self.assertIn("projet unique One", req)
            self.assertIn("lecture seule", req)

    def test_uncertain_network_outcome(self):
        with patch("urllib.request.build_opener") as mock:
            mock.return_value.open.side_effect = TimeoutError()
            self.assertEqual(m.submit("alex", self.projects[0], "testkey")[0], "unknown_request_outcome")
            self.assertEqual(mock.return_value.open.call_count, 1)

    def test_heartbeat_atomic(self):
        p = self.root / "heartbeat.json"
        m.atomic_json(p, {"state": "idle"})
        self.assertEqual(json.loads(p.read_text()), {"state": "idle"})


if __name__ == "__main__":
    unittest.main()
