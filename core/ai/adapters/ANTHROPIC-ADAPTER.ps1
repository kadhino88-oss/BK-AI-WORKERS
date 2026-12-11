# ============================================================
# BK AI WORKERS
# ANTHROPIC ADAPTER — appel reel (API Messages, Claude)
# Remplace le stub (qui ne faisait jamais d'appel reseau). Meme
# principe que OPENAI-ADAPTER.ps1 : la cle DPAPI
# (.secrets\anthropic.secret.dpapi, stockee par Kader lui-meme via
# Store-Credential.ps1) est dechiffree en memoire UNIQUEMENT le temps
# de l'appel HTTP, jamais journalisee, effacee juste apres.
#
# 2026-09-23 : ajout de l'usage d'outils (tool use) cote Claude, pour
# que les Workers puissent reellement consulter ou preparer une action
# via un connecteur QUE LE CLIENT A LUI-MEME ACTIVE pour son compte
# (voir core/connectors/data/<ClientId>.json, active depuis le
# dashboard). Deux comportements distincts selon l'operation demandee :
#   - lecture (READ_*/SEARCH_*) : executee reellement tout de suite
#     (aucun effet externe possible, juste consulter une donnee que le
#     client a explicitement connectee) — un second aller-retour Claude
#     integre le resultat dans la reponse finale.
#   - ecriture (DRAFT_*/CREATE_*/POST_*/UPDATE_*/PREPARE_*/DRAFT_REPLY) :
#     JAMAIS executee automatiquement ici. L'action proposee est ecrite
#     dans memory/runtime/PENDING-ACTION-<TaskId>.json ; seule une
#     confirmation explicite du client (POST /api/connector-action/
#     confirm, cote dashboard) declenche le vrai appel, via
#     core/integrations/Connector-Dispatch.ps1. Meme principe que le
#     reste de la plateforme depuis le debut : un Worker prepare, il
#     n'envoie jamais seul.
#
# 2026-10-12 : PLAFOND DE COUT PAR MISSION (Mission-Cost.ps1, tarifs
# dans core/ai/AI-PRICING.json, plafond maxCostChf par niveau dans
# core/ai/LEVELS.json). Le cout reel de chaque appel est cumule
# (jetons, cache, recherches web) ; la boucle s'arrete AVANT l'appel
# qui ferait depasser le plafond et rend la meilleure reponse obtenue
# + une note en francais + cost_capped=true. usage porte les jetons
# cumules et le cout estime (estimated_cost_usd / estimated_cost_chf).
# ============================================================

param(
    [Parameter(Mandatory=$true)][string]$ClientId,
    [Parameter(Mandatory=$true)][string]$ProjectId,
    [Parameter(Mandatory=$true)][string]$WorkerId,
    [Parameter(Mandatory=$true)][string]$TaskId,
    [Parameter(Mandatory=$true)][string]$Objective,
    [Parameter(Mandatory=$false)][string]$Model = "NONE"
)

$ErrorActionPreference = "Stop"
# Herite parfois Set-StrictMode -Version Latest de la chaine appelante
# (AI-SECURE-ENTRY-GUARD.ps1) : sous ce mode, l'acces en notation point a
# une cle de hashtable/parametre absente leve une exception (ex : $P.To
# quand l'IA n'a pas fourni "To"), au lieu de renvoyer $null comme
# attendu partout dans ce fichier. Desactive explicitement.
Set-StrictMode -Off
$ProjectRoot = if ($env:BK_ROOT) { $env:BK_ROOT } else { "C:/Users/FEUCOM/BK-AI-WORKERS" }
. (Join-Path $ProjectRoot "core/ai/BK-Secret.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Build-WorkerSystemPrompt.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Get-RecentConversation.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Client-Memory.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Client-Installation.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Mission-Cost.ps1")
. (Join-Path $ProjectRoot "core/integrations/Connector-Dispatch.ps1")
. (Join-Path $ProjectRoot "core/ai/adapters/Worker-Delegation.ps1")

