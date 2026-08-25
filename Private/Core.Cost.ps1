$script:FoundryPriceCache = @{}

function Get-FoundryRetailTokenPrice {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Location,
        [Parameter(Mandatory = $true)][string]$ModelName,
        [string]$SkuName = '',
        $Cancellation
    )

    $locations = @($Location)
    if ($Location -ne 'Global') { $locations += 'Global' }
    foreach ($priceLocation in $locations) {
        $cacheKey = "$priceLocation|$ModelName|$SkuName"
        if ($script:FoundryPriceCache.ContainsKey($cacheKey)) { return $script:FoundryPriceCache[$cacheKey] }
        if (Test-FoundryCancelled -Cancellation $Cancellation) { return $null }

        try {
            $filter = "armRegionName eq '$priceLocation' and serviceName eq 'Azure OpenAI'"
            $uri = 'https://prices.azure.com/api/retail/prices?$filter=' + [uri]::EscapeDataString($filter)
        $items = New-Object System.Collections.Generic.List[object]
        $pages = 0
        do {
            $pages++
            if (Test-FoundryCancelled -Cancellation $Cancellation) { return $null }
            $page = Invoke-RestMethod -Uri $uri -Method GET -ErrorAction Stop
            foreach ($item in @($page.Items)) { $items.Add($item) | Out-Null }
            $uri = [string]$page.NextPageLink
        } while ($uri -and $pages -lt 5)

        $modelItems = @($items | Where-Object {
            $text = "$($_.productName) $($_.meterName) $($_.skuName)"
            $text -match [regex]::Escape($ModelName)
        })
        if ($SkuName) {
            $skuItems = @($modelItems | Where-Object { [string]$_.skuName -match [regex]::Escape($SkuName) })
            if ($skuItems.Count -gt 0) { $modelItems = $skuItems }
        }

        $input = @($modelItems | Where-Object { "$($_.meterName) $($_.unitOfMeasure)" -match '(?i)input|prompt' } | Where-Object retailPrice -gt 0 | Select-Object -First 1)
        $output = @($modelItems | Where-Object { "$($_.meterName) $($_.unitOfMeasure)" -match '(?i)output|completion' } | Where-Object retailPrice -gt 0 | Select-Object -First 1)
            if ($input.Count -eq 0 -and $output.Count -eq 0) { continue }

        $price = [PSCustomObject]@{
            ModelName = $ModelName
            Location = $priceLocation
            SkuName = $SkuName
            InputPricePer1K = if ($input.Count -gt 0) { [double]$input[0].retailPrice } else { $null }
            OutputPricePer1K = if ($output.Count -gt 0) { [double]$output[0].retailPrice } else { $null }
            Currency = if ($input.Count -gt 0) { [string]$input[0].currencyCode } elseif ($output.Count -gt 0) { [string]$output[0].currencyCode } else { 'USD' }
            Source = 'Azure Retail Prices API'
        }
            $script:FoundryPriceCache[$cacheKey] = $price
            return $price
        }
        catch {
            Write-FoundryLog -Message "Could not retrieve retail pricing for '$ModelName' in '$priceLocation': $($_.Exception.Message)" -Level WARN | Out-Null
        }
    }
    $null
}

function Add-FoundryCostToInventory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Inventory,
        $Cancellation,
        [scriptblock]$Progress
    )

    foreach ($row in @($Inventory)) {
        if (Test-FoundryCancelled -Cancellation $Cancellation) { break }
        if ($null -eq $row.TokensUsed -or ($null -eq $row.PromptTokensUsed -and $null -eq $row.CompletionTokensUsed)) { continue }
        if ($Progress) { & $Progress "Reading retail price for $($row.ModelName)..." }

        $row.EstimatedCost = $null
        $row.EstimatedCostCurrency = ''
        $row.CostBasis = ''

        $price = Get-FoundryRetailTokenPrice -Location $row.Location -ModelName $row.ModelName `
            -SkuName $row.SkuName -Cancellation $Cancellation
        if ($null -eq $price) { continue }

        $inputCost = if ($null -ne $price.InputPricePer1K -and $null -ne $row.PromptTokensUsed) { ([double]$row.PromptTokensUsed / 1000.0) * $price.InputPricePer1K } else { 0 }
        $outputCost = if ($null -ne $price.OutputPricePer1K -and $null -ne $row.CompletionTokensUsed) { ([double]$row.CompletionTokensUsed / 1000.0) * $price.OutputPricePer1K } else { 0 }
        $row.EstimatedCost = [Math]::Round($inputCost + $outputCost, 6)
        $row.EstimatedCostCurrency = [string]$price.Currency
        $row.CostBasis = 'Azure retail estimate; input/output token rates'
    }
    [object[]]@($Inventory)
}
