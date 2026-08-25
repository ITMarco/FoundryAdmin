# =====================================================================================
#  Model catalog
#
#  Two jobs:
#    1. Which models can be DEPLOYED in a region (the Add LLM tab).
#    2. Which models are RETIRING and when (the risk columns on the manage grid).
#
#  Both come from the same per-region catalog call, so it is cached per region.
# =====================================================================================

$script:CatalogCache = @{}

function Clear-FoundryCatalogCache {
    [CmdletBinding()]
    param()
    $script:CatalogCache = @{}
}

function Get-FoundryRegionCatalog {
    <#
    .SYNOPSIS
        Raw catalog entries for one region, cached.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        [Parameter(Mandatory = $true)][string]$Location,
        [string]$ApiVersion = '2024-10-01',
        $Cancellation,
        [scriptblock]$Progress,
        [switch]$Force
    )

    $key = "$SubscriptionId|$Location"
    if (-not $Force -and $script:CatalogCache.ContainsKey($key)) {
        return $script:CatalogCache[$key]
    }

    $rows = Invoke-FoundryRestPaged `
        -Path "/subscriptions/$SubscriptionId/providers/Microsoft.CognitiveServices/locations/$Location/models?api-version=$ApiVersion" `
        -Context $Context -Cancellation $Cancellation -Progress $Progress

    $script:CatalogCache[$key] = $rows
    [object[]]$rows
}

function ConvertTo-FoundryCatalogEntry {
    <#
    .SYNOPSIS
        Normalises one raw catalog row, resolving lifecycle and retirement.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Raw, [datetime]$Now = [DateTime]::Now)

    $m = $Raw.model
    if ($null -eq $m -or -not $m.name) { return $null }

    $retires = $null
    if ($m.deprecation -and $m.deprecation.inference) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParse([string]$m.deprecation.inference, [ref]$parsed)) { $retires = $parsed }
    }

    $skus = @($m.skus | Where-Object { $_ -and $_.name })

    [PSCustomObject]@{
        Name            = [string]$m.name
        Format          = [string]$m.format
        Version         = [string]$m.version
        Kind            = [string]$Raw.kind
        LifecycleStatus = [string]$m.lifecycleStatus
        RetiresOn       = $retires
        IsDefault       = [bool]$m.isDefaultVersion
        Skus            = $skus
        CanInference    = $(
            if ($m.capabilities -and ($m.capabilities.PSObject.Properties.Name -contains 'inference')) {
                ("$($m.capabilities.inference)" -eq 'true')
            } else { $true }
        )
    }
}

function Get-FoundryModelIndex {
    <#
    .SYNOPSIS
        Lookup index for risk annotation: "region|format|name|version" -> catalog entry.
    .DESCRIPTION
        Also writes a version-agnostic "region|format|name" key, so a deployment pinned to
        a version the catalog has already dropped still resolves to something useful.
        The exact key wins when both exist.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Inventory,
        $Cancellation,
        [scriptblock]$Progress
    )

    $index = New-Object 'System.Collections.Hashtable' ([StringComparer]::OrdinalIgnoreCase)

    # One catalog call per (subscription, region) pair actually in use.
    $pairs = @($Inventory) |
             Where-Object { $_.SubscriptionId -and $_.Location } |
             Group-Object { "$($_.SubscriptionId)|$($_.Location)" }

    $i = 0
    foreach ($pair in $pairs) {
        $i++
        if (Test-FoundryCancelled -Cancellation $Cancellation) { break }

        $parts = $pair.Name -split '\|'
        $subId = $parts[0]; $loc = $parts[1]
        if ($Progress) { & $Progress "Reading model catalog ($i of $($pairs.Count)): $loc" }

        try {
            $raw = Get-FoundryRegionCatalog -Context $Context -SubscriptionId $subId -Location $loc -Cancellation $Cancellation
        }
        catch {
            Write-FoundryLog -Message "Could not read catalog for $loc : $($_.Exception.Message)" -Level WARN | Out-Null
            continue
        }

        foreach ($rawRow in $raw) {
            $e = ConvertTo-FoundryCatalogEntry -Raw $rawRow
            if ($null -eq $e) { continue }

            $exact = '{0}|{1}|{2}|{3}' -f $loc, $e.Format, $e.Name, $e.Version
            $index[$exact] = $e

            # Keep the entry that retires soonest as the loose fallback: if ANY version of
            # this model is about to go, that is the fact worth surfacing.
            $loose = '{0}|{1}|{2}' -f $loc, $e.Format, $e.Name
            $existing = $index[$loose]
            if ($null -eq $existing) { $index[$loose] = $e }
            elseif ($e.RetiresOn -and (-not $existing.RetiresOn -or $e.RetiresOn -lt $existing.RetiresOn)) {
                $index[$loose] = $e
            }
        }
    }

    $index
}

