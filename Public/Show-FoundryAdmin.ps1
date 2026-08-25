function Show-FoundryAdmin {
    <#
    .SYNOPSIS
        Opens the FoundryAdmin window.

    .DESCRIPTION
        Header (tenant, account, sign-in) stays visible above a tab control:

            Manage LLMs   default tab - every deployment in the tenant, with search,
                          risk flags, usage, export, and double-click to edit
            Add LLM       deploy a new model

        Sign-in is interactive browser auth. If that fails - which it can after a session
        expires, see Private/Core.Auth.ps1 - the Windows account broker is offered as a
        fallback. Device code is NOT offered unless -AllowDeviceCode is set, because
        Conditional Access commonly forbids it.

    .PARAMETER ReadOnly
        Start with the global write brake on. Every mutating operation refuses and is
        recorded in the audit log as Simulated. Useful for demos and shared machines.

    .EXAMPLE
        Show-FoundryAdmin

    .EXAMPLE
        Show-FoundryAdmin -ReadOnly
    #>
    [CmdletBinding()]
    param(
        [switch]$ReadOnly,
        [int]$WarnDays = 30,
        [switch]$AutoLoad,
        # Device code sign-in is commonly forbidden by Conditional Access, so it is never
        # offered unless explicitly enabled. The fallback the UI offers is the Windows
        # account broker, which policy does not usually block.
        [switch]$AllowDeviceCode
    )

    # WinForms is loaded on demand, so the module still imports on a machine without it.
    Import-FoundryGui
    Initialize-FoundryUi

    if ($ReadOnly) { Set-FoundryReadOnly -Enabled $true }

    $settings = Get-FoundrySettings

    # Shared state every tab reads. ModulePath is needed because background runspaces
    # get a fresh session state and must re-import the module themselves.
    $State = [PSCustomObject]@{
        Context     = $null
        Form        = $null
        Inventory   = @()
        ModulePath  = (Join-Path $script:ModuleRoot 'FoundryAdmin.psd1')
        WarnDays    = $WarnDays
        Settings    = $settings
        ManageTab   = $null
        AddTab      = $null
        Subs        = @()
        Tenants     = @()
    }
    if (-not (Test-Path -LiteralPath $State.ModulePath)) {
        $State.ModulePath = Join-Path $script:ModuleRoot 'FoundryAdmin.psm1'
    }

    try { $State.Context = Get-AzContext } catch { $State.Context = $null }

    $form = New-FoundryForm -Title 'FoundryAdmin - Microsoft Foundry model management' -Width 1240 -Height 780
    $State.Form = $form

    # =============================================================================
    #  Header - always visible, above the tabs
    # =============================================================================
    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = 'Top'
    $header.Height = 72
    $header.BackColor = [System.Drawing.Color]::FromArgb(245, 246, 248)
    $header.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = 'FoundryAdmin'
    $lblTitle.Font = $script:UiFontTitle
    $lblTitle.Location = New-Object System.Drawing.Point(14, 10)
    $lblTitle.AutoSize = $true
    $header.Controls.Add($lblTitle)

    $lblTenant = New-Object System.Windows.Forms.Label
    $lblTenant.Location = New-Object System.Drawing.Point(16, 38)
    $lblTenant.AutoSize = $true
    $lblTenant.ForeColor = [System.Drawing.Color]::DimGray
    $lblTenant.Text = 'Not signed in'
    $header.Controls.Add($lblTenant)

    $btnSignIn = New-FoundryButton -Text 'Sign in...' -Width 130 -Height 30
    $btnSignIn.Anchor = 'Top,Right'
    $header.Controls.Add($btnSignIn)

    # An account can reach several tenants, and signing in to one does NOT get tokens for
    # the others - Conditional Access and MFA are evaluated per tenant. Az handles that by
    # prompting "Select a tenant and subscription" on the CONSOLE, which sits behind this
    # window where nobody looks. Choosing here instead means the tenant is always passed
    # explicitly, so that prompt never appears.
    $cboTenant = New-Object System.Windows.Forms.ComboBox
    $cboTenant.DropDownStyle = 'DropDownList'
    $cboTenant.Width = 300
    $cboTenant.Anchor = 'Top,Right'
    $cboTenant.DisplayMember = 'Display'
    $cboTenant.Visible = $false
    $header.Controls.Add($cboTenant)

    $btnLog = New-FoundryButton -Text 'Show log' -Width 100 -Height 30
    $btnLog.Anchor = 'Top,Right'
    $header.Controls.Add($btnLog)

    $chkReadOnly = New-Object System.Windows.Forms.CheckBox
    $chkReadOnly.Text = 'Read-only'
    $chkReadOnly.AutoSize = $true
    $chkReadOnly.Anchor = 'Top,Right'
    $chkReadOnly.Checked = [bool]$ReadOnly
    $chkReadOnly.ForeColor = [System.Drawing.Color]::FromArgb(138, 97, 0)
    $header.Controls.Add($chkReadOnly)

    # Anchor alone will not place these; position them on resize.
    $layoutHeader = {
        $right = $header.ClientSize.Width - 14
        $btnSignIn.Location = New-Object System.Drawing.Point(($right - $btnSignIn.Width), 12)
        $btnLog.Location = New-Object System.Drawing.Point(($right - $btnSignIn.Width - $btnLog.Width - 8), 12)
        $chkReadOnly.Location = New-Object System.Drawing.Point(
            ($right - $btnSignIn.Width - $btnLog.Width - $chkReadOnly.Width - 24), 18)
        $cboTenant.Location = New-Object System.Drawing.Point(($right - $cboTenant.Width), 44)
    }
    $header.Add_Resize({ & $layoutHeader })

    # =============================================================================
    #  Tabs
    # =============================================================================
    $tabs = New-Object System.Windows.Forms.TabControl
    $tabs.Dock = 'Fill'
    $tabs.Padding = New-Object System.Drawing.Point(12, 6)

    $manage = New-FoundryManageTab -State $State
    $add = New-FoundryAddTab -State $State
    $State.ManageTab = $manage
    $State.AddTab = $add

    [void]$tabs.TabPages.Add($manage.Page)
    [void]$tabs.TabPages.Add($add.Page)

    # Fill first, then the docked header, so Fill takes the remaining space.
    $form.Controls.Add($tabs)
    $form.Controls.Add($header)

    # =============================================================================
    #  Sign-in and population
    # =============================================================================

    $updateHeader = {
        if ($State.Context -and $State.Context.Account) {
            $t = $State.Context.Tenant
            $tenantText = if ($t -and $t.Id) { $t.Id } else { 'unknown tenant' }
            $tenantName = ''
            if ($t) {
                foreach ($p in @('Name', 'Directory', 'DisplayName')) {
                    if ($t.PSObject.Properties.Name -contains $p -and $t.$p) { $tenantName = [string]$t.$p; break }
                }
            }
            $lblTenant.Text = "Tenant: $(if ($tenantName) { "$tenantName  ($tenantText)" } else { $tenantText })    |    $($State.Context.Account.Id)"
            $lblTenant.ForeColor = [System.Drawing.Color]::FromArgb(40, 40, 40)
            $btnSignIn.Text = 'Switch account...'
        }
        else {
            $lblTenant.Text = 'Not signed in - click Sign in to continue'
            $lblTenant.ForeColor = [System.Drawing.Color]::Firebrick
            $btnSignIn.Text = 'Sign in...'
        }
        & $layoutHeader
    }

    # Remembering the tenant matters for more than convenience: passing it on the NEXT
    # sign-in is what stops Az prompting on the console.
    $refreshTenants = {
        try { $State.Tenants = @(Get-FoundryTenantList -Context $State.Context) }
        catch { $State.Tenants = @() }

        $script:SuppressTenantChange = $true
        $cboTenant.Items.Clear()
        foreach ($t in $State.Tenants) { [void]$cboTenant.Items.Add($t) }

        $current = if ($State.Context -and $State.Context.Tenant) { [string]$State.Context.Tenant.Id } else { '' }
        for ($i = 0; $i -lt $cboTenant.Items.Count; $i++) {
            if ($cboTenant.Items[$i].TenantId -eq $current) { $cboTenant.SelectedIndex = $i; break }
        }
        $script:SuppressTenantChange = $false

        # Only worth showing when there is a choice to make.
        $cboTenant.Visible = ($cboTenant.Items.Count -gt 1)
        if ($cboTenant.Items.Count -gt 1) {
            Write-FoundryLog -Message "Account can reach $($cboTenant.Items.Count) tenants; current is $current." -Level INFO | Out-Null
        }

        if ($current) {
            # Merges, so this cannot clobber the region or cost centre defaults.
            try {
                Save-FoundrySettings -Settings @{ TenantId = $current } | Out-Null
                $State.Settings['TenantId'] = $current
            }
            catch { }
        }
    }
    $script:RefreshTenants = $refreshTenants

    $cboTenant.Add_SelectedIndexChanged({
        if ($script:SuppressTenantChange) { return }
        $chosen = $script:SignInTenantCombo.SelectedItem
        if (-not $chosen) { return }

        $current = if ($State.Context -and $State.Context.Tenant) { [string]$State.Context.Tenant.Id } else { '' }
        if ($chosen.TenantId -eq $current) { return }

        # Switching tenant means a NEW interactive sign-in for that directory. There is no
        # way round it: the tokens are per tenant.
        [System.Windows.Forms.MessageBox]::Show(
            "Switching to tenant $($chosen.Display) needs a new sign-in for that directory - " +
            'tokens are issued per tenant, so the current one does not carry over.',
            'Switching tenant',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null

        & $script:StartSignIn 'browser' ([string]$chosen.TenantId)
    })
    $script:SignInTenantCombo = $cboTenant

    $populate = {
        if (-not $State.Context) { return }

        try {
            $State.Subs = Get-FoundrySubscriptionList -Context $State.Context
            Write-FoundryLog -Message "Found $(@($State.Subs).Count) subscription(s)." -Level OK | Out-Null

            $add.Suppress = $true
            $add.Sub.Items.Clear()
            foreach ($s in @($State.Subs)) {
                [void]$add.Sub.Items.Add([PSCustomObject]@{
                    Display = "$($s.Name)  ($($s.SubscriptionId))"
                    SubscriptionId = $s.SubscriptionId
                })
            }
            if ($add.Sub.Items.Count -gt 0) { $add.Sub.SelectedIndex = 0 }

            # Regions that actually support Cognitive Services accounts.
            $add.Region.Items.Clear()
            if ($add.Sub.SelectedItem) {
                $regions = Get-FoundryRegion -Context $State.Context -SubscriptionId $add.Sub.SelectedItem.SubscriptionId
                foreach ($r in @($regions)) { [void]$add.Region.Items.Add($r) }
            }
            $add.Suppress = $false

            # Prefer the saved default region, then West Europe, then the first.
            $wanted = [string]$State.Settings['Location']
            $idx = -1
            for ($i = 0; $i -lt $add.Region.Items.Count; $i++) {
                if ($wanted -and $add.Region.Items[$i].Location -eq $wanted) { $idx = $i; break }
            }
            if ($idx -lt 0) {
                for ($i = 0; $i -lt $add.Region.Items.Count; $i++) {
                    if ($add.Region.Items[$i].Location -eq 'westeurope') { $idx = $i; break }
                }
            }
            if ($idx -lt 0 -and $add.Region.Items.Count -gt 0) { $idx = 0 }
            if ($idx -ge 0) { $add.Region.SelectedIndex = $idx }   # fires the model load

            # Resource groups for the Add tab's editable combo.
            try {
                $add.Rg.Items.Clear()
                foreach ($g in (Get-AzResourceGroup -DefaultProfile $State.Context | Sort-Object ResourceGroupName)) {
                    [void]$add.Rg.Items.Add($g.ResourceGroupName)
                }
            }
            catch { }

            # Saved defaults.
            if ($State.Settings['CostCenter'] -and -not $add.Cost.Text) { $add.Cost.Text = [string]$State.Settings['CostCenter'] }
            if ($State.Settings['Owner'] -and -not $add.Owner.Text)     { $add.Owner.Text = [string]$State.Settings['Owner'] }
            if ($State.Settings['OrganizationName'] -and -not $add.Org.Text) { $add.Org.Text = [string]$State.Settings['OrganizationName'] }
            if ($State.Settings['CountryCode'] -and -not $add.Country.Text) { $add.Country.Text = [string]$State.Settings['CountryCode'] }
        }
        catch {
            $add.Suppress = $false
            $message = $_.Exception.Message
            Write-FoundryLog -Message "Startup population failed: $message" -Level ERROR | Out-Null

            if (Test-FoundryAuthError -Message $message) {
                # Drop the dead context so the header says "Not signed in" rather than
                # showing an account whose token no longer works.
                $State.Context = $null
                & $updateHeader
                [System.Windows.Forms.MessageBox]::Show(
                    'Your Azure session has expired, so nothing could be loaded.' + [Environment]::NewLine + [Environment]::NewLine +
                    'Sign in again from the header.',
                    'Session expired',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return
            }

            [System.Windows.Forms.MessageBox]::Show("$message", 'Could not load Azure data',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    }

    # =============================================================================
    #  Sign-in
    #
    #  Runs in a background runspace. Connect-AzAccount used to be called straight from
    #  this handler, which blocks the WinForms message loop for as long as the browser
    #  takes - the window was genuinely frozen, and if the redirect never arrived it
    #  stayed that way. See Private/Core.Auth.ps1 for why the redirect can fail after a
    #  session expires.
    # =============================================================================

    $script:SignIn = [PSCustomObject]@{
        Job = $null; Poller = $null; Deadline = $null
        Mode = 'browser'; Tenant = ''; Shown = $false
        AllowDeviceCode = [bool]$AllowDeviceCode
        WamAvailable = (Test-FoundryWamAvailable)
    }

    $startSignIn = {
        param(
            [string]$Mode = 'browser',   # browser | wam | devicecode
            [string]$TenantId = ''
        )

        $si = $script:SignIn
        if ($si.Job) { return }

        # Fall back to the tenant used last time. Passing one is what keeps Az from
        # prompting "Select a tenant and subscription" on the console behind this window.
        if (-not $TenantId) {
            if ($State.Context -and $State.Context.Tenant -and $State.Context.Tenant.Id) {
                $TenantId = [string]$State.Context.Tenant.Id
            }
            elseif ($State.Settings['TenantId']) {
                $TenantId = [string]$State.Settings['TenantId']
            }
        }

        $btnSignIn.Enabled = $false
        $si.Mode = $Mode
        $si.Tenant = $TenantId
        $si.Shown = $false
        $lblTenant.ForeColor = [System.Drawing.Color]::FromArgb(40, 40, 40)
        $lblTenant.Text = switch ($Mode) {
            'devicecode' { 'Starting device code sign-in...' }
            'wam'        { 'Signing in - use the Windows account picker...' }
            default      { 'Signing in - finish the login in your browser...' }
        }
        if (-not $TenantId) {
            # Without a tenant Az may ask which one, on the console. Say where to look
            # rather than leaving the window apparently stuck.
            $lblTenant.Text += '  (if a prompt appears in the console window behind this one, answer it there)'
        }

        # Fresh only when a context already exists: on the very first sign-in there is
        # nothing to clear, and clearing costs a needless round trip.
        $fresh = [bool]$State.Context

        $body = {
            param($Context, $Arguments, $Sync)
            Connect-FoundryAccount -Fresh:([bool]$Arguments.Fresh) `
                                   -UseWam:([string]$Arguments.Mode -eq 'wam') `
                                   -DeviceCode:([string]$Arguments.Mode -eq 'devicecode') `
                                   -TenantId ([string]$Arguments.TenantId) `
                                   -StatusSink $Sync
        }

        # -CallerHost is what makes this work at all: without a real host the runspace
        # cannot prompt, and Connect-AzAccount fails with "does not support user
        # interaction" before it ever reaches Azure. STA because WAM's account picker
        # and the browser handoff both expect it.
        $si.Job = Start-FoundryUiJob -Body $body -Context $null `
                  -Arguments @{ Fresh = $fresh; Mode = $Mode; TenantId = $TenantId } `
                  -ModulePath $State.ModulePath `
                  -CallerHost $Host -Apartment 'STA'
        # Generous: a human has to read an email, approve an MFA prompt, maybe type a code.
        $si.Deadline = ([datetime]::UtcNow).AddSeconds(300)

        $poller = New-Object System.Windows.Forms.Timer
        $poller.Interval = 300
        $poller.Add_Tick({
            $si = $script:SignIn
            if (-not $si -or -not $si.Job) { $this.Stop(); $this.Dispose(); return }

            if ($si.Job.Sync.Status) { $lblTenant.Text = [string]$si.Job.Sync.Status }
            Sync-FoundryLogWindow

            # Az writes the device-code instruction to a stream, so in a runspace nobody
            # would ever see it. Fish it out and put it on screen.
            if ($si.Mode -eq 'devicecode' -and -not $si.Shown) {
                $lines = @()
                try {
                    foreach ($w in $si.Job.Ps.Streams.Warning)     { $lines += [string]$w.Message }
                    foreach ($i in $si.Job.Ps.Streams.Information) { $lines += [string]$i.MessageData }
                }
                catch { }
                $dc = Get-FoundryDeviceCodeMessage -Lines $lines
                if ($dc) {
                    $si.Shown = $true
                    if ($dc.Code) { Copy-FoundryToClipboard -Text $dc.Code | Out-Null }
                    $lblTenant.Text = "Device code: $($dc.Code) - enter it at $($dc.Url)"
                    Write-FoundryLog -Message $dc.Text -Level WARN | Out-Null
                    if ($dc.Url) { try { Start-Process $dc.Url | Out-Null } catch { } }
                    [System.Windows.Forms.MessageBox]::Show(
                        "$($dc.Text)" + [Environment]::NewLine + [Environment]::NewLine +
                        "The code is on your clipboard, and the page should already be open.",
                        'Device code sign-in',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
                }
            }

            $finished = Test-FoundryUiJob -Job $si.Job
            $expired = ([datetime]::UtcNow -gt $si.Deadline)
            if (-not $finished -and -not $expired) { return }

            $this.Stop(); $this.Dispose()
            $si.Poller = $null

            if ($finished) { $outcome = Complete-FoundryUiJob -Job $si.Job }
            else {
                Stop-FoundryOperation -Cancellation $si.Job.Sync.Cancel -Reason 'Sign-in timed out' | Out-Null
                $outcome = [PSCustomObject]@{
                    Result = $null
                    Error  = 'The sign-in did not complete within five minutes. If the browser landed on a page that could not be reached, use device code sign-in instead.'
                }
            }

            $wasMode = $si.Mode
            $si.Job = $null
            $btnSignIn.Enabled = $true

            if ($outcome.Error -or -not $outcome.Result) {
                $message = if ($outcome.Error) { [string]$outcome.Error } else { 'Sign-in produced no context.' }
                Write-FoundryLog -Message "Sign-in failed: $message" -Level ERROR | Out-Null

                # The host could not prompt. That is about WHERE the command ran, not
                # about Azure, so retrying in the background would fail identically.
                # Run it inline instead: the window freezes for the duration, which is
                # a far smaller problem than not being able to sign in at all.
                if (Test-FoundryInteractionError -Message $message) {
                    Write-FoundryLog -Message 'The background host cannot prompt; signing in on the main thread instead.' -Level WARN | Out-Null
                    $lblTenant.Text = 'Signing in - the window will not respond until the browser is done...'
                    $form.Refresh()
                    try {
                        $State.Context = Connect-FoundryAccount -Fresh:([bool]$State.Context) `
                                            -UseWam:($wasMode -eq 'wam') `
                                            -DeviceCode:($wasMode -eq 'devicecode') `
                                            -TenantId ([string]$si.Tenant)
                        Set-FoundryLogActor -Actor ([string]$State.Context.Account.Id)
                        Clear-FoundryCatalogCache
                        & $script:RefreshTenants
                        & $updateHeader
                        & $populate
                        & $manage.StartLoad
                        return
                    }
                    catch {
                        $message = $_.Exception.Message
                        Write-FoundryLog -Message "Inline sign-in also failed: $message" -Level ERROR | Out-Null
                    }
                }

                & $updateHeader

                # Signed in, but not to the tenant that holds the subscriptions. Az says
                # "rerun Connect-AzAccount with -TenantId"; the tenant picker IS that.
                if (Test-FoundryTenantTokenError -Message $message) {
                    Write-FoundryLog -Message 'Sign-in succeeded but a tenant token could not be acquired.' -Level WARN | Out-Null
                    [System.Windows.Forms.MessageBox]::Show(
                        "$message" + [Environment]::NewLine + [Environment]::NewLine +
                        'Signing in to one tenant does not grant access to the others - Conditional ' +
                        'Access and MFA are evaluated per tenant.' + [Environment]::NewLine + [Environment]::NewLine +
                        'Pick the tenant you want from the dropdown in the header and sign in again ' +
                        'for that directory.',
                        'Wrong tenant',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                    & $script:RefreshTenants
                    return
                }

                # A flow the tenant forbids is not a retry candidate. Say so plainly
                # instead of suggesting the user try again.
                if (Test-FoundryPolicyBlock -Message $message) {
                    [System.Windows.Forms.MessageBox]::Show(
                        "$message" + [Environment]::NewLine + [Environment]::NewLine +
                        'Your tenant does not permit this sign-in method. Use the browser sign-in, ' +
                        'or ask your Azure administrators which method is allowed.',
                        'Sign-in method not allowed',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                    return
                }

                # The dead-redirect-port failure looks like a browser problem, so offer
                # the flow that has no redirect. That is the WINDOWS ACCOUNT BROKER, not
                # device code: device code is commonly blocked by Conditional Access, and
                # offering a blocked flow to a stuck user only wastes their time.
                if ($wasMode -eq 'browser' -and $si.WamAvailable) {
                    $answer = [System.Windows.Forms.MessageBox]::Show(
                        "$message" + [Environment]::NewLine + [Environment]::NewLine +
                        'Browser sign-in can fail after a session expires, because the page it ' +
                        'redirects back to is no longer listening.' + [Environment]::NewLine + [Environment]::NewLine +
                        'Try the Windows account picker instead? It signs in through Windows ' +
                        'itself, with no browser redirect involved.',
                        'Sign-in failed',
                        [System.Windows.Forms.MessageBoxButtons]::YesNo,
                        [System.Windows.Forms.MessageBoxIcon]::Warning)
                    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
                        & $script:StartSignIn 'wam' ([string]$si.Tenant)
                        return
                    }
                }
                elseif ($wasMode -eq 'wam' -and $si.AllowDeviceCode) {
                    $answer = [System.Windows.Forms.MessageBox]::Show(
                        "$message" + [Environment]::NewLine + [Environment]::NewLine +
                        'Try device code sign-in? Note that many tenants block it by policy.',
                        'Sign-in failed',
                        [System.Windows.Forms.MessageBoxButtons]::YesNo,
                        [System.Windows.Forms.MessageBoxIcon]::Warning)
                    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
                        & $script:StartSignIn 'devicecode' ([string]$si.Tenant)
                        return
                    }
                }
                else {
                    [System.Windows.Forms.MessageBox]::Show($message, 'Sign-in failed',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                }
                return
            }

            $State.Context = $outcome.Result
            Set-FoundryLogActor -Actor ([string]$State.Context.Account.Id)
            Clear-FoundryCatalogCache
            & $script:RefreshTenants
            & $updateHeader
            & $populate
            & $manage.StartLoad
        })
        $si.Poller = $poller
        $poller.Start()
    }
    # Published so the retry-with-device-code path can call back into it from the timer.
    $script:StartSignIn = $startSignIn

    # Switching ACCOUNT should not silently keep the old tenant: the whole point may be
    # to go somewhere else. Ask Azure fresh, with no tenant pinned.
    $btnSignIn.Add_Click({
        $pin = ''
        if ($State.Context) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                "Stay in tenant $($State.Context.Tenant.Id)?" + [Environment]::NewLine + [Environment]::NewLine +
                'Yes - sign in as a different account in the SAME tenant.' + [Environment]::NewLine +
                'No  - let Azure decide, then pick the tenant from the header.',
                'Switch account',
                [System.Windows.Forms.MessageBoxButtons]::YesNoCancel,
                [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -eq [System.Windows.Forms.DialogResult]::Cancel) { return }
            if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) { $pin = [string]$State.Context.Tenant.Id }
        }
        & $script:StartSignIn 'browser' $pin
    })

    $btnLog.Add_Click({
        $shown = Show-FoundryLogWindow -Owner $form -Toggle
        $btnLog.Text = if ($shown) { 'Hide log' } else { 'Show log' }
    })

    $chkReadOnly.Add_CheckedChanged({
        Set-FoundryReadOnly -Enabled ([bool]$chkReadOnly.Checked)
    })

    # A timer keeps the console window fed even when nothing else is running.
    $logTimer = New-Object System.Windows.Forms.Timer
    $logTimer.Interval = 700
    $logTimer.Add_Tick({ Sync-FoundryLogWindow })
    $logTimer.Start()

    $form.Add_Shown({
        # A form opened from a console can land behind that console, which reads as
        # "I started it and nothing happened". Flash TopMost to pull it forward, then
        # drop it again so it does not sit on top of everything else all session.
        try {
            $form.WindowState = [System.Windows.Forms.FormWindowState]::Normal
            $form.TopMost = $true
            $form.BringToFront()
            [void]$form.Activate()
            $form.TopMost = $false
        }
        catch { }

        $paths = Get-FoundryLogPath
        Write-FoundryLog -Message 'FoundryAdmin started.' -Level OK | Out-Null
        if ($paths.LogFile)   { Write-FoundryLog -Message "Log file: $($paths.LogFile)" -Level INFO | Out-Null }
        if ($paths.AuditFile) { Write-FoundryLog -Message "Audit log: $($paths.AuditFile)" -Level INFO | Out-Null }
        if (Test-FoundryReadOnly) { Write-FoundryLog -Message 'Read-only mode is ON - no changes will be made.' -Level WARN | Out-Null }

        & $layoutHeader
        & $updateHeader

        if ($State.Context) {
            Set-FoundryLogActor -Actor ([string]$State.Context.Account.Id)
            & $populate
            if ($AutoLoad) { & $manage.StartLoad }
            else { $manage.Status.Text = 'Signed in. Press Refresh to scan the tenant.' }
        }
        else {
            Write-FoundryLog -Message 'No Azure context. Sign in to continue.' -Level WARN | Out-Null
        }
    })

    $form.Add_FormClosing({
        param($sender, $e)
        # Do not tear down mid-scan: the runspace would die holding a half-read result.
        if ($manage.Job -and -not (Test-FoundryUiJob -Job $manage.Job)) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                'A tenant scan is still running. Close anyway?', 'Still working',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $e.Cancel = $true; return }
            Stop-FoundryOperation -Cancellation $manage.Job.Sync.Cancel -Reason 'Window closed'
        }
        if ($add.Job -and -not (Test-FoundryUiJob -Job $add.Job)) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                'A deployment is still running. Closing now will not stop it in Azure. Close anyway?',
                'Still working', [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $e.Cancel = $true; return }
        }
    })

    [void]$form.ShowDialog()

    $logTimer.Stop(); $logTimer.Dispose()
    Close-FoundryLogWindow
    $form.Dispose()
}
