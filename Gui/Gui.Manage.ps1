# =====================================================================================
#  "Manage LLMs" tab - the default view
#
#  A grid of every deployment in the tenant, with search, risk filter, export, and a
#  double-click into the edit dialog. All loading happens on a background runspace so
#  the window stays responsive and the scan can be cancelled mid-flight.
# =====================================================================================

function New-FoundryManageTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$State   # shared app state from Show-FoundryAdmin
    )

    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Manage LLMs'
    $page.Padding = New-Object System.Windows.Forms.Padding(8)
    $page.UseVisualStyleBackColor = $true

    # ---- toolbar (docked top) ---------------------------------------------------
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Top'
    $bar.Height = 38
    $bar.WrapContents = $false
    $bar.AutoScroll = $false

    $btnRefresh = New-FoundryButton -Text 'Refresh' -Width 90 -Primary
    $btnCancel  = New-FoundryButton -Text 'Cancel' -Width 80
    $btnCancel.Enabled = $false

    $lblSearch = New-FoundryLabel -Text 'Search'
    $txtSearch = New-Object System.Windows.Forms.TextBox
    $txtSearch.Width = 240
    $txtSearch.Margin = New-Object System.Windows.Forms.Padding(0, 3, 10, 0)

    $chkRisk = New-Object System.Windows.Forms.CheckBox
    $chkRisk.Text = 'Needs attention only'
    $chkRisk.AutoSize = $true
    $chkRisk.Margin = New-Object System.Windows.Forms.Padding(0, 6, 14, 0)

    $lblWindow = New-FoundryLabel -Text 'Usage'
    $cboWindow = New-Object System.Windows.Forms.ComboBox
    $cboWindow.DropDownStyle = 'DropDownList'
    $cboWindow.Width = 150
    $cboWindow.Margin = New-Object System.Windows.Forms.Padding(0, 3, 14, 0)
    foreach ($w in @(
        @{ T = 'Skip usage (fastest)'; H = 0 },
        @{ T = 'Last 24 hours';        H = 24 },
        @{ T = 'Last 7 days';          H = 168 },
        @{ T = 'Last 30 days';         H = 720 },
        @{ T = 'Last 90 days (max)';   H = 2160 }
    )) { [void]$cboWindow.Items.Add([PSCustomObject]@{ Display = $w.T; Hours = $w.H }) }
    $cboWindow.DisplayMember = 'Display'
    $cboWindow.SelectedIndex = 1

    $btnEdit   = New-FoundryButton -Text 'Edit...' -Width 80
    $btnExport = New-FoundryButton -Text 'Export CSV' -Width 100

    foreach ($c in @($btnRefresh, $btnCancel, $lblSearch, $txtSearch, $chkRisk,
                     $lblWindow, $cboWindow, $btnEdit, $btnExport)) {
        [void]$bar.Controls.Add($c)
    }

    # ---- status strip (docked bottom) --------------------------------------------
    $statusPanel = New-Object System.Windows.Forms.Panel
    $statusPanel.Dock = 'Bottom'
    $statusPanel.Height = 46

    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Dock = 'Bottom'
    $lblStatus.Height = 22
    $lblStatus.ForeColor = [System.Drawing.Color]::DimGray
    $lblStatus.Text = 'Not loaded. Press Refresh.'
    $statusPanel.Controls.Add($lblStatus)

    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Dock = 'Top'
    $progress.Height = 6
    $progress.Style = 'Marquee'
    $progress.Visible = $false
    $statusPanel.Controls.Add($progress)

    # ---- grid (fills the rest) ----------------------------------------------------
    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.ReadOnly = $true
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.MultiSelect = $false
    $grid.RowHeadersVisible = $false
    $grid.AutoSizeColumnsMode = 'DisplayedCells'
    $grid.BackgroundColor = [System.Drawing.Color]::White
    # BorderStyle takes System.Windows.Forms.BorderStyle (None/FixedSingle/Fixed3D).
    # 'SingleBorder' belongs to the DataGridView*BorderStyle enums, not this one.
    $grid.BorderStyle = 'FixedSingle'
    $grid.EnableHeadersVisualStyles = $false
    $grid.ColumnHeadersDefaultCellStyle.Font = $script:UiFontBold
    $grid.ColumnHeadersDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(243, 243, 243)
    $grid.AlternatingRowsDefaultCellStyle.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 250)

    # Add in this order: Fill first, then docked edges, so Fill takes what is left.
    $page.Controls.Add($grid)
    $page.Controls.Add($statusPanel)
    $page.Controls.Add($bar)

    # ---- tab-local state -----------------------------------------------------------
    $tab = [PSCustomObject]@{
        Page        = $page
        Grid        = $grid
        Status      = $lblStatus
        Progress    = $progress
        Search      = $txtSearch
        RiskOnly    = $chkRisk
        Window      = $cboWindow
        BtnRefresh  = $btnRefresh
        BtnCancel   = $btnCancel
        BtnEdit     = $btnEdit
        BtnExport   = $btnExport
        AllRows     = @()
        Job         = $null
        Poller      = $null
        RefreshedAt = $null
        State       = $State
    }

    # CRITICAL: handlers below fire AFTER this function has returned. PowerShell resolves
    # a scriptblock's free variables through the DYNAMIC scope chain at invocation time,
    # not the defining scope, so by then $tab and the sibling scriptblocks are $null and
    # every button silently does nothing. Module scope ($script:) outlives the return, so
    # the tab and its scriptblocks are published there and referenced through it.
    # NOT .GetNewClosure(): that rebinds to a new dynamic module and breaks lookup of
    # module-private functions (Start-FoundryUiJob, Show-FoundryEditDialog) and $script: vars.
    $script:ManageTab = $tab

    # =============================================================================
    #  Rendering
    # =============================================================================

    $applyFilter = {
        $rows = Select-FoundryGridFilter -Rows $script:ManageTab.AllRows `
                    -Search $script:ManageTab.Search.Text -RiskOnly:$script:ManageTab.RiskOnly.Checked

        # Bind through a BindingList so the grid updates without a manual repaint.
        # BindingList reports SupportsSorting = false, so DataGridView header clicks are
        # ignored. Sort here instead, worst risk first - that is the useful default.
        $bl = New-Object 'System.ComponentModel.BindingList[object]'
        foreach ($r in @($rows | Sort-Object RiskRank, Deployment)) { $bl.Add($r) }
        $script:ManageTab.Grid.DataSource = $bl

        # Hide the columns that exist only for sorting / drill-through.
        foreach ($hidden in @('RiskRank', 'Source', 'Format')) {
            if ($script:ManageTab.Grid.Columns.Contains($hidden)) { $script:ManageTab.Grid.Columns[$hidden].Visible = $false }
        }

        # Splat conditionally: RefreshedAt is [datetime] and binding $null throws, which
        # would break search/filter before the first Refresh has ever run.
        $summaryArgs = @{ AllRows = $script:ManageTab.AllRows; VisibleRows = $rows }
        if ($script:ManageTab.RefreshedAt) { $summaryArgs['RefreshedAt'] = $script:ManageTab.RefreshedAt }
        $script:ManageTab.Status.Text = Get-FoundryGridSummary @summaryArgs
    }

    $tab | Add-Member -NotePropertyName ApplyFilter -NotePropertyValue $applyFilter -Force

    # Colour the Risk cell. Done in CellFormatting rather than by walking rows, so it
    # stays correct through sorting, filtering and scrolling without extra bookkeeping.
    $grid.Add_CellFormatting({
        param($sender, $e)
        if ($e.ColumnIndex -lt 0 -or $e.RowIndex -lt 0) { return }
        $col = $sender.Columns[$e.ColumnIndex].Name
        if ($col -ne 'Risk') { return }

        $risk = [string]$e.Value
        if ($script:RiskColors.ContainsKey($risk)) {
            $e.CellStyle.ForeColor = $script:RiskColors[$risk]
            if ($risk -in @('Critical', 'Retired')) { $e.CellStyle.Font = $script:UiFontBold }
        }
    })

    # =============================================================================
    #  Loading
    # =============================================================================

    $finishLoad = {
        param($outcome)

        $script:ManageTab.Progress.Visible = $false
        $script:ManageTab.BtnRefresh.Enabled = $true
        $script:ManageTab.BtnCancel.Enabled = $false
        $script:ManageTab.Job = $null

        if ($outcome.Error) {
            Write-FoundryLog -Message "Inventory failed: $($outcome.Error)" -Level ERROR | Out-Null

            # An expired session is not a bug in the scan, and saying "could not load
            # inventory" for it sends people looking in the wrong place.
            if (Test-FoundryAuthError -Message ([string]$outcome.Error)) {
                $script:ManageTab.Status.Text = 'Your Azure session expired - sign in again.'
                [System.Windows.Forms.MessageBox]::Show(
                    'Your Azure session has expired.' + [Environment]::NewLine + [Environment]::NewLine +
                    'Click "Switch account..." in the header to sign in again. If the browser ' +
                    'lands on a page that cannot be reached, accept the offer of device code sign-in.',
                    'Session expired',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
                return
            }

            $script:ManageTab.Status.Text = 'Load failed - see the log for details.'
            [System.Windows.Forms.MessageBox]::Show($outcome.Error, 'Could not load inventory',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            return
        }

        $inv = @($outcome.Result)
        $script:ManageTab.State.Inventory = $inv
        $script:ManageTab.AllRows = ConvertTo-FoundryGridRow -Inventory $inv
        $script:ManageTab.RefreshedAt = [DateTime]::Now
        & $script:ManageTab.ApplyFilter

        Write-FoundryLog -Message "Grid loaded with $($script:ManageTab.AllRows.Count) deployment(s)." -Level OK | Out-Null
    }

    $tab | Add-Member -NotePropertyName FinishLoad -NotePropertyValue $finishLoad -Force

    $startLoad = {
        if ($script:ManageTab.Job) { return }
        if (-not $script:ManageTab.State.Context) {
            [System.Windows.Forms.MessageBox]::Show('Sign in to Azure first.', 'Not signed in',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }

        $hours = 0
        if ($script:ManageTab.Window.SelectedItem) { $hours = [int]$script:ManageTab.Window.SelectedItem.Hours }

        $script:ManageTab.BtnRefresh.Enabled = $false
        $script:ManageTab.BtnCancel.Enabled = $true
        $script:ManageTab.Progress.Visible = $true
        $script:ManageTab.Status.Text = 'Scanning tenant...'

        Write-FoundryLog -Message "Starting tenant scan (usage window: $(if ($hours) { "$hours h" } else { 'skipped' }))." -Level STEP | Out-Null

        $body = {
            param($Context, $Arguments, $Sync)
            Get-FoundryInventory -Context $Context `
                -IncludeRisk `
                -IncludeUsage:([bool]$Arguments.Hours) `
                -UsageHours ([int]$Arguments.Hours) `
                -WarnDays ([int]$Arguments.WarnDays) `
                -Cancellation $Sync.Cancel `
                -Progress { param($m) $Sync.Status = $m }
        }

        $script:ManageTab.Job = Start-FoundryUiJob -Body $body -Context $script:ManageTab.State.Context `
                      -Arguments @{ Hours = $hours; WarnDays = $script:ManageTab.State.WarnDays } `
                      -ModulePath $script:ManageTab.State.ModulePath

        $poller = New-Object System.Windows.Forms.Timer
        $poller.Interval = 400
        $poller.Add_Tick({
            # Mirror worker progress and drain the log into the console window.
            if ($script:ManageTab.Job -and $script:ManageTab.Job.Sync.Status) { $script:ManageTab.Status.Text = [string]$script:ManageTab.Job.Sync.Status }
            Sync-FoundryLogWindow

            if (-not (Test-FoundryUiJob -Job $script:ManageTab.Job)) { return }

            $this.Stop(); $this.Dispose()
            $outcome = Complete-FoundryUiJob -Job $script:ManageTab.Job
            & $script:ManageTab.FinishLoad $outcome
        })
        $script:ManageTab.Poller = $poller
        $poller.Start()
    }

    $tab | Add-Member -NotePropertyName StartLoad -NotePropertyValue $startLoad -Force

    # =============================================================================
    #  Wiring
    # =============================================================================

    $btnRefresh.Add_Click({ & $script:ManageTab.StartLoad })

    $btnCancel.Add_Click({
        if ($script:ManageTab.Job) {
            Stop-FoundryOperation -Cancellation $script:ManageTab.Job.Sync.Cancel -Reason 'Cancelled from the grid'
            $script:ManageTab.Status.Text = 'Cancelling...'
            $script:ManageTab.BtnCancel.Enabled = $false
            Write-FoundryLog -Message 'Scan cancellation requested.' -Level WARN | Out-Null
        }
    })

    # Filter as you type. Cheap: it runs over an in-memory list, no Azure calls.
    $txtSearch.Add_TextChanged({ & $script:ManageTab.ApplyFilter })
    $chkRisk.Add_CheckedChanged({ & $script:ManageTab.ApplyFilter })

    $openEditor = {
        $row = $null
        if ($script:ManageTab.Grid.CurrentRow -and $script:ManageTab.Grid.CurrentRow.DataBoundItem) {
            $row = $script:ManageTab.Grid.CurrentRow.DataBoundItem.Source
        }
        if (-not $row) { return }

        $changed = Show-FoundryEditDialog -Owner $script:ManageTab.State.Form -Row $row -State $script:ManageTab.State
        if ($changed) {
            # The dialog mutates the inventory row in place, so re-project and re-filter
            # rather than re-scanning the whole tenant for one edit.
            $script:ManageTab.AllRows = ConvertTo-FoundryGridRow -Inventory $script:ManageTab.State.Inventory
            & $script:ManageTab.ApplyFilter
        }
    }

    $tab | Add-Member -NotePropertyName OpenEditor -NotePropertyValue $openEditor -Force

    $btnEdit.Add_Click({ & $script:ManageTab.OpenEditor })
    $grid.Add_CellDoubleClick({ param($s, $e) if ($e.RowIndex -ge 0) { & $script:ManageTab.OpenEditor } })

    # Enter opens the editor; the grid is read-only so Enter has no other job.
    $grid.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
            $e.Handled = $true
            & $script:ManageTab.OpenEditor
        }
    })

    $btnExport.Add_Click({
        if (@($script:ManageTab.State.Inventory).Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show('Nothing to export - load the inventory first.',
                'Export', [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }

        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Filter = 'CSV (*.csv)|*.csv|All files (*.*)|*.*'
        $dlg.FileName = "foundry-inventory-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss')).csv"
        if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }

        try {
            # UseCulture so the file opens straight into Excel on a Dutch machine, where
            # the list separator is ';' rather than ','.
            Export-FoundryInventory -Inventory $script:ManageTab.State.Inventory -Path $dlg.FileName -UseCultureDelimiter | Out-Null
            $script:ManageTab.Status.Text = "Exported to $($dlg.FileName)"
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show("$_", 'Export failed',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    })

    $tab
}
