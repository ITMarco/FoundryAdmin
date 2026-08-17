# =====================================================================================
#  Risk and alerting
#
#  Two independent risk axes, deliberately not merged into one score:
#
#    RETIREMENT - the model is going away on a known date. Time-based, certain, and
#                 completely preventable. Warn 30 days ahead (configurable).
#
#    THROTTLING - observed peak TPM is approaching the deployment's TPM ceiling. Rate
#                 based, probabilistic. This is the real meaning of "running out of
#                 tokens": not a depleting pool, but 429s under load.
#
#  Both are computed from data already gathered, so producing alerts costs nothing extra.
# =====================================================================================

function Add-FoundryRiskToInventory {
    <#
    .SYNOPSIS
        Annotates inventory rows with lifecycle status, retirement date and a risk level.
    .PARAMETER Catalog
        Per-region model catalog, keyed "region|format|name|version" - see Get-FoundryModelIndex.
    .PARAMETER WarnDays
        Days before retirement at which a deployment becomes 'Warning'.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Inventory,
        [Parameter(Mandatory = $true)]$Catalog,
        [int]$WarnDays = 30,
        [int]$CriticalDays = 7,
        [datetime]$Now = [DateTime]::Now
    )

    foreach ($row in @($Inventory)) {
        $key = '{0}|{1}|{2}|{3}' -f $row.Location, $row.ModelFormat, $row.ModelName, $row.ModelVersion
        $entry = $Catalog[$key]

        if ($null -eq $entry) {
            # Version-agnostic fallback: the deployment may pin a version the catalog no
            # longer advertises, which is itself a signal worth surfacing.
            $looseKey = '{0}|{1}|{2}' -f $row.Location, $row.ModelFormat, $row.ModelName
            $entry = $Catalog[$looseKey]
            if ($null -eq $entry) {
                $row.LifecycleStatus = 'Unknown'
                $row.RiskLevel = 'Unknown'
                continue
            }
            $row.LifecycleStatus = "$([string]$entry.LifecycleStatus) (version not in catalog)"
        }
        else {
            $row.LifecycleStatus = [string]$entry.LifecycleStatus
        }

        $row.RetiresOn = $entry.RetiresOn

        if ($entry.RetiresOn) {
            $days = [int][Math]::Floor(($entry.RetiresOn - $Now).TotalDays)
            $row.DaysToRetirement = $days

            if ($days -lt 0)                   { $row.RiskLevel = 'Retired' }
            elseif ($days -le $CriticalDays)   { $row.RiskLevel = 'Critical' }
            elseif ($days -le $WarnDays)       { $row.RiskLevel = 'Warning' }
            else                               { $row.RiskLevel = 'OK' }
        }
        else {
            $row.DaysToRetirement = $null
            $row.RiskLevel = if ($row.LifecycleStatus -match 'Deprecat') { 'Warning' } else { 'OK' }
        }
    }

    ,[object[]]@($Inventory)
}

