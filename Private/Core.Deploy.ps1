# =====================================================================================
#  Deployment
#
#  Creates (or reuses) a Foundry resource and puts a model deployment on it.
#  Idempotent: an existing resource group / resource / deployment is reused, not
#  recreated, and the CostCenter tag is merged rather than replaced.
#
#  Two hard-won details are baked in here:
#
#   1. Anthropic (Claude) models REQUIRE a properties.modelProviderData block
#      (organizationName / countryCode / industry) and a NEWER api-version. Sending the
#      block with the older version silently drops it and ARM answers 400
#      InvalidModelProviderData.
#
#   2. Projects require properties.allowProjectManagement = true on the account. The
#      Az cmdlets do not expose it, so it is PATCHed and then VERIFIED - a silent failure
#      here surfaces later as "project can only create under AIServices kind account
#      with allowprojectmanagement set to true".
# =====================================================================================

function Get-RequiredProviderField {
    <#
    .SYNOPSIS
        Works out which provider fields ARM is complaining about, from a failed
        deployment response.

    .DESCRIPTION
        Anthropic models answer a missing or malformed properties.modelProviderData with
        HTTP 400 InvalidModelProviderData. The message wording is not contractual, so
        this reads it defensively: parse as JSON when possible, fall back to the raw
        text, and look for the field names we actually know how to supply. Returns an
        empty array when the failure is about something else, which is the signal to the
        caller to report the raw ARM error instead of guessing.

        Never throws: it runs inside an error path, and an exception here would replace
        a useful Azure message with a useless one.
    #>
    [CmdletBinding()]
    param([string]$ResponseContent)

    $known = @{
        organizationName = 'organizationName (your organisation name)'
        countryCode      = 'countryCode (2-letter ISO country code)'
        industry         = 'industry (one of the accepted industry values)'
    }

    $found = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($ResponseContent)) { return $found.ToArray() }

    try {
        $text = $ResponseContent
        $code = ''

        # Prefer the structured message; fall back to the raw body if it is not JSON.
        try {
            $json = $ResponseContent | ConvertFrom-Json -ErrorAction Stop
            $code = [string]$json.error.code
            if ($json.error.message) { $text = [string]$json.error.message }
        }
        catch { }

        $isProviderError = ($code -match 'ModelProviderData') -or
                           ($text -match 'modelProviderData') -or
                           ($text -match 'provider data')

        foreach ($k in $known.Keys) {
            # Word-boundary match so "industry" inside another word does not count.
            if ($text -match "\b$([regex]::Escape($k))\b") { [void]$found.Add($known[$k]) }
        }

        # ARM sometimes names the block without naming the fields. Asking for all three
        # is better than asking for none - they are always supplied together anyway.
        if ($found.Count -eq 0 -and $isProviderError) {
            foreach ($k in @('organizationName', 'countryCode', 'industry')) { [void]$found.Add($known[$k]) }
        }
    }
    catch {
        return @()
    }

    return $found.ToArray()
}

