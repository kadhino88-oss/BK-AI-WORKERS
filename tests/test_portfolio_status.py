import datetime as dt
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "dashboard"))
import portfolio_status as s


class StatusTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def beat(self, role, state, age=0):
        (self.root / role).mkdir(exist_ok=True)
        at = dt.datetime.now(dt.timezone.utc) - dt.timedelta(seconds=age)
        (self.root / role / "heartbeat.json").write_text(json.dumps({"state": state, "heartbeat": at.isoformat()}))

    def agents(self):
        return {a["id"]: a for a in s.read_status(self.root)["agents"]}

    def test_not_installed(self):
        out = s.read_status(self.root / "absent")
        self.assertFalse(out["installed"])
        self.assertEqual([a["state"] for a in out["agents"]], ["not_started"] * 6)

    def test_fresh_stale_and_stopped(self):
        self.beat("alex", "observe")
        self.beat("lucas", "idle", 300)
        self.beat("maya", "stopped", 300)
        a = self.agents()
        self.assertEqual([a[x]["state"] for x in ("alex", "lucas", "maya")], ["observe", "offline", "stopped"])

    def test_missions_never_expose_report(self):
        self.beat("alex", "idle")
        db = sqlite3.connect(self.root / "alex" / "missions.sqlite3")
        db.execute("CREATE TABLE missions (id INTEGER PRIMARY KEY, project TEXT, created REAL, status TEXT, task_id TEXT, report TEXT)")
        db.execute("INSERT INTO missions(project,created,status,report) VALUES('noah',?,'SUCCESS','SECRET')", (time.time(),))
        db.commit()
        db.close()
        a = self.agents()["alex"]
        self.assertEqual((a["missions24h"], a["lastMission"]["status"]), (1, "SUCCESS"))
        self.assertNotIn("SECRET", json.dumps(a))

    def test_unreadable_history_is_not_zero(self):
        self.beat("alex", "idle")
        (self.root / "alex" / "missions.sqlite3").write_text("pas une base")
        self.assertIsNone(self.agents()["alex"]["missions24h"])


if __name__ == "__main__":
    unittest.main()
