import datetime as dt
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "deploy"))
import brave_bridge as b


class BridgeTests(unittest.TestCase):
    def test_converts_and_drops_invalid_links(self):
        out = b.convert({"web": {"results": [{"url": "https://exemple.ch/a", "title": "A", "description": "d"},
                                             {"url": "http:///go/v1/x", "title": "casse"}, "x"]}})
        self.assertEqual(out, [{"url": "https://exemple.ch/a", "title": "A", "content": "d", "engine": "brave"}])
        self.assertEqual(b.convert({}), [])

    def test_daily_limit(self):
        b.USED.update(day=None, count=0)
        day = dt.date(2026, 1, 1)
        self.assertEqual([b.allow(2, day) for _ in range(3)], [True, True, False])
        self.assertTrue(b.allow(2, day + dt.timedelta(days=1)))


if __name__ == "__main__":
    unittest.main()
