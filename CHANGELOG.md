# Changelog

All notable changes to this project. Versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed
- Admin runbook: Git and the hybrid prerequisites (RSAT, ADSyncOperators on the Entra Connect server) under Before you start; step 8 points to the console's own install checklist.

## [1.11.0] - 2026-11-30

### Added
- `Batch/Invoke-BatchLeaver.ps1`: offboards several leavers from one CSV (`UserPrincipalName`, `Ticket` on every row). Cloud-only and synced users can share a file. Every row is previewed with its leaver first, and one blocked row (break-glass, your own account, AD protected) stops the batch before anything changes. A real run needs `-ExpectedCount`, which must match the preview. Users are offboarded one after another, each in full (a hybrid leaver with its own sync), so a stop never leaves anyone half-offboarded; a failed row is recorded and the rest carry on. Writes a results CSV next to each leaver's own.
- `BatchMaxLeavers` (optional config key, default 10, at most 50).
- Shared module: `ConvertTo-IamBatchLeaverRow`, with tests. `Get-IamBatchLimit` takes `-Key`, `-Default` and `-Max`; `Assert-IamBatchSize` names the key it checked.

### Tested in the lab
- Batch leaver on the hybrid lab: a break-glass row blocked with nothing changed, preview, a wrong `-ExpectedCount` changing nothing, then a cloud-only and a synced user offboarded, each in full.

## [1.10.0] - 2026-11-29

### Added
- `Batch/Invoke-BatchMove.ps1`: moves many users from one CSV (`UserPrincipalName`, `Department`, optional `JobTitle` and `Manager`). Cloud-only and synced users can share a file: each row goes to the right mover. Every row is previewed first, and one blocked row stops the batch before anything changes. Hybrid rows change AD first, then one delta sync runs for the whole batch. Writes a results CSV and one review CSV for the new managers. Needs `-Ticket`.
- `BatchMaxUsers` (optional config key, default 50): most users one CSV may hold, for joiner CSVs and the batch move.
- `Move-HybridUser.ps1 -SkipSync` and both movers' `-NoReviewCsv`, for the batch. The hybrid mover's `-PassThru` result adds `CloudId`.
- Shared module: `Get-IamBatchLimit`, `Assert-IamBatchSize`, `ConvertTo-IamBatchMoveRow`, `Resolve-IamUserSource`, with tests.

### Changed
- `Connect-IamGraph` reuses the current session when it is the same tenant and app and already holds every scope asked for, instead of signing in and logging again. A batch then signs in once, not once per user.
- Joiners with `-CsvPath` stop before signing in when the file holds more than `BatchMaxUsers` rows.

### Tested in the lab
- Batch move on the hybrid lab: a cloud-only and a synced user in one CSV, preview, move with the OU change and one delta sync, a file with an unknown user blocked with nothing changed, then the move back.

## [1.9.1] - 2026-11-29

### Added
- `-RemoveAuthMethods`: a log line when a method is retried after the others (Graph refuses to delete the default method while others remain), so the log shows whether the retry ran.

### Tested in the lab
- `Get-AccessReviewExtract -AllAssignedGroups -IncludeSignIn`.
- Cloud leaver with a group-assigned licence.
- Hybrid leaver device item: a registered laptop is listed for a person, with OS and last sign-in.
- `Get-AdHygiene`: a computer that never logged on.

### Fixed
- Reports, joiners, movers and leavers wrote their CSV as UTF-8 without a byte order mark in PowerShell 7, so Excel showed accented names wrongly. They now use `Export-IamCsv`, like the access review scripts and `Get-AdHygiene`. Tested: the report CSV starts with the UTF-8 byte order mark, and Excel shows accented names correctly when the console runs the report.
- A report with no findings wrote a CSV holding only the byte order mark, which Excel shows as three stray characters. It now holds one row: Result, No findings. Found in the lab: `Get-AppCredentialExpiry` in a tenant with no app secrets. Tested: Excel shows the No findings row.
- The hybrid joiner logged a CSV path under `-WhatIf` although no file was written. It now writes and logs the CSV only when a user was processed, like the cloud joiner.

### Changed
- SECURITY.md: describes the optional own app registration (public client, no secret). README: CSV encoding, `Get-AdHygiene` in the folder and licence notes, current test coverage. Cheat sheet: `Set-IamSignature` and the new report switches.

