#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Unit tests: Graph is fully mocked, so no tenant or credentials are needed.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Fake test values only.')]
param()

BeforeAll {
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..' -AdditionalChildPath 'src', 'EntraHygiene', 'EntraHygiene.psd1') -Force
    $script:Now = [datetime]::new(2026, 11, 26, 12, 0, 0, [DateTimeKind]::Utc)

    function Get-TestUser {
        param($Name, $Enabled = $true, $Type = 'Member', $LastSignIn, $Created = '2025-01-01T00:00:00Z')
        [pscustomobject]@{
            id                = "id-$Name"
            displayName       = $Name
            userPrincipalName = "$Name@contoso.test"
            accountEnabled    = $Enabled
            userType          = $Type
            createdDateTime   = $Created
            signInActivity    = if ($LastSignIn) { [pscustomobject]@{ lastSignInDateTime = $LastSignIn } } else { $null }
        }
    }
    function Get-TestDevice {
        param($Name, $LastSync = '2026-11-25T00:00:00Z', $Compliance = 'compliant', $User = 'someone@contoso.test')
        [pscustomobject]@{
            id = "dev-$Name"; deviceName = $Name; operatingSystem = 'Windows'; osVersion = '10.0.26100'
            lastSyncDateTime = $LastSync; complianceState = $Compliance; userPrincipalName = $User
        }
    }
}

Describe 'Get-UserFinding' {
    It 'flags an enabled user inactive longer than the threshold' {
        $u = Get-TestUser -Name 'old' -LastSignIn '2026-07-01T00:00:00Z'
        $r = Get-UserFinding -User @($u) -InactiveDays 90 -Now $script:Now
        $r.Issues | Should -Match 'inactive 148 days'
    }

    It 'ignores an active user with MFA registered' {
        $u = Get-TestUser -Name 'active' -LastSignIn '2026-11-20T00:00:00Z'
        $mfa = [pscustomobject]@{ id = 'id-active'; isMfaRegistered = $true }
        Get-UserFinding -User @($u) -MfaRegistration @($mfa) -Now $script:Now | Should -BeNullOrEmpty
    }

    It 'flags a member without MFA registered' {
        $u = Get-TestUser -Name 'nomfa' -LastSignIn '2026-11-20T00:00:00Z'
        $mfa = [pscustomobject]@{ id = 'id-nomfa'; isMfaRegistered = $false }
        (Get-UserFinding -User @($u) -MfaRegistration @($mfa) -Now $script:Now).Issues | Should -Be 'no MFA registered'
    }

    It 'flags an account older than 30 days that never signed in' {
        $u = Get-TestUser -Name 'ghost' -Created '2026-01-01T00:00:00Z'
        (Get-UserFinding -User @($u) -Now $script:Now).Issues | Should -Be 'never signed in'
    }

    It 'does not flag a brand-new account that has not signed in yet' {
        $u = Get-TestUser -Name 'newhire' -Created '2026-11-20T00:00:00Z'
        Get-UserFinding -User @($u) -Now $script:Now | Should -BeNullOrEmpty
    }

    It 'skips disabled accounts' {
        $u = Get-TestUser -Name 'leaver' -Enabled $false -LastSignIn '2025-01-01T00:00:00Z'
        Get-UserFinding -User @($u) -Now $script:Now | Should -BeNullOrEmpty
    }

    It 'does not apply the MFA rule to guests' {
        $u = Get-TestUser -Name 'guest' -Type 'Guest' -LastSignIn '2026-11-20T00:00:00Z'
        $mfa = [pscustomobject]@{ id = 'id-guest'; isMfaRegistered = $false }
        Get-UserFinding -User @($u) -MfaRegistration @($mfa) -Now $script:Now | Should -BeNullOrEmpty
    }

    It 'accepts an empty user list' {
        Get-UserFinding -User @() -Now $script:Now | Should -BeNullOrEmpty
    }
}

Describe 'Get-DeviceFinding' {
    It 'passes a healthy, recently synced, compliant device' {
        Get-DeviceFinding -Device @(Get-TestDevice -Name 'ok') -Now $script:Now | Should -BeNullOrEmpty
    }

    It 'flags stale, non-compliant and ownerless devices in one finding' {
        $d = Get-TestDevice -Name 'bad' -LastSync '2026-09-01T00:00:00Z' -Compliance 'noncompliant' -User $null
        $r = Get-DeviceFinding -Device @($d) -StaleDays 30 -Now $script:Now
        $r.Issues | Should -Be 'no sync for 86 days; compliance: noncompliant; no primary user'
    }

    It 'flags a device that never synced' {
        $d = Get-TestDevice -Name 'new' -LastSync $null
        (Get-DeviceFinding -Device @($d) -Now $script:Now).Issues | Should -Be 'never synced'
    }
}

