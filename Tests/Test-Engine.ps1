<#
    Headless test harness for the FoundryAdmin engine.

    Stubs Invoke-AzRestMethod and the Az cmdlets so the whole inventory -> risk -> usage
    -> alert -> export pipeline can be exercised without Azure, without a GUI, and
    without Windows. Everything except the WinForms layer is covered here.
#>

$ErrorActionPreference = 'Stop'
$script:Pass = 0
$script:Fail = 0

function Test-That {
    param([string]$Name, [scriptblock]$Assert)
    try {
        $ok = & $Assert
        if ($ok) { $script:Pass++; Write-Host ("  PASS  {0}" -f $Name) -ForegroundColor Green }
        else     { $script:Fail++; Write-Host ("  FAIL  {0}" -f $Name) -ForegroundColor Red }
    }
    catch {
        $script:Fail++
        Write-Host ("  FAIL  {0}  -> {1}" -f $Name, $_.Exception.Message) -ForegroundColor Red
    }
}

function Write-Section { param([string]$T) Write-Host "`n$T" -ForegroundColor Cyan }

# =====================================================================================
#  Simulated tenant
# =====================================================================================

$now = Get-Date '2026-08-17T12:00:00'   # fixed-clock: intentional - a pinned instant, not data that ages

$global:FakeContext = [PSCustomObject]@{
    Subscription = [PSCustomObject]@{ Id = 'sub-aaa'; Name = 'ICT Production' }
    Account      = [PSCustomObject]@{ Id = 'admin@contoso.nl' }
    Tenant       = [PSCustomObject]@{ Id = 'tenant-1' }
}

$global:CallLog = [System.Collections.ArrayList]::new()
$global:ThrottleOnce = $false
$global:FailMetrics = $false

function global:Get-AzContext { $global:FakeContext }

function global:Invoke-AzRestMethod {
    # CmdletBinding is REQUIRED: the module passes -ErrorAction, and without it the
    # binding fails and every call looks like a transport error (retry storm).
    [CmdletBinding()]
    param($Path, $Uri, $Method = 'GET', $Payload, $DefaultProfile)
    $u = if ($Uri) { $Uri } else { $Path }
    [void]$global:CallLog.Add(@{ Url = $u; Method = $Method; Body = $Payload })

    # ---- subscriptions ------------------------------------------------------------
    if ($u -match '^/subscriptions\?') {
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ subscriptionId = 'sub-aaa'; displayName = 'ICT Production'; state = 'Enabled'; tenantId = 'tenant-1' },
            @{ subscriptionId = 'sub-bbb'; displayName = 'ICT Test';       state = 'Enabled'; tenantId = 'tenant-1' },
            @{ subscriptionId = 'sub-ccc'; displayName = 'Old Disabled';   state = 'Disabled'; tenantId = 'tenant-1' }
        )} | ConvertTo-Json -Depth 10) }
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
        return [PSCustomObject]@{ StatusCode = 200; Headers = @(); Content = (@{ value = @(
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-4o-mini'; version = '2024-07-18'
                 lifecycleStatus = 'GenerallyAvailable'; isDefaultVersion = $true
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'GlobalStandard'; capacity = @{ minimum = 1; maximum = 5000; step = 1; default = 10 } }) } },
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-4o-mini'; version = '2025-01-31'
                 lifecycleStatus = 'GenerallyAvailable'; isDefaultVersion = $false
                 capabilities = @{ inference = 'true' }
                 skus = @(@{ name = 'GlobalStandard'; capacity = @{ minimum = 1; maximum = 5000; step = 1; default = 10 } }) } },
            # Retires in 14 days -> Warning. Relative to today on purpose: as a fixed
            # date this silently became "retires in 7 days" and failed the suite.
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

function global:Start-Sleep { [CmdletBinding()] param($Seconds, $Milliseconds) }   # no real waiting in tests

# =====================================================================================
# Import the psm1 directly: the manifest's RequiredModules would demand a real Az install.
Import-Module (Join-Path $PSScriptRoot '..' 'FoundryAdmin.psm1') -Force

Write-Section 'REST core - retry and cancellation'

