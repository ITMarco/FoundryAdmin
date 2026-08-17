function Show-FoundryAdmin {
    <#
    .SYNOPSIS
        Opens the FoundryAdmin window.

    .DESCRIPTION
        Header (tenant, account, sign-in) stays visible above a tab control:

            Manage LLMs   default tab - every deployment in the tenant, with search,
                          risk flags, usage, export, and double-click to edit
            Add LLM       deploy a new model

        Sign-in is interactive browser auth. Nothing loads until you are signed in.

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
        [switch]$AutoLoad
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
            Write-FoundryLog -Message "Startup population failed: $($_.Exception.Message)" -Level ERROR | Out-Null
            [System.Windows.Forms.MessageBox]::Show("$_", 'Could not load Azure data',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    }

    $btnSignIn.Add_Click({
        $btnSignIn.Enabled = $false
        $lblTenant.Text = 'Signing in - finish the login in your browser...'
        $form.Refresh()
        Write-FoundryLog -Message 'Starting interactive Azure sign-in (browser).' -Level STEP | Out-Null

        try {
            # Interactive browser auth. Deliberately NOT -UseDeviceAuthentication.
            $null = Connect-AzAccount -ErrorAction Stop
            $State.Context = Get-AzContext
            if (-not $State.Context -or -not $State.Context.Subscription) {
                throw 'Signed in, but the account has no accessible subscription.'
            }

            Set-FoundryLogActor -Actor ([string]$State.Context.Account.Id)
            Write-FoundryLog -Message "Signed in as $($State.Context.Account.Id) (tenant $($State.Context.Tenant.Id))." -Level OK | Out-Null

            Clear-FoundryCatalogCache
            & $updateHeader
            & $populate
            & $manage.StartLoad
        }
        catch {
            Write-FoundryLog -Message "Sign-in failed: $($_.Exception.Message)" -Level ERROR | Out-Null
            & $updateHeader
            [System.Windows.Forms.MessageBox]::Show("$_", 'Sign-in failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
        finally { $btnSignIn.Enabled = $true }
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
