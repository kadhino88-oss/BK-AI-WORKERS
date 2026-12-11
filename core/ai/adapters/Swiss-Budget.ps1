# Internal Swiss provider budget, CHF, UTC. Reservations are never refunded
# automatically: ambiguous network outcomes must remain charged.
function Reserve-BKSwissBudget {
    param([Parameter(Mandatory)][decimal]$UpperBoundChf,
          [Parameter(Mandatory)][string]$StateDir)
    if ($UpperBoundChf -le 0 -or $UpperBoundChf -gt 5) { throw "SWISS_COST_UNKNOWN_OR_EXCESSIVE" }
    $Path = Join-Path $StateDir "swiss-reservations.json"
    Invoke-BKStateLocked {
        $Month = [DateTime]::UtcNow.ToString("yyyy-MM")
        # Provision the ledger explicitly after reconciling provider spend.
        # A missing ledger must never silently reset the spending ceiling.
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "SWISS_LEDGER_NOT_INITIALIZED" }
        $Ledger = @{}
        if (Test-Path -LiteralPath $Path) {
            $Ledger = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
            if ($null -eq $Ledger -or $Ledger -isnot [System.Collections.IDictionary]) { throw "SWISS_LEDGER_INVALID" }
        }
        $Used = [decimal]0
        if ($Ledger.Contains($Month)) {
            $Value = $Ledger[$Month]
            if ($null -eq $Value -or $Value -is [bool] -or $Value -is [string] -or $Value -is [System.Collections.IEnumerable]) { throw "SWISS_LEDGER_INVALID" }
            $Used = [decimal]$Value
            if ($Used -lt 0 -or $Used -gt 5) { throw "SWISS_LEDGER_INVALID" }
        }
        if (($Used + $UpperBoundChf) -gt 5) { throw "SWISS_MONTHLY_CEILING" }
        $Ledger[$Month] = $Used + $UpperBoundChf
        Write-BKStateFileAtomic -Path $Path -Content ($Ledger | ConvertTo-Json -Depth 5 -Compress) -ErrorAction Stop
        return $true
    }
}
