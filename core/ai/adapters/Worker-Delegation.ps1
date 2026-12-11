# Passation directe et bornee entre Workers. Le contexte d'autorisation est
# fourni par Invoke-Worker-AI en memoire; le modele ne peut jamais le choisir.
function Get-BKWorkerDelegationTargets {
    param([Parameter(Mandatory=$true)][string]$CallerId, [Parameter(Mandatory=$true)][string]$Root)
    $RegistryPath = Join-Path $Root "core/runtime/worker-runtime/WORKER-REGISTRY.json"
    if (-not (Test-Path -LiteralPath $RegistryPath -PathType Leaf)) { return @() }
    try { $Ids = @((Get-Content -LiteralPath $RegistryPath -Raw -Encoding UTF8 | ConvertFrom-Json).workers.PSObject.Properties.Name) }
    catch { return @() }
    $Allowed = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$env:BK_ALLOWED_WORKERS)) {
        if ([string]$env:BK_ALLOWED_WORKERS -eq "-") { return @() }
        $Allowed = @(([string]$env:BK_ALLOWED_WORKERS -split ',') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
    }
    return @($Ids | ForEach-Object { ([string]$_).ToLowerInvariant() } | Where-Object {
        $_ -ne $CallerId.ToLowerInvariant() -and $_ -ne "chloe" -and ($null -eq $Allowed -or $Allowed -contains $_)
    } | Sort-Object)
}

function Get-BKWorkerDelegationToolDefinition {
    param([Parameter(Mandatory=$true)][string]$CallerId, [Parameter(Mandatory=$true)][string]$Root)
    $Targets = @(Get-BKWorkerDelegationTargets -CallerId $CallerId -Root $Root)
    $Context = $global:BKWorkerDelegationContext
    if ($Targets.Count -eq 0 -or [int]$env:BK_WORKER_DELEGATION_MAX_HELPERS -lt 1 -or $null -eq $Context) { return $null }
    $AlreadyDelegated = @($Context.DelegatedWorkers | ForEach-Object { ([string]$_).ToLowerInvariant() })
    $Targets = @($Targets | Where-Object { $AlreadyDelegated -notcontains $_ })
    $Remaining = [Math]::Max(0, [int]$Context.MaxHelpers - [int]$Context.DelegationCount)
    if ($Targets.Count -eq 0 -or $Remaining -eq 0) { return $null }
    return @{
        name = "delegate_to_worker"
        description = "Confie une sous-tache autonome a un Worker distinct de votre equipe. Il vous reste $Remaining relais. Utilisez plusieurs relais si le travail comporte des expertises independantes, puis comparez et integrez leurs retours. Chaque relais execute une sous-tache, sans delegation imbriquee."
        input_schema = @{
            type = "object"; additionalProperties = $false
            properties = @{
                worker = @{ type = "string"; enum = $Targets; description = "Identifiant du Worker qui possede le savoir-faire requis." }
                objective = @{ type = "string"; minLength = 8; maxLength = 2000; description = "Sous-tache autonome, contexte utile compris." }
            }
            required = @("worker", "objective")
        }
    }
}

