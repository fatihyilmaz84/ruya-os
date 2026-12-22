# The pending record of revert-check.ps1 (RUY-752, RUY-2049): which file of a checkout holds a planted mutation, and its
# original bytes. Dot-source it. revert-check.ps1 writes and restores it; dev.ps1 refuses to run while one is there, and
# .githooks/pre-commit refuses the commit (it looks for the same file name itself, without PowerShell).
#
# It is <checkout>\output\revert-check-pending.json (git-ignored): { path, bytes (base64), pid, processStart (UTC ticks) }.
# While the process that wrote it runs, only that run restores the file. A record whose process is gone, or that names
# none (an older one), was left by a killed run.
. (Join-Path $PSScriptRoot "lib-host-lock.ps1")      # Test-HostLockProcess

$RevertRecordName = "revert-check-pending.json"

# The record in $Dir, $null when there is none: { Path; File; Bytes; Owner (pid); Alive; Problem ("" = readable) }.
function Read-RevertRecord([string]$Dir) {
    $path = Join-Path $Dir $RevertRecordName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $r = [pscustomobject]@{ Path = $path; File = ""; Bytes = $null; Owner = 0; Alive = $false; Problem = "" }
    try {
        $raw = Get-Content -Raw -LiteralPath $path -ErrorAction Stop | ConvertFrom-Json
        $r.Bytes = [Convert]::FromBase64String([string]$raw.bytes)
        $r.File = [string]$raw.path
        if (-not $r.File) { throw "the record names no file" }
        if ($raw.pid) { $r.Owner = [int]$raw.pid; $r.Alive = Test-HostLockProcess $raw }
    } catch { $r.Problem = $_.Exception.Message }
    return $r
}

# Puts the record down for this process, whole or not at all. False when another run's record is there already.
function New-RevertRecord([string]$Dir, [string]$File, [byte[]]$Bytes) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $start = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
    $text = @{ path = $File; bytes = [Convert]::ToBase64String($Bytes); pid = $PID; processStart = $start } | ConvertTo-Json -Compress
    $temp = Join-Path $Dir "$RevertRecordName.$PID"
    [IO.File]::WriteAllText($temp, $text, (New-Object Text.UTF8Encoding($false)))
    try { [IO.File]::Move($temp, (Join-Path $Dir $RevertRecordName)); return $true }          # Move never replaces a file
    catch { Remove-Item -LiteralPath $temp -Force; return $false }
}

# Why nothing may be built or tested in this checkout now: a planted mutation may be in it. "" = no record, or the
# record of the run this process belongs to (revert-check.ps1 sets RUYA_REVERT_CHECK_PID for what it starts).
function Get-RevertRefusal([string]$Repo) {
    $r = Read-RevertRecord (Join-Path $Repo "output")
    if (-not $r -or ($r.Alive -and "$($r.Owner)" -eq $env:RUYA_REVERT_CHECK_PID)) { return "" }
    $file = if ($r.File) { $r.File } else { "a file it does not name ($($r.Problem))" }
    if ($r.Alive) { return "a revert check (pid $($r.Owner)) is running in this checkout and has mutated ${file}: wait until it has ended" }
    return "a killed revert check left its mutation in ${file} ($($r.Path)); restore it: .\scripts\revert-check.ps1 -Restore"
}
