<#
.SYNOPSIS
    Checks every WinForms property name, enum value and static member the GUI uses.

.DESCRIPTION
    The GUI cannot be executed on a build agent, and a wrong enum name is a RUNTIME
    error: "Cannot convert value 'SingleBorder' to type System.Windows.Forms.BorderStyle"
    only appears the moment that line runs, on a machine with a screen. This check finds
    them without running anything.

    It walks the abstract syntax tree, infers the type of every variable assigned from
    New-Object (or from this project's New-FoundryForm / New-FoundryButton /
    New-FoundryLabel factories), then validates:

      $control.Property        = 'value'   property exists, value is a member of its enum
      $control.Sub.Property    = 'value'   the same, through property chains
      [System.Windows.Forms.X]::Member     the type has that enum member or static member

    On Windows it reflects over the real assemblies. Elsewhere it falls back to
    Tests/winforms-api.json, a metadata snapshot committed alongside it, so the check
    still runs on a Linux agent.

.EXAMPLE
    pwsh -File Tests/Test-WinFormsApi.ps1
#>
[CmdletBinding()]
param(
    # Report every resolved assignment, not just the failures.
    [switch]$Detailed
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$enums   = @{}
$props   = @{}
$base    = @{}
$methods = @{}
$source  = ''

# ---------------------------------------------------------------------------------
#  API surface: live reflection where possible, committed snapshot otherwise.
# ---------------------------------------------------------------------------------
$live = $false
try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $live = $true
}
catch { $live = $false }

if ($live) {
    $source = 'live reflection'
    foreach ($asm in @([System.Windows.Forms.Form].Assembly, [System.Drawing.Color].Assembly, [System.Drawing.Font].Assembly) | Sort-Object -Unique) {
        foreach ($t in $asm.GetExportedTypes()) {
            $n = $t.FullName
            if ($n -notmatch '^System\.(Windows\.Forms|Drawing)\.') { continue }
            if ($t.IsEnum) { $enums[$n] = @($t.GetEnumNames()); continue }
            $base[$n] = if ($t.BaseType) { $t.BaseType.FullName } else { $null }
            $d = @{}
            foreach ($p in $t.GetProperties()) { $d[$p.Name] = $p.PropertyType.FullName }
            if ($d.Count) { $props[$n] = $d }
            $m = New-Object System.Collections.Generic.List[string]
            foreach ($x in $t.GetMethods())    { [void]$m.Add($x.Name) }
            foreach ($x in $t.GetFields())     { [void]$m.Add($x.Name) }
            if ($m.Count) { $methods[$n] = @($m | Sort-Object -Unique) }
        }
    }
}
else {
    $snapshot = Join-Path $PSScriptRoot 'winforms-api.json'
    if (-not (Test-Path -LiteralPath $snapshot)) {
        Write-Host ''
        Write-Host '  SKIPPED - WinForms is not loadable here and Tests/winforms-api.json is missing.' -ForegroundColor Yellow
        Write-Host ''
        exit 0
    }
    $source = 'Tests/winforms-api.json'
    $j = Get-Content -Raw -LiteralPath $snapshot | ConvertFrom-Json
    foreach ($set in @(@{S = $j.enums; D = $enums}, @{S = $j.props; D = $props},
                       @{S = $j.base; D = $base}, @{S = $j.methods; D = $methods})) {
        foreach ($p in $set.S.PSObject.Properties) {
            $v = $p.Value
            # props are nested objects; convert to a hashtable for uniform lookup
            if ($v -is [System.Management.Automation.PSCustomObject]) {
                $h = @{}
                foreach ($q in $v.PSObject.Properties) { $h[$q.Name] = $q.Value }
                $set.D[$p.Name] = $h
            }
            else { $set.D[$p.Name] = $v }
        }
    }
}

# ---------------------------------------------------------------------------------
#  Walk the source
# ---------------------------------------------------------------------------------
$factory = @{
    'New-FoundryForm'   = 'System.Windows.Forms.Form'
    'New-FoundryButton' = 'System.Windows.Forms.Button'
    'New-FoundryLabel'  = 'System.Windows.Forms.Label'
}

$files = @(Get-ChildItem -Path $root -Recurse -Filter '*.ps1' |
           Where-Object { $_.FullName -notmatch '[\\/]Tests[\\/]' })

$assignments = New-Object System.Collections.ArrayList
$statics     = New-Object System.Collections.ArrayList

