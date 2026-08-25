function Update-FoundryUsage {
    <#
        Refreshes token usage on already-loaded inventory rows without rescanning Azure
        subscriptions, accounts, deployments or the model catalog.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Inventory,
        [int]$Hours = 1,
        $Cancellation,
        [scriptblock]$Progress
    )

    if (-not $Context) { $Context = Get-AzContext }
    if (-not $Context) { throw 'Not signed in. Run Connect-AzAccount first.' }
    if ($Hours -lt 1) { throw 'Hours must be at least 1.' }

    $updated = Add-FoundryUsageToInventory -Context $Context -Inventory $Inventory -Hours $Hours `
        -Cancellation $Cancellation -Progress $Progress
    Add-FoundryCostToInventory -Inventory $updated -Cancellation $Cancellation -Progress $Progress
}