function Get-FoundryDeployableModel {
    <#
    .SYNOPSIS
        Models that can actually be deployed in a region, deprecated ones excluded.
    .DESCRIPTION
        Excluded because they cannot be deployed:
          * lifecycleStatus Deprecated / Retired
          * inference retirement date already passed
          * capabilities.inference is not true (fine-tune-only base models)
          * no usable deployment SKUs
        Models with a FUTURE retirement date are still deployable, so they are returned
        but labelled - hiding them would be wrong.
    #>
    [CmdletBinding()]
    param(
        $Context,
        [Parameter(Mandatory = $true)][string]$SubscriptionId,
        [Parameter(Mandatory = $true)][string]$Location,
        [switch]$ExcludeRetiring,
        [string]$ApiVersion = '2024-10-01',
        $Cancellation,
        [scriptblock]$Progress,
        [datetime]$Now = [DateTime]::Now
    )

    $raw = Get-FoundryRegionCatalog -Context $Context -SubscriptionId $SubscriptionId -Location $Location `
                                    -ApiVersion $ApiVersion -Cancellation $Cancellation -Progress $Progress

    $candidates = New-Object System.Collections.Generic.List[object]

    foreach ($rawRow in $raw) {
        if ($rawRow.kind -and ($rawRow.kind -notin @('AIServices', 'OpenAI'))) { continue }

        $e = ConvertTo-FoundryCatalogEntry -Raw $rawRow -Now $Now
        if ($null -eq $e) { continue }

        if ($e.LifecycleStatus -in @('Deprecated', 'Retired')) { continue }
        if ($e.RetiresOn -and $e.RetiresOn -le $Now) { continue }
        if (-not $e.CanInference) { continue }
        if ($ExcludeRetiring -and $e.RetiresOn) { continue }

        $skus = @($e.Skus | Where-Object {
            if (-not $_.deprecationDate) { return $true }
            $sd = [datetime]::MinValue
            if ([datetime]::TryParse([string]$_.deprecationDate, [ref]$sd)) { return ($sd -gt $Now) }
            return $true
        })
        if ($skus.Count -eq 0) { continue }

        $candidates.Add([PSCustomObject]@{
            Name = $e.Name; Format = $e.Format; Version = $e.Version
            LifecycleStatus = $e.LifecycleStatus; RetiresOn = $e.RetiresOn
            IsDefault = $e.IsDefault; Skus = $skus
            # Parentheses are required: inside a hashtable literal the commas of -f would
            # otherwise be parsed as the next key/value entry.
            Key = ('{0}|{1}|{2}' -f $e.Format, $e.Name, $e.Version)
        }) | Out-Null
    }

    # Merge duplicate format|name|version rows, unioning their SKUs.
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($grp in ($candidates | Group-Object Key)) {
        $first = $grp.Group[0]
        $mergedSkus = @(); $seen = @{}
        foreach ($item in $grp.Group) {
            foreach ($sku in $item.Skus) {
                if (-not $seen.ContainsKey($sku.name)) { $seen[$sku.name] = $true; $mergedSkus += $sku }
            }
        }

        $label = $first.Name
        if ($first.Version) { $label += "  (v$($first.Version))" }
        if ($first.Format -and $first.Format -ne 'OpenAI') { $label += "  [$($first.Format)]" }
        if ($first.LifecycleStatus -eq 'Preview') { $label += '  - preview' }
        if ($first.RetiresOn) { $label += "  - retires $($first.RetiresOn.ToString('yyyy-MM-dd'))" }

        $out.Add([PSCustomObject]@{
            Display = $label; Name = $first.Name; Format = $first.Format; Version = $first.Version
            LifecycleStatus = $first.LifecycleStatus; RetiresOn = $first.RetiresOn
            IsDefault = $first.IsDefault; Skus = $mergedSkus
        }) | Out-Null
    }

    [object[]]@($out | Sort-Object Name, @{ Expression = 'Version'; Descending = $true })
}

function Get-FoundryNewerVersion {
    <#
    .SYNOPSIS
        For a deployed model, the newer versions available in the same region.
    .DESCRIPTION
        Supports "select a new model" without auto-updating anything: the tool tells you a
        newer version exists and lets you choose it. Auto-upgrade is deliberately NOT done
        here - silently moving a production deployment to a new model version can change
        output quality, latency and cost without anyone approving it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)]$Catalog
    )

    $newer = New-Object System.Collections.Generic.List[object]
    $prefix = '{0}|{1}|{2}|' -f $Row.Location, $Row.ModelFormat, $Row.ModelName

    foreach ($key in $Catalog.Keys) {
        if (-not $key.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $e = $Catalog[$key]
        if ($null -eq $e -or -not $e.Version) { continue }
        # String compare is right here: Azure model versions are date-like ("2024-07-18")
        # or plain integers, both of which order correctly as strings.
        if ([string]$e.Version -gt [string]$Row.ModelVersion) { $newer.Add($e) | Out-Null }
    }

    [object[]]@($newer | Sort-Object Version -Descending)
}
