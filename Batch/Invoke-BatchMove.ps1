<#
.SYNOPSIS
    Moves many users from one CSV: cloud-only and synced users in the same file, one sync for the batch.
.DESCRIPTION
    For a reorganisation or a department rename: one row per user, the same checks as a single move.
      1. Checks the whole file before signing in: columns, UPNs, no duplicates, at most
         BatchMaxUsers rows (default 50).
      2. Finds out for each row whether the user lives in AD (hybrid) or in Entra ID (cloud-only).
      3. Previews every row with the right mover (-WhatIf). One blocked row stops the batch
         before anything changes, and the results CSV says which row and why.
      4. Moves every row. Cloud-only users through Cloud\Move-CloudUser.ps1, synced users
         through Hybrid\Move-HybridUser.ps1 with -SkipSync, so AD changes first for all of them.
      5. Runs one Entra Connect delta sync for all hybrid rows, then checks each one still
         exists in Entra ID (a new OU outside the sync scope deletes the cloud account).
    A row that fails during step 4 is recorded and the batch carries on with the next row.
    Writes a results CSV (BatchMove-*.csv, one line per row) and one review CSV
    (BatchMoveReview-*.csv) with the groups and roles that do not follow the move, for the new
    managers. Every move also gets its own audit line, as with a single move.
    With -WhatIf it stops after step 3: the results CSV shows what each row would do.
    Hybrid rows need the ActiveDirectory module (a domain-joined machine with RSAT) and the
    hybrid config keys. A synced user found only in Entra ID stops the row.
    Graph scopes and roles: the same as the two movers.
.PARAMETER CsvPath
    Columns UserPrincipalName and Department (required), JobTitle and Manager (optional). For
    synced users, use the AD UPN. Example: samples\movers.example.csv.
.PARAMETER Ticket
    Change or ticket reference, written to the log and the results CSV.
.PARAMETER PassThru
    Return the result rows instead of the summary table, for a caller such as a GUI.
.EXAMPLE
    .\Batch\Invoke-BatchMove.ps1 -CsvPath .\movers.csv -Ticket CHG1042 -WhatIf
.EXAMPLE
    .\Batch\Invoke-BatchMove.ps1 -CsvPath .\movers.csv -Ticket CHG1042
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$CsvPath,
    [Parameter(Mandatory)][string]$Ticket,
    [int]$SyncTimeoutSeconds = 600,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '..\Shared\IamAutomation.Common.psm1') -Force

if (-not "$Ticket".Trim()) { throw 'Ticket is empty. Nothing changed.' }
$Ticket = $Ticket.Trim()
$cfg = Import-IamConfig
if (-not (Test-Path -LiteralPath $CsvPath)) { throw "CSV not found: $CsvPath" }
$rows = ConvertTo-IamBatchMoveRow -Rows @(Import-Csv -LiteralPath $CsvPath -Encoding UTF8) -MaxRows (Get-IamBatchLimit -Config $cfg)

$root = Split-Path -Path $PSScriptRoot -Parent
$cloudMover = Join-Path -Path (Join-Path -Path $root -ChildPath 'Cloud') -ChildPath 'Move-CloudUser.ps1'
$hybridMover = Join-Path -Path (Join-Path -Path $root -ChildPath 'Hybrid') -ChildPath 'Move-HybridUser.ps1'

$adAvailable = [bool](Get-Module -ListAvailable -Name ActiveDirectory)
if ($adAvailable) { Import-IamAdModule }

# One sign-in with every scope either mover asks for, so the movers reuse it row after row.
Connect-IamGraph -TenantId $cfg.TenantId -Scopes 'User.ReadWrite.All', 'User.Read.All', 'GroupMember.Read.All', 'RoleManagement.Read.Directory'
Write-IamLog -Message "Batch move $Ticket from ${CsvPath}: $($rows.Count) user(s). AD module: $(if ($adAvailable) { 'yes' } else { 'no, cloud-only rows only' })."