Test-That 'Non-retryable 400 fails immediately (1 call)' {
    $global:CallLog.Clear()
    function global:Invoke-AzRestMethod { [CmdletBinding()] param($Path,$Uri,$Method,$Payload,$DefaultProfile)
        [void]$global:CallLog.Add(@{}); [PSCustomObject]@{ StatusCode=400; Headers=@(); Content='{"error":"bad"}' } }
    $r = Invoke-FoundryRest -Path '/x' -MaxAttempts 5
    (-not $r.Success) -and ($global:CallLog.Count -eq 1) -and ($r.Error -match 'not retryable')
}

Test-That '429 is retried up to MaxAttempts' {
    $global:CallLog.Clear()
    function global:Invoke-AzRestMethod { [CmdletBinding()] param($Path,$Uri,$Method,$Payload,$DefaultProfile)
        [void]$global:CallLog.Add(@{}); [PSCustomObject]@{ StatusCode=429; Headers=@(); Content='{}' } }
    $r = Invoke-FoundryRest -Path '/x' -MaxAttempts 3 -BaseDelayMs 1
    (-not $r.Success) -and ($global:CallLog.Count -eq 3)
}

Test-That 'Cancellation stops before any call is made' {
    $global:CallLog.Clear()
    $c = New-FoundryCancellation
    Stop-FoundryOperation -Cancellation $c
    $r = Invoke-FoundryRest -Path '/x' -Cancellation $c
    $r.Cancelled -and ($global:CallLog.Count -eq 0)
}

Test-That '5xx then success returns success' {
    $script:n = 0
    function global:Invoke-AzRestMethod { [CmdletBinding()] param($Path,$Uri,$Method,$Payload,$DefaultProfile)
        $script:n++
        if ($script:n -lt 3) { return [PSCustomObject]@{ StatusCode=503; Headers=@(); Content='{}' } }
        [PSCustomObject]@{ StatusCode=200; Headers=@(); Content='{"ok":true}' } }
    $r = Invoke-FoundryRest -Path '/x' -MaxAttempts 5 -BaseDelayMs 1
    $r.Success -and $r.Json.ok -and ($script:n -eq 3)
}

# restore the full simulator
. $PSCommandPath.Replace('Test-Engine.ps1', 'Stub-Tenant.ps1')

Write-Section 'Inventory'

$inv = Get-FoundryInventory -Context $global:FakeContext -IncludeRisk

