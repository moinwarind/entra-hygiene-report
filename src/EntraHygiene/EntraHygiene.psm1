#Requires -Version 7.2
<#
    EntraHygiene: read-only identity and device hygiene report for Microsoft Entra ID and Intune,
    using the Microsoft Graph REST API with an app registration (client credentials).

    Read-only by design: the module only issues GET requests. Run it against a test or
    developer tenant you own. Secrets come from environment variables, never from code.
#>

Set-StrictMode -Version Latest
$script:GraphBase = 'https://graph.microsoft.com'

function Get-HttpResponse {
    # Returns the HTTP response behind an error, or $null for network errors without one.
    [CmdletBinding()]
    [OutputType([System.Net.Http.HttpResponseMessage])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $ex = $ErrorRecord.Exception
    if ($ex.PSObject.Properties.Name -contains 'Response') { return $ex.Response }
    return $null
}

function Get-HttpStatus {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $response = Get-HttpResponse -ErrorRecord $ErrorRecord
    if ($response) { return [int]$response.StatusCode }
    return 0
}

function Get-RetryAfterSecond {
    # Seconds from a Retry-After header, or $null when the header is absent.
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    $response = Get-HttpResponse -ErrorRecord $ErrorRecord
    if ($response -and $response.Headers.RetryAfter -and $response.Headers.RetryAfter.Delta) {
        return [int]$response.Headers.RetryAfter.Delta.TotalSeconds
    }
    return $null
}

function Get-GraphToken {
    <#
    .SYNOPSIS
        Gets an app-only access token for Microsoft Graph (OAuth 2.0 client credentials).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$TenantId,
        [Parameter(Mandatory)][string]$ClientId,
        [Parameter(Mandatory)][securestring]$ClientSecret
    )

    $body = @{
        grant_type    = 'client_credentials'
        client_id     = $ClientId
        client_secret = (ConvertFrom-SecureString -SecureString $ClientSecret -AsPlainText)
        scope         = "$script:GraphBase/.default"
    }
    $uri = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token"
    try {
        $response = Invoke-RestMethod -Method Post -Uri $uri -Body $body -ContentType 'application/x-www-form-urlencoded'
    }
    catch {
        # Never echo the request body: it contains the secret.
        throw "Token request failed for tenant $TenantId (HTTP $(Get-HttpStatus -ErrorRecord $_))."
    }
    if (-not $response.access_token) { throw 'Token response did not contain an access_token.' }
    return $response.access_token
}

function Invoke-GraphPaged {
    <#
    .SYNOPSIS
        GETs a Graph collection, following @odata.nextLink and honouring 429 Retry-After.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxRetries = 4
    )

    $headers = @{ Authorization = "Bearer $Token"; ConsistencyLevel = 'eventual' }
    $uri = if ($Path -match '^https://') { $Path } else { "$script:GraphBase$Path" }
    $items = [System.Collections.Generic.List[object]]::new()

    while ($uri) {
        $attempt = 0
        while ($true) {
            try {
                $page = Invoke-RestMethod -Method Get -Uri $uri -Headers $headers
                break
            }
            catch {
                $status = Get-HttpStatus -ErrorRecord $_
                if ($status -in 429, 503, 504 -and $attempt -lt $MaxRetries) {
                    $attempt++
                    $retryAfter = Get-RetryAfterSecond -ErrorRecord $_
                    $wait = if ($retryAfter) { $retryAfter } else { [int][math]::Pow(2, $attempt) }
                    Write-Verbose "Graph returned $status, retry $attempt in $wait s"
                    Start-Sleep -Seconds $wait
                    continue
                }
                throw "Graph GET $($uri.Split('?')[0]) failed (HTTP $status)."
            }
        }
        if ($page.PSObject.Properties.Name -contains 'value') {
            foreach ($item in $page.value) { $items.Add($item) }
        }
        $uri = if ($page.PSObject.Properties.Name -contains '@odata.nextLink') { $page.'@odata.nextLink' } else { $null }
    }
    return , $items.ToArray()
}

function Get-DaysSince {
    [CmdletBinding()]
    [OutputType([int])]
    param([AllowNull()][object]$Date, [datetime]$Now = (Get-Date).ToUniversalTime())
    if (-not $Date) { return $null }
    return [int][math]::Floor(($Now - ([datetime]$Date).ToUniversalTime()).TotalDays)
}

