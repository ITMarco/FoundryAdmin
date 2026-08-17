function Get-FoundryHealthReport {
    <#
    .SYNOPSIS
        One-shot tenant health check: retirement risk, throttling headroom, governance gaps.

    .DESCRIPTION
        Designed to run unattended on a schedule. Returns an object, writes optional CSV /
        HTML, and sets $LASTEXITCODE-friendly counts so a scheduled task can act on the
        result without parsing text.

        This is the answer to "warn me before a model is deprecated" and "warn me when
        tokens run low", in the simplest form that actually works: no state, no database,
        run it daily and read the output.

    .PARAMETER WarnDays
        Days before retirement to start warning. Defaults to 30, per requirement.

    .PARAMETER OutputPath
        Folder for report files. Files are timestamped.

    .PARAMETER AsHtml
        Also write a self-contained HTML report, suitable for mailing.

    .EXAMPLE
        # Daily scheduled check
        $r = Get-FoundryHealthReport -OutputPath C:\Reports -AsHtml
        if ($r.Critical -gt 0) { exit 2 } elseif ($r.Warning -gt 0) { exit 1 }
    #>
    [CmdletBinding()]
    param(
        $Context,
        [string]$TenantId,
        [string[]]$SubscriptionId,
        [int]$WarnDays = 30,
        [int]$CriticalDays = 7,
        [int]$UsageHours = 168,
        [double]$QuotaWarnPercent = 75,
        [double]$QuotaCriticalPercent = 90,
        [string]$OutputPath,
        [switch]$AsHtml,
        [switch]$IncludeInfo,
        [switch]$SkipUsage,
        $Cancellation,
        [scriptblock]$Progress
    )

    if (-not $Context) { $Context = Get-AzContext }
    if (-not $Context) { throw 'Not signed in. Run Connect-AzAccount first.' }

    $started = [DateTime]::Now

    $inv = Get-FoundryInventory -Context $Context -TenantId $TenantId -SubscriptionId $SubscriptionId `
                -IncludeRisk -IncludeUsage:(-not $SkipUsage) -UsageHours $UsageHours `
                -WarnDays $WarnDays -Cancellation $Cancellation -Progress $Progress

    $alerts = Get-FoundryAlert -Inventory $inv -WarnDays $WarnDays -CriticalDays $CriticalDays `
                -QuotaWarnPercent $QuotaWarnPercent -QuotaCriticalPercent $QuotaCriticalPercent `
                -IncludeInfo:$IncludeInfo

    $report = [PSCustomObject]@{
        GeneratedAt  = $started
        Duration     = [DateTime]::Now - $started
        Deployments  = @($inv).Count
        Alerts       = @($alerts)
        Critical     = @($alerts | Where-Object Severity -eq 'Critical').Count
        Warning      = @($alerts | Where-Object Severity -eq 'Warning').Count
        Info         = @($alerts | Where-Object Severity -eq 'Info').Count
        Retiring     = @($inv | Where-Object { $null -ne $_.DaysToRetirement -and $_.DaysToRetirement -le $WarnDays }).Count
        Unowned      = @($inv | Where-Object { [string]::IsNullOrWhiteSpace($_.Owner) }).Count
        Inventory    = @($inv)
        InventoryCsv = $null
        AlertCsv     = $null
        HtmlPath     = $null
    }

    if ($OutputPath) {
        if (-not (Test-Path -LiteralPath $OutputPath)) {
            New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
        }
        $stamp = $started.ToString('yyyyMMdd-HHmmss')

        $report.InventoryCsv = Join-Path $OutputPath "foundry-inventory-$stamp.csv"
        Export-FoundryInventory -Inventory $inv -Path $report.InventoryCsv | Out-Null

        $report.AlertCsv = Join-Path $OutputPath "foundry-alerts-$stamp.csv"
        Export-FoundryAlert -Alerts $alerts -Path $report.AlertCsv | Out-Null

        if ($AsHtml) {
            $report.HtmlPath = Join-Path $OutputPath "foundry-health-$stamp.html"
            ConvertTo-FoundryHtmlReport -Report $report -Path $report.HtmlPath
        }
    }

    Write-FoundryLog -Level $(if ($report.Critical -gt 0) { 'ERROR' } elseif ($report.Warning -gt 0) { 'WARN' } else { 'OK' }) `
        -Message ("Health report: {0} deployment(s), {1} critical, {2} warning, {3} retiring within {4} days, {5} unowned." -f `
            $report.Deployments, $report.Critical, $report.Warning, $report.Retiring, $WarnDays, $report.Unowned) | Out-Null

    $report
}