function New-FoundryDeployment {
    <#
    .SYNOPSIS
        Deploys a model, creating the Foundry resource if needed.
    .PARAMETER StatusSink
        Optional synchronized hashtable; .Status is updated so a GUI can show progress.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        $Context,
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        [Parameter(Mandatory = $true)][string]$ResourceName,
        [Parameter(Mandatory = $true)][string]$ResourceGroup,
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$CostCenter,
        [string]$Owner = '',
        [Parameter(Mandatory = $true)][string]$ModelName,
        [Parameter(Mandatory = $true)][string]$ModelFormat,
        [string]$ModelVersion = '',
        [Parameter(Mandatory = $true)][string]$DeploymentName,
        [Parameter(Mandatory = $true)][string]$SkuName,
        [int]$Capacity = 1,
        [string]$AccountSku = 'S0',
        [string]$OrganizationName = '',
        [string]$CountryCode = '',
        [string]$Industry = 'technology',
        [switch]$CreateProject,
        [string]$ProjectName = '',
        [string]$ArmApiVersion = '2024-10-01',
        [string]$AnthropicApiVersion = '2025-10-01-preview',
        [string]$ProjectApiVersion = '2025-06-01',
        $StatusSink,
        $Cancellation
    )

    if (-not (Assert-FoundryWritable -Action 'Deploy' -Target "$ResourceName/$DeploymentName")) { return }
    if (-not $PSCmdlet.ShouldProcess("$ResourceName/$DeploymentName", "Deploy $ModelName")) { return }

    # The resource group and the account are created with Az cmdlets that take
    # -ResourceGroupName and -Name, so they land in whatever subscription the CONTEXT
    # points at - NOT necessarily the $SubscriptionId asked for. Unbound, picking a
    # different subscription in the dropdown would quietly create everything in the
    # wrong one. Bind the context first, and let it fail loudly if it cannot.
    $Context = Get-FoundrySubscriptionContext -Context $Context -SubscriptionId $SubscriptionId

    function Report {
        param([string]$Text, [string]$Level = 'INFO')
        if ($StatusSink) { $StatusSink.Status = $Text }
        Write-FoundryLog -Message $Text -Level $Level | Out-Null
    }

    $tags = @{ CostCenter = $CostCenter }
    if ($Owner) { $tags['Owner'] = $Owner }

    $isAnthropic = ($ModelFormat -eq 'Anthropic')
    $started = [DateTime]::Now

    Report "Deploying $ModelName ($ModelFormat) as '$DeploymentName' in $Location." 'STEP'

    # ---- resource group -------------------------------------------------------------
    Report "Checking resource group '$ResourceGroup'..."
    $rg = Get-AzResourceGroup -Name $ResourceGroup -DefaultProfile $Context -ErrorAction SilentlyContinue
    if (-not $rg) {
        Report "Creating resource group '$ResourceGroup' in $Location..."
        $rg = New-AzResourceGroup -Name $ResourceGroup -Location $Location -Tag $tags -DefaultProfile $Context
        Report "CREATED resource group '$ResourceGroup' ($($rg.ResourceId))" 'OK'
        Write-FoundryAudit -Action 'CreateResourceGroup' -Target $ResourceGroup -Detail $Location -Subscription $SubscriptionId
    }
    else {
        Report "EXISTS - reusing resource group '$ResourceGroup' (nothing created)" 'OK'
        $merged = @{}
        if ($rg.Tags) { $rg.Tags.GetEnumerator() | ForEach-Object { $merged[$_.Key] = $_.Value } }
        if ($merged['CostCenter'] -ne $CostCenter) {
            $merged['CostCenter'] = $CostCenter
            Update-AzTag -ResourceId $rg.ResourceId -Tag $merged -Operation Merge -DefaultProfile $Context | Out-Null
            Report "Tagged resource group CostCenter=$CostCenter" 'OK'
        }
    }

    # ---- Foundry resource -------------------------------------------------------------
    Report "Checking Foundry resource '$ResourceName'..."
    $account = Get-AzCognitiveServicesAccount -ResourceGroupName $ResourceGroup -Name $ResourceName `
                    -DefaultProfile $Context -ErrorAction SilentlyContinue

    if (-not $account) {
        Report "Creating AIServices resource '$ResourceName' (this can take a minute)..."
        try {
            # -AssignIdentity: projects and agent features need a managed identity.
            $account = New-AzCognitiveServicesAccount -ResourceGroupName $ResourceGroup -Name $ResourceName `
                        -Type 'AIServices' -SkuName $AccountSku -Location $Location `
                        -CustomSubdomainName $ResourceName -Tag $tags `
                        -AssignIdentity -DefaultProfile $Context -Force
        }
        catch {
            # Cognitive Services accounts soft-delete: the name stays reserved ~48h.
            if ("$_" -match 'soft.?delete|FlagMustBeSetForRestore|already in use|already exists') {
                throw "Could not create '$ResourceName'. The name may belong to a soft-deleted account (names stay reserved about 48 hours) or be taken in another tenant. Purge it with: Remove-AzCognitiveServicesAccount -InRemovedState -Name '$ResourceName' -Location '$Location' -ResourceGroupName '$ResourceGroup' -Force  --  or choose another name.`r`n`r`nOriginal error: $_"
            }
            throw
        }
        Report "CREATED Foundry resource '$ResourceName' ($($account.Endpoint))" 'OK'
        Write-FoundryAudit -Action 'CreateResource' -Target $ResourceName -Detail "AIServices $Location" -Subscription $SubscriptionId
    }
    else {
        Report "EXISTS - reusing Foundry resource '$ResourceName' (nothing created)" 'OK'
        $merged = @{}
        if ($account.Tags) { $account.Tags.GetEnumerator() | ForEach-Object { $merged[$_.Key] = $_.Value } }
        if ($merged['CostCenter'] -ne $CostCenter) {
            $merged['CostCenter'] = $CostCenter
            Update-AzTag -ResourceId $account.Id -Tag $merged -Operation Merge -DefaultProfile $Context | Out-Null
            Report "Tagged resource CostCenter=$CostCenter" 'OK'
        }
    }

    # ---- deployment ---------------------------------------------------------------------
    $deploymentApi = if ($isAnthropic) { $AnthropicApiVersion } else { $ArmApiVersion }
    $depPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.CognitiveServices/accounts/$ResourceName/deployments/$DeploymentName"
    $depUrl = "$depPath`?api-version=$deploymentApi"

    Report "Checking deployment '$DeploymentName' (api-version $deploymentApi)..."
    $existing = Invoke-FoundryRest -Path $depUrl -Method GET -Context $Context -Cancellation $Cancellation

    if ($existing.Success) {
        Report "EXISTS - reusing deployment '$DeploymentName' (no capacity consumed)" 'OK'
    }
    else {
        $modelBody = @{ format = $ModelFormat; name = $ModelName }
        if ($ModelVersion) { $modelBody['version'] = $ModelVersion }

        $properties = @{ model = $modelBody }

        if ($isAnthropic) {
            $missing = New-Object System.Collections.Generic.List[string]
            if ([string]::IsNullOrWhiteSpace($OrganizationName)) { $missing.Add('organization name') | Out-Null }
            if ([string]::IsNullOrWhiteSpace($CountryCode))      { $missing.Add('country code') | Out-Null }
            if ([string]::IsNullOrWhiteSpace($Industry))         { $missing.Add('industry') | Out-Null }
            if ($missing.Count -gt 0) {
                throw "'$ModelName' is an Anthropic model and needs provider data before it can be deployed. Missing: $($missing -join ', ')."
            }

            # Submitting this ACCEPTS Anthropic's commercial terms and the values are
            # forwarded to Anthropic with every request.
            $properties['modelProviderData'] = @{
                organizationName = $OrganizationName
                countryCode      = $CountryCode.ToUpperInvariant()
                industry         = $Industry.ToLowerInvariant()
            }
            Report "Including Anthropic provider data (org '$OrganizationName', $($CountryCode.ToUpperInvariant()), $Industry)." 'DATA'
        }

        $body = @{ sku = @{ name = $SkuName; capacity = $Capacity }; properties = $properties } | ConvertTo-Json -Depth 10

        Report "Creating deployment '$DeploymentName'..."
        $put = Invoke-FoundryRest -Path $depUrl -Method PUT -Payload $body -Context $Context -Cancellation $Cancellation

        if (-not $put.Success) {
            # @() so an empty return does not unroll to $null before .Count is read.
            $required = @(Get-RequiredProviderField -ResponseContent $put.Content)
            if ($required.Count -gt 0) {
                throw "Model '$ModelName' needs extra provider information before Azure will deploy it: $($required -join ', ').`r`n`r`nARM said: $($put.Content)"
            }
            throw "Azure rejected the deployment (HTTP $($put.StatusCode)):`r`n$($put.Content)"
        }

        # Poll to completion. The success flag lives OUTSIDE the loop so a run of failed
        # reads times out rather than falling through as success.
        $ready = $false
        $state = $null
        for ($i = 1; $i -le 60; $i++) {
            if (Test-FoundryCancelled -Cancellation $Cancellation) { throw 'Cancelled.' }
            Start-Sleep -Seconds 10
            $check = Invoke-FoundryRest -Path $depUrl -Method GET -Context $Context -Cancellation $Cancellation
            if (-not $check.Success) { continue }

            $state = [string]$check.Json.properties.provisioningState
            Report "Deployment state: $state ($([int]($i * 10))s)"
            if ($state -eq 'Succeeded') { $ready = $true; break }
            if ($state -in 'Failed', 'Canceled') { throw "Deployment finished with state '$state'." }
        }
        if (-not $ready) { throw "Timed out waiting for '$DeploymentName' to finish provisioning (last state: $state)." }

        Report "CREATED deployment '$DeploymentName' ($ModelName, $SkuName, capacity $Capacity)" 'OK'
        Write-FoundryAudit -Action 'CreateDeployment' -Target "$ResourceName/$DeploymentName" `
            -Detail "$ModelName v$ModelVersion, $SkuName, capacity $Capacity" -Subscription $SubscriptionId
    }

    # ---- optional project ----------------------------------------------------------------
    $projectEndpoint = ''
    if ($CreateProject) {
        if ([string]::IsNullOrWhiteSpace($ProjectName)) { $ProjectName = "$ResourceName-project" }

        # One implementation, shared with the Enable button in the edit dialog.
        $accountId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.CognitiveServices/accounts/$ResourceName"
        Enable-FoundryProjectManagement -Context $Context -AccountId $accountId `
            -SubscriptionId $SubscriptionId -ApiVersion $AnthropicApiVersion `
            -StatusSink $StatusSink -Cancellation $Cancellation -Confirm:$false | Out-Null

        $projPath = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.CognitiveServices/accounts/$ResourceName/projects/$ProjectName"
        $projUrl = "$projPath`?api-version=$ProjectApiVersion"

        $projGet = Invoke-FoundryRest -Path $projUrl -Method GET -Context $Context -Cancellation $Cancellation
        if ($projGet.Success) {
            Report "EXISTS - reusing project '$ProjectName'" 'OK'
        }
        else {
            Report "Creating project '$ProjectName'..."
            $projBody = @{
                location   = $Location
                tags       = $tags
                identity   = @{ type = 'SystemAssigned' }
                properties = @{ displayName = $ProjectName; description = "Created by FoundryAdmin. Cost centre: $CostCenter" }
            } | ConvertTo-Json -Depth 10

            $projPut = Invoke-FoundryRest -Path $projUrl -Method PUT -Payload $projBody -Context $Context -Cancellation $Cancellation
            if (-not $projPut.Success) {
                throw "Failed to create project '$ProjectName' (HTTP $($projPut.StatusCode)):`r`n$($projPut.Content)"
            }
            Report "CREATED project '$ProjectName'" 'OK'
            Write-FoundryAudit -Action 'CreateProject' -Target "$ResourceName/$ProjectName" -Subscription $SubscriptionId
        }
        $projectEndpoint = "https://$ResourceName.services.ai.azure.com/api/projects/$ProjectName"
    }

    # ---- result ------------------------------------------------------------------------
    $account = Get-AzCognitiveServicesAccount -ResourceGroupName $ResourceGroup -Name $ResourceName -DefaultProfile $Context
    $elapsed = [DateTime]::Now - $started
    Report "Done in $([int]$elapsed.TotalSeconds)s." 'OK'

    [PSCustomObject]@{
        ResourceName      = $ResourceName
        ResourceGroup     = $ResourceGroup
        SubscriptionId    = $SubscriptionId
        Location          = $Location
        DeploymentName    = $DeploymentName
        ModelName         = $ModelName
        ModelVersion      = $ModelVersion
        SkuName           = $SkuName
        Capacity          = $Capacity
        CostCenter        = $CostCenter
        Owner             = $Owner
        Endpoint          = $account.Endpoint
        AzureAIEndpoint   = "https://$ResourceName.services.ai.azure.com/models"
        AnthropicEndpoint = $(if ($isAnthropic) { "https://$ResourceName.services.ai.azure.com/anthropic" } else { '' })
        ProjectEndpoint   = $projectEndpoint
    }
}
