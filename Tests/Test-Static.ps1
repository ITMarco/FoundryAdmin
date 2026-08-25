<#
.SYNOPSIS
    Static checks that run without Windows, without Azure and without WinForms.

.DESCRIPTION
    The GUI layer cannot be executed on a build agent, so the defects it hides are the
    ones that reach users: a command that does not exist, a parameter that does not
    exist, a GUI function that never reaches module scope. Every check here was written
    after one of those actually shipped.

.EXAMPLE
    pwsh -File Tests/Test-Static.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$pass = 0
$fail = 0

function Assert-True {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) { Write-Host "  PASS  $Name" -ForegroundColor Green; $script:pass++ }
    else {
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        if ($Detail) { $Detail -split "`n" | ForEach-Object { Write-Host "        $_" -ForegroundColor DarkRed } }
        $script:fail++
    }
}

$sourceFiles = @(Get-ChildItem -Path $root -Recurse -Filter '*.ps1' |
                 Where-Object { $_.FullName -notmatch '[\\/]Tests[\\/]' })
$moduleFile = Join-Path $root 'FoundryAdmin.psm1'

Write-Host ''
Write-Host "Static analysis ($($sourceFiles.Count) files)" -ForegroundColor Cyan
Write-Host ''

# ---------------------------------------------------------------------------------
Write-Host 'Parsing'

$parseErrors = @()
$asts = @{}
foreach ($f in @($sourceFiles) + @(Get-Item $moduleFile)) {
    $errs = $null
    $asts[$f.FullName] = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errs)
    foreach ($e in @($errs)) { $parseErrors += "$($f.Name):$($e.Extent.StartLineNumber) $($e.Message)" }
}
Assert-True 'Every source file parses' ($parseErrors.Count -eq 0) ($parseErrors -join "`n")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Command resolution'

# Every function defined anywhere in the project, including the .psm1.
$defined = New-Object System.Collections.Generic.HashSet[string]
foreach ($ast in $asts.Values) {
    foreach ($d in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        [void]$defined.Add($d.Name)
    }
}

$used = @{}
foreach ($kv in $asts.GetEnumerator()) {
    $name = Split-Path -Leaf $kv.Key
    foreach ($c in $kv.Value.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = $c.GetCommandName()
        if (-not $n) { continue }
        if (-not $used.ContainsKey($n)) { $used[$n] = New-Object System.Collections.ArrayList }
        [void]$used[$n].Add("$name`:$($c.Extent.StartLineNumber)")
    }
}

# Az cmdlets are a declared dependency and are not installed on a build agent.
$unresolved = @()
foreach ($n in @($used.Keys)) {
    if ($defined.Contains($n)) { continue }
    if ($n -like '*-Az*') { continue }
    if (Get-Command -Name $n -ErrorAction SilentlyContinue) { continue }
    $unresolved += "$n  <- $(($used[$n] | Select-Object -First 3) -join ', ')"
}
Assert-True 'Every command resolves to a function or a cmdlet' ($unresolved.Count -eq 0) ($unresolved -join "`n")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Parameter names'

# Build a parameter map from the AST rather than from Get-Command, so this works
# without importing the module (which needs Az).
$paramMap = @{}
foreach ($ast in $asts.Values) {
    foreach ($d in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $names = New-Object System.Collections.ArrayList
        $pb = if ($d.Body.ParamBlock) { $d.Body.ParamBlock.Parameters } else { $null }
        foreach ($p in @($pb)) { if ($p) { [void]$names.Add($p.Name.VariablePath.UserPath) } }
        # Common parameters are available whenever [CmdletBinding()] is present.
        foreach ($cp in 'Verbose','Debug','ErrorAction','WarningAction','InformationAction',
                        'ErrorVariable','WarningVariable','InformationVariable','OutVariable',
                        'OutBuffer','PipelineVariable','WhatIf','Confirm') { [void]$names.Add($cp) }
        $paramMap[$d.Name] = $names
    }
}

