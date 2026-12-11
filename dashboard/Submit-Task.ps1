# =====================================================================
# BK-AI-WORKERS — Dashboard : soumission reelle d'une tache
# Bootstrap une identite/session/token/RBAC de service pour le
# dashboard (reutilisable, memes IDs a chaque appel), puis appelle
# le vrai Invoke-Orchestrator.ps1. Retourne le JSON du resultat sur
# stdout. Utilise par dashboard/server.py (POST /api/workers/{id}/task).
# =====================================================================

param(
    [string]$Request = "",
    [string]$WorkerId = "",
    [string]$Mode = "SIMULATION",
    [string]$Environment = "SIMULATION",
    [switch]$PlanOnly,
    [string]$OutFile = "bridge-output.json",
    # Isole les missions d'essai public (voir /api/trial/mission) du profil
    # d'entreprise reel de Kader : sans fichier core/profile/data/<ClientId>.json,
    # Build-WorkerSystemPrompt.ps1 saute simplement le bloc entreprise (deja
    # tolerant a un profil absent). Ne change rien au comportement existant :
    # la valeur par defaut est strictement celle d'avant.
    [string]$ClientId = "CLI-DASHBOARD",
    # Appels venant de Make (pont local, 2026-10-22) : memes noms que son flux, acceptes sans erreur. Ils ne servent JAMAIS a contourner les
    # droits ni les credits : le TenantId reste fixe plus bas et le TaskId est regenere par le serveur.
    [string]$TenantId = "TEN-DASHBOARD",
    [string]$TaskId = "",
    [string]$Objective = "",
    [string]$ClientPlan = "",
    [string]$ComputeMode = "",
    [int]$TasksDoneToday = 0
)

# Make envoie "Objective" au lieu de "Request".
if ([string]::IsNullOrWhiteSpace($Request) -and -not [string]::IsNullOrWhiteSpace($Objective)) { $Request = $Objective }
if ([string]::IsNullOrWhiteSpace($Request)) { throw "EMPTY_REQUEST" }

$ErrorActionPreference = "Stop"
# PowerShell 7+ : ne pas convertir les dates ISO en [datetime] (Windows PowerShell 5.1 les laissait en texte ; le moteur compare/hashe ces textes).
if ($PSVersionTable.PSVersion.Major -ge 7) { $PSDefaultParameterValues["ConvertFrom-Json:DateKind"] = "String" }
$Root = if ($env:BK_ROOT) { $env:BK_ROOT } else { "C:/Users/FEUCOM/BK-AI-WORKERS" }

