# =====================================================================================
#  Edit dialog
#
#  Opened by double-click or Edit on the manage grid. Groups the operations by blast
#  radius, so the dangerous ones are visually separated from the routine ones:
#
#    Details      read-only facts
#    Capacity     reversible, low risk
#    Ownership    tags, low risk
#    Endpoints    read-only, copy buttons
#    Access       RBAC - privilege change
#    Danger zone  key rotation and delete - immediate, breaking
# =====================================================================================

function Show-FoundryEditDialog {
    <#
    .SYNOPSIS
        Edit one deployment. Returns $true when something was changed.
    #>
    [CmdletBinding()]
    param(
        $Owner,
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)]$State
    )

    $changed = $false

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Edit deployment - $($Row.DeploymentName)"
    $dlg.Font = $script:UiFont
    $dlg.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $dlg.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $dlg.ClientSize = New-Object System.Drawing.Size(760, 640)
    $dlg.MinimumSize = New-Object System.Drawing.Size(700, 520)
    $dlg.StartPosition = 'CenterParent'
    $dlg.ShowInTaskbar = $false

    # Scrollable body so the dialog works on a short screen without clipping.
    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = 'Fill'
    $body.AutoScroll = $true
    $body.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
    $dlg.Controls.Add($body)

    $footer = New-Object System.Windows.Forms.FlowLayoutPanel
    $footer.Dock = 'Bottom'
    $footer.Height = 46
    $footer.FlowDirection = 'RightToLeft'
    $footer.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
    $dlg.Controls.Add($footer)

    $btnClose = New-FoundryButton -Text 'Close' -Width 90
    $footer.Controls.Add($btnClose)

    $lblFooter = New-FoundryLabel -Text '' -Muted
    $lblFooter.Margin = New-Object System.Windows.Forms.Padding(12, 8, 0, 0)
    $footer.Controls.Add($lblFooter)

    # Docked children stack in REVERSE insertion order, so build bottom section first.
    function New-Section {
        param([string]$Title, [int]$Height, [System.Drawing.Color]$TitleColor)
        $g = New-Object System.Windows.Forms.GroupBox
        $g.Text = $Title
        $g.Dock = 'Top'
        $g.Height = $Height
        $g.Padding = New-Object System.Windows.Forms.Padding(10, 6, 10, 6)
        $g.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 10)
        if ($TitleColor) { $g.ForeColor = $TitleColor }
        $body.Controls.Add($g)
        $g
    }

    # ---------------------------------------------------------------- danger zone
    $grpDanger = New-Section -Title 'Danger zone' -Height 96 -TitleColor ([System.Drawing.Color]::FromArgb(179, 38, 30))

    $dangerFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $dangerFlow.Dock = 'Fill'
    $dangerFlow.WrapContents = $false
    $grpDanger.Controls.Add($dangerFlow)

    $btnKey1 = New-FoundryButton -Text 'Rotate key 1' -Width 110
    $btnKey2 = New-FoundryButton -Text 'Rotate key 2' -Width 110
    $btnDelete = New-FoundryButton -Text 'Delete deployment' -Width 150
    $btnDelete.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30)
    foreach ($b in @($btnKey1, $btnKey2, $btnDelete)) { [void]$dangerFlow.Controls.Add($b) }

    $lblDanger = New-FoundryLabel -Muted -Text (
        "Keys belong to the RESOURCE, not this deployment: rotating one breaks every app using it," + [Environment]::NewLine +
        "across all its deployments, with no grace period. Rotate the key your apps are NOT using.")
    $lblDanger.Margin = New-Object System.Windows.Forms.Padding(0, 8, 0, 0)
    $dangerFlow.SetFlowBreak($btnDelete, $true)
    [void]$dangerFlow.Controls.Add($lblDanger)

    # ---------------------------------------------------------------------- access
    $grpAccess = New-Section -Title 'Access (role assignments on the resource)' -Height 190

    $lstRoles = New-Object System.Windows.Forms.ListView
    $lstRoles.Dock = 'Fill'
    $lstRoles.View = 'Details'
    $lstRoles.FullRowSelect = $true
    $lstRoles.GridLines = $false
    [void]$lstRoles.Columns.Add('Principal', 220)
    [void]$lstRoles.Columns.Add('Role', 200)
    [void]$lstRoles.Columns.Add('Type', 90)
    [void]$lstRoles.Columns.Add('Scope', 110)
    $grpAccess.Controls.Add($lstRoles)

    $accessBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $accessBar.Dock = 'Bottom'
    $accessBar.Height = 34
    $grpAccess.Controls.Add($accessBar)

    $txtPrincipal = New-Object System.Windows.Forms.TextBox
    $txtPrincipal.Width = 260
    $txtPrincipal.Margin = New-Object System.Windows.Forms.Padding(0, 3, 8, 0)
    # PlaceholderText only exists on .NET Core 3+ WinForms, not on .NET Framework 4.x,
    # so Windows PowerShell 5.1 does not have it. Assigning a property that does not
    # exist raises a catchable RuntimeException, which makes this a safe feature probe.
    try { $txtPrincipal.PlaceholderText = 'user@domain or object id' } catch { }  # api-check: ignore

    $cboRole = New-Object System.Windows.Forms.ComboBox
    $cboRole.DropDownStyle = 'DropDownList'
    $cboRole.Width = 210
    $cboRole.Margin = New-Object System.Windows.Forms.Padding(0, 3, 8, 0)
    foreach ($r in @('CognitiveServicesUser', 'CognitiveServicesContributor',
                     'FoundryUser', 'FoundryProjectManager', 'Reader')) {
        [void]$cboRole.Items.Add($r)
    }
    $cboRole.SelectedIndex = 0

    $btnGrant = New-FoundryButton -Text 'Grant' -Width 80
    $btnLoadRoles = New-FoundryButton -Text 'Reload' -Width 80

    foreach ($c in @($txtPrincipal, $cboRole, $btnGrant, $btnLoadRoles)) { [void]$accessBar.Controls.Add($c) }

    # ------------------------------------------------------------------- endpoints
    $grpEndpoints = New-Section -Title 'Endpoints and keys' -Height 190

    $epHost = New-Object System.Windows.Forms.Panel
    $epHost.Dock = 'Fill'
    $grpEndpoints.Controls.Add($epHost)

    # Added last-to-first because docked children stack in reverse.
    $rowKey = New-FoundryCopyRow -Parent $epHost -Label 'API key (primary)' -Value '' -Secret
    $chkShowKey = New-Object System.Windows.Forms.CheckBox
    $chkShowKey.Text = 'Show key'
    $chkShowKey.Dock = 'Top'
    $chkShowKey.Height = 22
    $chkShowKey.ForeColor = [System.Drawing.Color]::DimGray
    $epHost.Controls.Add($chkShowKey)

    # Shown only when the key cannot be read, so an empty masked box is never mistaken
    # for an empty key.
    $lblKeyNote = New-Object System.Windows.Forms.Label
    $lblKeyNote.Dock = 'Top'
    $lblKeyNote.Height = 18
    $lblKeyNote.Text = ''
    $lblKeyNote.Visible = $false
    $lblKeyNote.ForeColor = [System.Drawing.Color]::Firebrick
    $epHost.Controls.Add($lblKeyNote)

    $rowProject = New-FoundryCopyRow -Parent $epHost -Label 'Project endpoint' -Value ([string]$Row.ProjectEndpoint)
    $rowAnthropic = New-FoundryCopyRow -Parent $epHost -Label 'Anthropic endpoint' -Value ([string]$Row.AnthropicEndpoint)
    $rowAi = New-FoundryCopyRow -Parent $epHost -Label 'Azure AI endpoint' -Value ([string]$Row.AzureAIEndpoint)
    $rowEndpoint = New-FoundryCopyRow -Parent $epHost -Label 'Resource endpoint' -Value ([string]$Row.Endpoint)

    # Anthropic row is only meaningful for Claude models.
    if ([string]::IsNullOrWhiteSpace($Row.AnthropicEndpoint)) { $rowAnthropic.Row.Visible = $false }
    if ([string]::IsNullOrWhiteSpace($Row.ProjectEndpoint))   { $rowProject.Row.Visible = $false }

    # ------------------------------------------------------------------- ownership
    $grpOwner = New-Section -Title 'Ownership (tags)' -Height 150

    $ownerGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $ownerGrid.Dock = 'Fill'
    $ownerGrid.ColumnCount = 4
    $ownerGrid.RowCount = 3
    [void]$ownerGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 110)))
    [void]$ownerGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 55)))
    [void]$ownerGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 110)))
    [void]$ownerGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 45)))
    $grpOwner.Controls.Add($ownerGrid)

    $txtOwner = New-Object System.Windows.Forms.TextBox; $txtOwner.Dock = 'Fill'; $txtOwner.Text = [string]$Row.Owner
    $txtOwnerId = New-Object System.Windows.Forms.TextBox; $txtOwnerId.Dock = 'Fill'; $txtOwnerId.Text = [string]$Row.OwnerId
    $txtCost = New-Object System.Windows.Forms.TextBox; $txtCost.Dock = 'Fill'; $txtCost.Text = [string]$Row.CostCenter

    $cboScope = New-Object System.Windows.Forms.ComboBox
    $cboScope.DropDownStyle = 'DropDownList'
    $cboScope.Dock = 'Fill'
    [void]$cboScope.Items.Add('Account (default for all its deployments)')
    [void]$cboScope.Items.Add('Deployment (this one only)')
    $cboScope.SelectedIndex = 0

    $btnSaveTags = New-FoundryButton -Text 'Save tags' -Width 100

    # Projects are a property of the ACCOUNT, so this sits with the account-level
    # controls rather than in the danger zone: it grants a capability, it destroys
    # nothing, and it is the fix for "Project can only be created under AIServices kind
    # account with allowProjectManagement set to true".
    $btnEnableProjects = New-FoundryButton -Text 'Enable projects' -Width 130
    $btnEnableProjects.Enabled = ([string]$Row.ProjectMgmt -ne 'True')
    if (-not $btnEnableProjects.Enabled) { $btnEnableProjects.Text = 'Projects enabled' }

    $ownerGrid.Controls.Add((New-FoundryLabel -Text 'Owner'), 0, 0)
    $ownerGrid.Controls.Add($txtOwner, 1, 0)
    $ownerGrid.Controls.Add((New-FoundryLabel -Text 'Owner id / UPN'), 2, 0)
    $ownerGrid.Controls.Add($txtOwnerId, 3, 0)
    $ownerGrid.Controls.Add((New-FoundryLabel -Text 'Cost centre'), 0, 1)
    $ownerGrid.Controls.Add($txtCost, 1, 1)
    $ownerGrid.Controls.Add((New-FoundryLabel -Text 'Apply to'), 2, 1)
    $ownerGrid.Controls.Add($cboScope, 3, 1)
    $ownerGrid.Controls.Add($btnSaveTags, 1, 2)
    $ownerGrid.Controls.Add($btnEnableProjects, 3, 2)

    # -------------------------------------------------------------------- capacity
    $grpCapacity = New-Section -Title 'Capacity' -Height 92

    $capFlow = New-Object System.Windows.Forms.FlowLayoutPanel
    $capFlow.Dock = 'Fill'
    $capFlow.WrapContents = $false
    $grpCapacity.Controls.Add($capFlow)

    $numCapacity = New-Object System.Windows.Forms.NumericUpDown
    $numCapacity.Minimum = 1
    $numCapacity.Maximum = 100000
    $numCapacity.Width = 100
    $numCapacity.Margin = New-Object System.Windows.Forms.Padding(0, 3, 10, 0)
    $numCapacity.Value = [Math]::Max(1, [int]$Row.Capacity)

    $btnSaveCapacity = New-FoundryButton -Text 'Apply capacity' -Width 120

    [void]$capFlow.Controls.Add((New-FoundryLabel -Text 'TPM (thousands)'))
    [void]$capFlow.Controls.Add($numCapacity)
    [void]$capFlow.Controls.Add($btnSaveCapacity)
    $capFlow.SetFlowBreak($btnSaveCapacity, $true)
    [void]$capFlow.Controls.Add((New-FoundryLabel -Muted -Text (
        'This is a per-minute rate limit, not a monthly pool. Raising it consumes regional quota.')))

    # --------------------------------------------------------------------- details
    $grpDetails = New-Section -Title 'Details' -Height 116

    $detail = New-Object System.Windows.Forms.Label
    $detail.Dock = 'Fill'
    $detail.Text = @"
