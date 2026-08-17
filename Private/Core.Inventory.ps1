# =====================================================================================
#  Inventory - tenant-wide discovery of Foundry / OpenAI accounts and their deployments
#
#  Strategy:
#    1. Resource Graph for the ACCOUNTS. One query covers every subscription and is
#       roughly instant, versus walking each subscription's resource list.
#    2. Per-account ARM call for the DEPLOYMENTS. Resource Graph indexing of child
#       resources is inconsistent, so this is the reliable route - and it is where the
#       call volume lives, hence the cancellation and progress plumbing.
#
#  Everything degrades: if Resource Graph is unavailable (permission, or the provider is
#  not registered) we fall back to enumerating per subscription.
# =====================================================================================

$script:ArgApiVersion      = '2022-10-01'
$script:AccountApiVersion  = '2024-10-01'

function Get-FoundrySubscriptionList {
    <#
    .SYNOPSIS
        Every subscription the signed-in account can see, optionally limited to one tenant.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [string]$TenantId,
        $Cancellation
    )

    $subs = Invoke-FoundryRestPaged -Path "/subscriptions?api-version=2022-12-01" -Context $Context -Cancellation $Cancellation

    $out = foreach ($s in $subs) {
        if ($TenantId -and $s.tenantId -and ($s.tenantId -ne $TenantId)) { continue }
        # Disabled/expired subscriptions cannot host anything; listing them is noise.
        if ($s.state -and $s.state -notin @('Enabled', 'Warned')) { continue }

        [PSCustomObject]@{
            SubscriptionId = [string]$s.subscriptionId
            Name           = [string]$s.displayName
            State          = [string]$s.state
            TenantId       = [string]$s.tenantId
        }
    }

    [object[]]@($out | Sort-Object Name)
}

function Get-FoundryAccountList {
    <#
    .SYNOPSIS
        All Cognitive Services accounts of an AI kind, across the given subscriptions.
    .DESCRIPTION
        Uses Resource Graph. Falls back to per-subscription enumeration when Resource Graph
        is not usable, which is slower but always works.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [string[]]$SubscriptionIds,
        $Cancellation,
        [scriptblock]$Progress
    )

    if (-not $SubscriptionIds -or $SubscriptionIds.Count -eq 0) { return [object[]]@() }

    $accounts = New-Object System.Collections.Generic.List[object]

    # ---- Resource Graph -------------------------------------------------------------
    $graphWorked = $false
    try {
        $query = @"
resources
| where type =~ 'microsoft.cognitiveservices/accounts'
| where kind in~ ('AIServices','OpenAI','CognitiveServices')
| project id, name, kind, location, resourceGroup, subscriptionId, tags,
          skuName = tostring(sku.name),
          endpoint = tostring(properties.endpoint),
          customSubDomainName = tostring(properties.customSubDomainName),
          allowProjectManagement = tostring(properties.allowProjectManagement),
          publicNetworkAccess = tostring(properties.publicNetworkAccess),
          disableLocalAuth = tostring(properties.disableLocalAuth),
          provisioningState = tostring(properties.provisioningState)
| order by name asc
"@

        $skipToken = $null
        $page = 0
        do {
            $page++
            if (Test-FoundryCancelled -Cancellation $Cancellation) { break }
            if ($page -gt 50) { break }

            $bodyObj = @{
                subscriptions = @($SubscriptionIds)
                query         = $query
                options       = @{ '$top' = 1000 }
            }
            if ($skipToken) { $bodyObj.options['$skipToken'] = $skipToken }

            $r = Invoke-FoundryRest -Path "/providers/Microsoft.ResourceGraph/resources?api-version=$($script:ArgApiVersion)" `
                                    -Method POST -Payload ($bodyObj | ConvertTo-Json -Depth 10) `
                                    -Context $Context -Cancellation $Cancellation

            if (-not $r.Success) { throw "Resource Graph returned $($r.StatusCode): $($r.Content)" }

            foreach ($row in @($r.Json.data)) { $accounts.Add($row) | Out-Null }
            if ($Progress) { & $Progress "Found $($accounts.Count) AI resources..." }

            $skipToken = $r.Json.'$skipToken'
        } while ($skipToken)

        $graphWorked = $true
        Write-FoundryLog -Message "Resource Graph returned $($accounts.Count) AI account(s) across $($SubscriptionIds.Count) subscription(s)." -Level OK | Out-Null
    }
    catch {
        Write-FoundryLog -Message "Resource Graph unavailable ($($_.Exception.Message)). Falling back to per-subscription enumeration." -Level WARN | Out-Null
    }

    # ---- Fallback: walk each subscription -------------------------------------------
    if (-not $graphWorked) {
        $accounts.Clear()
        foreach ($subId in $SubscriptionIds) {
            if (Test-FoundryCancelled -Cancellation $Cancellation) { break }
            if ($Progress) { & $Progress "Scanning subscription $subId..." }

            try {
                $rows = Invoke-FoundryRestPaged `
                    -Path "/subscriptions/$subId/providers/Microsoft.CognitiveServices/accounts?api-version=$($script:AccountApiVersion)" `
                    -Context $Context -Cancellation $Cancellation

                foreach ($a in $rows) {
                    if ($a.kind -and $a.kind -notin @('AIServices', 'OpenAI', 'CognitiveServices')) { continue }
                    $accounts.Add([PSCustomObject]@{
                        id                     = $a.id
                        name                   = $a.name
                        kind                   = $a.kind
                        location               = $a.location
                        resourceGroup          = ($a.id -split '/')[4]
                        subscriptionId         = $subId
                        tags                   = $a.tags
                        skuName                = $a.sku.name
                        endpoint               = $a.properties.endpoint
                        customSubDomainName    = $a.properties.customSubDomainName
                        allowProjectManagement = [string]$a.properties.allowProjectManagement
                        publicNetworkAccess    = [string]$a.properties.publicNetworkAccess
                        disableLocalAuth       = [string]$a.properties.disableLocalAuth
                        provisioningState      = [string]$a.properties.provisioningState
                    }) | Out-Null
                }
            }
            catch {
                Write-FoundryLog -Message "Could not list accounts in $subId : $($_.Exception.Message)" -Level WARN | Out-Null
            }
        }
    }

    [object[]]$accounts
}

