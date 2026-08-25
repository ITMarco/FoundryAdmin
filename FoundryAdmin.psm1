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
    'Private/Core.Auth.ps1'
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
        imports cleanly on Server Core / Linux, where System.Windows.Forms does not exist
        and Gui.Common.ps1's top-level Add-Type would throw.

        THE SCOPE TRAP, and why this function is not three lines long:

        Dot-sourcing a .ps1 from inside a FUNCTION puts that file's functions and
        variables into the FUNCTION'S scope, not the module's. They exist while this
        function runs and are destroyed the moment it returns. The previous version did
        exactly that, reported success, and left Show-FoundryAdmin unable to find a
        single GUI function - "The term 'Initialize-FoundryUi' is not recognized".

        So: dot-source here, then copy every newly defined function into the module
        script scope, where it outlives this call. WinForms event handlers resolve their
        free variables and command names through the module scope chain at invocation
        time, so module scope is exactly where these have to live. $script: assignments
        inside the dot-sourced files (the shared fonts and colours) already land in
        module scope, so they need no promotion.
    #>
    [CmdletBinding()]
    param()
    if ($script:GuiLoaded) { return }

    $files = @('Gui/Gui.Common.ps1', 'Gui/Gui.Manage.ps1', 'Gui/Gui.Edit.ps1', 'Gui/Gui.Add.ps1')

    foreach ($f in $files) {
        if (-not (Test-Path -LiteralPath (Join-Path $script:ModuleRoot $f))) {
            throw "Missing GUI component: $f (expected under $script:ModuleRoot)"
        }
    }

    # Snapshot first so promotion only touches what the GUI files actually added.
    $before = @{}
    Get-ChildItem -Path Function:\ | ForEach-Object { $before[$_.Name] = $true }

    foreach ($f in $files) {
        $p = Join-Path $script:ModuleRoot $f
        try { . $p }
        catch { throw "Failed to load ${f}: $($_.Exception.Message)" }
    }

    $promoted = 0
    foreach ($fn in @(Get-ChildItem -Path Function:\)) {
        if (-not $before.ContainsKey($fn.Name)) {
            Set-Item -Path "Function:script:$($fn.Name)" -Value $fn.ScriptBlock
            $promoted++
        }
    }

    # Verify against MODULE scope, not this function's scope - the local copies are
    # still visible here and would make any check pass for the wrong reason.
    $moduleFunctions = @(& $ExecutionContext.SessionState.Module { Get-ChildItem -Path Function:\ | ForEach-Object Name })
    $required = @(
        'Initialize-FoundryUi', 'New-FoundryForm', 'New-FoundryButton', 'New-FoundryLabel'
        'Copy-FoundryToClipboard', 'New-FoundryCopyRow'
        'Initialize-FoundryLogWindow', 'Sync-FoundryLogWindow', 'Show-FoundryLogWindow', 'Close-FoundryLogWindow'
        'Start-FoundryUiJob', 'Test-FoundryUiJob', 'Complete-FoundryUiJob'
        'New-FoundryManageTab', 'New-FoundryAddTab', 'Show-FoundryEditDialog'
    )
    $absent = @($required | Where-Object { $moduleFunctions -notcontains $_ })
    if ($absent.Count -gt 0) {
        throw ("GUI files loaded but these functions did not reach module scope: {0}. " +
               "Promoted {1} function(s) from {2} file(s)." -f ($absent -join ', '), $promoted, $files.Count)
    }

    Write-FoundryLog -Message "GUI layer loaded ($promoted functions)." -Level OK | Out-Null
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
    'Get-FoundrySubscriptionContext'
    'Connect-FoundryAccount'
    'Reset-FoundryAuthState'
    'Test-FoundryAuthError'
    'Get-FoundryDeviceCodeMessage'
    'Test-FoundryWamAvailable'
    'Test-FoundryPolicyBlock'
    'Test-FoundryInteractionError'
    'Test-FoundryTenantTokenError'
    'Get-FoundryTenantList'
    'Enable-FoundryProjectManagement'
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