Model        : $($Row.ModelName)  v$($Row.ModelVersion)   ($($Row.ModelFormat))
Deployment   : $($Row.DeploymentName)   type $($Row.SkuName)   state $($Row.ProvisioningState)
Resource     : $($Row.AccountName)  /  $($Row.ResourceGroup)  /  $($Row.Location)
Subscription : $($Row.SubscriptionName)  ($($Row.SubscriptionId))
Projects     : $(if ([string]$Row.ProjectMgmt -eq 'True') { 'enabled' } else { "DISABLED - projects cannot be created on this resource" })   (account kind $(if ($Row.AccountKind) { $Row.AccountKind } else { 'unknown' }))
Lifecycle    : $(if ($Row.LifecycleStatus) { $Row.LifecycleStatus } else { 'unknown' })$(
    if ($null -ne $Row.DaysToRetirement) { "   -   retires in $($Row.DaysToRetirement) day(s)" } else { '' })
"@
    $grpDetails.Controls.Add($detail)

    # =============================================================================
    #  Behaviour
    # =============================================================================

    $ctx = $State.Context

    # -----------------------------------------------------------------------------
    #  Async plumbing
    #
    #  Reading the account key and the role assignments used to run on the UI thread
    #  from Add_Shown. Get-AzRoleAssignment resolves every principal through Microsoft
    #  Graph and routinely takes tens of seconds; on a large tenant it can take minutes.
    #  For all that time the window was painted but frozen - the reported lock-up.
    #
    #  Everything slow now runs in a background runspace, polled by a timer, exactly as
    #  the tenant scan on the Manage tab does. State lives at module scope because the
    #  timer's Tick fires long after this function has returned to ShowDialog, and a
    #  free variable would resolve to $null by then. Only one task runs at a time, which
    #  is safe: this dialog is modal.
    # -----------------------------------------------------------------------------
    $script:EditDlg = [PSCustomObject]@{
        Form         = $dlg
        Ctx          = $ctx
        Row          = $Row
        State        = $State
        KeyBox       = $rowKey.TextBox
        KeyNote      = $lblKeyNote
        Roles        = $lstRoles
        Footer       = $lblFooter
        Principal    = $txtPrincipal
        RoleCombo    = $cboRole
        AllButtons   = @($btnSaveCapacity, $btnSaveTags, $btnGrant, $btnKey1, $btnKey2, $btnDelete, $btnLoadRoles, $btnEnableProjects)
        WriteButtons = @($btnSaveCapacity, $btnSaveTags, $btnGrant, $btnKey1, $btnKey2, $btnDelete, $btnEnableProjects)
        BtnProjects  = $btnEnableProjects
        Job          = $null
        Poller       = $null
        Deadline     = $null
        Timeout      = 0
        OnDone       = $null
        Closing      = $false
    }

    $setEnabled = {
        param([bool]$enabled)
        foreach ($b in $script:EditDlg.AllButtons) { $b.Enabled = $enabled }
        # Never re-enable a write button that read-only mode is holding down.
        if ($enabled -and (Test-FoundryReadOnly)) {
            foreach ($b in $script:EditDlg.WriteButtons) { $b.Enabled = $false }
        }
        # Already-on is a permanent state; do not offer it again.
        if ([string]$script:EditDlg.Row.ProjectMgmt -eq 'True') { $script:EditDlg.BtnProjects.Enabled = $false }
    }
    $script:EditDlg | Add-Member -NotePropertyName SetEnabled -NotePropertyValue $setEnabled -Force

    $runTask = {
        param(
            [scriptblock]$Body,
            $Arguments,
            [string]$Status,
            [scriptblock]$OnDone,
            [int]$TimeoutSeconds = 180
        )

        $d = $script:EditDlg
        if ($d.Job) { $d.Footer.Text = 'Still working - wait for the current operation to finish.'; return }

        & $d.SetEnabled $false
        $d.Footer.Text = $Status
        $d.OnDone = $OnDone
        $d.Timeout = $TimeoutSeconds
        $d.Deadline = ([datetime]::UtcNow).AddSeconds($TimeoutSeconds)
        $d.Job = Start-FoundryUiJob -Body $Body -Context $d.Ctx -Arguments $Arguments -ModulePath $d.State.ModulePath

        $poller = New-Object System.Windows.Forms.Timer
        $poller.Interval = 250
        $poller.Add_Tick({
            $d = $script:EditDlg
            if (-not $d -or -not $d.Job) { $this.Stop(); $this.Dispose(); return }

            if ($d.Job.Sync.Status) { $d.Footer.Text = [string]$d.Job.Sync.Status }
            Sync-FoundryLogWindow

            $finished = Test-FoundryUiJob -Job $d.Job
            $expired = ([datetime]::UtcNow -gt $d.Deadline)
            if (-not $finished -and -not $expired) { return }

            $this.Stop(); $this.Dispose()
            $d.Poller = $null

            if ($finished) {
                $outcome = Complete-FoundryUiJob -Job $d.Job
            }
            else {
                Stop-FoundryOperation -Cancellation $d.Job.Sync.Cancel -Reason 'Timed out' | Out-Null
                $outcome = [PSCustomObject]@{
                    Result = $null
                    Error  = "Azure did not answer within $($d.Timeout) seconds. It may simply be slow - press Reload to try again."
                }
            }

            $d.Job = $null
            $callback = $d.OnDone
            $d.OnDone = $null
            & $d.SetEnabled $true

            # The dialog may have been closed while this was in flight.
            if ($d.Closing -or $d.Form.IsDisposed) { return }
            if ($callback) { & $callback $outcome }
        })
        $d.Poller = $poller
        $poller.Start()
    }
    $script:EditDlg | Add-Member -NotePropertyName RunTask -NotePropertyValue $runTask -Force

    $chkShowKey.Add_CheckedChanged({ $rowKey.TextBox.UseSystemPasswordChar = -not $chkShowKey.Checked })

    # For the short ARM calls (capacity, tags, rotate, delete). Anything that talks to
    # Microsoft Graph goes through RunTask instead - see the note above.
    $setBusy = {
        param([bool]$busy, [string]$msg)
        $script:EditDlg.Footer.Text = $msg
        & $script:EditDlg.SetEnabled (-not $busy)
        $script:EditDlg.Form.Refresh()
    }

    # ---- capacity ---------------------------------------------------------------
    $btnSaveCapacity.Add_Click({
        $new = [int]$numCapacity.Value
        if ($new -eq [int]$Row.Capacity) { $lblFooter.Text = 'Capacity unchanged.'; return }

        & $setBusy $true 'Applying capacity...'
        try {
            Set-FoundryDeploymentCapacity -Context $ctx -Row $Row -Capacity $new -Confirm:$false | Out-Null
            $script:EditChanged = $true
            $lblFooter.Text = "Capacity set to $new."
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("$_", 'Capacity change failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            $lblFooter.Text = 'Capacity change failed.'
        }
        finally { & $setBusy $false $lblFooter.Text }
    })

    # ---- ownership ---------------------------------------------------------------
    $btnSaveTags.Add_Click({
        $scope = if ($cboScope.SelectedIndex -eq 1) { 'Deployment' } else { 'Account' }
        & $setBusy $true 'Saving tags...'
        try {
            Set-FoundryOwnerTag -Context $ctx -Row $Row `
                -Owner $txtOwner.Text.Trim() `
                -OwnerId $txtOwnerId.Text.Trim() `
                -CostCenter $txtCost.Text.Trim() `
                -Scope $scope -Confirm:$false | Out-Null
            $script:EditChanged = $true
            $lblFooter.Text = "Tags saved at $scope scope."
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("$_", 'Tag update failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            $lblFooter.Text = 'Tag update failed.'
        }
        finally { & $setBusy $false $lblFooter.Text }
    })

    # ---- keys --------------------------------------------------------------------


    $rotate = {
        param([string]$KeyName)

        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Rotate $KeyName on resource '$($Row.AccountName)'?" + [Environment]::NewLine + [Environment]::NewLine +
            "This takes effect IMMEDIATELY and invalidates that key for EVERY application using this resource - " +
            "not just this deployment. There is no grace period." + [Environment]::NewLine + [Environment]::NewLine +
            'Continue?',
            'Rotate API key',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning,
            [System.Windows.Forms.MessageBoxDefaultButton]::Button2)

        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { return }

        & $setBusy $true "Rotating $KeyName..."
        try {
            # The cmdlet hands back both keys, so the box can be refreshed from its
            # return value - no second round trip, and nothing to re-read.
            $rotated = New-FoundryApiKey -Context $ctx -Row $Row -KeyName $KeyName -Confirm:$false
            if ($rotated) { $script:EditDlg.KeyBox.Text = [string]$rotated.Key1 }
            $lblFooter.Text = "$KeyName rotated. Update every client that used it."
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("$_", 'Key rotation failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            $lblFooter.Text = 'Key rotation failed.'
        }
        finally { & $setBusy $false $lblFooter.Text }
    }

    $btnKey1.Add_Click({ & $rotate 'Key1' })
    $btnKey2.Add_Click({ & $rotate 'Key2' })

    # ---- roles ---------------------------------------------------------------------
    # ---- key + roles ---------------------------------------------------------------
    # Rendering only: it is handed data that a background runspace already fetched.
    $renderRoles = {
        param($Assignments, [string]$ErrorText)
        $lst = $script:EditDlg.Roles
        $lst.Items.Clear()
        if ($ErrorText) {
            [void]$lst.Items.Add((New-Object System.Windows.Forms.ListViewItem("(could not read: $ErrorText)")))
            return
        }
        foreach ($a in @($Assignments)) {
            $item = New-Object System.Windows.Forms.ListViewItem(
                $(if ($a.DisplayName) { [string]$a.DisplayName } else { [string]$a.ObjectId }))
            [void]$item.SubItems.Add([string]$a.RoleDefinitionName)
            [void]$item.SubItems.Add([string]$a.ObjectType)
            # Inherited assignments cannot be removed here - only at the scope that owns them.
            [void]$item.SubItems.Add($(if ($a.IsInherited) { 'inherited' } else { 'this resource' }))
            if ($a.IsInherited) { $item.ForeColor = [System.Drawing.Color]::DimGray }
            [void]$lst.Items.Add($item)
        }
        if ($lst.Items.Count -eq 0) {
            [void]$lst.Items.Add((New-Object System.Windows.Forms.ListViewItem('(none readable - needs permission to read role assignments)')))
        }
    }
    $script:EditDlg | Add-Member -NotePropertyName RenderRoles -NotePropertyValue $renderRoles -Force

    $startLoad = {
        $d = $script:EditDlg
        $d.KeyBox.Text = ''
        $d.KeyNote.Text = 'Reading key...'
        $d.KeyNote.ForeColor = [System.Drawing.Color]::DimGray
        $d.KeyNote.Visible = $true
        $d.Roles.Items.Clear()
        [void]$d.Roles.Items.Add((New-Object System.Windows.Forms.ListViewItem('(loading...)')))

        $body = {
            param($Context, $Arguments, $Sync)
            $out = @{ Key = ''; KeyError = ''; Roles = @(); RolesError = '' }

            $Sync.Status = 'Reading the account keys...'
            try { $out.Key = [string](Get-FoundryAccountKey -Context $Context -Row $Arguments.Row).Key1 }
            catch { $out.KeyError = $_.Exception.Message }

            if (-not (Test-FoundryCancelled -Cancellation $Sync.Cancel)) {
                # Get-AzRoleAssignment resolves each principal through Microsoft Graph.
                # This is the slow one, and the reason none of it runs on the UI thread.
                $Sync.Status = 'Reading role assignments (Microsoft Graph - can take a while)...'
                try { $out.Roles = @(Get-FoundryRoleAssignment -Context $Context -Row $Arguments.Row) }
                catch { $out.RolesError = $_.Exception.Message }
            }

            $out
        }

        & $d.RunTask $body @{ Row = $d.Row } 'Loading keys and role assignments...' {
            param($Outcome)
            $dd = $script:EditDlg
            if ($Outcome.Error) {
                $dd.KeyBox.Text = ''
                & $dd.RenderRoles $null $Outcome.Error
                $dd.Footer.Text = "Could not load: $($Outcome.Error)"
                Write-FoundryLog -Message "Edit dialog load failed: $($Outcome.Error)" -Level WARN | Out-Null
                return
            }
            $r = $Outcome.Result

            if ($r.KeyError) {
                # Show the real reason instead of a generic "check permissions": since
                # keys are read by resource id, a failure here is a genuine Azure answer
                # worth reading, not a subscription mix-up.
                $dd.KeyBox.Text = ''
                $dd.KeyNote.Text = 'Key unavailable - see log'
                $dd.KeyNote.ForeColor = [System.Drawing.Color]::Firebrick
                $dd.KeyNote.Visible = $true
                Write-FoundryLog -Message "Could not read keys for '$($dd.Row.AccountName)': $($r.KeyError)" -Level WARN | Out-Null
            }
            else {
                $dd.KeyBox.Text = [string]$r.Key
                $dd.KeyNote.Visible = $false
            }

            & $dd.RenderRoles $r.Roles ([string]$r.RolesError)

            $dd.Footer.Text = if ($r.KeyError) {
                "Loaded. Key could not be read: $($r.KeyError)"
            }
            else { 'Loaded.' }
        } 180
    }
    $script:EditDlg | Add-Member -NotePropertyName StartLoad -NotePropertyValue $startLoad -Force

    $btnLoadRoles.Add_Click({ & $script:EditDlg.StartLoad })

    $btnEnableProjects.Add_Click({
        $d = $script:EditDlg

        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Enable project management on resource '$($d.Row.AccountName)'?" + [Environment]::NewLine + [Environment]::NewLine +
            'This sets allowProjectManagement = true on the ACCOUNT, which is what Azure ' +
            'requires before any Foundry project can be created on it. It affects every ' +
            'deployment on the resource, adds no cost, and cannot be undone through this tool.',
            'Enable projects', [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)

        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $d.Footer.Text = 'Cancelled.'; return }

        $body = {
            param($Context, $Arguments, $Sync)
            Enable-FoundryProjectManagement -Context $Context -AccountId $Arguments.AccountId `
                -AccountKind $Arguments.AccountKind -SubscriptionId $Arguments.SubscriptionId `
                -StatusSink $Sync -Cancellation $Sync.Cancel -Confirm:$false
        }

        & $d.RunTask $body @{
            AccountId = [string]$d.Row.AccountId; AccountKind = [string]$d.Row.AccountKind
            SubscriptionId = [string]$d.Row.SubscriptionId
        } 'Enabling project management...' {
            param($Outcome)
            $dd = $script:EditDlg
            if ($Outcome.Error) {
                [System.Windows.Forms.MessageBox]::Show($Outcome.Error, 'Could not enable projects',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                $dd.Footer.Text = 'Enabling projects failed.'
                return
            }
            if (-not $Outcome.Result) {
                $dd.Footer.Text = 'Not enabled - read-only mode is on.'
                return
            }

            # Update the in-memory row so the grid and this dialog agree without a rescan.
            $dd.Row.ProjectMgmt = 'True'
            $dd.BtnProjects.Text = 'Projects enabled'
            $dd.BtnProjects.Enabled = $false
            $script:EditChanged = $true
            $dd.Footer.Text = 'Project management enabled - projects can now be created on this resource.'
        } 180
    })

    $btnGrant.Add_Click({
        $d = $script:EditDlg
        $principal = $d.Principal.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($principal)) {
            [System.Windows.Forms.MessageBox]::Show('Enter a user principal name or an object id.', 'Grant role',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }

        # Phase 1 - resolve the principal. Get-AzADUser is a Graph call, so it runs in
        # the background; the confirmation prompt happens after it returns.
        $resolveBody = {
            param($Context, $Arguments, $Sync)
            $p = [string]$Arguments.Principal
            $Sync.Status = "Resolving '$p' in the directory..."
            if ($p -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
                return @{ ObjectId = $p; Display = $p }
            }
            $user = Get-AzADUser -UserPrincipalName $p -DefaultProfile $Context -ErrorAction SilentlyContinue
            if (-not $user) { $user = Get-AzADUser -Mail $p -DefaultProfile $Context -ErrorAction SilentlyContinue }
            if (-not $user) { throw "Could not find a directory user for '$p'. Paste the object id instead." }
            @{ ObjectId = [string]$user.Id; Display = "$($user.DisplayName) <$p>" }
        }

        & $d.RunTask $resolveBody @{ Principal = $principal } 'Resolving principal...' {
            param($Outcome)
            $dd = $script:EditDlg
            if ($Outcome.Error) {
                [System.Windows.Forms.MessageBox]::Show($Outcome.Error, 'Grant failed',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                $dd.Footer.Text = 'Grant failed.'
                return
            }

            $resolved = $Outcome.Result
            $role = [string]$dd.RoleCombo.SelectedItem

            $answer = [System.Windows.Forms.MessageBox]::Show(
                "Grant '$role' on resource '$($dd.Row.AccountName)' to:" + [Environment]::NewLine +
                "$($resolved.Display)" + [Environment]::NewLine + [Environment]::NewLine +
                'This is a privilege change and will be recorded in the audit log. Continue?',
                'Grant role', [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning)

            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $dd.Footer.Text = 'Cancelled.'; return }

            # Phase 2 - the assignment itself.
            $grantBody = {
                param($Context, $Arguments, $Sync)
                $Sync.Status = 'Creating the role assignment...'
                Grant-FoundryRole -Context $Context -Row $Arguments.Row -PrincipalId $Arguments.ObjectId `
                    -Role $Arguments.Role -PrincipalDisplayName $Arguments.Display -Confirm:$false | Out-Null
                'granted'
            }

            & $dd.RunTask $grantBody @{
                Row = $dd.Row; ObjectId = $resolved.ObjectId; Role = $role; Display = $resolved.Display
            } 'Granting role...' {
                param($GrantOutcome)
                $d3 = $script:EditDlg
                if ($GrantOutcome.Error) {
                    [System.Windows.Forms.MessageBox]::Show($GrantOutcome.Error, 'Grant failed',
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                    $d3.Footer.Text = 'Grant failed.'
                    return
                }
                $script:EditChanged = $true
                $d3.Principal.Clear()
                $d3.Footer.Text = 'Role granted - reloading assignments...'
                & $d3.StartLoad
            } 180
        } 120
    })

    # ---- delete -----------------------------------------------------------------------
    $btnDelete.Add_Click({
        # Typed confirmation, so a mis-click in a grid can never delete production.
        $typed = [Microsoft.VisualBasic.Interaction]::InputBox(
            "This deletes the deployment immediately. Every application calling '$($Row.DeploymentName)' will start failing." +
            [Environment]::NewLine + [Environment]::NewLine +
            "Type the deployment name to confirm:",
            'Delete deployment', '')

        if ([string]::IsNullOrWhiteSpace($typed)) { $lblFooter.Text = 'Delete cancelled.'; return }

        & $setBusy $true 'Deleting...'
        try {
            Remove-FoundryDeployment -Context $ctx -Row $Row -Confirmation $typed -Confirm:$false | Out-Null
            $script:EditChanged = $true

            # Drop it from the in-memory inventory so the grid reflects reality without a rescan.
            $State.Inventory = @($State.Inventory | Where-Object { $_.DeploymentId -ne $Row.DeploymentId })

            [System.Windows.Forms.MessageBox]::Show("Deleted '$($Row.DeploymentName)'.", 'Deleted',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            $dlg.Close()
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("$_", 'Delete failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            $lblFooter.Text = 'Delete failed.'
        }
        finally { & $setBusy $false $lblFooter.Text }
    })

    $btnClose.Add_Click({ $dlg.Close() })

    # Read-only mode disables every write control up front.
    if (Test-FoundryReadOnly) {
        foreach ($c in @($btnSaveCapacity, $btnSaveTags, $btnGrant, $btnKey1, $btnKey2, $btnDelete)) {
            $c.Enabled = $false
        }
        $lblFooter.Text = 'Read-only mode - changes are disabled.'
    }

    $script:EditChanged = $false

    # Kick the load off AFTER the window is on screen, so the dialog paints immediately
    # and stays responsive while Azure is queried.
    $dlg.Add_Shown({ & $script:EditDlg.StartLoad })

    $dlg.Add_FormClosing({
        $d = $script:EditDlg
        if (-not $d) { return }
        $d.Closing = $true
        if ($d.Poller) {
            try { $d.Poller.Stop(); $d.Poller.Dispose() } catch { }
            $d.Poller = $null
        }
        if ($d.Job) {
            # Do not block the close on a slow Graph call - cancel it and let the
            # runspace unwind by itself.
            try { Stop-FoundryOperation -Cancellation $d.Job.Sync.Cancel -Reason 'Edit dialog closed' | Out-Null } catch { }
            $d.Job = $null
        }
    })

    [void]$dlg.ShowDialog($Owner)
    $dlg.Dispose()
    $script:EditDlg = $null

    [bool]$script:EditChanged
}
