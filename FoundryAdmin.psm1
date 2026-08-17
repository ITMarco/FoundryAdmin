# =====================================================================================
#  FoundryAdmin - module loader
#
#  Private/ holds the engine (testable without Azure or a GUI).
#  Public/  holds the exported cmdlets.
#  Gui/     is loaded on demand by Show-FoundryAdmin, never at import time, so the module
#           imports cleanly on a server with no desktop experience.
# =====================================================================================

$ErrorActionPreference = 'Stop'

$script:ModuleRoot = $PSScriptRoot

# Order matters: logging first (everything calls it), then REST, then the engines.
$loadOrder = @(
    'Private/Core.Logging.ps1'
    'Private/Core.Rest.ps1'
    'Private/Core.Settings.ps1'
    'Private/Core.Catalog.ps1'
    'Private/Core.Inventory.ps1'
    'Private/Core.Metrics.ps1'
    'Private/Core.Alerts.ps1'
    'Private/Core.Write.ps1'
    'Private/Core.Deploy.ps1'
    'Private/Core.View.ps1'
)

foreach ($rel in $loadOrder) {
    $path = Join-Path $script:ModuleRoot $rel
    if (Test-Path -LiteralPath $path) { . $path }
    else { Write-Warning "FoundryAdmin: missing component $rel" }
}

# Public cmdlets - load whatever is present so the module survives a partial deployment.
Get-ChildItem -Path (Join-Path $script:ModuleRoot 'Public') -Filter '*.ps1' -ErrorAction SilentlyContinue |
    Sort-Object Name | ForEach-Object { . $_.FullName }

function Import-FoundryGui {
    <#
        Loads the WinForms layer on demand. Kept out of module import so FoundryAdmin
        imports cleanly on Server Core / Linux, where System.Windows.Forms does not exist.
    #>
    [CmdletBinding()]
    param()
    if ($script:GuiLoaded) { return }
    foreach ($f in @('Gui/Gui.Common.ps1', 'Gui/Gui.Manage.ps1', 'Gui/Gui.Edit.ps1', 'Gui/Gui.Add.ps1')) {
        $p = Join-Path $script:ModuleRoot $f
        if (Test-Path -LiteralPath $p) { . $p } else { throw "Missing GUI component: $f" }
    }
    $script:GuiLoaded = $true
}

# Start a diagnostic log as soon as the module is imported, so nothing is lost.
Initialize-FoundryLog | Out-Null
Write-FoundryLog -Message "FoundryAdmin loaded from $script:ModuleRoot" -Level OK | Out-Null

Export-ModuleMember -Function @(
    # inventory and reporting
    'Get-FoundryInventory'
    'Export-FoundryInventory'
    'Export-FoundryAlert'
    'Get-FoundryHealthReport'
    'ConvertTo-FoundryHtmlReport'
    'Get-FoundryAlert'

    # catalog
    'New-FoundryDeployment'
    'Get-FoundryRegion'
    'ConvertTo-FoundryGridRow'
    'Select-FoundryGridFilter'
    'Get-FoundryGridSummary'
    'Format-FoundryTokenCount'
    'Get-FoundryRiskRank'
    'Import-FoundryGui'
    'Get-FoundryDeployableModel'
    'Get-FoundryModelIndex'
    'Get-FoundryNewerVersion'
    'Clear-FoundryCatalogCache'

    # write operations
    'Set-FoundryDeploymentCapacity'
    'Set-FoundryOwnerTag'
    'New-FoundryApiKey'
    'Grant-FoundryRole'
    'Remove-FoundryDeployment'
    'Get-FoundryRoleAssignment'
    'Get-FoundryAccountKey'
    'Set-FoundryReadOnly'
    'Test-FoundryReadOnly'

    # plumbing
    'New-FoundryCancellation'
    'Stop-FoundryOperation'
    'Test-FoundryCancelled'
    'Get-FoundryRestStats'
    'Invoke-FoundryRest'
    'Get-FoundryLogBuffer'
    'Get-FoundryLogPath'
    'Write-FoundryLog'
    'Write-FoundryAudit'
    'Get-FoundrySettings'
    'Save-FoundrySettings'
    'Get-FoundrySettingsPath'
    'Get-FoundrySubscriptionList'
    'Test-FoundryDiagnosticSetting'

    # GUI
    'Show-FoundryAdmin'
)
