function Get-FoundryInventory {
    <#
    .SYNOPSIS
        Tenant-wide inventory of every Foundry / Azure OpenAI model deployment.

    .DESCRIPTION
        Walks subscriptions -> AI accounts -> deployments, then optionally enriches with
        model lifecycle data (retirement risk) and Azure Monitor token usage.

        Every stage is cancellable and every stage degrades: missing Monitor rights costs
        you the usage columns, not the inventory.

    .PARAMETER IncludeUsage
        Adds token consumption and peak-TPM headroom. Costs one Monitor call per account.

    .PARAMETER UsageHours
        Look-back window for usage. Azure Monitor retains 93 days (2232 hours).

    .PARAMETER IncludeRisk
        Adds lifecycle status, retirement date and risk level. Costs one catalog call per
        (subscription, region) pair in use.

    .PARAMETER SubscriptionId
        Limit the scan. Omit to scan every subscription the account can see.

    .EXAMPLE
        Get-FoundryInventory -IncludeRisk -IncludeUsage -UsageHours 168

    .EXAMPLE
        $cancel = New-FoundryCancellation
        Get-FoundryInventory -Cancellation $cancel
    #>
    [CmdletBinding()]
    param(
        $Context,
        [string]$TenantId,
        [string[]]$SubscriptionId,
        [switch]$IncludeRisk,
        [switch]$IncludeUsage,
        [int]$UsageHours = 24,
        [int]$WarnDays = 30,
        $Cancellation,
        [scriptblock]$Progress
    )

    if (-not $Context) { $Context = Get-AzContext }
    if (-not $Context) { throw 'Not signed in. Run Connect-AzAccount first.' }

    # NOTE the deliberately distinct variable name. PowerShell scriptblocks resolve free
    # variables through the DYNAMIC scope chain at invocation time, not the defining scope.
    # This wrapper is passed down as -Progress to helpers whose own parameter is also named
    # $Progress - so a naive "if ($Progress) { & $Progress $msg }" inside it would resolve
    # $Progress to the callee's parameter, which is this very scriptblock, and recurse
    # forever. Capturing it under a name nothing downstream uses breaks that cycle.
    $callerProgress = $Progress
    $report = {
        param($msg)
        Write-FoundryLog -Message $msg -Level INFO | Out-Null
        if ($callerProgress) { & $callerProgress $msg }
    }.GetNewClosure()

    $sw = [Diagnostics.Stopwatch]::StartNew()
    Reset-FoundryRestStats

    # ---- subscriptions ---------------------------------------------------------------
    & $report 'Enumerating subscriptions...'
    $subs = Get-FoundrySubscriptionList -Context $Context -TenantId $TenantId -Cancellation $Cancellation

    if ($SubscriptionId) {
        $wanted = @($SubscriptionId)
        $subs = @($subs | Where-Object { $wanted -contains $_.SubscriptionId })
    }

    if (@($subs).Count -eq 0) {
        Write-FoundryLog -Message 'No subscriptions in scope.' -Level WARN | Out-Null
        return ,[object[]]@()
    }
    & $report "Scanning $(@($subs).Count) subscription(s)."

    $subName = @{}
    foreach ($s in $subs) { $subName[$s.SubscriptionId] = $s.Name }

    # ---- accounts ---------------------------------------------------------------------
    $accounts = Get-FoundryAccountList -Context $Context `
                    -SubscriptionIds @($subs.SubscriptionId) `
                    -Cancellation $Cancellation -Progress $report

    if (@($accounts).Count -eq 0) {
        & $report 'No Foundry / OpenAI resources found.'
        return ,[object[]]@()
    }

    foreach ($a in $accounts) {
        Add-Member -InputObject $a -NotePropertyName subscriptionName `
                   -NotePropertyValue ([string]$subName[[string]$a.subscriptionId]) -Force
    }
    & $report "Found $(@($accounts).Count) AI resource(s)."

    # ---- deployments --------------------------------------------------------------------
    $inventory = Get-FoundryDeploymentList -Context $Context -Accounts $accounts `
                    -Cancellation $Cancellation -Progress $report

    foreach ($row in $inventory) {
        if (-not $row.SubscriptionName) { $row.SubscriptionName = [string]$subName[$row.SubscriptionId] }
    }
    & $report "Found $(@($inventory).Count) deployment(s)."

    # ---- risk ---------------------------------------------------------------------------
    if ($IncludeRisk -and @($inventory).Count -gt 0 -and -not (Test-FoundryCancelled -Cancellation $Cancellation)) {
        $catalog = Get-FoundryModelIndex -Context $Context -Inventory $inventory `
                        -Cancellation $Cancellation -Progress $report
        $inventory = Add-FoundryRiskToInventory -Inventory $inventory -Catalog $catalog -WarnDays $WarnDays
        & $report 'Retirement risk evaluated.'
    }

    # ---- usage --------------------------------------------------------------------------
    if ($IncludeUsage -and @($inventory).Count -gt 0 -and -not (Test-FoundryCancelled -Cancellation $Cancellation)) {
        $inventory = Add-FoundryUsageToInventory -Context $Context -Inventory $inventory `
                        -Hours $UsageHours -Cancellation $Cancellation -Progress $report
        & $report 'Token usage collected.'
    }

    $sw.Stop()
    $stats = Get-FoundryRestStats
    $cancelled = Test-FoundryCancelled -Cancellation $Cancellation

    Write-FoundryLog -Level $(if ($cancelled) { 'WARN' } else { 'OK' }) -Message (
        "Inventory {0}: {1} deployment(s) across {2} resource(s) in {3}s. " -f `
            $(if ($cancelled) { 'CANCELLED' } else { 'complete' }),
            @($inventory).Count, @($accounts).Count, [int]$sw.Elapsed.TotalSeconds
    ) | Out-Null
    Write-FoundryLog -Message ("ARM calls: {0}, retries: {1}, throttled: {2}, failed: {3}" -f `
        $stats.Calls, $stats.Retries, $stats.Throttled, $stats.Failed) -Level DATA | Out-Null

    ,[object[]]@($inventory)
}
