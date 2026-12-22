# Host-wide locks (RUY-1969): one named mutex per shared resource of this PC, dot-sourced by dev.ps1.
#   Local\RuyaOS-shots     the desktop (a shots run's windows take each other's activation)
#   Local\RuyaOS-fulltest  the CPU (one full `dev.ps1 test` at a time; four lanes at once slow each
#                          other into the section hangs of RUY-1949 and all finish later than in turn); free-space.ps1
#                          holds it too while it shuts WSL down, where the fixtures run (RUY-1968)
#   Local\RuyaOS-wsl-compact  WSL's disk while free-space.ps1 compacts it: lib-bash.ps1's Invoke-LinuxBash fails at once
# The mutex is the lock: it alone gives exclusion, and the process that holds it and dies releases it
# (AbandonedMutexException = the caller owns it now, "taken over"). The info file (pid, worktree, start) is
# advice for the waiters' message only.
# Waiters are served in arrival order (RUY-2011): every caller of Enter-HostLock first writes a wait record in the
# lock folder (one file per waiter: <lock>.wait-<worktree>.<pid>.json) and tries the mutex only while no live record
# of the same lock is ahead of it (arrival time, ties by pid). Live = the pid runs, it started when the record says
# (a pid is reused) and the waiter refreshed `last` within $HostLockStaleSec. So a killed or stuck waiter holds up
# nobody, and there is no cleanup of other waiters' records. The queue only says who may try the mutex: a wrong read
# of it can cost order, never let two runs in. A lock folder that cannot be written leaves the plain mutex.
# Local\ or Global\ (RUY-1978/1989): Local\. Every run that must queue (the builders' shells, the lead's
# gates, the owner's sessions) runs in this one Windows logon session; Global\ would only add the
# cross-session case (an SSH or scheduled-task run), which this PC does not have. Such a run would not
# queue: dev-setup.md says so.
# A waiter that is killed from outside runs no code, so its wait record stays (RUY-1989):
# the next dev.ps1 run in that worktree prints "killed while waiting at N min" (Show-HostLockWaitRecords).

# `dev.ps1 test` exit code when nothing was tested (the full-test lock was not obtained, or the tree changed while
# the run waited for it): this is no red run.
$HostLockNotRunExit = 3

# A waiter whose `last` is older than this is no longer in the queue (it refreshes it every $BeatSec, 15 s).
$HostLockStaleSec = 120

function Get-HostLockDir {
    if ($env:RUYA_LOCK_DIR) { return $env:RUYA_LOCK_DIR }
    return (Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "RuyaOS-locks")
}

