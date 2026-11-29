<#
.SYNOPSIS
    Moves a synced user to a new department in AD and lists access that does not move with them.

.DESCRIPTION
    For hybrid tenants where AD DS is the source of authority and each department has its own OU.

      1. Changes department (and optionally job title) in AD.
      2. Moves the account to the new department's OU (DepartmentOUs).
      3. Runs an Entra Connect delta sync. The department syncs to Entra ID and the
         Dept- dynamic groups re-scope cloud access.
      4. Checks the user still exists in Entra ID. If the new OU is outside the sync
         scope, the sync deletes the cloud account: the script reports it so you can
         restore it from Deleted users.

    The cloud account is found through the source anchor (mS-DS-ConsistencyGuid or
    objectGUID), so it works when the AD and cloud UPNs differ.

    Manager: -Manager sets the AD Manager attribute (must exist and be enabled in AD); it
    syncs to Entra ID with the department. If the department changes without -Manager, the
    script warns that the old manager stays. The leavers use the manager to hand over the
    mailbox. To change only the manager, pass the user's current department.

    Review list (removes nothing): on-prem AD group memberships, cloud-only assigned
    groups and active directory roles. In a hybrid tenant the AD groups (file shares,
    VPN, apps) are usually the bigger leftover risk, and no dynamic group touches them.
    The review is read-only, so it runs and writes its CSV under -WhatIf too.

    Graph scopes (delegated, read-only): User.Read.All, GroupMember.Read.All, RoleManagement.Read.Directory
    AD rights: write department, title and manager, move users between the DepartmentOUs.
    Entra Connect server: WinRM and ADSyncOperators.

.PARAMETER PassThru
    Return one result object instead of the review table, for a caller such as a GUI:
    Upn, Applied, Plan, From/To department, title and manager, Review (the items that do
    not follow the move) and ReviewCsv. Hybrid adds FromOU, ToOU, CloudId and Cloud
    (Synced, Deleted when the new OU is outside the sync scope, Not checked when the
    user did not show up within 60 seconds, Sync pending with -SkipSync, Not run under -WhatIf).
    Also returned under -WhatIf (Applied is $false), since the review is read-only.
.PARAMETER SkipSync
    Change AD only and leave the delta sync to the caller. For Batch\Invoke-BatchMove.ps1,
    which moves every hybrid user first and then runs one sync for the whole batch.
.PARAMETER NoReviewCsv
    Log the review items but write no review CSV. For Batch\Invoke-BatchMove.ps1, which writes
    one review file for the whole batch.
.EXAMPLE
    .\Hybrid\Move-HybridUser.ps1 -UserPrincipalName sofia.novak@contoso.com -Department HR -WhatIf
.EXAMPLE
    .\Hybrid\Move-HybridUser.ps1 -UserPrincipalName sofia.novak@contoso.com -Department HR -JobTitle 'HR Assistant' -Manager sofia.rossi@contoso.com
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$UserPrincipalName,
    [Parameter(Mandatory)][string]$Department,
    [string]$JobTitle,
    [string]$Manager,
    [switch]$PassThru,
    [int]$SyncTimeoutSeconds = 600,
    [switch]$SkipSync,
    [switch]$NoReviewCsv
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..\Shared\IamAutomation.Common.psm1') -Force

$cfg = Import-IamConfig -Require DepartmentOUs, EntraConnectServer
$deptOUs = $cfg.DepartmentOUs
$protected = if ($cfg.ProtectedAdGroups) { @($cfg.ProtectedAdGroups) } else { @('Domain Users') }

$newDept = $deptOUs.Keys | Where-Object { $_ -eq $Department.Trim() } | Select-Object -First 1
if (-not $newDept) { throw "Department '$Department' is not in DepartmentOUs. Allowed: $(($deptOUs.Keys | Sort-Object) -join ', ')" }
$newOU = $deptOUs[$newDept]