function Invoke-BatchRow {
    # Runs the right mover for one row and returns its PassThru object.
    param([Parameter(Mandatory)]$Row, [Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][bool]$Preview)
    $splat = @{
        UserPrincipalName = $Row.UserPrincipalName
        Department        = $Row.Department
        PassThru          = $true
        NoReviewCsv       = $true
        WhatIf            = $Preview
        Confirm           = $false
    }
    if ($Row.JobTitle) { $splat.JobTitle = $Row.JobTitle }
    if ($Row.Manager) { $splat.Manager = $Row.Manager }
    if ($Source -eq 'Hybrid') {
        $splat.SkipSync = $true
        $mover = $hybridMover
    }
    else { $mover = $cloudMover }
    @(& $mover @splat) | Where-Object { $_ -and $_.PSObject.Properties.Name -contains 'Applied' } | Select-Object -Last 1
}

# ---- Preview every row: nothing changes unless all of them pass ----
$results = foreach ($r in $rows) {
    $res = [pscustomobject]@{
        Row = $r.Row; Upn = $r.UserPrincipalName; Source = ''; Status = ''; Plan = ''
        Department = $r.Department; JobTitle = $r.JobTitle; Manager = $r.Manager
        Cloud = ''; ReviewItems = 0; Ticket = $Ticket; Error = ''
        CloudId = $null; Review = @()
    }
    try {
        $res.Source = Resolve-IamUserSource -UserPrincipalName $r.UserPrincipalName -AdAvailable $adAvailable
        $p = Invoke-BatchRow -Row $r -Source $res.Source -Preview $true
        if (-not $p) { throw 'The mover returned no result.' }
        $res.Plan = $p.Plan
        $res.Status = if ($p.Plan -eq 'Nothing to change') { 'Nothing to change' } else { 'Ready' }
        $res.ReviewItems = @($p.Review).Count
    }
    catch {
        $res.Status = 'Blocked'
        $res.Error = $_.Exception.Message
        Write-IamLog -Level WARN -Message "Batch move ${Ticket}, row $($r.Row) ($($r.UserPrincipalName)) blocked: $($res.Error)"
    }
    $res
}
$results = @($results)

$columns = 'Row', 'Upn', 'Source', 'Status', 'Plan', 'Department', 'JobTitle', 'Manager', 'Cloud', 'ReviewItems', 'Ticket', 'Error'
$resultsCsv = Get-IamOutputPath -Prefix 'BatchMove'
$blocked = @($results | Where-Object Status -EQ 'Blocked')
$ready = @($results | Where-Object Status -EQ 'Ready')

if ($blocked.Count -gt 0) {
    foreach ($res in $ready) { $res.Status = 'Not run' }
    Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
    Write-IamLog -Level ERROR -Message ("Batch move ${Ticket}: $($blocked.Count) of $($results.Count) row(s) blocked (rows $(($blocked.Row) -join ', ')). " +
        "Nothing changed. Fix the CSV and run it again. Results: $resultsCsv")
    if ($PassThru) { return @($results | Select-Object -Property $columns) }
    $results | Format-Table Row, Upn, Source, Status, Error -AutoSize -Wrap
    return
}

if ($WhatIfPreference -or $ready.Count -eq 0 -or
    -not $PSCmdlet.ShouldProcess("$($ready.Count) user(s) from $CsvPath", "Move ($Ticket)")) {
    foreach ($res in $results) { if ($res.Status -eq 'Ready') { $res.Status = 'Previewed' } }
    Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
    Write-IamLog -Message ("Batch move ${Ticket} preview: $($ready.Count) to move, " +
        "$(@($results | Where-Object Status -EQ 'Nothing to change').Count) with nothing to change. Nothing changed. Results: $resultsCsv")
    if ($PassThru) { return @($results | Select-Object -Property $columns) }
    $results | Format-Table Row, Upn, Source, Status, Plan -AutoSize -Wrap
    return
}

