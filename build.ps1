#Requires -Version 7.2
# Runs lint (PSScriptAnalyzer) and tests (Pester) the same way locally and in CI.
[CmdletBinding()]
param([switch]$InstallDependencies)

$ErrorActionPreference = 'Stop'
if ($InstallDependencies) {
    Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
    Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser -Force -SkipPublisherCheck
    Install-Module PSScriptAnalyzer -MinimumVersion 1.22.0 -Scope CurrentUser -Force
}

Write-Host '== PSScriptAnalyzer'
$lint = Invoke-ScriptAnalyzer -Path $PSScriptRoot -Recurse -Settings (Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1')
if ($lint) {
    $lint | Format-Table RuleName, Severity, ScriptName, Line, Message -AutoSize | Out-String | Write-Host
    if ($lint | Where-Object Severity -In 'Error', 'Warning') { throw 'PSScriptAnalyzer found errors or warnings.' }
}
Write-Host 'Lint clean.'

Write-Host '== Pester'
$config = New-PesterConfiguration
$config.Run.Path = Join-Path $PSScriptRoot 'tests'
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
$config.TestResult.Enabled = $true
$config.TestResult.OutputPath = Join-Path $PSScriptRoot 'testResults.xml'
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = Join-Path -Path $PSScriptRoot -ChildPath 'src' -AdditionalChildPath 'EntraHygiene', 'EntraHygiene.psm1'
$config.CodeCoverage.OutputPath = Join-Path $PSScriptRoot 'coverage.xml'
Invoke-Pester -Configuration $config