Import-IamAdModule
$ad = Get-ADUser -Filter "UserPrincipalName -eq '$UserPrincipalName'" -Properties Department, Title, MemberOf, Enabled, Manager, 'mS-DS-ConsistencyGuid'
if (-not $ad) { throw "$UserPrincipalName not found in AD." }
if (-not $ad.Enabled) { throw "$UserPrincipalName is disabled in AD. Movers apply to active users only." }
try { $null = Get-ADOrganizationalUnit -Identity $newOU }
catch { throw "OU for $newDept not found: $newOU" }

# Manager: validate the new one before any change, read the current one for the plan.
$newManager = $null
if ($Manager) {
    if ($Manager.Trim() -eq $UserPrincipalName) { throw 'A user cannot be their own manager. Nothing changed.' }
    $newManager = Get-IamValidManager -UserPrincipalName $Manager -Source AD
}
$oldManager = Get-IamAdManager -DistinguishedName $ad.Manager
$oldManagerUpn = if ($oldManager) { $oldManager.UserPrincipalName } else { '(none)' }
$managerChange = $newManager -and $ad.Manager -ne $newManager.DistinguishedName

Connect-IamGraph -TenantId $cfg.TenantId -Scopes 'User.Read.All', 'GroupMember.Read.All', 'RoleManagement.Read.Directory'
$cloud = Get-IamSyncedCloudUser -ObjectGuid $ad.ObjectGUID -ConsistencyGuid $ad.'mS-DS-ConsistencyGuid' -AdUserPrincipalName $UserPrincipalName

$oldDept = $ad.Department
$oldOU = ($ad.DistinguishedName -split '(?<!\\),', 2)[1]
$newTitle = if ($JobTitle) { $JobTitle.Trim() } else { $null }
$moveOU = $oldOU -ne $newOU
$deptChange = $oldDept -cne $newDept
$titleChange = $newTitle -and $newTitle -cne $ad.Title
if (-not $deptChange -and -not $moveOU -and -not $titleChange -and -not $managerChange) {
    Write-IamLog -Message "$UserPrincipalName is already in $newDept ($newOU) with that title and manager. Nothing to change."
    if ($PassThru) {
        [pscustomobject]@{
            Upn = $UserPrincipalName; Applied = $false; Plan = 'Nothing to change'
            FromDepartment = $oldDept; ToDepartment = $newDept; FromTitle = $ad.Title; ToTitle = $ad.Title
            FromManager = $oldManagerUpn; ToManager = $oldManagerUpn; FromOU = $oldOU; ToOU = $newOU
            CloudId = $cloud.Id; Cloud = 'Not run'; Review = @(); ReviewCsv = $null
        }
    }
    return
}

if ($deptChange -and -not $Manager) { Write-IamManagerWarning -UserPrincipalName $UserPrincipalName -CurrentManager $oldManager -Where ' in AD' }

# Access that does not follow the department.
$review = @()
foreach ($dn in @($ad.MemberOf)) {
    $g = Get-ADGroup -Identity $dn
    if ($protected -contains $g.Name) { continue }
    $review += [pscustomobject]@{ Type = 'AD group'; Name = $g.Name; Id = $dn }
}
foreach ($m in (Get-MgUserMemberOf -UserId $cloud.Id -All)) {
    $props = $m.AdditionalProperties
    if ($props.'@odata.type' -ne '#microsoft.graph.group') { continue }
    if (@($props.groupTypes) -contains 'DynamicMembership') { continue }
    if ($props.onPremisesSyncEnabled -eq $true) { continue }   # synced AD groups are listed above
    $review += [pscustomobject]@{ Type = 'Cloud assigned group'; Name = $props.displayName; Id = $m.Id }
}
foreach ($a in (Get-MgRoleManagementDirectoryRoleAssignment -Filter "principalId eq '$($cloud.Id)'" -All)) {
    $role = Get-MgRoleManagementDirectoryRoleDefinition -UnifiedRoleDefinitionId $a.RoleDefinitionId
    $review += [pscustomobject]@{ Type = 'Directory role (active)'; Name = $role.DisplayName; Id = $a.Id }
}

