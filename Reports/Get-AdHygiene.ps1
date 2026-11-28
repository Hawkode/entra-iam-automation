<#
.SYNOPSIS
    Finds AD accounts whose password never expires, and computer objects with no logon for
    -StaleDays or never.

.DESCRIPTION
    Two hygiene checks on the domain of the machine it runs on:
      Users      "Password never expires" set. Sorted by password age, oldest first: an old
                 password that never changes is the real risk, more than the flag itself.
                 Service accounts with an SPN are marked: any domain user can request a
                 Kerberos ticket for them and try to crack it offline (Kerberoasting).
      Computers  No logon for -StaleDays, or never logged on and older than -StaleDays.
                 Old objects for PCs that are gone still hold BitLocker keys, LAPS
                 passwords and group memberships.
    The built-in Administrator, Entra Connect's MSOL_ account, domain controllers and the Seamless
    SSO account (AZUREADSSOACC) get their own finding and action, so nobody deletes or "fixes"
    them by mistake.

    Last logon comes from lastLogonTimestamp, which replicates with up to 14 days' lag. Keep
    -StaleDays at 30 or more.

    Read-only. Needs the ActiveDirectory module (RSAT) on a domain-joined machine, and a
    domain account that can read users and computers (any domain user can). No Graph sign-in.

.PARAMETER StaleDays
    Days without logon before a computer counts as stale. Default: StaleDays in config.
    Under 30 warns: lastLogonTimestamp lags up to 14 days.

.PARAMETER SearchBase
    Distinguished name of an OU to limit the search to. Default: the whole domain.

.PARAMETER IncludeDisabled
    Also check disabled accounts and computers. By default only enabled ones are listed.

.EXAMPLE
    .\Reports\Get-AdHygiene.ps1
.EXAMPLE
    .\Reports\Get-AdHygiene.ps1 -StaleDays 60 -SearchBase 'OU=Workstations,DC=contoso,DC=local'
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 3650)][int]$StaleDays,
    [string]$SearchBase,
    [switch]$IncludeDisabled
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..\Shared\IamAutomation.Common.psm1') -Force

if ($PSBoundParameters.ContainsKey('StaleDays')) { $cfg = Import-IamConfig }
else {
    $cfg = Import-IamConfig -Require 'StaleDays'
    $StaleDays = $cfg.StaleDays
}
if ($StaleDays -lt 30) {
    Write-IamLog -Level WARN -Message "StaleDays $StaleDays is under 30: lastLogonTimestamp lags up to 14 days, so recently used computers can show as stale."
}
Import-IamAdModule

$adArgs = @{}
if ($SearchBase) { $adArgs.SearchBase = $SearchBase }
$now = Get-Date

$users = @(Get-ADUser @adArgs -Filter 'PasswordNeverExpires -eq $true' -Properties PasswordNeverExpires, PasswordLastSet, LastLogonDate, ServicePrincipalName)
# Get-ADComputer also returns managed service accounts (they derive from computer). Their logon
# time says nothing about a missing PC, so keep plain computers only.
$computers = @(Get-ADComputer @adArgs -Filter * -Properties LastLogonDate, whenCreated, OperatingSystem, PrimaryGroupID |
        Where-Object { $_.ObjectClass -eq 'computer' })
if (-not $IncludeDisabled) {
    $users = @($users | Where-Object Enabled)
    $computers = @($computers | Where-Object Enabled)
}

$userRows = @(foreach ($u in $users) { Get-IamAdHygieneFinding -Object $u -Kind User -Now $now -StaleDays $StaleDays })
$pcRows = @(foreach ($c in $computers) { Get-IamAdHygieneFinding -Object $c -Kind Computer -Now $now -StaleDays $StaleDays })
$pcRows = @($pcRows | Where-Object Finding)

$order = @{ 'Service account (SPN)' = 0; 'Built-in Administrator' = 1; 'Password never expires' = 2; 'Entra Connect account' = 3 }
$userRows = @($userRows | Sort-Object -Property @{ Expression = { $order[$_.Finding] } },
    @{ Expression = { if ($null -eq $_.PasswordAgeDays) { [int]::MaxValue } else { $_.PasswordAgeDays } }; Descending = $true })
$pcRows = @($pcRows | Sort-Object -Property Finding, @{ Expression = { $_.DaysSinceLogon }; Descending = $true }, Name)
$report = @($userRows) + @($pcRows)

$csv = Get-IamOutputPath -Prefix 'AdHygiene'
Export-IamCsv -InputObject $report -Path $csv

$spn = @($userRows | Where-Object Finding -EQ 'Service account (SPN)').Count
$stale = @($pcRows | Where-Object Finding -EQ 'Stale').Count
$never = @($pcRows | Where-Object Finding -EQ 'Never logged on').Count
$dc = @($pcRows | Where-Object Finding -EQ 'Domain controller').Count
$scope = if ($SearchBase) { $SearchBase } else { 'whole domain' }
Write-IamLog -Message ("AD hygiene ($scope): $($userRows.Count) account(s) with password never expires, $spn of them service accounts with an SPN. " +
    "Computers: $stale stale (no logon for $StaleDays days), $never never logged on, $dc domain controller(s) with no recent logon. CSV: $csv")

$report | Format-Table Kind, Name, Enabled, Finding, DaysSinceLogon, PasswordAgeDays, OperatingSystem -AutoSize
