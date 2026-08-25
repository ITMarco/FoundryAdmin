<#
.SYNOPSIS
    Starts the FoundryAdmin window. THIS is the file to run.

.DESCRIPTION
    Run this file, not the ones in Public\ or Gui\ - those only DEFINE functions and do
    nothing when executed directly.

    Stages, each one announced on screen so a failure is never silent:
      1. host checks   - Windows, PowerShell edition, apartment state, blocked files
      2. Az modules    - present, and new enough
      3. import        - loads FoundryAdmin from this folder
      4. window        - opens it, and keeps the console open if anything goes wrong

.PARAMETER Diagnose
    Print an environment report and exit without opening the window. Run this first if
    something is not working, and send the output.

.PARAMETER ForceSTA
    Relaunch in a single-threaded apartment. Only needed if the clipboard or a dialog
    misbehaves - the window itself works fine in MTA.

.PARAMETER NoRelaunch
    Never relaunch, whatever the apartment state. Set automatically on the child process.

.EXAMPLE
    .\Start-FoundryAdmin.ps1

.EXAMPLE
    .\Start-FoundryAdmin.ps1 -Diagnose

.EXAMPLE
    .\Start-FoundryAdmin.ps1 -ReadOnly
    Opens with every write operation disabled.
#>
[CmdletBinding()]
param(
    [switch]$ReadOnly,
    [switch]$AutoLoad,
    [int]$WarnDays = 30,
    [switch]$Diagnose,
    [switch]$SkipModuleCheck,
    [switch]$ForceSTA,
    [switch]$NoRelaunch,
    # Device code sign-in is blocked by Conditional Access in many tenants, so it is
    # never offered unless you ask for it.
    [switch]$AllowDeviceCode
)

$ErrorActionPreference = 'Stop'

# $PSScriptRoot is empty when the file is dot-sourced or pasted; fall back to MyInvocation.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$self = Join-Path $here 'Start-FoundryAdmin.ps1'

function Write-Step { param([string]$m) Write-Host "  $m" -ForegroundColor Gray }
function Write-Good { param([string]$m) Write-Host "  [ OK ] $m" -ForegroundColor Green }
function Write-Bad  { param([string]$m) Write-Host "  [FAIL] $m" -ForegroundColor Red }
function Write-Warn { param([string]$m) Write-Host "  [WARN] $m" -ForegroundColor Yellow }

# Interactive means "a human is looking at this console and can press Enter". Read-Host in
# a non-interactive host throws, which would turn a clean error message into a crash.
$interactive = -not ([Environment]::UserInteractive -eq $false -or
                     $Host.Name -eq 'Default Host' -or
                     [Console]::IsInputRedirected)

function Stop-Here {
    param([int]$Code = 1)
    Write-Host ''
    if ($interactive) { [void](Read-Host '  Press Enter to close') }
    exit $Code
}

Write-Host ''
Write-Host '  FoundryAdmin 1.3.0' -ForegroundColor Cyan
Write-Host '  ------------------' -ForegroundColor Cyan
Write-Step "Folder: $here"

# =====================================================================================
#  1. Host checks
# =====================================================================================

$hostEdition = $PSVersionTable.PSEdition
$hostVersion = $PSVersionTable.PSVersion
Write-Step "PowerShell $hostVersion ($hostEdition), host $($Host.Name)"

# $PSVersionTable is a Hashtable, so .PSObject.Properties does NOT list its entries -
# checking it that way silently reports "Windows" everywhere. Use the $IsWindows
# automatic variable, which exists on PowerShell 6+; 5.1 is Windows-only by definition.
$onWindows = $true
if (Get-Variable -Name IsWindows -Scope Global -ErrorAction SilentlyContinue) {
    $onWindows = [bool]$IsWindows
}
if (-not $onWindows) {
    Write-Bad 'FoundryAdmin needs Windows: the interface is WinForms, which does not exist on Linux or macOS.'
    Write-Host ''
    Write-Host '  The engine still works cross-platform without the window, e.g.' -ForegroundColor Gray
    Write-Host '      Import-Module ./FoundryAdmin.psd1; Get-FoundryInventory -IncludeRisk' -ForegroundColor Gray
    Stop-Here 1
}
Write-Good 'Running on Windows'

# Files extracted from a downloaded .zip carry a Zone.Identifier stream. Windows refuses
# to dot-source them under anything stricter than Bypass, and the failure looks like the
# script "does nothing" when the block happens inside Import-Module.
try {
    $blocked = @(Get-ChildItem -Path $here -Recurse -Filter '*.ps*1' -ErrorAction SilentlyContinue |
                 Where-Object { Get-Item -LiteralPath $_.FullName -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue })
    if ($blocked.Count -gt 0) {
        Write-Warn "$($blocked.Count) file(s) are marked as downloaded from the internet. Unblocking..."
        $blocked | Unblock-File -ErrorAction SilentlyContinue
        Write-Good 'Unblocked'
    }
}
catch { }