$parts = @()
if ($deptChange) { $parts += "department '$oldDept' -> '$newDept'" }
if ($titleChange) { $parts += "job title '$($ad.Title)' -> '$newTitle'" }
if ($managerChange) { $parts += "manager $oldManagerUpn -> $($newManager.UserPrincipalName)" }
if ($moveOU) { $parts += "move to $newOU" }
$what = ($parts -join ', ') + $(if ($SkipSync) { ', sync left to the batch' } else { ', delta sync' })

$applied = $false
$cloudState = 'Not run'
if ($PSCmdlet.ShouldProcess($UserPrincipalName, $what)) {
    $set = @{ Identity = $ad.ObjectGUID }
    if ($deptChange) { $set.Department = $newDept }
    if ($titleChange) { $set.Title = $newTitle }
    if ($managerChange) { $set.Manager = $newManager.DistinguishedName }
    if ($set.Count -gt 1) { Set-ADUser @set }
    if ($moveOU) { Move-ADObject -Identity $ad.ObjectGUID -TargetPath $newOU }
    Write-IamLog -Message "Moved $UserPrincipalName in AD. $what"
    $applied = $true
}
if ($applied -and $SkipSync) {
    $cloudState = 'Sync pending'
}
elseif ($applied) {
    $null = Invoke-IamDeltaSync -Server $cfg.EntraConnectServer -TimeoutSeconds $SyncTimeoutSeconds
    $after = Wait-IamCloudUser -UserId $cloud.Id -TimeoutSeconds 60
    if ($after -eq 'Deleted') {
        $cloudState = 'Deleted'
        Write-IamLog -Level ERROR -Message ("$UserPrincipalName no longer exists in Entra ID: $newOU is outside the sync scope. " +
            'Move the account back to a synced OU and run a delta sync, or restore it from Deleted users.')
    }
    elseif ($after) {
        $cloudState = 'Synced'
        Write-IamLog -Message "$UserPrincipalName synced. Dynamic groups update within minutes."
    }
    else {
        $cloudState = 'Not checked'
        Write-IamLog -Level WARN -Message "$UserPrincipalName did not answer in Entra ID within 60 seconds after the sync. Check the account before relying on the move."
    }
}

$csv = $null

if ($review.Count -gt 0) {
    $summary = ($review | ForEach-Object { "$($_.Type): $($_.Name)" }) -join '; '
    Write-IamLog -Level WARN -Message "$($review.Count) item(s) do not follow the move for ${UserPrincipalName}. Review with the new manager: $summary"
    if (-not $NoReviewCsv) {
        $csv = Get-IamOutputPath -Prefix 'HybridMoverReview'
        $reviewRows = @($review | Select-Object @{ n = 'Upn'; e = { $UserPrincipalName } }, @{ n = 'From'; e = { $oldDept } },
            @{ n = 'To'; e = { $newDept } }, Type, Name, Id)
        Export-IamCsv -InputObject $reviewRows -Path $csv
        Write-IamLog -Message "Review list: $csv"
    }
    if (-not $PassThru) { $review | Format-Table Type, Name -AutoSize }
}
else {
    Write-IamLog -Message "No AD groups, cloud assigned groups or active roles on $UserPrincipalName."
}

if ($PassThru) {
    [pscustomobject]@{
        Upn = $UserPrincipalName; Applied = $applied; Plan = $what
        FromDepartment = $oldDept; ToDepartment = $newDept
        FromTitle = $ad.Title; ToTitle = $(if ($titleChange) { $newTitle } else { $ad.Title })
        FromManager = $oldManagerUpn; ToManager = $(if ($managerChange) { $newManager.UserPrincipalName } else { $oldManagerUpn })
        FromOU = $oldOU; ToOU = $newOU; CloudId = $cloud.Id; Cloud = $cloudState
        Review = @($review); ReviewCsv = $csv
    }
}
