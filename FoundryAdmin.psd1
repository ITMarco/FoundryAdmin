@{
    RootModule        = 'FoundryAdmin.psm1'
    ModuleVersion     = '1.3.0'
    GUID              = 'b7e4c2a1-5d3f-4a8e-9c1b-2f6d8a4e7c30'
    Author            = 'Claudeviool'
    CompanyName       = 'Community'
    Copyright         = 'Free to use and modify. Provided as-is, without warranty.'
    Description       = 'Inventory, govern and deploy Microsoft Foundry / Azure OpenAI models across an Azure tenant.'
    PowerShellVersion = '5.1'
    RequiredModules   = @(
        @{ ModuleName = 'Az.Accounts';          ModuleVersion = '2.12.0' }
        @{ ModuleName = 'Az.Resources';         ModuleVersion = '6.0.0'  }
        @{ ModuleName = 'Az.CognitiveServices'; ModuleVersion = '1.12.0' }
    )
    FunctionsToExport = @(
        'Get-FoundryInventory','Export-FoundryInventory','Export-FoundryAlert',
        'Get-FoundryHealthReport','ConvertTo-FoundryHtmlReport','Get-FoundryAlert',
        'Get-FoundryDeployableModel','Get-FoundryModelIndex','Get-FoundryNewerVersion','Clear-FoundryCatalogCache',
        'Set-FoundryDeploymentCapacity','Set-FoundryOwnerTag','New-FoundryApiKey','Grant-FoundryRole',
        'Remove-FoundryDeployment','Get-FoundryRoleAssignment','Get-FoundryAccountKey','Get-FoundrySubscriptionContext','Enable-FoundryProjectManagement',
        'Connect-FoundryAccount','Reset-FoundryAuthState','Test-FoundryAuthError','Get-FoundryDeviceCodeMessage','Test-FoundryWamAvailable','Test-FoundryPolicyBlock','Test-FoundryInteractionError','Test-FoundryTenantTokenError','Get-FoundryTenantList',
        'Set-FoundryReadOnly','Test-FoundryReadOnly',
        'New-FoundryCancellation','Stop-FoundryOperation','Test-FoundryCancelled',
        'Get-FoundryRestStats','Invoke-FoundryRest','Get-FoundryLogBuffer','Get-FoundryLogPath',
        'Write-FoundryLog','Write-FoundryAudit','Get-FoundrySettings','Save-FoundrySettings','Get-FoundrySettingsPath',
        'Get-FoundrySubscriptionList','Test-FoundryDiagnosticSetting','Show-FoundryAdmin',
        'New-FoundryDeployment','Get-FoundryRegion','Import-FoundryGui',
        'ConvertTo-FoundryGridRow','Select-FoundryGridFilter','Get-FoundryGridSummary',
        'Format-FoundryTokenCount','Get-FoundryRiskRank'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData = @{ PSData = @{
        Tags         = @('Azure','AI','Foundry','OpenAI','Governance','Inventory')
        LicenseUri   = ''
        ReleaseNotes = 'GUI (Manage LLMs / Add LLM) plus the tenant inventory, risk, usage, alert and audit engine.'
    }}
}
