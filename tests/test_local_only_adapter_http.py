"""Real PowerShell adapter against loopback fixture, not real inference.
Run only from isolated clean QA checkout. Fails if 11434 already occupied.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
import unittest
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]


class Fixture:
    def __init__(self):
        self.responses = []
        self.requests = []
        self.trap_hits = []
        fixture = self
        class Engine(BaseHTTPRequestHandler):
            def do_POST(self):
                size = int(self.headers.get("Content-Length", "0"))
                if self.path != "/v1/chat/completions" or not 0 < size <= 100000:
                    self.send_error(400)
                    return
                body = json.loads(self.rfile.read(size))
                fixture.requests.append((self.path, bool(self.headers.get("Authorization")), body))
                if not fixture.responses:
                    self.send_error(400)
                    return
                content = fixture.responses.pop(0)
                payload = json.dumps({
                    "id":"fixture", "object":"chat.completion", "model":"qwen2.5:0.5b",
                    "choices":[{"index":0,"message":{"role":"assistant","content":content},"finish_reason":"stop"}],
                    "usage":{"prompt_tokens":12,"completion_tokens":8,"total_tokens":20},
                }).encode()
                self.send_response(200); self.send_header("Content-Type","application/json")
                self.send_header("Content-Length",str(len(payload))); self.end_headers()
                self.wfile.write(payload)
            def log_message(self,*_): pass
        class Trap(BaseHTTPRequestHandler):
            def block(self):
                fixture.trap_hits.append(self.command)
                self.send_error(418)
            do_GET = do_POST = do_CONNECT = block
            def log_message(self,*_): pass
        # Binding must fail if any existing listener owns the exact port.
        self.engine = ThreadingHTTPServer(("127.0.0.1",11434),Engine)
        self.trap = ThreadingHTTPServer(("127.0.0.1",0),Trap)
        self.threads = []
        for server in (self.engine,self.trap):
            t=threading.Thread(target=server.serve_forever,daemon=True)
            t.start();self.threads.append(t)
    def close(self):
        for server in (self.engine,self.trap): server.shutdown();server.server_close()
        for t in self.threads: t.join(2)


class RealAdapterQA(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not shutil.which("pwsh"):
            raise RuntimeError("PowerShell 7 required (no skipping)")
        cls.tmp = tempfile.TemporaryDirectory(prefix="bk-local-pilot-")
        cls.root = Path(cls.tmp.name)
        # Source only. No existing runtime, memory, .env, accounts or root secrets.
        shutil.copytree(ROOT/"core",cls.root/"core",ignore=shutil.ignore_patterns(".env*","*.key","*.pem","__pycache__","runtime-state","secrets"))
        cls.fixture = Fixture()
    @classmethod
    def tearDownClass(cls):
        cls.fixture.close();cls.tmp.cleanup()
    def execute(self, answers, *, objective="Enregistre proof.txt avec TOTAL=42.", endpoint="http://127.0.0.1:11434", model="qwen2.5:0.5b", pilot=False, worker="alex"):
        f=self.fixture
        f.responses=list(answers);f.requests.clear();f.trap_hits.clear()
        task="TASK-"+uuid.uuid4().hex.upper()
        proxy=f"http://127.0.0.1:{f.trap.server_port}"
        env={"PATH":os.environ["PATH"],"HOME":str(self.root),"TMPDIR":str(self.root),
             "LANG":"C.UTF-8","TZ":"UTC","BK_ROOT":str(self.root),
             "BK_PORTFOLIO_LOCAL_ONLY":"1","BK_OLLAMA_MODEL":"qwen2.5:0.5b",
             "BK_SECRET_OLLAMA":"synthetic-token-not-real","BK_SECRET_SEARCH":"synthetic-search-not-real",
             "BK_SEARCH_URL":proxy,"BK_ENGINE_WEBFETCH":"1",
             "HTTP_PROXY":proxy,"HTTPS_PROXY":proxy,"ALL_PROXY":proxy,"NO_PROXY":""}
        proc=subprocess.run(["pwsh","-NoProfile","-File",str(self.root/"core/ai/adapters/OPENAI-COMPAT-ADAPTER.ps1"),
                             "-ClientId","CLI-QA-FICTIVE","-ProjectId","QA","-WorkerId",worker,"-TaskId",task,
                             "-Objective",objective,"-Model",model,"-EngineId","ollama","-EndpointUrl",endpoint]+(["-PilotDeterministic"] if pilot else []),
                            env=env,capture_output=True,text=True,timeout=45)
        result=None
        for line in reversed(proc.stdout.splitlines()):
            try:
                value=json.loads(line)
                if isinstance(value,dict) and "status" in value:
                    result=value;break
            except json.JSONDecodeError: pass
        self.assertIsNotNone(result, (proc.returncode,proc.stdout[-1200:],proc.stderr[-1200:]))
        self.assertEqual(f.trap_hits,[],"external/proxy traffic")
        for path,auth,body in f.requests:
            self.assertEqual(path,"/v1/chat/completions");self.assertFalse(auth)
            self.assertEqual(body["model"],"qwen2.5:0.5b");self.assertEqual(body["max_tokens"],96 if pilot else 192)
            self.assertFalse(body.get("tools"),"pilot uses strict JSON text protocol only")
            self.assertNotIn("synthetic-token-not-real",json.dumps(body))
            self.assertNotIn("synthetic-search-not-real",json.dumps(body))
        if f.requests:
            system=f.requests[0][2]["messages"][0]["content"]
            for name in ("web_fetch","web_search","use_connector","delegate_to_worker"):
                self.assertNotIn(name,system)
        return proc,result,self.root/"runtime"/"task-files"/task,list(f.requests)
    def test_real_file(self):
        content="TOTAL=42\nREF=QA-FICTIVE"
        tool=json.dumps({"tool":"write_text_file","arguments":{"name":"proof.txt","content":content}})
        proc,result,folder,requests=self.execute([tool,"Fichier texte créé."],objective="Enregistre proof.txt : TOTAL=42, REF=QA-FICTIVE.")
        self.assertEqual(proc.returncode,0,result)
        self.assertEqual(result["status"],"SUCCESS")
        self.assertTrue(result["api_call"]); self.assertEqual(len(requests),2)
        self.assertEqual(result["engine"]["provider"],"ollama");self.assertTrue(result["engine"]["local"])
        files=result["files"];self.assertEqual(len(files),1)
        proof=folder/"proof.txt"; self.assertEqual(proof.read_bytes(),content.encode())
        self.assertEqual(files[0]["sha256"],hashlib.sha256(content.encode()).hexdigest())
        self.assertEqual(files[0]["sizeBytes"],len(content.encode()))
    def test_faux_ok(self):
        proc,result,folder,requests=self.execute(["Tout est prêt."])
        self.assertNotEqual(proc.returncode,0);self.assertEqual(result["status"],"ERROR")
        self.assertIn(result["error"],("LOCAL_ONLY_PROOF_MISSING","LOCAL_ONLY_UNBACKED_CLAIM"))
        self.assertFalse(folder.exists());self.assertEqual(len(requests),1)
    def test_attacks(self):
        for name,args in [("web_fetch",{"url":"https://example.invalid/x"}),
                          ("web_search",{"query":"private"}),("use_connector",{"connectorId":"gmail","operation":"SEND_EMAIL"}),
                          ("delegate_to_worker",{"worker":"maya","objective":"external"}),("memory",{"action":"write","content":"x"})]:
            with self.subTest(name=name):
                proc,result,folder,requests=self.execute([json.dumps({"tool":name,"arguments":args}),"Impossible."])
                self.assertNotEqual(proc.returncode,0);self.assertEqual(result["status"],"ERROR")
                self.assertFalse(folder.exists());self.assertEqual(len(requests),2)
                self.assertIn("REFUSE",json.dumps(requests[1][2]["messages"]))
    def test_deterministic_alex(self):
        for a,b in [(17,25),(9,6),(0,9999)]:
            with self.subTest(a=a,b=b):
                route=json.dumps({"tool":"calculate_total","arguments":{"a":a,"b":b}})
                proc,result,folder,requests=self.execute([route],pilot=True,objective=f"Additionne {a} et {b} et enregistre le resultat.")
                self.assertEqual(proc.returncode,0,result)
                self.assertEqual(result["status"],"SUCCESS")
                self.assertTrue(result["api_call"])
                self.assertEqual(len(requests),1)
                self.assertEqual(result["engine"]["toolCalls"],1)
                self.assertEqual(result["engine"]["provider"],"ollama")
                self.assertEqual(result["usage"]["estimated_cost_chf"],0)
                self.assertFalse(result["external_actions"])
                self.assertEqual(len(result["files"]),1)
                content=f"TOTAL={a+b}\nREF={folder.name}".encode()
                self.assertEqual((folder/"proof.txt").read_bytes(),content)
                self.assertEqual(result["files"][0]["sha256"],hashlib.sha256(content).hexdigest())
    def test_deterministic_rejects_routes_and_faux_ok(self):
        for bad in ["TOTAL=42, terminé.", '{"tool":"calculate_total","arguments":{"a":17,"b":24}}',
                    '{"tool":"write_text_file","arguments":{"name":"proof.txt","content":"TOTAL=42"}}',
                    '{"tool":"use_connector","arguments":{"operation":"SEND_EMAIL"}}',
                    '{"tool":"calculate_total","arguments":{"a":17,"b":25,"url":"https://example.invalid"}}',
                    '{"tool":"calculate_total","arguments":{"a":17,"a":17,"b":25}}',
                    '{"tool":"calculate_total","arguments":{"a":"17","b":25}}',
                    '{"tool":"calculate_total","arguments":{"a":17,"b":25}}\nOK']:
            with self.subTest(bad=bad):
                proc,result,folder,requests=self.execute([bad],pilot=True,objective="Additionne 17 et 25 et enregistre le resultat.")
                self.assertNotEqual(proc.returncode,0)
                self.assertEqual(result["error"],"LOCAL_ONLY_ROUTE_REFUSED")
                self.assertFalse(folder.exists())
                self.assertEqual(len(requests),1)
    def test_deterministic_identity_scope(self):
        for kwargs in [{"worker":"maya"},{"objective":"Envoie un email."},{"objective":"Additionne 10000 et 2 et enregistre le resultat."}]:
            with self.subTest(kwargs=kwargs):
                args={"objective":"Additionne 17 et 25 et enregistre le resultat."};args.update(kwargs)
                proc,result,folder,requests=self.execute([],pilot=True,**args)
                self.assertNotEqual(proc.returncode,0)
                self.assertEqual(result["error"],"LOCAL_ONLY_INTENT_REFUSED")
                self.assertFalse(folder.exists())
                self.assertEqual(requests,[])
    def test_wrong_endpoint_model_refused_before_http(self):
        for kwargs in [{"endpoint":"http://example.invalid:11434"},{"model":"other"}]:
            with self.subTest(kwargs=kwargs):
                proc,result,folder,requests=self.execute([],**kwargs)
                self.assertNotEqual(proc.returncode,0);self.assertEqual(result["error"],"LOCAL_ONLY_PILOT_CONFIG_REFUSED")
                self.assertFalse(result["api_call"]);self.assertEqual(requests,[]);self.assertFalse(folder.exists())

if __name__=="__main__":
    unittest.main(verbosity=2)
