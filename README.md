# entra-hygiene-report

![ci](https://github.com/moinwarind/entra-hygiene-report/actions/workflows/ci.yml/badge.svg)

A small, **read-only** PowerShell module that reports identity and device hygiene in a Microsoft Entra ID / Intune tenant through the **Microsoft Graph REST API**. It finds:

- **Users:** enabled accounts inactive for more than N days, accounts older than 30 days that never signed in, and members without MFA registered (guests are excluded from the MFA rule)
- **Devices (Intune):** devices that haven't synced for more than N days, are not compliant, or have no primary user

It's the kind of check I run by hand during access reviews and fleet clean-ups, turned into tested, reviewable code.

> Run it only against a **test or developer tenant you own**. It sends only `GET` requests and never changes anything.

## Engineering practices

- **Tests:** Pester 5 unit tests with Graph fully mocked, covering paging (`@odata.nextLink`), HTTP 429/503 retry with `Retry-After`, error handling and every hygiene rule. Coverage is about 96%.
- **Lint:** PSScriptAnalyzer runs with no warnings.
- **CI:** GitHub Actions runs `build.ps1` (lint + tests + coverage) on every push and pull request, and uploads the test results.
- **Secrets:** read from environment variables, never stored in code. Error messages never echo the client secret (there's a test for this).
- **Least privilege:** the app registration only needs read-only application permissions (see below).

## Requirements

- PowerShell 7.2 or later (Windows, macOS or Linux)
- A test or developer Microsoft Entra ID tenant with an app registration (see Setup)
- Pester 5.5+ and PSScriptAnalyzer only for development (`./build.ps1 -InstallDependencies` installs them)

## Setup

1. In your test tenant, create an **app registration**. Add these **application** permissions and grant admin consent:

   | Permission | Used for |
   |---|---|
   | `User.Read.All` | users |
   | `AuditLog.Read.All` | `signInActivity` and MFA registration details |
   | `DeviceManagementManagedDevices.Read.All` | Intune managed devices (skip with `-SkipDevices`) |

   `signInActivity` and the MFA registration report need an Entra ID P1 or P2 licence in the tenant.

2. Create a client secret. A certificate or workload identity federation is better for anything long-lived. Provide it through environment variables:

   ```bash
   export ENTRA_TENANT_ID="<tenant-guid>"
   export ENTRA_CLIENT_ID="<app-client-id>"
   export ENTRA_CLIENT_SECRET="<secret>"   # never commit this; use a GitHub Actions secret in CI
   ```

## Usage

```powershell
./scripts/Invoke-EntraHygieneReport.ps1                                     # table in the console
./scripts/Invoke-EntraHygieneReport.ps1 -InactiveDays 60 -Format Csv -OutputPath ./report.csv
./scripts/Invoke-EntraHygieneReport.ps1 -SkipDevices -FailOnFindings        # exit 2 if anything is found
```

Or use the module directly:

```powershell
Import-Module ./src/EntraHygiene/EntraHygiene.psd1
$token = Get-GraphToken -TenantId $env:ENTRA_TENANT_ID -ClientId $env:ENTRA_CLIENT_ID -ClientSecret (Read-Host -AsSecureString)
Get-EntraHygieneReport -Token $token -InactiveDays 90 | Format-Table
```

Example output (fake data):

```
Type   Name            Id                        Kind                 DaysInactive Issues
----   ----            --                        ----                 ------------ ------
Device LAPTOP-0042     6c1f...                   Windows 10.0.26100             86 no sync for 86 days; compliance: noncompliant
User   Test Contractor contractor@contoso.test   Member                        148 inactive 148 days
User   Jane Doe        jane@contoso.test         Member                          5 no MFA registered
```

Reports contain personal data. `*.csv` and `*.json` are git-ignored, so keep them out of source control.

## Development

```powershell
./build.ps1 -InstallDependencies   # installs Pester + PSScriptAnalyzer, then lints and tests
```

Without PowerShell installed locally:

```bash
docker run --rm -v "$PWD":/repo -w /repo mcr.microsoft.com/powershell:7.4-ubuntu-22.04 pwsh -File ./build.ps1 -InstallDependencies
```

## Layout

```
src/EntraHygiene/   module (Graph client with paging and retry, hygiene rules)
scripts/            entry point that reads env vars and writes table/CSV/JSON
tests/              Pester tests (Graph mocked)
build.ps1           lint + tests, same locally and in CI
.github/workflows/  GitHub Actions pipeline
```

## License

MIT
