<#
.SYNOPSIS
    Starts the FoundryAdmin window. THIS is the file to run.

.DESCRIPTION
    Run this file, not the ones in Public\ or Gui\ - those only DEFINE functions and do
    nothing when executed directly.

    This launcher:
      1. checks it is running on Windows PowerShell in STA (WinForms needs it)
      2. checks the Az modules are present and offers to install them
      3. imports the module from its own folder
      4. opens the window

    Any failure is reported here in plain language instead of failing silently.

.EXAMPLE
    .\Start-FoundryAdmin.ps1

.EXAMPLE
    .\Start-FoundryAdmin.ps1 -ReadOnly
    Opens with every write operation disabled.

.EXAMPLE
    .\Start-FoundryAdmin.ps1 -Diagnose
    Prints an environment report and exits without opening the window.
#>
[CmdletBinding()]
param(
    [switch]$ReadOnly,
    [switch]$AutoLoad,
    [int]$WarnDays = 30,
    [switch]$Diagnose,
    [switch]$SkipModuleCheck
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-Step { param([string]$m) Write-Host "  $m" -ForegroundColor Gray }
function Write-Good { param([string]$m) Write-Host "  [ OK ] $m" -ForegroundColor Green }
function Write-Bad  { param([string]$m) Write-Host "  [FAIL] $m" -ForegroundColor Red }
function Write-Warn { param([string]$m) Write-Host "  [WARN] $m" -ForegroundColor Yellow }

Write-Host ''
Write-Host '  FoundryAdmin' -ForegroundColor Cyan
Write-Host '  ------------' -ForegroundColor Cyan

# =====================================================================================
#  1. Host checks
# =====================================================================================

$hostEdition = $PSVersionTable.PSEdition
$hostVersion = $PSVersionTable.PSVersion
Write-Step "PowerShell $hostVersion ($hostEdition)"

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
    Write-Host ''
    exit 1
}

# WinForms wants a single-threaded apartment. Windows PowerShell 5.1 is STA by default;
# pwsh 7 is MTA, where clipboard and some dialogs misbehave.
$apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState()
if ($apartment -ne 'STA') {
    Write-Warn "Running in $apartment. WinForms wants STA - clipboard and dialogs can misbehave."
    Write-Host ''
    Write-Host '  Relaunching in STA...' -ForegroundColor Gray

    $exe = if ($hostEdition -eq 'Core') { 'pwsh' } else { 'powershell' }
    $argList = @('-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$($MyInvocation.MyCommand.Path)`"")
    if ($ReadOnly)  { $argList += '-ReadOnly' }
    if ($AutoLoad)  { $argList += '-AutoLoad' }
    if ($Diagnose)  { $argList += '-Diagnose' }
    $argList += @('-WarnDays', $WarnDays)

    Start-Process -FilePath $exe -ArgumentList $argList
    exit 0
}
Write-Good "Apartment state is STA"

# =====================================================================================
#  2. Az modules
# =====================================================================================

$required = @(
    @{ Name = 'Az.Accounts';          Min = '2.12.0' }
    @{ Name = 'Az.Resources';         Min = '6.0.0'  }
    @{ Name = 'Az.CognitiveServices'; Min = '1.12.0' }
)

$missing = @()
if (-not $SkipModuleCheck) {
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
    $answer = Read-Host '  Install them now for the current user? (y/n)'
    if ($answer -match '^(y|yes|j|ja)$') {
        foreach ($m in $missing) {
            Write-Step "Installing $m ..."
            try {
                Install-Module $m -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
                Write-Good "$m installed"
            }
            catch {
                Write-Bad "Could not install ${m}: $($_.Exception.Message)"
                Write-Host ''
                Write-Host '  Install manually, then run this again:' -ForegroundColor Gray
                Write-Host "      Install-Module $($missing -join ', ') -Scope CurrentUser" -ForegroundColor Gray
                Write-Host ''
                Read-Host '  Press Enter to close'
                exit 1
            }
        }
    }
    else {
        Write-Host ''
        Write-Host '  Cannot continue without them. Install with:' -ForegroundColor Gray
        Write-Host "      Install-Module $($missing -join ', ') -Scope CurrentUser" -ForegroundColor Gray
        Write-Host ''
        Read-Host '  Press Enter to close'
        exit 1
    }
}

# =====================================================================================
#  3. Import the module from this folder
# =====================================================================================

$manifest = Join-Path $here 'FoundryAdmin.psd1'
$psm1     = Join-Path $here 'FoundryAdmin.psm1'

if (-not (Test-Path -LiteralPath $psm1)) {
    Write-Bad "FoundryAdmin.psm1 not found next to this launcher."
    Write-Host "  Looked in: $here" -ForegroundColor Gray
    Write-Host '  Keep Start-FoundryAdmin.ps1 in the same folder as the module.' -ForegroundColor Gray
    Read-Host '  Press Enter to close'
    exit 1
}

try {
    Write-Step 'Importing module...'
    # Prefer the manifest (it enforces the Az dependency); fall back to the .psm1 if the
    # manifest cannot load its RequiredModules for any reason.
    try   { Import-Module $manifest -Force -ErrorAction Stop }
    catch { Import-Module $psm1 -Force -ErrorAction Stop }

    if (-not (Get-Command Show-FoundryAdmin -ErrorAction SilentlyContinue)) {
        throw 'Module imported but Show-FoundryAdmin was not exported.'
    }
    Write-Good 'Module imported'
}
catch {
    Write-Bad "Import failed: $($_.Exception.Message)"
    Write-Host ''
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Write-Host ''
    Read-Host '  Press Enter to close'
    exit 1
}

# =====================================================================================
#  4. Diagnose, or open the window
# =====================================================================================

if ($Diagnose) {
    Write-Host ''
    Write-Host '  Diagnostics' -ForegroundColor Cyan
    Write-Step "Module folder : $here"
    Write-Step "Commands      : $((Get-Command -Module FoundryAdmin).Count) exported"

    $paths = Get-FoundryLogPath
    Write-Step "Log file      : $($paths.LogFile)"
    Write-Step "Audit file    : $($paths.AuditFile)"
    Write-Step "Settings      : $(Get-FoundrySettingsPath)"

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
        Write-Good 'System.Windows.Forms and System.Drawing loaded'
    }
    catch { Write-Bad "WinForms unavailable: $($_.Exception.Message)" }

    Write-Host ''
    Read-Host '  Press Enter to close'
    exit 0
}

Write-Host ''
Write-Host '  Opening window...' -ForegroundColor Cyan
Write-Host '  (this console stays open - close the window to return here)' -ForegroundColor DarkGray
Write-Host ''

try {
    Show-FoundryAdmin -ReadOnly:$ReadOnly -AutoLoad:$AutoLoad -WarnDays $WarnDays
    Write-Host ''
    Write-Host '  Window closed.' -ForegroundColor Gray
    $p = (Get-FoundryLogPath).LogFile
    if ($p) { Write-Host "  Log: $p" -ForegroundColor DarkGray }
}
catch {
    Write-Host ''
    Write-Bad "The window failed to open."
    Write-Host ''
    Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ''
    Write-Host '  Where it happened:' -ForegroundColor Gray
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  Please send the above text - it says exactly which line failed.' -ForegroundColor Yellow
    Write-Host ''
    Read-Host '  Press Enter to close'
    exit 1
}
