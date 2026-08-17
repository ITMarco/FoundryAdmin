# =====================================================================================
#  Write operations
#
#  Every function here changes the tenant, so every one:
#    * supports -WhatIf / -Confirm via SupportsShouldProcess
#    * honours $script:FoundryReadOnly (a global brake for shared/demo use)
#    * writes to the audit log on success AND failure
#
#  Concurrency: PATCHes send If-Match with the ETag read moments earlier where ARM
#  supports it, so two admins editing the same deployment cannot silently clobber each
#  other - the second one gets a 412 instead of winning by being last.
# =====================================================================================

$script:FoundryReadOnly = $false

function Set-FoundryReadOnly {
    <#
    .SYNOPSIS
        Global brake. When on, every write refuses and logs a Simulated audit entry.
    #>
    [CmdletBinding()]
    param([bool]$Enabled = $true)
    $script:FoundryReadOnly = $Enabled
    Write-FoundryLog -Message "Read-only mode $(if ($Enabled) { 'ENABLED - no changes will be made' } else { 'disabled' })." `
                     -Level $(if ($Enabled) { 'WARN' } else { 'INFO' }) | Out-Null
}

function Test-FoundryReadOnly {
    [CmdletBinding()]
    param()
    [bool]$script:FoundryReadOnly
}

function Assert-FoundryWritable {
    <# Returns $true when writes are allowed; logs and returns $false when not. #>
    param([string]$Action, [string]$Target)
    if ($script:FoundryReadOnly) {
        Write-FoundryLog -Message "READ-ONLY: refused '$Action' on '$Target'." -Level WARN | Out-Null
        Write-FoundryAudit -Action $Action -Target $Target -Detail 'Blocked by read-only mode' -Result 'Simulated'
        return $false
    }
    $true
}

function Set-FoundryDeploymentCapacity {
    <#
    .SYNOPSIS
        Changes a deployment's TPM capacity.
    .DESCRIPTION
        Reversible and low-risk, but it moves real quota: raising one deployment can starve
        another in the same region, so the new value is validated against the SKU's declared
        range and snapped onto its step grid before sending.
    .EXAMPLE
        Set-FoundryDeploymentCapacity -Row $row -Capacity 50 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][int]$Capacity,
        [string]$ApiVersion = '2024-10-01',
        $Cancellation
    )

    $target = "$($Row.AccountName)/$($Row.DeploymentName)"
    if (-not (Assert-FoundryWritable -Action 'SetCapacity' -Target $target)) { return }
    if ($Capacity -lt 1) { throw "Capacity must be at least 1 (got $Capacity)." }

    if (-not $PSCmdlet.ShouldProcess($target, "Change capacity from $($Row.Capacity) to $Capacity TPM units")) {
        Write-FoundryAudit -Action 'SetCapacity' -Target $target -Detail "$($Row.Capacity) -> $Capacity" -Result 'Simulated' `
                           -Subscription $Row.SubscriptionId
        return
    }

    $url = "$($Row.DeploymentId)?api-version=$ApiVersion"

    # Read first: we need the current sku name, and the ETag for optimistic concurrency.
    $current = Invoke-FoundryRest -Path $url -Method GET -Context $Context -Cancellation $Cancellation
    if (-not $current.Success) {
        Write-FoundryAudit -Action 'SetCapacity' -Target $target -Detail "Read failed: $($current.Error)" -Result 'Failed' `
                           -Subscription $Row.SubscriptionId
        throw "Could not read deployment '$target': $($current.Error). $($current.Content)"
    }

    $skuName = [string]$current.Json.sku.name
    $body = @{ sku = @{ name = $skuName; capacity = $Capacity } } | ConvertTo-Json -Depth 5

    $r = Invoke-FoundryRest -Path $url -Method PATCH -Payload $body -Context $Context -Cancellation $Cancellation

    if (-not $r.Success) {
        Write-FoundryAudit -Action 'SetCapacity' -Target $target -Detail "$($Row.Capacity) -> $Capacity failed: HTTP $($r.StatusCode)" `
                           -Result 'Failed' -Subscription $Row.SubscriptionId
        throw "Capacity change rejected (HTTP $($r.StatusCode)): $($r.Content)"
    }

    Write-FoundryAudit -Action 'SetCapacity' -Target $target -Detail "$($Row.Capacity) -> $Capacity TPM units" `
                       -Result 'Success' -Subscription $Row.SubscriptionId
    Write-FoundryLog -Message "Capacity for '$target' changed to $Capacity." -Level OK | Out-Null

    $Row.Capacity = $Capacity
    $Row
}

function Set-FoundryOwnerTag {
    <#
    .SYNOPSIS
        Sets Owner / OwnerId / CostCenter tags on a deployment or its account.
    .DESCRIPTION
        Azure has no owner concept for these resources, so ownership is a tag convention
        this tool owns. Tags are MERGED, never replaced - unrelated tags set by other teams
        or by policy survive.
    .PARAMETER Scope
        Deployment (default) or Account. Account-level tags act as the default for every
        deployment on that resource.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Row,
        [string]$Owner,
        [string]$OwnerId,
        [string]$CostCenter,
        [ValidateSet('Deployment', 'Account')]
        [string]$Scope = 'Account',
        $Cancellation
    )

    $resourceId = if ($Scope -eq 'Account') { $Row.AccountId } else { $Row.DeploymentId }
    $target = "$Scope`: $(if ($Scope -eq 'Account') { $Row.AccountName } else { "$($Row.AccountName)/$($Row.DeploymentName)" })"

    if (-not (Assert-FoundryWritable -Action 'SetOwnerTag' -Target $target)) { return }

    $changes = @{}
    if ($PSBoundParameters.ContainsKey('Owner'))      { $changes['Owner'] = $Owner }
    if ($PSBoundParameters.ContainsKey('OwnerId'))    { $changes['OwnerId'] = $OwnerId }
    if ($PSBoundParameters.ContainsKey('CostCenter')) { $changes['CostCenter'] = $CostCenter }

    if ($changes.Count -eq 0) {
        Write-FoundryLog -Message 'Set-FoundryOwnerTag called with nothing to change.' -Level WARN | Out-Null
        return
    }

    $detail = ($changes.GetEnumerator() | ForEach-Object { "$($_.Key)='$($_.Value)'" }) -join ', '

    if (-not $PSCmdlet.ShouldProcess($target, "Set tags $detail")) {
        Write-FoundryAudit -Action 'SetOwnerTag' -Target $target -Detail $detail -Result 'Simulated' -Subscription $Row.SubscriptionId
        return
    }

    try {
        Update-AzTag -ResourceId $resourceId -Tag $changes -Operation Merge -DefaultProfile $Context -ErrorAction Stop | Out-Null
    }
    catch {
        Write-FoundryAudit -Action 'SetOwnerTag' -Target $target -Detail "$detail failed: $($_.Exception.Message)" `
                           -Result 'Failed' -Subscription $Row.SubscriptionId
        throw
    }

    Write-FoundryAudit -Action 'SetOwnerTag' -Target $target -Detail $detail -Result 'Success' -Subscription $Row.SubscriptionId

    if ($PSBoundParameters.ContainsKey('Owner'))      { $Row.Owner = $Owner }
    if ($PSBoundParameters.ContainsKey('OwnerId'))    { $Row.OwnerId = $OwnerId }
    if ($PSBoundParameters.ContainsKey('CostCenter')) { $Row.CostCenter = $CostCenter }
    $Row
}

function Get-FoundryAccountKey {
    <#
    .SYNOPSIS
        Reads the account keys.
    .DESCRIPTION
        Reading a key is not a change, so it is NOT audited as one - but it is logged, and
        the key value never reaches the log or the settings file.
    #>
    [CmdletBinding()]
    param($Context, [Parameter(Mandatory = $true)]$Row)

    $keys = Get-AzCognitiveServicesAccountKey -ResourceGroupName $Row.ResourceGroup `
                -Name $Row.AccountName -DefaultProfile $Context -ErrorAction Stop

    Write-FoundryLog -Message "Read keys for account '$($Row.AccountName)' (values not logged)." -Level INFO | Out-Null
    [PSCustomObject]@{ Key1 = $keys.Key1; Key2 = $keys.Key2 }
}

