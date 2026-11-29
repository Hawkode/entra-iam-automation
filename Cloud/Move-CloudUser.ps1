<#
.SYNOPSIS
    Moves a cloud-only user to a new department and lists access that does not move with them.

.DESCRIPTION
    Changes the department (and optionally the job title). The Dept- dynamic groups then
    add the user to the new department group and remove them from the old one, usually
    within minutes.

    Dynamic groups only cover access tied to department. Assigned group memberships and
    active directory roles stay with the user after a move, which is how privilege creep
    builds up. The script lists them for review and removes nothing: each one needs a
    decision from the new manager or the access owner.

    Manager: -Manager sets the new manager (must exist and be enabled). If the department
    changes without -Manager, the script warns that the old manager stays. The leavers use
    the manager to hand over the mailbox, so a stale manager gets the wrong mailbox later.
    To change only the manager, pass the user's current department.

    Cloud-only: stops if the user is synced from AD. Use Hybrid\Move-HybridUser.ps1 for those.

    Graph scopes (delegated): User.ReadWrite.All, GroupMember.Read.All, RoleManagement.Read.Directory
    Entra role for the signed-in admin: User Administrator

.PARAMETER PassThru
    Return one result object instead of the review table, for a caller such as a GUI:
    Upn, Applied, Plan, From/To department, title and manager, Review (the items that do
    not follow the move) and ReviewCsv. Also returned under -WhatIf (Applied is
    $false), since the review is read-only.
.PARAMETER NoReviewCsv
    Log the review items but write no review CSV. For Batch\Invoke-BatchMove.ps1, which writes
    one review file for the whole batch.
.EXAMPLE
    .\Cloud\Move-CloudUser.ps1 -UserPrincipalName sofia.novak@contoso.onmicrosoft.com -Department HR -WhatIf
.EXAMPLE
    .\Cloud\Move-CloudUser.ps1 -UserPrincipalName sofia.novak@contoso.onmicrosoft.com -Department HR -JobTitle 'HR Assistant' -Manager sofia.rossi@contoso.onmicrosoft.com
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$UserPrincipalName,
    [Parameter(Mandatory)][string]$Department,
    [string]$JobTitle,
    [string]$Manager,
    [switch]$PassThru,
    [switch]$NoReviewCsv
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..\Shared\IamAutomation.Common.psm1') -Force

$cfg = Import-IamConfig -Require AllowedDepartments
$allowed = @($cfg.AllowedDepartments)
$newDept = $allowed | Where-Object { $_ -eq $Department.Trim() } | Select-Object -First 1
if (-not $newDept) { throw "Department '$Department' is not allowed. Allowed: $($allowed -join ', ')" }

Connect-IamGraph -TenantId $cfg.TenantId -Scopes 'User.ReadWrite.All', 'GroupMember.Read.All', 'RoleManagement.Read.Directory'

$null = Assert-IamSyncState -UserPrincipalName $UserPrincipalName -Expected Cloud
$user = Get-MgUser -UserId $UserPrincipalName -Property Id, DisplayName, UserPrincipalName, Department, JobTitle, AccountEnabled

if (-not $user.AccountEnabled) { throw "$UserPrincipalName is disabled. Movers apply to active users only." }

# Manager: validate the new one before any change, read the current one for the plan.
$newManager = $null
if ($Manager) {
    if ($Manager.Trim() -eq $user.UserPrincipalName) { throw 'A user cannot be their own manager. Nothing changed.' }
    $newManager = Get-IamValidManager -UserPrincipalName $Manager -Source Cloud
}
$oldManager = Get-IamCloudManager -UserId $user.Id
$oldManagerUpn = if ($oldManager) { $oldManager.UserPrincipalName } else { '(none)' }
$managerChange = $newManager -and (-not $oldManager -or $oldManager.Id -ne $newManager.Id)