function ConvertTo-FoundryTagHash {
    <# ARM returns tags as a PSCustomObject; normalise to a case-insensitive hashtable. #>
    [CmdletBinding()]
    param($Tags)

    $h = New-Object 'System.Collections.Hashtable' ([StringComparer]::OrdinalIgnoreCase)
    if ($null -eq $Tags) { return $h }

    if ($Tags -is [hashtable]) {
        foreach ($k in $Tags.Keys) { $h[[string]$k] = [string]$Tags[$k] }
        return $h
    }
    foreach ($p in $Tags.PSObject.Properties) { $h[[string]$p.Name] = [string]$p.Value }
    $h
}

function Get-FoundryDeploymentList {
    <#
    .SYNOPSIS
        Every model deployment on the given accounts, flattened into one grid-ready list.
    .DESCRIPTION
        One ARM call per account. This is the expensive part of a tenant scan, so it
        reports progress and checks cancellation between accounts.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Accounts,
        $Cancellation,
        [scriptblock]$Progress,
        [string]$ApiVersion = '2024-10-01'
    )

    $rows = New-Object System.Collections.Generic.List[object]
    $total = @($Accounts).Count
    $i = 0

    foreach ($acct in $Accounts) {
        $i++
        if (Test-FoundryCancelled -Cancellation $Cancellation) {
            Write-FoundryLog -Message "Deployment scan cancelled after $i of $total account(s)." -Level WARN | Out-Null
            break
        }

        if ($Progress) { & $Progress "Reading deployments ($i of $total): $($acct.name)" }

        $acctTags = ConvertTo-FoundryTagHash -Tags $acct.tags
        $subId = [string]$acct.subscriptionId
        $rg    = [string]$acct.resourceGroup

        try {
            $deps = Invoke-FoundryRestPaged `
                -Path "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.CognitiveServices/accounts/$($acct.name)/deployments?api-version=$ApiVersion" `
                -Context $Context -Cancellation $Cancellation

            if (@($deps).Count -eq 0) {
                Write-FoundryLog -Message "Account '$($acct.name)' has no deployments." -Level DATA | Out-Null
            }

            foreach ($d in $deps) {
                $depTags = ConvertTo-FoundryTagHash -Tags $d.tags

                # Deployment tags win over account tags; ownership is usually set on the
                # account but may be overridden per deployment.
                $owner   = if ($depTags['Owner'])      { $depTags['Owner'] }      else { $acctTags['Owner'] }
                $ownerId = if ($depTags['OwnerId'])    { $depTags['OwnerId'] }    else { $acctTags['OwnerId'] }
                $cc      = if ($depTags['CostCenter']) { $depTags['CostCenter'] } else { $acctTags['CostCenter'] }

                $rows.Add([PSCustomObject]@{
                    # identity
                    DeploymentName    = [string]$d.name
                    DeploymentId      = [string]$d.id
                    AccountName       = [string]$acct.name
                    AccountId         = [string]$acct.id
                    AccountKind       = [string]$acct.kind
                    ResourceGroup     = $rg
                    SubscriptionId    = $subId
                    SubscriptionName  = [string]$acct.subscriptionName
                    Location          = [string]$acct.location

                    # model
                    ModelName         = [string]$d.properties.model.name
                    ModelFormat       = [string]$d.properties.model.format
                    ModelVersion      = [string]$d.properties.model.version
                    VersionUpgrade    = [string]$d.properties.versionUpgradeOption
                    RaiPolicy         = [string]$d.properties.raiPolicyName

                    # capacity
                    SkuName           = [string]$d.sku.name
                    Capacity          = [int]($d.sku.capacity)
                    ProvisioningState = [string]$d.properties.provisioningState

                    # ownership (tags - Azure has no owner concept for these resources)
                    Owner             = [string]$owner
                    OwnerId           = [string]$ownerId
                    CostCenter        = [string]$cc

                    # endpoints
                    Endpoint          = [string]$acct.endpoint
                    AzureAIEndpoint   = "https://$([string]$acct.name).services.ai.azure.com/models"
                    AnthropicEndpoint = $(if ([string]$d.properties.model.format -eq 'Anthropic') { "https://$([string]$acct.name).services.ai.azure.com/anthropic" } else { '' })

                    # posture
                    PublicNetwork     = [string]$acct.publicNetworkAccess
                    LocalAuthDisabled = [string]$acct.disableLocalAuth
                    ProjectMgmt       = [string]$acct.allowProjectManagement

                    # filled in later by the catalog and metrics passes
                    LifecycleStatus   = ''
                    RetiresOn         = $null
                    DaysToRetirement  = $null
                    RiskLevel         = ''
                    TokensUsed        = $null
                    UsageWindow       = ''
                    PeakTpmObserved   = $null
                    QuotaUsedPercent  = $null

                    AccountTags       = $acctTags
                    DeploymentTags    = $depTags
                }) | Out-Null
            }
        }
        catch {
            Write-FoundryLog -Message "Could not list deployments for '$($acct.name)': $($_.Exception.Message)" -Level WARN | Out-Null
        }
    }

    [object[]]$rows
}

