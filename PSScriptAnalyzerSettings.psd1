@{
    Severity     = @('Error', 'Warning', 'Information')
    ExcludeRules = @(
        # Write-Host is used intentionally for build output in build.ps1.
        'PSAvoidUsingWriteHost'
    )
}
