# =====================================================================================
#  Settings - JSON defaults under %APPDATA%\FoundryAdmin
# =====================================================================================

$script:SettingsRoot = $null
$script:SettingsPath = $null

function Initialize-FoundrySettings {
    [CmdletBinding()]
    param([string]$Root)

    if ([string]::IsNullOrWhiteSpace($Root)) {
        $Root = $env:APPDATA
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:LOCALAPPDATA }
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:USERPROFILE }
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = [IO.Path]::GetTempPath() }
        $Root = Join-Path $Root 'FoundryAdmin'
    }

    $script:SettingsRoot = $Root
    $script:SettingsPath = Join-Path $Root 'settings.json'
    $script:SettingsPath
}

function Get-FoundrySettings {
    <#
    .SYNOPSIS
        Saved defaults as a hashtable. Returns an empty hashtable when absent or corrupt.
    #>
    [CmdletBinding()]
    param()

    if (-not $script:SettingsPath) { Initialize-FoundrySettings | Out-Null }

    $empty = @{}
    try {
        if (-not (Test-Path -LiteralPath $script:SettingsPath)) { return $empty }
        $json = Get-Content -LiteralPath $script:SettingsPath -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($json)) { return $empty }

        $obj = $json | ConvertFrom-Json -ErrorAction Stop
        $h = @{}
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
        return $h
    }
    catch {
        Write-FoundryLog -Message "Settings unreadable, using defaults: $($_.Exception.Message)" -Level WARN | Out-Null
        return $empty
    }
}

function Save-FoundrySettings {
    <#
    .SYNOPSIS
        Persists defaults. Never stores secrets - keys and tokens are deliberately excluded.

    .DESCRIPTION
        MERGES by default. Writing the file wholesale means any caller saving one value -
        "remember the tenant" - silently erases every other saved default, and the loss is
        invisible until someone notices their region reset. Pass -Replace to overwrite.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][hashtable]$Settings,
        [switch]$Replace
    )

    if (-not $script:SettingsPath) { Initialize-FoundrySettings | Out-Null }

    if (-not $Replace) {
        $merged = @{}
        foreach ($kv in (Get-FoundrySettings).GetEnumerator()) { $merged[$kv.Key] = $kv.Value }
        foreach ($kv in $Settings.GetEnumerator()) { $merged[$kv.Key] = $kv.Value }
        $Settings = $merged
    }

    # Defence in depth: even if a caller passes something sensitive, do not write it.
    $forbidden = @('ApiKey', 'Key1', 'Key2', 'Secret', 'ClientSecret', 'Password', 'Token')
    $clean = @{}
    foreach ($k in $Settings.Keys) {
        if ($forbidden -contains $k) {
            Write-FoundryLog -Message "Refusing to persist sensitive setting '$k'." -Level WARN | Out-Null
            continue
        }
        $clean[$k] = $Settings[$k]
    }
    $clean['SavedAt'] = [DateTime]::Now.ToString('s')

    $dir = Split-Path -Parent $script:SettingsPath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    ($clean | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    Write-FoundryLog -Message "Settings saved to $script:SettingsPath" -Level OK | Out-Null
    $script:SettingsPath
}

function Get-FoundrySettingsPath {
    [CmdletBinding()]
    param()
    if (-not $script:SettingsPath) { Initialize-FoundrySettings | Out-Null }
    $script:SettingsPath
}