## [1.9.0] - 2026-11-28

### Added
- `Reports/Get-AdHygiene.ps1` (hybrid): AD accounts with password never expires, oldest password first, and computers with no logon for `-StaleDays` (default `StaleDays`) or never. Service accounts with an SPN are marked as Kerberoastable. The built-in Administrator, Entra Connect's `MSOL_` account, domain controllers and the Seamless SSO account (`AZUREADSSOACC`) get their own finding instead of a generic action. Managed service accounts are left out of the computer list. `-SearchBase` limits it to an OU, `-IncludeDisabled` adds disabled objects. Read-only, no Graph sign-in.
- `Reports/Get-GroupOwnerCoverage.ps1`: cloud groups with no owner (apps do not count), only disabled owners, or fewer than `-MinOwners` (default 2). Role-assignable groups first, member counts for flagged groups so empty ones stand out. Groups synced from AD and distribution lists are labelled, not flagged. Read-only, Entra ID Free. A group created a few minutes earlier can show a blank member count with a warning: Graph's count index lags new groups. Run it again later.
- `Reports/Get-AppCredentialExpiry.ps1`: secrets and certificates on app registrations and enterprise apps that expired or expire within `-Days` (default 60). A SAML signing certificate counts once, not as its Sign, Verify and password parts. Old credentials already replaced by a newer valid one are marked so you delete instead of renew. Flagged rows list the app's owners. Read-only, Entra ID Free.
- `Reports/Get-UnusedLicences.ps1`: licences on disabled accounts and on enabled accounts with no sign-in for `-InactiveDays` (default `StaleDays`) or never, with how each is assigned (direct or group), what to do, and a summary per licence of unused and free seats. Without Entra ID P1, or run by a role that cannot read sign-in data (User Administrator), it flags disabled accounts only and says why. Read-only.
- Both leavers list the user's Entra devices under the manual follow-up items: retire or wipe a joined device (Entra or hybrid joined), remove company data from a registered one (usually personal; retire it if company-owned), with OS and last sign-in. With a OneDrive (SharePoint plan), an item to hand it over to the manager. Read-only: nothing on the device or in OneDrive changes. A failed device lookup becomes an item to check by hand, with the reason in the log.
- `docs/ADMIN-RUNBOOK.md`: install order, adding and removing operators, upgrade with rollback, routine checks, recovering from a wrong run, troubleshooting from the lab, decommission.

### Changed
- Both leavers also request `Directory.Read.All` (read-only), so Graph returns the device names. Through Microsoft Graph Command Line Tools this asks for consent once more. Your own app registration already has it.

### Fixed
- `Get-StaleAccounts`: an account whose role cannot read sign-in data (User Administrator, for example) got an error and then an empty report. It now stops with the roles that can read it. `Get-MgUser -All` reports a refused page as a non-terminating error, so the call now uses `-ErrorAction Stop`.

## [1.8.0] - 2026-11-27

### Added
- `Setup/Install-IamAutomation.ps1`: sets up a machine in one run. Checks PowerShell 7, installs the eight Microsoft Graph submodules the scripts use, all at one version (newest or `-GraphVersion`; already-current ones skipped), optionally ExchangeOnlineManagement (`-IncludeExchange`), unblocks the files, registers the event log source when elevated, and adds a Start menu shortcut for the IAM console (`-ConsolePath`). Reports the ActiveDirectory module, execution policy and config without changing them. `-Scope AllUsers` for a shared jump box. Shows the plan and asks once.
- `Connect-IamGraph` stops with a clear message, and how to fix it, when the Microsoft Graph modules are not installed for this PowerShell 7.
- `Setup/Set-IamSignature.ps1`: signs every `.ps1` and `.psm1` in a deployed copy with your code-signing certificate (SHA256, timestamped) for `AllSigned` or AppLocker, and `-Verify` reports each file's signature. Refuses a git working copy unless `-Force`.

### Fixed (found in the lab before release)
- Installer: counted Graph modules installed for Windows PowerShell 5.1 as present when PowerShell 7 was started from it, so the console shortcut (a pwsh started on its own) could not find them. Only PowerShell 7's own module folders count now, with a warning when started from Windows PowerShell.
- Installer: reported a module as installed when `Install-Module` had only warned that it was in use by another session. It now checks each module landed, and says NOT installed otherwise.
- Installer: the console shortcut opened the console minimised. It opens in a normal window now, with `-STA`.