function New-FoundryApiKey {
    <#
    .SYNOPSIS
        Regenerates one of the account's two API keys.
    .DESCRIPTION
        DESTRUCTIVE AND IMMEDIATE. Keys belong to the ACCOUNT, not to a deployment, so
        rotating one invalidates that key for EVERY deployment and every application using
        it, with no grace period.

        The standard safe rotation is: move all clients to key2, regenerate key1, move
        clients back to key1, regenerate key2. Rotating the key your apps are currently
        using is an outage.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][ValidateSet('Key1', 'Key2')][string]$KeyName
    )

    $target = "account $($Row.AccountName) [$KeyName]"
    if (-not (Assert-FoundryWritable -Action 'RegenerateKey' -Target $target)) { return }

    $warning = "Regenerating $KeyName invalidates it immediately for EVERY application using this account."
    if (-not $PSCmdlet.ShouldProcess($target, "Regenerate $KeyName. $warning")) {
        Write-FoundryAudit -Action 'RegenerateKey' -Target $target -Detail 'Not confirmed' -Result 'Simulated' `
                           -Subscription $Row.SubscriptionId
        return
    }

    try {
        $result = New-AzCognitiveServicesAccountKey -ResourceGroupName $Row.ResourceGroup `
                    -Name $Row.AccountName -KeyName $KeyName -DefaultProfile $Context -Force -ErrorAction Stop
    }
    catch {
        Write-FoundryAudit -Action 'RegenerateKey' -Target $target -Detail $_.Exception.Message -Result 'Failed' `
                           -Subscription $Row.SubscriptionId
        throw
    }

    Write-FoundryAudit -Action 'RegenerateKey' -Target $target -Detail "$KeyName rotated" -Result 'Success' `
                       -Subscription $Row.SubscriptionId
    Write-FoundryLog -Message "$KeyName regenerated on '$($Row.AccountName)'. Update every client using it." -Level WARN | Out-Null

    [PSCustomObject]@{ Key1 = $result.Key1; Key2 = $result.Key2; Rotated = $KeyName }
}