function ConvertTo-FoundryHtmlReport {
    <#
    .SYNOPSIS
        Self-contained HTML summary - inline CSS only, safe to email.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Report,
        [Parameter(Mandatory = $true)][string]$Path
    )

    function Get-HtmlEncoded {
        param([string]$s)
        if ($null -eq $s) { return '' }
        $s.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
    }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8"><title>Foundry health report</title><style>')
    [void]$sb.AppendLine('body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#1b1b1b;background:#fff}')
    [void]$sb.AppendLine('h1{font-size:20px;margin:0 0 4px} .sub{color:#666;font-size:12px;margin-bottom:20px}')
    [void]$sb.AppendLine('.cards{display:flex;gap:12px;flex-wrap:wrap;margin-bottom:24px}')
    [void]$sb.AppendLine('.card{border:1px solid #e0e0e0;border-radius:8px;padding:12px 16px;min-width:120px}')
    [void]$sb.AppendLine('.card .n{font-size:26px;font-weight:600} .card .l{font-size:11px;color:#666;text-transform:uppercase}')
    [void]$sb.AppendLine('.crit{color:#b3261e} .warn{color:#8a6100} .ok{color:#1a6b34}')
    [void]$sb.AppendLine('table{border-collapse:collapse;width:100%;font-size:12px}')
    [void]$sb.AppendLine('th{text-align:left;background:#f3f3f3;padding:8px;border-bottom:2px solid #ddd}')
    [void]$sb.AppendLine('td{padding:7px 8px;border-bottom:1px solid #eee;vertical-align:top}')
    [void]$sb.AppendLine('tr:nth-child(even) td{background:#fafafa}')
    [void]$sb.AppendLine('.pill{display:inline-block;padding:2px 8px;border-radius:10px;font-size:11px;font-weight:600}')
    [void]$sb.AppendLine('.pill.Critical{background:#fce8e6;color:#b3261e}.pill.Warning{background:#fff4e0;color:#8a6100}.pill.Info{background:#eef2f7;color:#33507a}')
    [void]$sb.AppendLine('</style></head><body>')

    [void]$sb.AppendLine("<h1>Microsoft Foundry health report</h1>")
    [void]$sb.AppendLine("<div class='sub'>Generated $($Report.GeneratedAt.ToString('yyyy-MM-dd HH:mm')) &middot; $($Report.Deployments) deployment(s) scanned</div>")

    [void]$sb.AppendLine('<div class="cards">')
    [void]$sb.AppendLine("<div class='card'><div class='n crit'>$($Report.Critical)</div><div class='l'>Critical</div></div>")
    [void]$sb.AppendLine("<div class='card'><div class='n warn'>$($Report.Warning)</div><div class='l'>Warning</div></div>")
    [void]$sb.AppendLine("<div class='card'><div class='n'>$($Report.Retiring)</div><div class='l'>Retiring soon</div></div>")
    [void]$sb.AppendLine("<div class='card'><div class='n'>$($Report.Unowned)</div><div class='l'>No owner</div></div>")
    [void]$sb.AppendLine("<div class='card'><div class='n'>$($Report.Deployments)</div><div class='l'>Deployments</div></div>")
    [void]$sb.AppendLine('</div>')

    if (@($Report.Alerts).Count -eq 0) {
        [void]$sb.AppendLine("<p class='ok'><strong>No issues found.</strong></p>")
    }
    else {
        [void]$sb.AppendLine('<table><tr><th>Severity</th><th>Category</th><th>Deployment</th><th>Owner</th><th>Issue</th><th>Action</th></tr>')
        foreach ($a in $Report.Alerts) {
            [void]$sb.AppendLine(('<tr><td><span class="pill {0}">{0}</span></td><td>{1}</td><td>{2}<br><span style="color:#888">{3}</span></td><td>{4}</td><td>{5}</td><td>{6}</td></tr>' -f `
                (Get-HtmlEncoded $a.Severity), (Get-HtmlEncoded $a.Category),
                (Get-HtmlEncoded $a.DeploymentName), (Get-HtmlEncoded $a.AccountName),
                (Get-HtmlEncoded $(if ($a.Owner) { $a.Owner } else { 'unassigned' })),
                (Get-HtmlEncoded $a.Message), (Get-HtmlEncoded $a.Action)))
        }
        [void]$sb.AppendLine('</table>')
    }

    [void]$sb.AppendLine('</body></html>')
    $sb.ToString() | Set-Content -LiteralPath $Path -Encoding UTF8
    Write-FoundryLog -Message "HTML report written to $Path" -Level OK | Out-Null
}