$badParams = @()
foreach ($kv in $asts.GetEnumerator()) {
    $file = Split-Path -Leaf $kv.Key
    foreach ($c in $kv.Value.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = $c.GetCommandName()
        if (-not $n -or -not $paramMap.ContainsKey($n)) { continue }
        foreach ($el in $c.CommandElements) {
            if ($el -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
            $pn = $el.ParameterName
            # PowerShell accepts unambiguous prefixes, so match on prefix.
            if (-not @($paramMap[$n] | Where-Object { $_ -like "$pn*" })) {
                $badParams += "$n -$pn  ($file`:$($el.Extent.StartLineNumber))"
            }
        }
    }
}
Assert-True 'Every parameter passed to a project function exists' ($badParams.Count -eq 0) ($badParams -join "`n")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'GUI contract'

# Dot-sourcing a .ps1 inside a function scopes its functions to that FUNCTION. The GUI
# once loaded "successfully" and left Show-FoundryAdmin unable to call anything, so
# Import-FoundryGui now promotes them to module scope and verifies a required list.
# Guard against that list drifting away from what the Gui files actually define.
# TOP-LEVEL definitions only. Helpers nested inside another function are local to it,
# never reach module scope, and must not be in the required list.
$guiDefined = @()
foreach ($f in @(Get-ChildItem -Path (Join-Path $root 'Gui') -Filter '*.ps1' -ErrorAction SilentlyContinue)) {
    foreach ($st in $asts[$f.FullName].EndBlock.Statements) {
        if ($st -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $guiDefined += $st.Name }
    }
}
Assert-True 'Gui folder defines functions' ($guiDefined.Count -gt 0)

$psm1Text = Get-Content -Raw -LiteralPath $moduleFile
$requiredBlock = [regex]::Match($psm1Text, '(?s)\$required\s*=\s*@\((.*?)\n\s*\)')
Assert-True 'Import-FoundryGui declares a required-function list' $requiredBlock.Success

if ($requiredBlock.Success) {
    $declared = [regex]::Matches($requiredBlock.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }
    $notDeclared = @($guiDefined | Where-Object { $declared -notcontains $_ })
    $notDefined  = @($declared | Where-Object { $guiDefined -notcontains $_ })
    Assert-True 'Every GUI function is in the required list' ($notDeclared.Count -eq 0) ("not listed: " + ($notDeclared -join ', '))
    Assert-True 'Every required function actually exists' ($notDefined.Count -eq 0) ("listed but missing: " + ($notDefined -join ', '))
}

# The GUI must never be dot-sourced at module import: Gui.Common.ps1 runs Add-Type at
# top level and would break the module on Server Core and on Linux.
$eager = [regex]::Matches($psm1Text, '(?m)^\s*\.\s+.*Gui')
Assert-True 'GUI is not dot-sourced at module import' ($eager.Count -eq 0)

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'UI thread'

# Anything that talks to Azure from a WinForms handler freezes the window until it
# answers. The edit dialog used to read the account key and the role assignments this
# way; Get-AzRoleAssignment resolves principals through Microsoft Graph and can take
# minutes, so the dialog painted and then locked up. Those reads now run in a background
# runspace, whose body is a scriptblock taking ($Context, $Arguments, $Sync).
#
# The list below is the agreed exception set. Each entry is a call that stays on the UI
# thread deliberately, with the reason. Anything NOT on the list fails this check.
$allowedOnUiThread = @{
    'Gui.Edit.ps1:Set-FoundryDeploymentCapacity'  = 'single short ARM PUT, buttons disabled and footer updated while it runs'
    'Gui.Edit.ps1:Set-FoundryOwnerTag'            = 'single short ARM PATCH, same treatment'
    'Gui.Edit.ps1:New-FoundryApiKey'              = 'single short ARM POST, same treatment'
    'Gui.Edit.ps1:Remove-FoundryDeployment'       = 'single short ARM DELETE, same treatment'
    'Show-FoundryAdmin.ps1:Connect-AzAccount'     = 'interactive sign-in; blocking is the point'
    'Show-FoundryAdmin.ps1:Get-AzContext'         = 'local token cache read, no network call'
    'Show-FoundryAdmin.ps1:Get-FoundrySubscriptionList' = 'one ARM list call at sign-in, before the window is usable anyway'
    'Show-FoundryAdmin.ps1:Get-FoundryRegion'     = 'two ARM calls at sign-in, cached thereafter'
    'Show-FoundryAdmin.ps1:Get-AzResourceGroup'   = 'one ARM list call at sign-in'
}

$slowPattern = '^(Get-Az.*|New-Az.*|Set-Az.*|Remove-Az.*|Update-Az.*|Connect-Az.*|Invoke-Az.*|' +
               'Get-FoundryInventory|Get-FoundryRoleAssignment|Get-FoundryAccountKey|Get-FoundryRegion|' +
               'Get-FoundryDeployableModel|Get-FoundryRegionCatalog|New-FoundryDeployment|Grant-FoundryRole|' +
               'Set-FoundryDeploymentCapacity|Set-FoundryOwnerTag|New-FoundryApiKey|Remove-FoundryDeployment|' +
               'Get-FoundrySubscriptionList|Invoke-FoundryRest)$'

$uiFiles = @(Get-ChildItem -Path (Join-Path $root 'Gui') -Filter '*.ps1' -ErrorAction SilentlyContinue)
$uiFiles += @(Get-ChildItem -Path (Join-Path $root 'Public') -Filter 'Show-FoundryAdmin.ps1' -ErrorAction SilentlyContinue)

$blocking = @()
foreach ($f in $uiFiles) {
    $a = $asts[$f.FullName]
    if (-not $a) { continue }

    $jobRanges = @()
    foreach ($sb in $a.FindAll({ $args[0] -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }, $true)) {
        $pb = $sb.ScriptBlock.ParamBlock
        if (-not $pb) { continue }
        $n = (@($pb.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) -join ',')
        if ($n -eq 'Context,Arguments,Sync') { $jobRanges += , @($sb.Extent.StartOffset, $sb.Extent.EndOffset) }
    }

    foreach ($c in $a.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = $c.GetCommandName()
        if (-not $n -or $n -notmatch $slowPattern) { continue }
        $off = $c.Extent.StartOffset
        $inJob = $false
        foreach ($r in $jobRanges) { if ($off -ge $r[0] -and $off -le $r[1]) { $inJob = $true; break } }
        if ($inJob) { continue }
        $key = "$($f.Name):$n"
        if ($allowedOnUiThread.ContainsKey($key)) { continue }
        $blocking += "$($f.Name):$($c.Extent.StartLineNumber)  $n"
    }
}
Assert-True 'No new Azure call blocks the UI thread' ($blocking.Count -eq 0) `
    (($blocking -join "`n") + "`nRun it in a background body - param(`$Context, `$Arguments, `$Sync) - or add it to `$allowedOnUiThread with a reason.")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Add tab reaches the whole engine'

# The "Create project" checkbox was lost in the port from the single-window tool to the
# tabbed one. New-FoundryDeployment still had -CreateProject and -ProjectName, and still
# had the allowProjectManagement handling behind them - but nothing could ever set them,
# so it was dead code and the flag stayed false on real resources. Nothing failed; the
# option simply was not there. Assert that every meaningful deployment parameter is
# actually passed by the Add tab.
$deployAst = $asts[(Join-Path $root 'Private/Core.Deploy.ps1')]
$deployFn = @($deployAst.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
              Where-Object { $_.Name -eq 'New-FoundryDeployment' })[0]

# Plumbing the GUI supplies for itself rather than from a control.
$notFromTheForm = @('Context', 'StatusSink', 'Cancellation', 'WhatIf', 'Confirm',
                    'ArmApiVersion', 'AnthropicApiVersion', 'ProjectApiVersion', 'AccountSku')

$deployParams = @()
if ($deployFn -and $deployFn.Body.ParamBlock) {
    $deployParams = @($deployFn.Body.ParamBlock.Parameters |
                      ForEach-Object { $_.Name.VariablePath.UserPath } |
                      Where-Object { $notFromTheForm -notcontains $_ })
}

$addText = Get-Content -Raw -LiteralPath (Join-Path $root 'Gui/Gui.Add.ps1')
$argsBlock = [regex]::Match($addText, '(?s)\$deployArgs\s*=\s*@\{(.*?)\n\s*\}')
Assert-True 'The Add tab builds a deployArgs hashtable' $argsBlock.Success

if ($argsBlock.Success -and $deployParams.Count -gt 0) {
    $supplied = [regex]::Matches($argsBlock.Groups[1].Value, '(?m)^\s*([A-Za-z]+)\s*=') |
                ForEach-Object { $_.Groups[1].Value }
    $unreachable = @($deployParams | Where-Object { $supplied -notcontains $_ })
    Assert-True 'Every deployment parameter is reachable from the Add tab' ($unreachable.Count -eq 0) `
        ("no control supplies: " + ($unreachable -join ', '))
}

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Subscription safety'