function Invoke-BKWorkerDelegation {
    param([Parameter(Mandatory=$true)][string]$CallerId, [Parameter(Mandatory=$true)][string]$WorkerId,
          [Parameter(Mandatory=$true)][string]$Objective, [Parameter(Mandatory=$true)][string]$Root)
    $Context = $global:BKWorkerDelegationContext
    $Targets = @(Get-BKWorkerDelegationTargets -CallerId $CallerId -Root $Root)
    if ($null -eq $Context -or [int]$env:BK_WORKER_DELEGATION_MAX_HELPERS -lt 1) { throw "DELEGATION_NOT_AVAILABLE" }
    $WorkerId = $WorkerId.Trim().ToLowerInvariant()
    if ($Targets -notcontains $WorkerId) { throw "DELEGATION_WORKER_NOT_ALLOWED" }
    if ([int]$Context.DelegationCount -ge [int]$Context.MaxHelpers) { throw "DELEGATION_LIMIT_REACHED" }
    if (@($Context.DelegatedWorkers | ForEach-Object { ([string]$_).ToLowerInvariant() }) -contains $WorkerId) { throw "DELEGATION_WORKER_ALREADY_USED" }
    $Objective = ([string]$Objective).Trim()
    if ($Objective.Length -lt 8 -or $Objective.Length -gt 2000) { throw "DELEGATION_OBJECTIVE_INVALID" }

    $ChildTaskId = "TASK-" + [guid]::NewGuid().ToString("N").ToUpperInvariant()
    $WorkerPath = Join-Path $Root "core/runtime/worker-runtime/Invoke-Worker-AI.ps1"
    $OldLimit = $env:BK_WORKER_DELEGATION_MAX_HELPERS
    $OldDeadline = $env:BK_MISSION_DEADLINE_SEC
    $OldConversationId = $env:BK_CONVERSATION_ID
    $Context.DelegationCount = [int]$Context.DelegationCount + 1
    $Context.Used = $true
    $Context.DelegatedWorkers += $WorkerId
    $env:BK_WORKER_DELEGATION_MAX_HELPERS = "0" # aucun appel imbrique : profondeur maximale = 1
    $env:BK_MISSION_DEADLINE_SEC = "120" # laisse du temps au Worker delegant pour integrer le relais
    $env:BK_CONVERSATION_ID = "internal" # n'ecrit pas la sous-mission dans un canal client visible
    try {
        $Raw = & $WorkerPath -WorkerId $WorkerId -TaskId $ChildTaskId -Objective $Objective `
            -TenantId ([string]$Context.TenantId) -ClientId ([string]$Context.ClientId) -ProjectId ([string]$Context.ProjectId) `
            -ExecutionId ([string]$Context.ExecutionId) -UserId ([string]$Context.UserId) -SessionId ([string]$Context.SessionId) `
            -TokenId ([string]$Context.TokenId) -Token ([string]$Context.Token) -Environment ([string]$Context.Environment) `
            -Mode ([string]$Context.Mode) -Provider ([string]$Context.Provider) -Model "NONE" 2>&1
        $Result = ($Raw | Select-Object -Last 1) | ConvertFrom-Json -ErrorAction Stop
        if ($Result.Status -ne "SUCCESS" -or [string]::IsNullOrWhiteSpace([string]$Result.Answer)) {
            $Failure = [ordered]@{ TaskId = $ChildTaskId; WorkerId = $WorkerId.ToUpperInvariant(); Objective = $Objective
                Status = "ERROR"; Answer = "Le Worker n'a pas pu terminer cette sous-tache."; ErrorCode = [string]$Result.Status }
            return [ordered]@{ ok = $false; result = $Failure; content = "Le Worker $WorkerId n'a pas pu terminer la sous-tache (statut $($Result.Status)). Vous pouvez poursuivre avec un autre specialiste." }
        }
        $Clean = [ordered]@{
            TaskId = $ChildTaskId; WorkerId = $WorkerId.ToUpperInvariant(); Objective = $Objective
            Status = [string]$Result.Status; Answer = [string]$Result.Answer; Provider = $Result.Provider; Model = $Result.Model
            Degraded = [bool]$Result.Degraded; Usage = $Result.Usage; Engine = $Result.Engine; Files = @($Result.Files)
        }
        return [ordered]@{ ok = $true; result = $Clean; content = "Worker $($WorkerId.ToUpperInvariant()) :`n$($Result.Answer)" }
    }
    catch {
        $Failure = [ordered]@{ TaskId = $ChildTaskId; WorkerId = $WorkerId.ToUpperInvariant(); Objective = $Objective
            Status = "ERROR"; Answer = "Le Worker n'a pas pu terminer cette sous-tache."; ErrorCode = "WORKER_EXECUTION_FAILED" }
        return [ordered]@{ ok = $false; result = $Failure; content = "Le Worker $WorkerId n'a pas pu terminer cette sous-tache. Vous pouvez poursuivre avec un autre specialiste." }
    }
    finally {
        $env:BK_WORKER_DELEGATION_MAX_HELPERS = $OldLimit
        $env:BK_MISSION_DEADLINE_SEC = $OldDeadline
        if ($null -eq $OldConversationId) { Remove-Item Env:BK_CONVERSATION_ID -ErrorAction SilentlyContinue }
        else { $env:BK_CONVERSATION_ID = $OldConversationId }
    }
}
