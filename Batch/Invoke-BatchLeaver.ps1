<#
.SYNOPSIS
    Offboards several leavers from one CSV: cloud-only and synced users in the same file, each one in full.
.DESCRIPTION
    For a site closure or a group of leavers on the same day. Safer than speed:
      1. Checks the whole file before signing in: columns, UPNs, a ticket on every row, no
         duplicates, at most BatchMaxLeavers rows (default 10).
      2. Finds out for each row whether the user lives in AD (hybrid) or in Entra ID (cloud-only).
      3. Previews every row with the right leaver (-WhatIf). The leavers' own refusals apply to
         each row: break-glass accounts, your own account, AD protected accounts. One blocked
         row stops the batch before anything changes.
      4. Asks for the count: -ExpectedCount must equal the number of users it will offboard.
      5. Offboards the users one after another, each in full: a hybrid leaver runs its own AD
         steps, sync and Entra steps before the next user starts. A stop halfway never leaves a
         user disabled in AD but still signed in to the cloud.
    A row that fails is recorded and the batch carries on with the next user, so one problem
    does not leave the others with access. Each user also gets the leaver's own CSV and audit
    lines. Writes BatchLeaver-*.csv, one line per row: source, ticket, status, plan, manual
    follow-up, the leaver's CSV and any error.
    Mailbox conversion is not part of the batch: offboard those users one at a time with
    -ConvertMailbox.
    With -WhatIf it stops after step 3: the results CSV shows the plan for every row.
.PARAMETER CsvPath
    Columns UserPrincipalName and Ticket, both required on every row. For synced users, use the
    AD UPN. Example: samples\leavers.example.csv.
.PARAMETER ExpectedCount
    The number of users you expect to offboard. Required for a real run: it must match the number
    of users in the file, all of them previewed clean.
.PARAMETER KeepLicense
    Leave licences on every user in the batch.
.PARAMETER RemoveAuthMethods
    Also remove MFA methods from every user in the batch.
.PARAMETER PassThru
    Return the result rows instead of the summary table, for a caller such as a GUI.
.EXAMPLE
    .\Batch\Invoke-BatchLeaver.ps1 -CsvPath .\leavers.csv -WhatIf
.EXAMPLE
    .\Batch\Invoke-BatchLeaver.ps1 -CsvPath .\leavers.csv -ExpectedCount 3
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$CsvPath,
    [int]$ExpectedCount = -1,
    [switch]$KeepLicense,
    [switch]$RemoveAuthMethods,
    [int]$SyncTimeoutSeconds = 600,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..\Shared\IamAutomation.Common.psm1') -Force

$cfg = Import-IamConfig -Require BreakGlassUpns
if (-not (Test-Path -LiteralPath $CsvPath)) { throw "CSV not found: $CsvPath" }
$limit = Get-IamBatchLimit -Config $cfg -Key BatchMaxLeavers -Default 10 -Max 50
$rows = ConvertTo-IamBatchLeaverRow -Rows @(Import-Csv -LiteralPath $CsvPath -Encoding UTF8) -MaxRows $limit
if (-not $WhatIfPreference -and $ExpectedCount -lt 0) {
    throw 'A real run needs -ExpectedCount: the number of users you expect to offboard. Preview with -WhatIf first. Nothing changed.'
}

$root = Split-Path -Path $PSScriptRoot -Parent
$cloudLeaver = Join-Path -Path (Join-Path -Path $root -ChildPath 'Cloud') -ChildPath 'Disable-CloudLeaver.ps1'
$hybridLeaver = Join-Path -Path (Join-Path -Path $root -ChildPath 'Hybrid') -ChildPath 'Disable-HybridLeaver.ps1'

$adAvailable = [bool](Get-Module -ListAvailable -Name ActiveDirectory)
if ($adAvailable) { Import-IamAdModule }

# One sign-in with every scope either leaver asks for, so the leavers reuse it row after row.
$scopes = @('User.ReadWrite.All', 'User-PasswordProfile.ReadWrite.All', 'GroupMember.ReadWrite.All', 'RoleManagement.Read.Directory', 'Directory.Read.All')
if ($RemoveAuthMethods) { $scopes += 'UserAuthenticationMethod.ReadWrite.All' }
Connect-IamGraph -TenantId $cfg.TenantId -Scopes $scopes
Write-IamLog -Message "Batch leaver from ${CsvPath}: $($rows.Count) user(s). AD module: $(if ($adAvailable) { 'yes' } else { 'no, cloud-only rows only' })."

function Invoke-BatchLeaverRow {
    # Runs the right leaver for one row and returns its PassThru object.
    param(
        [Parameter(Mandatory)]$Row,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][bool]$Preview,
        [bool]$Keep,
        [bool]$RemoveAuth,
        [int]$Timeout
    )
    $splat = @{
        UserPrincipalName = $Row.UserPrincipalName
        PassThru          = $true
        WhatIf            = $Preview
        Confirm           = $false
    }
    if ($Keep) { $splat.KeepLicense = $true }
    if ($RemoveAuth) { $splat.RemoveAuthMethods = $true }
    if ($Source -eq 'Hybrid') {
        $splat.Ticket = $Row.Ticket
        $splat.SyncTimeoutSeconds = $Timeout
        $leaver = $hybridLeaver
    }
    else { $leaver = $cloudLeaver }
    @(& $leaver @splat) | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'Applied' } | Select-Object -Last 1
}

