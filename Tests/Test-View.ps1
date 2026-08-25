<#
    Tests for the grid view model - the part of the UI that can hold real bugs.
    No WinForms required, so this runs on Linux in CI alongside the engine tests.
#>
$ErrorActionPreference = 'Stop'
$script:Pass = 0; $script:Fail = 0

function Test-That {
    param([string]$Name, [scriptblock]$Assert)
    try {
        if (& $Assert) { $script:Pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
        else { $script:Fail++; Write-Host "  FAIL  $Name" -ForegroundColor Red }
    } catch { $script:Fail++; Write-Host "  FAIL  $Name  -> $($_.Exception.Message)" -ForegroundColor Red }
}

Import-Module (Join-Path $PSScriptRoot '..' 'FoundryAdmin.psm1') -Force

# Retirement dates are offsets from today, never fixed strings: a fixed date quietly
# changes what the fixture MEANS as time passes, and the suite fails while the code is
# still correct.
$warnOn = (Get-Date).Date.AddDays(14)
$critOn = (Get-Date).Date.AddDays(3)

$inv = @(
    [PSCustomObject]@{ DeploymentName='gpt-4o-mini'; ModelName='gpt-4o-mini'; ModelVersion='2024-07-18'
        ModelFormat='OpenAI'; SkuName='GlobalStandard'; Capacity=100; Owner='Jan Jansen'; CostCenter='CC-1000'
        AccountName='foundry-prod'; ResourceGroup='rg-prod'; Location='westeurope'; SubscriptionName='ICT Production'
        RiskLevel='OK'; RetiresOn=$null; DaysToRetirement=$null; TokensUsed=835000; QuotaUsedPercent=12.5
        ProvisioningState='Succeeded'; LifecycleStatus='GenerallyAvailable' }
    [PSCustomObject]@{ DeploymentName='legacy-model'; ModelName='gpt-35-turbo'; ModelVersion='0301'
        ModelFormat='OpenAI'; SkuName='Standard'; Capacity=10; Owner=''; CostCenter='CC-1000'
        AccountName='foundry-prod'; ResourceGroup='rg-prod'; Location='westeurope'; SubscriptionName='ICT Production'
        RiskLevel='Warning'; RetiresOn=$warnOn; DaysToRetirement=14; TokensUsed=980; QuotaUsedPercent=88.0
        ProvisioningState='Succeeded'; LifecycleStatus='Deprecating' }
    [PSCustomObject]@{ DeploymentName='claude-opus-5'; ModelName='claude-opus-5'; ModelVersion='1'
        ModelFormat='Anthropic'; SkuName='GlobalStandard'; Capacity=25; Owner='Team Alpha'; CostCenter=''
        AccountName='foundry-test'; ResourceGroup='rg-test'; Location='swedencentral'; SubscriptionName='ICT Test'
        RiskLevel='Critical'; RetiresOn=$critOn; DaysToRetirement=3; TokensUsed=$null; QuotaUsedPercent=$null
        ProvisioningState='Succeeded'; LifecycleStatus='Deprecating' }
)

Write-Host "`nGrid projection" -ForegroundColor Cyan
$rows = ConvertTo-FoundryGridRow -Inventory $inv
Test-That 'One grid row per deployment' { @($rows).Count -eq 3 }
Test-That 'Carries the source object for the edit dialog' { $rows[0].Source.DeploymentName -eq 'gpt-4o-mini' }
Test-That 'Token counts are abbreviated' { $rows[0].'Used' -eq '835.0K' }
Test-That 'Null usage renders empty, not 0' { $rows[2].'Used' -eq '' }
Test-That 'Retirement shown as a date' { $rows[1].Retires -eq $warnOn.ToString('yyyy-MM-dd') }
Test-That 'Days-to-retirement is human readable' { $rows[1].'In' -eq '14 d' }
Test-That 'Quota percent formatted' { $rows[1].'Peak %' -eq '88.0%' }
Test-That 'Risk rank orders worst first' {
    (Get-FoundryRiskRank 'Critical') -lt (Get-FoundryRiskRank 'Warning') -and
    (Get-FoundryRiskRank 'Warning') -lt (Get-FoundryRiskRank 'OK')
}

Write-Host "`nToken formatting" -ForegroundColor Cyan
Test-That '999 stays plain'        { (Format-FoundryTokenCount 999) -eq '999' }
Test-That '1500 -> 1.5K'           { (Format-FoundryTokenCount 1500) -eq '1.5K' }
Test-That '2500000 -> 2.5M'        { (Format-FoundryTokenCount 2500000) -eq '2.5M' }
Test-That '3200000000 -> 3.2B'     { (Format-FoundryTokenCount 3200000000) -eq '3.2B' }
Test-That 'null -> empty string'   { (Format-FoundryTokenCount $null) -eq '' }
Test-That 'zero -> 0'              { (Format-FoundryTokenCount 0) -eq '0' }

Write-Host "`nSearch and filter" -ForegroundColor Cyan
Test-That 'Empty search returns everything' { @(Select-FoundryGridFilter -Rows $rows -Search '').Count -eq 3 }
Test-That 'Matches on model name' { @(Select-FoundryGridFilter -Rows $rows -Search 'claude').Count -eq 1 }
Test-That 'Case insensitive' { @(Select-FoundryGridFilter -Rows $rows -Search 'CLAUDE').Count -eq 1 }
Test-That 'Matches on owner' { @(Select-FoundryGridFilter -Rows $rows -Search 'jansen').Count -eq 1 }
Test-That 'Matches on region' { @(Select-FoundryGridFilter -Rows $rows -Search 'swedencentral').Count -eq 1 }
Test-That 'Multiple terms are ANDed' { @(Select-FoundryGridFilter -Rows $rows -Search 'openai prod').Count -eq 2 }
Test-That 'Non-matching term yields nothing' { @(Select-FoundryGridFilter -Rows $rows -Search 'zzzz').Count -eq 0 }
Test-That 'Regex metacharacters do not throw' {
    $r = Select-FoundryGridFilter -Rows $rows -Search '[unclosed(('
    @($r).Count -eq 0
}
Test-That 'RiskOnly hides healthy rows' { @(Select-FoundryGridFilter -Rows $rows -RiskOnly).Count -eq 2 }
Test-That 'RiskOnly combines with search' {
    @(Select-FoundryGridFilter -Rows $rows -RiskOnly -Search 'claude').Count -eq 1
}

Write-Host "`nStatus summary" -ForegroundColor Cyan
$sum = Get-FoundryGridSummary -AllRows $rows -VisibleRows $rows -RefreshedAt (Get-Date '2026-08-17T09:30:00')   # fixed-clock: intentional - a pinned instant, not data that ages
Test-That 'Counts deployments' { $sum -match '3 deployments' }
Test-That 'Counts critical' { $sum -match '1 critical' }
Test-That 'Counts warnings' { $sum -match '1 warning' }
Test-That 'Counts unowned' { $sum -match '1 unowned' }
Test-That 'Sums allocated TPM' { $sum -match '135 k TPM' }
Test-That 'Shows filtered count when filtered' {
    $vis = Select-FoundryGridFilter -Rows $rows -Search 'claude'
    (Get-FoundryGridSummary -AllRows $rows -VisibleRows $vis) -match '1 of 3'
}

Write-Host "`nEdge cases" -ForegroundColor Cyan
Test-That 'Empty inventory projects to empty grid' { @(ConvertTo-FoundryGridRow -Inventory @()).Count -eq 0 }
Test-That 'Null entries are skipped' { @(ConvertTo-FoundryGridRow -Inventory @($null, $inv[0])).Count -eq 1 }
Test-That 'Missing risk defaults to Unknown' {
    $r = ConvertTo-FoundryGridRow -Inventory @([PSCustomObject]@{ DeploymentName='x'; Capacity=1 })
    $r[0].Risk -eq 'Unknown'
}
Test-That 'Retired-in-the-past shows "ago"' {
    $r = ConvertTo-FoundryGridRow -Inventory @([PSCustomObject]@{ DeploymentName='x'; Capacity=1; DaysToRetirement=-5 })
    $r[0].'In' -eq '5 d ago'
}

Write-Host ("`n{0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor $(if ($script:Fail) { 'Red' } else { 'Green' })
if ($script:Fail) { exit 1 }
