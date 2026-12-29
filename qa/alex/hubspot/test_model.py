import unittest
from copy import deepcopy
from alex_local_decision import validate_response
class ModelGuard(unittest.TestCase):
    def setUp(self):
        self.good={"model":"qwen2.5:0.5b","choices":[{"finish_reason":"stop","message":{"content":'{"tool":"hubspot_pipeline_health","arguments":{}}'}}],"usage":{"prompt_tokens":100,"completion_tokens":15}}
    def test_good(self):
        result=validate_response(self.good)
        self.assertEqual(result["modelRequests"],1)
        self.assertEqual(len(result["routeHash"]),64)
    def test_bad(self):
        for key, val in [("model","cloud"),("choices",[]),("usage",{"prompt_tokens":0,"completion_tokens":15})]:
            with self.subTest(key=key),self.assertRaises(ValueError): validate_response(self.good|{key:val})
        for key,val in [("tool_calls",[{"id":"write"}]),("content",'{"tool":"send","arguments":{}}')]:
            obj=deepcopy(self.good);obj["choices"][0]["message"][key]=val
            with self.subTest(key=key),self.assertRaises(ValueError): validate_response(obj)
if __name__=="__main__": unittest.main(verbosity=2)
