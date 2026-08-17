# =====================================================================================
#  Token usage - Azure Monitor metrics
#
#  IMPORTANT, and the single most misunderstood thing about Azure OpenAI billing:
#
#    TPM quota is a RATE LIMIT (tokens per minute), not a pool that depletes.
#    You do not "run out" of tokens at the end of a month - you get throttled with a 429
#    the moment your per-minute rate exceeds the deployment's capacity.
#
#  So "running low" has two useful meanings, and this module reports both:
#    * Consumption  - total tokens over a window. Cost/chargeback question.
#    * Headroom     - observed peak tokens-per-minute against the deployment's TPM
#                     ceiling. Throttling-risk question. THIS is the one that pages you.
#
#  Metrics are retained 93 days. Anything longer needs a diagnostic setting exporting to
#  Log Analytics, which Test-FoundryDiagnosticSetting reports on.
# =====================================================================================

$script:MetricsApiVersion = '2018-01-01'

function Get-FoundryTokenUsage {
    <#
    .SYNOPSIS
        Token consumption and peak TPM per deployment for one account.
    .DESCRIPTION
        One metrics call per account (not per deployment) - the ModelDeploymentName
        dimension splits the result, which keeps the call count down by an order of
        magnitude on busy accounts.
    .PARAMETER Hours
        Look-back window. Azure Monitor keeps 93 days (2232 hours).
    .OUTPUTS
        Hashtable keyed by deployment name -> usage detail.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)][string]$AccountResourceId,
        [int]$Hours = 24,
        $Cancellation
    )

    $result = New-Object 'System.Collections.Hashtable' ([StringComparer]::OrdinalIgnoreCase)

    if ($Hours -gt 2232) {
        Write-FoundryLog -Message "Requested $Hours h exceeds Azure Monitor's 93-day retention; clamping." -Level WARN | Out-Null
        $Hours = 2232
    }

    $end = [DateTime]::UtcNow
    $start = $end.AddHours(-$Hours)
    $timespan = '{0}/{1}' -f $start.ToString('yyyy-MM-ddTHH:mm:ssZ'), $end.ToString('yyyy-MM-ddTHH:mm:ssZ')

    # Grain drives both accuracy and response size. For peak-TPM we want PT1M, but a
    # 30-day window at PT1M is 43k points per series - far too much. Scale the grain to
    # the window and be explicit that peak TPM is only meaningful at fine grain.
    $interval = if ($Hours -le 6)   { 'PT1M' }
                elseif ($Hours -le 48)  { 'PT5M' }
                elseif ($Hours -le 240) { 'PT1H' }
                else { 'PT6H' }

    $metricNames = 'ProcessedPromptTokens,GeneratedTokens'
    $path = "$AccountResourceId/providers/Microsoft.Insights/metrics" +
            "?api-version=$($script:MetricsApiVersion)" +
            "&metricnames=$metricNames" +
            "&timespan=$timespan" +
            "&interval=$interval" +
            "&aggregation=Total" +
            "&`$filter=ModelDeploymentName eq '*'"

    $r = Invoke-FoundryRest -Path $path -Method GET -Context $Context -Cancellation $Cancellation -MaxAttempts 3

    if (-not $r.Success) {
        # Missing Monitor rights is common and must not break the inventory - the grid
        # simply shows usage as unavailable.
        Write-FoundryLog -Message "No usage metrics for $AccountResourceId (HTTP $($r.StatusCode)). Needs Monitoring Reader." -Level WARN | Out-Null
        return $result
    }

    $minutesPerBucket = switch ($interval) {
        'PT1M' { 1 } 'PT5M' { 5 } 'PT1H' { 60 } 'PT6H' { 360 } default { 1 }
    }

    foreach ($metric in @($r.Json.value)) {
        $metricName = [string]$metric.name.value

        foreach ($series in @($metric.timeseries)) {
            $depName = $null
            foreach ($mv in @($series.metadatavalues)) {
                if ($mv.name.value -eq 'ModelDeploymentName') { $depName = [string]$mv.value; break }
            }
            if (-not $depName) { continue }

            if (-not $result.ContainsKey($depName)) {
                $result[$depName] = [PSCustomObject]@{
                    DeploymentName = $depName
                    PromptTokens   = [int64]0
                    CompletionTokens = [int64]0
                    TotalTokens    = [int64]0
                    PeakBucketTokens = [int64]0
                    PeakTpm        = [double]0
                    WindowHours    = $Hours
                    Interval       = $interval
                }
            }

            $entry = $result[$depName]
            foreach ($pt in @($series.data)) {
                $val = 0
                if ($null -ne $pt.total) { $val = [int64]$pt.total }
                if ($val -le 0) { continue }

                if ($metricName -eq 'ProcessedPromptTokens') { $entry.PromptTokens += $val }
                elseif ($metricName -eq 'GeneratedTokens')   { $entry.CompletionTokens += $val }

                if ($val -gt $entry.PeakBucketTokens) { $entry.PeakBucketTokens = $val }
            }

            $entry.TotalTokens = $entry.PromptTokens + $entry.CompletionTokens
            # Average TPM across the busiest bucket. At PT1M this is a true peak; at coarser
            # grain it is an average over the bucket and therefore UNDERSTATES real peaks.
            $entry.PeakTpm = [Math]::Round($entry.PeakBucketTokens / [double]$minutesPerBucket, 1)
        }
    }

    $result
}

