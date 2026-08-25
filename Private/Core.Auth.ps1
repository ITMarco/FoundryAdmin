# =====================================================================================
#  Sign-in
#
#  Interactive Azure sign-in is fussier than it looks, and three separate symptoms all
#  trace back to how it was being called:
#
#   1. "After the session expires, the redirect goes to a non-existent port."
#      Browser auth spins up a throwaway HTTP listener on 127.0.0.1:<random port> and
#      hands Entra that port as the redirect URI. The listener dies with the flow. When a
#      SECOND sign-in starts on top of a stale context, MSAL can resume the earlier
#      authorization request - whose port is long gone - so the browser lands on a dead
#      port and the sign-in never completes. Clearing the context and the token cache
#      first forces a brand new request, and therefore a live port.
#
#   2. "It hangs on 'Signing in - finish the login in your browser'."
#      Connect-AzAccount was called on the UI thread. While it waits for the browser the
#      message loop is blocked, so the window is genuinely frozen - and if the redirect
#      above never arrives, it waits a very long time. It now runs in a background
#      runspace with a deadline.
#
#   3. "After expiration, the login fails."
#      An expired context is not the same as no context. Az tries a silent refresh
#      against a refresh token that is gone, fails in a way that reads like a bug, and
#      leaves the half-dead context in place. Reset first, then authenticate.
#
#  Two ways round the redirect, and the choice matters:
#
#    WAM (Web Account Manager) is the Windows account broker. It uses the OS account
#    picker instead of a browser redirect, so there is no listener and no port to get
#    wrong. It is the fallback this tool offers, because it is the one enterprises
#    actually permit.
#
#    Device code also avoids the redirect, but Conditional Access commonly BLOCKS it -
#    it is a standard phishing-resistance control, and it is disabled in this tool's
#    home tenant. Offering a blocked flow to a stuck user is worse than offering
#    nothing, so it is off by default and reachable only via -AllowDeviceCode.
# =====================================================================================

# $IsWindows is a PowerShell 6+ automatic variable. Windows PowerShell 5.1 is
# Windows-only by definition, so its absence means Windows.
$script:IsWindowsPlatform = $true
if (Get-Variable -Name IsWindows -Scope Global -ErrorAction SilentlyContinue) {
    $script:IsWindowsPlatform = [bool]$IsWindows
}

function Test-FoundryAuthError {
    <#
    .SYNOPSIS
        True when a failure means "the session is gone", not "this call failed".
    .DESCRIPTION
        Used to turn an expired token into "sign in again" instead of an opaque error.
        Deliberately matches on the well-known AAD error codes as well as the prose,
        because the prose is localised and the codes are not.
    #>
    [CmdletBinding()]
    param([string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }

    $patterns = @(
        'AADSTS700082'          # refresh token expired due to inactivity
        'AADSTS50173'           # token revoked, credentials changed
        'AADSTS50078'           # re-authentication required
        'AADSTS50076'           # MFA required
        'AADSTS700084'          # refresh token issued to a session that has ended
        'InteractiveAuthenticationRequired'
        'invalid_grant'
        'ExpiredAuthenticationToken'
        'AuthenticationFailed'
        'Run Connect-AzAccount'
        'no longer valid'
        'token is expired'
        'expired token'
        'has expired'
    )
    foreach ($p in $patterns) {
        if ($Message -match [regex]::Escape($p)) { return $true }
    }
    # 401 on its own is authentication; 403 is authorisation and must NOT be treated as
    # an expiry, or a permissions problem sends the user round a pointless sign-in loop.
    if ($Message -match '\b401\b' -or $Message -match 'Unauthorized') { return $true }
    $false
}

function Reset-FoundryAuthState {
    <#
    .SYNOPSIS
        Drops the current context and cached tokens so the next sign-in starts clean.
    .DESCRIPTION
        Best effort by design: on a fresh process there is nothing to clear and both
        calls are expected to fail. Never throws - failing to tidy up must not block the
        sign-in it is tidying up for.
    #>
    [CmdletBinding()]
    param($StatusSink)

    if ($StatusSink) { $StatusSink.Status = 'Clearing the previous session...' }

    try { Disconnect-AzAccount -ErrorAction SilentlyContinue | Out-Null } catch { }
    try { Clear-AzContext -Scope Process -Force -ErrorAction SilentlyContinue | Out-Null } catch { }

    Write-FoundryLog -Message 'Cleared the cached Azure context and tokens before signing in.' -Level INFO | Out-Null
}

function Get-FoundryDeviceCodeMessage {
    <#
    .SYNOPSIS
        Picks the device-code instruction out of Az's warning/information output.
    .DESCRIPTION
        Az prints "To sign in, use a web browser to open the page https://microsoft.com/devicelogin
        and enter the code XXXXXXXXX to authenticate." on a stream, not as a return value.
        In a background runspace nobody sees it, so the poller has to fish it out and put
        it on screen - otherwise device-code sign-in is a window that waits forever for a
        code the user was never shown.
    .OUTPUTS
        PSCustomObject with Url, Code and Text, or $null when no code is present yet.
    #>
    [CmdletBinding()]
    param([string[]]$Lines)

    foreach ($line in @($Lines)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -notmatch 'devicelogin|device code|enter the code') { continue }

        $url = ''
        $code = ''
        $m = [regex]::Match($line, 'https?://\S+')
        if ($m.Success) { $url = $m.Value.TrimEnd('.', ',') }
        # Device codes are upper-case alphanumeric, 8+ characters.
        $m = [regex]::Match($line, '\b([A-Z0-9]{8,})\b')
        if ($m.Success) { $code = $m.Groups[1].Value }

        if ($url -or $code) {
            return [PSCustomObject]@{ Url = $url; Code = $code; Text = $line.Trim() }
        }
    }
    $null
}

