# Host-wide locks (RUY-1969): one named mutex per shared resource of this PC, dot-sourced by dev.ps1.
#   Local\RuyaOS-shots     the desktop (a shots run's windows take each other's activation)
#   Local\RuyaOS-fulltest  the CPU (one full `dev.ps1 test` at a time; four lanes at once slow each
#                          other into the section hangs of RUY-1949 and all finish later than in turn); free-space.ps1
#                          holds it too while it shuts WSL down, where the fixtures run (RUY-1968)
#   Local\RuyaOS-wsl-compact  WSL's disk while free-space.ps1 compacts it: lib-bash.ps1's Invoke-LinuxBash fails at once
# The mutex is the lock: the process that holds it and dies releases it (AbandonedMutexException = the
# caller owns it now, "taken over"), so there is no stale-pid code. The info file (pid, worktree, start)
# is advice for the waiters' message only.
# Local\ or Global\ (RUY-1978/1989): Local\. Every run that must queue (the builders' shells, the lead's
# gates, the owner's sessions) runs in this one Windows logon session; Global\ would only add the
# cross-session case (an SSH or scheduled-task run), which this PC does not have. Such a run would not
# queue: dev-setup.md says so.
# A waiter that is killed from outside runs no code, so it leaves a wait record while it waits (RUY-1989):
# the next dev.ps1 run in that worktree prints "killed while waiting at N min" (Show-HostLockWaitRecords).

# `dev.ps1 test` exit code when the full-test lock was not obtained: nothing was tested, this is no red run.
$HostLockNotRunExit = 3

function Get-HostLockDir {
    if ($env:RUYA_LOCK_DIR) { return $env:RUYA_LOCK_DIR }
    return (Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "RuyaOS-locks")
}

# Waits for the mutex $Name. Returns an object: State = "held" (release it with Exit-HostLock), "timeout"
# (waited longer than $TimeoutSec: a wait failure, nothing ran; WaitedMin and Holder say how long and for whom)
# or "gaveup" ($GiveUp returned true while waiting); Abandoned = the previous holder died with it. $InfoName:
# the file in Get-HostLockDir that says who holds it. While it waits it keeps a wait record for the worktree
# (Get-HostLockWaitRecord) that a killed waiter leaves behind.
function Enter-HostLock([string]$Name, [string]$InfoName, [string]$Worktree, [double]$TimeoutSec = 5400,
                        [scriptblock]$GiveUp = $null, [string]$Resource = "the lock", [double]$NoteEverySec = 180) {
    $mutex = New-Object System.Threading.Mutex($false, $Name)
    $info = Join-Path (Get-HostLockDir) $InfoName
    $waitRecord = Get-HostLockWaitRecord $InfoName $Worktree
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $got = $false; $abandoned = $false; $nextNote = 0.0
    try {
        while (-not $got) {
            try { $got = $mutex.WaitOne(0) }
            catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
            if ($got) { break }
            $waited = $clock.Elapsed.TotalMinutes
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSec) {
                $mutex.Dispose()
                $holder = Get-HostLockHolder $info
                Write-Host ("    gave up waiting for {0}: waited {1:N0} min (limit {2:N0} min); the holder is still running: {3}" -f $Resource, $waited, ($TimeoutSec / 60), $holder) -ForegroundColor Yellow
                return [pscustomobject]@{ State = "timeout"; Mutex = $null; Abandoned = $false; Info = $info; WaitedMin = $waited; Holder = $holder }
            }
            if ($GiveUp -and (& $GiveUp)) {
                $mutex.Dispose()
                return [pscustomobject]@{ State = "gaveup"; Mutex = $null; Abandoned = $false; Info = $info; WaitedMin = $waited; Holder = "" }
            }
            if ($clock.Elapsed.TotalSeconds -ge $nextNote) {
                $holder = Get-HostLockHolder $info
                Write-Host "    waiting for $Resource ($holder); waited $([int]$waited) min so far"
                Write-HostLockWaitRecord $waitRecord $Resource $Worktree $waited $holder
                $nextNote = $clock.Elapsed.TotalSeconds + $NoteEverySec
            }
            try { $got = $mutex.WaitOne(1000) }
            catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
        }
    } finally {
        # Every way out that runs code (got it, timeout, give-up, Ctrl+C, an exception) ends the wait record;
        # only a kill from outside leaves it.
        Remove-Item -LiteralPath $waitRecord -ErrorAction SilentlyContinue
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

# The wait record of a worktree for the lock whose info file is $InfoName: one file in Get-HostLockDir.
function Get-HostLockWaitRecord([string]$InfoName, [string]$Worktree) {
    $leaf = (Split-Path -Leaf $Worktree) -replace '[^A-Za-z0-9._-]', '_'
    # By worktree AND pid: two waiters of one checkout (a gate, then push-main) never share a record.
    return (Join-Path (Get-HostLockDir) ("{0}.wait-{1}.{2}.json" -f [IO.Path]::GetFileNameWithoutExtension($InfoName), $leaf, $PID))
}

function Write-HostLockWaitRecord([string]$Path, [string]$Resource, [string]$Worktree, [double]$WaitedMin, [string]$Holder) {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) | Out-Null
        $existing = $null
        if (Test-Path -LiteralPath $Path) { $existing = Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json }
        $started = if ($existing) { $existing.started } else { (Get-Date).AddMinutes(-$WaitedMin).ToString("o") }
        $r = @{ pid = $PID; worktree = $Worktree; resource = $Resource; started = $started; last = (Get-Date).ToString("o")
                waitedMin = [int]$WaitedMin; holder = $Holder } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($Path, $r)
    } catch { }          # advice only, like the info file
}

