# Entra IAM Automation

[![ci](https://github.com/Hawkode/entra-iam-automation/actions/workflows/ci.yml/badge.svg)](https://github.com/Hawkode/entra-iam-automation/actions/workflows/ci.yml)

PowerShell (Microsoft Graph SDK) scripts for identity lifecycle and security reporting in Microsoft Entra ID.
Companion to [IAM Lab in Microsoft Entra ID](https://hawkode.github.io/projects/entra-iam-lab/).

> **Test in a non-production tenant first.** The lifecycle scripts create, change and disable accounts.

| Folder | Contents |
|---|---|
| `Cloud/` | Joiner, mover, leaver for cloud-only users |
| `Hybrid/` | Joiner, mover, leaver for users synced from AD DS (AD first, then Entra Connect sync, then Graph) |
| `Reports/` | Read-only security reports, same in cloud-only and hybrid tenants. `Get-AdHygiene` reads AD only |
| `Batch/` | `Invoke-BatchMove.ps1`: moves many users from one CSV, cloud-only and synced users in the same file, one sync for the batch. `Invoke-BatchLeaver.ps1`: offboards up to `BatchMaxLeavers` users from one CSV, a ticket per row, each user offboarded in full |
| `Governance/` | Access review campaigns: extract per reviewer, then apply the decisions with evidence |
| `Setup/` | `New-IamConfig.ps1`: builds `config.local.psd1` from what the tenant and AD already know. `New-IamAppRegistration.ps1`: your own app registration for sign-in (recommended for teams). `Register-IamEventSource.ps1`: the event log source for the audit record. `Install-IamAutomation.ps1`: sets up a machine. `Set-IamSignature.ps1`: signs the scripts for `AllSigned` |
| `Shared/` | Common module used by every script |
| `samples/` | Example input files (fake names only) |

## Requirements
- PowerShell 7. The Microsoft Graph SDK (2.34 and later) cannot sign in on Windows PowerShell 5.1, so every script that signs in stops there before it changes anything.
- Microsoft Graph PowerShell SDK: only the submodules the scripts use, all at one version. `Setup\Install-IamAutomation.ps1` installs them (step 2 below).
- For the leavers' `-ConvertMailbox` only: ExchangeOnlineManagement (`Install-IamAutomation.ps1 -IncludeExchange`).
- An admin account with the Entra role each script needs (User Administrator for the lifecycle scripts).
- Licences: lifecycle scripts, `Get-RiskyAppPermissions`, `Get-AppCredentialExpiry`, `Get-ManagerCoverage`, `Get-GroupOwnerCoverage` and the access review scripts work on Entra ID Free (`-IncludeSignIn` needs P1). `Get-StaleAccounts` and `Get-MfaRegistration` need P1. `Get-UnusedLicences` runs on Free but flags only disabled accounts without P1, or when run by a role that cannot read sign-in data. PIM data in `Get-StandingAdmins` needs P2. `Get-AdHygiene` reads AD and needs no Entra licence.
- **Design requirement for the mover and leaver:** access is granted through dynamic groups keyed on the `department` attribute (dynamic groups need P1). Without that design the scripts still run, but changing the department moves no access.

## Use it in your own tenant
1. Get the latest tagged release, not `main`. Replace `v1.10.0` with the newest tag on the Releases page. Keep the folder out of OneDrive and other synced folders (see [Output and logs](#output-and-logs)).
   ```powershell
   git clone --branch v1.10.0 --depth 1 https://github.com/Hawkode/entra-iam-automation.git C:\Tools\entra-iam-automation
   ```
   No Git? Download **Source code (zip)** from the release page, extract it, then run `Get-ChildItem -Recurse -File | Unblock-File` in the folder. Windows marks files from a downloaded zip as coming from the internet, and the `RemoteSigned` execution policy blocks them.
2. Set up the machine: Graph modules (one version, only the ones the scripts use), unblocked files, the event log source when elevated, and with `-ConsolePath` a Start menu shortcut for the IAM console. It shows the plan and asks once:
   ```powershell
   .\Setup\Install-IamAutomation.ps1 -WhatIf
   .\Setup\Install-IamAutomation.ps1                     # or -Scope AllUsers, elevated, on a shared jump box
   ```
   Open PowerShell 7 directly from Start, not by typing `pwsh` in Windows PowerShell: a pwsh started from Windows PowerShell also sees modules installed for 5.1, which the console shortcut does not. If Documents is in OneDrive, use `-Scope AllUsers` (elevated), so hundreds of MB of modules stay out of OneDrive. Close other PowerShell windows first: a module in use cannot be replaced, and the installer then reports it as NOT installed.
3. Build `config.local.psd1` with the setup script. It signs in read-only, finds what Entra ID, AD and Entra Connect already know, asks only for the rest, and shows the result before it writes anything. Run it on the machine you will run the scripts from: on a domain-joined machine with RSAT it fills the hybrid keys too.
   ```powershell
   .\Setup\New-IamConfig.ps1 -WhatIf   # shows the file it would write
   .\Setup\New-IamConfig.ps1
   ```
   Or copy `config.example.psd1` to `config.local.psd1` and replace every example value by hand (reference below). `config.local.psd1` is gitignored. Scripts refuse to run while a value they need is empty or still holds an example value.
4. Run a read-only report first. It proves sign-in, consent and the module work in your tenant:
   ```powershell
   .\Reports\Get-RiskyAppPermissions.ps1
   ```
5. Run lifecycle scripts with `-WhatIf`, then for real on a test user, then in normal use.

The same steps in order, with Conditional Access, signing, upgrades and recovery: [Admin runbook](docs/ADMIN-RUNBOOK.md).

**Hybrid tenants (users synced from AD DS):** use the `Hybrid/` lifecycle scripts. The `Cloud/` scripts refuse synced users by design, and the `Hybrid/` scripts refuse cloud-only users. See [Hybrid lifecycle](#hybrid-lifecycle) for the extra requirements.

**Consent:** without `GraphClientId`, the first run of each script asks you to consent to *Microsoft Graph Command Line Tools* for the scopes it needs. Consent for yourself only. Do **not** tick "Consent on behalf of your organization", which grants those scopes to every user who runs Graph PowerShell in the tenant. Scripts use delegated sign-in only: no secrets, no certificates, no application permissions.

**More than one operator? Use your own app registration.** A non-admin operator cannot consent to these scopes ("Need admin approval"). `Setup\New-IamAppRegistration.ps1` creates a single-tenant public client app with only the scopes these scripts use (`Get-IamGraphAppScope`), grants admin consent once, turns on **Assignment required** so only the operators you name can sign in through it, and writes `GraphClientId` to `config.local.psd1`. Every script and the IAM console then sign in through it. Needs Global Administrator or Privileged Role Administrator, once:
```powershell
.\Setup\New-IamAppRegistration.ps1 -OperatorGroup 'IAM Operators' -WhatIf
.\Setup\New-IamAppRegistration.ps1 -OperatorGroup 'IAM Operators'
```
Assigning a group needs Entra ID P1. Without it, name the operators with `-OperatorUpn`.

**Conditional Access for the operators, not the app.** Conditional Access cannot target a public client app (error 1034, `PublicClientsAreUnsupported`): it judges the resource signed in to, Microsoft Graph, not the tool. So aim the policy at the people: include the operator group and the admin roles they hold, exclude the break-glass accounts, target all resources, and require phishing-resistant MFA, a compliant or hybrid-joined device, and a short sign-in frequency (for example 4 hours). Start in report-only and check the sign-in logs before turning it on.

### Before you run it in production
- **Approval:** get written approval before the first run, including read-only reports. They read directory data and write it to CSV.
- **Consent blocked?** If the consent prompt asks for admin approval, or only offers to consent for the whole organisation, stop. Do not grant tenant-wide consent to Microsoft Graph Command Line Tools. Ask a Global Administrator or Privileged Role Administrator to run `Setup\New-IamAppRegistration.ps1` instead: consent then covers only this tool and its assigned operators.
- **Execution policy:** check with `Get-ExecutionPolicy -List`. If Group Policy enforces `AllSigned`, sign the scripts with your organisation's code-signing certificate rather than loosening the policy.
- **Accounts:** run the Graph scripts with a dedicated cloud-only admin account. Hybrid scripts also need an on-prem account with delegated rights on the target OUs. Do not use Domain Admin from a workstation.
- **Departments:** `AllowedDepartments` must match the values already in your directory exactly. List them first:
  ```powershell
  Connect-MgGraph -TenantId '<your-tenant-id>' -Scopes 'User.Read.All' -NoWelcome
  Get-MgUser -All -Property Department | Group-Object Department | Sort-Object Count -Descending | Select-Object Count, Name
  ```

### Config reference
`Setup\New-IamConfig.ps1` reads `TenantId`, `UsageLocation`, `DefaultDomain`, `LicenseSkuPartNumber` and `UpnFormat` from the tenant, and `DepartmentOUs`, `LeaversOU`, `EntraConnectServer` and `LeaversOUInSyncScope` from AD and Entra Connect. It suggests `AllowedDepartments` (departments in use), `ReviewFallbackUpn` and `BreakGlassUpns` (Global Administrators excluded from every enabled Conditional Access policy that would cover them) for you to check. `LeaversOUInSyncScope` becomes `$true` only when the Entra Connect OU filtering shows `LeaversOU` in scope and you confirm.

| Key | Used by | Value |
|---|---|---|
| `TenantId` | All | Tenant ID (Entra admin center > Overview) |
| `GraphClientId` | All (optional) | Application (client) ID of your own app registration (`Setup\New-IamAppRegistration.ps1`). Empty: Microsoft Graph Command Line Tools |
| `DefaultDomain` | Joiner | Domain new UPNs are created in |
| `UpnFormat` | Joiner | UPN prefix pattern. Tokens `{given}`, `{surname}`, `{g}`, `{s}`. Default `{given}.{surname}` |
| `UsageLocation` | Joiner | Two-letter country code, e.g. `GB` |
| `LicenseSkuPartNumber` | Joiner | SKU to assign (`Get-MgSubscribedSku`). Not needed with `-SkipLicense` |
| `StaleDays` | Stale accounts, unused licences | Days without sign-in before an account is flagged |
| `BreakGlassUpns` | Leaver, reports | Emergency access accounts. The leaver refuses to touch them. `Get-MfaRegistration` flags them without phishing-resistant MFA, the other reports mark them as expected |
| `AllowedDepartments` | Joiner, mover | Exact department names your dynamic groups key on |
| `BatchMaxUsers` | Joiner CSV, batch move (optional) | Most users one CSV may hold. Default 50, allowed 1 to 500. A bigger job goes in several files |
| `BatchMaxLeavers` | Batch leaver (optional) | Most leavers one CSV may hold. Default 10, allowed 1 to 50 |
| `DepartmentOUs` | Hybrid joiner, mover | Department name to OU. The keys are the allowed departments in hybrid scripts |
| `LeaversOU` | Hybrid leaver | OU for disabled leavers. Check its sync scope first (see below) |
| `EntraConnectServer` | Hybrid | Active Entra Connect server (not staging) |
| `ProtectedAdGroups` | Hybrid leaver, mover | AD groups never removed or listed. Default `Domain Users` |
| `ReviewFallbackUpn` | Access review extract | Reviewer for groups with no enabled owner, and for rows where the owner would review their own access |
| `LeaversOUInSyncScope` | Hybrid leaver with `-ConvertMailbox` | `$true` only after checking that `LeaversOU` is inside the Entra Connect sync scope (see below) |

## Cloud lifecycle
| Script | Does | Graph scopes |
|---|---|---|
| `New-CloudJoiner.ps1` | Creates users (single or CSV), sets department and usage location, assigns the licence | `User.ReadWrite.All`, `LicenseAssignment.Read.All` |
| `Move-CloudUser.ps1` | Changes department so dynamic groups re-scope access, lists assigned groups and roles that do not move | `User.ReadWrite.All`, `GroupMember.Read.All`, `RoleManagement.Read.Directory` |
| `Disable-CloudLeaver.ps1` | Disables, resets the password to a random value, revokes sessions, removes assigned groups and direct licences, clears department. Lists the user's devices and the OneDrive handover for a person. Options below | `User.ReadWrite.All`, `User-PasswordProfile.ReadWrite.All`, `GroupMember.ReadWrite.All`, `RoleManagement.Read.Directory`, `Directory.Read.All` |

Both joiners take `-Manager <upn>` (or a `Manager` CSV column), and `-PassThru` to return the results with the temporary password as objects instead of a table, for a GUI or another script. Both movers take `-Manager` too, and warn when the department changes but the manager does not. Both leavers take `-PassThru` too: the plan and manual items under `-WhatIf`, the CSV row with the plan, manual items and CSV path after a run. Both movers also take `-PassThru`: one result object (plan, before and after, review items, CSV path, and for hybrid the OU and sync result) instead of the table, also under `-WhatIf`. The leavers use the manager to hand over the mailbox.

## Hybrid lifecycle
| Script | Does | Graph scopes |
|---|---|---|
| `New-HybridJoiner.ps1` | Creates the user in AD in the department's OU, runs a delta sync, waits for the user in Entra ID, sets usage location and assigns the licence. `-ResumeUserPrincipalName` finishes the cloud steps later if the sync is slow | `User.ReadWrite.All`, `LicenseAssignment.Read.All`, `User.Read` |
| `Move-HybridUser.ps1` | Changes department and title in AD, moves the account to the new department's OU, syncs. Lists AD groups, cloud-only groups and roles that do not move | `User.Read.All`, `GroupMember.Read.All`, `RoleManagement.Read.Directory` (read-only) |
| `Disable-HybridLeaver.ps1` | Disables and resets the password in AD, records and removes AD groups, clears department, stamps the description with date, ticket and operator, moves to `LeaversOU`, syncs, waits for the cloud account to show as disabled, then revokes sessions and removes cloud groups and direct licences. Lists the user's devices and the OneDrive handover for a person | `User.ReadWrite.All`, `GroupMember.ReadWrite.All`, `RoleManagement.Read.Directory`, `Directory.Read.All` |

### Hybrid requirements
- RSAT Active Directory module on the machine you run from (Windows 11: Settings > System > Optional features).
- An on-prem account with delegated rights on the OUs in `DepartmentOUs` and `LeaversOU`: create, edit, move, disable and reset password on users, and remove members from their groups. Not Domain Admin.
- WinRM to `EntraConnectServer`, and membership of `ADSyncOperators` (or local admin) on it.
- `DefaultDomain` must be a UPN suffix in AD (AD Domains and Trusts) and a verified domain in Entra ID. The joiner checks both before it creates anything. The AD DNS root (for example `contoso.local`) passes the AD check but is usually not verified, and users would sync as `@<tenant>.onmicrosoft.com`.
- The mover and leaver find the cloud account through the source anchor (`mS-DS-ConsistencyGuid`, or `objectGUID` if it is empty), not the UPN, so they work when the AD and cloud UPNs differ. A custom source anchor (for example `employeeID`) is not supported.
- PowerShell 7. The ADSync module on the Entra Connect server only loads in Windows PowerShell 5.1, which is why the scripts start the sync with `Invoke-Command`.

### Check the Leavers OU sync scope first
On the Entra Connect server: Microsoft Entra Connect > **Configure** > **Customize synchronization options** > **Domain and OU filtering**. Read the setting, then **Cancel**.
- **Leavers OU inside the scope:** the cloud account stays, disabled. The leaver revokes sessions and removes licences.
- **Leavers OU outside the scope:** the sync **deletes** the cloud account (Deleted users, 30 days) and **soft-deletes its mailbox**. The leaver detects this and skips the cloud steps. `-ConvertMailbox` refuses to run in this setup (`LeaversOUInSyncScope = $false`): if the mailbox has to be kept, convert it by hand before running the leaver.

The same applies to the mover: if a department OU is outside the scope, moving a user into it deletes their cloud account. The mover checks after the sync and reports it.

## Leaver options (cloud and hybrid)
| Option | Does | Needs |
|---|---|---|
| `-RemoveAuthMethods` | Removes every registered MFA method (Authenticator, phone, FIDO2, OATH, Windows Hello, TAP, email). Two passes, because Graph only removes the default method once it is the last one | `UserAuthenticationMethod.ReadWrite.All` (Critical, requested only with this switch) and Authentication Administrator |
| `-ConvertMailbox` | Converts the mailbox to shared before the licence goes. Gives Full Access to the manager by default | `ExchangeOnlineManagement` and Exchange Recipient Management |
| `-DelegateTo <upn>` / `-NoDelegate` | Someone other than the manager gets access, or nobody does | `-ConvertMailbox` |
| `-AutoReplyMessage '<text>'` | Sets an automatic reply on the shared mailbox | `-ConvertMailbox` |
| `-HideFromGal` | Hides from the address list. Cloud: on the mailbox. Hybrid: in AD (`msExchHideFromAddressLists`), only if the Exchange schema is in AD | Cloud: `-ConvertMailbox` |

- **The licence stays automatically** if the shared mailbox still needs one: over 50 GB, litigation hold or an active archive. If conversion fails, the licence stays too.
- **Without `-ConvertMailbox`**, the plan warns when a licensed mailbox would be deleted 30 days after the licence goes.
- **Hybrid order:** the mailbox is converted first, before any AD change, and only when `LeaversOUInSyncScope = $true`. A shared mailbox belongs to its user object: if the sync deletes the cloud account, the mailbox goes with it.
- **Mailbox access is personal data.** Access to a leaver's mailbox usually needs HR approval. Agree the "manager gets Full Access" default as policy, or name the person with `-DelegateTo`.
- **On-prem Exchange:** if an on-prem Exchange server still manages recipients, also run `Set-RemoteMailbox -Type Shared` on-prem.

## Batch moves (cloud and hybrid)
`Batch\Invoke-BatchMove.ps1 -CsvPath <file> -Ticket <ref>` moves many users at once, for a reorganisation or a renamed department. Columns: `UserPrincipalName`, `Department`, and optionally `JobTitle` and `Manager` (sample: `samples\movers.example.csv`). Synced users go in with their AD UPN.

1. Checks the whole file before signing in: columns, UPN format, no UPN twice, at most `BatchMaxUsers` rows.
2. Finds where each user lives: an AD user goes to `Move-HybridUser.ps1`, a cloud-only user to `Move-CloudUser.ps1`. One file can hold both.
3. Previews every row with its mover. One blocked row (user not found, department not allowed, manager disabled, synced user without the AD module) stops the batch before anything changes.
4. Moves every row. Hybrid rows change AD only (`-SkipSync`), then one delta sync runs for all of them and each user is checked in Entra ID.
5. Writes `BatchMove-*.csv` (one line per row: source, status, plan, sync result, error) and one `BatchMoveReview-*.csv` with the groups and roles that do not follow the move, for the new managers.

A row that fails during the move is recorded and the batch carries on. With `-WhatIf` it stops after the preview. Hybrid rows need a domain-joined machine with RSAT and the hybrid config keys. Same Graph scopes and roles as the two movers.

## Batch leavers (cloud and hybrid)
`Batch\Invoke-BatchLeaver.ps1 -CsvPath <file>` offboards several leavers, for a site closure or a group leaving the same day. Columns: `UserPrincipalName` and `Ticket`, both on every row (sample: `samples\leavers.example.csv`). Synced users go in with their AD UPN.

1. Checks the whole file before signing in: columns, UPN format, a ticket on every row, no UPN twice, at most `BatchMaxLeavers` rows (default 10).
2. Finds where each user lives and previews every row with its leaver (`-WhatIf`). The leavers' own refusals apply per row: break-glass accounts, your own account, AD protected accounts. One blocked row stops the batch before anything changes.
3. A real run needs `-ExpectedCount`: the number of users you expect to offboard. It must match the preview, or nothing changes.
4. Offboards the users one after another, **each in full**: a hybrid leaver runs its AD steps, sync and Entra steps before the next user starts. A stop halfway never leaves a user disabled in AD but still signed in to the cloud. A row that fails is recorded, and the batch carries on so the others lose access.
5. Writes `BatchLeaver-*.csv` (one line per row: source, ticket, status, plan, manual follow-up, the leaver's own CSV, error). Each user also gets the leaver's own CSV and audit lines.

`-KeepLicense` and `-RemoveAuthMethods` apply to the whole batch. Mailbox conversion is not part of the batch: offboard those users one at a time with `-ConvertMailbox`.

## Safety controls
- **Config check:** every script validates the config values it needs before signing in.
- **Sync guard:** Cloud scripts stop on users synced from AD. Hybrid scripts stop on cloud-only users, and on synced users they cannot match by source anchor.
- **Soft-match guard:** the hybrid joiner stops if the UPN already exists in Entra ID, because Entra Connect would match the new AD account onto that cloud account and take it over.
- **Department allowlist:** departments must match `AllowedDepartments` (cloud) or a key of `DepartmentOUs` (hybrid), so a typo cannot create a user outside every dynamic group.
- **Validate first:** the joiner checks every row, UPN and manager before creating anything. One bad row, nothing created. The mover checks the new manager before changing anything.
- **Batches:** at most `BatchMaxUsers` users per CSV (default 50), and `BatchMaxLeavers` for leavers (default 10). Batches preview every row first and change nothing if one row is blocked. The batch move needs a ticket, the batch leaver a ticket on every row and `-ExpectedCount`.
- **`-WhatIf`** on every script that changes something.
- **Leavers:** list the full plan, then ask for confirmation once. Refuse break-glass accounts and the signed-in admin. The hybrid leaver also refuses AD protected accounts (`adminCount = 1`, members of Domain Admins and similar), which need a Tier 0 admin.
- **Hybrid leaver order:** sessions are revoked only after Entra ID shows the account as disabled. Before that, with password hash sync, the old password still works in the cloud.
- **Not automated on purpose:** removing directory roles (would need `RoleManagement.ReadWrite.Directory`). Reported for manual action instead.
- **Critical scopes only on request:** `UserAuthenticationMethod.ReadWrite.All` is requested only when `-RemoveAuthMethods` is used. An own app registration (`GraphClientId`) is consented for it up front, because its operators cannot consent themselves: the Entra role (Authentication Administrator) is then the only gate, so keep the app's assignment list short.
- **Temporary passwords** are shown once in the console and never logged or written to CSV.

## Reports
| Script | Finds | Graph scopes | Licence |
|---|---|---|---|
| `Get-RiskyAppPermissions.ps1` | Apps with high-risk Graph permissions and whether they hold a credential. Always shows tenant-wide (all users) delegated grants | `Application.Read.All`, `DelegatedPermissionGrant.Read.All` | Free |
| `Get-StandingAdmins.ps1` | Permanent privileged role holders, PIM eligible vs active | `RoleManagement.Read.Directory`, `Directory.Read.All` | P2 for PIM data, falls back without |
| `Get-StaleAccounts.ps1` | Enabled accounts with no recent sign-in, or none ever | `User.Read.All`, `AuditLog.Read.All` | P1 or P2 |
| `Get-MfaRegistration.ps1` | Users with no MFA, only weak methods (SMS, voice, email), admins and break-glass accounts without a phishing-resistant method | `AuditLog.Read.All` (role: Reports Reader) | P1 or P2 |
| `Get-ManagerCoverage.ps1` | Enabled users with no manager or a disabled manager. The leavers' mailbox handover depends on it | `User.Read.All` | Free |
| `Get-UnusedLicences.ps1` | Licences on disabled accounts and on enabled accounts with no sign-in for `-InactiveDays` (default `StaleDays`), direct or group-assigned, with a summary per licence: unused and free | `User.Read.All`, `AuditLog.Read.All`, `LicenseAssignment.Read.All` | Free for disabled accounts, P1 for inactive |
| `Get-AppCredentialExpiry.ps1` | Secrets and certificates on app registrations and enterprise apps (SAML signing certificates included) that expired or expire within `-Days` (default 60), with the owners to ask, and old ones already replaced by a newer credential | `Application.Read.All` | Free |
| `Get-GroupOwnerCoverage.ps1` | Cloud groups with no owner, only disabled owners, or fewer than `-MinOwners` (default 2), with member counts for flagged groups and role-assignable groups first. Access reviews depend on owners | `GroupMember.Read.All`, `User.Read.All` | Free |
| `Get-AdHygiene.ps1` | Hybrid, AD only: accounts with password never expires (oldest password first, service accounts with an SPN marked as Kerberoastable) and computers with no logon for `StaleDays` or never. Runs on a domain-joined machine with RSAT | None (reads AD) | None |

## Access reviews
A quarterly recertification without Entra ID P2: each group owner gets a CSV of who is in their groups, marks each row Keep or Revoke, and sends it back. The second script checks the returned files and applies the decisions.

| Script | Does | Graph scopes |
|---|---|---|
| `Get-AccessReviewExtract.ps1` | One CSV per reviewer (the group's first enabled owner), with flags: disabled, guest or external, outside the group's main department, nested group, inactive (`-IncludeSignIn`). Plus `_master.csv`, the reference copy | `GroupMember.Read.All`, `User.Read.All` (+ `AuditLog.Read.All` with `-IncludeSignIn`) |
| `Invoke-AccessReviewDecisions.ps1` | Validates the returned files, removes the Revoke rows, writes `_evidence-*.csv` and `_summary-*.csv`. `-StatusOnly` shows completion per reviewer without signing in | `GroupMember.ReadWrite.All` |

**Running a campaign**
1. Extract: `.\Governance\Get-AccessReviewExtract.ps1 -GroupName 'Finance Share', 'Payroll App' -Campaign Q4-2026`
2. Send each `<reviewer>.csv` from `output\AccessReview-Q4-2026\` to its reviewer with a deadline. Keep `_master.csv` to yourself.
3. Save each returned file over the original, same name. Check progress with `-StatusOnly`.
4. Apply: run with `-Ticket` and `-WhatIf`, read the plan, then run again without `-WhatIf`.
5. File the evidence and summary CSVs with the reviewers' replies, under the ticket.

**Controls built in**
- **No self-review:** a row where the owner is the member goes to `ReviewFallbackUpn`. So does every group with no enabled owner, and the log lists those groups as findings.
- **Validate first:** every returned row must match `_master.csv`: same reviewer file, same GroupId and MemberId, no duplicates, decision Keep, Revoke or empty. One problem and nothing changes. The problems go to `_validation-*.csv`.
- **Justified exceptions:** Keep on a flagged row needs a Reason.
- **Fresh data only:** an extract older than 30 days is refused (`-MaxExtractAgeDays`).
- **Not automatic:** unreviewed rows are reported, never removed. Break-glass accounts, your own access, and rows in role-assignable, AD-synced or mail-enabled security groups are listed for manual action.
- **Rerun-safe:** membership is re-read before removal, so access already removed counts as done.

**Limits**
- Groups only. Dynamic groups are skipped (fix the attribute instead), distribution groups too. Directory roles: use `Get-StandingAdmins`.
- A CSV cannot prove who edited it. The evidence records which file each decision came from: keep the reviewer's reply as proof of who decided. This is the gap a governance tool such as Entra ID Governance closes.
- Excel: save returned files as CSV with the same name. Do not open `_master.csv` in Excel and save it.

## Output and logs
Every script writes a timestamped CSV to `output/` (UTF-8 with a byte order mark, so Excel keeps accented names) and appends to `output/iam-automation.log`. Both contain UPNs: `output/` is gitignored, keep the folder out of OneDrive and other synced folders, and delete old files once they have served their purpose.

**Audit record: the Windows event log.** The log file is a working copy that anyone with access to the folder can edit. On Windows, every log line also goes to the Application event log (source `IamAutomation`; ID 1000 information, 2000 warning, 3000 error), with the Windows account and computer. A user cannot edit or delete single events, and clearing the log is itself logged (event 104 in the System log). Register the source once per machine, as admin:
```powershell
.\Setup\Register-IamEventSource.ps1
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'IamAutomation' } -MaxEvents 20
```
Until it is registered, scripts log to the file only and warn once per run. A local admin can still clear the log: for a record nobody on the machine can touch, forward the events to a collector (Windows Event Forwarding) or a SIEM.

## Code signing (AllSigned)
Where the execution policy is `AllSigned`, or AppLocker allows signed scripts only, sign a deployed copy with your organisation's code-signing certificate, then check it. Sign again after every update: any edit breaks a file's signature.
```powershell
.\Setup\Set-IamSignature.ps1 -Path C:\Tools\entra-iam-automation -Thumbprint <your code-signing certificate thumbprint>
.\Setup\Set-IamSignature.ps1 -Path C:\Tools\entra-iam-automation -Verify
```
It refuses a git working copy unless you add `-Force`, because the signature blocks show up as changes. Modules from the PowerShell Gallery are signed by Microsoft: under `AllSigned`, PowerShell asks once whether to trust that publisher.

Lab only, a self-signed certificate (trust it on that machine only, and never on a real fleet):
```powershell
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=IAM Automation lab signing' -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddMonths(6)
Export-Certificate -Cert $cert -FilePath "$env:TEMP\iam-lab-signing.cer" | Out-Null
Import-Certificate -FilePath "$env:TEMP\iam-lab-signing.cer" -CertStoreLocation Cert:\CurrentUser\Root
Import-Certificate -FilePath "$env:TEMP\iam-lab-signing.cer" -CertStoreLocation Cert:\CurrentUser\TrustedPublisher
$cert.Thumbprint
```

## Known limitations
- The leavers list devices and the OneDrive handover for a person, but change neither: retiring or wiping a device and moving files stay manual. Hybrid joined devices often have no registered owner and are then missing from the list. Shared credentials and assets are not covered. Keep those in your offboarding checklist.
- `-RemoveAuthMethods` reports any method type it does not recognise for manual removal. Graph cannot remove the default method while another method remains, so one unrecognised method can leave the default in place too.
- The hybrid joiner does not provision mailboxes through on-prem Exchange (`Enable-RemoteMailbox`). It fits tenants where Exchange Online creates the mailbox when the licence is assigned.
- The joiner assigns one licence SKU per run. For per-department licences, use group-based licensing and `-SkipLicense`.
- `signInActivity` can lag real sign-ins by a few hours. Fine for 30 or 90-day thresholds, not live data.
- Graph PowerShell on Windows signs in through WAM, which caches tokens. After a consent grant is revoked, the cached token keeps its old scopes until it expires (about an hour).

## Status
| Script | Status |
|---|---|
| Shared module | Done, tested in lab |
| Setup/Install-IamAutomation.ps1 | Done, tested in lab: `-WhatIf`, CurrentUser and AllUsers, modules already current skipped, a module in use reported, console shortcut opens the console. Found and fixed before release: modules for Windows PowerShell counted as present, minimised shortcut |
| Setup/Set-IamSignature.ps1 | Done, tested in lab with a self-signed certificate: 25 files signed and timestamped, `-Verify`, scripts run under `AllSigned`, an edited script refused |
| Setup/Register-IamEventSource.ps1, event log copy of every log line | Done, tested in lab: file only with one warning before registering, events with ID, Windows account and computer after, and a normal user refused when clearing the log |
| Setup/New-IamAppRegistration.ps1 | Done, tested in lab: `-WhatIf` and a real run (app, Assignment required, admin consent for 15 scopes, group assigned, `GraphClientId` written). A User Administrator who got "Need admin approval" through Microsoft Graph Command Line Tools then signed in through the app with no consent, and a background script signed in silently through it |
| Setup/New-IamConfig.ps1 | Done, tested in hybrid lab: `-WhatIf` and a real run. Every key found or suggested correctly, including the Entra Connect OU filtering read, the break-glass suggestion and the Windows PowerShell 5.1 stop. Backup and write checked, reports run with the written file |
| Reports/Get-RiskyAppPermissions.ps1 | Done, tested in lab, including the IAM console run that found `User-PasswordProfile.ReadWrite.All` rated Low (fixed in v1.6.1) |
| Reports/Get-StandingAdmins.ps1 | Done, tested in lab (PIM data needs P2) |
| Reports/Get-StaleAccounts.ps1 | Done, tested in lab (needs P1). `-IncludeOnPrem` tested in hybrid lab, including a user whose AD and cloud UPNs differ |
| Reports/Get-MfaRegistration.ps1 | Done, tested in lab |
| Reports/Get-ManagerCoverage.ps1 | Done, tested in lab |
| Reports/Get-UnusedLicences.ps1 | Done, tested in lab: as Global Administrator (disabled, inactive, break-glass, group and direct assignment, summary per licence) and as User Administrator (no sign-in data: warning, disabled accounts only). Found the silent 403 in `Get-StaleAccounts` too (fixed) |
| Reports/Get-AppCredentialExpiry.ps1 | Done, tested in lab: expiring secret marked as replaced by a newer one, SAML signing certificate counted once, Entra Connect's own certificate found |
| Reports/Get-GroupOwnerCoverage.ps1 | Done, tested in lab: no owner, only disabled owners, single owner, synced group labelled not flagged, `-MinOwners 1 -All` |
| Reports/Get-AdHygiene.ps1 | Tested in lab: service account with an SPN, built-in Administrator, `MSOL_`, password never expires, domain controller label (a DC first showed as a stale computer to delete), warning under 30 days, never logged on (a new computer object, with the finding logic run 2 days ahead) |
| Governance/Get-AccessReviewExtract.ps1 | Done, tested in lab (`-GroupName`, owner, fallback reviewer, department, disabled and self-review flags). `-AllAssignedGroups` and `-IncludeSignIn` tested in lab: 7 groups, dynamic groups skipped, a synced group with no owner marked for manual action and sent to the fallback reviewer, sign-in flags |
| Governance/Invoke-AccessReviewDecisions.ps1 | Done, tested in lab (validation refusal, `-StatusOnly`, `-WhatIf`, removal, evidence, a returned file in Excel's CSV format: no quotes, TRUE/FALSE, ANSI without BOM, CRLF). A file saved by Excel itself untested (no Excel licence in the lab) |
| Cloud/New-CloudJoiner.ps1 | Done, tested in lab (single user, CSV, manager). `BatchMaxUsers` limit: unit tests only, lab test next |
| Cloud/Move-CloudUser.ps1 | Done, tested in lab (`-Manager` with `-WhatIf`; `-PassThru` preview, nothing-to-change and move through the IAM console) |
| Cloud/Disable-CloudLeaver.ps1 | Done, tested in lab (direct licences, `-RemoveAuthMethods` with TAP and email). `-PassThru`, password reset and `-RemoveAuthMethods` (TAP; Microsoft Authenticator as the default method, with a TAP) tested through the IAM console. Group-assigned licence tested in lab: no direct licence step, the group removed, and the audit log shows group-based licensing taking the licence 19 seconds later. The default-method retry has not run in the lab: in both runs Graph listed the default method last, so it went on the first pass (unit tests cover the retry, which now logs when it runs). Phone removal and `-ConvertMailbox` tested offline only. Device items tested in lab (two registered devices listed in the IAM console preview). OneDrive item: unit tests only (no SharePoint licence in the lab) |
| Hybrid/New-HybridJoiner.ps1 | Done, tested in hybrid lab (AD DS + Entra Connect): single user, CSV (two departments, one sync), `-ResumeUserPrincipalName` after a forced sync timeout, soft-match guard. Verified-domain check tested in lab |
| Hybrid/Move-HybridUser.ps1 | Done, tested in hybrid lab: department, title and OU change, review list, sync guard, source-anchor lookup (including a user whose AD and cloud UPNs differ), `-PassThru` preview and move with OU change and sync result through the IAM console |
| Batch/Invoke-BatchLeaver.ps1 | New. Unit tests for the CSV checks and the leaver limit. Tested in hybrid lab: a break-glass row blocked with nothing changed, preview of a cloud-only and a synced user, a wrong `-ExpectedCount` changing nothing, then both offboarded (cloud 3 s; hybrid in full with its own sync, ticket stamped, moved to LeaversOU, sessions revoked, 36 s). A row that fails mid-batch: tested with stand-in leavers only |
| Batch/Invoke-BatchMove.ps1 | New. Unit tests for the CSV checks, the cloud or hybrid routing and the session reuse. Tested in hybrid lab: one CSV with a cloud-only and a synced user, routed to the right mover, `-WhatIf` preview, real move with the OU change and one delta sync for the batch (hybrid row Synced), a file with an unknown user blocked with nothing changed, then the move back. A row that fails mid-batch: tested with stand-in movers only |
| Hybrid/Disable-HybridLeaver.ps1 | Done, tested in hybrid lab (Leavers OU in sync scope, direct licence, no mailbox). Source-anchor lookup tested in lab. `-ConvertMailbox` tested offline only (no Exchange in the lab). `-PassThru` and `-RemoveAuthMethods` (none registered) tested through the IAM console. Device item tested in lab: a registered laptop listed for a person with OS and last sign-in (preview). OneDrive item: unit tests only (no SharePoint in the lab) |

Hybrid lab evidence: [Hybrid IAM: Testing JML Automation Through Entra Connect](https://hawkode.github.io/projects/hybrid-hardening-lab/) and [hybrid-hardening-lab](https://github.com/Hawkode/hybrid-hardening-lab/blob/main/docs/06-hybrid-jml.md).

## Tests
[`tests/IamAutomation.Common.Tests.ps1`](tests/IamAutomation.Common.Tests.ps1) covers the shared module with Pester 5: UPN building and accent stripping, password generation, config validation, output files, the leaver mailbox plan, the cloud and hybrid sync-state guard, the source-anchor lookup, the verified-domain check, the PowerShell 7 check, the config file writer, the sync scope check, the UPN pattern guess, the break-glass suggestion, the retry when Graph refuses to delete the default MFA method, the leavers' device and OneDrive items, and the findings behind the licence, app credential, group owner and AD hygiene reports. Graph and Exchange calls are mocked, so the tests need no tenant. CI runs them on Windows PowerShell 5.1 and PowerShell 7, after PSScriptAnalyzer: the shared module still loads on 5.1, only Graph sign-in needs 7.

Run them locally (installs Pester 5.9.1 for the current user):
```powershell
powershell.exe -NoProfile -File .\build\Invoke-Tests.ps1
```

## Cheat sheet
All commands with example values, ready to copy: [CHEATSHEET.md](CHEATSHEET.md). Install order, upgrades, routine checks, recovering from a wrong run and troubleshooting: [docs/ADMIN-RUNBOOK.md](docs/ADMIN-RUNBOOK.md). In a terminal, `Get-Help <script> -Examples` shows the examples for one script.

## Versioning
Changes are listed in [CHANGELOG.md](CHANGELOG.md). Use a tagged release, not whatever is on `main` that day, and test it before you rely on it.

## Security
See [SECURITY.md](SECURITY.md) to report a vulnerability. Never post tenant IDs, UPNs or log output in a public issue.

## Licence
[MIT](LICENSE). Provided as is, without warranty.
