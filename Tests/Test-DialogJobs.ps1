<#
.SYNOPSIS
    Executes the background bodies the GUI hands to Start-FoundryUiJob.

.DESCRIPTION
    The edit dialog used to read the account key and the role assignments on the UI
    thread, which froze the window for as long as Microsoft Graph took to answer. Those
    reads now run in a background runspace.

    The runspace bodies are plain scriptblocks taking ($Context, $Arguments, $Sync) - no
    WinForms involved - so they can be pulled out of the GUI source and run here against
    stubs. That covers the part that actually talks to Azure, on a machine with neither.

    Bodies are discovered by their parameter signature, so a body added later is picked
    up without editing this file.

.EXAMPLE
    pwsh -File Tests/Test-DialogJobs.ps1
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
        if ($Detail) { Write-Host "        $Detail" -ForegroundColor DarkRed }
        $script:fail++
    }
}

# ---------------------------------------------------------------------------------
#  Stubs. Each one can be told to fail, so the degraded paths are exercised too.
# ---------------------------------------------------------------------------------
$script:FailKey = $false
$script:FailRoles = $false
$script:FailUser = $false

function Get-FoundryAccountKey {
    [CmdletBinding()] param($Context, $Row)
    if ($script:FailKey) { throw 'The client does not have authorization to perform action listKeys.' }
    [PSCustomObject]@{ Key1 = 'KEY-ONE-1234'; Key2 = 'KEY-TWO-5678' }
}

function Get-FoundryRoleAssignment {
    [CmdletBinding()] param($Context, $Row)
    if ($script:FailRoles) { throw 'Insufficient privileges to read role assignments.' }
    @(
        [PSCustomObject]@{ DisplayName = 'Marco'; ObjectId = 'aaa'; RoleDefinitionName = 'Cognitive Services User'; ObjectType = 'User';  IsInherited = $false }
        [PSCustomObject]@{ DisplayName = '';      ObjectId = 'bbb'; RoleDefinitionName = 'Reader';                  ObjectType = 'Group'; IsInherited = $true  }
    )
}

function Test-FoundryCancelled { [CmdletBinding()] param($Cancellation) $false }

function Get-AzADUser {
    [CmdletBinding()]
    # No $ErrorAction here: [CmdletBinding()] already supplies it as a common parameter,
    # and declaring it again is an error.
    param($UserPrincipalName, $Mail, $DefaultProfile)
    if ($script:FailUser) { return $null }
    if ($UserPrincipalName) { return [PSCustomObject]@{ Id = '11111111-2222-3333-4444-555555555555'; DisplayName = 'Marco Gombert' } }
    $null
}

$script:CatalogPageCalls = New-Object System.Collections.ArrayList

function Get-FoundryDeployableModel {
    [CmdletBinding()]
    param($Context, $SubscriptionId, $Location, $Cancellation, [scriptblock]$Progress)
    # Drive the progress callback the way a real paged catalog would.
    if ($Progress) { 1..3 | ForEach-Object { & $Progress $_ ($_ * 40); [void]$script:CatalogPageCalls.Add($_) } }
    @(
        [PSCustomObject]@{ Name = 'gpt-4o-mini'; Format = 'OpenAI'; Version = '2024-07-18' }
        [PSCustomObject]@{ Name = 'claude-opus-5'; Format = 'Anthropic'; Version = '1' }
    )
}

function Grant-FoundryRole {
    [CmdletBinding()] param($Context, $Row, $PrincipalId, $Role, $PrincipalDisplayName, $Confirm)
    [PSCustomObject]@{ Granted = $true }
}

function New-Sync { [hashtable]::Synchronized(@{ Status = ''; Result = $null; Error = $null; Done = $false; Cancel = @{ Cancelled = $false } }) }

# ---------------------------------------------------------------------------------
#  Find the runspace bodies in the GUI source
# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Background job bodies' -ForegroundColor Cyan
Write-Host ''

$bodies = @()
foreach ($f in @(Get-ChildItem -Path (Join-Path $root 'Gui') -Filter '*.ps1')) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
    foreach ($sb in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }, $true)) {
        $pb = $sb.ScriptBlock.ParamBlock
        if (-not $pb) { continue }
        $names = @($pb.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        if (($names -join ',') -ne 'Context,Arguments,Sync') { continue }
        $bodies += [PSCustomObject]@{
            File = $f.Name; Line = $sb.Extent.StartLineNumber
            # GetScriptBlock() rebuilds the real scriptblock from the AST. Trimming the
            # braces off the extent text instead eats the last statement's closing brace.
            Block = $sb.ScriptBlock.GetScriptBlock()
            Text = $sb.Extent.Text
        }
    }
}

Assert-True 'Found the background job bodies in the GUI source' ($bodies.Count -ge 3) "found $($bodies.Count)"
foreach ($b in $bodies) { Write-Host "        $($b.File):$($b.Line)" -ForegroundColor DarkGray }

$loadBody    = @($bodies | Where-Object { $_.Text -match 'Get-FoundryAccountKey' })    | Select-Object -First 1
$resolveBody = @($bodies | Where-Object { $_.Text -match 'Get-AzADUser' })             | Select-Object -First 1
$grantBody   = @($bodies | Where-Object { $_.Text -match 'Grant-FoundryRole' })        | Select-Object -First 1
$scanBody    = @($bodies | Where-Object { $_.Text -match 'Get-FoundryInventory' })     | Select-Object -First 1
$catalogBody = @($bodies | Where-Object { $_.Text -match 'Get-FoundryDeployableModel' }) | Select-Object -First 1