$oldDept = $user.Department
$newTitle = if ($JobTitle) { $JobTitle.Trim() } else { $null }
$deptChange = $oldDept -cne $newDept
$titleChange = $newTitle -and $newTitle -cne $user.JobTitle
if (-not $deptChange -and -not $titleChange -and -not $managerChange) {
    Write-IamLog -Message "$UserPrincipalName is already in $newDept with that title and manager. Nothing to change."
    if ($PassThru) {
        [pscustomobject]@{
            Upn = $user.UserPrincipalName; Applied = $false; Plan = 'Nothing to change'
            FromDepartment = $oldDept; ToDepartment = $newDept; FromTitle = $user.JobTitle; ToTitle = $user.JobTitle
            FromManager = $oldManagerUpn; ToManager = $oldManagerUpn; Review = @(); ReviewCsv = $null
        }
    }
    return
}

if ($deptChange -and -not $Manager) { Write-IamManagerWarning -UserPrincipalName $UserPrincipalName -CurrentManager $oldManager }

# Access that does not follow the department: assigned groups and active directory roles.
# Read-only, so it runs and writes its CSV under -WhatIf too.
$review = @()
foreach ($m in (Get-MgUserMemberOf -UserId $user.Id -All)) {
    $props = $m.AdditionalProperties
    if ($props.'@odata.type' -ne '#microsoft.graph.group') { continue }
    if (@($props.groupTypes) -contains 'DynamicMembership') { continue }
    $review += [pscustomobject]@{ Type = 'Assigned group'; Name = $props.displayName; Id = $m.Id }
}
foreach ($a in (Get-MgRoleManagementDirectoryRoleAssignment -Filter "principalId eq '$($user.Id)'" -All)) {
    $role = Get-MgRoleManagementDirectoryRoleDefinition -UnifiedRoleDefinitionId $a.RoleDefinitionId
    $review += [pscustomobject]@{ Type = 'Directory role (active)'; Name = $role.DisplayName; Id = $a.Id }
}

$body = @{}
$parts = @()
if ($deptChange) { $body.Department = $newDept; $parts += "department '$oldDept' -> '$newDept'" }
if ($titleChange) { $body.JobTitle = $newTitle; $parts += "job title '$($user.JobTitle)' -> '$newTitle'" }
if ($managerChange) { $parts += "manager $oldManagerUpn -> $($newManager.UserPrincipalName)" }
$what = $parts -join ', '

$applied = $false
if ($PSCmdlet.ShouldProcess($UserPrincipalName, $what)) {
    if ($body.Count -gt 0) { Update-MgUser -UserId $user.Id -BodyParameter $body }
    if ($managerChange) { Set-IamCloudManager -UserId $user.Id -ManagerId $newManager.Id -Confirm:$false }
    $msg = "Moved $UserPrincipalName. $what."
    if ($deptChange) { $msg += ' Dynamic groups update within minutes.' }
    Write-IamLog -Message $msg
    $applied = $true
}

$csv = $null

if ($review.Count -gt 0) {
    $summary = ($review | ForEach-Object { "$($_.Type): $($_.Name)" }) -join '; '
    Write-IamLog -Level WARN -Message "$($review.Count) item(s) do not follow the move for ${UserPrincipalName}. Review with the new manager: $summary"

    if (-not $NoReviewCsv) {
        $csv = Get-IamOutputPath -Prefix 'MoverReview'
        $reviewRows = @($review | Select-Object @{ n = 'Upn'; e = { $UserPrincipalName } }, @{ n = 'From'; e = { $oldDept } },
            @{ n = 'To'; e = { $newDept } }, Type, Name, Id)
        Export-IamCsv -InputObject $reviewRows -Path $csv
        Write-IamLog -Message "Review list: $csv"
    }

    if (-not $PassThru) { $review | Format-Table Type, Name -AutoSize }
}
else {
    Write-IamLog -Message "No assigned groups or active roles on $UserPrincipalName. All group access follows the department."
}

if ($PassThru) {
    [pscustomobject]@{
        Upn = $user.UserPrincipalName; Applied = $applied; Plan = $what
        FromDepartment = $oldDept; ToDepartment = $newDept
        FromTitle = $user.JobTitle; ToTitle = $(if ($titleChange) { $newTitle } else { $user.JobTitle })
        FromManager = $oldManagerUpn; ToManager = $(if ($managerChange) { $newManager.UserPrincipalName } else { $oldManagerUpn })
        Review = @($review); ReviewCsv = $csv
    }
}