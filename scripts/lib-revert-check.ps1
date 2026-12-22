# The pending record of revert-check.ps1 (RUY-752, RUY-2049): which file of a checkout holds a planted mutation, and its
# original bytes. Dot-source it. revert-check.ps1 writes and restores it; dev.ps1 refuses to run while one is there, and
# .githooks/pre-commit refuses the commit (it looks for the same file name itself, without PowerShell).
#
# It is <checkout>\output\revert-check-pending.json (git-ignored): { path, bytes (base64), mutated
# (SHA-256 of the file with the mutation in it), pid, processStart (UTC ticks) }.
# While the process that wrote it runs, only that run restores the file. A record whose process is gone, or that names
# none, was left by a killed run. The record goes only when the file is known to hold its original again.
. (Join-Path $PSScriptRoot "lib-host-lock.ps1")      # Test-HostLockProcess

$RevertRecordName = "revert-check-pending.json"

# The record in $Dir, $null when there is none: { Path; File; Bytes; Mutated; Owner (pid); Alive; Problem
# ("" = readable) }.
function Read-RevertRecord([string]$Dir) {
    $path = Join-Path $Dir $RevertRecordName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $r = [pscustomobject]@{ Path = $path; File = ""; Bytes = $null; Mutated = ""; Owner = 0; Alive = $false; Problem = "" }
    try {
        $raw = Get-Content -Raw -LiteralPath $path -ErrorAction Stop | ConvertFrom-Json
        $r.Bytes = [Convert]::FromBase64String([string]$raw.bytes)
        $r.File = [string]$raw.path
        $r.Mutated = [string]$raw.mutated
        if (-not $r.File) { throw "the record names no file" }
        if ($raw.pid) { $r.Owner = [int]$raw.pid; $r.Alive = Test-HostLockProcess $raw }
    } catch { $r.Problem = $_.Exception.Message }
    return $r
}

function Get-RevertHash([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)) } finally { $sha.Dispose() }
}

# Puts the record down for this process, whole or not at all, and returns it. $null when another run's record is there already.
function New-RevertRecord([string]$Dir, [string]$File, [byte[]]$Bytes, [byte[]]$MutatedBytes) {
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $path = Join-Path $Dir $RevertRecordName
    $start = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
    $hash = Get-RevertHash $MutatedBytes
    $text = @{ path = $File; bytes = [Convert]::ToBase64String($Bytes); mutated = $hash; pid = $PID; processStart = $start } | ConvertTo-Json -Compress
    $temp = "$path.$PID"
    [IO.File]::WriteAllText($temp, $text, (New-Object Text.UTF8Encoding($false)))
    try { [IO.File]::Move($temp, $path) }          # Move never replaces a file
    catch { Remove-Item -LiteralPath $temp -Force; return $null }
    return [pscustomobject]@{ Path = $path; File = $File; Bytes = $Bytes; Mutated = $hash; Owner = $PID; Alive = $true; Problem = "" }
}

# Puts the original back and ends the record: { Done; Restored; Text }. Only a file that is exactly the mutated one is
# written: anything else is somebody's work since. When it is not Done, the file is as it was found or as the failed
# write left it, and the record stays, so the hook and dev.ps1 go on refusing; Text says what to do.
function Restore-RevertRecord($Record) {
    $byHand = "then delete the record by hand: $($Record.Path)"
    if ($Record.Problem) {
        return [pscustomobject]@{ Done = $false; Restored = $false; Text = "the record of a killed revert check cannot be read ($($Record.Problem)), so a mutation may be left in a file it does not name. Look for it with git diff, $byHand" }
    }
    $original = Get-RevertHash $Record.Bytes
    $restored = $false
    try {
        $now = if (Test-Path -LiteralPath $Record.File -PathType Leaf) { Get-RevertHash ([IO.File]::ReadAllBytes($Record.File)) } else { "" }
        if ($now -ne $original) {
            if (-not $now -or $now -ne $Record.Mutated) {
                $copy = "$($Record.Path).original"
                [IO.File]::WriteAllBytes($copy, $Record.Bytes)
                $what = if ($now) { "has changed since the mutation" } else { "is not there any more" }
                return [pscustomobject]@{ Done = $false; Restored = $false; Text = "$($Record.File) $what, so it is left alone. Its content from before the mutation is in ${copy}: compare, take the mutation out, $byHand" }
            }
            [IO.File]::WriteAllBytes($Record.File, $Record.Bytes)
            if ((Get-RevertHash ([IO.File]::ReadAllBytes($Record.File))) -ne $original) { throw "it does not read back as it was written" }
            (Get-Item -LiteralPath $Record.File).LastWriteTime = Get-Date      # the next build recompiles it
            $restored = $true
        }
        if (Test-Path -LiteralPath $Record.Path) { [IO.File]::Delete($Record.Path) }
    } catch {
        $why = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        return [pscustomobject]@{ Done = $false; Restored = $restored; Text = "could not restore $($Record.File) and end its record: $why Try again: .\scripts\revert-check.ps1 -Restore" }
    }
    return [pscustomobject]@{ Done = $true; Restored = $restored; Text = "" }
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