function Get-FoundryAlert {
    <#
    .SYNOPSIS
        Turns an annotated inventory into a flat list of actionable alerts.
    .DESCRIPTION
        Deliberately returns objects, not text, so the same function feeds the GUI, a CSV,
        an email body, or a scheduled task's exit code.
    .PARAMETER QuotaWarnPercent
        Peak TPM as a percentage of the deployment ceiling at which to warn.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Inventory,
        [int]$WarnDays = 30,
        [int]$CriticalDays = 7,
        [double]$QuotaWarnPercent = 75,
        [double]$QuotaCriticalPercent = 90,
        [switch]$IncludeInfo
    )

    $alerts = New-Object System.Collections.Generic.List[object]

    foreach ($row in @($Inventory)) {

        # ---- retirement -------------------------------------------------------------
        if ($null -ne $row.DaysToRetirement) {
            $d = [int]$row.DaysToRetirement
            $sev = $null
            if ($d -lt 0)                 { $sev = 'Critical' }
            elseif ($d -le $CriticalDays) { $sev = 'Critical' }
            elseif ($d -le $WarnDays)     { $sev = 'Warning' }

            if ($sev) {
                $when = if ($d -lt 0) { "$([Math]::Abs($d)) day(s) AGO" } else { "in $d day(s)" }
                $alerts.Add([PSCustomObject]@{
                    Severity       = $sev
                    Category       = 'Retirement'
                    DeploymentName = $row.DeploymentName
                    AccountName    = $row.AccountName
                    SubscriptionId = $row.SubscriptionId
                    ResourceGroup  = $row.ResourceGroup
                    Owner          = $row.Owner
                    CostCenter     = $row.CostCenter
                    Message        = "Model '$($row.ModelName)' v$($row.ModelVersion) retires $when ($(if ($row.RetiresOn) { ([datetime]$row.RetiresOn).ToString('yyyy-MM-dd') } else { 'date unknown' }))."
                    Action         = "Redeploy '$($row.DeploymentName)' onto a current model version."
                    Detail         = "Lifecycle: $($row.LifecycleStatus)"
                }) | Out-Null
            }
        }
        elseif ($row.LifecycleStatus -match 'Deprecat') {
            $alerts.Add([PSCustomObject]@{
                Severity       = 'Warning'
                Category       = 'Retirement'
                DeploymentName = $row.DeploymentName
                AccountName    = $row.AccountName
                SubscriptionId = $row.SubscriptionId
                ResourceGroup  = $row.ResourceGroup
                Owner          = $row.Owner
                CostCenter     = $row.CostCenter
                Message        = "Model '$($row.ModelName)' is marked $($row.LifecycleStatus) with no published retirement date."
                Action         = "Plan a migration for '$($row.DeploymentName)'."
                Detail         = ''
            }) | Out-Null
        }

        # ---- throttling headroom ----------------------------------------------------
        if ($null -ne $row.QuotaUsedPercent) {
            $p = [double]$row.QuotaUsedPercent
            $sev = $null
            if ($p -ge $QuotaCriticalPercent)  { $sev = 'Critical' }
            elseif ($p -ge $QuotaWarnPercent)  { $sev = 'Warning' }

            if ($sev) {
                $alerts.Add([PSCustomObject]@{
                    Severity       = $sev
                    Category       = 'Throttling'
                    DeploymentName = $row.DeploymentName
                    AccountName    = $row.AccountName
                    SubscriptionId = $row.SubscriptionId
                    ResourceGroup  = $row.ResourceGroup
                    Owner          = $row.Owner
                    CostCenter     = $row.CostCenter
                    Message        = "Peak throughput reached $p% of the $($row.Capacity)k TPM ceiling over the last $($row.UsageWindow)."
                    Action         = "Raise capacity for '$($row.DeploymentName)' or spread load; requests are at risk of HTTP 429."
                    Detail         = "Observed peak $($row.PeakTpmObserved) TPM"
                }) | Out-Null
            }
        }

        # ---- hygiene ----------------------------------------------------------------
        if ([string]::IsNullOrWhiteSpace($row.Owner)) {
            $alerts.Add([PSCustomObject]@{
                Severity       = 'Info'
                Category       = 'Governance'
                DeploymentName = $row.DeploymentName
                AccountName    = $row.AccountName
                SubscriptionId = $row.SubscriptionId
                ResourceGroup  = $row.ResourceGroup
                Owner          = ''
                CostCenter     = $row.CostCenter
                Message        = "No Owner tag - nobody is accountable for this deployment."
                Action         = "Set an Owner tag on '$($row.DeploymentName)' or its account."
                Detail         = ''
            }) | Out-Null
        }

        if ([string]::IsNullOrWhiteSpace($row.CostCenter)) {
            $alerts.Add([PSCustomObject]@{
                Severity       = 'Info'
                Category       = 'Governance'
                DeploymentName = $row.DeploymentName
                AccountName    = $row.AccountName
                SubscriptionId = $row.SubscriptionId
                ResourceGroup  = $row.ResourceGroup
                Owner          = $row.Owner
                CostCenter     = ''
                Message        = "No CostCenter tag - spend cannot be attributed."
                Action         = "Set a CostCenter tag on '$($row.DeploymentName)' or its account."
                Detail         = ''
            }) | Out-Null
        }
    }

    $out = if ($IncludeInfo) { $alerts } else { $alerts | Where-Object { $_.Severity -ne 'Info' } }

    # Critical first - a scheduled run should lead with what is on fire.
    $order = @{ 'Critical' = 0; 'Warning' = 1; 'Info' = 2 }
    ,[object[]]@($out | Sort-Object @{ Expression = { $order[$_.Severity] } }, Category, DeploymentName)
}
