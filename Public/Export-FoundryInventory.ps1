function Export-FoundryInventory {
    <#
    .SYNOPSIS
        Writes an inventory to CSV for chargeback, audit or a spreadsheet.

    .DESCRIPTION
        Flattens the nested tag hashtables away and emits a stable column order, so the
        output diffs cleanly month to month. Columns never change position between runs -
        that matters when someone has built a pivot table on top of it.

    .PARAMETER Path
        Destination .csv. The folder is created if needed.

    .PARAMETER Delimiter
        Defaults to the culture's list separator, so the file opens correctly in Excel on
        a Dutch machine (where that is ';') without a manual import step.

    .EXAMPLE
        Get-FoundryInventory -IncludeRisk | Export-FoundryInventory -Path .\llm-inventory.csv
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]$Inventory,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Delimiter,
        [switch]$UseCultureDelimiter,
        [switch]$PassThru
    )

    begin {
        $rows = New-Object System.Collections.Generic.List[object]
    }

    process {
        foreach ($r in @($Inventory)) { if ($null -ne $r) { $rows.Add($r) | Out-Null } }
    }

    end {
        if ($rows.Count -eq 0) {
            Write-FoundryLog -Message 'Nothing to export - inventory was empty.' -Level WARN | Out-Null
            return
        }

        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }

        $flat = foreach ($r in $rows) {
            [PSCustomObject][ordered]@{
                SubscriptionName  = $r.SubscriptionName
                SubscriptionId    = $r.SubscriptionId
                ResourceGroup     = $r.ResourceGroup
                AccountName       = $r.AccountName
                AccountKind       = $r.AccountKind
                Location          = $r.Location
                DeploymentName    = $r.DeploymentName
                ModelName         = $r.ModelName
                ModelFormat       = $r.ModelFormat
                ModelVersion      = $r.ModelVersion
                DeploymentType    = $r.SkuName
                CapacityTPMk      = $r.Capacity
                ProvisioningState = $r.ProvisioningState
                Owner             = $r.Owner
                OwnerId           = $r.OwnerId
                CostCenter        = $r.CostCenter
                LifecycleStatus   = $r.LifecycleStatus
                RetiresOn         = $(if ($r.RetiresOn) { ([datetime]$r.RetiresOn).ToString('yyyy-MM-dd') } else { '' })
                DaysToRetirement  = $r.DaysToRetirement
                RiskLevel         = $r.RiskLevel
                TokensUsed        = $r.TokensUsed
                UsageWindow       = $r.UsageWindow
                PeakTPM           = $r.PeakTpmObserved
                QuotaUsedPercent  = $r.QuotaUsedPercent
                Endpoint          = $r.Endpoint
                AzureAIEndpoint   = $r.AzureAIEndpoint
                AnthropicEndpoint = $r.AnthropicEndpoint
                PublicNetwork     = $r.PublicNetwork
                LocalAuthDisabled = $r.LocalAuthDisabled
                RaiPolicy         = $r.RaiPolicy
                VersionUpgrade    = $r.VersionUpgrade
                DeploymentId      = $r.DeploymentId
                ExportedAt        = [DateTime]::Now.ToString('s')
            }
        }

        $splat = @{ LiteralPath = $Path; NoTypeInformation = $true; Encoding = 'UTF8' }
        if ($Delimiter) { $splat['Delimiter'] = $Delimiter }
        elseif ($UseCultureDelimiter) { $splat['UseCulture'] = $true }

        $flat | Export-Csv @splat

        Write-FoundryLog -Message "Exported $($rows.Count) row(s) to $Path" -Level OK | Out-Null
        Write-FoundryAudit -Action 'ExportInventory' -Target $Path -Detail "$($rows.Count) rows" -Result 'Success'

        if ($PassThru) { Get-Item -LiteralPath $Path }
    }
}

function Export-FoundryAlert {
    <#
    .SYNOPSIS
        Writes alerts to CSV, and returns a count so a scheduled task can set an exit code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Alerts,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Delimiter
    )

    $rows = @($Alerts)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $splat = @{ LiteralPath = $Path; NoTypeInformation = $true; Encoding = 'UTF8' }
    if ($Delimiter) { $splat['Delimiter'] = $Delimiter }

    if ($rows.Count -eq 0) {
        # Still write a header-only file: downstream automation should see "ran, found
        # nothing", which is different from "did not run".
        [PSCustomObject][ordered]@{
            Severity = ''; Category = ''; DeploymentName = ''; AccountName = ''
            SubscriptionId = ''; ResourceGroup = ''; Owner = ''; CostCenter = ''
            Message = ''; Action = ''; Detail = ''
        } | Where-Object { $false } | Export-Csv @splat
    }
    else {
        $rows | Select-Object Severity, Category, DeploymentName, AccountName,
                              SubscriptionId, ResourceGroup, Owner, CostCenter,
                              Message, Action, Detail | Export-Csv @splat
    }

    Write-FoundryLog -Message "Exported $($rows.Count) alert(s) to $Path" -Level OK | Out-Null

    [PSCustomObject]@{
        Path     = $Path
        Total    = $rows.Count
        Critical = @($rows | Where-Object Severity -eq 'Critical').Count
        Warning  = @($rows | Where-Object Severity -eq 'Warning').Count
    }
}