# Modele : celui demande, sinon celui de AI-PROVIDERS.json, sinon Haiku 4.5.
$EffectiveModel = $Model
if ([string]::IsNullOrWhiteSpace($EffectiveModel) -or $EffectiveModel -eq "NONE") {
    $EffectiveModel = "claude-haiku-4-5-20251001"
    try {
        $Cfg = Get-Content -LiteralPath (Join-Path $ProjectRoot "core/ai/AI-PROVIDERS.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($Cfg.providers.anthropic.model) { $EffectiveModel = [string]$Cfg.providers.anthropic.model }
    } catch { }
}

# Niveau de travail de la mission (Rapide / Equilibre / Approfondi) : modele, effort, etapes, recherches, delai (core/ai/LEVELS.json).
$LevelCfg = $null
if ($env:BK_MISSION_LEVEL -match '^[a-z]{3,20}$') {
    try {
        $AllLevels = Get-Content -LiteralPath (Join-Path $ProjectRoot "core/ai/LEVELS.json") -Raw -Encoding UTF8 | ConvertFrom-Json
        $LevelProp = $AllLevels.levels.PSObject.Properties[$env:BK_MISSION_LEVEL]
        if ($LevelProp) { $LevelCfg = $LevelProp.Value }
    } catch { $LevelCfg = $null }
}
if ($LevelCfg -and $LevelCfg.model) { $EffectiveModel = [string]$LevelCfg.model }
$WebMaxUses = if ($LevelCfg -and $LevelCfg.webMaxUses) { [int]$LevelCfg.webMaxUses } else { 5 }
$CallTimeout = if ($LevelCfg -and $LevelCfg.callTimeoutSec) { [int]$LevelCfg.callTimeoutSec } else { 240 }
# output_config.effort : GA sur les modeles 5.x, PAS sur Haiku 4.5 (le modele historique des Workers).
$UseEffort = ($LevelCfg -and $LevelCfg.effort -and $EffectiveModel -notlike "claude-haiku-4*")
$MissionDeadline = (Get-Date).AddSeconds($(if ($env:BK_MISSION_DEADLINE_SEC -match '^[0-9]{2,3}$' -and [int]$env:BK_MISSION_DEADLINE_SEC -le 540) { [int]$env:BK_MISSION_DEADLINE_SEC } else { 540 }))   # le serveur coupe a 600 s : on rend un resultat partiel avant (Chloe donne un delai plus court a chaque Worker d'une mission multi-Workers : BK_MISSION_DEADLINE_SEC)
# Executeur de moteurs (Invoke-EngineChain.ps1) : l'echeance de TOUTE la mission, partagee entre les moteurs d'une chaine de repli. Sans variable : inchange.
if ($env:BK_ENGINE_DEADLINE_EPOCH -match '^\d{9,11}(\.\d+)?$') { $MissionDeadline = [DateTimeOffset]::FromUnixTimeMilliseconds([long]([double]$env:BK_ENGINE_DEADLINE_EPOCH * 1000)).LocalDateTime }
# Plafond de cout de la mission (maxCostChf du niveau) et suivi du cout reel appel par appel : Mission-Cost.ps1, tarifs dans
# core/ai/AI-PRICING.json. Sans niveau (ancien comportement) ou pour Rapide : pas de plafond, le cout est quand meme releve.
$CostCeilingChf = if ($LevelCfg) { $LevelCfg.maxCostChf } else { $null }
# Plafond de depense Claude du proprietaire (jour / mois, core/ai/data/engine-settings.json) : l'executeur de moteurs pose le RESTE disponible ; il joue le role de
# plafond de la mission si celui-ci est plus petit (ou absent). Meme mecanique que maxCostChf : la boucle s'arrete avant l'appel qui le depasserait. Sans variable : inchange.
if ($env:BK_ENGINE_BUDGET_CHF -match '^\d+(\.\d+)?$') {
    $BudgetChf = [double]$env:BK_ENGINE_BUDGET_CHF
    if ($BudgetChf -gt 0 -and (-not $CostCeilingChf -or $BudgetChf -lt [double]$CostCeilingChf)) { $CostCeilingChf = $BudgetChf }
}
$MissionCost = New-BKMissionCost -Pricing (Get-BKPricing -Root $ProjectRoot) -Model $EffectiveModel -CeilingChf $CostCeilingChf

Write-Host "ANTHROPIC ADAPTER | worker=$WorkerId | model=$EffectiveModel"

function Write-Result($Object) { $Object | ConvertTo-Json -Depth 10 -Compress }

. (Join-Path $ProjectRoot "core/ai/adapters/Adapter-Common.ps1")   # fonctions communes (connecteurs, texte, fichiers) : extraites le 2026-10-19


$PlainKey = $null
$ResponseText = $null; $ErrorDetail = $null; $ExitCode = 1
$ErrorBody = ""; $ErrorStatus = 0
$Response = $null

if (-not (Test-BKSecret -Name "anthropic")) {
    Write-Result ([ordered]@{ status="ERROR"; provider="anthropic"; model=$EffectiveModel; mode="SIMULATION"; api_call=$false; answer=""; error="CREDENTIAL_NOT_CONFIGURED" })
    exit 1
}

try {
    $PlainKey = Get-BKSecretValue -Name "anthropic"
    if ([string]::IsNullOrWhiteSpace($PlainKey)) { throw "CREDENTIAL_EMPTY" }

    $SystemPrompt = Get-WorkerSystemPrompt -WorkerId $WorkerId -ClientId $ClientId
    # Indice de capture de fichiers (2026-10-08) : si le modele produit un
    # livrable (Excel/Word/PDF/CSV/image) via code execution, il doit
    # l'ecrire dans le repertoire $OUTPUT_DIR de l'environnement d'execution
    # pour qu'il soit capture et propose au telechargement. Simple ajout de
    # chaine sur la variable locale (sans risque pour le chemin critique).
    if (-not [string]::IsNullOrWhiteSpace($SystemPrompt)) {
        $SystemPrompt = [string]$SystemPrompt + "`n`nSi tu produis un fichier livrable (Excel, Word, PDF, CSV, image) via l'outil d'execution de code, ecris-le ou copie-le dans le repertoire `$OUTPUT_DIR de l'environnement d'execution afin qu'il soit capture et mis a disposition pour telechargement."
    }
    $SystemBlocks = @(@{ type = "text"; text = [string]$SystemPrompt; cache_control = @{ type = "ephemeral" } })
    $ToolDef = Build-ConnectorToolDefinition -ClientId $ClientId
    # Outil "memory" : memoire durable et archive illimitee de CE client (Client-Memory.ps1) ; absent pour l'essai public.
    $MemoryToolDef = if (Get-BKMemoryDir -Root $ProjectRoot -ClientId $ClientId) { Get-BKMemoryToolDefinition } else { $null }
    $DelegationToolDef = Get-BKWorkerDelegationToolDefinition -CallerId $WorkerId -Root $ProjectRoot
    $Messages = [System.Collections.ArrayList]@()
    foreach ($Turn in (Get-BKRecentConversationTurns -Root $ProjectRoot -ClientId $ClientId -WorkerId $WorkerId)) {
        [void]$Messages.Add($Turn)
    }
    [void]$Messages.Add(@{ role = "user"; content = $Objective })

    # Recherche/lecture web reelles (2026-09-30, demande explicite de Kader :
    # "tous mes agents doivent etre capables de chercher... comme Claude Code
    # le fait"). Outils SERVEUR Anthropic (web_search/web_fetch) : Claude
    # decide seul quand les utiliser, l'execution se fait cote Anthropic dans
    # le MEME appel (stop_reason reste "end_turn", aucun aller-retour
    # supplementaire a gerer ici, verifie en direct le 2026-09-30). Toujours
    # disponibles, independamment des connecteurs metier actives par le
    # client — ce n'est pas un connecteur au sens Chloe, juste la capacite
    # de lire une page publique, deja implicitement couverte par "READ".
    # Code execution reel (2026-09-30, meme demande que web_search/web_fetch :
    # "les Workers doivent avoir tout dans leur code, comme Claude Code").
    # Outil SERVEUR lui aussi (resolu par Anthropic dans le meme appel),
    # mais necessite l'entete beta ci-dessous — verifie en direct.
    # Deux variantes d'outils + entetes (2026-10-08) :
    #   NEW (preferee) : code_execution_20250825, qui ne requiert PLUS
    #     l'entete beta 'code-execution-2025-05-22'.
    #   OLD (prod connue-bonne) : exactement la config d'avant
    #     (code_execution_20250522 + l'entete beta).
    # On tente NEW au premier POST ; si l'API la rejette (modele/compte),
    # on bascule sur OLD et on rejoue CE POST une seule fois. La variante
    # qui reussit ($Tools/$Headers) est reutilisee pour toute la boucle,
    # ce qui garantit que le chemin critique ne regresse jamais sous le
    # comportement d'aujourd'hui. Si les DEUX echouent, l'exception remonte
    # au catch principal (aucune erreur reelle n'est avalee).
    $ToolsNew = @(
        @{ type = "web_search_20250305"; name = "web_search"; max_uses = $WebMaxUses }
        @{ type = "web_fetch_20250910"; name = "web_fetch"; max_uses = $WebMaxUses }
        @{ type = "code_execution_20250825"; name = "code_execution" }
    )
    $ToolsOld = @(
        @{ type = "web_search_20250305"; name = "web_search"; max_uses = $WebMaxUses }
        @{ type = "web_fetch_20250910"; name = "web_fetch"; max_uses = $WebMaxUses }
        @{ type = "code_execution_20250522"; name = "code_execution" }
    )
    if ($ToolDef) { $ToolsNew += $ToolDef; $ToolsOld += $ToolDef }
    if ($MemoryToolDef) { $ToolsNew += $MemoryToolDef; $ToolsOld += $MemoryToolDef }
    if ($DelegationToolDef) {
        $ToolsNew += $DelegationToolDef; $ToolsOld += $DelegationToolDef
        $SystemBlocks[0].text += "`n`nTEAM WORKFLOW: When distinct specialist skills materially improve the result, assign self-contained subtasks to the available teammates with delegate_to_worker. You may use each teammate once, up to the offered limit. Give each the relevant context and a concrete deliverable; compare and integrate their results, report failures clearly, and continue with other teammates when one fails. Keep ownership of the main task; do not delegate the whole request."
    }

    $HeadersNew = @{
        "x-api-key" = $PlainKey; "anthropic-version" = "2023-06-01"
    }
    $HeadersOld = @{
        "x-api-key" = $PlainKey; "anthropic-version" = "2023-06-01"
        "anthropic-beta" = "code-execution-2025-05-22"
    }

    $Tools = $ToolsNew
    $Headers = $HeadersNew
    try {
        $BodyObj = [ordered]@{
            model = $EffectiveModel; max_tokens = 64000; system = $SystemBlocks; messages = $Messages; tools = $Tools
        }
        if ($UseEffort) { $BodyObj["output_config"] = @{ effort = [string]$LevelCfg.effort } }
        $Response = Invoke-RestMethod -Uri "https://api.anthropic.com/v1/messages" -Method Post `
            -Headers $Headers -ContentType "application/json; charset=utf-8" `
            -Body ([System.Text.Encoding]::UTF8.GetBytes(($BodyObj | ConvertTo-Json -Depth 10))) -TimeoutSec $CallTimeout
    }
    catch {
        # Repli UNIQUEMENT si l'API refuse la version d'outil (HTTP 400 qui parle d'outil / beta). Timeout, 429, 5xx,
        # contexte trop long... : on remonte l'erreur (sinon on paierait deux generations et ~480 s avant la boucle).
        $FallbackStatus = 0
        try { $FallbackStatus = [int]$_.Exception.Response.StatusCode } catch { }
        $FallbackText = ([string]$_.ErrorDetails.Message) + " " + ([string]$_.Exception.Message)
        if (-not ($FallbackStatus -eq 400 -and $FallbackText -match 'tool|beta|code_execution|web_fetch|web_search')) { throw }
        $Tools = $ToolsOld
        $Headers = $HeadersOld
        $BodyObj = [ordered]@{
            model = $EffectiveModel; max_tokens = 64000; system = $SystemBlocks; messages = $Messages; tools = $Tools
        }
        if ($UseEffort) { $BodyObj["output_config"] = @{ effort = [string]$LevelCfg.effort } }
        $Response = Invoke-RestMethod -Uri "https://api.anthropic.com/v1/messages" -Method Post `
            -Headers $Headers -ContentType "application/json; charset=utf-8" `
            -Body ([System.Text.Encoding]::UTF8.GetBytes(($BodyObj | ConvertTo-Json -Depth 10))) -TimeoutSec $CallTimeout
    }

    # Cout du premier appel (un POST refuse par l'API, comme le repli d'outil ci-dessus, n'est pas facture et n'est pas compte).
    Add-BKCallCost -Cost $MissionCost -Response $Response
    $LastNonEmptyText = Get-ResponseText -Resp $Response   # meilleure reponse obtenue jusqu'ici (arret au plafond de cout)

    # ---------------- BOUCLE AGENTIQUE (2026-09-30) ----------------
    # Avant : un SEUL aller-retour possible pour use_connector (le Worker
    # ne pouvait jamais enchainer deux actions dans la meme mission —
    # regarder un CRM PUIS agir dessus etait impossible). Demande
    # explicite de Kader : "les Workers doivent pouvoir tout faire en
    # autonomie... comme Claude Code", donc une vraie boucle, plafonnee
    # (MaxIterations) pour rester bornee en cout/latence — jamais
    # illimitee. web_search/web_fetch/code_execution restent geres cote
    # Anthropic a chaque tour (jamais un "tool_use" cote client) : cette
    # boucle ne s'occupe que de use_connector, le seul outil qui a besoin
    # de CE code pour s'executer.
    $ConnectorActionsList = @()
    $Delegations = @()
    $AllFileIds = @(Get-CodeExecFileIds -Resp $Response)
    $MaxIterations = if ($LevelCfg -and $LevelCfg.maxIterations) { [int]$LevelCfg.maxIterations } else { 8 }
    $Iteration = 0
    $StopLoop = $false
    $CostStopFrom = 0   # indice, dans $ConnectorActionsList, des actions du DERNIER tour (note d'arret au plafond de cout)

    while (($Response.stop_reason -eq "tool_use" -or $Response.stop_reason -eq "pause_turn") -and $Iteration -lt $MaxIterations -and -not $StopLoop -and (Get-Date) -lt $MissionDeadline) {
        $Iteration++
        $TurnActionsStart = $ConnectorActionsList.Count
        $ToolUses = @($Response.content | Where-Object { $_.type -eq "tool_use" })
        if ($ToolUses.Count -eq 0 -and $Response.stop_reason -ne "pause_turn") { break }   # pause_turn : on reprend le tour des outils serveur tel quel

        [void]$Messages.Add(@{ role = "assistant"; content = $Response.content })
        $ToolResults = @()

        foreach ($ToolUse in $ToolUses) {
            if ([string]$ToolUse.name -eq "delegate_to_worker") {
                try {
                    $Handoff = Invoke-BKWorkerDelegation -CallerId $WorkerId -WorkerId ([string]$ToolUse.input.worker) `
                        -Objective ([string]$ToolUse.input.objective) -Root $ProjectRoot
                    if ($Handoff.result) { $Delegations += $Handoff.result }
                    $ToolResults += @{ type = "tool_result"; tool_use_id = $ToolUse.id; content = [string]$Handoff.content; is_error = (-not [bool]$Handoff.ok) }
                }
                catch {
                    $ToolResults += @{ type = "tool_result"; tool_use_id = $ToolUse.id; content = "Passation refusee : $($_.Exception.Message)"; is_error = $true }
                }
                continue
            }
            if ([string]$ToolUse.name -eq "memory") {
                # Memoire du client : executee ici (lecture/ecriture de SON dossier uniquement), aucune validation humaine requise.
                $MemOut = Invoke-BKMemoryTool -Root $ProjectRoot -ClientId $ClientId -ToolInput $ToolUse.input
                $ToolResults += @{ type = "tool_result"; tool_use_id = $ToolUse.id; content = [string]$MemOut }
                continue
            }
            $ConnId = [string]$ToolUse.input.connectorId
            $Op     = [string]$ToolUse.input.operation
            $Reason = [string]$ToolUse.input.reason
            $OpParams = @{}
            if ($ToolUse.input.params) {
                $ToolUse.input.params.PSObject.Properties | ForEach-Object { $OpParams[$_.Name] = $_.Value }
            }

            # Lecture executee tout de suite ; ecriture JAMAIS executee ici (PENDING-ACTION-<TaskId>.json, confirmation explicite du client) sauf
            # pre-autorisation limitee aux vrais brouillons : toute la regle vit dans Invoke-BKConnectorToolCall (Connector-Tool.ps1), commune a tous les moteurs.
            $Gate = Invoke-BKConnectorToolCall -ClientId $ClientId -WorkerId $WorkerId -TaskId $TaskId -ConnId $ConnId -Op $Op -Reason $Reason -OpParams $OpParams
            $ConnectorActionsList += $Gate.Action
            $ToolResults += @{ type = "tool_result"; tool_use_id = $ToolUse.id; content = $Gate.Content }
            if ($Gate.Stop) { $StopLoop = $true }
        }

        if ($ToolResults.Count -gt 0) { [void]$Messages.Add(@{ role = "user"; content = $ToolResults }) }

        # PLAFOND DE COUT PAR MISSION (2026-10-12, etude de marche 4.1) : on ne lance pas l'appel suivant s'il fait depasser le
        # plafond du niveau. Les outils de ce tour sont deja traites ci-dessus : une action en attente de confirmation reste
        # ecrite sur disque et listee dans connector_actions. Resultat : meilleure reponse obtenue + note + cost_capped.
        if ($MissionCost.CeilingChf) {
            $NewChars = 0
            foreach ($TR in $ToolResults) { $NewChars += ([string]$TR.content).Length }
            foreach ($Blk in @($Response.content)) {   # resultats d'outils serveur (recherche web, code) : renvoyes dans le prompt suivant
                if ($Blk -and ([string]$Blk.type) -like '*_tool_result') { $NewChars += ($Blk | ConvertTo-Json -Depth 12 -Compress).Length }
            }
            $CostGate = Test-BKCostGate -Cost $MissionCost -NewChars $NewChars
            if ($CostGate.Stop) {
                $MissionCost.Capped = $true
                $MissionCost.CapReason = [string]$CostGate.Reason
                $CostStopFrom = $TurnActionsStart
                Write-Host ("COST CEILING | stop before call #" + ($MissionCost.Calls + 1) + " | " + $CostGate.Reason)
                break
            }
        }

        $BodyObjN = [ordered]@{
            model = $EffectiveModel; max_tokens = 64000; system = $SystemBlocks; messages = $Messages
            tools = $Tools
        }
        $ToolsNew = @($ToolsNew | Where-Object { [string]$_.name -ne "delegate_to_worker" })
        $ToolsOld = @($ToolsOld | Where-Object { [string]$_.name -ne "delegate_to_worker" })
        $NextDelegationTool = Get-BKWorkerDelegationToolDefinition -CallerId $WorkerId -Root $ProjectRoot
        if ($NextDelegationTool) { $ToolsNew += $NextDelegationTool; $ToolsOld += $NextDelegationTool }
        $Tools = if ($Headers.ContainsKey("anthropic-beta")) { $ToolsOld } else { $ToolsNew }
        $BodyObjN.tools = $Tools
        if ($UseEffort) { $BodyObjN["output_config"] = @{ effort = [string]$LevelCfg.effort } }
        $Response = Invoke-RestMethod -Uri "https://api.anthropic.com/v1/messages" -Method Post `
            -Headers $Headers -ContentType "application/json; charset=utf-8" `
            -Body ([System.Text.Encoding]::UTF8.GetBytes(($BodyObjN | ConvertTo-Json -Depth 10))) -TimeoutSec ([int][Math]::Max(30, [Math]::Min($CallTimeout, ($MissionDeadline - (Get-Date)).TotalSeconds)))
        $AllFileIds += @(Get-CodeExecFileIds -Resp $Response)
        Add-BKCallCost -Cost $MissionCost -Response $Response
        $TurnText = Get-ResponseText -Resp $Response
        if (-not [string]::IsNullOrWhiteSpace($TurnText)) { $LastNonEmptyText = $TurnText }
    }

    $ResponseText = Get-ResponseText -Resp $Response
    if ($MissionCost.Capped) {
        # Arret au plafond de cout : la meilleure reponse obtenue (celle du dernier tour, sinon la derniere non vide), puis une
        # note qui dit ce qu'il reste a faire. Les actions en attente restent valides (fichier PENDING-ACTION + connector_actions).
        if ([string]::IsNullOrWhiteSpace($ResponseText)) { $ResponseText = $LastNonEmptyText }
        $PendingForNote = @($ConnectorActionsList | Where-Object { $_.status -eq "PENDING_CONFIRMATION" })
        # Lectures du dernier tour dont le modele n'a jamais vu le resultat (les brouillons auto-approuves, eux, sont des actions faites).
        $UnusedReadsForNote = @($ConnectorActionsList | Select-Object -Skip $CostStopFrom | Where-Object { $_.executed -and (Test-ReadOnlyOperation -Operation ([string]$_.operation)) })
        $CostNote = Get-BKCostCapNote -PendingActions $PendingForNote -UnusedReads $UnusedReadsForNote -FileCount @($AllFileIds | Select-Object -Unique).Count
        $ResponseText = (([string]$ResponseText).Trim() + "`n`n" + $CostNote).Trim()
    }
    else {
        if ([string]::IsNullOrWhiteSpace($ResponseText) -and ($Response.stop_reason -eq "tool_use" -or $Response.stop_reason -eq "pause_turn")) {
            $ResponseText = "La mission a atteint sa duree ou son nombre d'etapes maximum avant de conclure. Ecrivez « continue » : je reprends exactement la ou je me suis arretee, avec ce qui est deja fait."
        }
        if ([string]::IsNullOrWhiteSpace($ResponseText) -and $ConnectorActionsList.Count -gt 0) {
            $LastPending = $ConnectorActionsList | Where-Object { $_.status -eq "PENDING_CONFIRMATION" } | Select-Object -Last 1
            if ($LastPending) {
                $ResponseText = "J'ai préparé une action réelle ($($LastPending.connectorId) — $($LastPending.operation)). Elle n'est PAS encore envoyée — confirmez-la depuis votre tableau de bord pour qu'elle parte réellement."
            }
        }
    }

    # ---------------- CAPTURE DES FICHIERS GENERES (2026-10-08) --------
    # Les Workers peuvent produire un livrable (Excel/Word/PDF/CSV/image) via code execution : les fichiers sont recuperes par
    # Save-BKCodeExecFiles (Adapter-Common.ps1) et deposes dans runtime/task-files/<TaskId>/. Jamais de throw depuis ce bloc :
    # la moindre erreur laisse $CapturedFiles tel quel et la mission se poursuit normalement.
    $CapturedFiles = @()
    $SkippedFiles = @()
    try {
        $Saved = Save-BKCodeExecFiles -FileIds $AllFileIds -PlainKey $PlainKey -DestDir (Join-Path (Join-Path $ProjectRoot "runtime/task-files") $TaskId) -PathPrefix $TaskId
        $CapturedFiles = @($Saved.Captured)
        $SkippedFiles = @($Saved.Skipped)
    }
    catch {
        # Jamais fatal : on conserve ce qui a ete capture jusqu'ici.
    }
    if ($SkippedFiles.Count -gt 0) {
        $ResponseText = ([string]$ResponseText).TrimEnd() + "`n`n(Attention : " + $SkippedFiles.Count + " fichier(s) non joint(s) car trop volumineux ou en trop grand nombre : " + (($SkippedFiles | Select-Object -First 5) -join ", ") + ".)"
    }

    $ExitCode = 0
}
catch {
    $ErrorDetail = $_.Exception.Message
    $ExitCode = 1
    # Corps de l'erreur HTTP et code (ajoutes le 2026-10-25) : « credit balance too low » n'est que dans le corps ; l'executeur de moteurs en a besoin
    # pour distinguer un credit epuise (moteur mis de cote) d'une simple erreur de requete. Le corps d'erreur de l'API ne contient jamais la cle.
    try { $ErrorBody = ([string]$_.ErrorDetails.Message); if ($ErrorBody.Length -gt 400) { $ErrorBody = $ErrorBody.Substring(0, 400) } } catch { }
    try { $ErrorStatus = [int]$_.Exception.Response.StatusCode } catch { }
}
finally {
    $PlainKey = $null
}

if ($ExitCode -eq 0) {
    $ResultObj = [ordered]@{
        status="SUCCESS"; provider="anthropic"; model=$EffectiveModel; mode="LLM"; api_call=$true
        client_id=$ClientId; project_id=$ProjectId; worker=$WorkerId.ToUpper(); task_id=$TaskId
        answer=$ResponseText; recommendations=@()
        files=@($CapturedFiles)
        # usage = jetons CUMULES sur tous les appels de la mission + cout estime (USD/CHF), plafond et drapeau cost_capped
        # (Mission-Cost.ps1) : le resume des couts du dashboard lit estimated_cost_usd.
        usage=(Get-BKCostUsageFields -Cost $MissionCost)
        cost_capped=[bool]$MissionCost.Capped
        next_action="Utiliser la reponse du fournisseur dans le traitement du Worker."
        security_status="VALID"; financial_actions=$false; external_actions=$false
        generated_at=(Get-Date).ToUniversalTime().ToString("o")
    }
    if ($ConnectorActionsList.Count -gt 0) {
        $ResultObj["connector_action"] = $ConnectorActionsList[0]
        $ResultObj["connector_actions"] = $ConnectorActionsList
    }
    if ($Delegations.Count -gt 0) { $ResultObj["delegations"] = @($Delegations) }
    # Memoire de conversation v2 : ce tour est ajoute au fil (client, Worker) pour que le prochain message s'en souvienne.
    Add-BKConversationTurn -Root $ProjectRoot -ClientId $ClientId -WorkerId $WorkerId -TaskId $TaskId -Request $Objective -Answer $ResponseText -Files $CapturedFiles -Actions $ConnectorActionsList -Delegations $Delegations
    Write-Result $ResultObj
    exit 0
}
else {
    # usage aussi en cas d'erreur (2026-10-26) : les appels deja factures AVANT l'echec (un premier tour d'outil, puis un delai, un 429 ou un credit epuise en
    # cours de mission) ont bel et bien coute ; l'executeur de moteurs les ajoute au registre de depense (plafond du proprietaire). Le chemin sans plan l'ignore.
    Write-Result ([ordered]@{ status="ERROR"; provider="anthropic"; model=$EffectiveModel; mode="LLM"; api_call=$true; answer=""; error=$ErrorDetail; error_body=[string]$ErrorBody; http_status=[int]$ErrorStatus
                              usage=$(if ($MissionCost) { Get-BKCostUsageFields -Cost $MissionCost } else { $null }) })
    exit 1
}