function Get-FoundryRegion {
    <#
    .SYNOPSIS
        Regions that support Cognitive Services accounts, for the Add LLM tab.
    .DESCRIPTION
        Deliberately NOT Get-AzLocation: that cmdlet enumerates EVERY resource provider in
        the subscription and cross-references locations, which regularly takes 60s+ and
        makes the window look hung. Two narrow REST calls answer the same question in
        about a second - the subscription's locations, and the display names the
        CognitiveServices provider supports - then intersect them.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        $Cancellation
    )

    $regions = New-Object System.Collections.Generic.List[object]

    try {
        $loc = Invoke-FoundryRest -Path "/subscriptions/$SubscriptionId/locations?api-version=2022-12-01" `
                    -Method GET -Context $Context -Cancellation $Cancellation
        if (-not $loc.Success) { throw "locations returned HTTP $($loc.StatusCode)" }

        $prov = Invoke-FoundryRest -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices?api-version=2021-04-01" `
                    -Method GET -Context $Context -Cancellation $Cancellation
        if (-not $prov.Success) { throw "provider returned HTTP $($prov.StatusCode)" }

        $accountsType = $prov.Json.resourceTypes | Where-Object { $_.resourceType -eq 'accounts' } | Select-Object -First 1

        # Case- and whitespace-insensitive, so a cosmetic difference between the two APIs
        # ("West US 2" vs "West US2") cannot silently empty the list.
        $supported = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        foreach ($d in @($accountsType.locations)) {
            if ($d) { [void]$supported.Add((([string]$d) -replace '\s', '')) }
        }

        $physical = New-Object System.Collections.Generic.List[object]
        foreach ($l in @($loc.Json.value)) {
            if ($l.metadata -and $l.metadata.regionType -and $l.metadata.regionType -ne 'Physical') { continue }
            $physical.Add($l) | Out-Null
            if ($supported.Count -gt 0 -and -not $supported.Contains((([string]$l.displayName) -replace '\s', ''))) { continue }
            $regions.Add([PSCustomObject]@{
                Display  = "$($l.displayName)  ($($l.name))"
                Location = [string]$l.name
            }) | Out-Null
        }

        # Fail open: an empty intersection means the two APIs disagreed, not that Azure has
        # no regions. Showing every physical region beats showing none.
        if ($regions.Count -eq 0 -and $physical.Count -gt 0) {
            foreach ($l in $physical) {
                $regions.Add([PSCustomObject]@{
                    Display  = "$($l.displayName)  ($($l.name))"
                    Location = [string]$l.name
                }) | Out-Null
            }
        }
    }
    catch {
        Write-FoundryLog -Message "Fast region lookup failed ($($_.Exception.Message)); falling back to Get-AzLocation." -Level WARN | Out-Null
        $regions.Clear()
        Get-AzLocation -DefaultProfile $Context |
            Where-Object { $_.Providers -contains 'Microsoft.CognitiveServices' } |
            ForEach-Object {
                $regions.Add([PSCustomObject]@{
                    Display  = "$($_.DisplayName)  ($($_.Location))"
                    Location = $_.Location
                }) | Out-Null
            }
    }

    [object[]]@($regions | Sort-Object Display)
}