function Test-FoundryWamAvailable {
    <#
    .SYNOPSIS
        True when this Az version can sign in through the Windows account broker.
    .DESCRIPTION
        WAM arrived in Az.Accounts 2.13 as an opt-in config value and is the default on
        Windows in recent versions. Probing the config is the only honest test: the
        parameter simply does not exist on older modules.
    #>
    [CmdletBinding()]
    param()

    if (-not $script:IsWindowsPlatform) { return $false }
    try {
        $null = Get-Command Update-AzConfig -ErrorAction Stop
        $null = (Get-AzConfig -EnableLoginByWam -ErrorAction Stop)
        return $true
    }
    catch { return $false }
}

function Test-FoundryPolicyBlock {
    <#
    .SYNOPSIS
        True when a sign-in failed because policy forbids that flow, not because it broke.
    .DESCRIPTION
        Conditional Access blocking device code is the case this exists for: the error is
        a policy decision, and telling the user to retry is useless advice.
    #>
    [CmdletBinding()]
    param([string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    foreach ($p in @(
        'AADSTS53003'      # blocked by Conditional Access
        'AADSTS50005'      # device authentication not permitted
        'AADSTS50158'      # external security challenge not satisfied
        'AADSTS7000218'    # client assertion / flow not allowed
        'AADSTS165000'     # invalid request for this flow
        'device code flow is disabled'
        'not allowed by policy'
        'blocked by Conditional Access'
    )) {
        if ($Message -match [regex]::Escape($p)) { return $true }
    }
    $false
}

function Test-FoundryInteractionError {
    <#
    .SYNOPSIS
        True when a command failed because its host cannot prompt.
    .DESCRIPTION
        The signature of running an interactive cmdlet in a runspace with no host. It is
        not an Azure problem at all, so it must not be reported as one - and the remedy
        is to run the command somewhere that CAN prompt, not to retry it where it is.
    #>
    [CmdletBinding()]
    param([string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    foreach ($p in @(
        'does not support user interaction'
        'prompts the user failed'
        'Windows PowerShell workflows'
        'HostException'
    )) {
        if ($Message -match [regex]::Escape($p)) { return $true }
    }
    $false
}

function Test-FoundryTenantTokenError {
    <#
    .SYNOPSIS
        True when a sign-in worked but a token for a SPECIFIC TENANT could not be got.
    .DESCRIPTION
        Signing in to one tenant does not get you tokens for the others the account can
        reach. Conditional Access and MFA are evaluated per tenant, so Az signs you in,
        then warns per tenant it could not reach:

            Unable to acquire token for tenant '<guid>' ... User interaction is required.
            ... please rerun 'Connect-AzAccount' with additional parameter '-TenantId'

        That is not a failure of the sign-in and not an expiry. The remedy is to sign in
        AGAIN naming the tenant you actually want, which is what the tenant picker does.
    #>
    [CmdletBinding()]
    param([string]$Message)

    if ([string]::IsNullOrWhiteSpace($Message)) { return $false }
    foreach ($p in @(
        'Unable to acquire token for tenant'
        'Authentication failed against tenant'
        "additional parameter '-TenantId'"
    )) {
        if ($Message -match [regex]::Escape($p)) { return $true }
    }
    $false
}

function Get-FoundryTenantList {
    <#
    .SYNOPSIS
        Every tenant the signed-in account can reach, newest context first.
    .DESCRIPTION
        Returns id and a display name. Degrades to just the context's own tenant rather
        than throwing: a partial list is still useful, and this drives a picker.
    #>
    [CmdletBinding()]
    param($Context)

    $out = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($t in @(Get-AzTenant -DefaultProfile $Context -ErrorAction Stop)) {
            $name = ''
            foreach ($p in @('Name', 'DisplayName', 'Directory', 'DefaultDomain')) {
                if ($t.PSObject.Properties.Name -contains $p -and $t.$p) { $name = [string]$t.$p; break }
            }
            [void]$out.Add([PSCustomObject]@{
                TenantId = [string]$t.Id
                Name     = $name
                Display  = if ($name) { "$name  ($($t.Id))" } else { [string]$t.Id }
            })
        }
    }
    catch {
        Write-FoundryLog -Message "Could not list tenants: $($_.Exception.Message)" -Level WARN | Out-Null
    }

    if ($out.Count -eq 0 -and $Context -and $Context.Tenant -and $Context.Tenant.Id) {
        [void]$out.Add([PSCustomObject]@{
            TenantId = [string]$Context.Tenant.Id; Name = ''; Display = [string]$Context.Tenant.Id
        })
    }
    $out.ToArray()
}

function Connect-FoundryAccount {
    <#
    .SYNOPSIS
        Signs in to Azure and returns the resulting context.

    .PARAMETER Fresh
        Clear the existing context and cached tokens first. Use this for every sign-in
        that is not the very first one - see the note at the top of this file about dead
        redirect ports.

    .PARAMETER UseWam
        Sign in through the Windows account broker instead of the browser. No redirect
        and no listener, so the dead-port failure cannot happen. This is the fallback to
        prefer: unlike device code, it is not something Conditional Access typically
        forbids.

    .PARAMETER DeviceCode
        Device code authentication. Also avoids the redirect, but is **commonly blocked
        by Conditional Access** and must therefore never be offered unprompted. The
        instruction is written to Az's warning stream; the caller surfaces it.

    .PARAMETER TenantId
        Sign in to a specific tenant. Worth passing whenever it is known: it gets a token
        that actually works for that tenant, AND it stops Az prompting "Select a tenant
        and subscription" on the console - a prompt that appears behind the window, where
        nobody is looking.

    .PARAMETER SubscriptionId
        Select this subscription at sign-in. Also suppresses the console prompt.

    .OUTPUTS
        The new Azure context.
    #>
    [CmdletBinding()]
    param(
        [switch]$Fresh,
        [switch]$UseWam,
        [switch]$DeviceCode,
        [string]$TenantId,
        [string]$SubscriptionId,
        $StatusSink
    )

    if ($Fresh) { Reset-FoundryAuthState -StatusSink $StatusSink }

    if ($UseWam) {
        # Process scope only: this must not rewrite the user's saved Az preferences.
        try {
            Update-AzConfig -EnableLoginByWam $true -Scope Process -ErrorAction Stop | Out-Null
            Write-FoundryLog -Message 'Signing in through the Windows account broker (WAM).' -Level INFO | Out-Null
        }
        catch {
            throw ("This Az.Accounts version cannot use the Windows account broker: $($_.Exception.Message). " +
                   "Update-Module Az.Accounts, or sign in with the browser.")
        }
    }

    $splat = @{ ErrorAction = 'Stop' }
    if ($DeviceCode) { $splat['UseDeviceAuthentication'] = $true }
    if ($TenantId)       { $splat['Tenant'] = $TenantId }
    if ($SubscriptionId) { $splat['Subscription'] = $SubscriptionId }
    # -Force overwrites a same-named context instead of prompting, which nothing can
    # answer from a background runspace.
    $splat['Force'] = $true

    if ($StatusSink) {
        $StatusSink.Status = if ($DeviceCode) {
            'Waiting for you to enter the device code...'
        } elseif ($UseWam) {
            'Waiting for the Windows account picker...'
        } else {
            'Waiting for the browser to complete the sign-in...'
        }
    }

    $how = if ($DeviceCode) { 'device code' } elseif ($UseWam) { 'Windows account broker' } else { 'browser' }
    $where = if ($TenantId) { " into tenant $TenantId" } else { ' (no tenant specified)' }
    Write-FoundryLog -Message "Starting Azure sign-in ($how)$where$(if ($Fresh) { ', after clearing the previous session' } else { '' })." -Level STEP | Out-Null

    $null = Connect-AzAccount @splat

    $ctx = Get-AzContext
    if (-not $ctx -or -not $ctx.Account) {
        throw 'Sign-in reported success but produced no Azure context.'
    }
    if (-not $ctx.Subscription) {
        throw ("Signed in as $($ctx.Account.Id), but no subscription is accessible in tenant $($ctx.Tenant.Id). " +
               "If your subscriptions live in a different tenant, pick that tenant instead.")
    }
    if ($TenantId -and [string]$ctx.Tenant.Id -ne $TenantId) {
        # Asked for one tenant and got another: everything downstream would silently be
        # about the wrong directory.
        throw "Asked to sign in to tenant $TenantId but the context came back on $($ctx.Tenant.Id)."
    }

    Write-FoundryLog -Message "Signed in as $($ctx.Account.Id) (tenant $($ctx.Tenant.Id))." -Level OK | Out-Null
    $ctx
}
