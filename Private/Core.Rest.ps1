# =====================================================================================
#  ARM REST core
#
#  Everything that talks to Azure goes through Invoke-FoundryRest so that retry,
#  throttling and cancellation are implemented exactly once.
#
#  Why this matters here: a tenant-wide scan issues hundreds of calls in a burst, which
#  is precisely the shape ARM rate-limits. Without Retry-After handling the scan fails
#  halfway through with a 429 and looks like a bug.
# =====================================================================================

$script:RestStats = [PSCustomObject]@{ Calls = 0; Retries = 0; Throttled = 0; Failed = 0 }

function Reset-FoundryRestStats {
    [CmdletBinding()]
    param()
    $script:RestStats = [PSCustomObject]@{ Calls = 0; Retries = 0; Throttled = 0; Failed = 0 }
}

function Get-FoundryRestStats {
    [CmdletBinding()]
    param()
    $script:RestStats
}

function New-FoundryCancellation {
    <#
    .SYNOPSIS
        Creates a cancellation handle a long scan can poll.
    .DESCRIPTION
        A plain synchronized hashtable rather than a CancellationTokenSource, because this
        has to be readable from a background runspace and settable from the UI thread
        without either side needing to marshal.
    #>
    [CmdletBinding()]
    param()
    [hashtable]::Synchronized(@{ Cancelled = $false; Reason = '' })
}

function Stop-FoundryOperation {
    <# Signals cancellation on a handle from New-FoundryCancellation. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Cancellation,
        [string]$Reason = 'Cancelled by user'
    )
    if ($null -ne $Cancellation) {
        $Cancellation.Cancelled = $true
        $Cancellation.Reason = $Reason
    }
}

function Test-FoundryCancelled {
    <# True when the caller has asked us to stop. #>
    [CmdletBinding()]
    param($Cancellation)
    if ($null -eq $Cancellation) { return $false }
    return [bool]$Cancellation.Cancelled
}