Describe 'Invoke-GraphPaged' {
    It 'follows @odata.nextLink and returns all items' {
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            if ($Uri -like '*page2*') { [pscustomobject]@{ value = @(3) } }
            else { [pscustomobject]@{ value = @(1, 2); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?page2' } }
        }
        $r = Invoke-GraphPaged -Token 't' -Path '/v1.0/users'
        $r | Should -Be @(1, 2, 3)
        Should -Invoke -ModuleName EntraHygiene Invoke-RestMethod -Times 2 -Exactly
    }

    It 'retries after HTTP 429 and then succeeds' {
        $script:calls = 0
        Mock -ModuleName EntraHygiene Start-Sleep {}
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            $script:calls++
            if ($script:calls -eq 1) {
                $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]429)
                throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Too Many Requests', $resp)
            }
            [pscustomobject]@{ value = @('ok') }
        }
        Invoke-GraphPaged -Token 't' -Path '/v1.0/users' | Should -Be @('ok')
        Should -Invoke -ModuleName EntraHygiene Start-Sleep -Times 1 -Exactly
    }

    It 'waits for the Retry-After header when Graph sends one' {
        $script:calls = 0
        Mock -ModuleName EntraHygiene Start-Sleep {}
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            $script:calls++
            if ($script:calls -eq 1) {
                $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]429)
                $resp.Headers.RetryAfter = [System.Net.Http.Headers.RetryConditionHeaderValue]::new([timespan]::FromSeconds(7))
                throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Too Many Requests', $resp)
            }
            [pscustomobject]@{ value = @('ok') }
        }
        Invoke-GraphPaged -Token 't' -Path '/v1.0/users' | Should -Be @('ok')
        Should -Invoke -ModuleName EntraHygiene Start-Sleep -ParameterFilter { $Seconds -eq 7 } -Times 1 -Exactly
    }

    It 'gives up after the maximum number of retries' {
        Mock -ModuleName EntraHygiene Start-Sleep {}
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]503)
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Unavailable', $resp)
        }
        { Invoke-GraphPaged -Token 't' -Path '/v1.0/users' -MaxRetries 2 } | Should -Throw '*HTTP 503*'
        Should -Invoke -ModuleName EntraHygiene Start-Sleep -Times 2 -Exactly
    }

    It 'fails with the HTTP status after a non-retryable error' {
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]403)
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Forbidden', $resp)
        }
        { Invoke-GraphPaged -Token 't' -Path '/v1.0/users?$select=id' } | Should -Throw '*HTTP 403*'
    }
}

Describe 'Get-GraphToken' {
    It 'returns the access token' {
        Mock -ModuleName EntraHygiene Invoke-RestMethod { [pscustomobject]@{ access_token = 'abc' } }
        $secret = ConvertTo-SecureString 'not-a-real-secret' -AsPlainText -Force
        Get-GraphToken -TenantId 'tenant' -ClientId 'client' -ClientSecret $secret | Should -Be 'abc'
    }

    It 'fails when the response has no access token' {
        Mock -ModuleName EntraHygiene Invoke-RestMethod { [pscustomobject]@{ token_type = 'Bearer' } }
        $secret = ConvertTo-SecureString 'not-a-real-secret' -AsPlainText -Force
        { Get-GraphToken -TenantId 'tenant' -ClientId 'client' -ClientSecret $secret } | Should -Throw '*access_token*'
    }

    It 'does not leak the client secret in the error message' {
        Mock -ModuleName EntraHygiene Invoke-RestMethod {
            $resp = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]401)
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Unauthorized', $resp)
        }
        $secret = ConvertTo-SecureString 'super-secret-value' -AsPlainText -Force
        $err = { Get-GraphToken -TenantId 'tenant' -ClientId 'client' -ClientSecret $secret } | Should -Throw -PassThru
        $err.Exception.Message | Should -Not -Match 'super-secret-value'
        $err.Exception.Message | Should -Match 'HTTP 401'
    }
}

Describe 'Get-EntraHygieneReport' {
    It 'combines user and device findings from Graph' {
        Mock -ModuleName EntraHygiene Invoke-GraphPaged {
            switch -Wildcard ($Path) {
                '/v1.0/users*' { , @(Get-TestUser -Name 'old' -LastSignIn '2020-01-01T00:00:00Z') }
                '*userRegistrationDetails*' { , @() }
                '*managedDevices*' { , @(Get-TestDevice -Name 'stale' -LastSync '2020-01-01T00:00:00Z') }
            }
        }
        $r = @(Get-EntraHygieneReport -Token 't')
        $r.Type | Should -Be @('User', 'Device')
    }

    It 'skips the device query with -SkipDevices' {
        Mock -ModuleName EntraHygiene Invoke-GraphPaged { , @() }
        Get-EntraHygieneReport -Token 't' -SkipDevices | Out-Null
        Should -Invoke -ModuleName EntraHygiene Invoke-GraphPaged -ParameterFilter { $Path -like '*managedDevices*' } -Times 0 -Exactly
    }
}