# An Az cmdlet that identifies its target by -ResourceGroupName/-Name resolves the
# subscription from the CONTEXT. This tool inventories every subscription in the tenant,
# so the row being acted on is regularly not in the context's subscription, and the
# error is the very confusing "resource group cannot be found" - for a resource group
# the grid had just displayed. Addressing resources by their full resource id (REST, or
# -ResourceId/-Scope) removes the ambiguity entirely.
$qualifyingParams = @('ResourceId', 'Scope', 'Path', 'Id')
$namingParams     = @('ResourceGroupName', 'AccountName')

# Exceptions: calls that are safe because the context is explicitly bound first.
$contextBound = @{
    'Core.Deploy.ps1' = 'New-FoundryDeployment calls Get-FoundrySubscriptionContext before any Az cmdlet runs'
}

$implicit = @()
foreach ($kv in $asts.GetEnumerator()) {
    $fileName = Split-Path -Leaf $kv.Key
    if ($contextBound.ContainsKey($fileName)) { continue }
    foreach ($c in $kv.Value.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $n = $c.GetCommandName()
        if (-not $n -or $n -notmatch '-Az') { continue }
        $ps = @($c.CommandElements |
                Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } |
                ForEach-Object { $_.ParameterName })
        if (@($ps | Where-Object { $_ -in $qualifyingParams }).Count -gt 0) { continue }
        if (@($ps | Where-Object { $_ -in $namingParams }).Count -eq 0) { continue }
        $implicit += "$fileName`:$($c.Extent.StartLineNumber)  $n -$(($ps | Where-Object { $_ -in $namingParams }) -join ' -')"
    }
}
Assert-True 'No Az call resolves its subscription from the context' ($implicit.Count -eq 0) `
    (($implicit -join "`n") + "`nAddress the resource by its full resource id, or bind the context with Get-FoundrySubscriptionContext first.")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Test fixtures do not rot'

# A hardcoded retirement date in the tenant stub turned the suite red on its own the day
# real time caught up with it: the fixture had silently changed meaning - "retires in 14
# days" had become "retires in 7" - while the code under test was still correct. Any
# date-based fixture has to be an offset from now.
$fixtureFiles = @(Get-ChildItem -Path $PSScriptRoot -Filter '*.ps1' -ErrorAction SilentlyContinue)
$hardDates = @()
foreach ($f in $fixtureFiles) {
    $lines = @(Get-Content -LiteralPath $f.FullName)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line -match '^\s*#') { continue }
        # A model VERSION is legitimately a fixed string that looks like a date
        # ('2024-07-18'), so only flag literals actually used as a moment in time: a
        # full ISO timestamp, or a date on a line that is about retirement.
        $isTimestamp = $line -match "'\d{4}-\d{2}-\d{2}T"
        $isDateInTimeContext = ($line -match "'\d{4}-\d{2}-\d{2}") -and
                               ($line -match 'deprecat|retire|Retires|expire|RetiresOn')
        if (-not $isTimestamp -and -not $isDateInTimeContext) { continue }
        if ($line -match 'AddDays|AddYears|AddMonths|UtcNow') { continue }
        # A PINNED CLOCK is the opposite problem and entirely correct: a fixed instant
        # handed to the code under test (-Now, -RefreshedAt) makes an assertion
        # deterministic. What rots is fixed DATA compared against the real clock. That
        # distinction cannot be made reliably from the syntax, so it is declared.
        if ($line -match 'fixed-clock: intentional') { continue }
        $hardDates += "$($f.Name):$($i + 1)  $($line.Trim())"
    }
}
Assert-True 'No absolute dates in the test fixtures' ($hardDates.Count -eq 0) `
    (($hardDates -join "`n") + "`nExpress it as an offset - [DateTime]::UtcNow.AddDays(n) - or the fixture changes meaning as time passes.")

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Sign-in policy'