# Offre "Worker a l'unite" (2026-10-12), SECOND verrou (le premier est dans dashboard/server.py) : BK_ALLOWED_WORKERS = Workers embauches par
# le client, separes par des virgules ; "-" = aucun ; absente = tous les Workers. Un Worker qui n'y figure pas (ou un routage libre sans
# Worker precis) ne demarre aucune mission : rien n'est execute, aucune trace dans runtime/tasks, donc aucun credit consomme. Chloe passe :
# c'est son orchestration (chloe/Invoke-Chloe-Orchestration.ps1) qui n'a le droit de choisir que parmi les Workers embauches.
$AllowedRaw = [string]$env:BK_ALLOWED_WORKERS
if (-not [string]::IsNullOrWhiteSpace($AllowedRaw)) {
    $AllowedList = @($AllowedRaw.ToLowerInvariant().Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[a-z]{2,20}$' })
    $WantedWorker = $WorkerId.Trim().ToLowerInvariant()
    if ($WantedWorker -ne "chloe" -and ([string]::IsNullOrWhiteSpace($WantedWorker) -or $AllowedList -notcontains $WantedWorker)) {
        $RefusedText = "Ce Worker ne fait pas partie de vos Workers embauchés : aucune mission n'a été lancée et aucun crédit n'a été consommé. Embauchez-le, ou remplacez l'un de vos Workers, pour lui confier des missions."
        $Refused = [ordered]@{
            TaskId = $null
            Request = $Request
            Worker = $WorkerId.ToUpper()
            Status = "WORKER_NOT_INCLUDED"
            Authorized = $false
            Reason = $RefusedText
            FinalSynthesis = $RefusedText
            ClientId = $ClientId
            CreatedAtUtc = [DateTime]::UtcNow.ToString("o")
        }
        [System.IO.File]::WriteAllText($OutFile, ($Refused | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
        exit 0
    }
}

# Niveau de la mission et son cout en credits (core/ai/LEVELS.json : Rapide 1 / Equilibre 6 / Approfondi 12) : sans niveau (BK_LEVELS=0, ou
# mission lancee sans variable) = ancien comportement, 1 credit. Valable pour un Worker comme pour CHACUN des Workers appeles par Chloe :
# chaque appel de Worker tourne a ce niveau, donc coute ce niveau (sinon une mission Approfondi de Chloe ne couterait qu'un credit par Worker).
# Seule une mission LIVREE coute ce cout (Get-BKMissionCredits) : refusee par la securite ou traitee par le repli local parce que le fournisseur d'IA
# etait indisponible (Result.Degraded), elle est tracee a 0 credit.
$MissionLevelName = [string]$env:BK_MISSION_LEVEL
$MissionCredits = 1
if ($MissionLevelName -match '^[a-z]{3,20}$') {
    try {
        $LvProp = (Get-Content -LiteralPath (Join-Path $Root "core/ai/LEVELS.json") -Raw -Encoding UTF8 | ConvertFrom-Json).levels.PSObject.Properties[$MissionLevelName]
        if ($LvProp -and [int]$LvProp.Value.credits -gt 0) { $MissionCredits = [int]$LvProp.Value.credits }
    } catch { }
}

function Get-BKMissionCredits {
    # Credits a facturer pour UNE trace de mission : le cout du niveau si le Worker a reellement repondu, 0 sinon.
    param([int]$LevelCost, $WorkerResult, [bool]$Succeeded)
    if (-not $Succeeded -or $null -eq $WorkerResult) { return 0 }
    $DegradedProp = $WorkerResult.PSObject.Properties["Degraded"]
    if ($null -ne $DegradedProp -and [bool]$DegradedProp.Value) { return 0 }
    # Repli vers un autre moteur (Claude indisponible, plafond de depense atteint...) : le client n'a pas recu le moteur de son forfait, la mission ne coute aucun
    # credit (Result.Engine.creditsFree, pose par core/ai/Invoke-EngineChain.ps1). Une mission voulue sur le moteur local (essai, niveau) coute le credit du niveau.
    $EngineProp = $WorkerResult.PSObject.Properties["Engine"]
    if ($null -ne $EngineProp -and $null -ne $EngineProp.Value -and $null -ne $EngineProp.Value.PSObject.Properties["creditsFree"] -and [bool]$EngineProp.Value.creditsFree) { return 0 }
    return $LevelCost
}

. (Join-Path $Root "core/security/identity-auth/runtime.ps1")
. (Join-Path $Root "core/security/session-token-security/runtime.ps1")
. (Join-Path $Root "core/security/rbac/RBAC.ps1")
. (Join-Path $Root "core/ai/Get-DefaultProvider.ps1")

$TenantId  = "TEN-DASHBOARD"
$ProjectId = "PROJ-DASHBOARD"
# L'identite service est liee a un seul ClientId (CLIENT_MISMATCH sinon) :
# un UserId distinct par ClientId, pas seulement pour CLI-DASHBOARD.
$UserId    = if ($ClientId -eq "CLI-DASHBOARD") { "USER-DASHBOARD-SERVICE" } else { "USER-SERVICE-" + ($ClientId -replace '[^A-Za-z0-9]', '-').ToUpperInvariant() }
# Le Username doit lui aussi etre distinct par ClientId : New-IdentityUser
# rejette silencieusement (USERNAME_ALREADY_EXISTS_IN_TENANT, resultat
# jamais lu ci-dessous) une creation avec le meme (Username, TenantId)
# qu'un utilisateur existant, meme si le UserId differe.
$Username  = if ($ClientId -eq "CLI-DASHBOARD") { "dashboard-service" } else { "service-" + ($ClientId -replace '[^A-Za-z0-9]', '-').ToLowerInvariant() }

# Idempotent : cree l'identite seulement si elle n'existe pas deja.
$ExistingUsers = @(Get-IdentityUsers | Where-Object { $_.UserId -eq $UserId })
if ($ExistingUsers.Count -eq 0) {
    $null = New-IdentityUser -UserId $UserId -Username $Username -TenantId $TenantId -ClientId $ClientId -ProjectId $ProjectId -AccountStatus "ACTIVE"
}

$ExistingBindings = @(Get-RBACBindings | Where-Object { $_.PrincipalId -eq $UserId })
if ($ExistingBindings.Count -eq 0) {
    $null = New-RBACBinding -PrincipalId $UserId -RoleId "ROLE-OPERATOR" -ScopeType "TENANT" -ScopeId $TenantId
}

# Nouvelle session + token a chaque appel (courte duree de vie,
# comportement normal — pas de secret longue duree stocke sur disque).
$Session = New-IdentitySession -UserId $UserId -TenantId $TenantId -ClientId $ClientId -ProjectId $ProjectId
if ($Session.Success -ne $true) {
    throw "DASHBOARD_SESSION_FAILED:$($Session.Reason)"
}

$TokenIdInput = [guid]::NewGuid().ToString()
$Token = New-SessionSecurityToken -TokenId $TokenIdInput -SessionId $Session.SessionId -UserId $UserId -TenantId $TenantId -ClientId $ClientId -ProjectId $ProjectId
if ($Token.Success -ne $true) {
    throw "DASHBOARD_TOKEN_FAILED:$($Token.Reason)"
}

$ExecutionId = "EXEC-DASHBOARD-" + [guid]::NewGuid().ToString("N").Substring(0,12)

if ($WorkerId.ToLowerInvariant() -eq "chloe") {
    # Chat avec Chloe elle-meme : passe par sa propre orchestration
    # (selection multi-Workers + REVIEW + synthese + LEARN), jamais par
    # Invoke-Worker-AI.ps1 directement.
    $ChloePath = Join-Path $Root "chloe/Invoke-Chloe-Orchestration.ps1"
    $ChloeArgs = @{
        Request           = $Request
        TenantId          = $TenantId
        ClientId          = $ClientId
        ProjectId         = $ProjectId
        ExecutionId       = $ExecutionId
        UserId            = $UserId
        SessionId         = $Session.SessionId
        TokenId           = $Token.TokenId
        Token             = $Token.Token
        Mode              = $Mode
        Environment       = $Environment
        CollaborationMode = "PARALLEL"
    }
    if ($PlanOnly) { $ChloeArgs["PlanOnly"] = $true }
    $Result = & $ChloePath @ChloeArgs

    # Trace de chaque appel Worker execute par Chloe (meme format que les
    # missions directes) : sans cela, ces missions n'apparaissaient ni dans
    # les analytics, ni dans le quota de credits, ni dans le suivi de cout.
    if (-not $PlanOnly -and $null -ne $Result -and $null -ne $Result.Results) {
        $ChloeRuntimeDir = Join-Path $Root "runtime/tasks"
        if (-not (Test-Path -LiteralPath $ChloeRuntimeDir -PathType Container)) {
            New-Item -ItemType Directory -Path $ChloeRuntimeDir -Force | Out-Null
        }
        foreach ($Item in @($Result.Results)) {
            if ($null -eq $Item.Result -or [string]::IsNullOrWhiteSpace([string]$Item.TaskId)) { continue }
            $Record = [ordered]@{
                TaskId = $Item.TaskId
                Request = $Request
                Worker = ([string]$Item.Worker).ToUpper()
                Status = if ($Item.Status -eq "SUCCESS") { "EXECUTED" } elseif ($Item.Status -eq "FALLBACK") { "ENGINE_UNAVAILABLE" } else { "SECURITY_BLOCKED" }
                Authorized = ($Item.Status -eq "SUCCESS")
                Reason = if ($Item.Status -eq "FALLBACK") { "Moteur IA indisponible : mission non traitée, aucun crédit débité." } else { $null }
                Origin = "CHLOE"
                TenantId = $TenantId
                ClientId = $ClientId
                ProjectId = $ProjectId
                ExecutionId = $ExecutionId
                UserId = $UserId
                Environment = $Environment
                Mode = $Mode
                Result = $Item.Result
                CreatedAtUtc = [DateTime]::UtcNow.ToString("o")
                Level = $MissionLevelName
                Credits = (Get-BKMissionCredits -LevelCost $MissionCredits -WorkerResult $Item.Result -Succeeded ($Item.Status -eq "SUCCESS"))
            }
            [System.IO.File]::WriteAllText(
                (Join-Path $ChloeRuntimeDir ("$($Item.TaskId).json")),
                ($Record | ConvertTo-Json -Depth 20),
                [System.Text.UTF8Encoding]::new($false)
            )
        }
    }
}
elseif (-not [string]::IsNullOrWhiteSpace($WorkerId)) {
    # Mission confiee depuis la fiche d'UN Worker precis : on l'appelle
    # directement plutot que de repasser par le routage par mots-cles de
    # l'Orchestrateur, qui pourrait renvoyer vers un autre Worker.
    #
    # Politique d'autonomie (2026-09-15) appliquee ICI AUSSI : ce chemin
    # contourne Invoke-Orchestrator.ps1 (et son garde-fou), donc une
    # demande "envoie un email" depuis la fiche de NOAH serait sinon
    # executee sans passer par la revue de Chloe. Meme detection que
    # dans Invoke-Orchestrator.ps1.
    $WorkerLower = $WorkerId.ToLowerInvariant()
    $ReqLower = $Request.ToLowerInvariant()
    $DetectedAction = $null
    if ($ReqLower -match '(?<![a-z0-9])(envoie|envoyer|envoi)s?(?![a-z0-9])') { $DetectedAction = "SEND" }
    elseif ($ReqLower -match '(?<![a-z0-9])(publie|publier|publication)s?(?![a-z0-9])') { $DetectedAction = "PUBLISH" }
    elseif ($ReqLower -match '(?<![a-z0-9])(supprime|supprimer|efface|effacer)s?(?![a-z0-9])') { $DetectedAction = "DELETE" }
    elseif ($ReqLower -match '(?<![a-z0-9])(execute|executer|lance|lancer)s?(?![a-z0-9])') { $DetectedAction = "EXECUTE" }

    $NeedsChloe = $false
    if ($null -ne $DetectedAction) {
        $ContractPath = Join-Path $Root ("workers/" + $WorkerLower + "/contract.json")
        if (Test-Path -LiteralPath $ContractPath -PathType Leaf) {
            $Contract = Get-Content -LiteralPath $ContractPath -Raw | ConvertFrom-Json
            $VerifList = @($Contract.execution.chloeVerificationRequired)
            $NeedsChloe = [bool]($VerifList | Where-Object { $_ -like "*.$DetectedAction" })
        }
    }

    if ($NeedsChloe) {
        $Result = [ordered]@{
            TaskId = $null
            Request = $Request
            Worker = $WorkerId.ToUpper()
            Status = "NEEDS_CHLOE_VERIFICATION"
            Authorized = $false
            Reason = "Action a risque ($DetectedAction) — passe par le chat avec Chloe, pas par une mission directe a ce Worker. Voir core/config/AUTONOMY-POLICY.md."
            TenantId = $TenantId
            ClientId = $ClientId
            ProjectId = $ProjectId
            ExecutionId = $ExecutionId
            UserId = $UserId
            Environment = $Environment
            Mode = $Mode
            CreatedAtUtc = [DateTime]::UtcNow.ToString("o")
        }
    }
    else {

    $WorkerAIPath = Join-Path $Root "core/runtime/worker-runtime/Invoke-Worker-AI.ps1"
    $TaskId = "TASK-" + [guid]::NewGuid().ToString("N").ToUpperInvariant()

    $WorkerJson = & $WorkerAIPath `
        -WorkerId $WorkerId.ToUpper() `
        -TaskId $TaskId `
        -Objective $Request `
        -TenantId $TenantId `
        -ClientId $ClientId `
        -ProjectId $ProjectId `
        -ExecutionId $ExecutionId `
        -UserId $UserId `
        -SessionId $Session.SessionId `
        -TokenId $Token.TokenId `
        -Token $Token.Token `
        -Environment $Environment `
        -Mode $Mode `
        -Provider (Get-DefaultAIProvider) `
        -Model "NONE"

    $WorkerResult = ($WorkerJson | Select-Object -Last 1) | ConvertFrom-Json -ErrorAction SilentlyContinue
    $RuntimeDir = Join-Path $Root "runtime/tasks"
    if (-not (Test-Path -LiteralPath $RuntimeDir -PathType Container)) { New-Item -ItemType Directory -Path $RuntimeDir -Force | Out-Null }
    # Les Workers qui ne deleguent pas peuvent ne pas exposer cette propriete (resultat valide du moteur ou doublure de test).
    # Lire une propriete absente leve une erreur sous Set-StrictMode et empeche la trace de la mission principale d'etre ecrite.
    $DelegationsProperty = if ($null -ne $WorkerResult) { $WorkerResult.PSObject.Properties["Delegations"] } else { $null }
    $DelegationResults = if ($null -ne $DelegationsProperty) { @(@($DelegationsProperty.Value) | Where-Object { $null -ne $_ }) } else { @() }
    $DelegationCredits = 0
    foreach ($Delegated in $DelegationResults) {
        $DelegatedId = [string]$Delegated.TaskId
        if ($DelegatedId -notmatch '^TASK-[A-F0-9]{32}$') { continue }
        $DelegatedSucceeded = ([string]$Delegated.Status -eq "SUCCESS")
        $DelegatedCredits = Get-BKMissionCredits -LevelCost $MissionCredits -WorkerResult $Delegated -Succeeded $DelegatedSucceeded
        $DelegationCredits += $DelegatedCredits
        $DelegatedTrace = [ordered]@{
            TaskId = $DelegatedId; Request = [string]$Delegated.Objective; Worker = ([string]$Delegated.WorkerId).ToUpperInvariant()
            Status = if ($DelegatedSucceeded) { "EXECUTED" } elseif ([string]$Delegated.Status -eq "FALLBACK") { "ENGINE_UNAVAILABLE" } else { "SECURITY_BLOCKED" }; Authorized = $DelegatedSucceeded
            Reason = if ([string]$Delegated.Status -eq "FALLBACK") { "Moteur IA indisponible : relais non traité, aucun crédit débité." } else { $null }
            TenantId = $TenantId; ClientId = $ClientId; ProjectId = $ProjectId; ExecutionId = $ExecutionId; UserId = $UserId
            Environment = $Environment; Mode = $Mode; Result = $Delegated; ParentTaskId = $TaskId; DelegatedBy = $WorkerId.ToUpperInvariant()
            CreatedAtUtc = [DateTime]::UtcNow.ToString("o"); Level = $MissionLevelName; Credits = $DelegatedCredits
        }
        [System.IO.File]::WriteAllText((Join-Path $RuntimeDir "$DelegatedId.json"), ($DelegatedTrace | ConvertTo-Json -Depth 20), [System.Text.UTF8Encoding]::new($false))
    }

    $Result = [ordered]@{
        TaskId = $TaskId
        Request = $Request
        Worker = $WorkerId.ToUpper()
        Status = if ($null -ne $WorkerResult -and $WorkerResult.Status -eq "SUCCESS") { "EXECUTED" } elseif ($null -ne $WorkerResult -and $WorkerResult.Status -eq "FALLBACK") { "ENGINE_UNAVAILABLE" } else { "SECURITY_BLOCKED" }
        Authorized = ($null -ne $WorkerResult -and $WorkerResult.Status -eq "SUCCESS")
        Reason = if ($null -ne $WorkerResult -and $WorkerResult.Status -eq "FALLBACK") { "Moteur IA indisponible : mission non traitée, aucun crédit débité." } else { $null }
        TenantId = $TenantId
        ClientId = $ClientId
        ProjectId = $ProjectId
        ExecutionId = $ExecutionId
        UserId = $UserId
        Environment = $Environment
        Mode = $Mode
        Result = $WorkerResult
        Delegations = @($DelegationResults)
        CreatedAtUtc = [DateTime]::UtcNow.ToString("o")
        Level = $MissionLevelName
        Credits = (Get-BKMissionCredits -LevelCost $MissionCredits -WorkerResult $WorkerResult -Succeeded ($null -ne $WorkerResult -and $WorkerResult.Status -eq "SUCCESS"))
        TotalCredits = (Get-BKMissionCredits -LevelCost $MissionCredits -WorkerResult $WorkerResult -Succeeded ($null -ne $WorkerResult -and $WorkerResult.Status -eq "SUCCESS")) + $DelegationCredits
    }

    # Enregistre aussi une trace dans runtime/tasks/ pour que ce Worker
    # apparaisse dans son propre fil d'activite (meme convention que
    # Invoke-Orchestrator.ps1).
    $RuntimeDir = Join-Path $Root "runtime/tasks"
    if (-not (Test-Path -LiteralPath $RuntimeDir -PathType Container)) {
        New-Item -ItemType Directory -Path $RuntimeDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText(
        (Join-Path $RuntimeDir "$TaskId.json"),
        ($Result | ConvertTo-Json -Depth 20),
        [System.Text.UTF8Encoding]::new($false)
    )
    }
}
else {
    $OrchestratorPath = Join-Path $Root "orchestrator/runtime/Invoke-Orchestrator.ps1"

    $Result = & $OrchestratorPath `
        -Request $Request `
        -TenantId $TenantId `
        -ClientId $ClientId `
        -ProjectId $ProjectId `
        -ExecutionId $ExecutionId `
        -UserId $UserId `
        -SessionId $Session.SessionId `
        -TokenId $Token.TokenId `
        -Token $Token.Token `
        -Mode $Mode `
        -Environment $Environment
}

# Ecrit sur disque plutot que sur stdout : les scripts imbriques
# (Invoke-Orchestrator -> Invoke-Worker-AI -> AI-PROVIDER-ENGINE ->
# moteur local) impriment des bannieres Write-Host qui se melangent
# au flux stdout du processus PowerShell, rendant peu fiable un
# parsing JSON base sur stdout seul depuis un appelant externe (Python).
[System.IO.File]::WriteAllText(
    $OutFile,
    ($Result | ConvertTo-Json -Depth 20),
    [System.Text.UTF8Encoding]::new($false)
)
