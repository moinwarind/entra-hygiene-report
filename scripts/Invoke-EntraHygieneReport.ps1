#Requires -Version 7.2
<#
.SYNOPSIS
    Read-only identity and device hygiene report for a Microsoft Entra ID / Intune tenant.

.DESCRIPTION
    Finds enabled accounts that are inactive or never signed in, members without MFA registered,
    and Intune devices that are stale, non-compliant or have no primary user.
    Credentials are read from environment variables: ENTRA_TENANT_ID, ENTRA_CLIENT_ID, ENTRA_CLIENT_SECRET.
    Run it only against a test or developer tenant you own.

.EXAMPLE
    ./scripts/Invoke-EntraHygieneReport.ps1 -InactiveDays 60 -Format Csv -OutputPath ./report.csv

.EXAMPLE
    ./scripts/Invoke-EntraHygieneReport.ps1 -FailOnFindings   # exit code 2 when findings exist (for scheduled CI checks)
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Secret comes from an environment variable / CI secret, never from code.')]
[CmdletBinding()]
param(
    [ValidateRange(1, 3650)][int]$InactiveDays = 90,
    [ValidateRange(1, 3650)][int]$StaleDeviceDays = 30,
    [ValidateSet('Table', 'Csv', 'Json')][string]$Format = 'Table',
    [string]$OutputPath,
    [switch]$SkipDevices,
    [switch]$FailOnFindings
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'src', 'EntraHygiene', 'EntraHygiene.psd1') -Force

$missing = @('ENTRA_TENANT_ID', 'ENTRA_CLIENT_ID', 'ENTRA_CLIENT_SECRET') | Where-Object { -not [Environment]::GetEnvironmentVariable($_) }
if ($missing) {
    Write-Error "Missing environment variables: $($missing -join ', ')"
    exit 1
}

$secret = ConvertTo-SecureString -String $env:ENTRA_CLIENT_SECRET -AsPlainText -Force
$token = Get-GraphToken -TenantId $env:ENTRA_TENANT_ID -ClientId $env:ENTRA_CLIENT_ID -ClientSecret $secret

$findings = @(Get-EntraHygieneReport -Token $token -InactiveDays $InactiveDays -StaleDeviceDays $StaleDeviceDays -SkipDevices:$SkipDevices)

$output = switch ($Format) {
    'Csv'  { $findings | ConvertTo-Csv -NoTypeInformation }
    'Json' { $findings | ConvertTo-Json -Depth 3 }
    default { $findings | Sort-Object Type, Name | Format-Table Type, Name, Id, Kind, DaysInactive, Issues -AutoSize | Out-String }
}
if ($OutputPath) { $output | Set-Content -Path $OutputPath -Encoding utf8 } else { $output }

$users = @($findings | Where-Object Type -EQ 'User').Count
$devices = @($findings | Where-Object Type -EQ 'Device').Count
Write-Information "Findings: $users users, $devices devices" -InformationAction Continue

if ($FailOnFindings -and $findings.Count -gt 0) { exit 2 }
