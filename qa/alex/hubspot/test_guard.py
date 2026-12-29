import unittest
from alex_route import check_route, check_summary
class Guard(unittest.TestCase):
  def test_accept(self):
    self.assertEqual(len(check_route('{"tool":"hubspot_pipeline_health","arguments":{}}')),64)
  def test_reject_routes(self):
    for raw in ['{"tool":"hubspot_pipeline_health","arguments":{"limit":100}}','{"tool":"CREATE_TASK","arguments":{}}','{"tool":"hubspot_pipeline_health","tool":"hubspot_pipeline_health","arguments":{}}','{"tool":"hubspot_pipeline_health","arguments":{}}\n{}','ready','{"tool":"hubspot_pipeline_health","arguments":{ "url":"https://example.com"}}','{"tool":"hubspot_pipeline_health","arguments":{},"text":"x"}']:
      with self.subTest(raw=raw), self.assertRaises(ValueError): check_route(raw)
  def test_proof(self):
    self.assertEqual(check_summary({"status":"SUCCESS","httpRequests":1,"pipelines":2,"stages":7})["stages"],7)
  def test_reject_proof(self):
    good={"status":"SUCCESS","httpRequests":1,"pipelines":2,"stages":7}
    for delta in [{"httpRequests":2},{"httpRequests":True},{"status":"MOCK"},{"pipelines":0},{"stages":-1},{"token":"secret"},{"pipelines":True},{"stages":10001}]:
      with self.subTest(delta=delta), self.assertRaises(ValueError): check_summary(good|delta)
if __name__=="__main__": unittest.main(verbosity=2)
