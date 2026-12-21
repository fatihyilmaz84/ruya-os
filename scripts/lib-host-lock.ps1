# Host-wide locks (RUY-1969): one named mutex per shared resource of this PC, dot-sourced by dev.ps1.
#   Local\RuyaOS-shots     the desktop (a shots run's windows take each other's activation)
#   Local\RuyaOS-fulltest  the CPU (one full `dev.ps1 test` at a time; four lanes at once slow each
#                          other into the section hangs of RUY-1949 and all finish later than in turn); free-space.ps1
#                          holds it too while it shuts WSL down, where the fixtures run (RUY-1968)
#   Local\RuyaOS-wsl-compact  WSL's disk while free-space.ps1 compacts it: lib-bash.ps1's Invoke-LinuxBash fails at once
# The mutex is the lock: the process that holds it and dies releases it (AbandonedMutexException = the
# caller owns it now, "taken over"), so there is no stale-pid code. The info file (pid, worktree, start)
# is advice for the waiters' message only.

function Get-HostLockDir {
    if ($env:RUYA_LOCK_DIR) { return $env:RUYA_LOCK_DIR }
    return (Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "RuyaOS-locks")
}

# Waits for the mutex $Name. Returns an object: State = "held" (release it with Exit-HostLock), "timeout"
# (waited longer than $TimeoutSec) or "gaveup" ($GiveUp returned true while waiting); Abandoned = the
# previous holder died with it. $InfoName: the file in Get-HostLockDir that says who holds it.
function Enter-HostLock([string]$Name, [string]$InfoName, [string]$Worktree, [double]$TimeoutSec = 5400,
                        [scriptblock]$GiveUp = $null, [string]$Resource = "the lock", [double]$NoteEverySec = 180) {
    $mutex = New-Object System.Threading.Mutex($false, $Name)
    $info = Join-Path (Get-HostLockDir) $InfoName
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $got = $false; $abandoned = $false; $nextNote = 0.0
    while (-not $got) {
        try { $got = $mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
        if ($got) { break }
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSec) {
            $mutex.Dispose()
            Write-Host ("    FAILED to get {0}: waited {1:N0} min (limit {2:N0} min); the holder is still running: {3}" -f $Resource, ($clock.Elapsed.TotalMinutes), ($TimeoutSec / 60), (Get-HostLockHolder $info)) -ForegroundColor Red
            return [pscustomobject]@{ State = "timeout"; Mutex = $null; Abandoned = $false; Info = $info }
        }
        if ($GiveUp -and (& $GiveUp)) {
            $mutex.Dispose()
            return [pscustomobject]@{ State = "gaveup"; Mutex = $null; Abandoned = $false; Info = $info }
        }
        if ($clock.Elapsed.TotalSeconds -ge $nextNote) {
            Write-Host "    waiting for $Resource ($(Get-HostLockHolder $info)); waited $([int]$clock.Elapsed.TotalMinutes) min so far"
            $nextNote = $clock.Elapsed.TotalSeconds + $NoteEverySec
        }
        try { $got = $mutex.WaitOne(1000) }
        catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
    }
    if ($abandoned) { Write-Host "    taking over ${Resource}: its holder ended without releasing it ($(Get-HostLockHolder $info))" -ForegroundColor Yellow }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $info) | Out-Null
        $record = @{ pid = $PID; worktree = $Worktree; started = (Get-Date).ToString("o") } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($info, $record)
    } catch { }          # advice only: a folder that can't be written never stops the run
    return [pscustomobject]@{ State = "held"; Mutex = $mutex; Abandoned = $abandoned; Info = $info }
}

function Exit-HostLock($Lock) {
    if (-not $Lock -or $Lock.State -ne "held") { return }
    try { Remove-Item -LiteralPath $Lock.Info -ErrorAction SilentlyContinue } catch { }
    $Lock.Mutex.ReleaseMutex()
    $Lock.Mutex.Dispose()
}

# "the run of <worktree>, pid N, since HH:mm" from the info file; says so when there is none.
function Get-HostLockHolder([string]$Info) {
    try {
        $r = Get-Content -Raw -LiteralPath $Info -ErrorAction Stop | ConvertFrom-Json
        return "held by $($r.worktree), pid $($r.pid), since $(([datetime]$r.started).ToString('HH:mm'))"
    } catch { return "holder unknown" }
}