function Add-FoundryUsageToInventory {
    <#
    .SYNOPSIS
        Fills TokensUsed / PeakTpmObserved / QuotaUsedPercent on inventory rows.
    .DESCRIPTION
        Groups rows by account so each account costs exactly one metrics call.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Inventory,
        [int]$Hours = 24,
        $Cancellation,
        [scriptblock]$Progress
    )

    $rows = @($Inventory)
    if ($rows.Count -eq 0) { return ,[object[]]$rows }

    $byAccount = $rows | Group-Object AccountId
    $i = 0
    $total = @($byAccount).Count

    foreach ($grp in $byAccount) {
        $i++
        if (Test-FoundryCancelled -Cancellation $Cancellation) {
            Write-FoundryLog -Message "Usage collection cancelled after $i of $total account(s)." -Level WARN | Out-Null
            break
        }
        if ($Progress) { & $Progress "Reading token usage ($i of $total)..." }

        $accountId = $grp.Name
        if ([string]::IsNullOrWhiteSpace($accountId)) { continue }

        $usage = Get-FoundryTokenUsage -Context $Context -AccountResourceId $accountId -Hours $Hours -Cancellation $Cancellation

        foreach ($row in $grp.Group) {
            $u = $usage[$row.DeploymentName]
            if ($null -eq $u) {
                $row.TokensUsed = $null
                $row.UsageWindow = "${Hours}h"
                continue
            }

            $row.TokensUsed      = $u.TotalTokens
            $row.PeakTpmObserved = $u.PeakTpm
            $row.UsageWindow     = "${Hours}h"

            # Capacity is expressed in thousands of TPM for standard deployment types.
            if ($row.Capacity -gt 0) {
                $ceilingTpm = [double]$row.Capacity * 1000.0
                if ($ceilingTpm -gt 0) {
                    $row.QuotaUsedPercent = [Math]::Round(($u.PeakTpm / $ceilingTpm) * 100.0, 1)
                }
            }
        }
    }

    ,[object[]]$rows
}

function Test-FoundryDiagnosticSetting {
    <#
    .SYNOPSIS
        Reports whether an account exports metrics/logs anywhere.
    .DESCRIPTION
        Without a diagnostic setting, 93 days is a hard ceiling on usage history. Teams
        that care about year-on-year reporting need to know this BEFORE the data ages out.
    #>
    [CmdletBinding()]
    param($Context, [Parameter(Mandatory = $true)][string]$AccountResourceId, $Cancellation)

    $r = Invoke-FoundryRest -Path "$AccountResourceId/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" `
                            -Method GET -Context $Context -Cancellation $Cancellation -MaxAttempts 2

    if (-not $r.Success) {
        return [PSCustomObject]@{ HasExport = $null; Detail = "Unknown (HTTP $($r.StatusCode))" }
    }

    $settings = @($r.Json.value)
    if ($settings.Count -eq 0) {
        return [PSCustomObject]@{ HasExport = $false; Detail = 'None - usage history limited to 93 days' }
    }

    $targets = foreach ($s in $settings) {
        if ($s.properties.workspaceId)      { 'Log Analytics' }
        elseif ($s.properties.storageAccountId) { 'Storage' }
        elseif ($s.properties.eventHubAuthorizationRuleId) { 'Event Hub' }
    }

    [PSCustomObject]@{
        HasExport = $true
        Detail    = (@($targets | Select-Object -Unique) -join ', ')
    }
}
