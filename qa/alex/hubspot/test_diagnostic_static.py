import re, unittest
from pathlib import Path
P=Path(__file__).parent
class SourceTests(unittest.TestCase):
    def setUp(self): self.s=(P/"hubspot-pipeline-broker-diagnostic-candidate.ps1").read_text()
    def test_fixed_op(self):
        self.assertEqual(self.s.count("https://api.hubapi.com/crm/v3/pipelines/deals"),1)
        self.assertEqual(self.s.count("$http.SendAsync("),1)
        self.assertEqual(self.s.count("HttpMethod]::Get"),1)
        for x in ("HttpMethod]::Post","HttpMethod]::Put","HttpMethod]::Delete","Resolve-OAuthBearer","Set-BKClientCredentialValue","Remove-BKClientCredential","Invoke-RestMethod","Exception.Message"):
            self.assertNotIn(x,self.s)
    def test_attempt_before_send(self):
        self.assertLess(self.s.index("$attempted=1"),self.s.index("$http.SendAsync("))
    def test_metadata_no_decrypt(self):
        m=self.s.index("if ($MetadataOnly) {")
        end=self.s.index(". '/data/app/core/connectors/Client-Credential-Store.ps1'")
        self.assertLess(m,end)
        self.assertIn("exit 0",self.s[m:end])
        self.assertNotIn("Get-BKClientCredentialValue",self.s[m:end])
        self.assertNotIn("SendAsync",self.s[m:end])
    def test_redacted_failure(self):
        self.assertIn("status='REFUSED';phase=$phase;attempted=$attempted;code=$code;httpBucket=$statusBucket",self.s)
        self.assertNotIn("$_",self.s)
        self.assertIn("AllowAutoRedirect = $false",self.s)
        self.assertIn("UseProxy = $false",self.s)
    def test_token_alphabet(self):
        # Bearer b64token supports + and / and padded =, but no whitespace.
        regex=r"[A-Za-z0-9._~+/-]+={0,32}"
        for x in ["abc123","ABC+/==","t-._~"]: self.assertTrue(re.fullmatch(regex,x))
        for x in ["abc\\n","ab c","x:y","=ab","x\\r\\nINJECT"]: self.assertFalse(re.fullmatch(regex,x))
if __name__=="__main__": unittest.main(verbosity=2)