# Device code authentication is blocked by Conditional Access in this tool's home tenant,
# and commonly elsewhere - it is a standard phishing-resistance control. Offering a
# blocked flow to someone who is already stuck wastes their time and looks broken. It
# must therefore never be reachable unless the operator asked for it.
$showText = Get-Content -Raw -LiteralPath (Join-Path $root 'Public/Show-FoundryAdmin.ps1')

Assert-True 'Show-FoundryAdmin gates device code behind a switch' `
    ($showText -match '\[switch\]\$AllowDeviceCode')

# Every place that starts a device-code sign-in must be guarded by that switch.
$deviceStarts = [regex]::Matches($showText, "StartSignIn\s+'devicecode'")
$guarded = [regex]::Matches($showText, "AllowDeviceCode[\s\S]{0,600}?StartSignIn\s+'devicecode'")
Assert-True 'Every device-code sign-in is behind the AllowDeviceCode switch' `
    ($deviceStarts.Count -gt 0 -and $guarded.Count -eq $deviceStarts.Count) `
    "$($deviceStarts.Count) device-code start(s), $($guarded.Count) guarded"

Assert-True 'The default sign-in is the browser' ($showText -match "StartSignIn\s+'browser'")

# Connect-AzAccount interacts. A runspace with no host throws "does not support user
# interaction" before it ever reaches Azure, which is exactly how a working sign-in was
# broken once. The sign-in job must be handed the real host.
$signInJob = [regex]::Match($showText, '(?s)\$si\.Job\s*=\s*Start-FoundryUiJob.*?\n\n')
Assert-True 'The sign-in job passes the real host into its runspace' `
    ($signInJob.Success -and $signInJob.Value -match '-CallerHost')