# Waits for the mutex $Name, in arrival order. Returns an object: State = "held" (release it with Exit-HostLock),
# "timeout" (waited longer than $TimeoutSec: a wait failure, nothing ran; WaitedMin and Holder say how long and for
# whom) or "gaveup" ($GiveUp returned true while waiting). Held: Abandoned = the previous holder died with it,
# Waited = it was not free for this caller at once. $InfoName: the file in Get-HostLockDir that says who holds it;
# its name without extension also names the queue.
function Enter-HostLock([string]$Name, [string]$InfoName, [string]$Worktree, [double]$TimeoutSec = 5400,
                        [scriptblock]$GiveUp = $null, [string]$Resource = "the lock", [double]$NoteEverySec = 180,
                        [double]$BeatSec = 15) {
    $mutex = New-Object System.Threading.Mutex($false, $Name)
    $info = Join-Path (Get-HostLockDir) $InfoName
    $waitRecord = Get-HostLockWaitRecord $InfoName $Worktree
    $now = Get-Date
    $me = @{ pid = $PID; processStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks; arrival = $now.ToUniversalTime().Ticks
             worktree = $Worktree; resource = $Resource; started = $now.ToString("o"); last = $now.ToString("o"); waitedMin = 0; holder = "" }
    $queued = Write-JsonFile $waitRecord $me          # no record, no queue: the plain mutex
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $got = $false; $abandoned = $false; $blocked = $false; $nextNote = 0.0; $nextBeat = $BeatSec
    try {
        while (-not $got) {
            $ahead = @(if ($queued) { Get-HostLockQueueAhead $InfoName $me.arrival })
            if ($ahead.Count -eq 0) {
                try { $got = $mutex.WaitOne(0) }
                catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
                if ($got) { break }
            }
            $blocked = $true
            $waited = $clock.Elapsed.TotalMinutes
            if ($clock.Elapsed.TotalSeconds -ge $TimeoutSec) {
                $mutex.Dispose()
                $holder = Get-HostLockWho $ahead $info
                Write-Host ("    gave up waiting for {0}: waited {1:N0} min (limit {2:N0} min); still ahead: {3}" -f $Resource, $waited, ($TimeoutSec / 60), $holder) -ForegroundColor Yellow
                return [pscustomobject]@{ State = "timeout"; Mutex = $null; Abandoned = $false; Info = $info; WaitedMin = $waited; Holder = $holder }
            }
            if ($GiveUp -and (& $GiveUp)) {
                $mutex.Dispose()
                return [pscustomobject]@{ State = "gaveup"; Mutex = $null; Abandoned = $false; Info = $info; WaitedMin = $waited; Holder = "" }
            }
            if ($queued -and $clock.Elapsed.TotalSeconds -ge $nextBeat) {
                $me.last = (Get-Date).ToString("o"); $me.waitedMin = [int]$waited; $me.holder = Get-HostLockWho $ahead $info
                $null = Write-JsonFile $waitRecord $me
                $nextBeat = $clock.Elapsed.TotalSeconds + $BeatSec
            }
            if ($clock.Elapsed.TotalSeconds -ge $nextNote) {
                Write-Host "    waiting for ${Resource}: position $($ahead.Count + 1) in the queue ($(Get-HostLockWho $ahead $info)); waited $([int]$waited) min so far"
                $nextNote = $clock.Elapsed.TotalSeconds + $NoteEverySec
            }
            # Behind somebody: only look again. At the head: the mutex wakes this caller at the release.
            if ($ahead.Count -gt 0) { Start-Sleep -Seconds 1 }
            else {
                try { $got = $mutex.WaitOne(1000) }
                catch [System.Threading.AbandonedMutexException] { $got = $true; $abandoned = $true }
            }
        }
    } finally {
        # Every way out that runs code (got it, timeout, give-up, Ctrl+C, an exception) ends the wait record;
        # only a kill from outside leaves it.
        Remove-Item -LiteralPath $waitRecord -ErrorAction SilentlyContinue
    }
    if ($abandoned) { Write-Host "    taking over ${Resource}: its holder ended without releasing it ($(Get-HostLockHolder $info))" -ForegroundColor Yellow }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $info) -ErrorAction Stop | Out-Null
        $record = @{ pid = $PID; worktree = $Worktree; started = (Get-Date).ToString("o") } | ConvertTo-Json -Compress
        [IO.File]::WriteAllText($info, $record)
    } catch { }          # advice only: a folder that can't be written never stops the run
    return [pscustomobject]@{ State = "held"; Mutex = $mutex; Abandoned = $abandoned; Info = $info; Waited = $blocked }
}

function Exit-HostLock($Lock) {
    if (-not $Lock -or $Lock.State -ne "held") { return }
    try { Remove-Item -LiteralPath $Lock.Info -ErrorAction SilentlyContinue } catch { }
    $Lock.Mutex.ReleaseMutex()
    $Lock.Mutex.Dispose()
}

# "held by <worktree>, pid N, since HH:mm" from the info file; says so when there is none.
function Get-HostLockHolder([string]$Info) {
    try {
        $r = Get-Content -Raw -LiteralPath $Info -ErrorAction Stop | ConvertFrom-Json
        return "held by $($r.worktree), pid $($r.pid), since $(([datetime]$r.started).ToString('HH:mm'))"
    } catch { return "holder unknown" }
}

# Who a waiter waits for: the waiters ahead of it (their records), then the holder. With waiters ahead the lock
# may be between two holders, so a missing info file is not mentioned.
function Get-HostLockWho($Ahead, [string]$Info) {
    $parts = @()
    if (@($Ahead).Count -gt 0) { $parts += "behind " + ((@($Ahead) | ForEach-Object { "$($_.worktree), pid $($_.pid)" }) -join " and ") }
    if ($parts.Count -eq 0 -or (Test-Path -LiteralPath $Info)) { $parts += Get-HostLockHolder $Info }
    return ($parts -join "; ")
}

# The wait record of a worktree for the lock whose info file is $InfoName: one file in Get-HostLockDir.
function Get-HostLockWaitRecord([string]$InfoName, [string]$Worktree) {
    $leaf = (Split-Path -Leaf $Worktree) -replace '[^A-Za-z0-9._-]', '_'
    # By worktree AND pid: two waiters of one checkout (a gate, then push-main) never share a record.
    return (Join-Path (Get-HostLockDir) ("{0}.wait-{1}.{2}.json" -f [IO.Path]::GetFileNameWithoutExtension($InfoName), $leaf, $PID))
}