Assert-True 'The key/roles loader is a background body' ([bool]$loadBody)
Assert-True 'The principal resolver is a background body' ([bool]$resolveBody)
Assert-True 'The role grant is a background body' ([bool]$grantBody)
Assert-True 'The tenant scan is a background body' ([bool]$scanBody)
# The one that froze the Add tab: a paged ARM query on the UI thread.
Assert-True 'The model catalog load is a background body' ([bool]$catalogBody)

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Loading keys and roles'

if ($loadBody) {
    $row = [PSCustomObject]@{ AccountName = 'psec-testai-ai'; ResourceGroup = 'rg'; SubscriptionId = 's' }

    $sync = New-Sync
    $r = & $loadBody.Block $null @{ Row = $row } $sync
    Assert-True 'Returns the primary key' ("$($r.Key)" -eq 'KEY-ONE-1234') "got '$($r.Key)'"
    Assert-True 'Returns the role assignments' (@($r.Roles).Count -eq 2) "got $(@($r.Roles).Count)"
    Assert-True 'Reports progress while it runs' ([bool]$sync.Status) "status '$($sync.Status)'"
    Assert-True 'No key error on the happy path' ([string]::IsNullOrEmpty([string]$r.KeyError))
    Assert-True 'No roles error on the happy path' ([string]::IsNullOrEmpty([string]$r.RolesError))

    # A key read that fails must NOT abandon the roles: the two are independent, and the
    # common case is having rights to one but not the other.
    $script:FailKey = $true
    $sync = New-Sync
    $r = & $loadBody.Block $null @{ Row = $row } $sync
    Assert-True 'A failed key read is captured, not thrown' ([bool]$r.KeyError) "keyError '$($r.KeyError)'"
    Assert-True 'A failed key read still loads the roles' (@($r.Roles).Count -eq 2)
    $script:FailKey = $false

    $script:FailRoles = $true
    $sync = New-Sync
    $r = & $loadBody.Block $null @{ Row = $row } $sync
    Assert-True 'A failed role read is captured, not thrown' ([bool]$r.RolesError)
    Assert-True 'A failed role read still returns the key' ("$($r.Key)" -eq 'KEY-ONE-1234')
    $script:FailRoles = $false

    $script:FailKey = $true; $script:FailRoles = $true
    $sync = New-Sync
    $ok = $true
    try { $r = & $loadBody.Block $null @{ Row = $row } $sync } catch { $ok = $false }
    Assert-True 'Both failing still returns a result rather than throwing' ($ok -and $null -ne $r)
    $script:FailKey = $false; $script:FailRoles = $false
}

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Granting a role'

if ($resolveBody) {
    $sync = New-Sync
    $r = & $resolveBody.Block $null @{ Principal = 'marco@contoso.com' } $sync
    Assert-True 'A UPN resolves to an object id' ("$($r.ObjectId)" -eq '11111111-2222-3333-4444-555555555555') "got '$($r.ObjectId)'"
    Assert-True 'The confirmation text names the person' ("$($r.Display)" -like '*Marco Gombert*') "got '$($r.Display)'"

    # An object id must be accepted as-is - no directory lookup, so it still works for
    # service principals and for accounts the signed-in user cannot read.
    $guid = '99999999-8888-7777-6666-555555555555'
    $sync = New-Sync
    $r = & $resolveBody.Block $null @{ Principal = $guid } $sync
    Assert-True 'An object id is used directly' ("$($r.ObjectId)" -eq $guid) "got '$($r.ObjectId)'"

    $script:FailUser = $true
    $sync = New-Sync
    $threw = $false
    try { & $resolveBody.Block $null @{ Principal = 'ghost@contoso.com' } $sync } catch { $threw = $true; $msg = "$_" }
    Assert-True 'An unresolvable principal fails loudly' $threw
    Assert-True 'and the message says what to do instead' ($threw -and $msg -match 'object id') "msg '$msg'"
    $script:FailUser = $false
}

if ($grantBody) {
    $sync = New-Sync
    $r = & $grantBody.Block $null @{
        Row = [PSCustomObject]@{ AccountName = 'a' }; ObjectId = 'x'; Role = 'CognitiveServicesUser'; Display = 'd'
    } $sync
    Assert-True 'The grant body runs and reports progress' ([bool]$sync.Status) "status '$($sync.Status)'"
}

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host 'Loading the model catalog'

if ($catalogBody) {
    $script:CatalogPageCalls.Clear()
    $sync = New-Sync
    $r = & $catalogBody.Block $null @{ SubscriptionId = 'sub-aaa'; Location = 'westeurope' } $sync
    Assert-True 'Returns the deployable models' (@($r).Count -eq 2) "got $(@($r).Count)"
    Assert-True 'Passes a progress callback through to the catalog' ($script:CatalogPageCalls.Count -eq 3) `
        "callback fired $($script:CatalogPageCalls.Count) times"
    Assert-True 'The last status names the page it is on' ($sync.Status -match 'page 3') "status '$($sync.Status)'"
    Assert-True 'The status mentions how much it has read' ($sync.Status -match '120') "status '$($sync.Status)'"
}

# ---------------------------------------------------------------------------------
Write-Host ''
if ($fail -eq 0) { Write-Host "$pass passed, 0 failed" -ForegroundColor Green }
else { Write-Host "$pass passed, $fail failed" -ForegroundColor Red }
Write-Host ''
exit ([int]($fail -gt 0))
