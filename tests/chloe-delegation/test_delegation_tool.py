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
if ($env:DELEGATION_FAIL_WORKER -eq $WorkerId) {
    @{ Status="FAILED"; Answer=""; Files=@() } | ConvertTo-Json -Compress
} else {
    @{ Status="SUCCESS"; Answer="Livrable de $WorkerId"; Provider="anthropic"; Model="test"; Degraded=$false; Usage=@{ input_tokens=5; output_tokens=3 }; Engine=@{ provider="anthropic" }; Files=@() } | ConvertTo-Json -Compress
}
'''
        with open(os.path.join(self.root, "core", "runtime", "worker-runtime", "Invoke-Worker-AI.ps1"), "w", encoding="utf-8") as f:
            f.write(stub)

    def run_ps(self, code, *, allowed="noah,lea,lucas,chloe", limit="1", fail_worker=""):
        driver = os.path.join(self.root, "driver.ps1")
        out = os.path.join(self.root, "out.json")
        script = rf'''
$ErrorActionPreference = "Stop"
. (Join-Path $env:TEST_ROOT "core/ai/adapters/Worker-Delegation.ps1")
$env:BK_ALLOWED_WORKERS = "{allowed}"
$env:BK_WORKER_DELEGATION_MAX_HELPERS = "{limit}"
$env:BK_MISSION_DEADLINE_SEC = "540"
$global:BKWorkerDelegationContext = [ordered]@{{ TenantId="TEN"; ClientId="CLI-CUST-TEST"; ProjectId="PROJ"; ExecutionId="EXEC"; UserId="USER"; SessionId="SESSION"; TokenId="TOKEN-ID"; Token="TEST-SECRET"; Environment="LIVE"; Mode="LIVE"; Provider="ANTHROPIC"; MaxHelpers=[int]$env:BK_WORKER_DELEGATION_MAX_HELPERS; DelegationCount=0; DelegatedWorkers=@(); Used=$false }}
$Result = & {{ {code} }}
@{{ Result=$Result; Used=$global:BKWorkerDelegationContext.Used; HelperLimit=$env:BK_WORKER_DELEGATION_MAX_HELPERS; Deadline=$env:BK_MISSION_DEADLINE_SEC }} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $env:TEST_OUT -Encoding utf8
'''
        with open(driver, "w", encoding="utf-8") as f:
            f.write(script)
        env = {k: v for k, v in os.environ.items() if not k.startswith("BK_")}
        env.update(TEST_ROOT=self.root, TEST_OUT=out, DELEGATION_TEST_LOG=self.log, DELEGATION_FAIL_WORKER=fail_worker)
        run = subprocess.run([PWSH, "-NoProfile", "-NonInteractive", "-File", driver], capture_output=True, text=True, env=env, timeout=30)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        with open(out, encoding="utf-8-sig") as f:
            return json.load(f)

    def test_only_hired_teammates_are_offered_and_chloe_and_self_are_excluded(self):
        r = self.run_ps('$Tool = Get-BKWorkerDelegationToolDefinition -CallerId "noah" -Root $env:TEST_ROOT; $Tool.input_schema.properties.worker.enum', allowed="noah,lea,chloe")
        self.assertEqual(r["Result"], "lea")  # PowerShell serializes a one-item array as a scalar

    def test_delegation_reuses_authorized_context_and_restores_the_parent_limits(self):
        r = self.run_ps('$H = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lea" -Objective "Prepare la maquette demandee" -Root $env:TEST_ROOT; $H')
        self.assertTrue(r["Result"]["ok"])
        self.assertIn("Livrable de lea", r["Result"]["content"])
        self.assertTrue(r["Used"])
        self.assertEqual((r["HelperLimit"], r["Deadline"]), ("1", "540"), "l'environnement parent est restaure")
        with open(self.log, encoding="utf-8-sig") as f:
            child = json.load(f)
        self.assertEqual((child["WorkerId"], child["ClientId"], child["ProjectId"], child["Mode"]), ("lea", "CLI-CUST-TEST", "PROJ", "LIVE"))
        self.assertEqual(child["Token"], "TEST-SECRET")
        self.assertEqual((child["HelperLimit"], child["Deadline"]), ("0", "120"))

    def test_worker_can_coordinate_multiple_distinct_teammates_within_its_budget(self):
        r = self.run_ps('$A = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lea" -Objective "Prepare la maquette demandee" -Root $env:TEST_ROOT; $B = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lucas" -Objective "Build la page demandee" -Root $env:TEST_ROOT; @{ A=$A; B=$B; Tool=(Get-BKWorkerDelegationToolDefinition -CallerId "noah" -Root $env:TEST_ROOT) }', limit="2")
        self.assertTrue(r["Result"]["A"]["ok"])
        self.assertTrue(r["Result"]["B"]["ok"])
        self.assertIsNone(r["Result"]["Tool"], "aucun slot et aucun coequipier restant")
        self.assertEqual(r["Used"], True)

    def test_each_teammate_is_offered_only_once(self):
        r = self.run_ps('$A = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lea" -Objective "Prepare la maquette demandee" -Root $env:TEST_ROOT; $Tool = Get-BKWorkerDelegationToolDefinition -CallerId "noah" -Root $env:TEST_ROOT; @{ A=$A; Tool=$Tool }', limit="2")
        self.assertTrue(r["Result"]["A"]["ok"])
        self.assertEqual(r["Result"]["Tool"]["input_schema"]["properties"]["worker"]["enum"], ["lucas"])

    def test_failed_relay_is_returned_as_a_trace_and_other_specialists_remain_available(self):
        r = self.run_ps('$H = Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lea" -Objective "Prepare la maquette demandee" -Root $env:TEST_ROOT; @{ H=$H; Tool=(Get-BKWorkerDelegationToolDefinition -CallerId "noah" -Root $env:TEST_ROOT) }', limit="2", fail_worker="lea")
        self.assertFalse(r["Result"]["H"]["ok"])
        self.assertEqual(r["Result"]["H"]["result"]["Status"], "ERROR")
        self.assertEqual(r["Result"]["Tool"]["input_schema"]["properties"]["worker"]["enum"], ["lucas"])

    def test_an_unhired_worker_is_rejected_before_execution(self):
        r = self.run_ps('try { Invoke-BKWorkerDelegation -CallerId "noah" -WorkerId "lucas" -Objective "Build a page" -Root $env:TEST_ROOT; "NO_ERROR" } catch { $_.Exception.Message }', allowed="noah,lea,chloe")
        self.assertEqual(r["Result"], "DELEGATION_WORKER_NOT_ALLOWED")
        self.assertFalse(os.path.exists(self.log))


if __name__ == "__main__":
    unittest.main(verbosity=2)