# At the start of every dev.ps1 run (RUY-1989): a wait record whose process is gone is a run that was killed
# while it waited (a closed shell, a tool's time limit, a reboot); say so once and delete it. Returns the lines.
function Show-HostLockWaitRecords([string]$Worktree) {
    $leaf = (Split-Path -Leaf $Worktree) -replace '[^A-Za-z0-9._-]', '_'
    $said = @()
    foreach ($f in @(Get-ChildItem -LiteralPath (Get-HostLockDir) -Filter "*.wait-$leaf.*.json" -ErrorAction SilentlyContinue)) {
        try { $r = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json } catch { Remove-Item -LiteralPath $f.FullName -ErrorAction SilentlyContinue; continue }
        if (Get-Process -Id $r.pid -ErrorAction SilentlyContinue) { continue }      # still waiting (another shell of this worktree)
        $line = "    the previous run in this worktree (pid $($r.pid)) was killed while waiting for $($r.resource): last seen waiting at $($r.waitedMin) min, $(([datetime]$r.last).ToString('HH:mm')); it ran nothing"
        Write-Host $line -ForegroundColor Yellow
        $said += $line
        Remove-Item -LiteralPath $f.FullName -ErrorAction SilentlyContinue
    }
    return $said
}

# Runs `dev.ps1 test` for a gate (merge-gate.ps1, push-main.ps1): the lock wait lines show live (a gate queued
# behind other runs must say so, RUY-1978), everything else is kept in Text. Code is dev.ps1's exit code:
# $HostLockNotRunExit = the lock was not obtained, nothing was tested (not a red run).
function Invoke-DevTest([string]$Dev) {
    $lines = @(& $Dev test *>&1 | ForEach-Object {
        $t = "$_"
        if ($t -match '^\s*(waiting for |taking over |gave up waiting|NOT RUN)') { Write-Host $t }
        $t
    })
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Text = ($lines -join "`n"); Code = $code; NotRun = ($code -eq $HostLockNotRunExit -or ($lines -match '^NOT RUN:').Count -gt 0) }
}
