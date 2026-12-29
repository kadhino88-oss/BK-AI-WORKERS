import unittest,tempfile,pathlib,hashlib,json
from unittest.mock import Mock
from seoya_route import check_route
from seoya_local_decision import validate_response
from seoya_broker import perform,parse_html,validate_receipt,MAX_BODY,NoRedirect
r=check_route('{"tool":"public_page_metadata","arguments":{}}')
class Guards(unittest.TestCase):
    def test_routes(self):
        for x in ('{"tool":"public_page_metadata","arguments":{"url":"https://evil.invalid"}}','{"tool":"public_page_metadata","tool":"public_page_metadata","arguments":{}}','{"tool":"web_fetch","arguments":{}}','done'):
            with self.assertRaises(ValueError):check_route(x)
    def test_model(self):
        x={'model':'qwen2.5:0.5b','choices':[{'finish_reason':'stop','message':{'content':'{"tool":"public_page_metadata","arguments":{}}'}}],'usage':{'prompt_tokens':50,'completion_tokens':12}}
        self.assertEqual(validate_response(x)['routeHash'],r)
        x['choices'][0]['message']['tool_calls']=[{}]
        with self.assertRaises(ValueError):validate_response(x)
    def test_parse(self):
        raw=b'<html><head><title>Example</title><meta name="description" content="text"><link rel="canonical" href="https://www.bk-entreprise.com/"></head><h1>A <b>heading</b></h1><script><h1>bad</h1></script></html>'
        self.assertEqual(parse_html(raw)['h1'],['A heading'])
        self.assertEqual(parse_html(raw)['title'],['Example'])
        with self.assertRaises(ValueError):parse_html(b'X'*(MAX_BODY+1))
    def test_denied_redirect(self): self.assertIsNone(NoRedirect().redirect_request(None,None,302,None,{},'https://evil.invalid'))
    def test_resume(self):
        with tempfile.TemporaryDirectory() as d:
            f=Mock(return_value=(b'<h1>Example</h1>','utf-8'))
            x=perform(d,r,f); y=perform(d,r,f);self.assertEqual(x,y);f.assert_called_once()
            self.assertEqual(x['bodySha256'],hashlib.sha256(b'<h1>Example</h1>').hexdigest())
            with self.assertRaises(ValueError):perform(d,'a'*64,f)
    def test_uncertain(self):
        with tempfile.TemporaryDirectory() as d:
            f=Mock(side_effect=ValueError('timeout'))
            with self.assertRaises(ValueError):perform(d,r,f)
            with self.assertRaises(FileExistsError):perform(d,r,f)
            f.assert_called_once()
    def test_stop(self):
        with tempfile.TemporaryDirectory() as d:
            pathlib.Path(d,'STOP').touch();f=Mock()
            with self.assertRaises(ValueError):perform(d,r,f)
            f.assert_not_called()
    def test_invalid_route(self):
        with tempfile.TemporaryDirectory() as d:
            f=Mock()
            with self.assertRaises(ValueError):perform(d,'no',f)
            f.assert_not_called()
if __name__=='__main__':unittest.main()
