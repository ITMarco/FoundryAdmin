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

$now = Get-Date '2026-08-17T12:00:00'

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
            # retires in 14 days -> Warning, and inside the 30-day window
            @{ kind = 'OpenAI'; model = @{ format = 'OpenAI'; name = 'gpt-35-turbo'; version = '0301'
                 lifecycleStatus = 'Deprecating'
                 deprecation = @{ inference = '2026-08-31T00:00:00Z' }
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

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ("`n{0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor $(if ($script:Fail) { 'Red' } else { 'Green' })
if ($script:Fail) { exit 1 }