$policy = Get-ExecutionPolicy
Write-Step "Execution policy: $policy"

# WinForms prefers a single-threaded apartment. Windows PowerShell 5.1 is STA by default;
# pwsh 7 is MTA. The window, the tabs and the dialogs all work in MTA - only the clipboard
# and the shell file dialogs are fussy, and Copy-FoundryToClipboard already falls back to
# Set-Clipboard. So MTA is a warning, NOT a reason to bail out.
#
# The previous version relaunched here and exited immediately. If the relaunch failed for
# any reason the child window vanished and the parent had already exited 0 - which is
# exactly the "I start it and nothing happens" symptom. Relaunch is now opt-in.
$apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState()
if ($apartment -eq 'STA') {
    Write-Good 'Apartment state is STA'
}
elseif ($ForceSTA -and -not $NoRelaunch) {
    Write-Warn "Apartment is $apartment; relaunching in STA as requested."

    # Relaunch the SAME host by full path. 'pwsh'/'powershell' by name is not guaranteed
    # to be on PATH, and -STA is a Windows-only switch that pwsh rejects elsewhere.
    $exe = try { (Get-Process -Id $PID).Path } catch { $null }
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) {
        $exe = if ($hostEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    }

    # -NoExit keeps the child window open so its error is readable instead of a flash.
    $argList = @('-STA', '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass',
                 '-File', "`"$self`"", '-NoRelaunch')
    if ($ReadOnly) { $argList += '-ReadOnly' }
    if ($AutoLoad) { $argList += '-AutoLoad' }
    if ($Diagnose) { $argList += '-Diagnose' }
    if ($SkipModuleCheck) { $argList += '-SkipModuleCheck' }
    if ($AllowDeviceCode) { $argList += '-AllowDeviceCode' }
    $argList += @('-WarnDays', $WarnDays)

    Write-Step "$exe $($argList -join ' ')"
    try {
        Start-Process -FilePath $exe -ArgumentList $argList -ErrorAction Stop
        Write-Good 'Relaunched - continue in the new window.'
        exit 0
    }
    catch {
        Write-Bad "Relaunch failed: $($_.Exception.Message)"
        Write-Warn "Continuing in $apartment instead."
    }
}
else {
    Write-Warn "Apartment is $apartment (WinForms prefers STA). Continuing - the window works either way."
    Write-Step 'If the clipboard misbehaves, restart with -ForceSTA, or use FoundryAdmin.cmd.'
}

# =====================================================================================
#  2. Az modules
# =====================================================================================

$required = @(
    @{ Name = 'Az.Accounts';          Min = '2.12.0' }
    @{ Name = 'Az.Resources';         Min = '6.0.0'  }
    @{ Name = 'Az.CognitiveServices'; Min = '1.12.0' }
)

$missing = @()
if ($SkipModuleCheck) {
    Write-Warn 'Skipping the Az module check (-SkipModuleCheck).'
}
else {
    foreach ($r in $required) {
        $found = Get-Module -ListAvailable -Name $r.Name |
                 Sort-Object Version -Descending | Select-Object -First 1
        if (-not $found) {
            Write-Bad "$($r.Name) is not installed"
            $missing += $r.Name
        }
        elseif ($found.Version -lt [version]$r.Min) {
            Write-Warn "$($r.Name) $($found.Version) is older than the tested $($r.Min)"
        }
        else {
            Write-Good "$($r.Name) $($found.Version)"
        }
    }
}

if ($missing.Count -gt 0) {
    Write-Host ''
    Write-Host "  Missing module(s): $($missing -join ', ')" -ForegroundColor Yellow
    Write-Host '  Install with:' -ForegroundColor Gray
    Write-Host "      Install-Module $($missing -join ', ') -Scope CurrentUser" -ForegroundColor Gray
    Write-Host ''

    $answer = if ($interactive) { Read-Host '  Install them now for the current user? (y/n)' } else { 'n' }
    if ($answer -match '^(y|yes|j|ja)$') {
        foreach ($m in $missing) {
            Write-Step "Installing $m - this takes a few minutes..."
            try {
                Install-Module $m -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
                Write-Good "$m installed"
            }
            catch {
                Write-Bad "Could not install ${m}: $($_.Exception.Message)"
                Stop-Here 1
            }
        }
    }
    else {
        Write-Bad 'Cannot continue without the Az modules.'
        Stop-Here 1
    }
}

# =====================================================================================
#  3. Import the module from this folder
# =====================================================================================

$manifest = Join-Path $here 'FoundryAdmin.psd1'
$psm1     = Join-Path $here 'FoundryAdmin.psm1'

if (-not (Test-Path -LiteralPath $psm1)) {
    Write-Bad 'FoundryAdmin.psm1 not found next to this launcher.'
    Write-Host "  Looked in: $here" -ForegroundColor Gray
    Write-Host '  Keep Start-FoundryAdmin.ps1 in the same folder as the module.' -ForegroundColor Gray
    Stop-Here 1
}

try {
    Write-Step 'Importing module...'
    # Prefer the manifest (it enforces the Az dependency); fall back to the .psm1 if the
    # manifest cannot load its RequiredModules for any reason. Keep the manifest's error:
    # if the fallback also fails, the first message is usually the informative one.
    $manifestError = $null
    try {
        Import-Module $manifest -Force -ErrorAction Stop
    }
    catch {
        $manifestError = $_
        Write-Warn "Manifest import failed ($($_.Exception.Message)); trying FoundryAdmin.psm1 directly."
        Import-Module $psm1 -Force -ErrorAction Stop
    }

    if (-not (Get-Command Show-FoundryAdmin -ErrorAction SilentlyContinue)) {
        throw 'Module imported but Show-FoundryAdmin was not exported.'
    }
    Write-Good "Module imported ($((Get-Command -Module FoundryAdmin).Count) commands)"
}
catch {
    Write-Bad "Import failed: $($_.Exception.Message)"
    Write-Host ''
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Stop-Here 1
}

# =====================================================================================
#  4. Diagnose, or open the window
# =====================================================================================

if ($Diagnose) {
    Write-Host ''
    Write-Host '  Diagnostics' -ForegroundColor Cyan
    Write-Step "Module folder : $here"
    Write-Step "Apartment     : $apartment"
    Write-Step "Policy        : $policy"

    try {
        $paths = Get-FoundryLogPath
        Write-Step "Log file      : $($paths.LogFile)"
        Write-Step "Audit file    : $($paths.AuditFile)"
    }
    catch { Write-Warn "Log paths unavailable: $($_.Exception.Message)" }
    try { Write-Step "Settings      : $(Get-FoundrySettingsPath)" }
    catch { Write-Warn "Settings path unavailable: $($_.Exception.Message)" }

    try {
        $ctx = Get-AzContext
        if ($ctx -and $ctx.Account) {
            Write-Good "Signed in as $($ctx.Account.Id)"
            Write-Step "Tenant        : $($ctx.Tenant.Id)"
            Write-Step "Subscription  : $($ctx.Subscription.Name) ($($ctx.Subscription.Id))"
        }
        else { Write-Warn 'Not signed in - use the Sign in button in the window.' }
    }
    catch { Write-Warn "No Azure context: $($_.Exception.Message)" }

    Write-Host ''
    Write-Host '  WinForms check...' -ForegroundColor Gray
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        Write-Good 'System.Windows.Forms, System.Drawing and Microsoft.VisualBasic loaded'
    }
    catch { Write-Bad "WinForms unavailable: $($_.Exception.Message)" }

    Write-Host ''
    Write-Host '  GUI layer check...' -ForegroundColor Gray
    try {
        Import-FoundryGui
        Write-Good 'GUI components loaded (Gui.Common, Gui.Manage, Gui.Edit, Gui.Add)'
    }
    catch {
        Write-Bad "GUI load failed: $($_.Exception.Message)"
        Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    }

    Stop-Here 0
}

Write-Host ''
Write-Host '  Opening window...' -ForegroundColor Cyan
Write-Host '  (this console stays open - close the window to return here)' -ForegroundColor DarkGray
Write-Host ''

try {
    Show-FoundryAdmin -ReadOnly:$ReadOnly -AutoLoad:$AutoLoad -WarnDays $WarnDays -AllowDeviceCode:$AllowDeviceCode
    Write-Host ''
    Write-Host '  Window closed.' -ForegroundColor Gray
    try {
        $p = (Get-FoundryLogPath).LogFile
        if ($p) { Write-Host "  Log: $p" -ForegroundColor DarkGray }
    }
    catch { }
}
catch {
    Write-Host ''
    Write-Bad 'The window failed to open.'
    Write-Host ''
    Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ''
    Write-Host '  Where it happened:' -ForegroundColor Gray
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  Please send the above text - it says exactly which line failed.' -ForegroundColor Yellow
    Stop-Here 1
}