function Get-UserFinding {
    <#
    .SYNOPSIS
        Turns raw Graph users (+ MFA registration details) into hygiene findings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$User,
        [AllowEmptyCollection()][object[]]$MfaRegistration = @(),
        [int]$InactiveDays = 90,
        [datetime]$Now = (Get-Date).ToUniversalTime()
    )

    $mfaById = @{}
    foreach ($r in $MfaRegistration) { $mfaById[$r.id] = $r }

    foreach ($u in $User) {
        if (-not $u.accountEnabled) { continue }

        $lastSignIn = $null
        if ($u.PSObject.Properties.Name -contains 'signInActivity' -and $u.signInActivity) {
            $lastSignIn = $u.signInActivity.lastSignInDateTime
        }
        $daysInactive = Get-DaysSince -Date $lastSignIn -Now $Now
        $ageDays = Get-DaysSince -Date $u.createdDateTime -Now $Now
        $issues = [System.Collections.Generic.List[string]]::new()

        if ($null -eq $daysInactive) {
            if ($null -ne $ageDays -and $ageDays -gt 30) { $issues.Add('never signed in') }
        }
        elseif ($daysInactive -gt $InactiveDays) {
            $issues.Add("inactive $daysInactive days")
        }
        if ($u.userType -eq 'Member' -and $mfaById.ContainsKey($u.id) -and -not $mfaById[$u.id].isMfaRegistered) {
            $issues.Add('no MFA registered')
        }

        if ($issues.Count -gt 0) {
            [pscustomobject]@{
                Type        = 'User'
                Name        = $u.displayName
                Id          = $u.userPrincipalName
                Kind        = $u.userType
                LastSeen    = $lastSignIn
                DaysInactive = $daysInactive
                Issues      = $issues -join '; '
            }
        }
    }
}

function Get-DeviceFinding {
    <#
    .SYNOPSIS
        Turns raw Intune managed devices into hygiene findings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Device,
        [int]$StaleDays = 30,
        [datetime]$Now = (Get-Date).ToUniversalTime()
    )

    foreach ($d in $Device) {
        $daysSinceSync = Get-DaysSince -Date $d.lastSyncDateTime -Now $Now
        $issues = [System.Collections.Generic.List[string]]::new()

        if ($null -eq $daysSinceSync) { $issues.Add('never synced') }
        elseif ($daysSinceSync -gt $StaleDays) { $issues.Add("no sync for $daysSinceSync days") }
        if ($d.complianceState -and $d.complianceState -ne 'compliant') { $issues.Add("compliance: $($d.complianceState)") }
        if (-not $d.userPrincipalName) { $issues.Add('no primary user') }

        if ($issues.Count -gt 0) {
            [pscustomobject]@{
                Type         = 'Device'
                Name         = $d.deviceName
                Id           = $d.id
                Kind         = "$($d.operatingSystem) $($d.osVersion)".Trim()
                LastSeen     = $d.lastSyncDateTime
                DaysInactive = $daysSinceSync
                Issues       = $issues -join '; '
            }
        }
    }
}

function Get-EntraHygieneReport {
    <#
    .SYNOPSIS
        Collects users, MFA registration and Intune devices from Graph and returns findings.
    .EXAMPLE
        Get-EntraHygieneReport -Token $token -InactiveDays 60 | Export-Csv report.csv
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Token,
        [int]$InactiveDays = 90,
        [int]$StaleDeviceDays = 30,
        [switch]$SkipDevices
    )

    $userSelect = 'id,displayName,userPrincipalName,accountEnabled,userType,createdDateTime,signInActivity'
    $users = Invoke-GraphPaged -Token $Token -Path "/v1.0/users?`$select=$userSelect&`$top=999"
    $mfa = Invoke-GraphPaged -Token $Token -Path '/v1.0/reports/authenticationMethods/userRegistrationDetails?$top=999'
    Get-UserFinding -User $users -MfaRegistration $mfa -InactiveDays $InactiveDays

    if (-not $SkipDevices) {
        $deviceSelect = 'id,deviceName,operatingSystem,osVersion,lastSyncDateTime,complianceState,userPrincipalName'
        $devices = Invoke-GraphPaged -Token $Token -Path "/v1.0/deviceManagement/managedDevices?`$select=$deviceSelect"
        Get-DeviceFinding -Device $devices -StaleDays $StaleDeviceDays
    }
}

Export-ModuleMember -Function Get-GraphToken, Invoke-GraphPaged, Get-UserFinding, Get-DeviceFinding, Get-EntraHygieneReport