# ---- Move: AD first for hybrid rows, the sync comes once at the end ----
foreach ($res in $ready) {
    $row = $rows | Where-Object Row -EQ $res.Row
    try {
        $p = Invoke-BatchRow -Row $row -Source $res.Source -Preview $false
        if (-not $p -or -not $p.Applied) { throw 'The mover did not apply the change.' }
        $res.Status = 'Moved'
        Write-IamLog -Message "Batch move ${Ticket}, row $($res.Row) ($($res.Upn)): moved. $($p.Plan)."
        $res.Plan = $p.Plan
        $res.Review = @($p.Review)
        $res.ReviewItems = $res.Review.Count
        if ($res.Source -eq 'Hybrid') {
            $res.CloudId = $p.CloudId
            $res.Cloud = 'Sync pending'
        }
    }
    catch {
        $res.Status = 'Failed'
        $res.Error = $_.Exception.Message
        Write-IamLog -Level ERROR -Message "Batch move ${Ticket}, row $($res.Row) ($($res.Upn)) failed: $($res.Error)"
    }
}

$hybridMoved = @($ready | Where-Object { $_.Status -eq 'Moved' -and $_.Source -eq 'Hybrid' })
if ($hybridMoved.Count -gt 0) {
    try {
        $null = Invoke-IamDeltaSync -Server $cfg.EntraConnectServer -TimeoutSeconds $SyncTimeoutSeconds
        foreach ($res in $hybridMoved) {
            $after = Wait-IamCloudUser -UserId $res.CloudId -TimeoutSeconds 60
            if ($after -eq 'Deleted') {
                $res.Cloud = 'Deleted'
                Write-IamLog -Level ERROR -Message ("$($res.Upn) no longer exists in Entra ID: its new OU is outside the sync scope. " +
                    'Move the account back to a synced OU and run a delta sync, or restore it from Deleted users.')
            }
            elseif ($after) { $res.Cloud = 'Synced' }
            else {
                $res.Cloud = 'Not checked'
                Write-IamLog -Level WARN -Message "$($res.Upn) did not answer in Entra ID within 60 seconds after the sync. Check the account."
            }
        }
    }
    catch {
        Write-IamLog -Level ERROR -Message ("Batch move ${Ticket}: the AD changes are done, but the delta sync failed: $($_.Exception.Message). " +
            'Run a delta sync on the Entra Connect server; the cloud side follows then.')
    }
}

$review = @(foreach ($res in $ready) {
        foreach ($item in $res.Review) {
            [pscustomobject]@{ Row = $res.Row; Upn = $res.Upn; To = $res.Department; Type = $item.Type; Name = $item.Name; Id = $item.Id }
        }
    })
if ($review.Count -gt 0) {
    $reviewCsv = Get-IamOutputPath -Prefix 'BatchMoveReview'
    Export-IamCsv -InputObject $review -Path $reviewCsv
    Write-IamLog -Level WARN -Message "Batch move ${Ticket}: $($review.Count) group or role item(s) do not follow the move. Review with the new managers: $reviewCsv"
}

Export-IamCsv -InputObject @($results | Select-Object -Property $columns) -Path $resultsCsv
$moved = @($results | Where-Object Status -EQ 'Moved').Count
$failed = @($results | Where-Object Status -EQ 'Failed').Count
$same = @($results | Where-Object Status -EQ 'Nothing to change').Count
$level = if ($failed) { 'ERROR' } else { 'INFO' }
Write-IamLog -Level $level -Message ("Batch move ${Ticket}: $moved moved, $same with nothing to change, $failed failed" +
    "$(if ($hybridMoved.Count) { ", one delta sync for $($hybridMoved.Count) hybrid user(s)" }). Results: $resultsCsv")

if ($PassThru) { return @($results | Select-Object -Property $columns) }
$results | Format-Table Row, Upn, Source, Status, Cloud, ReviewItems, Error -AutoSize -Wrap
