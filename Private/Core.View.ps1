# =====================================================================================
#  View model
#
#  Everything the grid needs, computed WITHOUT touching WinForms. This exists so the
#  parts of the UI that can hold bugs - filtering, sorting, formatting, risk colouring -
#  are testable headlessly. The WinForms layer stays a thin binding over this.
# =====================================================================================

function Format-FoundryTokenCount {
    <#
    .SYNOPSIS
        Human-readable token counts. 1.2M reads better than 1234567 in a grid cell.
    #>
    [CmdletBinding()]
    param($Value)

    if ($null -eq $Value) { return '' }
    $n = [double]$Value
    if ($n -ge 1000000000) { return ('{0:N1}B' -f ($n / 1000000000)) }
    if ($n -ge 1000000)    { return ('{0:N1}M' -f ($n / 1000000)) }
    if ($n -ge 1000)       { return ('{0:N1}K' -f ($n / 1000)) }
    return ('{0:N0}' -f $n)
}

function Get-FoundryRiskRank {
    <# Sort order for risk, worst first. Used so the grid can sort meaningfully. #>
    [CmdletBinding()]
    param([string]$RiskLevel)

    switch ($RiskLevel) {
        'Retired'  { 0 }
        'Critical' { 1 }
        'Warning'  { 2 }
        'Unknown'  { 3 }
        'OK'       { 4 }
        default    { 5 }
    }
}

function ConvertTo-FoundryGridRow {
    <#
    .SYNOPSIS
        Flattens inventory rows into exactly the columns the grid shows.
    .DESCRIPTION
        The grid binds to these objects, so column order here IS column order on screen.
        The original inventory row is carried along in .Source so the edit dialog and the
        write cmdlets get the full object without a second lookup.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Inventory)

    $out = New-Object System.Collections.Generic.List[object]

    foreach ($r in @($Inventory)) {
        if ($null -eq $r) { continue }

        $retires = ''
        if ($r.RetiresOn) { $retires = ([datetime]$r.RetiresOn).ToString('yyyy-MM-dd') }

        # "in 14 d" is easier to act on at a glance than a date alone.
        $retireIn = ''
        if ($null -ne $r.DaysToRetirement) {
            $d = [int]$r.DaysToRetirement
            $retireIn = if ($d -lt 0) { "$([Math]::Abs($d)) d ago" } else { "$d d" }
        }

        $quota = ''
        if ($null -ne $r.QuotaUsedPercent) { $quota = ('{0:N1}%' -f [double]$r.QuotaUsedPercent) }

        $out.Add([PSCustomObject][ordered]@{
            Risk           = if ($r.RiskLevel) { [string]$r.RiskLevel } else { 'Unknown' }
            Deployment     = [string]$r.DeploymentName
            Model          = [string]$r.ModelName
            Version        = [string]$r.ModelVersion
            Type           = [string]$r.SkuName
            'TPM (k)'      = [int]$r.Capacity
            'Used'         = Format-FoundryTokenCount -Value $r.TokensUsed
            'Peak %'       = $quota
            Owner          = [string]$r.Owner
            'Cost centre'  = [string]$r.CostCenter
            Retires        = $retires
            'In'           = $retireIn
            Resource       = [string]$r.AccountName
            'Resource grp' = [string]$r.ResourceGroup
            Region         = [string]$r.Location
            Subscription   = [string]$r.SubscriptionName

            # not displayed - used for sorting, searching and the edit dialog.
            # Format is searchable so "anthropic" finds every Claude deployment even
            # though the provider is not a visible column.
            Format         = [string]$r.ModelFormat
            RiskRank       = Get-FoundryRiskRank -RiskLevel $r.RiskLevel
            Source         = $r
        }) | Out-Null
    }

    [object[]]$out
}

function Select-FoundryGridFilter {
    <#
    .SYNOPSIS
        Free-text filter across the columns a person would actually search.
    .DESCRIPTION
        Space-separated terms are ANDed, so "claude prod" finds Claude deployments on the
        prod resource. Matching is case-insensitive substring - deliberately not regex,
        because a stray bracket in a search box should not throw.
    .PARAMETER RiskOnly
        Show only rows that need attention (anything that is not OK).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Rows,
        [string]$Search = '',
        [switch]$RiskOnly
    )

    $result = @($Rows)

    if ($RiskOnly) {
        $result = @($result | Where-Object { $_.Risk -ne 'OK' })
    }

    if (-not [string]::IsNullOrWhiteSpace($Search)) {
        $terms = @($Search -split '\s+' | Where-Object { $_ })

        $result = @($result | Where-Object {
            $row = $_
            # Only the columns a person would search - not RiskRank or Source.
            $haystack = @(
                $row.Deployment, $row.Model, $row.Version, $row.Type, $row.Owner,
                $row.'Cost centre', $row.Resource, $row.'Resource grp', $row.Region,
                $row.Subscription, $row.Risk, $row.Format
            ) -join ' '

            $allMatch = $true
            foreach ($t in $terms) {
                if ($haystack.IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
                    $allMatch = $false
                    break
                }
            }
            $allMatch
        })
    }

    [object[]]$result
}

function Get-FoundryGridSummary {
    <#
    .SYNOPSIS
        The one-line status under the grid.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$AllRows,
        [Parameter(Mandatory = $true)]$VisibleRows,
        [datetime]$RefreshedAt
    )

    $all = @($AllRows)
    $vis = @($VisibleRows)

    $crit = @($all | Where-Object { $_.Risk -in @('Critical', 'Retired') }).Count
    $warn = @($all | Where-Object { $_.Risk -eq 'Warning' }).Count
    $unowned = @($all | Where-Object { [string]::IsNullOrWhiteSpace($_.Owner) }).Count
    $tpm = ($all | Measure-Object -Property 'TPM (k)' -Sum).Sum

    $parts = New-Object System.Collections.Generic.List[string]
    if ($vis.Count -ne $all.Count) { $parts.Add("$($vis.Count) of $($all.Count) deployments") | Out-Null }
    else { $parts.Add("$($all.Count) deployments") | Out-Null }

    if ($crit -gt 0)    { $parts.Add("$crit critical") | Out-Null }
    if ($warn -gt 0)    { $parts.Add("$warn warning") | Out-Null }
    if ($unowned -gt 0) { $parts.Add("$unowned unowned") | Out-Null }
    if ($tpm)           { $parts.Add("$tpm k TPM allocated") | Out-Null }
    if ($RefreshedAt)   { $parts.Add("refreshed $($RefreshedAt.ToString('HH:mm:ss'))") | Out-Null }

    $parts -join '  |  '
}
