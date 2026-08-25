<#
.SYNOPSIS
    Opens a bare WinForms window. Nothing to do with FoundryAdmin.

.DESCRIPTION
    If THIS opens a window, WinForms works on your machine and any FoundryAdmin problem
    is in FoundryAdmin. If this does not open a window, the problem is the machine, the
    PowerShell host or the execution policy - and no amount of fixing FoundryAdmin helps.

    Deliberately dependency-free: no module import, no Azure, no Az.

.EXAMPLE
    .\Test-Window.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

Write-Host ''
Write-Host '  WinForms smoke test' -ForegroundColor Cyan
Write-Host "  PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)), host $($Host.Name)" -ForegroundColor Gray
Write-Host "  Apartment: $([System.Threading.Thread]::CurrentThread.GetApartmentState())" -ForegroundColor Gray
Write-Host "  Policy   : $(Get-ExecutionPolicy)" -ForegroundColor Gray
Write-Host ''

try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Write-Host '  [ OK ] Assemblies loaded' -ForegroundColor Green
}
catch {
    Write-Host "  [FAIL] $($_.Exception.Message)" -ForegroundColor Red
    Write-Host ''
    Write-Host '  WinForms is not available in this PowerShell host. FoundryAdmin cannot run here.' -ForegroundColor Yellow
    return
}

[System.Windows.Forms.Application]::EnableVisualStyles()

$f = New-Object System.Windows.Forms.Form
$f.Text = 'FoundryAdmin - WinForms smoke test'
$f.ClientSize = New-Object System.Drawing.Size(460, 170)
$f.StartPosition = 'CenterScreen'

$l = New-Object System.Windows.Forms.Label
$l.Text = "If you can read this, WinForms works." + [Environment]::NewLine +
          "Close this window and run:  .\Start-FoundryAdmin.ps1 -Diagnose"
$l.Location = New-Object System.Drawing.Point(20, 25)
$l.Size = New-Object System.Drawing.Size(420, 60)
$f.Controls.Add($l)

$b = New-Object System.Windows.Forms.Button
$b.Text = 'Close'
$b.Size = New-Object System.Drawing.Size(100, 30)
$b.Location = New-Object System.Drawing.Point(180, 105)
$b.Add_Click({ $f.Close() })
$f.Controls.Add($b)
$f.AcceptButton = $b

$f.Add_Shown({
    $f.TopMost = $true
    [void]$f.Activate()
    $f.TopMost = $false
})

Write-Host '  Opening window...' -ForegroundColor Cyan
[void]$f.ShowDialog()
$f.Dispose()

Write-Host '  [ OK ] Window opened and closed normally.' -ForegroundColor Green
Write-Host ''