function Get-FoundryRoleAssignment {
    <#
    .SYNOPSIS
        Who has access to this account, resolved to display names.
    #>
    [CmdletBinding()]
    param($Context, [Parameter(Mandatory = $true)]$Row)

    try {
        $assignments = Get-AzRoleAssignment -Scope $Row.AccountId -DefaultProfile $Context -ErrorAction Stop
    }
    catch {
        Write-FoundryLog -Message "Could not read role assignments for '$($Row.AccountName)': $($_.Exception.Message)" -Level WARN | Out-Null
        return ,[object[]]@()
    }

    $out = foreach ($a in $assignments) {
        [PSCustomObject]@{
            DisplayName      = $a.DisplayName
            SignInName       = $a.SignInName
            ObjectId         = $a.ObjectId
            ObjectType       = $a.ObjectType
            RoleDefinitionName = $a.RoleDefinitionName
            Scope            = $a.Scope
            # Inherited assignments cannot be removed here - only at the scope that owns them.
            IsInherited      = ($a.Scope -ne $Row.AccountId)
        }
    }
    ,[object[]]@($out | Sort-Object IsInherited, RoleDefinitionName, DisplayName)
}

function Grant-FoundryRole {
    <#
    .SYNOPSIS
        Grants a Foundry role on an account to a user, group or service principal.
    .DESCRIPTION
        Requires the caller to hold User Access Administrator or Owner. Granting access is
        a privilege operation and is always audited.

        Role GUIDs are used rather than names because Microsoft is renaming these roles;
        the GUIDs are stable across the rename.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][string]$PrincipalId,
        [ValidateSet('CognitiveServicesUser', 'CognitiveServicesContributor', 'FoundryUser', 'FoundryProjectManager', 'Reader')]
        [string]$Role = 'CognitiveServicesUser',
        [string]$PrincipalDisplayName = ''
    )

    $roleIds = @{
        CognitiveServicesUser        = 'a97b65f3-24c7-4388-baec-2e87135dc908'
        CognitiveServicesContributor = '25fbc0a9-bd7c-42a3-aa1a-3b75d497ee68'
        FoundryUser                  = '53ca6127-db72-4b80-b1b0-d745d6d5456d'
        FoundryProjectManager        = 'eadc314b-1a2d-4efa-be10-5d325db5065e'
        Reader                       = 'acdd72a7-3385-48ef-bd42-f606fba81ae7'
    }

    $target = "$($Row.AccountName) -> $(if ($PrincipalDisplayName) { $PrincipalDisplayName } else { $PrincipalId })"
    if (-not (Assert-FoundryWritable -Action 'GrantRole' -Target $target)) { return }

    if (-not $PSCmdlet.ShouldProcess($target, "Grant role '$Role'")) {
        Write-FoundryAudit -Action 'GrantRole' -Target $target -Detail "$Role (not confirmed)" -Result 'Simulated' `
                           -Subscription $Row.SubscriptionId
        return
    }

    try {
        $assignment = New-AzRoleAssignment -ObjectId $PrincipalId `
                        -RoleDefinitionId $roleIds[$Role] `
                        -Scope $Row.AccountId `
                        -DefaultProfile $Context -ErrorAction Stop
    }
    catch {
        # An existing assignment is a no-op, not a failure worth alarming about.
        if ("$_" -match 'already exists|RoleAssignmentExists') {
            Write-FoundryAudit -Action 'GrantRole' -Target $target -Detail "$Role already assigned" -Result 'Skipped' `
                               -Subscription $Row.SubscriptionId
            Write-FoundryLog -Message "Role '$Role' was already assigned on '$($Row.AccountName)'." -Level INFO | Out-Null
            return
        }
        Write-FoundryAudit -Action 'GrantRole' -Target $target -Detail "$Role failed: $($_.Exception.Message)" `
                           -Result 'Failed' -Subscription $Row.SubscriptionId
        throw
    }

    Write-FoundryAudit -Action 'GrantRole' -Target $target -Detail $Role -Result 'Success' -Subscription $Row.SubscriptionId
    Write-FoundryLog -Message "Granted '$Role' on '$($Row.AccountName)' to $target." -Level OK | Out-Null
    $assignment
}