Assert-True 'The sign-in job runs STA, for the account picker and browser handoff' `
    ($signInJob.Success -and $signInJob.Value -match "-Apartment\s+'STA'")
Assert-True 'A host that cannot prompt falls back to signing in inline' `
    ($showText -match 'Test-FoundryInteractionError')

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Manifest'

$psd1 = Join-Path $root 'FoundryAdmin.psd1'
$manifest = Import-PowerShellDataFile -LiteralPath $psd1
$exportAst = [regex]::Match($psm1Text, '(?s)Export-ModuleMember\s+-Function\s+@\((.*?)\n\)')
Assert-True 'Manifest lists a RootModule' ([bool]$manifest.RootModule)
Assert-True 'Manifest version parses' ([bool]([version]$manifest.ModuleVersion))

if ($exportAst.Success) {
    $exported = [regex]::Matches($exportAst.Groups[1].Value, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }
    $notInManifest = @($exported | Where-Object { $manifest.FunctionsToExport -notcontains $_ })
    $notExported   = @($manifest.FunctionsToExport | Where-Object { $exported -notcontains $_ })
    Assert-True 'Manifest exports match Export-ModuleMember' (($notInManifest.Count + $notExported.Count) -eq 0) `
        ("missing from manifest: " + ($notInManifest -join ', ') + "`nmissing from module: " + ($notExported -join ', '))

    # Exporting a name that is not defined gives a module that imports but cannot work.
    $undefinedExports = @($exported | Where-Object { -not $defined.Contains($_) })
    Assert-True 'Every exported function is defined' ($undefinedExports.Count -eq 0) ($undefinedExports -join ', ')
}

# ---------------------------------------------------------------------------------
Write-Host ''
if ($fail -eq 0) { Write-Host "$pass passed, 0 failed" -ForegroundColor Green }
else { Write-Host "$pass passed, $fail failed" -ForegroundColor Red }
Write-Host ''
exit ([int]($fail -gt 0))