### Tested in the lab
- `Install-IamAutomation.ps1` on a deployed copy, CurrentUser then AllUsers: modules skipped when current, installed into PowerShell 7's folders, a module in use detected, Start menu shortcut opens the console.
- `Set-IamSignature.ps1` with a self-signed code-signing certificate: 25 files signed and timestamped, `-Verify` all valid, a report run under `AllSigned` (Microsoft's module publishers trusted once), an edited script refused as not digitally signed.

### Changed
- README: install with `Install-IamAutomation.ps1` instead of the whole `Microsoft.Graph` roll-up, open PowerShell 7 directly, `-Scope AllUsers` when Documents is in OneDrive, and a code signing section with a lab-only self-signed certificate.

## [1.7.0] - 2026-11-27

### Added
- Audit record in the Windows event log: every `Write-IamLog` line also goes to the Application log (source `IamAutomation`; ID 1000 information, 2000 warning, 3000 error), with the Windows account and computer. A user cannot edit or delete single events, unlike `output\iam-automation.log`. Without the source registered, scripts log to the file only and warn once per run. Linux and macOS: file only.
- `Setup/Register-IamEventSource.ps1`: registers the source once per machine (admin), or removes it with `-Remove`.
- `Test-IamEventSource`: whether the source is registered. It never registers it.

### Tested in the lab
- Before registering: file only, one warning per run. After `Register-IamEventSource.ps1` (elevated, once): every line as an event (ID 1000) with the Windows account and computer, written by a normal user. `wevtutil cl Application` as that user: Access is denied.

## [1.6.2] - 2026-11-27

### Fixed
- `New-IamAppRegistration.ps1` and the README said to aim a Conditional Access policy at the app. Conditional Access cannot target a public client app (error 1034, `PublicClientsAreUnsupported`), because it judges the resource signed in to (Microsoft Graph), not the tool. Both now say to aim the policy at the operators: their group and admin roles, all resources.

### Tested in the lab
- A Conditional Access policy for the operator group (all resources, MFA, 4-hour sign-in frequency) applied to a User Administrator signing in through the own app registration, in report-only.

## [1.6.1] - 2026-11-27

### Fixed
- `Get-RiskyAppPermissions.ps1` rated `User-PasswordProfile.ReadWrite.All` as Low: any permission missing from its tier list fell to Low, write scopes included. It is now Critical, with the other missing takeover paths: `DelegatedPermissionGrant.ReadWrite.All`, `Domain.ReadWrite.All`, `RoleAssignmentSchedule.ReadWrite.Directory`, `RoleEligibilitySchedule.ReadWrite.Directory`, `PrivilegedAccess.ReadWrite.AzureADGroup`. A write permission that is still not in the list is rated Medium, never Low.
- `Get-RiskyAppPermissions.ps1`: `HasCredential` reads `Not checked` on Medium and Low rows instead of being blank, which looked like "no".

### Tested in the lab
- All five reports run from the IAM console through the own app registration.

## [1.6.0] - 2026-11-27

### Added
- `Setup/New-IamAppRegistration.ps1`: creates your own app registration for sign-in. Single tenant, public client (`http://localhost` and the Windows broker redirect URI), delegated Microsoft Graph scopes only, admin consent once for the organisation, Assignment required with the operators you name (`-OperatorGroup`, `-OperatorUpn`), then writes `GraphClientId` to `config.local.psd1` after a backup. `-WhatIf` shows the plan and creates nothing.
- Config key `GraphClientId` (optional). When set, `Connect-IamGraph` signs in through that app instead of Microsoft Graph Command Line Tools, so operators who are not admins can sign in without consent prompts.
- `Get-IamGraphAppScope`: every delegated scope the scripts request. A test keeps it in step with the `Connect-IamGraph` calls.

### Changed
- `Connect-IamGraph` logs which app it signed in through.

### Tested in the lab
- `New-IamAppRegistration.ps1 -OperatorGroup`: `-WhatIf`, then a real run. A User Administrator who was refused with "Need admin approval" through Microsoft Graph Command Line Tools signed in through the new app with no consent prompt, and the joiner run by the IAM console signed in silently through it.

## [1.5.4] - 2026-11-27

### Fixed
- `Invoke-AccessReviewDecisions.ps1`: the TOTAL row of the summary showed counts as decimals (`2.00`). They are whole numbers now, like the reviewer rows.

### Tested in the lab
- `Invoke-AccessReviewDecisions.ps1` with a returned file in the format Excel's "CSV (Comma delimited)" writes: no quotes, `TRUE`/`FALSE`, ANSI without BOM, CRLF. Read without problems, 2 removed, 1 kept, evidence written. A file saved by Excel itself is still untested.
- `New-HybridJoiner.ps1`: CSV with two users in different department OUs (one delta sync, both licensed), and `-ResumeUserPrincipalName` after a forced timeout (`-SyncTimeoutSeconds 5`): no AD change, licence set, no password shown twice.
- `Disable-CloudLeaver.ps1 -RemoveAuthMethods`: Microsoft Authenticator (push, the default sign-in method) and a Temporary Access Pass both removed, only the password method left. Graph listed the default last, so the second-pass retry may not have run; it stays tested offline only.

## [1.5.3] - 2026-11-26

### Added
- Both leavers: `-PassThru` returns one result object, so a GUI or another script can show it. Under `-WhatIf`: `Upn`, `Applied` (`$false`), `Plan` (the steps) and `Manual` (follow-up items), plus `AlreadyDisabled` (cloud) or `FromOU` and `ToOU` (hybrid). After a run: the CSV row plus `Applied`, `Plan`, `Manual` and `Csv`. A caller with no console passes `-Confirm:$false`.

### Tested in the lab
- Both leavers' `-PassThru` through the IAM console: cloud preview and run (password reset, TAP removed, licence removed), hybrid preview and run (AD disable, Leavers OU, delta sync, disabled in Entra ID, licence removed).

### Security
- `Disable-CloudLeaver.ps1` resets the password to a random 32-character value right after disabling, like the hybrid leaver already does in AD. Re-enabling the account by mistake no longer brings the old password back. Needs the `User-PasswordProfile.ReadWrite.All` scope (new). A failed reset is reported as a manual item and the run carries on to revoke sessions.

## [1.5.2] - 2026-11-26

### Added
- Both movers: `-PassThru` returns one result object instead of the review table, so a GUI or another script can show it: `Upn`, `Applied`, `Plan`, department, title and manager before and after, `Review` (the items that do not follow the move) and `ReviewCsv`. The hybrid mover adds `FromOU`, `ToOU` and `Cloud` (`Synced`, `Deleted`, `Not checked`, `Not run`). Returned under `-WhatIf` too, with `Applied` set to `$false`, since the review is read-only. A user with nothing to change returns `Plan = 'Nothing to change'`.

### Tested in the lab
- Both movers' `-PassThru`: preview, nothing to change and a real move (cloud), preview and a move with OU change and sync result (hybrid).

### Changed
- `Move-HybridUser.ps1`: when the user does not show up in Entra ID within 60 seconds after the sync, it now warns instead of reporting "synced".

## [1.5.1] - 2026-11-24

### Added
- Both joiners: `-PassThru` returns the results, temporary password included, as objects instead of the table and warning, so a GUI or another script can show them. The CSV still leaves passwords out.

### Fixed
- PowerShell 7.6 warned that `Export-Csv -NoTypeInformation` is obsolete, in every report and lifecycle script. Removed from the scripts (PowerShell 7 never writes the `#TYPE` line). `Export-IamCsv` still adds it on Windows PowerShell 5.1.

## [1.5.0] - 2026-11-24

Setup script, so a new install no longer means filling in the config by hand. Tested in the hybrid lab.

### Added
- `Setup/New-IamConfig.ps1`: builds `config.local.psd1` from Entra ID, AD and Entra Connect, read-only. Asks only for what it cannot find, shows the result, backs up the old file and writes after confirmation. Keeps keys it does not know. `-SkipHybrid` for cloud-only tenants or machines without RSAT. Stops on Windows PowerShell 5.1 before reading anything, and leaves the Exchange mail routing domain (`*.mail.onmicrosoft.com`) out of the domain list.
- Shared module: `ConvertTo-IamConfigText`, `Test-IamOuInSyncScope`, `ConvertFrom-IamMsolDescription`, `Get-IamUpnFormatGuess`, `Get-IamBreakGlassCandidate`, with tests.

### Changed
- README and cheat sheet: setup uses the script, manual copy kept as the fallback. Clone examples point to `v1.5.0`.
- `.gitignore`: `config.local.*`, so config backups are never committed.

## [1.4.1] - 2026-11-23

One fix found while testing the remaining options in the hybrid lab.

### Added
- `Get-StaleAccounts.ps1`: `InAd` column, and a warning listing synced users not found in the AD domain it ran against.
- Shared module: `ConvertTo-IamAdAnchorMap`, with tests.

### Changed
- README: status for `Get-StaleAccounts.ps1 -IncludeOnPrem` and `Disable-CloudLeaver.ps1 -RemoveAuthMethods`, both tested in the lab.

### Fixed
- `Get-StaleAccounts.ps1 -IncludeOnPrem`: matched AD accounts by the cloud UPN, so synced users whose AD UPN differs got no AD logon and could show as stale. Now matched through the source anchor, with one AD query instead of one per user. Found in the hybrid lab.
- `Get-StaleAccounts.ps1`: `DaysSince` is a whole number (it printed `10.00`).

## [1.4.0] - 2026-11-23

Fixes from testing the hybrid scripts against AD DS and Entra Connect in the hybrid lab.

### Added
- Pester 5 tests for the shared module (`tests/`), run by CI on Windows PowerShell 5.1 and PowerShell 7. Graph and Exchange are mocked.
- `build/Invoke-Tests.ps1`: installs pinned Pester and runs the tests.
- Shared module: `Assert-IamGraphHost`, `Assert-IamVerifiedDomain`, `ConvertTo-IamImmutableId`, `Get-IamSyncedCloudUser`, with tests.

### Changed
- PowerShell 7 is required. `Connect-IamGraph` stops on Windows PowerShell 5.1 before sign-in, where Graph SDK 2.34 and later fail with `RefreshCacheAsync ... does not have an implementation`.
- Hybrid mover and leaver find the cloud account through the source anchor (`mS-DS-ConsistencyGuid`, or `objectGUID`) instead of the UPN, so they work when the AD and cloud UPNs differ.
- Hybrid leaver: break-glass and signed-in admin checks also use the cloud UPN, and the mailbox steps use the cloud UPN.
- Hybrid joiner asks for `User.Read`, to read the tenant's verified domains.
- README: hybrid status from the lab run and the retest after the fixes, PowerShell 7 requirement, source anchor note.
- CI workflow renamed from `lint` to `ci`, with a test job next to PSScriptAnalyzer.

### Fixed
- Hybrid joiner: `DefaultDomain` set to the AD DNS root passed the UPN suffix check, then the user synced as `@<tenant>.onmicrosoft.com` and the wait step could not find it. The joiner now also checks that the domain is verified in Entra ID, before it creates anything.

## [1.3.0] - 2026-11-10

Access review campaigns, tested in the lab tenant. Returned files saved by Excel, `-AllAssignedGroups` and `-IncludeSignIn` not yet tested live.

### Added
- `Governance/Get-AccessReviewExtract.ps1`: access review campaign extract, one CSV per group owner with a Keep/Revoke column and flags (disabled, guest, outside the group's main department, nested group, inactive with `-IncludeSignIn`). Ownerless groups and self-review rows go to the fallback reviewer.
- `Governance/Invoke-AccessReviewDecisions.ps1`: validates returned files against the extract, removes Revoke rows after one confirmation, writes evidence and a per-reviewer summary. `-StatusOnly` reports completion without signing in.
- Access review extract flags external accounts with user type Member (`#EXT#` in the UPN), which a guest-only check misses.
- Config key `ReviewFallbackUpn`.
- Shared module: `Get-IamOutputFolder`, `Export-IamCsv` (UTF-8 with BOM for Excel), `Invoke-IamGraphGetAll` (paged GET).

## [1.2.2] - 2026-11-09

Tidy-up. No new features.

### Changed
- Shared module: `Get-IamValidManager`, `Get-IamAdManager`, `Set-IamCloudManager` and `Write-IamManagerWarning` replace manager code that was repeated in the joiners, movers and hybrid leaver.
- Hybrid leaver: reading the AD manager no longer fails if the Manager attribute points at an object that cannot be read.
- Joiners: the temporary password warning names no specific product.
- Shared module: help text on every function.
- README: leaver options in their own section, hybrid requirements renamed, status table ordered by folder, output warning in one place, `BreakGlassUpns` and Leavers OU sync scope text brought up to date.
- `config.example.psd1`: `BreakGlassUpns` comment brought up to date.

## [1.2.1] - 2026-11-09

### Added
- Movers (cloud and hybrid): `-Manager` sets the new manager, validated before any change. Pass the current department to change only the manager.
- Movers: a warning when the department changes but the manager stays, the user has no manager, or the manager is disabled. The leavers hand the mailbox to the manager, so a stale one gets the wrong mailbox.

### Changed
- `CHEATSHEET.md`: one line per job, rarer options in one Extras table.
- README status: `Get-MfaRegistration` and `Get-ManagerCoverage` tested in the lab.

## [1.2.0] - 2026-11-09

New options and reports are tested offline with Graph, Exchange Online and AD mocked, not yet in a live tenant.

### Added
- Leavers (cloud and hybrid): `-RemoveAuthMethods` removes every registered MFA method. Its Critical scope is requested only when the switch is used.
- Leavers (cloud and hybrid): `-ConvertMailbox` converts the mailbox to shared before the licence goes, with `-DelegateTo`, `-NoDelegate`, `-AutoReplyMessage` and `-HideFromGal`. Full Access goes to the manager by default.
- Leavers: the licence stays automatically when the shared mailbox still needs one (over 50 GB, litigation hold, archive) or when conversion fails.
- Leavers: the plan warns when a licensed mailbox would be deleted because `-ConvertMailbox` was not used.
- Joiners (cloud and hybrid): `-Manager` and a `Manager` CSV column, validated before anything is created.
- Reports: `Get-MfaRegistration` (no MFA, weak methods only, admins and break-glass accounts without phishing-resistant MFA) and `Get-ManagerCoverage`.
- Config key `LeaversOUInSyncScope`: the hybrid leaver's `-ConvertMailbox` refuses to run unless it is `$true`.
- `CHEATSHEET.md`: every command with example values, linked from the README.

### Changed
- Lint workflow: `actions/checkout@v7` (Dependabot).
- Sample CSV: `Manager` column, indentation removed.

## [1.1.0] - 2026-11-08

### Added
- Hybrid lifecycle: `New-HybridJoiner`, `Move-HybridUser`, `Disable-HybridLeaver` (AD first, then Entra Connect delta sync, then Graph).
- Config keys `DepartmentOUs`, `ProtectedAdGroups`. `LeaversOU` and `EntraConnectServer` are now used.
- Shared module: `Get-IamUpnPrefix`, `Get-IamRandomPassword`, `ConvertTo-IamSecureString`, `Import-IamAdModule`, `Invoke-IamDeltaSync`, `Wait-IamCloudUser`.
- Dependabot keeps the GitHub Actions in the lint workflow up to date.
- README: hybrid section with requirements and the Leavers OU sync scope check.

### Changed
- `New-CloudJoiner` uses the shared UPN and password helpers, so both joiners build UPNs the same way.
- Lint workflow: 10-minute job timeout, and PSScriptAnalyzer pinned to 1.23.0 so a runner image update cannot change or hang the results.
- Config check handles hashtable values (`DepartmentOUs`), including example values.
- README: install from a tagged release, a note for hybrid tenants, a "Before you run it in production" checklist.

## [1.0.0] - 2026-11-08

First release.

### Added
- Reports: `Get-RiskyAppPermissions`, `Get-StandingAdmins`, `Get-StaleAccounts`.
- Cloud lifecycle: `New-CloudJoiner`, `Move-CloudUser`, `Disable-CloudLeaver`.
- Shared module with Graph sign-in, logging, sync guard, session revoke and licence removal.
- Config validation: scripts check the values they need, and refuse example values, before signing in.
- `UpnFormat` config key for the joiner (default `{given}.{surname}`).
- README sections for using the scripts in another tenant, config reference and known limitations.
- `SECURITY.md`.

### Changed
- `Get-RiskyAppPermissions` always shows tenant-wide delegated grants, whatever their tier (standard sign-in scopes excepted).
- Output files go to a clean `output\` path with a seconds timestamp, so two runs in the same minute no longer overwrite each other.
- Lint workflow: read-only token, `actions/checkout@v6`, no reinstall of PSScriptAnalyzer.

### Fixed
- `Remove-IamUserLicense` skips group-assigned licences instead of failing the whole call.