foreach ($f in $files) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$null)
    # A line ending in "# api-check: ignore" is a deliberate feature probe - assigning a
    # property that may not exist on this .NET version, inside try/catch. Not a defect.
    $lines = @(Get-Content -LiteralPath $f.FullName)
    $ignored = @{}
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'api-check:\s*ignore') { $ignored[$i + 1] = $true }
    }

    # Each function body is a scope, plus the file for top-level code. A statement inside
    # a function is therefore visited twice; duplicates are removed by file+line+member.
    $scopes = @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))
    $scopes += $ast

    foreach ($sc in $scopes) {
        $types = @{}
        $all = @($sc.FindAll({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))

        foreach ($a in $all) {
            if ($a.Left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $v = $a.Left.VariablePath.UserPath
            $rhs = $a.Right.Extent.Text
            if ($rhs -match 'New-Object\s+(System\.(?:Windows\.Forms|Drawing)\.[A-Za-z0-9_.]+)') { $types[$v] = $Matches[1]; continue }
            foreach ($k in $factory.Keys) {
                if ($rhs -match "(^|\s|\()$([regex]::Escape($k))(\s|$|\))") { $types[$v] = $factory[$k] }
            }
        }

        foreach ($a in $all) {
            if ($a.Left -isnot [System.Management.Automation.Language.MemberExpressionAst]) { continue }
            $chain = New-Object System.Collections.ArrayList
            $node = $a.Left
            while ($node -is [System.Management.Automation.Language.MemberExpressionAst]) {
                [void]$chain.Insert(0, [string]$node.Member.Value)
                $node = $node.Expression
            }
            if ($node -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $rootVar = $node.VariablePath.UserPath
            if (-not $types.ContainsKey($rootVar)) { continue }

            $lit = $null
            if ($a.Right -is [System.Management.Automation.Language.CommandExpressionAst] -and
                $a.Right.Expression -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
                $lit = $a.Right.Expression.Value
            }

            if ($ignored[$a.Extent.StartLineNumber]) { continue }
            [void]$assignments.Add([PSCustomObject]@{
                File = $f.Name; Line = $a.Extent.StartLineNumber
                Type = $types[$rootVar]; Chain = @($chain); Literal = $lit
                Text = ($a.Extent.Text -split "`n")[0].Trim()
            })
        }
    }

    foreach ($m in @($ast.FindAll({ $args[0] -is [System.Management.Automation.Language.MemberExpressionAst] }, $true))) {
        if ($m.Expression -isnot [System.Management.Automation.Language.TypeExpressionAst]) { continue }
        $tn = $m.Expression.TypeName.FullName
        if ($tn -notmatch '^System\.(Windows\.Forms|Drawing)\.') { continue }
        if ($ignored[$m.Extent.StartLineNumber]) { continue }
        [void]$statics.Add([PSCustomObject]@{
            File = $f.Name; Line = $m.Extent.StartLineNumber
            Type = $tn; Member = [string]$m.Member.Value
            Text = ($m.Extent.Text -split "`n")[0].Trim()
        })
    }
}

$assignments = @($assignments | Group-Object { "$($_.File)|$($_.Line)|$($_.Chain -join '.')" } | ForEach-Object { $_.Group[0] })
$statics     = @($statics | Group-Object { "$($_.File)|$($_.Line)|$($_.Type)|$($_.Member)" } | ForEach-Object { $_.Group[0] })

# ---------------------------------------------------------------------------------
#  Validate
# ---------------------------------------------------------------------------------
function Resolve-PropertyType {
    param([string]$TypeName, [string]$Property)
    $seen = @{}
    $t = $TypeName
    $chainComplete = $false
    while ($t -and -not $seen.ContainsKey($t)) {
        $seen[$t] = $true
        if (-not $props.ContainsKey($t) -and -not $base.ContainsKey($t)) { break }
        if ($props.ContainsKey($t) -and $props[$t].ContainsKey($Property)) {
            return @{ Found = $true; Type = $props[$t][$Property] }
        }
        if (-not $base.ContainsKey($t) -or -not $base[$t]) { $chainComplete = $true; break }
        $t = $base[$t]
    }
    # Ran off the end of the metadata (System.ComponentModel.Component and friends):
    # report "unknown" rather than "missing", so this never invents a failure.
    # Only call it missing when the whole chain stayed inside known metadata. If the
    # walk left it (an external base class), say "unknown" rather than invent a defect.
    if ($chainComplete -and $props.ContainsKey($TypeName)) { return @{ Found = $false; Type = $null } }
    return @{ Found = $null; Type = $null }
}

$badProperty = New-Object System.Collections.ArrayList
$badValue    = New-Object System.Collections.ArrayList
$badStatic   = New-Object System.Collections.ArrayList
$resolved = 0
$skipped  = 0

foreach ($a in $assignments) {
    $cur = $a.Type
    $ok = $true
    foreach ($member in $a.Chain) {
        $r = Resolve-PropertyType -TypeName $cur -Property $member
        if ($null -eq $r.Found) { $ok = $false; break }
        if (-not $r.Found) {
            [void]$badProperty.Add($a); $ok = $false; break
        }
        $cur = $r.Type
    }
    if (-not $ok) { $skipped++; continue }
    $resolved++

    if ($null -eq $a.Literal) { continue }
    if ($enums.ContainsKey($cur)) {
        # [Flags] enums legitimately take 'Top,Right'; PowerShell splits and ORs them.
        $parts = @($a.Literal -split ',' | ForEach-Object { $_.Trim() })
        $wrong = @($parts | Where-Object { $enums[$cur] -notcontains $_ })
        if ($wrong.Count -gt 0) {
            [void]$badValue.Add([PSCustomObject]@{
                Item = $a; EnumType = $cur; Valid = (@($enums[$cur]) | Sort-Object) -join ', '
            })
        }
    }
}

$unknownStaticTypes = @{}
foreach ($s in $statics) {
    $t = $s.Type
    if ($enums.ContainsKey($t)) {
        $parts = @($s.Member -split ',' | ForEach-Object { $_.Trim() })
        if (@($parts | Where-Object { $enums[$t] -notcontains $_ }).Count -gt 0) {
            [void]$badStatic.Add([PSCustomObject]@{
                Item = $s; Kind = 'enum member'; Valid = (@($enums[$t]) | Sort-Object) -join ', '
            })
        }
        continue
    }
    $known = ($props.ContainsKey($t) -and $props[$t].ContainsKey($s.Member)) -or
             ($methods.ContainsKey($t) -and $methods[$t] -contains $s.Member)
    if ($known) { continue }
    if (-not $props.ContainsKey($t) -and -not $methods.ContainsKey($t)) { $unknownStaticTypes[$t] = $true; continue }
    $valid = @()
    if ($props.ContainsKey($t))   { $valid += $props[$t].Keys }
    if ($methods.ContainsKey($t)) { $valid += $methods[$t] }
    [void]$badStatic.Add([PSCustomObject]@{
        Item = $s; Kind = 'static member'
        Valid = ((@($valid | Sort-Object -Unique) | Select-Object -First 25) -join ', ')
    })
}

# ---------------------------------------------------------------------------------
Write-Host ''
Write-Host "WinForms API check  (API surface from $source)" -ForegroundColor Cyan
Write-Host ''
Write-Host "  member assignments : $($assignments.Count)  ($resolved fully resolved, $skipped outside the known metadata)"
Write-Host "  static references  : $($statics.Count)"
if ($unknownStaticTypes.Count) {
    Write-Host "  types with no metadata (skipped): $((@($unknownStaticTypes.Keys) | Sort-Object) -join ', ')" -ForegroundColor DarkGray
}
Write-Host ''

if ($Detailed) {
    foreach ($a in $assignments) { Write-Host "    $($a.File):$($a.Line)  $($a.Type).$($a.Chain -join '.')" -ForegroundColor DarkGray }
    Write-Host ''
}

$fail = 0

if ($badProperty.Count -eq 0) { Write-Host '  PASS  Every property assigned exists on its control' -ForegroundColor Green }
else {
    Write-Host "  FAIL  $($badProperty.Count) property name(s) do not exist" -ForegroundColor Red
    foreach ($a in $badProperty) {
        Write-Host "        $($a.File):$($a.Line)  $($a.Type).$($a.Chain -join '.')" -ForegroundColor DarkRed
        Write-Host "          $($a.Text)" -ForegroundColor DarkRed
    }
    $fail++
}

if ($badValue.Count -eq 0) { Write-Host '  PASS  Every string assigned to an enum property is a valid member' -ForegroundColor Green }
else {
    Write-Host "  FAIL  $($badValue.Count) invalid enum value(s)" -ForegroundColor Red
    foreach ($b in $badValue) {
        Write-Host "        $($b.Item.File):$($b.Item.Line)  $($b.Item.Text)" -ForegroundColor DarkRed
        Write-Host "          type  : $($b.EnumType)" -ForegroundColor DarkRed
        Write-Host "          valid : $($b.Valid)" -ForegroundColor DarkRed
    }
    $fail++
}

if ($badStatic.Count -eq 0) { Write-Host '  PASS  Every [Type]::Member reference resolves' -ForegroundColor Green }
else {
    Write-Host "  FAIL  $($badStatic.Count) invalid static/enum reference(s)" -ForegroundColor Red
    foreach ($b in $badStatic) {
        Write-Host "        $($b.Item.File):$($b.Item.Line)  $($b.Item.Text)" -ForegroundColor DarkRed
        Write-Host "          not a valid $($b.Kind) of $($b.Item.Type)" -ForegroundColor DarkRed
        Write-Host "          valid : $($b.Valid)" -ForegroundColor DarkRed
    }
    $fail++
}

Write-Host ''
if ($fail -eq 0) { Write-Host '3 passed, 0 failed' -ForegroundColor Green }
else { Write-Host "$(3 - $fail) passed, $fail failed" -ForegroundColor Red }
Write-Host ''
exit ([int]($fail -gt 0))