function Invoke-FoundryRest {
    <#
    .SYNOPSIS
        One ARM call, with retry, throttling and cancellation.
    .PARAMETER Path
        ARM path beginning with /subscriptions/... (api-version included).
    .PARAMETER Uri
        Absolute URL - used for nextLink pagination.
    .PARAMETER MaxAttempts
        Total attempts including the first. Only retryable statuses consume attempts.
    .PARAMETER Cancellation
        Handle from New-FoundryCancellation.
    .OUTPUTS
        PSCustomObject with StatusCode, Content, Json (parsed, or $null), Success, Error.
    .NOTES
        Retry policy:
          429            -> always retry, honour Retry-After
          408, 5xx       -> retry with exponential backoff
          other 4xx      -> DO NOT retry. A 400/403/404 is a decision, not a hiccup;
                            retrying just multiplies the wait before the user sees why.
    #>
    [CmdletBinding()]
    param(
        [string]$Path,
        [string]$Uri,
        [ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')]
        [string]$Method = 'GET',
        [string]$Payload,
        $Context,
        [int]$MaxAttempts = 5,
        [int]$BaseDelayMs = 800,
        [int]$MaxDelayMs = 30000,
        $Cancellation
    )

    if ([string]::IsNullOrWhiteSpace($Path) -and [string]::IsNullOrWhiteSpace($Uri)) {
        throw 'Invoke-FoundryRest needs either -Path or -Uri.'
    }

    $target = if ($Uri) { $Uri } else { $Path }
    $attempt = 0

    while ($true) {
        if (Test-FoundryCancelled -Cancellation $Cancellation) {
            return [PSCustomObject]@{
                StatusCode = 0; Content = ''; Json = $null
                Success = $false; Error = 'Cancelled'; Cancelled = $true
            }
        }

        $attempt++
        $script:RestStats.Calls++

        $splat = @{ Method = $Method; ErrorAction = 'Stop' }
        if ($Uri)     { $splat['Uri'] = $Uri }     else { $splat['Path'] = $Path }
        if ($Payload) { $splat['Payload'] = $Payload }
        if ($Context) { $splat['DefaultProfile'] = $Context }

        $response = $null
        $transportError = $null
        try {
            $response = Invoke-AzRestMethod @splat
        }
        catch {
            $transportError = $_
        }

        if ($null -ne $response) {
            $code = [int]$response.StatusCode

            if ($code -ge 200 -and $code -lt 300) {
                $json = $null
                if ($response.Content) {
                    try { $json = $response.Content | ConvertFrom-Json -ErrorAction Stop } catch { $json = $null }
                }
                return [PSCustomObject]@{
                    StatusCode = $code; Content = $response.Content; Json = $json
                    Success = $true; Error = $null; Cancelled = $false
                }
            }

            $retryable = ($code -eq 429 -or $code -eq 408 -or $code -ge 500)
            if ($code -eq 429) { $script:RestStats.Throttled++ }

            if (-not $retryable -or $attempt -ge $MaxAttempts) {
                $script:RestStats.Failed++
                $json = $null
                if ($response.Content) {
                    try { $json = $response.Content | ConvertFrom-Json -ErrorAction Stop } catch { $json = $null }
                }
                return [PSCustomObject]@{
                    StatusCode = $code; Content = $response.Content; Json = $json
                    Success = $false
                    Error = "HTTP $code$(if (-not $retryable) { ' (not retryable)' } else { ' after ' + $attempt + ' attempts' })"
                    Cancelled = $false
                }
            }

            # Honour Retry-After when the service tells us how long to wait.
            $delay = 0
            try {
                $ra = $null
                if ($response.Headers) {
                    foreach ($h in $response.Headers) {
                        if ($h.Key -and $h.Key.ToString().ToLowerInvariant() -eq 'retry-after') {
                            $ra = ($h.Value | Select-Object -First 1); break
                        }
                    }
                }
                if ($ra) {
                    $seconds = 0
                    if ([int]::TryParse([string]$ra, [ref]$seconds) -and $seconds -gt 0) {
                        $delay = [Math]::Min($seconds * 1000, $MaxDelayMs)
                    }
                }
            }
            catch { $delay = 0 }

            if ($delay -le 0) {
                # Exponential backoff with jitter, so a burst of parallel callers does not
                # retry in lockstep and re-throttle itself.
                $delay = [Math]::Min($BaseDelayMs * [Math]::Pow(2, $attempt - 1), $MaxDelayMs)
                $delay = [int]($delay * (0.7 + (Get-Random -Minimum 0 -Maximum 60) / 100.0))
            }

            $script:RestStats.Retries++
            Write-FoundryLog -Message "HTTP $code on $target - retry $attempt/$MaxAttempts in $([int]$delay)ms" -Level WARN | Out-Null
            Start-Sleep -Milliseconds $delay
            continue
        }

        # Transport-level failure (DNS, TLS, socket). Treat as retryable.
        if ($attempt -ge $MaxAttempts) {
            $script:RestStats.Failed++
            return [PSCustomObject]@{
                StatusCode = 0; Content = ''; Json = $null
                Success = $false; Error = "$($transportError.Exception.Message)"; Cancelled = $false
            }
        }

        $delay = [int][Math]::Min($BaseDelayMs * [Math]::Pow(2, $attempt - 1), $MaxDelayMs)
        $script:RestStats.Retries++
        Write-FoundryLog -Message "Transport error on $target - retry $attempt/$MaxAttempts in ${delay}ms" -Level WARN | Out-Null
        Start-Sleep -Milliseconds $delay
    }
}

function Invoke-FoundryRestPaged {
    <#
    .SYNOPSIS
        Follows nextLink and returns the concatenated .value arrays.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        $Context,
        $Cancellation,
        [int]$MaxPages = 100,
        # Called once per page. A region catalog can run to many pages, and without this
        # the caller has nothing to show for the wait.
        [scriptblock]$Progress
    )

    $all = New-Object System.Collections.Generic.List[object]
    $uri = $null
    $page = 0

    while ($true) {
        $page++
        if ($page -gt $MaxPages) {
            Write-FoundryLog -Message "Stopped paging after $MaxPages pages on $Path" -Level WARN | Out-Null
            break
        }
        if (Test-FoundryCancelled -Cancellation $Cancellation) { break }
        if ($Progress) { & $Progress $page $all.Count }

        $r = if ($uri) {
            Invoke-FoundryRest -Uri $uri -Method GET -Context $Context -Cancellation $Cancellation
        } else {
            Invoke-FoundryRest -Path $Path -Method GET -Context $Context -Cancellation $Cancellation
        }

        if (-not $r.Success) {
            if ($page -eq 1) { throw "Request failed: $($r.Error). $($r.Content)" }
            break
        }

        if ($r.Json -and $r.Json.value) { foreach ($v in $r.Json.value) { $all.Add($v) | Out-Null } }
        if ($r.Json -and $r.Json.nextLink) { $uri = [string]$r.Json.nextLink } else { break }
    }

    [object[]]$all.ToArray()
}
