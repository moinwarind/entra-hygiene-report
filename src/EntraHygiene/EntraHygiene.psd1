@{
    RootModule        = 'EntraHygiene.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '6f0c3a2e-8d4b-4c1e-9a57-2b9e5d3f7a10'
    Author            = 'Moin Ajmal'
    Description       = 'Read-only Microsoft Entra ID and Intune hygiene report using the Microsoft Graph REST API.'
    PowerShellVersion = '7.2'
    FunctionsToExport = @('Get-GraphToken', 'Invoke-GraphPaged', 'Get-UserFinding', 'Get-DeviceFinding', 'Get-EntraHygieneReport')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{ PSData = @{ Tags = @('Entra', 'Intune', 'MicrosoftGraph', 'Identity', 'Security'); LicenseUri = 'https://opensource.org/licenses/MIT' } }
}
