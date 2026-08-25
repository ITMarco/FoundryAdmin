# Full tenant simulator - re-dot-sourced after the REST-core tests override the stub.
function global:Invoke-AzRestMethod {
    # CmdletBinding is REQUIRED: the module passes -ErrorAction, and without it the
    # binding fails and every call looks like a transport error (retry storm).
    [CmdletBinding()]
    param($Path, $Uri, $Method = 'GET', $Payload, $DefaultProfile)
    $u = if ($Uri) { $Uri } else { $Path }
    [void]$global:CallLog.Add(@{ Url = $u; Method = $Method; Body = $Payload })
    if ($env:FA_TRACE) { Add-Content $env:FA_TRACE ("CALL {0} {1} {2}" -f $global:CallLog.Count, $Method, $u) }

    # ---- subscriptions ------------------------------------------------------------
    if ($u -match '^/subscriptions\?') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ subscriptionId = 'sub-aaa'; displayName = 'ICT Production'; state = 'Enabled'; tenantId = 'tenant-1' },
            @{ subscriptionId = 'sub-bbb'; displayName = 'ICT Test';       state = 'Enabled'; tenantId = 'tenant-1' },
            @{ subscriptionId = 'sub-ccc'; displayName = 'Old Disabled';   state = 'Disabled'; tenantId = 'tenant-1' }
        )} | ConvertTo-Json -Depth 10) }
    }

    # ---- account (project management flag) --------------------------------------------
    if ($u -match '/providers/Microsoft\.CognitiveServices/accounts/[^/?]+\?api-version') {
        $acctName = ([regex]::Match($u, '/accounts/([^/?]+)')).Groups[1].Value
        if (-not $global:ProjectMgmt) { $global:ProjectMgmt = @{} }
        if (-not $global:ProjectMgmt.ContainsKey($acctName)) { $global:ProjectMgmt[$acctName] = $false }

        if ($Method -eq 'PATCH') {
            if ($global:PatchFails) { return [PSCustomObject]@{ StatusCode = 403; Headers = @(); Content = '{"error":{"code":"AuthorizationFailed"}}' } }
            # Azure accepts the PATCH before the property flips. Model that: the flag only
            # becomes true after $global:ProjectMgmtDelay further reads.
            $global:ProjectMgmtPending = [int]$global:ProjectMgmtDelay
            if ($global:ProjectMgmtPending -le 0) { $global:ProjectMgmt[$acctName] = $true }
            return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = '{}' }
        }

        if ($global:ProjectMgmtPending -gt 0) {
            $global:ProjectMgmtPending--
            if ($global:ProjectMgmtPending -le 0) { $global:ProjectMgmt[$acctName] = $true }
        }
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{
            id = "/subscriptions/sub-aaa/resourceGroups/rg/providers/Microsoft.CognitiveServices/accounts/$acctName"
            kind = 'AIServices'
            properties = @{ allowProjectManagement = $global:ProjectMgmt[$acctName] }
        } | ConvertTo-Json -Depth 5) }
    }

    # ---- account keys ---------------------------------------------------------------
    # Deliberately answers ONLY for the fully-qualified resource id. A call that relies
    # on the context's subscription would not reach here at all, which is the point.
    if ($u -match '/listKeys\?') {
        if ($u -notmatch '^/subscriptions/[^/]+/') { throw "listKeys called without a subscription in the path: $u" }
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{
            key1 = 'PRIMARY-KEY-AAAA'; key2 = 'SECONDARY-KEY-BBBB' } | ConvertTo-Json) }
    }
    if ($u -match '/regenerateKey\?') {
        if ($u -notmatch '^/subscriptions/[^/]+/') { throw "regenerateKey called without a subscription in the path: $u" }
        $which = if ($Payload -match 'Key2') { 'Key2' } else { 'Key1' }
        $k1 = if ($which -eq 'Key1') { 'ROTATED-KEY-1111' } else { 'PRIMARY-KEY-AAAA' }
        $k2 = if ($which -eq 'Key2') { 'ROTATED-KEY-2222' } else { 'SECONDARY-KEY-BBBB' }
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ key1 = $k1; key2 = $k2 } | ConvertTo-Json) }
    }

    # ---- resource graph -------------------------------------------------------------
    if ($u -match 'Microsoft.ResourceGraph/resources') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ data = @(
            @{ id = '/subscriptions/sub-aaa/resourceGroups/rg-prod/providers/Microsoft.CognitiveServices/accounts/foundry-prod'
               name = 'foundry-prod'; kind = 'AIServices'; location = 'westeurope'
               resourceGroup = 'rg-prod'; subscriptionId = 'sub-aaa'
               tags = @{ CostCenter = 'CC-1000'; Owner = 'Jan Jansen'; OwnerId = 'jan@contoso.nl' }
               skuName = 'S0'; endpoint = 'https://foundry-prod.cognitiveservices.azure.com/'
               publicNetworkAccess = 'Enabled'; disableLocalAuth = 'false'; allowProjectManagement = 'true' },
            @{ id = '/subscriptions/sub-bbb/resourceGroups/rg-test/providers/Microsoft.CognitiveServices/accounts/foundry-test'
               name = 'foundry-test'; kind = 'AIServices'; location = 'swedencentral'
               resourceGroup = 'rg-test'; subscriptionId = 'sub-bbb'
               tags = @{}
               skuName = 'S0'; endpoint = 'https://foundry-test.cognitiveservices.azure.com/'
               publicNetworkAccess = 'Enabled'; disableLocalAuth = 'false'; allowProjectManagement = 'false' }
        )} | ConvertTo-Json -Depth 10) }
    }

    # ---- deployments ----------------------------------------------------------------
    if ($u -match '/accounts/foundry-prod/deployments\?') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ id = '/subscriptions/sub-aaa/resourceGroups/rg-prod/providers/Microsoft.CognitiveServices/accounts/foundry-prod/deployments/gpt-4o-mini'
               name = 'gpt-4o-mini'
               sku = @{ name = 'GlobalStandard'; capacity = 100 }
               properties = @{ model = @{ name = 'gpt-4o-mini'; format = 'OpenAI'; version = '2024-07-18' }
                               provisioningState = 'Succeeded'; raiPolicyName = 'Microsoft.DefaultV2' } },
            @{ id = '/subscriptions/sub-aaa/resourceGroups/rg-prod/providers/Microsoft.CognitiveServices/accounts/foundry-prod/deployments/legacy-model'
               name = 'legacy-model'
               sku = @{ name = 'Standard'; capacity = 10 }
               tags = @{ Owner = 'Team Alpha' }
               properties = @{ model = @{ name = 'gpt-35-turbo'; format = 'OpenAI'; version = '0301' }
                               provisioningState = 'Succeeded' } },
            @{ id = '/subscriptions/sub-aaa/resourceGroups/rg-prod/providers/Microsoft.CognitiveServices/accounts/foundry-prod/deployments/claude-opus-5'
               name = 'claude-opus-5'
               sku = @{ name = 'GlobalStandard'; capacity = 25 }
               properties = @{ model = @{ name = 'claude-opus-5'; format = 'Anthropic'; version = '1' }
                               provisioningState = 'Succeeded' } }
        )} | ConvertTo-Json -Depth 12) }
    }
    if ($u -match '/accounts/foundry-test/deployments\?') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ id = '/subscriptions/sub-bbb/resourceGroups/rg-test/providers/Microsoft.CognitiveServices/accounts/foundry-test/deployments/experiment'
               name = 'experiment'
               sku = @{ name = 'Standard'; capacity = 5 }
               properties = @{ model = @{ name = 'gpt-4o-mini'; format = 'OpenAI'; version = '2024-07-18' }
                               provisioningState = 'Succeeded' } }
        )} | ConvertTo-Json -Depth 12) }
    }

    # ---- model catalog ---------------------------------------------------------------
    if ($u -match '/locations/([^/]+)/models') {
        $region = $matches[1]

        # Optional extra pages, so paging, progress reporting and cancellation can be
        # exercised. $global:CatalogPages = 3 makes the first two answers carry a
        # nextLink; real regions genuinely page.
        if ($global:CatalogPages -gt 1) {
            $pageNo = 1
            if ($u -match '[?&]fakepage=(\d+)') { $pageNo = [int]$matches[1] }
            if ($pageNo -lt $global:CatalogPages) {
                $next = "https://management.azure.com/subscriptions/sub-aaa/providers/Microsoft.CognitiveServices/locations/$region/models?api-version=2024-10-01&fakepage=$($pageNo + 1)"
                return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{
                    value = @(); nextLink = $next } | ConvertTo-Json -Depth 5) }
            }
        }

        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-4o-mini'; version = '2024-07-18'
                 lifecycleStatus = 'GenerallyAvailable'; isDefaultVersion = $true
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'GlobalStandard'; capacity = @{ minimum = 1; maximum = 5000; step = 1; default = 10 } }) } },
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-4o-mini'; version = '2025-01-31'
                 lifecycleStatus = 'GenerallyAvailable'; isDefaultVersion = $false
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'GlobalStandard'; capacity = @{ minimum = 1; maximum = 5000; step = 1; default = 10 } }) } },
            # Retires in 14 days -> Warning, inside the 30-day window but outside the
            # 7-day critical band.
            #
            # RELATIVE to today, deliberately. This was a hardcoded '2026-08-31' and the
            # suite went red on its own the day that date came within seven days: the
            # fixture had quietly changed meaning while the code was still correct. A
            # date-based fixture has to be expressed as an offset, or it rots.
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-35-turbo'; version = '0301'
                 lifecycleStatus = 'Deprecating'
                 deprecation = @{ inference = ([DateTime]::UtcNow.AddDays(14).ToString('yyyy-MM-ddTHH:mm:ssZ')) }
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'Standard'; capacity = @{ minimum = 1; maximum = 100; step = 1; default = 1 } }) } },
            @{ kind = 'AIServices'; model = @{ format = 'Anthropic'; name = 'claude-opus-5'; version = '1'
                 lifecycleStatus = 'GenerallyAvailable'
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'GlobalStandard'; capacity = @{ minimum = 1; maximum = 1000; step = 1; default = 25 } }) } },
            # never deployable - fine-tune only
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'ada'; version = '1'
                 lifecycleStatus = 'Deprecated'
                 capabilities = @{ inference = 'false' }
                 skus = @(@{ name = 'Standard'; capacity = @{ minimum = 1; maximum = 1; step = 1; default = 1 } }) } }
        )} | ConvertTo-Json -Depth 12) }
    }

    # ---- metrics ----------------------------------------------------------------------
    if ($u -match 'Microsoft.Insights/metrics') {
        if ($global:FailMetrics) {
            return [PSCustomObject]@{ StatusCode = 403; Headers = @(); Content = '{"error":"Forbidden"}' }
        }
        if ($global:ThrottleOnce) {
            $global:ThrottleOnce = $false
            return [PSCustomObject]@{ StatusCode = 429; Headers = @(); Content = '{"error":"throttled"}' }
        }
        $mk = {
            param($name, $dep, $vals)
            @{ name = @{ value = $name }
               timeseries = @(@{ metadatavalues = @(@{ name = @{ value = 'ModelDeploymentName' }; value = $dep })
                                 data = @($vals | ForEach-Object { @{ total = $_ } }) }) }
        }
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            (& $mk 'ProcessedPromptTokens' 'gpt-4o-mini' @(120000, 480000, 90000)),
            (& $mk 'GeneratedTokens'       'gpt-4o-mini' @(30000, 95000, 20000)),
            (& $mk 'ProcessedPromptTokens' 'legacy-model' @(500, 300)),
            (& $mk 'GeneratedTokens'       'legacy-model' @(100, 80))
        )} | ConvertTo-Json -Depth 12) }
    }

    if ($u -match 'diagnosticSettings') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = '{"value":[]}' }
    }

    [PSCustomObject]@{ StatusCode = 404; Headers = @(); Content = '{}' }
}