$rowOptions = @{ Keep = $KeepLicense.IsPresent; RemoveAuth = $RemoveAuthMethods.IsPresent; Timeout = $SyncTimeoutSeconds }

# ---- Preview every row: nothing changes unless all of them pass ----
$results = @(foreach ($r in $rows) {
        $res = [pscustomobject]@{
            Row = $r.Row; Upn = $r.UserPrincipalName; Source = ''; Ticket = $r.Ticket; Status = ''
            Plan = ''; Manual = ''; LeaverCsv = ''; Error = ''
        }
        try {
            $res.Source = Resolve-IamUserSource -UserPrincipalName $r.UserPrincipalName -AdAvailable $adAvailable
            $p = Invoke-BatchLeaverRow -Row $r -Source $res.Source -Preview $true @rowOptions
            if (-not $p) { throw 'The leaver returned no result.' }
            $res.Plan = (@($p.Plan) -join '; ')
            $res.Manual = (@($p.Manual) -join '; ')
            $res.Status = 'Ready'
        }
        catch {
            $res.Status = 'Blocked'
            $res.Error = $_.Exception.Message
            Write-IamLog -Level WARN -Message "Batch leaver, row $($r.Row) ($($r.UserPrincipalName), $($r.Ticket)) blocked: $($res.Error)"
        }
        $res
    })

$columns = 'Row', 'Upn', 'Source', 'Ticket', 'Status', 'Plan', 'Manual', 'LeaverCsv', 'Error'
$resultsCsv = Get-IamOutputPath -Prefix 'BatchLeaver'
$blocked = @($results | Where-Object Status -EQ 'Blocked')
$ready = @($results | Where-Object Status -EQ 'Ready')

if ($blocked.Count -gt 0) {
    foreach ($res in $ready) { $res.Status = 'Not run' }
    Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
    Write-IamLog -Level ERROR -Message ("Batch leaver: $($blocked.Count) of $($results.Count) row(s) blocked (rows $(($blocked.Row) -join ', ')). " +
        "Nothing changed. Fix the CSV and run it again. Results: $resultsCsv")
    if ($PassThru) { return @($results | Select-Object -Property $columns) }
    $results | Format-Table Row, Upn, Source, Status, Error -AutoSize -Wrap
    return
}

if ($WhatIfPreference -or $ready.Count -eq 0) {
    foreach ($res in $results) { if ($res.Status -eq 'Ready') { $res.Status = 'Previewed' } }
    Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
    Write-IamLog -Message "Batch leaver preview: $($ready.Count) to offboard. Nothing changed. Run again with -ExpectedCount $($ready.Count). Results: $resultsCsv"
    if ($PassThru) { return @($results | Select-Object -Property $columns) }
    $results | Format-Table Row, Upn, Source, Status, Plan -AutoSize -Wrap
    return
}

# The count check: a typed number, so a wrong file cannot run on autopilot.
if ($ExpectedCount -ne $ready.Count) {
    foreach ($res in $ready) { $res.Status = 'Not run' }
    Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
    Write-IamLog -Level ERROR -Message ("Batch leaver: -ExpectedCount is $ExpectedCount, but the preview found $($ready.Count) user(s) to offboard. " +
        "Nothing changed. Check the CSV. Results: $resultsCsv")
    if ($PassThru) { return @($results | Select-Object -Property $columns) }
    $results | Format-Table Row, Upn, Source, Status, Plan -AutoSize -Wrap
    return
}

if (-not $PSCmdlet.ShouldProcess("$($ready.Count) leaver(s) from $CsvPath", 'Offboard')) { return }

# ---- Offboard: one user at a time, each in full ----
foreach ($res in $ready) {
    $row = $rows | Where-Object Row -EQ $res.Row
    try {
        $p = Invoke-BatchLeaverRow -Row $row -Source $res.Source -Preview $false @rowOptions
        if (-not $p -or -not $p.Applied) { throw 'The leaver did not apply the change.' }
        $res.Manual = (@($p.Manual) -join '; ')
        $res.LeaverCsv = "$($p.Csv)"
        $res.Status = if (@($p.Manual).Count) { 'Done, check' } else { 'Done' }
        Write-IamLog -Message "Batch leaver, row $($res.Row) ($($res.Upn), $($res.Ticket)): offboarded. $(if ($res.Manual) { "Manual: $($res.Manual)" } else { 'No manual items.' })"
    }
    catch {
        $res.Status = 'Failed'
        $res.Error = $_.Exception.Message
        Write-IamLog -Level ERROR -Message "Batch leaver, row $($res.Row) ($($res.Upn), $($res.Ticket)) failed: $($res.Error). Check this user by hand."
    }
}

Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
$done = @($results | Where-Object { $_.Status -like 'Done*' }).Count
$check = @($results | Where-Object Status -EQ 'Done, check').Count
$failed = @($results | Where-Object Status -EQ 'Failed').Count
$level = if ($failed) { 'ERROR' } elseif ($check) { 'WARN' } else { 'INFO' }
Write-IamLog -Level $level -Message ("Batch leaver: $done offboarded ($check with manual items), $failed failed. Results: $resultsCsv")

if ($PassThru) { return @($results | Select-Object -Property $columns) }
$results | Format-Table Row, Upn, Source, Status, Manual, Error -AutoSize -Wrap
