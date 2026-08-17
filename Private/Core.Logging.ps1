# =====================================================================================
#  Logging
#
#  Three distinct sinks, deliberately separated:
#    * Buffer      - in-memory list, the source of truth for the console window.
#    * Diagnostics - per-run .log file. Verbose, disposable, for troubleshooting.
#    * Audit       - append-only .csv of CHANGES ONLY. Never rotated, never trimmed.
#                    This is what an auditor reads: who changed what, when, and whether
#                    it succeeded. Diagnostics answer "why did it break"; the audit log
#                    answers "who did this to my tenant".
#
#  The buffer is the source of truth, NOT the RichTextBox. RichTextBox.SelectionColor
#  needs a window handle, so anything logged before the console window is first shown
#  would otherwise be silently dropped.
# =====================================================================================

$script:LogBuffer        = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
$script:LogFilePath      = $null
$script:AuditFilePath    = $null
$script:LogRoot          = $null
$script:LogLevelsEnabled = @{ INFO = $true; OK = $true; WARN = $true; ERROR = $true; STEP = $true; DATA = $true }

function Initialize-FoundryLog {
    <#
    .SYNOPSIS
        Opens this run's diagnostic log and the persistent audit log.
    .DESCRIPTION
        Never throws. Logging failing must never stop the tool from working - if the disk
        is full or the path is denied, we degrade to in-memory only.
    #>
    [CmdletBinding()]
    param(
        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Root)) {
        $Root = $env:APPDATA
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:LOCALAPPDATA }
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $env:USERPROFILE }
        if ([string]::IsNullOrWhiteSpace($Root)) { $Root = [IO.Path]::GetTempPath() }
        $Root = Join-Path $Root 'FoundryAdmin'
    }

    $script:LogRoot = $Root

    try {
        $logDir = Join-Path $Root 'logs'
        if (-not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force -ErrorAction Stop | Out-Null
        }

        $stamp = [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
        $script:LogFilePath = Join-Path $logDir "foundryadmin-$stamp.log"
        Set-Content -LiteralPath $script:LogFilePath -Value '' -Encoding UTF8 -ErrorAction Stop

        # Audit lives beside the logs but is never rotated or cleared.
        $script:AuditFilePath = Join-Path $Root 'audit.csv'
        if (-not (Test-Path -LiteralPath $script:AuditFilePath)) {
            'Timestamp,Actor,Tenant,Subscription,Action,Target,Detail,Result' |
                Set-Content -LiteralPath $script:AuditFilePath -Encoding UTF8 -ErrorAction Stop
        }
    }
    catch {
        $script:LogFilePath = $null
        $script:AuditFilePath = $null
    }

    [PSCustomObject]@{
        LogFile   = $script:LogFilePath
        AuditFile = $script:AuditFilePath
        Root      = $script:LogRoot
    }
}

function Write-FoundryLog {
    <#
    .SYNOPSIS
        Records one diagnostic line to the buffer and the run log file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERROR', 'STEP', 'DATA')]
        [string]$Level = 'INFO'
    )

    if (-not $script:LogLevelsEnabled[$Level]) { return }

    $entry = [PSCustomObject]@{
        Time    = [DateTime]::Now
        Level   = $Level
        Message = $Message
    }

    # NOTE: explicit null test. An EMPTY collection is $false in PowerShell, so
    # "if ($script:LogBuffer)" would be false on the very first call and every entry
    # would be silently discarded forever.
    if ($null -ne $script:LogBuffer) { [void]$script:LogBuffer.Add($entry) }

    if ($script:LogFilePath) {
        try {
            $line = '{0}  [{1,-5}]  {2}' -f $entry.Time.ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
            Add-Content -LiteralPath $script:LogFilePath -Value $line -Encoding UTF8 -ErrorAction Stop
        }
        catch { }
    }

    $entry
}

function Write-FoundryAudit {
    <#
    .SYNOPSIS
        Records one CHANGE to the append-only audit log.
    .DESCRIPTION
        Call this for every mutating operation - and only for mutating operations. Reads do
        not belong here; that noise is what makes audit logs unreadable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$Target,
        [string]$Detail = '',
        [ValidateSet('Success', 'Failed', 'Skipped', 'Simulated')]
        [string]$Result = 'Success',
        [string]$Actor = '',
        [string]$Tenant = '',
        [string]$Subscription = ''
    )

    if ([string]::IsNullOrWhiteSpace($Actor)) { $Actor = $script:CurrentActor }
    if ([string]::IsNullOrWhiteSpace($Actor)) { $Actor = "$env:USERNAME@$env:USERDNSDOMAIN" }

    Write-FoundryLog -Message "AUDIT: $Action on '$Target' -> $Result$(if ($Detail) { " ($Detail)" })" `
                     -Level $(if ($Result -eq 'Failed') { 'ERROR' } else { 'OK' }) | Out-Null

    if (-not $script:AuditFilePath) { return }

    try {
        # Quote-and-escape so a comma or quote in a value cannot corrupt the CSV.
        $fields = @(
            [DateTime]::Now.ToString('o'), $Actor, $Tenant, $Subscription,
            $Action, $Target, $Detail, $Result
        ) | ForEach-Object { '"' + ([string]$_).Replace('"', '""') + '"' }

        Add-Content -LiteralPath $script:AuditFilePath -Value ($fields -join ',') -Encoding UTF8 -ErrorAction Stop
    }
    catch { }
}

function Get-FoundryLogBuffer {
    <# Returns every buffered diagnostic entry. #>
    [CmdletBinding()]
    param()
    ,[object[]]$script:LogBuffer
}

function Get-FoundryLogPath {
    <# Where this run is writing. #>
    [CmdletBinding()]
    param()
    [PSCustomObject]@{
        LogFile   = $script:LogFilePath
        AuditFile = $script:AuditFilePath
        Root      = $script:LogRoot
    }
}

function Set-FoundryLogActor {
    <# Records who is operating, for the audit log. #>
    [CmdletBinding()]
    param([string]$Actor)
    $script:CurrentActor = $Actor
}