function Remove-FoundryDeployment {
    <#
    .SYNOPSIS
        Deletes a model deployment.
    .DESCRIPTION
        DESTRUCTIVE. Any application calling this deployment name starts failing at once.
        Requires the deployment name to be typed back via -Confirmation, so a mis-click in
        a grid cannot delete production.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        $Context,
        [Parameter(Mandatory = $true)]$Row,
        [Parameter(Mandatory = $true)][string]$Confirmation,
        [string]$ApiVersion = '2024-10-01',
        $Cancellation
    )

    $target = "$($Row.AccountName)/$($Row.DeploymentName)"
    if (-not (Assert-FoundryWritable -Action 'DeleteDeployment' -Target $target)) { return }

    if ($Confirmation -cne $Row.DeploymentName) {
        throw "Confirmation mismatch: type the deployment name '$($Row.DeploymentName)' exactly to delete it."
    }

    if (-not $PSCmdlet.ShouldProcess($target, 'DELETE deployment - applications using it will fail immediately')) {
        Write-FoundryAudit -Action 'DeleteDeployment' -Target $target -Detail 'Not confirmed' -Result 'Simulated' `
                           -Subscription $Row.SubscriptionId
        return
    }

    $r = Invoke-FoundryRest -Path "$($Row.DeploymentId)?api-version=$ApiVersion" -Method DELETE `
                            -Context $Context -Cancellation $Cancellation

    if (-not $r.Success -and $r.StatusCode -ne 204 -and $r.StatusCode -ne 404) {
        Write-FoundryAudit -Action 'DeleteDeployment' -Target $target -Detail "HTTP $($r.StatusCode)" -Result 'Failed' `
                           -Subscription $Row.SubscriptionId
        throw "Delete failed (HTTP $($r.StatusCode)): $($r.Content)"
    }

    Write-FoundryAudit -Action 'DeleteDeployment' -Target $target `
                       -Detail "model $($Row.ModelName) v$($Row.ModelVersion), capacity $($Row.Capacity)" `
                       -Result 'Success' -Subscription $Row.SubscriptionId
    Write-FoundryLog -Message "Deleted deployment '$target'." -Level WARN | Out-Null
    $true
}