Test-That 'Finds 4 deployments across 2 subscriptions' { @($inv).Count -eq 4 }
Test-That 'Disabled subscription is skipped' { -not (@($inv).SubscriptionId -contains 'sub-ccc') }
Test-That 'Subscription NAME is resolved, not just the id' { (@($inv) | Where-Object SubscriptionId -eq 'sub-aaa')[0].SubscriptionName -eq 'ICT Production' }
Test-That 'Account tags provide owner' { (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0].Owner -eq 'Jan Jansen' }
Test-That 'Deployment tag OVERRIDES account tag' { (@($inv) | Where-Object DeploymentName -eq 'legacy-model')[0].Owner -eq 'Team Alpha' }
Test-That 'Cost centre inherited from account' { (@($inv) | Where-Object DeploymentName -eq 'legacy-model')[0].CostCenter -eq 'CC-1000' }
Test-That 'Untagged account yields empty owner' { [string]::IsNullOrEmpty((@($inv) | Where-Object DeploymentName -eq 'experiment')[0].Owner) }
Test-That 'Anthropic endpoint only on Anthropic rows' {
    $c = (@($inv) | Where-Object DeploymentName -eq 'claude-opus-5')[0]
    $g = (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    ($c.AnthropicEndpoint -match '/anthropic') -and ([string]::IsNullOrEmpty($g.AnthropicEndpoint))
}

Write-Section 'Retirement risk'

Test-That 'Model retiring in 14 days is flagged Warning' {
    $r = (@($inv) | Where-Object DeploymentName -eq 'legacy-model')[0]
    $r.RiskLevel -eq 'Warning' -and $r.DaysToRetirement -le 30 -and $r.DaysToRetirement -gt 7
}
Test-That 'Healthy model is OK' { (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0].RiskLevel -eq 'OK' }
Test-That 'Retirement date is captured' { $null -ne (@($inv) | Where-Object DeploymentName -eq 'legacy-model')[0].RetiresOn }

Write-Section 'Newer version detection (no auto-update)'

$catalog = Get-FoundryModelIndex -Context $global:FakeContext -Inventory $inv
Test-That 'A newer gpt-4o-mini version is offered' {
    $row = (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $newer = Get-FoundryNewerVersion -Row $row -Catalog $catalog
    (@($newer).Count -ge 1) -and (@($newer)[0].Version -eq '2025-01-31')
}
Test-That 'No newer version for an up-to-date model' {
    # Assign first, the way callers actually use it: a comma-wrapped return counts
    # differently when wrapped inline in @(...) than when assigned to a variable.
    $row = (@($inv) | Where-Object DeploymentName -eq 'claude-opus-5')[0]
    $newer = Get-FoundryNewerVersion -Row $row -Catalog $catalog
    @($newer).Count -eq 0
}

Write-Section 'Token usage'

$invU = Get-FoundryInventory -Context $global:FakeContext -IncludeRisk -IncludeUsage -UsageHours 24

Test-That 'Consumption is summed across prompt + completion' {
    $r = (@($invU) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $r.TokensUsed -eq (120000+480000+90000+30000+95000+20000)
}
Test-That 'Peak TPM derived from the busiest bucket' {
    $r = (@($invU) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $r.PeakTpmObserved -gt 0
}
Test-That 'Quota percentage computed against capacity' {
    $r = (@($invU) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $null -ne $r.QuotaUsedPercent
}
Test-That 'Deployment with no metrics gets null usage, not zero' {
    $r = (@($invU) | Where-Object DeploymentName -eq 'claude-opus-5')[0]
    $null -eq $r.TokensUsed
}

Test-That 'Missing Monitor rights degrades gracefully (inventory still returned)' {
    $global:FailMetrics = $true
    $x = Get-FoundryInventory -Context $global:FakeContext -IncludeUsage
    $global:FailMetrics = $false
    @($x).Count -eq 4
}

Write-Section 'Alerts'

$alerts = Get-FoundryAlert -Inventory $invU -WarnDays 30 -IncludeInfo

Test-That 'Retirement alert raised for the retiring model' {
    @($alerts | Where-Object { $_.Category -eq 'Retirement' -and $_.DeploymentName -eq 'legacy-model' }).Count -eq 1
}
Test-That 'Unowned deployment raises a governance alert' {
    @($alerts | Where-Object { $_.Category -eq 'Governance' -and $_.DeploymentName -eq 'experiment' }).Count -ge 1
}
Test-That 'Info alerts excluded by default' {
    @(Get-FoundryAlert -Inventory $invU | Where-Object Severity -eq 'Info').Count -eq 0
}
Test-That 'Critical sorts before Warning' {
    $a = Get-FoundryAlert -Inventory $invU -WarnDays 3650 -CriticalDays 3600 -IncludeInfo
    $sev = @($a).Severity
    if ($sev.Count -lt 2) { return $true }
    $firstWarn = [array]::IndexOf($sev, 'Warning')
    $lastCrit  = [array]::LastIndexOf($sev, 'Critical')
    ($lastCrit -lt 0) -or ($firstWarn -lt 0) -or ($lastCrit -lt $firstWarn)
}

Write-Section 'Export'

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('fa-' + [Guid]::NewGuid().ToString('N'))
$csv = Join-Path $tmp 'inv.csv'
Export-FoundryInventory -Inventory $invU -Path $csv | Out-Null

Test-That 'CSV written with a row per deployment' {
    (Test-Path $csv) -and (@(Import-Csv $csv).Count -eq 4)
}
Test-That 'CSV has stable, expected columns' {
    $cols = (Import-Csv $csv | Select-Object -First 1).PSObject.Properties.Name
    ($cols -contains 'DeploymentName') -and ($cols -contains 'Owner') -and
    ($cols -contains 'CapacityTPMk') -and ($cols -contains 'RiskLevel') -and ($cols -contains 'TokensUsed')
}
Test-That 'Nested tag hashtables are flattened away' {
    $cols = (Import-Csv $csv | Select-Object -First 1).PSObject.Properties.Name
    (-not ($cols -contains 'AccountTags')) -and (-not ($cols -contains 'DeploymentTags'))
}

$alertCsv = Join-Path $tmp 'alerts.csv'
$res = Export-FoundryAlert -Alerts $alerts -Path $alertCsv
Test-That 'Alert CSV written with counts returned' { (Test-Path $alertCsv) -and ($res.Total -eq @($alerts).Count) }
Test-That 'Empty alert set still writes a header-only file' {
    $p = Join-Path $tmp 'empty.csv'
    Export-FoundryAlert -Alerts @() -Path $p | Out-Null
    (Test-Path $p)
}

Write-Section 'Health report'

$report = Get-FoundryHealthReport -Context $global:FakeContext -OutputPath $tmp -AsHtml -WarnDays 30
Test-That 'Report counts deployments' { $report.Deployments -eq 4 }
Test-That 'Report counts retiring models' { $report.Retiring -ge 1 }
Test-That 'Report counts unowned deployments' { $report.Unowned -ge 1 }
Test-That 'HTML written and self-contained (no external refs)' {
    $html = Get-Content $report.HtmlPath -Raw
    (Test-Path $report.HtmlPath) -and ($html -notmatch '<script src=|<link .*href="http')
}
Test-That 'HTML escapes angle brackets from data' {
    $inj = @([PSCustomObject]@{ Severity='Warning'; Category='X'; DeploymentName='<img src=x>'; AccountName='a'
                                SubscriptionId=''; ResourceGroup=''; Owner=''; CostCenter=''
                                Message='<b>bold</b>'; Action=''; Detail='' })
    $p = Join-Path $tmp 'inj.html'
    ConvertTo-FoundryHtmlReport -Report ([PSCustomObject]@{ GeneratedAt=(Get-Date); Deployments=1; Critical=0
        Warning=1; Retiring=0; Unowned=0; Alerts=$inj }) -Path $p
    $h = Get-Content $p -Raw
    ($h -match '&lt;img src=x&gt;') -and ($h -notmatch '<img src=x>')
}

Write-Section 'Read-only brake and audit'

Test-That 'Read-only mode blocks a capacity change' {
    Set-FoundryReadOnly -Enabled $true
    $row = (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $before = $row.Capacity
    Set-FoundryDeploymentCapacity -Context $global:FakeContext -Row $row -Capacity 999 -Confirm:$false | Out-Null
    Set-FoundryReadOnly -Enabled $false
    $row.Capacity -eq $before
}

Test-That 'Delete refuses when the typed name does not match' {
    $row = (@($inv) | Where-Object DeploymentName -eq 'gpt-4o-mini')[0]
    $threw = $false
    try { Remove-FoundryDeployment -Context $global:FakeContext -Row $row -Confirmation 'wrong-name' -Confirm:$false }
    catch { $threw = $true }
    $threw
}

Test-That 'Settings refuse to persist secrets' {
    $p = Save-FoundrySettings -Settings @{ CostCenter='CC-1'; ApiKey='super-secret'; ClientSecret='nope' }
    $saved = Get-Content $p -Raw
    ($saved -notmatch 'super-secret') -and ($saved -notmatch 'nope') -and ($saved -match 'CC-1')
}

Test-That 'Audit log records changes with a Result column' {
    Write-FoundryAudit -Action 'TestAction' -Target 'thing' -Detail 'x,y"z' -Result 'Success'
    $ap = (Get-FoundryLogPath).AuditFile
    if (-not $ap) { return $true }
    $rows = Import-Csv $ap
    @($rows | Where-Object Action -eq 'TestAction').Count -ge 1
}

Test-That 'Log buffer captured entries from the very first call' {
    @(Get-FoundryLogBuffer).Count -gt 0
}

Write-Section 'Keys are addressed by resource id, not by the context subscription'

# The whole point: the fake context sits on sub-aaa, and these rows live in sub-bbb.
# Anything that resolved the subscription from the context would fail here, which is
# exactly how "the resource group cannot be found" reached a user.
$foreign = @($inv | Where-Object { $_.SubscriptionId -ne $global:FakeContext.Subscription.Id })

Test-That 'The tenant really does span more than one subscription' {
    @($inv | Select-Object -ExpandProperty SubscriptionId -Unique).Count -gt 1
}

Test-That 'Reading a key works on a row outside the context subscription' {
    if (-not $foreign) { return $true }
    $k = Get-FoundryAccountKey -Context $global:FakeContext -Row $foreign[0]
    $k.Key1 -eq 'PRIMARY-KEY-AAAA' -and $k.Key2 -eq 'SECONDARY-KEY-BBBB'
}

Test-That 'listKeys is called on the full resource id' {
    if (-not $foreign) { return $true }
    $global:CallLog.Clear()
    Get-FoundryAccountKey -Context $global:FakeContext -Row $foreign[0] | Out-Null
    $call = @($global:CallLog | Where-Object { $_.Url -match 'listKeys' })[0]
    ($call.Method -eq 'POST') -and ($call.Url -like "$($foreign[0].AccountId)/listKeys*")
}

Test-That 'Rotating Key1 works on a foreign-subscription row and returns both keys' {
    if (-not $foreign) { return $true }
    $r = New-FoundryApiKey -Context $global:FakeContext -Row $foreign[0] -KeyName 'Key1' -Confirm:$false
    ($r.Rotated -eq 'Key1') -and ($r.Key1 -eq 'ROTATED-KEY-1111') -and ($r.Key2 -eq 'SECONDARY-KEY-BBBB')
}

Test-That 'Rotating Key2 leaves Key1 alone' {
    if (-not $foreign) { return $true }
    $r = New-FoundryApiKey -Context $global:FakeContext -Row $foreign[0] -KeyName 'Key2' -Confirm:$false
    ($r.Key2 -eq 'ROTATED-KEY-2222') -and ($r.Key1 -eq 'PRIMARY-KEY-AAAA')
}

Test-That 'Rotation sends the key name in the request body' {
    if (-not $foreign) { return $true }
    $global:CallLog.Clear()
    New-FoundryApiKey -Context $global:FakeContext -Row $foreign[0] -KeyName 'Key2' -Confirm:$false | Out-Null
    $call = @($global:CallLog | Where-Object { $_.Url -match 'regenerateKey' })[0]
    ($call.Method -eq 'POST') -and ($call.Body -match 'Key2')
}

Test-That 'Read-only mode blocks key rotation' {
    if (-not $foreign) { return $true }
    Set-FoundryReadOnly -Enabled $true
    $r = New-FoundryApiKey -Context $global:FakeContext -Row $foreign[0] -KeyName 'Key1' -Confirm:$false
    Set-FoundryReadOnly -Enabled $false
    $null -eq $r
}

Test-That 'A key read never writes the key value to the log' {
    if (-not $foreign) { return $true }
    Get-FoundryAccountKey -Context $global:FakeContext -Row $foreign[0] | Out-Null
    $text = (Get-FoundryLogBuffer | ForEach-Object { $_.Message }) -join "`n"
    ($text -notmatch 'PRIMARY-KEY-AAAA') -and ($text -notmatch 'SECONDARY-KEY-BBBB')
}

Test-That 'A mismatched subscription triggers exactly one context switch' {
    # Set-AzContext is not installed here, so stub it. This covers the decision logic and
    # the verification - the part that is easy to get wrong - without needing Azure.
    $global:SetContextCalls = New-Object System.Collections.ArrayList
    function global:Set-AzContext {
        [CmdletBinding()] param($SubscriptionId, $DefaultProfile)
        [void]$global:SetContextCalls.Add($SubscriptionId)
        [PSCustomObject]@{ Subscription = [PSCustomObject]@{ Id = $SubscriptionId }
                           Account = $global:FakeContext.Account; Tenant = $global:FakeContext.Tenant }
    }
    $c = Get-FoundrySubscriptionContext -Context $global:FakeContext -SubscriptionId 'sub-bbb'
    Remove-Item function:global:Set-AzContext -ErrorAction SilentlyContinue
    ($global:SetContextCalls.Count -eq 1) -and ($global:SetContextCalls[0] -eq 'sub-bbb') -and
    ($c.Subscription.Id -eq 'sub-bbb')
}

Test-That 'A context switch that silently lands elsewhere is caught' {
    # Set-AzContext returning a different subscription than asked for must not be
    # accepted: that is how resources end up in the wrong place.
    function global:Set-AzContext {
        [CmdletBinding()] param($SubscriptionId, $DefaultProfile)
        [PSCustomObject]@{ Subscription = [PSCustomObject]@{ Id = 'sub-somewhere-else' } }
    }
    $threw = $false
    try { Get-FoundrySubscriptionContext -Context $global:FakeContext -SubscriptionId 'sub-bbb' }
    catch { $threw = $true; $msg = "$_" }
    Remove-Item function:global:Set-AzContext -ErrorAction SilentlyContinue
    $threw -and ($msg -match 'sub-somewhere-else')
}

Test-That 'No access to the target subscription fails with a readable reason' {
    function global:Set-AzContext {
        [CmdletBinding()] param($SubscriptionId, $DefaultProfile)
        throw 'Please provide a valid tenant or a valid subscription.'
    }
    $threw = $false
    try { Get-FoundrySubscriptionContext -Context $global:FakeContext -SubscriptionId 'sub-nope' }
    catch { $threw = $true; $msg = "$_" }
    Remove-Item function:global:Set-AzContext -ErrorAction SilentlyContinue
    $threw -and ($msg -match 'may not have access')
}

Test-That 'A context already on the right subscription is returned unchanged' {
    $same = Get-FoundrySubscriptionContext -Context $global:FakeContext `
                -SubscriptionId $global:FakeContext.Subscription.Id
    [object]::ReferenceEquals($same, $global:FakeContext)
}

Write-Section 'Enabling project management'

$acctRow = @($inv)[0]

Test-That 'A non-AIServices account is refused with a reason, not a PATCH' {
    $global:CallLog.Clear()
    $threw = $false
    try {
        Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId `
            -AccountKind 'OpenAI' -Confirm:$false
    }
    catch { $threw = $true; $msg = "$_" }
    $threw -and ($msg -match 'AIServices') -and
    (@($global:CallLog | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 0)
}

Test-That 'An account that already has it on is left alone' {
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 0; $global:ProjectMgmtPending = 0
    $name = ($acctRow.AccountId -split '/')[-1]
    $global:ProjectMgmt[$name] = $true
    $global:CallLog.Clear()
    $r = Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId -Confirm:$false
    $r -and (@($global:CallLog | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 0)
}

Test-That 'It patches and confirms when the flag is off' {
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 0; $global:ProjectMgmtPending = 0
    $global:CallLog.Clear()
    $r = Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId -Confirm:$false
    $r -and (@($global:CallLog | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 1)
}

Test-That 'It keeps polling until Azure actually reports it true' {
    # The PATCH succeeds but the property lags by two reads - reporting success on the
    # PATCH alone is exactly how this surfaced later as a confusing project error.
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 2; $global:ProjectMgmtPending = 0
    $r = Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId `
            -TimeoutSeconds 60 -Confirm:$false
    $global:ProjectMgmtDelay = 0
    $r -eq $true
}

Test-That 'A rejected PATCH throws with the status code' {
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 0; $global:ProjectMgmtPending = 0
    $global:PatchFails = $true
    $threw = $false
    try { Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId -Confirm:$false }
    catch { $threw = $true; $msg = "$_" }
    $global:PatchFails = $false
    $threw -and ($msg -match '403')
}

Test-That 'Read-only mode refuses to enable projects' {
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 0; $global:ProjectMgmtPending = 0
    Set-FoundryReadOnly -Enabled $true
    $global:CallLog.Clear()
    $r = Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId -Confirm:$false
    Set-FoundryReadOnly -Enabled $false
    (-not $r) -and (@($global:CallLog | Where-Object { $_.Method -eq 'PATCH' }).Count -eq 0)
}

Test-That 'Enabling projects is recorded in the audit log' {
    $global:ProjectMgmt = @{}; $global:ProjectMgmtDelay = 0; $global:ProjectMgmtPending = 0
    Enable-FoundryProjectManagement -Context $global:FakeContext -AccountId $acctRow.AccountId -Confirm:$false | Out-Null
    $ap = (Get-FoundryLogPath).AuditFile
    if (-not $ap) { return $true }
    @(Import-Csv $ap | Where-Object Action -eq 'EnableProjectManagement').Count -ge 1
}

Test-That 'The inventory carries the flag and the account kind' {
    ($acctRow.PSObject.Properties.Name -contains 'ProjectMgmt') -and
    ($acctRow.PSObject.Properties.Name -contains 'AccountKind')
}

Write-Section 'Model catalog paging and progress'

Test-That 'The catalog reports progress once per page' {
    # Freezing the UI for a paged catalog is what "it locks up loading the models" was.
    # The load runs in the background now, but it still needs to say it is alive.
    $global:CatalogPages = 3
    Clear-FoundryCatalogCache
    $pages = New-Object System.Collections.ArrayList
    Get-FoundryDeployableModel -Context $global:FakeContext -SubscriptionId 'sub-aaa' -Location 'westeurope' `
        -Progress { param($Page, $SoFar) [void]$pages.Add($Page) } | Out-Null
    $global:CatalogPages = 1
    Clear-FoundryCatalogCache
    $pages.Count -eq 3
}

Test-That 'A cancelled catalog load stops paging instead of running to the end' {
    $global:CatalogPages = 20
    Clear-FoundryCatalogCache
    $cancel = New-FoundryCancellation
    $seen = 0
    Get-FoundryDeployableModel -Context $global:FakeContext -SubscriptionId 'sub-aaa' -Location 'westeurope' `
        -Cancellation $cancel `
        -Progress { param($Page, $SoFar) $script:seen = $Page; if ($Page -ge 3) { Stop-FoundryOperation -Cancellation $cancel } } | Out-Null
    $global:CatalogPages = 1
    Clear-FoundryCatalogCache
    $script:seen -lt 20
}

Test-That 'A second load of the same region is served from cache' {
    Clear-FoundryCatalogCache
    Get-FoundryDeployableModel -Context $global:FakeContext -SubscriptionId 'sub-aaa' -Location 'westeurope' | Out-Null
    $global:CallLog.Clear()
    Get-FoundryDeployableModel -Context $global:FakeContext -SubscriptionId 'sub-aaa' -Location 'westeurope' | Out-Null
    @($global:CallLog | Where-Object { $_.Url -match '/models' }).Count -eq 0
}

Write-Section 'Settings merge rather than overwrite'

Test-That 'Saving one value keeps the others' {
    # A partial save used to wipe the file. Nothing errored; a saved default simply
    # vanished, which is close to impossible to notice.
    Save-FoundrySettings -Settings @{ Location = 'westeurope'; CostCenter = 'CC-1000' } | Out-Null
    Save-FoundrySettings -Settings @{ TenantId = 'tenant-1' } | Out-Null
    $s = Get-FoundrySettings
    ($s['Location'] -eq 'westeurope') -and ($s['CostCenter'] -eq 'CC-1000') -and ($s['TenantId'] -eq 'tenant-1')
}

Test-That 'A later value wins over an earlier one' {
    Save-FoundrySettings -Settings @{ Location = 'swedencentral' } | Out-Null
    (Get-FoundrySettings)['Location'] -eq 'swedencentral'
}

Test-That '-Replace really does replace' {
    Save-FoundrySettings -Settings @{ OnlyThis = 'yes' } -Replace | Out-Null
    $s = Get-FoundrySettings
    ($s['OnlyThis'] -eq 'yes') -and (-not $s.ContainsKey('Location'))
}

Test-That 'Merging still refuses to persist secrets' {
    Save-FoundrySettings -Settings @{ Location = 'westeurope' } -Replace | Out-Null
    Save-FoundrySettings -Settings @{ ApiKey = 'super-secret' } | Out-Null
    $s = Get-FoundrySettings
    (-not $s.ContainsKey('ApiKey')) -and ($s['Location'] -eq 'westeurope')
}

Write-Section 'Sign-in and expiry'

Test-That 'An expired refresh token is recognised as an expiry' {
    Test-FoundryAuthError -Message 'AADSTS700082: The refresh token has expired due to inactivity.'
}

Test-That 'A revoked token is recognised' {
    Test-FoundryAuthError -Message "AADSTS50173: The provided grant has expired due to it being revoked."
}

Test-That 'The prose form is recognised too' {
    Test-FoundryAuthError -Message 'Your Azure credentials have not been set up or have expired, please run Connect-AzAccount'
}

Test-That 'A 401 counts as an expiry' {
    Test-FoundryAuthError -Message 'The remote server returned an error: (401) Unauthorized.'
}

Test-That 'A 403 does NOT count as an expiry' {
    # Authorisation, not authentication. Treating it as an expiry sends the user round a
    # sign-in loop that can never fix a missing role assignment.
    -not (Test-FoundryAuthError -Message "AuthorizationFailed: The client does not have authorization to perform action 'Microsoft.CognitiveServices/accounts/listKeys/action' (403).")
}

Test-That 'An ordinary failure is not an expiry' {
    (-not (Test-FoundryAuthError -Message 'The resource group could not be found.')) -and
    (-not (Test-FoundryAuthError -Message '')) -and
    (-not (Test-FoundryAuthError -Message $null))
}

Test-That 'A quota error is not an expiry' {
    -not (Test-FoundryAuthError -Message 'InsufficientQuota: the deployment exceeds the available capacity.')
}

Test-That 'The device code instruction is parsed into a url and a code' {
    $line = 'WARNING: To sign in, use a web browser to open the page https://microsoft.com/devicelogin and enter the code F7MK9XQ2W to authenticate.'
    $dc = Get-FoundryDeviceCodeMessage -Lines @('something else', $line)
    ($dc.Code -eq 'F7MK9XQ2W') -and ($dc.Url -eq 'https://microsoft.com/devicelogin')
}

Test-That 'A trailing full stop is not swallowed into the url' {
    $dc = Get-FoundryDeviceCodeMessage -Lines @('open the page https://microsoft.com/devicelogin. enter the code ABCD1234 to authenticate')
    $dc.Url -eq 'https://microsoft.com/devicelogin'
}

Test-That 'Unrelated output yields no device code' {
    $null -eq (Get-FoundryDeviceCodeMessage -Lines @('Reading the model catalog...', 'HTTP 429 - retry 1/5'))
}

Test-That 'Empty output yields no device code' {
    ($null -eq (Get-FoundryDeviceCodeMessage -Lines @())) -and
    ($null -eq (Get-FoundryDeviceCodeMessage -Lines @('', $null)))
}

Test-That 'A hostless runspace failure is recognised as an interaction problem' {
    # The exact message from running Connect-AzAccount in a runspace with no host. It is
    # not an Azure failure, and retrying it in the same place would fail identically.
    Test-FoundryInteractionError -Message ('A command that prompts the user failed because the host program or ' +
        'the command type does not support user interaction. Try a host program that supports user interaction, ' +
        'such as the Windows PowerShell Console or Windows PowerShell ISE.')
}

Test-That 'An interaction problem is not mistaken for an expiry or a policy block' {
    $m = 'A command that prompts the user failed because the host program does not support user interaction.'
    (-not (Test-FoundryAuthError -Message $m)) -and (-not (Test-FoundryPolicyBlock -Message $m))
}

Test-That 'An ordinary Azure failure is not an interaction problem' {
    (-not (Test-FoundryInteractionError -Message 'AADSTS700082: The refresh token has expired.')) -and
    (-not (Test-FoundryInteractionError -Message '')) -and
    (-not (Test-FoundryInteractionError -Message $null))
}

Test-That 'A Conditional Access block is recognised as policy, not a glitch' {
    # The whole point: never tell someone to retry a flow their tenant forbids.
    (Test-FoundryPolicyBlock -Message 'AADSTS53003: Access has been blocked by Conditional Access policies.') -and
    (Test-FoundryPolicyBlock -Message 'AADSTS50005: Device authentication is not permitted for this request.')
}

Test-That 'A policy block is not confused with an expiry' {
    # Different remedies: expiry means sign in again, policy means use another method.
    -not (Test-FoundryPolicyBlock -Message 'AADSTS700082: The refresh token has expired due to inactivity.')
}

Test-That 'An ordinary failure is not a policy block' {
    (-not (Test-FoundryPolicyBlock -Message 'The resource group could not be found.')) -and
    (-not (Test-FoundryPolicyBlock -Message '')) -and
    (-not (Test-FoundryPolicyBlock -Message $null))
}

Test-That 'WAM availability probes rather than assumes' {
    # Az is not installed here, so this must answer false instead of throwing.
    $ok = $true
    try { $r = Test-FoundryWamAvailable } catch { $ok = $false }
    $ok -and ($r -is [bool])
}

Test-That 'Resetting the auth state never throws, even with nothing to clear' {
    $ok = $true
    try { Reset-FoundryAuthState } catch { $ok = $false }
    $ok
}

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ("`n{0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor $(if ($script:Fail) { 'Red' } else { 'Green' })
if ($script:Fail) { exit 1 }
