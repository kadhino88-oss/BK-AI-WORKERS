"""Outil de passation Worker: droits d'equipe, contexte auth, profondeur et budget bornes."""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
PWSH = os.environ.get("BK_PWSH") or shutil.which("pwsh")


@unittest.skipUnless(PWSH, "pwsh (PowerShell 7) not installed")
class WorkerDelegation(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="bk-delegation-")
        self.addCleanup(shutil.rmtree, self.root, True)
        os.makedirs(os.path.join(self.root, "core", "ai", "adapters"), exist_ok=True)
        os.makedirs(os.path.join(self.root, "core", "runtime", "worker-runtime"), exist_ok=True)
        shutil.copy2(os.path.join(REPO, "core", "ai", "adapters", "Worker-Delegation.ps1"),
                     os.path.join(self.root, "core", "ai", "adapters", "Worker-Delegation.ps1"))
        with open(os.path.join(self.root, "core", "runtime", "worker-runtime", "WORKER-REGISTRY.json"), "w", encoding="utf-8") as f:
            json.dump({"workers": {"noah": "assistant", "lea": "design", "lucas": "web", "chloe": "orchestrator"}}, f)
        self.log = os.path.join(self.root, "calls.json")
        stub = r'''
param($WorkerId,$TaskId,$Objective,$TenantId,$ClientId,$ProjectId,$ExecutionId,$UserId,$SessionId,$TokenId,$Token,$Environment,$Mode,$Provider,$Model)
@{ WorkerId=$WorkerId; TaskId=$TaskId; Objective=$Objective; TenantId=$TenantId; ClientId=$ClientId; ProjectId=$ProjectId; ExecutionId=$ExecutionId; UserId=$UserId; SessionId=$SessionId; TokenId=$TokenId; Token=$Token; Environment=$Environment; Mode=$Mode; Provider=$Provider; Model=$Model; HelperLimit=$env:BK_WORKER_DELEGATION_MAX_HELPERS; Deadline=$env:BK_MISSION_DEADLINE_SEC } | ConvertTo-Json -Compress | Set-Content -LiteralPath $env:DELEGATION_TEST_LOG
@{ Status="SUCCESS"; Answer="Livrable de Lea"; Provider="anthropic"; Model="test"; Degraded=$false; Usage=@{ input_tokens=5; output_tokens=3 }; Engine=@{ provider="anthropic" }; Files=@() } | ConvertTo-Json -Compress
'''
        with open(os.path.join(self.root, "core", "runtime", "worker-runtime", "Invoke-Worker-AI.ps1"), "w", encoding="utf-8") as f:
            f.write(stub)

    def run_ps(self, code, *, allowed="noah,lea,chloe", limit="1"):
        driver = os.path.join(self.root, "driver.ps1")
        out = os.path.join(self.root, "out.json")
        script = rf'''
$ErrorActionPreference = "Stop"
. (Join-Path $env:TEST_ROOT "core/ai/adapters/Worker-Delegation.ps1")
$env:BK_ALLOWED_WORKERS = "{allowed}"
$env:BK_WORKER_DELEGATION_MAX_HELPERS = "{limit}"
$env:BK_MISSION_DEADLINE_SEC = "540"
$global:BKWorkerDelegationContext = [ordered]@{{ TenantId="TEN"; ClientId="CLI-CUST-TEST"; ProjectId="PROJ"; ExecutionId="EXEC"; UserId="USER"; SessionId="SESSION"; TokenId="TOKEN-ID"; Token="TEST-SECRET"; Environment="LIVE"; Mode="LIVE"; Provider="ANTHROPIC"; Used=$false }}
$Result = & {{ {code} }}
@{{ Result=$Result; Used=$global:BKWorkerDelegationContext.Used; HelperLimit=$env:BK_WORKER_DELEGATION_MAX_HELPERS; Deadline=$env:BK_MISSION_DEADLINE_SEC }} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $env:TEST_OUT -Encoding utf8
'''
        with open(driver, "w", encoding="utf-8") as f:
            f.write(script)
        env = {k: v for k, v in os.environ.items() if not k.startswith("BK_")}
        env.update(TEST_ROOT=self.root, TEST_OUT=out, DELEGATION_TEST_LOG=self.log)
        run = subprocess.run([PWSH, "-NoProfile", "-NonInteractive", "-File", driver], capture_output=True, text=True, env=env, timeout=30)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        with open(out, encoding="utf-8-sig") as f:
            return json.load(f)

    def test_only_hired_teammates_are_offered_and_chloe_and_self_are_excluded(self):
        r = self.run_ps('$Tool = Get-BKWorkerDelegationToolDefinition -CallerId "noah" -Root $env:TEST_ROOT; $Tool.input_schema.properties.worker.enum')
        self.assertEqual(r["Result"], "lea")  # PowerShell serializes a one-item array as a scalar

    def test_delegation_reuses_auth_context_and_is_limited_to_one_hop(self):
        r = self.run_ps('$H = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lea" -Objective "Prepare la maquette demandee" -Root $env:TEST_ROOT; $H')
        self.assertTrue(r["Result"]["ok"])
        self.assertIn("Livrable de Lea", r["Result"]["content"])
        self.assertTrue(r["Used"])
        self.assertEqual((r["HelperLimit"], r["Deadline"]), ("1", "540"), "l'environnement parent est restaure")
        with open(self.log, encoding="utf-8-sig") as f:
            child = json.load(f)
        self.assertEqual((child["WorkerId"], child["ClientId"], child["ProjectId"], child["Mode"]), ("lea", "CLI-CUST-TEST", "PROJ", "LIVE"))
        self.assertEqual(child["Token"], "TEST-SECRET")
        self.assertEqual((child["HelperLimit"], child["Deadline"]), ("0", "120"))

    def test_an_unhired_worker_is_rejected_before_execution(self):
        r = self.run_ps('try { Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lucas" -Objective "Build a page" -Root $env:TEST_ROOT; "NO_ERROR" } catch { $_.Exception.Message }')
        self.assertEqual(r["Result"], "DELEGATION_WORKER_NOT_ALLOWED")
        self.assertFalse(os.path.exists(self.log))


if __name__ == "__main__":
    unittest.main(verbosity=2)
