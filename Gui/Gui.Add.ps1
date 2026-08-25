# =====================================================================================
#  "Add LLM" tab
#
#  Deploys a model. Region and model are live dropdowns; deprecated and retired models
#  are excluded because they cannot be deployed at all.
#
#  Anthropic/Claude models additionally require a modelProviderData attestation block
#  (organizationName, countryCode, industry) sent with a newer ARM api-version. That
#  block is only enabled when an Anthropic model is selected, and submitting it accepts
#  Anthropic's commercial terms - hence the warning text on the group.
# =====================================================================================

function New-FoundryAddTab {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$State)

    $page = New-Object System.Windows.Forms.TabPage
    $page.Text = 'Add LLM'
    $page.Padding = New-Object System.Windows.Forms.Padding(10)
    $page.UseVisualStyleBackColor = $true
    $page.AutoScroll = $true

    $host_ = New-Object System.Windows.Forms.TableLayoutPanel
    $host_.Dock = 'Top'
    $host_.ColumnCount = 2
    $host_.AutoSize = $true
    $host_.AutoSizeMode = 'GrowAndShrink'
    [void]$host_.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 190)))
    [void]$host_.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 560)))
    # NOTE: $host_ is added to $page at the END of this function, not here. Docked children
    # lay out in REVERSE insertion order, so adding it first would push the entire input
    # form below the Deploy button.

    $row = 0
    function Add-Row {
        param([string]$Label, $Control, [string]$Hint)
        $host_.Controls.Add((New-FoundryLabel -Text $Label), 0, $script:AddRowIndex)
        $Control.Width = 540
        $Control.Margin = New-Object System.Windows.Forms.Padding(0, 3, 0, 0)
        $host_.Controls.Add($Control, 1, $script:AddRowIndex)
        $script:AddRowIndex++
        if ($Hint) {
            $host_.Controls.Add((New-FoundryLabel -Text ''), 0, $script:AddRowIndex)
            $host_.Controls.Add((New-FoundryLabel -Text $Hint -Muted), 1, $script:AddRowIndex)
            $script:AddRowIndex++
        }
    }
    $script:AddRowIndex = 0

    $cboSub = New-Object System.Windows.Forms.ComboBox
    $cboSub.DropDownStyle = 'DropDownList'; $cboSub.DisplayMember = 'Display'
    Add-Row -Label 'Subscription' -Control $cboSub

    $txtResource = New-Object System.Windows.Forms.TextBox
    Add-Row -Label 'Foundry resource name' -Control $txtResource `
            -Hint 'Globally unique. Lowercase letters, numbers and hyphens.'

    $cboRg = New-Object System.Windows.Forms.ComboBox
    $cboRg.DropDownStyle = 'DropDown'
    $cboRg.AutoCompleteMode = 'SuggestAppend'; $cboRg.AutoCompleteSource = 'ListItems'
    Add-Row -Label 'Resource group' -Control $cboRg `
            -Hint 'Pick an existing group or type a new name to create it.'

    $cboRegion = New-Object System.Windows.Forms.ComboBox
    $cboRegion.DropDownStyle = 'DropDownList'; $cboRegion.DisplayMember = 'Display'
    Add-Row -Label 'Region' -Control $cboRegion

    $cboModel = New-Object System.Windows.Forms.ComboBox
    $cboModel.DropDownStyle = 'DropDownList'; $cboModel.DisplayMember = 'Display'
    Add-Row -Label 'AI model' -Control $cboModel `
            -Hint 'Retired and deprecated models are excluded - they cannot be deployed.'

    $txtDeployment = New-Object System.Windows.Forms.TextBox
    Add-Row -Label 'Deployment name' -Control $txtDeployment

    $cboSku = New-Object System.Windows.Forms.ComboBox
    $cboSku.DropDownStyle = 'DropDownList'; $cboSku.DisplayMember = 'Display'
    Add-Row -Label 'Deployment type' -Control $cboSku

    $numCapacity = New-Object System.Windows.Forms.NumericUpDown
    $numCapacity.Minimum = 1; $numCapacity.Maximum = 100000; $numCapacity.Value = 1
    Add-Row -Label 'Capacity (TPM thousands)' -Control $numCapacity

    $txtCost = New-Object System.Windows.Forms.TextBox
    Add-Row -Label 'Cost centre' -Control $txtCost -Hint "Applied as the 'CostCenter' tag."

    $txtOwner = New-Object System.Windows.Forms.TextBox
    Add-Row -Label 'Owner' -Control $txtOwner -Hint "Applied as the 'Owner' tag - Azure has no owner field."

    # ---- optional Foundry project ----------------------------------------------------
    # A project is a child of the account. Creating one also needs
    # properties.allowProjectManagement = $true on the account, which New-FoundryDeployment
    # patches and then verifies - the Az cmdlets do not expose that flag.
    $chkProject = New-Object System.Windows.Forms.CheckBox
    $chkProject.Text = 'Create a Foundry project on this resource'
    $chkProject.AutoSize = $true
    Add-Row -Label 'Project' -Control $chkProject `
            -Hint 'Off by default. A project groups agents, files and evaluations, and gives an Entra-only project endpoint.'

    $txtProject = New-Object System.Windows.Forms.TextBox
    $txtProject.Enabled = $false
    Add-Row -Label 'Project name' -Control $txtProject `
            -Hint 'Leave blank to use "<resource>-project".'

    # Only meaningful when the box is ticked, and it prefills from the resource name so
    # the common case needs no typing.
    $chkProject.Add_CheckedChanged({
        $t = $script:AddTab
        $t.ProjectName.Enabled = [bool]$t.CreateProject.Checked
        if ($t.CreateProject.Checked -and -not $t.ProjectName.Text.Trim() -and $t.Resource.Text.Trim()) {
            $t.ProjectName.Text = "$($t.Resource.Text.Trim())-project"
        }
    })

    # ---- Anthropic provider data ---------------------------------------------------
    $grpAnthropic = New-Object System.Windows.Forms.GroupBox
    $grpAnthropic.Text = 'Anthropic provider data (required for Claude models)'
    $grpAnthropic.Dock = 'Top'
    $grpAnthropic.Height = 118
    $grpAnthropic.Enabled = $false
    $grpAnthropic.Margin = New-Object System.Windows.Forms.Padding(0, 10, 0, 0)

    $antGrid = New-Object System.Windows.Forms.TableLayoutPanel
    $antGrid.Dock = 'Fill'; $antGrid.ColumnCount = 4; $antGrid.RowCount = 3
    [void]$antGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 130)))
    [void]$antGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 60)))
    [void]$antGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 80)))
    [void]$antGrid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 40)))
    $grpAnthropic.Controls.Add($antGrid)

    $txtOrg = New-Object System.Windows.Forms.TextBox; $txtOrg.Dock = 'Fill'
    $txtCountry = New-Object System.Windows.Forms.TextBox; $txtCountry.Dock = 'Fill'
    $txtCountry.MaxLength = 2; $txtCountry.CharacterCasing = 'Upper'
    $cboIndustry = New-Object System.Windows.Forms.ComboBox
    $cboIndustry.DropDownStyle = 'DropDownList'; $cboIndustry.Dock = 'Fill'
    foreach ($i in @('technology','finance','healthcare','education','retail','manufacturing','government','media','other')) {
        [void]$cboIndustry.Items.Add($i)
    }
    $cboIndustry.SelectedIndex = 0

    $lblAntWarn = New-Object System.Windows.Forms.Label
    $lblAntWarn.Text = "These values are sent to Anthropic with every request and accept Anthropic's commercial terms on your behalf, so they must describe your real organisation."
    $lblAntWarn.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30)
    $lblAntWarn.Dock = 'Fill'
    $lblAntWarn.AutoSize = $false

    $antGrid.Controls.Add((New-FoundryLabel -Text 'Organisation'), 0, 0)
    $antGrid.Controls.Add($txtOrg, 1, 0)
    $antGrid.Controls.Add((New-FoundryLabel -Text 'Country'), 2, 0)
    $antGrid.Controls.Add($txtCountry, 3, 0)
    $antGrid.Controls.Add((New-FoundryLabel -Text 'Industry'), 0, 1)
    $antGrid.Controls.Add($cboIndustry, 1, 1)
    $antGrid.SetColumnSpan($lblAntWarn, 4)
    $antGrid.Controls.Add($lblAntWarn, 0, 2)

    # ---- actions ----------------------------------------------------------------------
    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Top'
    $actions.Height = 44
    $actions.Margin = New-Object System.Windows.Forms.Padding(0, 10, 0, 0)

    $btnDeploy = New-FoundryButton -Text 'Deploy' -Width 120 -Primary
    $btnReload = New-FoundryButton -Text 'Reload lists' -Width 110
    [void]$actions.Controls.Add($btnDeploy)
    [void]$actions.Controls.Add($btnReload)

    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.Dock = 'Top'
    $lblStatus.Height = 24
    $lblStatus.ForeColor = [System.Drawing.Color]::DimGray

    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Dock = 'Top'; $progress.Height = 6; $progress.Style = 'Marquee'; $progress.Visible = $false

    # Docked children stack in reverse, so add in reverse visual order.
    $page.Controls.Add($progress)
    $page.Controls.Add($lblStatus)
    $page.Controls.Add($actions)
    $page.Controls.Add($grpAnthropic)
    $page.Controls.Add($host_)      # last = topmost, see note above

    $tab = [PSCustomObject]@{
        Page = $page; State = $State
        Sub = $cboSub; Resource = $txtResource; Rg = $cboRg; Region = $cboRegion
        Model = $cboModel; Deployment = $txtDeployment; Sku = $cboSku; Capacity = $numCapacity
        Cost = $txtCost; Owner = $txtOwner
        CreateProject = $chkProject; ProjectName = $txtProject
        Anthropic = $grpAnthropic; Org = $txtOrg; Country = $txtCountry; Industry = $cboIndustry
        BtnDeploy = $btnDeploy; Status = $lblStatus; Progress = $progress
        Job = $null; Suppress = $false
        CatalogJob = $null; CatalogPoller = $null; CatalogDeadline = $null
        CatalogGeneration = 0; CatalogGenerationRunning = 0
    }

    # See the note in Gui.Manage.ps1: these handlers fire after this builder returns, so
    # the tab and its scriptblocks must live in module scope to remain reachable.
    $script:AddTab = $tab

    # =============================================================================
    #  Behaviour
    # =============================================================================

    # -----------------------------------------------------------------------------
    #  Loading the model catalog
    #
    #  A region's model list is a PAGED ARM query - up to 100 sequential requests, each
    #  with its own retry and backoff. Run on the UI thread it froze the window solid for
    #  as long as that took, which is indistinguishable from a crash: the previous version
    #  did exactly that and the report was "it locks up loading the models".
    #
    #  So: background runspace, progress per page, and switching region while a load is in
    #  flight cancels it rather than queueing behind it. A generation counter drops the
    #  result of a load whose region is no longer selected - otherwise a slow first region
    #  can overwrite the models of the one you switched to.
    # -----------------------------------------------------------------------------
    $loadModels = {
        $t = $script:AddTab
        $sub = $t.Sub.SelectedItem
        $region = $t.Region.SelectedItem
        if (-not $sub -or -not $region) { return }

        # Cancel anything already running: the user has moved on.
        if ($t.CatalogJob) {
            Stop-FoundryOperation -Cancellation $t.CatalogJob.Sync.Cancel -Reason 'Region changed' | Out-Null
            $t.CatalogJob = $null
        }
        if ($t.CatalogPoller) {
            try { $t.CatalogPoller.Stop(); $t.CatalogPoller.Dispose() } catch { }
            $t.CatalogPoller = $null
        }

        $t.CatalogGeneration = [int]$t.CatalogGeneration + 1
        $generation = $t.CatalogGeneration

        $t.Suppress = $true
        $t.Model.Items.Clear()
        $t.Sku.Items.Clear()
        $t.Suppress = $false
        $t.BtnDeploy.Enabled = $false
        $t.Status.Text = "Loading models for $($region.Display)..."

        $body = {
            param($Context, $Arguments, $Sync)
            $Sync.Status = "Reading the model catalog for $($Arguments.Location)..."
            Get-FoundryDeployableModel -Context $Context `
                -SubscriptionId $Arguments.SubscriptionId -Location $Arguments.Location `
                -Cancellation $Sync.Cancel `
                -Progress { param($Page, $SoFar) $Sync.Status = "Reading the model catalog - page $Page, $SoFar entries so far..." }
        }

        $t.CatalogJob = Start-FoundryUiJob -Body $body -Context $t.State.Context `
                        -Arguments @{ SubscriptionId = $sub.SubscriptionId; Location = $region.Location } `
                        -ModulePath $t.State.ModulePath
        $t.CatalogGenerationRunning = $generation
        $t.CatalogDeadline = ([datetime]::UtcNow).AddSeconds(180)

        $poller = New-Object System.Windows.Forms.Timer
        $poller.Interval = 250
        $poller.Add_Tick({
            $t = $script:AddTab
            if (-not $t -or -not $t.CatalogJob) { $this.Stop(); $this.Dispose(); return }

            if ($t.CatalogJob.Sync.Status) { $t.Status.Text = [string]$t.CatalogJob.Sync.Status }
            Sync-FoundryLogWindow

            $finished = Test-FoundryUiJob -Job $t.CatalogJob
            $expired = ([datetime]::UtcNow -gt $t.CatalogDeadline)
            if (-not $finished -and -not $expired) { return }

            $this.Stop(); $this.Dispose()
            $t.CatalogPoller = $null

            if ($finished) { $outcome = Complete-FoundryUiJob -Job $t.CatalogJob }
            else {
                Stop-FoundryOperation -Cancellation $t.CatalogJob.Sync.Cancel -Reason 'Timed out' | Out-Null
                $outcome = [PSCustomObject]@{ Result = $null; Error = 'The model catalog did not answer within 180 seconds.' }
            }

            $wasGeneration = $t.CatalogGenerationRunning
            $t.CatalogJob = $null
            $t.BtnDeploy.Enabled = $true

            # The region changed while this was in flight - its models are not wanted.
            if ($wasGeneration -ne $t.CatalogGeneration) { return }

            if ($outcome.Error) {
                $t.Status.Text = "Could not load models: $($outcome.Error)"
                Write-FoundryLog -Message "Model catalog load failed: $($outcome.Error)" -Level ERROR | Out-Null
                return
            }

            $models = @($outcome.Result)
            $regionName = if ($t.Region.SelectedItem) { $t.Region.SelectedItem.Display } else { 'this region' }

            $t.Suppress = $true
            $t.Model.Items.Clear()
            foreach ($m in $models) { [void]$t.Model.Items.Add($m) }
            $t.Suppress = $false

            if ($t.Model.Items.Count -gt 0) {
                $t.Model.SelectedIndex = 0
                $t.Status.Text = "$($t.Model.Items.Count) deployable models in $regionName."
            }
            else {
                $t.Sku.Items.Clear()
                $t.Status.Text = "No deployable models in $regionName."
            }
        })
        $t.CatalogPoller = $poller
        $poller.Start()
    }

    $tab | Add-Member -NotePropertyName LoadModels -NotePropertyValue $loadModels -Force

    $onModelChanged = {
        if ($script:AddTab.Suppress) { return }
        $m = $script:AddTab.Model.SelectedItem
        if (-not $m) { return }

        $script:AddTab.Deployment.Text = $m.Name
        $script:AddTab.Anthropic.Enabled = ($m.Format -eq 'Anthropic')

        $script:AddTab.Suppress = $true
        $script:AddTab.Sku.Items.Clear()
        foreach ($sku in @($m.Skus)) {
            $cap = $sku.capacity
            $display = $sku.name
            if ($cap -and $null -ne $cap.minimum -and $null -ne $cap.maximum) {
                $display += "   ($($cap.minimum) - $($cap.maximum))"
            }
            [void]$script:AddTab.Sku.Items.Add([PSCustomObject]@{ Display = $display; Name = $sku.name; Capacity = $cap })
        }
        $script:AddTab.Suppress = $false
        if ($script:AddTab.Sku.Items.Count -gt 0) { $script:AddTab.Sku.SelectedIndex = 0 }
    }

    $tab | Add-Member -NotePropertyName OnModelChanged -NotePropertyValue $onModelChanged -Force

    $onSkuChanged = {
        if ($script:AddTab.Suppress) { return }
        $sku = $script:AddTab.Sku.SelectedItem
        if (-not $sku -or -not $sku.Capacity) { return }

        $cap = $sku.Capacity
        $min = 1;      if ($null -ne $cap.minimum) { $min = [int]$cap.minimum }
        $max = 100000; if ($null -ne $cap.maximum) { $max = [int]$cap.maximum }
        $def = $min;   if ($null -ne $cap.default) { $def = [int]$cap.default }
        if ($min -lt 1) { $min = 1 }
        if ($max -lt $min) { $max = $min }
        $def = [Math]::Min([Math]::Max($def, $min), $max)

        $script:AddTab.Capacity.Minimum = $min
        $script:AddTab.Capacity.Maximum = $max
        $script:AddTab.Capacity.Value = $def
    }

    $tab | Add-Member -NotePropertyName OnSkuChanged -NotePropertyValue $onSkuChanged -Force

    $cboRegion.Add_SelectedIndexChanged({ if (-not $script:AddTab.Suppress) { & $script:AddTab.LoadModels } })
    $cboModel.Add_SelectedIndexChanged({ & $script:AddTab.OnModelChanged })
    $cboSku.Add_SelectedIndexChanged({ & $script:AddTab.OnSkuChanged })
    $btnReload.Add_Click({ & $script:AddTab.LoadModels })

    $btnDeploy.Add_Click({
        $sub = $script:AddTab.Sub.SelectedItem
        $region = $script:AddTab.Region.SelectedItem
        $model = $script:AddTab.Model.SelectedItem
        $sku = $script:AddTab.Sku.SelectedItem

        $problems = New-Object System.Collections.Generic.List[string]
        if (-not $sub)    { $problems.Add('Select a subscription.') | Out-Null }
        if (-not $region) { $problems.Add('Select a region.') | Out-Null }
        if (-not $model)  { $problems.Add('Select a model.') | Out-Null }
        if (-not $sku)    { $problems.Add('Select a deployment type.') | Out-Null }
        if ($script:AddTab.Resource.Text.Trim() -notmatch '^[a-z0-9][a-z0-9-]{1,62}[a-z0-9]$') {
            $problems.Add('Resource name: 3-64 chars, lowercase letters, digits and hyphens, not starting or ending with a hyphen.') | Out-Null
        }
        if ([string]::IsNullOrWhiteSpace($script:AddTab.Rg.Text))   { $problems.Add('Resource group is required.') | Out-Null }
        if ([string]::IsNullOrWhiteSpace($script:AddTab.Cost.Text)) { $problems.Add('Cost centre is required.') | Out-Null }
        if ([string]::IsNullOrWhiteSpace($script:AddTab.Deployment.Text)) { $problems.Add('Deployment name is required.') | Out-Null }

        if ($model -and $model.Format -eq 'Anthropic') {
            if ([string]::IsNullOrWhiteSpace($script:AddTab.Org.Text))     { $problems.Add('Anthropic models need your organisation name.') | Out-Null }
            if ($script:AddTab.Country.Text.Trim() -notmatch '^[A-Za-z]{2}$') { $problems.Add('Country code must be two letters, e.g. NL.') | Out-Null }
        }

        if ($problems.Count -gt 0) {
            [System.Windows.Forms.MessageBox]::Show(($problems -join [Environment]::NewLine), 'Check your input',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }

        if (Test-FoundryReadOnly) {
            [System.Windows.Forms.MessageBox]::Show('Read-only mode is on - deployment is disabled.', 'Read-only',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
            return
        }

        $deployArgs = @{
            SubscriptionId   = $sub.SubscriptionId
            ResourceName     = $script:AddTab.Resource.Text.Trim()
            ResourceGroup    = $script:AddTab.Rg.Text.Trim()
            Location         = $region.Location
            CostCenter       = $script:AddTab.Cost.Text.Trim()
            Owner            = $script:AddTab.Owner.Text.Trim()
            ModelName        = $model.Name
            ModelFormat      = $model.Format
            ModelVersion     = $model.Version
            DeploymentName   = $script:AddTab.Deployment.Text.Trim()
            SkuName          = $sku.Name
            Capacity         = [int]$script:AddTab.Capacity.Value
            OrganizationName = $script:AddTab.Org.Text.Trim()
            CountryCode      = $script:AddTab.Country.Text.Trim()
            Industry         = [string]$script:AddTab.Industry.SelectedItem
            CreateProject    = [bool]$script:AddTab.CreateProject.Checked
            ProjectName      = $script:AddTab.ProjectName.Text.Trim()
        }

        $script:AddTab.BtnDeploy.Enabled = $false
        $script:AddTab.Progress.Visible = $true
        $script:AddTab.Status.Text = 'Deploying...'
        Write-FoundryLog -Message "Deploy requested: $($deployArgs.ModelName) as '$($deployArgs.DeploymentName)' on '$($deployArgs.ResourceName)'." -Level STEP | Out-Null

        $body = {
            param($Context, $Arguments, $Sync)
            New-FoundryDeployment @Arguments -Context $Context -StatusSink $Sync
        }

        $script:AddTab.Job = Start-FoundryUiJob -Body $body -Context $script:AddTab.State.Context `
                      -Arguments $deployArgs -ModulePath $script:AddTab.State.ModulePath

        $poller = New-Object System.Windows.Forms.Timer
        $poller.Interval = 400
        $poller.Add_Tick({
            if ($script:AddTab.Job -and $script:AddTab.Job.Sync.Status) { $script:AddTab.Status.Text = [string]$script:AddTab.Job.Sync.Status }
            Sync-FoundryLogWindow
            if (-not (Test-FoundryUiJob -Job $script:AddTab.Job)) { return }

            $this.Stop(); $this.Dispose()
            $outcome = Complete-FoundryUiJob -Job $script:AddTab.Job
            $script:AddTab.Job = $null
            $script:AddTab.Progress.Visible = $false
            $script:AddTab.BtnDeploy.Enabled = $true

            if ($outcome.Error) {
                $script:AddTab.Status.Text = 'Deployment failed.'
                [System.Windows.Forms.MessageBox]::Show($outcome.Error, 'Deployment failed',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
                return
            }

            $script:AddTab.Status.Text = "Deployed '$($outcome.Result.DeploymentName)'."
            [System.Windows.Forms.MessageBox]::Show(
                "Deployed '$($outcome.Result.DeploymentName)'." + [Environment]::NewLine + [Environment]::NewLine +
                "Endpoint: $($outcome.Result.AzureAIEndpoint)",
                'Deployed', [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null

            # Refresh the manage grid so the new deployment appears without a manual reload.
            if ($script:AddTab.State.ManageTab) { & $script:AddTab.State.ManageTab.StartLoad }
        })
        $poller.Start()
    })

    $tab
}