# A small JSON file, written beside and renamed over, so a reader never sees half of it (the wait records here, the
# records of green parts in lib-test-parts.ps1). False = not in place; its text may then stand in Get-JsonTemp's file.
function Get-JsonTemp([string]$Path) { return [IO.Path]::ChangeExtension($Path, ".tmp") }
function Write-JsonFile([string]$Path, [hashtable]$Record) {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path) -ErrorAction Stop | Out-Null
        $temp = Get-JsonTemp $Path
        [IO.File]::WriteAllText($temp, ($Record | ConvertTo-Json -Compress))
        if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temp, $Path, [NullString]::Value) } else { [IO.File]::Move($temp, $Path) }
        return $true
    } catch { return $false }          # a reader holding the old file: the next beat writes again
}

# True while the process that wrote the record runs: the pid exists and started when the record says (a record of
# a library before RUY-2011 has no start time).
function Test-HostLockProcess($Record) {
    $p = Get-Process -Id $Record.pid -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if (-not $Record.processStart) { return $true }
    try { return $p.StartTime.ToUniversalTime().Ticks -eq [long]$Record.processStart } catch { return $false }
}

# The live waiters of the lock that arrived before ($Arrival, this process), in queue order. A record that cannot
# be read, or has no arrival (an older library), is ahead of nobody.
function Get-HostLockQueueAhead([string]$InfoName, [long]$Arrival) {
    $filter = "{0}.wait-*.json" -f [IO.Path]::GetFileNameWithoutExtension($InfoName)
    $ahead = foreach ($f in @(Get-ChildItem -LiteralPath (Get-HostLockDir) -Filter $filter -ErrorAction SilentlyContinue)) {
        try {
            $r = Get-Content -Raw -LiteralPath $f.FullName -ErrorAction Stop | ConvertFrom-Json
            if (-not $r.arrival -or [long]$r.arrival -gt $Arrival -or ([long]$r.arrival -eq $Arrival -and $r.pid -ge $PID)) { continue }
            if (((Get-Date).ToUniversalTime() - ([datetime]$r.last).ToUniversalTime()).TotalSeconds -ge $HostLockStaleSec) { continue }
        } catch { continue }
        if (Test-HostLockProcess $r) { $r }
    }
    return @($ahead | Sort-Object arrival, pid)
}

# At the start of every dev.ps1 run (RUY-1989): a wait record whose process is gone is a run that was killed
# while it waited (a closed shell, a tool's time limit, a reboot); say so once and delete it. Returns the lines.
function Show-HostLockWaitRecords([string]$Worktree) {
    $leaf = (Split-Path -Leaf $Worktree) -replace '[^A-Za-z0-9._-]', '_'
    $said = @()
    foreach ($f in @(Get-ChildItem -LiteralPath (Get-HostLockDir) -Filter "*.wait-$leaf.*.json" -ErrorAction SilentlyContinue)) {
        try { $r = Get-Content -Raw -LiteralPath $f.FullName | ConvertFrom-Json } catch { Remove-Item -LiteralPath $f.FullName -ErrorAction SilentlyContinue; continue }
        if (Test-HostLockProcess $r) { continue }      # still waiting (another shell of this worktree)
        $line = "    the previous run in this worktree (pid $($r.pid)) was killed while waiting for $($r.resource): last seen waiting at $($r.waitedMin) min, $(([datetime]$r.last).ToString('HH:mm')); it ran nothing"
        Write-Host $line -ForegroundColor Yellow
        $said += $line
        Remove-Item -LiteralPath $f.FullName -ErrorAction SilentlyContinue
    }
    return $said
}

# Runs `dev.ps1 test` for a gate (merge-gate.ps1, push-main.ps1): the lock wait lines show live (a gate queued behind
# other runs must say so, RUY-1978), and so does which parts it runs or reuses and why (RUY-1998); everything else is
# kept in Text. Code is dev.ps1's exit code: $HostLockNotRunExit = nothing was tested (not a red run; the NOT RUN line
# says why). Whether the run counts as green is Get-RunGaps' decision (green-marker.ps1), which also needs Started (UTC).
function Invoke-DevTest([string]$Dev) {
    $started = (Get-Date).ToUniversalTime()
    $lines = @(& $Dev test *>&1 | ForEach-Object {
        $t = "$_"
        if ($t -cmatch '^\s*(waiting for |taking over |gave up waiting|NOT RUN)|^    (RUN|REUSED) ') { Write-Host $t }
        $t
    })
    $code = $LASTEXITCODE
    return [pscustomobject]@{ Started = $started; Text = ($lines -join "`n"); Code = $code; NotRun = ($code -eq $HostLockNotRunExit -or ($lines -match '^NOT RUN:').Count -gt 0) }
}
