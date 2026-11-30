# Cheat sheet

Run from the repo folder, signed in with an admin account.

**Rule:** run with `-WhatIf` first, read the plan, then run the same line again without `-WhatIf`.

- Users synced from AD: `Hybrid\`. Cloud-only users: `Cloud\`.
- Wrong one? It stops with "is synced from AD" or "is cloud-only" before changing anything.
- More examples per script: `Get-Help .\Cloud\Disable-CloudLeaver.ps1 -Full`

## Setup (once)
```powershell
git clone --branch v1.10.0 --depth 1 https://github.com/Hawkode/entra-iam-automation.git C:\Tools\entra-iam-automation
cd C:\Tools\entra-iam-automation
.\Setup\New-IamConfig.ps1 -WhatIf   # gathers the values, writes nothing
.\Setup\Install-IamAutomation.ps1   # Graph modules, unblock, event source; -ConsolePath adds the console shortcut
.\Setup\New-IamConfig.ps1           # writes config.local.psd1 after you confirm
.\Setup\New-IamAppRegistration.ps1 -OperatorGroup 'IAM Operators' -WhatIf   # own app for a team of operators
.\Setup\Register-IamEventSource.ps1        # as admin, once per machine: audit copy in the event log
.\Setup\Set-IamSignature.ps1 -Path C:\Tools\entra-iam-automation -Thumbprint <cert thumbprint>   # only where AllSigned applies
```

## Cloud-only users
```powershell
.\Cloud\New-CloudJoiner.ps1 -GivenName Jane -Surname Doe -Department Finance -JobTitle 'Accounts Assistant' -Manager john.smith@contoso.com -WhatIf
.\Cloud\Move-CloudUser.ps1 -UserPrincipalName jane.doe@contoso.com -Department HR -JobTitle 'HR Assistant' -Manager sarah.jones@contoso.com -WhatIf
.\Cloud\Disable-CloudLeaver.ps1 -UserPrincipalName jane.doe@contoso.com -RemoveAuthMethods -ConvertMailbox -WhatIf
```

## Hybrid users (synced from AD)
```powershell
.\Hybrid\New-HybridJoiner.ps1 -GivenName Jane -Surname Doe -Department Finance -JobTitle 'Accounts Assistant' -Manager john.smith@contoso.com -WhatIf
.\Hybrid\Move-HybridUser.ps1 -UserPrincipalName jane.doe@contoso.com -Department HR -JobTitle 'HR Assistant' -Manager sarah.jones@contoso.com -WhatIf
.\Hybrid\Disable-HybridLeaver.ps1 -UserPrincipalName jane.doe@contoso.com -Ticket INC12345 -RemoveAuthMethods -ConvertMailbox -WhatIf
```

## Many users at once (cloud and hybrid in one file)
```powershell
.\Batch\Invoke-BatchMove.ps1 -CsvPath .\movers.csv -Ticket CHG1042 -WhatIf   # preview every row, results CSV in output\
.\Batch\Invoke-BatchMove.ps1 -CsvPath .\movers.csv -Ticket CHG1042           # move, one sync for the hybrid rows
.\Cloud\New-CloudJoiner.ps1 -CsvPath .\joiners.csv -WhatIf                     # joiners from CSV (Hybrid\New-HybridJoiner.ps1 the same)
```
- Columns: `UserPrincipalName,Department,JobTitle,Manager`. Synced users: their AD UPN. At most `BatchMaxUsers` rows (default 50).

```powershell
.\Batch\Invoke-BatchLeaver.ps1 -CsvPath .\leavers.csv -WhatIf                 # preview every leaver
.\Batch\Invoke-BatchLeaver.ps1 -CsvPath .\leavers.csv -ExpectedCount 3        # offboard, one user at a time, each in full
```
- Columns: `UserPrincipalName,Ticket` (a ticket on every row). At most `BatchMaxLeavers` rows (default 10). Mailbox conversion: one at a time.

## Reports (read-only, no -WhatIf)
```powershell
.\Reports\Get-MfaRegistration.ps1
.\Reports\Get-StaleAccounts.ps1 -StaleDays 90
.\Reports\Get-StandingAdmins.ps1 -PrivilegedOnly
.\Reports\Get-RiskyAppPermissions.ps1
.\Reports\Get-ManagerCoverage.ps1
.\Reports\Get-UnusedLicences.ps1 -InactiveDays 60
.\Reports\Get-AppCredentialExpiry.ps1 -Days 30
.\Reports\Get-GroupOwnerCoverage.ps1 -MinOwners 2
.\Reports\Get-AdHygiene.ps1 -StaleDays 90            # hybrid: domain-joined machine with RSAT
```

## Access review (quarterly)
```powershell
.\Governance\Get-AccessReviewExtract.ps1 -GroupName 'Finance Share', 'Payroll App' -Campaign Q4-2026
.\Governance\Invoke-AccessReviewDecisions.ps1 -Campaign Q4-2026 -StatusOnly
.\Governance\Invoke-AccessReviewDecisions.ps1 -Campaign Q4-2026 -Ticket CHG12345 -WhatIf
```

## Extras
Add to the lines above when needed.

| Add | To | Does |
|---|---|---|
| `-AutoReplyMessage 'Jane has left. Contact finance@contoso.com.'` | Leavers, with `-ConvertMailbox` | Auto-reply on the shared mailbox |
| `-HideFromGal` | Leavers (cloud: with `-ConvertMailbox`) | Hides from the address list |
| `-DelegateTo team.lead@contoso.com` | Leavers, with `-ConvertMailbox` | Someone other than the manager gets Full Access |
| `-NoDelegate` | Leavers, with `-ConvertMailbox` | Nobody gets access |
| `-KeepLicense` | Leavers | Keeps the licence |
| `-CsvPath .\joiners.local.csv` | Joiners, instead of the name parameters | Many joiners at once. Columns: GivenName, Surname, Department, JobTitle, Manager |
| `-SkipLicense` | Joiners | No licence (group-based licensing) |
| `-ResumeUserPrincipalName jane.doe@contoso.com` | Hybrid joiner, on its own | Finishes usage location and licence after a slow sync |
| `-IncludeOnPrem` | `Get-StaleAccounts` | Also checks AD last logon |
| `-IncludeGuests` | `Get-MfaRegistration`, `Get-ManagerCoverage` | Includes guests |
| `-MinimumRisk Low` | `Get-RiskyAppPermissions` | Shows lower-risk apps too |
| `-AllAssignedGroups` | `Get-AccessReviewExtract`, instead of `-GroupName` | Every assigned security and Microsoft 365 group |
| `-IncludeSignIn` | `Get-AccessReviewExtract` | Last sign-in and inactive flag (P1) |
| `-All` | `Get-GroupOwnerCoverage` | Lists groups that are fine too |
| `-SearchBase 'OU=Workstations,DC=contoso,DC=local'` | `Get-AdHygiene` | One OU instead of the whole domain |
| `-IncludeDisabled` | `Get-AdHygiene` | Disabled accounts and computers too |

Tenant, domain, licence, departments, OUs and the sync server live in `config.local.psd1`. Never edit a script for one run.

## Habits
- **Movers:** always give the new manager with `-Manager`. To change only the manager, keep the current department.
- **Mailbox access:** check who gets it in the leaver plan before pressing `Y`. It usually needs HR approval.
- **Departments** must match `AllowedDepartments` (cloud) or a key of `DepartmentOUs` (hybrid) exactly.
- **Temporary passwords** show once. Send them through a one-time secret link, not email or chat.
- **Output:** CSVs and the log in `output\` contain UPNs. Delete them once reviewed.
- **Consent prompt:** accept for yourself only. Never tick "Consent on behalf of your organization".
