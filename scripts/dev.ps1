# RuyaOS development loop on the Windows host. One entry point for building, testing and
# running, so every contributor (human or AI) runs the exact same checks.
#
#   .\scripts\dev.ps1 check     # prerequisites present?
#   .\scripts\dev.ps1 build     # configure (first time) + build the shell
#   .\scripts\dev.ps1 test      # EVERYTHING that must pass before a commit (text lint, rust, shell); a part (rust, qt, vmlint)
#                                # whose inputs are those of a green run under 24 h old is REUSED (ADR-061)
#   .\scripts\dev.ps1 test -Full      # the same, and nothing is reused (before a release or an image)
#   .\scripts\dev.ps1 run       # start the shell in a window with mock services
#   .\scripts\dev.ps1 shots     # run the screenshot tests on real windows, save to output\shell-shots
#   .\scripts\dev.ps1 rust      # Rust checks only (fmt, clippy for Windows + Linux, tests)
#   .\scripts\dev.ps1 shell     # shell checks only (build, token lint, qmllint, Qt Quick tests)
#   .\scripts\dev.ps1 test -Shards 4    # the offscreen Qt Quick tests in 4 processes at a time (default 3)
#   .\scripts\dev.ps1 qml tst_themes tst_glass   # PARTIAL: builds the test runner, runs only these files, then qmllint and the test member lint
#   .\scripts\dev.ps1 qml -App rom-manager tst_rommanager_game   # the same for a file of apps\rom-manager\tests (shots takes -App too)
#   .\scripts\dev.ps1 kit tst_ruyaplatform   # PARTIAL: builds the kit alone (shell\build-kit-win), runs only these kit runners (none named: all nine; RUY-1849) and the kit's lints
#   .\scripts\dev.ps1 step Test-HostLock   # PARTIAL: runs only these core steps or script self-checks of `test` (RUY-2049)
#   .\scripts\dev.ps1 docs      # the checks that read docs\ (text, board, developer guide, spec lint)
#   .\scripts\dev.ps1 docs -NoLinux   # PARTIAL: without the self-checks that start a job in WSL; without the switch they are left
#                                # out while an image or disk build runs there or WSL cannot be asked: NOT RUN (exit 3, RUY-2337)
#
# Qt location: $env:RUYA_QT_DIR, default D:\dev\Qt\6.10.3\msvc2022_64.
param(
    [Parameter(Position = 0)]
    [ValidateSet("check", "build", "test", "run", "shots", "rust", "shell", "qml", "kit", "docs", "step")]
    [string]$Command = "test",
    # qml only: test files of shell\tests by name (tst_themes, tst_themes.qml; several, or comma-separated).
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)]
    # [object[]], not [string[]]: binding to strings would join an in-process `a,b` array with a space (RUY-725).
    [object[]]$Tests = @(),
    # shots only, for the self-test of the sleeping-display stop: the probe window is never shown, as on
    # a display that is asleep, so the probe must see no frames and `shots` must stop with exit 1.
    [switch]$NoFramesProbe,
    # test/shell only (T-463): how many Qt Quick test processes run at the same time (each runs one
    # test file); 1 = one after the other. About 3 is the sweet spot: more only adds timing noise.
    [ValidateRange(1, 16)]
    [int]$Shards = 3,
    # qml only (RUY-1448): run the named test files N times in a row (one build), stop at the first red,
    # end with `qml repeat: N runs, P passed, F failed`. The proof for "passes 20 in a row alone".
    [ValidateRange(1, 1000)]
    [int]$Repeat = 1,
    # qml and shots only (RUY-1649): an app's folder name under apps\ (rom-manager). The test names are then that
    # app's apps\<App>\tests files and only its runner runs; `shots -App x` with no name takes all of its screenshots.
    [Alias("App")][string]$AppFolder = "",
    # test only (RUY-1998): run every part, also one that a green run under 24 hours old proves (lib-test-parts.ps1).
    [switch]$Full,
    # docs only (RUY-2337): leave out the self-checks that start a job in WSL; the run then ends PARTIAL, not ALL GREEN.
    [switch]$NoLinux
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }

# Native tools write progress to stderr; never let PowerShell turn that into errors.
$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
# What `test` may reuse (ADR-061, RUY-1998). It brings green-marker.ps1 (the green marker and the map, RUY-1981) and
# lib-host-lock.ps1 (Enter-HostLock / Exit-HostLock: the shots and full-test locks, RUY-1969), $QtDir and Find-CMake.
. (Join-Path $PSScriptRoot "lib-test-parts.ps1")
# The most a full `test` waits for the full-test lock (RUY-1969/1989). The mutex proves its holder is alive (a dead
# holder's lock is taken over at once), so a wait only ends by the cap. A full run takes 25-60 min, so a queue of
# three ahead is 75-180 min; 240 covers that with room and still ends a wait that hangs behind a stuck run.
# RUYA_FULLTEST_WAIT_SEC / RUYA_FULLTEST_MUTEX exist for the host-lock self-check only (like RUYA_ASSUME_LOCKED),
# as do RUYA_FULLTEST_NOTE_SEC and RUYA_FULLTEST_TREE_REPO, read in `test` beside the MUTEX hook.
$FullTestWaitMin = 240
$FullTestWaitSec = if ($env:RUYA_FULLTEST_WAIT_SEC) { [double]$env:RUYA_FULLTEST_WAIT_SEC } else { $FullTestWaitMin * 60 }
$FullTestMutex = if ($env:RUYA_FULLTEST_MUTEX) { $env:RUYA_FULLTEST_MUTEX } else { "Local\RuyaOS-fulltest" }
$script:LockNotRun = $null
$script:TreeMove = $null
# A revert check's mutation in this checkout: whatever this run built, tested or recorded would be about that (RUY-2049).
. (Join-Path $PSScriptRoot "lib-revert-check.ps1")
$refusal = Get-RevertRefusal $Repo
if ($refusal) {
    Write-Host "NOT RUN: $refusal" -ForegroundColor Yellow
    exit $HostLockNotRunExit
}
if ($NoLinux -and $Command -ne "docs") { Write-Host "-NoLinux is for dev.ps1 docs only: nothing was run" -ForegroundColor Red; exit 1 }
$null = Show-HostLockWaitRecords $Repo         # a run of this worktree that was killed while it waited says so now
# A build ends its MSBuild nodes (RUY-2197): the reused ones stayed, 11 per build and about 140 MB each, for 1 to 3 s
# saved on the next build. cmake --build passes the variable on to MSBuild.
$env:MSBUILDDISABLENODEREUSE = "1"
$ShellBuild = Join-Path $Repo "shell\build-win"
# RuyaKit and RuyaPlatform alone, SHARED (Test-RuyaKitModule): the import folder the apps build against.
$KitBuild = Join-Path $Repo "shell\build-kit-win"
# The first-party apps (RUY-1408), each a CMake project of its own under apps\ built against $KitBuild into
# <Dir>\build-win: Project is its CMake project (the lupdate project's name), Module its QML module's target
# (qmllint's .rcc\qmllint\<Module>.rsp), Test its Qt Quick test runner. A new app is a new row.
$Apps = @(
    [pscustomobject]@{ Name = "ROM Manager"; Dir = "apps\rom-manager"; Project = "rom-manager"; Module = "rommanager"; Test = "tst_rommanager" }
)
$Services = Join-Path $Repo "services"
$script:Failures = @()
# The failures that are a WSL that did not answer (RUY-2337): when there are no others, the run ends NOT RUN.
$script:NoAnswer = @()
$global:LinuxNoAnswer = $null
$script:LeftOut = @()                  # the self-checks `docs` did not run (Use-LinuxSelfCheck)
# Git for Windows: the `git` on PATH can be devkitPro's MSYS2 build, which cannot read worktree links.
$Git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $Git)) { $Git = "git" }
# Written by `test` only when it ends ALL GREEN on a clean tree whose HEAD did not move during the
# run; scripts\push-main.ps1 reads it to skip re-running `test` on content that already passed.
$GreenMarker = Join-Path $Repo "output\last-green-test.txt"

# Per-step wall time, printed at the end (LEAD.md 6b: time the gates).
$script:Clock = [Diagnostics.Stopwatch]::StartNew()
$script:StepTimes = @()
$script:StepName = $null
$script:StepStart = 0.0
function Close-Step {
    if ($script:StepName) {
        $script:StepTimes += [pscustomobject]@{ Name = $script:StepName; Sec = $script:Clock.Elapsed.TotalSeconds - $script:StepStart }
        $script:StepName = $null
    }
}
function Step([string]$Name) {
    Close-Step
    $global:LinuxNoAnswer = $null      # lib-bash.ps1 sets it for the step that asked WSL
    Write-Host ""; Write-Host "==> $Name" -ForegroundColor Cyan
    $script:StepName = $Name
    $script:StepStart = $script:Clock.Elapsed.TotalSeconds
}

# RUY-1586: the per-stage table at the end of `test` and `shots`: every step in run order with its seconds
# and its share of the wall time; steps under 1 s are summed into one line so the table stays readable.
function Format-StageTimes($Steps, [double]$TotalSec) {
    $lines = @("stage times ($($Steps.Count) steps, $([int]$TotalSec) s wall):")
    $short = 0; $shortSec = 0.0
    foreach ($s in $Steps) {
        if ($s.Sec -lt 1.0) { $short++; $shortSec += $s.Sec; continue }
        $pct = if ($TotalSec -gt 0) { 100.0 * $s.Sec / $TotalSec } else { 0.0 }
        # The invariant culture: a Dutch host would print "75,0".
        $lines += [string]::Format([Globalization.CultureInfo]::InvariantCulture, "  {0,5} s {1,4:N1} %  {2}", [int]$s.Sec, $pct, $s.Name)
    }
    if ($short -gt 0) { $lines += ("  {0,5} s       {1} steps under 1 s each" -f [int][Math]::Round($shortSec), $short) }
    return $lines
}
function Write-StageTimes($Steps, [double]$TotalSec) {
    Format-StageTimes $Steps $TotalSec | ForEach-Object { Write-Host $_ }
}

function Record([string]$Name, [bool]$Ok) {
    if ($Ok) { Write-Host "    ok: $Name" -ForegroundColor Green }
    else {
        Write-Host "    FAILED: $Name" -ForegroundColor Red; $script:Failures += $Name
        # Red for every record (a part, the green marker); only the run's verdict tells it apart (RUY-2337).
        if ($global:LinuxNoAnswer) { $script:NoAnswer += $Name }
    }
}

# A locked Windows session (LogonUI running) renders nothing and stalls timers. RUYA_ASSUME_LOCKED=1
# simulates it (only this script reads it) so the behaviour can be checked on an unlocked desktop.
function Test-SessionLocked {
    return ($env:RUYA_ASSUME_LOCKED -eq "1") -or [bool](Get-Process LogonUI -ErrorAction SilentlyContinue)
}
function Stop-SessionLocked {
    Write-Host "    The Windows session is locked: real windows can't render. Unlock it and re-run shots." -ForegroundColor Red
    Record "shots (session locked)" $false
}

# A sleeping display presents no frames (T-460/T-462): `frameSwapped` never fires and the tests that wait
# on a frame fail for no code reason. The test runner shows one small window and waits 2 s for a frame
# (RUYA_PROBE_FRAMES, tst_main.cpp). True when the window presented one.
function Test-DisplayPresentsFrames([switch]$NoFrames, [switch]$Offscreen) {
    $exe = Join-Path $ShellBuild "Release\tst_ruyashell.exe"
    $env:RUYA_PROBE_FRAMES = "1"
    if ($NoFrames) { $env:RUYA_PROBE_NO_FRAMES = "1" }
    if ($Offscreen) { $env:QT_QPA_PLATFORM = "offscreen" } else { $env:QSG_RENDER_LOOP = "basic" }
    try {
        & $exe | Out-Null
        return $LASTEXITCODE   # 0 frames presented, 3 none (asleep), anything else: the probe failed

    } finally {
        Remove-Item Env:\RUYA_PROBE_FRAMES, Env:\RUYA_PROBE_NO_FRAMES, Env:\QSG_RENDER_LOOP, Env:\QT_QPA_PLATFORM -ErrorAction SilentlyContinue
    }
}
function Stop-DisplayAsleep {
    Write-Host "    The display is asleep: wake it and run shots again." -ForegroundColor Red
    Record "shots (display asleep)" $false
}

function Invoke-Native([string]$Name, [scriptblock]$Block) {
    & $Block
    Record $Name ($LASTEXITCODE -eq 0)
}

# Runs a native tool whose stderr is its normal log (qmllint, cargo deny) and returns { ExitCode, Text }.
# RUY-582: no 2>&1 on the native exe, so PowerShell 5.1 never wraps stderr in NativeCommandError records
# (a green run printed a stack trace around every warning, RUY-1657). Both streams go to files under
# output\ (<Tag>.out.txt, <Tag>.err.txt) and come back as one text, so the caller prints the report into
# the log (RUY-1223: a run redirected to a file keeps it) and takes the verdict from the exit code.
# -ArgumentList: one string per argument, already quoted where it has a space. Runs in the current location.
# RUY-1714: the step ends when its own process exits. `Start-Process -Wait` also waits for every process the
# step left behind, and an orphan that inherited the output handles (Visual Studio's vctip.exe, started by
# cl/link) held a cold configure or the Rust tests for 10 minutes to 2 hours. So: no -Wait, wait on the main
# process only, read the files with a share mode that lets an orphan keep its write handle open. The same
# loop is the watchdog: a step whose files stay the same size for RUYA_STALL_MINUTES (default 10) prints one
# STALLED line naming the step; it never kills anything (the wait goes on), unless the caller gives -LimitMin.
# -LimitMin (RUY-2197): past it the step and every process it started are ended, also one whose own parent is gone
# (Git Bash leaves such: a kill by parent and child misses them), through a job object. LimitHit says so,
# Survivors names what was still there 30 s later (it is printed too).
function Get-StallMinutes {
    $n = 0.0
    if ($env:RUYA_STALL_MINUTES -and [double]::TryParse($env:RUYA_STALL_MINUTES, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and $n -gt 0) { return $n }
    return 10.0
}
function Read-SharedText([string]$Path) {
    $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    # UTF-8 (BOM detected), as File.ReadAllText
    try { return (New-Object IO.StreamReader($fs, $true)).ReadToEnd() } finally { $fs.Dispose() }
}
# -Clock: self-check only (RUY-2048), minutes that go on when the check says so, not when the PC is slow.
function Invoke-NativeCaptured([string]$Exe, [string[]]$ArgumentList, [string]$Tag, [scriptblock]$Clock, [double]$LimitMin = 0) {
    $dir = Join-Path $Repo "output"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $outFile = Join-Path $dir "$Tag.out.txt"
    $errFile = Join-Path $dir "$Tag.err.txt"
    # Made before the start: the step is put into it at once, before it starts processes of its own.
    $job = if ($LimitMin -gt 0) { New-ProcessJob }
    $p = Start-Process $Exe -ArgumentList $ArgumentList -WorkingDirectory (Get-Location).Path `
        -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $null = $p.Handle   # keeps the exit code readable after the exit
    if ($job -and -not [RuyaOS.ProcessJob]::AssignProcessToJobObject($job, $p.Handle) -and -not $p.HasExited) {
        $p.Kill()
        throw "$Tag could not be put into a job object, so its time limit would not hold"
    }
    $limitHit = $false
    $survivors = @()
    $stepName = if ($script:StepName) { $script:StepName } else { $Tag }
    $stallMin = Get-StallMinutes
    $files = @(New-Object IO.FileInfo($outFile); New-Object IO.FileInfo($errFile))
    $lastSize = -1L
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if (-not $Clock) { $Clock = { $watch.Elapsed.TotalMinutes } }
    $quietSince = & $Clock
    $warned = $false
    while (-not $p.WaitForExit(250)) {
        # The clock before the files: what a step wrote up to $now is in the size.
        $now = & $Clock
        if ($job -and $now -ge $LimitMin) {
            $limitHit = $true
            $survivors = @(Stop-ProcessJob $job)
            if ($survivors) { Write-Host "NOT ENDED: $Tag is past its limit of $LimitMin min and these are still there: $($survivors -join ', ')" -ForegroundColor Yellow }
            break
        }
        $size = 0L
        foreach ($f in $files) { $f.Refresh(); if ($f.Exists) { $size += $f.Length } }
        if ($size -ne $lastSize) { $lastSize = $size; $quietSince = $now; continue }
        if (-not $warned -and $now - $quietSince -ge $stallMin) {
            $warned = $true
            $kids = @()
            try { $kids = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($p.Id)" -ErrorAction Stop | ForEach-Object { "$($_.Name) $($_.ProcessId)" }) } catch { }
            $kidText = if ($kids) { $kids -join ", " } else { "none" }
            Write-Host ("STALLED: {0} silent for {1} min ({2}, pid {3}, children: {4})" -f $stepName, `
                ([string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.##}", $stallMin)), $Tag, $p.Id, $kidText) -ForegroundColor Yellow
        }
    }
    $text = ((Read-SharedText $outFile) + (Read-SharedText $errFile)).TrimEnd()
    if ($job) { $null = [RuyaOS.ProcessJob]::CloseHandle($job) }
    $exitCode = if ($p.HasExited) { $p.ExitCode }   # none for a step that survived its end
    [pscustomobject]@{ ExitCode = $exitCode; Text = $text; LimitHit = $limitHit; Survivors = $survivors }
}

# A Windows job object: what a process in it starts is in it too, whatever becomes of the parents.
function New-ProcessJob {
    if (-not ("RuyaOS.ProcessJob" -as [type])) {
        Add-Type -Namespace RuyaOS -Name ProcessJob -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr CreateJobObject(IntPtr security, string name);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool TerminateJobObject(IntPtr job, uint exitCode);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool QueryInformationJobObject(IntPtr job, int what, IntPtr buffer, int length, IntPtr used);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool CloseHandle(IntPtr handle);
'@
    }
    $job = [RuyaOS.ProcessJob]::CreateJobObject([IntPtr]::Zero, $null)
    if ($job -eq [IntPtr]::Zero) { throw "no job object: a time limit would not hold" }
    return $job
}

# The pids of the processes in the job (the first 500).
function Get-ProcessJobPids([IntPtr]$Job) {
    $m = [Runtime.InteropServices.Marshal]
    $size = 8 + 500 * [IntPtr]::Size
    $buffer = $m::AllocHGlobal($size)
    try {
        # 3 = JobObjectBasicProcessIdList: two counts (assigned, listed), then the pids. 234 = more than fit: the list is good.
        if (-not [RuyaOS.ProcessJob]::QueryInformationJobObject($Job, 3, $buffer, $size, [IntPtr]::Zero)) {
            $why = $m::GetLastWin32Error()
            if ($why -ne 234) { throw "the job's processes cannot be listed (error $why)" }
        }
        $n = $m::ReadInt32($buffer, 4)
        for ($i = 0; $i -lt $n; $i++) { [int]$m::ReadIntPtr($buffer, 8 + $i * [IntPtr]::Size) }
    } finally { $m::FreeHGlobal($buffer) }
}

# Ends every process in the job and waits up to 30 s for them; returns what is still there, "name pid" each.
function Stop-ProcessJob([IntPtr]$Job) {
    if (-not [RuyaOS.ProcessJob]::TerminateJobObject($Job, 1)) {
        Write-Host "    the job was not ended (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))" -ForegroundColor Yellow
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (($left = @(Get-ProcessJobPids $Job)) -and $watch.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
    foreach ($id in $left) { "$((Get-Process -Id $id -ErrorAction SilentlyContinue).ProcessName) $id" }
}

# One cargo-deny call: its report goes into the log, the exit code is returned.
function Invoke-CargoDeny([string[]]$DenyArgs) {
    $r = Invoke-NativeCaptured (Get-Command cargo).Source (@("deny") + $DenyArgs) "cargo-deny"
    if ($r.Text) { Write-Host $r.Text }
    return $r.ExitCode
}

# The one way for a step or a mode to end dev.ps1 at once, for a run that could not test: an exit code that is never 0. A
# plain `exit` below the switch is taken for a run that was cut short (RUY-2055; lint-exception-traps.ps1 finds it in a function).
function Stop-Run([ValidateRange(1, 255)][int]$Code) {
    $script:Ended = "stopped"
    exit $Code
}

function Use-Qt {
    if (-not (Test-Path (Join-Path $QtDir "bin\Qt6Core.dll"))) {
        Write-Host "Qt not found at $QtDir (set RUYA_QT_DIR). See docs/dev-setup.md." -ForegroundColor Red
        Stop-Run 2
    }
    if (-not ($env:PATH -like "*$QtDir\bin*")) { $env:PATH = "$QtDir\bin;$env:PATH" }
    # MSBuild and CMake's own sub-calls look cmake up on PATH too: put the real one first.
    $script:CMake = Find-CMake
    if (-not $script:CMake) {
        Write-Host "cmake not found (install CMake or Visual Studio's C++ workload). See docs/dev-setup.md." -ForegroundColor Red
        Stop-Run 2
    }
    $cmakeBin = Split-Path -Parent $script:CMake
    if (-not ($env:PATH -like "$cmakeBin;*")) { $env:PATH = "$cmakeBin;$env:PATH" }
}

function Do-Check {
    Step "Prerequisites"
    $ok = $true
    foreach ($tool in "git", "cmake", "cargo", "rustup") {
        $found = Get-Command $tool -ErrorAction SilentlyContinue
        if ($tool -eq "cmake") {
            $cmake = Find-CMake
            if ($cmake) { Write-Host "    cmake : $cmake (used by dev.ps1)" } else { Write-Host "    cmake : MISSING" -ForegroundColor Red; $ok = $false }
            continue
        }
        if ($found) { Write-Host "    $tool : $($found.Source)" } else { Write-Host "    $tool : MISSING" -ForegroundColor Red; $ok = $false }
    }
    if (Test-Path (Join-Path $QtDir "bin\Qt6Core.dll")) { Write-Host "    Qt   : $QtDir" } else { Write-Host "    Qt   : MISSING at $QtDir" -ForegroundColor Red; $ok = $false }
    $targets = rustup target list --installed
    if ($targets -contains "x86_64-unknown-linux-gnu") { Write-Host "    rust linux target: installed" }
    else { Write-Host "    rust linux target: MISSING (rustup target add x86_64-unknown-linux-gnu)" -ForegroundColor Red; $ok = $false }
    Record "prerequisites" $ok
}

# Configures a CMake project into its build folder once: the shell's, or RuyaKit's alone (one generator,
# one Qt, one configure line for both, RUY-1469).
# -Defines: the project's own -D options (an app's RUYAKIT_IMPORT_DIR).
# RUY-1660: CMake writes its warnings to stderr, also on a green configure: through Invoke-NativeCaptured
# (no NativeCommandError block), the text printed as plain text and the exit code decides the step.
function Initialize-CMakeBuild([string]$Label, [string]$Source, [string]$Build, [string[]]$Defines = @()) {
    if (Test-Path (Join-Path $Build "CMakeCache.txt")) { return }
    $cmakeArgs = @("-S", "`"$Source`"", "-B", "`"$Build`"", "-G", "`"Visual Studio 18 2026`"", "-A", "x64",
        "`"-DCMAKE_PREFIX_PATH=$($QtDir -replace '\\','/')`"") + @($Defines | ForEach-Object { "`"$_`"" })
    $r = Invoke-NativeCaptured $script:CMake $cmakeArgs "cmake-configure"
    if ($r.Text) { Write-Host $r.Text }
    Record $Label ($r.ExitCode -eq 0)
}

# -Target: one CMake target and what it needs (the `qml` fast mode builds only tst_ruyashell).
function Do-Build([string]$Target) {
    Use-Qt
    Step "Build shell (Release$(if ($Target) { ", target $Target" }))"
    Initialize-CMakeBuild "cmake configure" (Join-Path $Repo "shell") $ShellBuild
    $targetArgs = @()
    if ($Target) { $targetArgs = @("--target", $Target) }
    Invoke-Native "cmake build$(if ($Target) { " ($Target)" })" { & $script:CMake --build $ShellBuild --config Release @targetArgs -- -m '-v:minimal' -nologo }   # quoted: PS 5.1 splits -v:x
}

# The limit on services\target (RUY-2066): cargo never removes the files a changed Cargo.lock or toolchain replaces. Runs
# before the full test's rust part, under the full-test lock. Over $MaxGB it removes this checkout's two dev folders (the
# tests build there too) and the build after it is a cold one; target\release stays.
#   Size: the files of the two `deps` folders, 97 % of the whole and one flat listing each (no walk of 90,000 files).
#   Delete: the folder is renamed first. Windows refuses that while a file in it is open (cargo's build lock), and a delete
#   that stops half way leaves a folder cargo never looks at; the next run tries it again. A junction or link on the way to
#   a folder is refused, one inside it goes as a link: `rd /s` does not follow it (.NET's delete stops at one).
function Limit-RustTarget([string]$Root = $Repo, [double]$MaxGB = 20) {
    $Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $target = Join-Path $Root "services\target"
    $said = New-Object System.Collections.Generic.List[string]
    $bytes = [long]0; $dirs = @()
    foreach ($sub in "debug", "x86_64-unknown-linux-gnu\debug") {
        $dir = Join-Path $target $sub
        $link = ""
        for ($d = $dir; $d.Length -gt $Root.Length; $d = Split-Path -Parent $d) {
            if ((Test-Path -LiteralPath $d) -and ([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint)) { $link = $d }
        }
        if ($link) { $said.Add("WARNING: $link is a link, left alone"); continue }
        try {
            if (Test-Path -LiteralPath (Split-Path -Parent $dir)) {
                foreach ($old in [IO.Directory]::GetDirectories((Split-Path -Parent $dir), "debug.removing-*")) { Remove-RustTargetFolder $old $said }
            }
            if (-not (Test-Path -LiteralPath $dir)) { continue }
            $deps = Join-Path $dir "deps"
            if (Test-Path -LiteralPath $deps) { foreach ($f in ([IO.DirectoryInfo]$deps).GetFiles()) { $bytes += $f.Length } }
            $dirs += $dir
        } catch { $said.Add("WARNING: $dir cannot be listed, left alone and not counted: $($_.Exception.InnerException.Message)") }
    }
    $did = "under the limit of $MaxGB GB, kept"
    if ($bytes -gt $MaxGB * 1GB) {
        # A test program that runs does not hold its folder's name (the rename would work), but Windows opens no running
        # program for writing. The process list is no answer: under load it had a new process without its path.
        $busy = @(foreach ($dir in $dirs) { if (Test-Path -LiteralPath "$dir\deps") { foreach ($exe in [IO.Directory]::GetFiles("$dir\deps", "*.exe")) {
            # A read-only one cannot be opened for writing either, running or not: it is build output, so it loses that first.
            try { [IO.File]::SetAttributes($exe, "Normal"); [IO.File]::Open($exe, "Open", "ReadWrite", "ReadWrite, Delete").Dispose() } catch { $exe; break } } } })
        $did = "over the limit of $MaxGB GB, NOT removed: "
        if ($busy) { $did += "$(Split-Path -Leaf $busy[0]) runs there" }
        else {
            $gone = 0
            foreach ($dir in $dirs) {
                $away = "$dir.removing-$([DateTime]::UtcNow.Ticks)"
                try { [IO.Directory]::Move($dir, $away) } catch { $said.Add("WARNING: $dir is in use, left alone: $($_.Exception.InnerException.Message)"); continue }
                $gone++
                Remove-RustTargetFolder $away $said
            }
            if ($gone) { $did = "over the limit of $MaxGB GB, removed $gone of $($dirs.Count) dev folders: a cold build follows" } else { $did += "a build runs there" }
        }
    }
    Write-Host ("    services\target: {0:N1} GB, {1}" -f ($bytes / 1GB), $did)
    foreach ($s in $said) { Write-Host "    $s" -ForegroundColor Yellow }
}

function Remove-RustTargetFolder([string]$Path, $Said) {
    $r = Invoke-NativeCaptured "$env:SystemRoot\System32\cmd.exe" @("/d", "/c", "rd /s /q `"$Path`"") "rust-target-rd"
    if (Test-Path -LiteralPath $Path) { $Said.Add("WARNING: $Path is not all removed, the next full test tries again: $($r.Text.Trim())") }
}

# RUY-2066: Limit-RustTarget on a small stand-in checkout with a limit of 1 MB.
function Test-RustTargetLimit {
    $fx = Join-Path $Repo "output\rust-target-fixture"
    $debug = Join-Path $fx "services\target\debug"; $linux = Join-Path $fx "services\target\x86_64-unknown-linux-gnu\debug"
    $release = Join-Path $fx "services\target\release"; $other = Join-Path $fx "other"; $kept = Join-Path $other "kept.txt"
    $bad = @()
    $run = { param([double]$MaxGB = 0.001) @(Limit-RustTarget $fx $MaxGB 6>&1 | ForEach-Object { "$_" }) -join " " }
    $fill = {
        foreach ($d in "$debug\deps", "$linux\deps", $release, $other) { [void][IO.Directory]::CreateDirectory($d) }
        foreach ($f in "$debug\deps\a.pdb", "$linux\deps\b.rmeta") { [IO.File]::WriteAllBytes($f, (New-Object byte[] 800KB)) }
        [IO.File]::WriteAllText("$release\ruya-pack.exe", "x"); [IO.File]::WriteAllText($kept, "x")
    }
    # What the call has to say, and whether each of the two folders is still there.
    $check = { param($Name, $Text, $Want, $DebugStays, $LinuxStays)
        if ($Text -notmatch $Want -or (Test-Path "$debug\deps") -ne $DebugStays -or (Test-Path "$linux\deps") -ne $LinuxStays -or
            -not (Test-Path "$release\ruya-pack.exe") -or -not (Test-Path $kept)) { "${Name}: '$Text', debug $(Test-Path "$debug\deps"), linux $(Test-Path "$linux\deps")" } }
    $exe = $null
    $said = New-Object System.Collections.Generic.List[string]
    try {
        Remove-RustTargetFolder $fx $said
        $bad += $said
        $text = & $run
        & $fill
        $bad += & $check "no target" $text "0[.,]0 GB, under the limit" $true $true
        $bad += & $check "under" (& $run 0.01) "under the limit of .* kept" $true $true
        # Each folder alone is under 1 MB, together they are over. The junction inside goes, what it points to stays.
        New-Item -ItemType Junction -Path "$debug\link" -Target $other | Out-Null
        $bad += & $check "over, a junction inside" (& $run) "removed 2 of 2 dev folders: a cold build follows$" $false $false
        & $fill
        $lock = [IO.File]::Open("$debug\.cargo-lock", "Create", "ReadWrite", "ReadWrite, Delete")
        try { $bad += & $check "cargo's lock held" (& $run) "removed 1 of 2 .*WARNING: .*debug is in use, left alone" $true $false } finally { $lock.Close() }
        & $fill
        # What an earlier delete left (a file is open): a warning, the call goes on, and the next one removes the rest.
        $rest = "$debug.removing-1"; [void][IO.Directory]::CreateDirectory($rest)
        $lock = [IO.File]::Open("$rest\held", "Create", "ReadWrite", "None")
        try { $bad += & $check "a delete that stops" (& $run) "removed 2 of 2 .*WARNING: .*debug\.removing-1 is not all removed" $false $false } finally { $lock.Close() }
        $bad += & $check "the next run" (& $run) "0[.,]0 GB, under the limit .* kept$" $false $false
        if (Test-Path $rest) { $bad += "the next run did not remove the rest" }
        # A target folder that is itself a junction, to a folder that is over the limit.
        $away = Join-Path $fx "elsewhere"; [void][IO.Directory]::CreateDirectory("$away\debug\deps"); [void][IO.Directory]::CreateDirectory("$fx\linked\services")
        [IO.File]::WriteAllBytes("$away\debug\deps\a.pdb", (New-Object byte[] 2MB))
        New-Item -ItemType Junction -Path "$fx\linked\services\target" -Target $away | Out-Null
        $text = @(Limit-RustTarget "$fx\linked" 0.001 6>&1 | ForEach-Object { "$_" }) -join " "
        if ($text -notmatch "WARNING: .*services.target is a link, left alone" -or -not (Test-Path "$away\debug\deps\a.pdb")) { $bad += "a linked target: '$text'" }
        # A deps folder this user may not list (the deny rule goes again before the clean-up), and a read-only program.
        & $fill
        $rule = New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.WindowsIdentity]::GetCurrent().User, "ListDirectory", "Deny")
        $acl = [IO.Directory]::GetAccessControl("$debug\deps"); $acl.AddAccessRule($rule); [IO.Directory]::SetAccessControl("$debug\deps", $acl)
        try { $text = & $run 0.0005 } finally { [void]$acl.RemoveAccessRule($rule); [IO.Directory]::SetAccessControl("$debug\deps", $acl) }
        $bad += & $check "a folder that cannot be listed" $text "removed 1 of 1 .*WARNING: .*target.debug cannot be listed, left alone" $true $false
        & $fill
        [IO.File]::WriteAllText("$debug\deps\read_only-1.exe", "x"); [IO.File]::SetAttributes("$debug\deps\read_only-1.exe", "ReadOnly")
        $bad += & $check "a read-only program that does not run" (& $run) "removed 2 of 2 dev folders" $false $false
        # Last, read-only too: a program that was just ended may hold its file for a moment longer, so nothing after this needs it gone.
        & $fill
        Copy-Item (Join-Path $env:SystemRoot "System32\PING.EXE") "$debug\deps\ruya_x-1.exe"
        [IO.File]::SetAttributes("$debug\deps\ruya_x-1.exe", "ReadOnly")
        $exe = Start-Process "$debug\deps\ruya_x-1.exe" "-n 120 127.0.0.1" -PassThru -WindowStyle Hidden
        $bad += & $check "a test program runs" (& $run) "NOT removed: ruya_x-1\.exe runs there$" $true $true
    } finally {
        if ($exe) { Stop-Process -Id $exe.Id -Force -ErrorAction SilentlyContinue; $exe.WaitForExit() }
        Remove-RustTargetFolder $fx $said   # what stays is removed by the next run
    }
    foreach ($b in $bad) { Write-Host "    $b" -ForegroundColor Yellow }
    Record "services\target limit self-check (over and under it, cargo's lock, a running test program, a delete that stops, junctions, a folder it may not list, a read-only program; release stays, RUY-2066)" ($bad.Count -eq 0)
}

function Do-Rust {
    Step "Rust: fmt"
    Push-Location $Services
    Invoke-Native "cargo fmt --check" { cargo fmt --check }
    Step "Rust: clippy (Windows)"
    Invoke-Native "clippy windows" { cargo clippy --all-targets --features ruya-platform/dev-mock --locked -q -- -D warnings }
    Step "Rust: clippy (Linux target, type-checks Linux-only code)"
    # ruya-store links libflatpak (RUY-28), whose -sys crates ask pkg-config for glib and flatpak.
    # This host has no Linux sysroot: system-deps is told the library names instead (clippy only
    # type-checks, nothing is linked). The image build and CI find the real ones with pkg-config.
    $sysDeps = @{ GLIB_2_0 = "glib-2.0"; GOBJECT_2_0 = "gobject-2.0"; GIO_2_0 = "gio-2.0"; FLATPAK = "flatpak" }
    foreach ($dep in $sysDeps.Keys) {
        Set-Item "env:SYSTEM_DEPS_${dep}_NO_PKG_CONFIG" "1"
        Set-Item "env:SYSTEM_DEPS_${dep}_LIB" $sysDeps[$dep]
    }
    # ruya-romfetch links rustls with the ring provider (ADR-048 A14.6), whose build script compiles C
    # for the target; this host has no C compiler for Linux, so that one crate is type-checked for
    # Linux by CI's clippy (ci.yml, on Linux) and the image build, and here for Windows only.
    try {
        Invoke-Native "clippy linux" { cargo clippy --workspace --exclude ruya-romfetch --all-targets --features ruya-platform/dev-mock --locked -q --target x86_64-unknown-linux-gnu -- -D warnings }
    } finally {
        foreach ($dep in $sysDeps.Keys) {
            Remove-Item "env:SYSTEM_DEPS_${dep}_NO_PKG_CONFIG", "env:SYSTEM_DEPS_${dep}_LIB" -ErrorAction SilentlyContinue
        }
    }
    Step "Rust: tests"
    # RUY-1228: cargo and the test binaries it runs write to stderr on a green run too (a test that re-invokes its
    # own binary as a child, a warning): through Invoke-NativeCaptured, so PowerShell 5.1 never wraps those lines
    # in NativeCommandError records in a redirected log. The text is printed as plain text, the exit code decides.
    $test = Invoke-NativeCaptured (Get-Command cargo).Source @("test", "--features", "ruya-platform/dev-mock", "--locked", "-q") "cargo-test"
    if ($test.Text) { Write-Host $test.Text }
    Record "cargo test" ($test.ExitCode -eq 0)
    # RUY-2460: what refuses a caller without a pidfd is tested in the build the image ships too, where the developer
    # mock's way around it is not compiled in (the run above has the feature).
    $test = Invoke-NativeCaptured (Get-Command cargo).Source @("test", "-p", "ruya-platform", "--locked", "-q", "--lib", "pidfd") "cargo-test-no-mock"
    if ($test.Text) { Write-Host $test.Text }
    Record "cargo test (ruya-platform without dev-mock refuses a caller without a pidfd)" ($test.ExitCode -eq 0)
    Pop-Location
}

# A core step of `test`, not of the rust part: a new advisory must turn a run red the same day, whatever changed (RUY-1998).
function Test-CargoDeny {
    Push-Location $Services
    # The supply-chain workflow's own command (RUY-1395: a new advisory reached main first on GitHub).
    # It fetches the advisory database, so it runs only where cargo-deny is installed (RUY-19).
    if (Get-Command cargo-deny -ErrorAction SilentlyContinue) {
        Step "Rust: cargo deny (advisories, licenses, sources, bans)"
        # A failed fetch (offline, a flaky network) must not read as an advisory: when the first run fails,
        # run once more against the cached database. Still red means a real finding; green is labelled.
        # RUY-1653: yank flags come from the crates.io index cache, which `check` does not refresh: with a stale
        # cache a yanked crate read "advisories ok" here and failed in CI (RUY-1651). Fetch the index (and the
        # advisory database) first; a failed fetch is a warning, `check` below still decides.
        # RUY-1657: cargo-deny logs to stderr (warnings on a green run too): Invoke-CargoDeny keeps it out of
        # PowerShell's error records and prints it as plain text.
        if ((Invoke-CargoDeny @("fetch", "all")) -ne 0) {
            Write-Host "    cargo deny fetch failed (offline?): a crate yanked since the last fetch is not covered" -ForegroundColor Yellow
        }
        $denyArgs = @("--locked", "check", "advisories", "licenses", "sources", "bans")
        $denyOk = ((Invoke-CargoDeny $denyArgs) -eq 0)
        if (-not $denyOk) {
            Write-Host "    cargo deny failed with a fresh database fetch: checking against the cached advisory database" -ForegroundColor Yellow
            $denyOk = ((Invoke-CargoDeny (@("--offline") + $denyArgs)) -eq 0)
            if ($denyOk) {
                Write-Host "    cargo deny: green against the CACHED advisory database (the fetch failed: offline? an advisory published since is not covered)" -ForegroundColor Yellow
            }
        }
        Record "cargo deny" $denyOk
    } else {
        Write-Host "    cargo deny: SKIPPED (cargo-deny not installed; the supply-chain workflow runs it)" -ForegroundColor Yellow
    }
    Pop-Location
}

# What `shots` runs and what it would miss, from the files of a test folder (RUY-2286). Selected: "Case::test_x" for
# every test that reaches a `shotsDir + "/` in its own body or in a function of its file that it calls (Case = the
# file's TestCase name). Unselected: each test that reaches a `.save(` and is not selected, and each function with a
# `.save(` that no test calls: its pictures would silently not be written. A save that is no screenshot (a fixture
# picture a test writes for itself) says `// not a screenshot` on its line.
function Get-ShotsPlan([string]$Dir, [string[]]$Only = @()) {
    $selected = @(); $unselected = @()
    foreach ($file in Get-ChildItem $Dir -Filter *.qml) {
        if ($Only.Count -gt 0 -and $Only -notcontains $file.BaseName) { continue }
        $case = $null; $id = $null; $lastId = $null; $caseIndent = $null; $fn = $null; $end = $null; $n = 0
        $bodies = [ordered]@{}; $saves = @{}; $quoted = @{}
        foreach ($line in Get-Content -LiteralPath $file.FullName -Encoding UTF8) {
            $n++
            # Without its comment; a // inside a string stays.
            $code = if ($line.Contains("//")) { $line -replace '^((?:[^"''`/]|"(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*''|`(?:\\.|[^`\\])*`|/(?!/))*)//.*$', '$1' } else { $line }
            # The TestCase's own id and name: the lines directly inside its block (`TestCase {`, or a `...Case {` of
            # support\), never the `name:` of a component written before it or inside it.
            if ($null -eq $caseIndent -and $code -match '^(\s*)\w*Case\s*\{') { $caseIndent = $Matches[1] }
            if (-not $case -and $null -ne $caseIndent) {
                if ($code -match "^$caseIndent {4}id:\s*(\w+)") { $lastId = $Matches[1] }
                if ($code -match "^$caseIndent {4}name:\s*`"(\w+)`"") { $case = $Matches[1]; $id = $lastId }
            }
            if (-not $fn -and $code -match '^(\s*)function\s+(\w+)\s*\(') {
                $fn = $Matches[2]; $end = "^$($Matches[1])\}"
                if (-not $bodies.Contains($fn)) { $bodies[$fn] = New-Object System.Text.StringBuilder }
                # A function on one line ends here.
                if ($code.Contains("{") -and $code.Split("{").Count -eq $code.Split("}").Count) { $end = "" }
            }
            $isSave = $code.Contains(".save(") -and $line -notmatch '//\s*not a screenshot'
            if (-not $fn) {
                if ($isSave) { $unselected += "$($file.Name):$n (a .save( outside any function)" }
                continue
            }
            [void]$bodies[$fn].AppendLine($code)
            if ($isSave) { $saves[$fn] = $true }
            if ($code -match 'shotsDir \+ "/') { $quoted[$fn] = $true }
            if ($end -eq "" -or $code -match $end) { $fn = $null }
        }
        # A call is `name(` or `<the TestCase's id>.name(`; another object's method of the same name is none.
        $call = if ($id) { "(?:(?<![\w.])$id\.|(?<![\w.]))(\w+)\s*\(" } else { '(?<![\w.])(\w+)\s*\(' }
        $calls = @{}
        foreach ($k in @($bodies.Keys)) {
            $calls[$k] = @([regex]::Matches($bodies[$k].ToString(), $call) | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -cne $k -and $bodies.Contains($_) } | Select-Object -Unique)
        }
        $called = @{}
        foreach ($test in @($bodies.Keys | Where-Object { $_ -clike "test_*" -and $_ -cnotlike "*_data" })) {
            $reach = @{ $test = $true }; $todo = New-Object System.Collections.Stack; $todo.Push($test)
            while ($todo.Count -gt 0) { foreach ($c in $calls[$todo.Pop()]) { if (-not $reach.ContainsKey($c)) { $reach[$c] = $true; $todo.Push($c) } } }
            foreach ($k in $reach.Keys) { $called[$k] = $true }
            if ($case -and @($reach.Keys | Where-Object { $quoted[$_] })) { $selected += "${case}::$test" }
            elseif (@($reach.Keys | Where-Object { $saves[$_] })) { $unselected += "$($file.Name): $test" }
        }
        foreach ($k in @($saves.Keys | Where-Object { -not $called[$_] })) { $unselected += "$($file.Name): $k (no test calls it)" }
        if (-not $case -and $quoted.Count -gt 0) { $unselected += "$($file.Name): saves to shotsDir, but no TestCase name was found (a ``name:`` line directly inside ``TestCase {``)" }
    }
    return [pscustomobject]@{ Selected = $selected; Unselected = $unselected }
}

function Get-ScreenshotFunctions([string]$Dir = (Join-Path $Repo "shell\tests"), [string[]]$Only = @()) {
    return (Get-ShotsPlan $Dir $Only).Selected
}

# RUY-511: `shots tst_a tst_b.qml,tst_c` -> the file base names that exist in <Dir>; the rest is Unknown.
function Resolve-ShotsFilter([string[]]$Names, [string]$Dir) {
    $files = @(); $unknown = @()
    foreach ($n in $Names) {
        $base = [IO.Path]::GetFileNameWithoutExtension("$n".Trim())
        if ($base -and (Test-Path -LiteralPath (Join-Path $Dir "$base.qml"))) { if ($files -notcontains $base) { $files += $base } }
        else { $unknown += "$n" }
    }
    return [pscustomobject]@{ Files = $files; Unknown = $unknown }
}

# RUY-511: the functions to re-run once: only those whose own FAIL line carries the lost-activation text
# (tst_main.cpp's qFail). The QWARN line of other functions, or any other failure, never selects one.
function Get-LostActivationFailures([string[]]$LogLines) {
    $fns = @()
    foreach ($line in $LogLines) {
        if ($line -match '^FAIL!\s*:\s*(?:\w+::)*(\w+::\w+)\(.*TEST WINDOW LOST ACTIVATION' -and $fns -notcontains $Matches[1]) { $fns += $Matches[1] }
    }
    return $fns
}

function Test-ShotsFilterAndRetry {
    $dir = Join-Path $Repo "output\shots-filter-fixture"
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($x in @("a", "b")) {
        [IO.File]::WriteAllText((Join-Path $dir "tst_$x.qml"), "TestCase {`n    name: `"T$x`"`n    function test_$x() {`n        grab(shotsDir + `"/$x.png`")`n    }`n}`n")
    }
    $one = Resolve-ShotsFilter @("tst_a") $dir
    $ext = Resolve-ShotsFilter @("tst_a.qml") $dir
    $many = Resolve-ShotsFilter @("tst_a", "tst_b.qml") $dir
    $unk = Resolve-ShotsFilter @("tst_a", "tst_zz") $dir
    $fnA = @(Get-ScreenshotFunctions $dir @("tst_a"))
    $fnAll = @(Get-ScreenshotFunctions $dir)
    $ok = ($one.Files -join ",") -eq "tst_a" -and $one.Unknown.Count -eq 0 -and
        ($ext.Files -join ",") -eq "tst_a" -and ($many.Files -join ",") -eq "tst_a,tst_b" -and
        ($unk.Unknown -join ",") -eq "tst_zz" -and
        ($fnA -join ",") -eq "Ta::test_a" -and $fnAll.Count -eq 2
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    Record "shots filter self-check (with and without .qml, several names, an unknown name; only the named file's functions)" $ok
    $lost = @("QWARN  : ruyashell::WindowLostFixture::test_the_window_loses_activation_mid_test() RuyaKit test: TEST WINDOW LOST ACTIVATION (the desktop took focus); a focus failure", "FAIL!  : ruyashell::WindowLostFixture::test_the_window_loses_activation_mid_test() TEST WINDOW LOST ACTIVATION: the desktop took focus", "   Loc: [x.cpp(49)]", "Totals: 1 passed, 1 failed")
    $plain = @("QWARN  : ruyashell::WindowLostFixture::test_the_window_loses_activation_mid_test() RuyaKit test: TEST WINDOW LOST ACTIVATION (the desktop took focus); a focus failure", "FAIL!  : ruyashell::Ty::test_plain() Compared values are not the same", "Totals: 1 passed, 1 failed")
    $selLost = @(Get-LostActivationFailures $lost)
    $selPlain = @(Get-LostActivationFailures $plain)
    Record "shots retry selection self-check (a lost-activation failure is selected; an ordinary failure, even beside a lost-activation warning, is not)" ($selLost.Count -eq 1 -and $selLost[0] -eq "WindowLostFixture::test_the_window_loses_activation_mid_test" -and $selPlain.Count -eq 0)
}

function Test-ShotsFreshness {
    Add-Type -AssemblyName System.Drawing
    $dir = Join-Path $Repo "output\shots-fresh-fixture"
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir "tst_c.qml"), (@'
TestCase {
    id: tc
    name: "Tc"
    function shots(dir) {
        grabImage(tc).save(dir + "helper.png")
    }
    function lost() { grabImage(tc).save(tc.where + "lost.png") }
    function uncalled() {
        grabImage(tc).save(shotsDir + "/uncalled.png")
    }
    function test_before() {
        verify(true) // shots(shotsDir + "/") is what the next one does
    }
    function test_through_a_helper() {
        tc.shots(shotsDir + "/")
    }
    function test_unselected() {
        lost()
        other.uncalled()
    }
    function test_fixture() {
        grabImage(tc).save(late) // not a screenshot
    }
}
'@))
    # RUY-2481: a component's `name:`, before the TestCase or inside it, is not its name; a file with none says so.
    [IO.File]::WriteAllText((Join-Path $dir "tst_d.qml"), "Item {`n    Component {`n        PersonDisc {`n            name: `"Sam`"`n        }`n    }`n    TestCase {`n        Component {`n            PersonDisc {`n                name: `"Inner`"`n            }`n        }`n        name: `"Td`"`n        function test_d() { grabImage(tc).save(shotsDir + `"/d.png`") }`n    }`n}`n")
    [IO.File]::WriteAllText((Join-Path $dir "tst_e.qml"), "TestCase {`n    function test_e() { grabImage(tc).save(shotsDir + `"/e.png`") }`n}`n")
    $plan = Get-ShotsPlan $dir
    Record "shots selection self-check (a test is run through the helper it calls, under its TestCase's own name; a picture no run test writes is named, and why)" (
        ($plan.Selected -join ",") -ceq "Tc::test_through_a_helper,Td::test_d" -and
        (($plan.Unselected | Sort-Object) -join ",") -ceq "tst_c.qml: test_unselected,tst_c.qml: uncalled (no test calls it),tst_e.qml: saves to shotsDir, but no TestCase name was found (a ``name:`` line directly inside ``TestCase {``),tst_e.qml: test_e")

    $png = New-Object System.Drawing.Bitmap 4, 4
    $script:shotTime = [datetime]::UtcNow.AddHours(-1)
    function Write-Shot([string]$Name) {
        $png.Save((Join-Path $dir "$Name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
        $script:shotTime = $script:shotTime.AddSeconds(1)
        (Get-Item -LiteralPath (Join-Path $dir "$Name.png")).LastWriteTimeUtc = $script:shotTime
    }
    function Get-Review([string[]]$Writes, [string]$At) {
        $before = Get-ShotTimes $dir
        foreach ($n in $Writes) { Write-Shot $n }
        Save-ReviewCopies $dir $before $At 6>$null
        $in = @(Get-ChildItem (Join-Path $dir "review") -Filter *.png | ForEach-Object { $_.BaseName } | Sort-Object) -join ","
        $old = @(Get-Content -LiteralPath (Join-Path $dir "review\OLDER.txt") -ErrorAction SilentlyContinue | Sort-Object) -join ","
        return "$in|$old"
    }
    $got = @(
        Get-Review @("a", "b", "c") "1111"
        Get-Review @("a") "2222"
        Get-Review @("b") "2222"
        Get-Review @("c") "2222 + uncommitted changes"
    )
    # Written by something else than `shots`, after its line in SHOTS-BY.txt.
    Write-Shot "a"
    $got += Get-Review @() "2222"
    $png.Dispose()
    $want = @(
        "a,b,c|"
        "a|b.png: 1111,c.png: 1111"
        "a,b|c.png: 1111"
        "c|a.png: 2222,b.png: 2222"
        "b|a.png: unknown commit,c.png: 2222 + uncommitted changes"
    )
    $ok = ($got -join "`n") -ceq ($want -join "`n")
    if (-not $ok) { Write-Host "    review\ per run: $($got -join '; ')" -ForegroundColor Yellow }
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    Record "shots review self-check (review holds what this commit wrote; an older picture is listed with its commit)" $ok
}

# T-463: the offscreen Qt Quick tests, one process per test file (the runner takes one -input), $Shards of
# them at a time, biggest file first (a size heuristic: the long ones start early, so the last one does not
# run alone), each with its own log in <LogDir>. A file whose process exits non-zero, crashes (no "Totals"
# line) or runs longer than $TimeoutSec fails the run and its log is named. Returns the sums and the failures, and for
# the reader (RUY-2466: one file grew past the limit unseen) the slowest files and a warning for each over half the limit.
# -MakeCommand { param($file, $log) } returns @{ Exe; Args }, and -Clock { param($running) } seconds that go on when the
# check says so, not when the PC is slow (RUY-2048): both exist for the self-check below.
function Invoke-QmlShards([string[]]$Files, [string]$LogDir, [int]$Shards, [int]$TimeoutSec = 600, [scriptblock]$MakeCommand, [scriptblock]$Clock) {
    New-Item -ItemType Directory -Force $LogDir | Out-Null
    Get-ChildItem $LogDir -Filter "*.txt" -ErrorAction SilentlyContinue | Remove-Item -ErrorAction SilentlyContinue
    if (-not $MakeCommand) {
        $exe = Join-Path $ShellBuild "Release\tst_ruyashell.exe"
        $MakeCommand = { param($file, $log) @{ Exe = $exe; Args = @("-o", "`"$log,txt`"", "-input", "`"$file`"") } }.GetNewClosure()
    }
    $queue = New-Object System.Collections.Queue
    foreach ($f in ($Files | Sort-Object { (Get-Item -LiteralPath $_).Length } -Descending)) { $queue.Enqueue($f) }
    $running = @()
    $missing = @()
    $res = [pscustomobject]@{ Passed = 0; Failed = 0; Skipped = 0; Files = 0; Bad = @(); Lines = @(); Slowest = ""; Near = @() }
    $times = @()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if (-not $Clock) { $Clock = { $watch.Elapsed.TotalSeconds } }
    while ($queue.Count -gt 0 -or $running.Count -gt 0) {
        while ($queue.Count -gt 0 -and $running.Count -lt $Shards) {
            $f = $queue.Dequeue()
            $base = [IO.Path]::GetFileNameWithoutExtension($f)
            $log = Join-Path $LogDir "$base.txt"
            $cmd = & $MakeCommand $f $log
            # RUY-994: a failed build leaves no program. Start-Process would only write an error and leave no process
            # to wait for, so the file would sit until $TimeoutSec: fail it at once, naming the program (once).
            if (-not (Test-Path -LiteralPath $cmd.Exe)) {
                $res.Files++
                if ($missing -notcontains $cmd.Exe) { $missing += $cmd.Exe; $res.Bad += "$($cmd.Exe) not found: the build failed" }
                continue
            }
            $p = Start-Process -FilePath $cmd.Exe -ArgumentList $cmd.Args -PassThru -WindowStyle Hidden `
                -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err"
            $null = $p.Handle    # keeps the exit code readable after the process ended (Windows PowerShell 5.1)
            $running += [pscustomobject]@{ Proc = $p; Base = $base; Log = $log; Start = (& $Clock $running) }
        }
        Start-Sleep -Milliseconds 100
        $still = @()
        $now = & $Clock $running
        foreach ($r in $running) {
            $timedOut = (-not $r.Proc.HasExited) -and (($now - $r.Start) -gt $TimeoutSec)
            if (-not $r.Proc.HasExited -and -not $timedOut) { $still += $r; continue }
            if ($timedOut) { try { $r.Proc.Kill() } catch { } ; $r.Proc.WaitForExit(5000) | Out-Null }
            $res.Files++
            $times += [pscustomobject]@{ Base = $r.Base; Sec = $now - $r.Start }
            $totals = $null
            if (Test-Path -LiteralPath $r.Log) {
                $totals = Select-String -LiteralPath $r.Log -Pattern '^Totals: (\d+) passed, (\d+) failed, (\d+) skipped' | Select-Object -Last 1
            }
            $code = if ($timedOut) { -1 } else { $r.Proc.ExitCode }
            if ($totals) {
                $res.Passed += [int]$totals.Matches[0].Groups[1].Value
                $res.Failed += [int]$totals.Matches[0].Groups[2].Value
                $res.Skipped += [int]$totals.Matches[0].Groups[3].Value
            }
            if ($timedOut -or $code -ne 0 -or -not $totals) {
                $why = if ($timedOut) { "hung (killed after $TimeoutSec s)" } elseif (-not $totals) { "crashed (exit code $code, no Totals line)" } else { "failed (exit code $code)" }
                $res.Bad += "$($r.Base): $why - log $($r.Log)"
                if (Test-Path -LiteralPath $r.Log) {
                    $res.Lines += Get-Content -LiteralPath $r.Log | Where-Object { $_ -match '^(FAIL|XPASS|Totals)|failure location' } | ForEach-Object { "$($r.Base): $_" }
                }
            }
            if (Test-Path -LiteralPath $r.Log) {
                # QWARN lines (font directory, expected rejections) stay in the log; a QCRITICAL is shown.
                $res.Lines += Get-Content -LiteralPath $r.Log | Where-Object { $_ -match '^QCRITICAL' } | ForEach-Object { "$($r.Base): $_" }
            }
        }
        $running = $still
    }
    $times = @($times | Sort-Object @{ Expression = "Sec"; Descending = $true }, Base)
    $res.Slowest = @($times | Select-Object -First 5 | ForEach-Object { "{0} {1:F0} s" -f $_.Base, $_.Sec }) -join ", "
    $res.Near = @($times | Where-Object { $_.Sec * 2 -gt $TimeoutSec } | ForEach-Object { "{0} took {1:F0} s, over half of its limit of {2} s: split it by subject" -f $_.Base, $_.Sec, $TimeoutSec })
    $res | Add-Member -NotePropertyName Seconds -NotePropertyValue $watch.Elapsed.TotalSeconds
    return $res
}

# The gate: every shell\tests\tst_*.qml offscreen, $Shards processes at a time, one combined verdict.
function Run-QmlShards {
    $files = @(Get-ChildItem (Join-Path $Repo "shell\tests") -Filter "tst_*.qml" | ForEach-Object { $_.FullName })
    $logDir = Join-Path $ShellBuild "qmltest"
    # The gate runs offscreen: immune to a locked screen, OS focus changes and other windows, same as CI.
    $env:QT_QPA_PLATFORM = "offscreen"
    $res = Invoke-QmlShards $files $logDir $Shards
    Remove-Item Env:\QT_QPA_PLATFORM -ErrorAction SilentlyContinue
    $res.Lines | ForEach-Object { Write-Host "    $_" }
    foreach ($b in $res.Bad) { Write-Host "    SHARD FAILED: $b" -ForegroundColor Red }
    Write-Host ("    Totals: {0} passed, {1} failed, {2} skipped in {3} files, {4} at a time, {5:N0} s (logs: {6})" -f $res.Passed, $res.Failed, $res.Skipped, $res.Files, $Shards, $res.Seconds, $logDir)
    Write-Host "    Slowest: $($res.Slowest)"
    foreach ($n in $res.Near) { Write-Host "    WARNING: $n" -ForegroundColor Yellow }
    Record "Qt Quick tests" ($res.Bad.Count -eq 0 -and $res.Failed -eq 0 -and $res.Files -eq $files.Count)
}

# T-463: the shard runner's failure paths, on stand-in programs (a test file is a name here): a run with a
# failed file, a crash (no Totals line), a hang and a pass must give the right verdict, name the log of each
# bad file and add up the totals of the good ones.
function Test-QmlShardRunner {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-shards-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fx | Out-Null
    $names = "tst_ok1", "tst_ok2", "tst_fail", "tst_crash", "tst_hang"
    foreach ($n in $names) { Set-Content -LiteralPath (Join-Path $fx "$n.qml") -Value "x" }
    $ps = (Get-Command powershell.exe).Source
    # RUY-2048: no limit here is a guess about the PC. The runner's time stands still until the hanging file is the only one
    # left (a look comes after the free places are filled, so the queue is empty then), and is past the limit from there on.
    $hangLimit = 4
    $aloneClock = { param($running) if (@($running).Count -eq 1 -and @($running)[0].Base -eq "tst_hang") { 1000 } else { 0 } }
    $make = {
        param($file, $log)
        $base = [IO.Path]::GetFileNameWithoutExtension($file)
        $line = "Totals: 3 passed, 0 failed, 1 skipped, 0 blacklisted, 5ms"
        $body = switch ($base) {
            "tst_fail"  { "Set-Content -LiteralPath '$log' 'FAIL!  : x::test_y() boom'; Add-Content -LiteralPath '$log' 'Totals: 2 passed, 1 failed, 0 skipped, 0 blacklisted, 5ms'; exit 1" }
            "tst_crash" { "Set-Content -LiteralPath '$log' 'Start testing of x'; exit 3" }
            "tst_hang"  { "Start-Sleep -Seconds 600" }
            default     { "Set-Content -LiteralPath '$log' '$line'; exit 0" }
        }
        @{ Exe = $ps; Args = @("-NoProfile", "-Command", "`"$body`"") }
    }.GetNewClosure()
    $all = @($names | ForEach-Object { Join-Path $fx "$_.qml" })
    $r = Invoke-QmlShards $all (Join-Path $fx "logs") 2 $hangLimit $make $aloneClock
    $bad = $r.Bad -join "`n"
    $ok = ($r.Files -eq 5) -and ($r.Bad.Count -eq 3) -and ($r.Passed -eq 8) -and ($r.Failed -eq 1) -and ($r.Skipped -eq 2) `
        -and ($bad -match 'tst_fail: failed .*tst_fail\.txt') -and ($bad -match 'tst_crash: crashed .*tst_crash\.txt') -and ($bad -match "tst_hang: hung \(killed after $hangLimit s\) .*tst_hang\.txt") `
        -and ($bad -notmatch 'tst_ok')
    if (-not $ok) { Write-Host "    got: files $($r.Files), passed $($r.Passed), failed $($r.Failed), skipped $($r.Skipped), bad:`n$bad" -ForegroundColor Yellow }
    Record "shard runner self-check (a failed, a crashed and a hung file are named by log; the totals add up)" $ok

    # RUY-2466: a file over half the limit is named, and the run stays green. One file at a time, so the clock can say 3 s of
    # 4 for the one and none for the other.
    $slowClock = { param($running) if (@($running).Count -eq 1 -and @($running)[0].Base -eq "tst_ok1") { 3 } else { 0 } }
    $n = Invoke-QmlShards $all[0..1] (Join-Path $fx "logs-near") 1 4 $make $slowClock
    $nearOk = ($n.Bad.Count -eq 0) -and ($n.Files -eq 2) -and ($n.Slowest -eq "tst_ok1 3 s, tst_ok2 0 s") -and
        ($n.Near.Count -eq 1) -and ($n.Near[0] -eq "tst_ok1 took 3 s, over half of its limit of 4 s: split it by subject")
    if (-not $nearOk) { Write-Host "    got: bad $($n.Bad.Count), slowest '$($n.Slowest)', near '$($n.Near -join ' | ')'" -ForegroundColor Yellow }
    Record "shard runner self-check (the slowest files have their seconds; one over half the limit is a warning, not a failure)" $nearOk

    # RUY-994: a program that is not there (the build failed) is a named failure at once, not a wait for the limit.
    $gone = Join-Path $fx "build\tst_gone.exe"
    $makeGone = { param($file, $log) @{ Exe = $gone; Args = @("-input", "`"$file`"") } }.GetNewClosure()
    # The clock goes on by a second per look: "at once" is one look, whatever the PC does (RUY-2048).
    $looks = @{ N = 0 }
    $g = Invoke-QmlShards $all (Join-Path $fx "logs-gone") 2 30 $makeGone { ++$looks.N; return $looks.N }
    $goneOk = ($g.Files -eq 5) -and ($g.Bad.Count -eq 1) -and ($g.Bad[0] -eq "$gone not found: the build failed") -and ($g.Passed -eq 0) -and ($looks.N -le 1)
    if (-not $goneOk) { Write-Host ("    got: files $($g.Files), bad $($g.Bad.Count): $($g.Bad -join ' | '), $($looks.N) looks") -ForegroundColor Yellow }
    Record "shard runner self-check (a missing test program is one FAILED naming the file, at the first look, not a wait for the limit)" $goneOk

    # The same for CI's twin, scripts/run-qml-tests.sh (Git's bash), with a stand-in test program.
    # RUY-1232: the bash is lib-bash.ps1's Find-Bash (never the WSL launcher); none is a failure, not a skip.
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $bash = Find-Bash
    if (-not $bash) {
        Record "shard runner (sh) self-check: no bash found (Git for Windows' bash.exe, or one on PATH that is not the WSL launcher)" $false
    } else {
        $fake = "#!/bin/bash`nlog=`"`${2%,txt}`"; base=`$(basename `"`$4`" .qml)`ncase `$base in`n" +
            "  tst_fail) echo 'FAIL!  : x::test_y() boom' > `"`$log`"; echo 'Totals: 2 passed, 1 failed, 0 skipped, 0 blacklisted, 5ms' >> `"`$log`"; exit 1;;`n" +
            "  tst_crash) echo Start > `"`$log`"; exit 3;;`n  tst_hang) trap '' TERM; exec sleep 600;;`n  tst_slow) echo 'Totals: 1 passed, 0 failed, 0 skipped, 0 blacklisted, 5ms' > `"`$log`"; sleep 3;;`n" +
            "  *) echo 'Totals: 3 passed, 0 failed, 1 skipped, 0 blacklisted, 5ms' > `"`$log`";;`nesac`n"
        $fakePath = Join-Path $fx "fake-tst.sh"
        [IO.File]::WriteAllText($fakePath, $fake, (New-Object System.Text.UTF8Encoding($false)))
        # Only the hanging file gets the real limit of 2 s: a loaded PC can need longer for a file that ends (RUY-2048).
        $limitHang = Join-Path $fx "limit-hang.sh"
        [IO.File]::WriteAllText($limitHang, "timeout() { case `"`$*`" in *tst_hang*) command timeout `"`$@`";; *) shift 3; `"`$@`";; esac; }`n" +
            "export -f timeout`nexec bash `"`$@`"`n", (New-Object System.Text.UTF8Encoding($false)))
        $env:RUYA_QML_TIMEOUT = "2"
        $logsSh = (Join-Path $fx "logs-sh") -replace '\\', '/'
        # The hanging file ignores the polite signal, so only the script's -k ends it. The limit on the whole call is for a
        # hang of Git Bash itself: its timeout and sleep once stood still for an hour, and docs with them (RUY-2197).
        $shArgs = @($limitHang, (Join-Path $PSScriptRoot "run-qml-tests.sh"), $fakePath, "2", $logsSh, $fx | ForEach-Object { "`"$($_ -replace '\\', '/')`"" })
        $sh = Invoke-NativeCaptured $bash $shArgs "shard-runner-sh" -LimitMin 3
        # RUY-2466: a file that passes after more than half the limit is a warning. It has no limit here, so a slow PC only
        # makes its seconds more.
        $slowDir = Join-Path $fx "slow"
        New-Item -ItemType Directory -Path $slowDir | Out-Null
        Set-Content -LiteralPath (Join-Path $slowDir "tst_slow.qml") -Value "x"
        $slowArgs = @($limitHang, (Join-Path $PSScriptRoot "run-qml-tests.sh"), $fakePath, "2", (Join-Path $fx "logs-sh-slow"), $slowDir | ForEach-Object { "`"$($_ -replace '\\', '/')`"" })
        $slow = Invoke-NativeCaptured $bash $slowArgs "shard-runner-sh-slow" -LimitMin 3
        $out = $sh.Text
        $shExit = if ($sh.LimitHit) { "none: ended after 3 minutes" } else { $sh.ExitCode }
        Remove-Item Env:\RUYA_QML_TIMEOUT -ErrorAction SilentlyContinue
        $shOk = ($shExit -eq 1) -and ($out -match 'tst_fail: failed .*logs-sh/tst_fail\.txt') -and ($out -match 'tst_crash: crashed or hung .*logs-sh/tst_crash\.txt') `
            -and ($out -match 'tst_hang: crashed or hung .*logs-sh/tst_hang\.txt') -and ($out -notmatch 'tst_ok\d: ') `
            -and ($out -match 'Totals: 8 passed, 1 failed, 2 skipped in 4 files')
        if (-not $shOk) { Write-Host "    exit $shExit, output:`n$out" -ForegroundColor Yellow }
        Record "shard runner (sh) self-check (CI's script names a failed, a crashed and a hung file by log; the totals add up)" $shOk

        $slowOk = (-not $slow.LimitHit) -and ($slow.ExitCode -eq 0) -and ($slow.Text -match '(?m)^Slowest: tst_slow \d+ s\r?$') `
            -and ($slow.Text -match '(?m)^WARNING: tst_slow took \d+ s, over half of its limit of 2 s: split it by subject\r?$')
        if (-not $slowOk) { Write-Host "    exit $($slow.ExitCode), output:`n$($slow.Text)" -ForegroundColor Yellow }
        Record "shard runner (sh) self-check (CI's script names the slowest files; one over half the limit is a warning, not a failure)" $slowOk

        # RUY-1202: the same script with a program that is not there: one named line, exit 1, at once, no per-file lines.
        $goneSh = ((Join-Path $fx "build\tst_gone") -replace '\\', '/')
        # At once: it ends before it makes its log folder.
        $goneLogs = Join-Path $fx "logs-sh-gone"
        $outGone = (& $bash (Join-Path $PSScriptRoot "run-qml-tests.sh") $goneSh 2 ($goneLogs -replace '\\', '/') ($fx -replace '\\', '/') 2>&1 | Out-String)
        $goneShExit = $LASTEXITCODE
        $goneShLines = @($outGone -split "`r?`n" | Where-Object { $_ -ne '' })
        $goneShOk = ($goneShExit -eq 1) -and ($goneShLines.Count -eq 1) -and ($goneShLines[0] -eq "SHARD FAILED: $goneSh not found: the build failed") -and -not (Test-Path -LiteralPath $goneLogs)
        if (-not $goneShOk) { Write-Host "    exit $goneShExit, log folder $(Test-Path -LiteralPath $goneLogs), output:`n$outGone" -ForegroundColor Yellow }
        Record "shard runner (sh) self-check (CI's script names a missing test program once and exits 1 at once, no line per file)" $goneShOk

        # RUY-2523: the parts CI's jobs run beside each other: every file in exactly one, and a bad file makes its part red.
        $parts = Invoke-NativeCaptured $bash @("`"$((Join-Path $PSScriptRoot "test-qml-parts.sh") -replace '\\', '/')`"") "shard-runner-parts" -LimitMin 3
        $partsOk = (-not $parts.LimitHit) -and ($parts.ExitCode -eq 0) -and ($parts.Text -match '(?m)^test-qml-parts: ok\r?$')
        if (-not $partsOk) { Write-Host "    exit $($parts.ExitCode), output:`n$($parts.Text)" -ForegroundColor Yellow }
        Record "shard runner (sh) self-check (CI's parts: every file in exactly one, the big ones spread, a bad file makes its part red)" $partsOk
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
}

# RUY-654: revert-check.ps1 gives the same verdict (exit code and CAUGHT line) whether its output is piped
# through Select-Object -Last 3 or not, on a stand-in runner: a mutation the "test" notices is CAUGHT, one
# that changes nothing is NOT CAUGHT.
function Test-RevertCheckPiping {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-revert-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fx | Out-Null
    $target = Join-Path $fx "target.txt"
    [IO.File]::WriteAllText($target, "value=good`n")
    $runner = { if ((Get-Content -Raw -LiteralPath $target) -match 'value=bad') { "FAIL!  : tst_fixture::test_value()"; "Totals: 0 passed, 1 failed" } else { "Totals: 1 passed, 0 failed" } }.GetNewClosure()
    $script = Join-Path $PSScriptRoot "revert-check.ps1"
    $ok = $true
    # One case: run revert-check (output plain or piped through Select-Object -Last 3) with -File/-Old/-New and
    # $Extra's parameters; the verdict is CAUGHT (exit 0, a CAUGHT line, plus $AlsoCaught when given) or NOT CAUGHT
    # (exit 1), and the file is back to its original text. Returns $true when it holds; says what it saw when not.
    function Test-RevertCase($Label, $Run, $File, $New, $Piped, $Caught, $Extra, $AlsoCaught = $null) {
        $params = @{ File = $File; Old = "value=good"; New = $New } + $Extra
        if ($Piped) { $lines = @(& $Run @params *>&1 | Select-Object -Last 3 | Out-String -Stream) }
        else { $lines = @(& $Run @params *>&1 | Out-String -Stream) }
        $code = $LASTEXITCODE
        $text = $lines -join "`n"
        $said = if ($Caught) { ($text -match '(?m)^CAUGHT') -and (-not $AlsoCaught -or $text -match $AlsoCaught) } else { $text -match 'NOT CAUGHT' }
        $good = ($code -eq $(if ($Caught) { 0 } else { 1 })) -and $said -and ((Get-Content -Raw -LiteralPath $File) -eq "value=good`n")
        if (-not $good) { Write-Host "    ${Label}: exit $code, output:`n$text" -ForegroundColor Yellow }
        return [bool]$good
    }
    $staleLog = Join-Path $fx "ruya-qmltest-tst_fixture.txt"
    # The third case: a failing log left by an earlier run must not make a no-op mutation look caught.
    foreach ($case in @(@{ New = "value=bad"; Caught = $true }, @{ New = "value=good"; Caught = $false }, @{ New = "value=good"; Caught = $false; Stale = $true })) {
        foreach ($piped in @($false, $true)) {
            if ($case.Stale) { Set-Content -LiteralPath $staleLog -Value "FAIL!  : tst_fixture::test_old()" }
            if (-not (Test-RevertCase "piped=$piped caught=$($case.Caught)" $script $target $case.New $piped $case.Caught @{ Runner = $runner; Test = "tst_fixture"; LogDir = $fx })) { $ok = $false }
        }
    }
    # RUY-659: default mode also takes the child's exit code: a stand-in that exits non-zero with no failing
    # log line is CAUGHT (a Record-style self-check failure), one that exits 0 with none is NOT CAUGHT.
    $exitRunner = { if ((Get-Content -Raw -LiteralPath $target) -match 'value=bad') { $global:LASTEXITCODE = 3; "FAILED: fixture self-check" } else { $global:LASTEXITCODE = 0; "ALL GREEN" } }.GetNewClosure()
    foreach ($case in @(@{ New = "value=bad"; Caught = $true }, @{ New = "value=good"; Caught = $false })) {
        foreach ($piped in @($false, $true)) {
            if (-not (Test-RevertCase "exit-code piped=$piped caught=$($case.Caught)" $script $target $case.New $piped $case.Caught @{ Runner = $exitRunner; Test = "tst_fixture"; LogDir = $fx })) { $ok = $false }
        }
    }
    # RUY-657: -Mode docs / vmchecks / vmlint take the verdict from the child's failure ("FAILED: ..." from the stand-in).
    $docsRunner = { if ((Get-Content -Raw -LiteralPath $target) -match 'value=bad') { "    FAILED: fixture lint"; "FAILED: fixture lint" } else { "ALL GREEN (docs)" } }.GetNewClosure()
    foreach ($mode in @("docs", "vmchecks", "vmlint")) {
        foreach ($case in @(@{ New = "value=bad"; Caught = $true }, @{ New = "value=good"; Caught = $false })) {
            foreach ($piped in @($false, $true)) {
                if (-not (Test-RevertCase "mode=$mode piped=$piped caught=$($case.Caught)" $script $target $case.New $piped $case.Caught @{ Mode = $mode; Runner = $docsRunner })) { $ok = $false }
            }
        }
    }
    # RUY-1203: a child that dies on a terminating error (the RUY-994 case) leaves no Totals or FAILED line and does
    # not return; it is CAUGHT, says "child aborted" and exits 0, in every mode; the same child with nothing to
    # throw about is NOT CAUGHT.
    $throwRunner = { if ((Get-Content -Raw -LiteralPath $target) -match 'value=bad') { throw "fixture child died (FAILED: cmake)" } else { "ALL GREEN" } }.GetNewClosure()
    foreach ($mode in @("default", "docs", "vmchecks", "vmlint", "kit")) {
        foreach ($case in @(@{ New = "value=bad"; Caught = $true }, @{ New = "value=good"; Caught = $false })) {
            foreach ($piped in @($false, $true)) {
                if (-not (Test-RevertCase "aborted child mode=$mode piped=$piped caught=$($case.Caught)" $script $target $case.New $piped $case.Caught @{ Mode = $mode; Runner = $throwRunner; Test = "tst_fixture"; LogDir = $fx } 'child aborted: fixture child died')) { $ok = $false }
            }
        }
    }
    # The Rust mode also judges an aborted child before its "no test matched" heuristic (no result lines, no
    # "error:" in the text, which was exit 2): a copy of the script in a fixture checkout (its own .git and
    # services\<crate>\) takes the stand-in runner through the Rust verdict path.
    $rustRepo = Join-Path $fx "rust-checkout"
    New-Item -ItemType Directory -Path (Join-Path $rustRepo "scripts"), (Join-Path $rustRepo "services\fixturecrate") -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $rustRepo ".git") -Value "gitdir: elsewhere"
    foreach ($s in $RevertCheckFiles) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $s) -Destination (Join-Path $rustRepo "scripts") }
    $rustTarget = Join-Path $rustRepo "services\fixturecrate\lib.rs"
    [IO.File]::WriteAllText($rustTarget, "value=good`n")
    $rustThrow = { if ((Get-Content -Raw -LiteralPath $rustTarget) -match 'value=bad') { throw "fixture cargo died" } else { "test result: ok. 1 passed; 0 failed" } }.GetNewClosure()
    foreach ($case in @(@{ New = "value=bad"; Caught = $true }, @{ New = "value=good"; Caught = $false })) {
        if (-not (Test-RevertCase "aborted child, rust mode caught=$($case.Caught)" (Join-Path $rustRepo "scripts\revert-check.ps1") $rustTarget $case.New $false $case.Caught @{ Runner = $rustThrow; Test = "fixture_test" } 'child aborted: fixture cargo died')) { $ok = $false }
    }
    # A failing doc test's name holds spaces ("<file> - <item> (line n)"): it is still a failing test.
    $docTest = { if ((Get-Content -Raw -LiteralPath $rustTarget) -match 'value=bad') { "    src\lib.rs - Fixture (line 5) --- FAILED"; "test result: FAILED. 0 passed; 1 failed" } else { "test result: ok. 1 passed; 0 failed" } }.GetNewClosure()
    if (-not (Test-RevertCase "doc test, rust mode" (Join-Path $rustRepo "scripts\revert-check.ps1") $rustTarget "value=bad" $false $true @{ Runner = $docTest; Test = "fixture_test" } 'Fixture \(line 5\)')) { $ok = $false }
    # RUY-765: a relative -File resolves against the current location; one that is not there is refused and
    # never created in this checkout; a file in another checkout (a worktree) is refused, unchanged.
    Push-Location $fx
    try {
        $lines = @(& $script -File "target.txt" -Old "value=good" -New "value=bad" -Runner $runner -Test tst_fixture -LogDir $fx *>&1 | Out-String -Stream)
        if ($LASTEXITCODE -ne 0 -or (Get-Content -Raw -LiteralPath $target) -ne "value=good`n") { $ok = $false; Write-Host "    relative -File: exit $LASTEXITCODE, output:`n$($lines -join "`n")" -ForegroundColor Yellow }
        $ghost = "ruya-revert-ghost-" + [guid]::NewGuid().ToString("N") + ".qml"
        $null = & $script -File $ghost -Old "a" -New "b" -Runner $runner *>&1 | Out-String
        $code = $LASTEXITCODE
        if ($code -ne 2 -or (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) $ghost)) -or (Test-Path -LiteralPath (Join-Path $fx $ghost))) { $ok = $false; Write-Host "    missing relative -File: exit $code (want 2) or a file was created" -ForegroundColor Yellow }
    } finally { Pop-Location }
    $other = Join-Path $fx "other-checkout"
    New-Item -ItemType Directory -Path $other | Out-Null
    Set-Content -LiteralPath (Join-Path $other ".git") -Value "gitdir: elsewhere"
    $otherFile = Join-Path $other "target.txt"
    [IO.File]::WriteAllText($otherFile, "value=good`n")
    $null = & $script -File $otherFile -Old "value=good" -New "value=bad" -Runner $runner *>&1 | Out-String
    $code = $LASTEXITCODE
    if ($code -ne 2 -or (Get-Content -Raw -LiteralPath $otherFile) -ne "value=good`n") { $ok = $false; Write-Host "    file in another checkout: exit $code (want 2) or it was changed" -ForegroundColor Yellow }
    # RUY-2337: an empty -New or -Old is exit 2 with no verdict, and sets $LASTEXITCODE: after a check that was
    # CAUGHT (0), a batch that reads it does not take that 0 for this one.
    foreach ($empty in @(@{ Old = "value=good"; New = "" }, @{ Old = ""; New = "value=bad" })) {
        $global:LASTEXITCODE = 0
        $text = $(try { & $script -File $target @empty -Runner $runner -Test tst_fixture -LogDir $fx *>&1 | Out-String -Width 4096 } catch { "$_" })
        if ($LASTEXITCODE -ne 2 -or $text -match 'CAUGHT' -or $text -notmatch 'must not be empty' -or (Get-Content -Raw -LiteralPath $target) -ne "value=good`n") {
            $ok = $false; Write-Host "    empty -Old '$($empty.Old)' -New '$($empty.New)': exit $LASTEXITCODE (want 2), output: $text" -ForegroundColor Yellow
        }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "revert-check self-check (CAUGHT / NOT CAUGHT is the same plain and piped through Select-Object -Last 3; paths resolve against the caller, RUY-765; an empty -Old or -New is exit 2, RUY-2337)" $ok
}

# RUY-752: a revert-check run that is killed cannot restore its mutation in a `finally`, so the next run applies
# the pending record it left. With a stand-in -Runner the record lives beside the fixture file.
function Test-RevertCheckRestore {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-revert-restore-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fx | Out-Null
    $target = Join-Path $fx "target.txt"
    $record = Join-Path $fx "revert-check-pending.json"
    $original = "value=good`n"
    $script = Join-Path $PSScriptRoot "revert-check.ps1"
    $ok = $true
    $mutated = Get-RevertHash ([Text.Encoding]::UTF8.GetBytes("value=bad`n"))
    $writeRecord = { [IO.File]::WriteAllText($record, (@{ path = $target; bytes = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($original)); mutated = $mutated } | ConvertTo-Json -Compress)) }.GetNewClosure()
    $plain = { "Totals: 1 passed, 0 failed" }
    # A normal run leaves no record behind, whatever the verdict; the record is there while the file is mutated
    # (the stand-in "fails" a test named after what it saw, which the verdict lists).
    $seen = { if (Test-Path -LiteralPath $record) { "FAIL!  : record_present_while_mutated" } else { "FAIL!  : no_record_while_mutated" } }.GetNewClosure()
    [IO.File]::WriteAllText($target, $original)
    $lines = @(& $script -File $target -Old "value=good" -New "value=good" -Runner $seen *>&1 | Out-String -Stream)
    if (($lines -join "`n") -notmatch 'record_present_while_mutated') { $ok = $false; Write-Host "    no pending record while the file was mutated" -ForegroundColor Yellow }
    $bad = { "FAIL!  : tst_fixture::test_value()" }
    foreach ($case in @(@{ Name = "CAUGHT"; Runner = $bad; Old = "value=good" }, @{ Name = "NOT CAUGHT"; Runner = $plain; Old = "value=good" }, @{ Name = "exit 2"; Runner = $plain; Old = "value=absent" })) {
        $null = & $script -File $target -Old $case.Old -New "value=bad" -Runner $case.Runner *>&1 | Out-String
        if ((Test-Path -LiteralPath $record) -or [IO.File]::ReadAllText($target) -ne $original) { $ok = $false; Write-Host "    $($case.Name) run left a record or a changed file" -ForegroundColor Yellow }
    }
    Record "revert-check record self-check (a record is written before the mutation; CAUGHT, NOT CAUGHT and exit 2 runs leave none, RUY-752)" $ok
    # A killed run: a record, and the file still mutated. The next run restores it (also before it looks for -Old)
    # and says so.
    $ok = $true
    [IO.File]::WriteAllText($target, "value=bad`n")
    & $writeRecord
    $lines = @(& $script -File $target -Old "value=good" -New "value=bad" -Runner $bad *>&1 | Out-String -Stream)
    $text = $lines -join "`n"
    if ([IO.File]::ReadAllText($target) -ne $original -or (Test-Path -LiteralPath $record) -or $text -notmatch 'restored a mutation left by a killed revert-check run' -or $text -notmatch '(?m)^CAUGHT') {
        $ok = $false; Write-Host "    killed run: the file or the record was not restored (output:`n$text)" -ForegroundColor Yellow
    }
    Record "revert-check restore self-check (the pending record of a killed run restores the mutated file at the next start, RUY-752)" $ok
    # A record whose file is already original is only removed.
    $ok = $true
    & $writeRecord
    $lines = @(& $script -File $target -Old "value=good" -New "value=good" -Runner $plain *>&1 | Out-String -Stream)
    if ([IO.File]::ReadAllText($target) -ne $original -or (Test-Path -LiteralPath $record) -or ($lines -join "`n") -match 'restored a mutation left') {
        $ok = $false; Write-Host "    stale record: not just removed (output:`n$($lines -join "`n"))" -ForegroundColor Yellow
    }
    Record "revert-check stale record self-check (a record whose file is already original is only removed, RUY-752)" $ok
    # What may not be undone or forgotten (RUY-2049): each ends exit 2, leaves the file as it is and keeps the record. In the
    # last two the check itself runs, and its file is held open, or edited, before it restores.
    $problems = @()
    $held = @{}
    $hold = { $held.Lock = [IO.File]::Open($target, "Open", "Read", "Read"); "FAIL!  : tst_fixture::test_value()" }.GetNewClosure()
    $edit = { [IO.File]::AppendAllText($target, "my work`n"); "FAIL!  : tst_fixture::test_value()" }.GetNewClosure()
    $changed = "has changed since the mutation.*$([regex]::Escape("$record.original")).*delete the record by hand: $([regex]::Escape($record))"
    foreach ($case in @(
        @{ Name = "edited after the kill"; File = "value=bad`nmy work`n"; Said = $changed },
        @{ Name = "held open after the kill"; File = "value=bad`n"; Before = $hold; Said = "could not restore .* -Restore" },
        @{ Name = "gone after the kill"; File = ""; Said = "is not there any more.*delete the record by hand: $([regex]::Escape($record))" },
        @{ Name = "a damaged record"; File = "value=bad`n"; Broken = $true; Said = "cannot be read.*a mutation may be left.*delete the record by hand: $([regex]::Escape($record))" },
        @{ Name = "held open during the check"; File = "value=bad`n"; Runner = $hold; Said = "NOT restored == could not restore .* -Restore" },
        @{ Name = "edited during the check"; File = "value=bad`nmy work`n"; Runner = $edit; Said = "NOT restored == .*$changed" })) {
        Remove-Item -LiteralPath $record, "$record.original" -Force -ErrorAction SilentlyContinue
        $runner = $plain
        if ($case.Runner) { [IO.File]::WriteAllText($target, $original); $runner = $case.Runner }
        else {
            if ($case.File) { [IO.File]::WriteAllText($target, $case.File) } else { Remove-Item -LiteralPath $target }
            if ($case.Broken) { [IO.File]::WriteAllText($record, '{"path":') } else { & $writeRecord }
            if ($case.Before) { $null = & $case.Before }
        }
        try { $said = & $script -File $target -Old "value=good" -New "value=bad" -Runner $runner *>&1 | Out-String -Width 4096; $code = $LASTEXITCODE }
        finally { if ($held.Lock) { $held.Lock.Dispose(); $held.Lock = $null } }
        $here = if (Test-Path -LiteralPath $target) { [IO.File]::ReadAllText($target) } else { "" }
        $copy = if (Test-Path -LiteralPath "$record.original") { [IO.File]::ReadAllText("$record.original") } else { "" }
        if ($code -ne 2 -or $here -ne $case.File -or -not (Test-Path -LiteralPath $record) -or $said -notmatch $case.Said -or $said -match "restored a mutation|== restored" -or
            ($case.Said -match "original" -and $copy -ne $original)) {
            $problems += "$($case.Name): exit $code, file '$here', record $(Test-Path -LiteralPath $record), original '$copy', said: $said"
        }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "revert-check refused restore self-check (a file edited, held open or gone since the mutation, or a damaged record: exit 2, nothing overwritten, the record stays, RUY-2049)" (-not $problems)
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
}

# revert-check.ps1 and what it reads from its own folder.
$RevertCheckFiles = @("revert-check.ps1", "lib-revert-check.ps1", "lib-host-lock.ps1", "lib-bash.ps1", "linux-bash.sh")

# RUY-2049: a check that is killed with its mutation in the file, in a real repository with the real hook. Until it is
# restored nothing may be committed or tested there, and while a check runs nobody else restores its mutation.
function Test-RevertCheckKilled {
    $problems = @()
    $holder = $null
    $oldLockDir = $env:RUYA_LOCK_DIR
    $dir = New-DevFixture "revert-killed" "function Invoke-Stub([string]`$Name) { Step `$Name; Record `$Name `$true }`r`n" @("revert-check.ps1", "lib-bash.ps1", "linux-bash.sh")
    try {
        $env:RUYA_LOCK_DIR = Join-Path $dir "output\locks"
        New-Item -ItemType Directory -Force -Path (Join-Path $dir ".githooks") | Out-Null
        Copy-Item -LiteralPath (Join-Path $Repo ".githooks\pre-commit") -Destination (Join-Path $dir ".githooks")
        [IO.File]::WriteAllText((Join-Path $dir "scripts\lint-text.ps1"), "exit 0`n")
        $target = Join-Path $dir "scripts\target.txt"; $flag = Join-Path $dir "output\mutated"
        [IO.File]::WriteAllText($target, "value=good`n")
        $null = Save-ScriptFixture $dir
        & $Git -C $dir config core.hooksPath .githooks
        $check = Join-Path $dir "scripts\revert-check.ps1"; $dev = Join-Path $dir "scripts\dev.ps1"
        # Each returns "<exit code> <output on one line>".
        $commit = { $t = @(& $Git -C $dir -c user.name=check -c user.email=check@example.org commit -q --allow-empty -m try 2>&1); "$LASTEXITCODE $t" }
        $docs = { $t = @(& powershell.exe -NoProfile -File $dev docs 2>&1); "$LASTEXITCODE $t" }
        $again = { $t = @(& powershell.exe -NoProfile -Command "& '$check' -File '$target' -Old 'value=' -New 'other=' -Runner { 'Totals: 1 passed' } *>&1; exit `$LASTEXITCODE" 2>&1); "$LASTEXITCODE $t" }
        # Without the spaces: a child's console breaks its lines anywhere.
        $want = { param($When, $Said, $Pattern) if (($Said -replace "\s", "") -notmatch ($Pattern -replace "\\? ", "")) { "${When}: $Said (wanted /$Pattern/)" } }
        # What the run itself starts may use the checkout.
        $own = "$(& powershell.exe -NoProfile -Command "& '$check' -File '$target' -Old 'value=good' -New 'value=bad' -Runner { & '$dev' docs } *>&1; exit `$LASTEXITCODE" 2>&1)"
        $problems += & $want "a check's own dev.ps1 docs" "$LASTEXITCODE $own" "^1 .*NOT CAUGHT"
        $holder = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-Command",
            "`"& '$check' -File '$target' -Old 'value=good' -New 'value=bad' -Runner { [IO.File]::WriteAllText('$flag', 'x'); Start-Sleep -Seconds 300 }`"")
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $flag) -and -not $holder.HasExited -and $clock.Elapsed.TotalSeconds -lt 120) { Start-Sleep -Milliseconds 100 }
        if (-not (Test-Path -LiteralPath $flag)) { $problems += "the check that is to be killed never mutated its file" }
        $name = [regex]::Escape($target)
        $problems += & $want "a second check beside a running one" (& $again) "^2 another revert check \(pid $($holder.Id)\) is running in this checkout, on $name"
        $problems += & $want "a commit beside a running check" (& $commit) "^1 .*pre-commit: a revert check .*$name"
        $problems += & $want "dev.ps1 beside a running check" (& $docs) "^3 NOT RUN: a revert check \(pid $($holder.Id)\) is running .*$name"
        if ([IO.File]::ReadAllText($target) -ne "value=bad`n") { $problems += "a running check's mutation was restored by another run" }
        Stop-Process -Id $holder.Id -Force; $holder.WaitForExit()
        $problems += & $want "a commit after a killed check" (& $commit) "^1 .*pre-commit: a revert check .*$name\..* \.\\scripts\\revert-check\.ps1 -Restore"
        $problems += & $want "dev.ps1 after a killed check" (& $docs) "^3 NOT RUN: a killed revert check .*$name.* \.\\scripts\\revert-check\.ps1 -Restore"
        [IO.File]::WriteAllText($target, "value=bad`nmy work`n")
        $said = @(& powershell.exe -NoProfile -File $check -Restore 2>&1); $problems += & $want "-Restore after an edit" "$LASTEXITCODE $said" "^2 $name has changed since the mutation"
        if ([IO.File]::ReadAllText($target) -ne "value=bad`nmy work`n") { $problems += "-Restore overwrote work done after the kill" }
        $problems += & $want "a commit after a refused -Restore" (& $commit) "^1 .*pre-commit: a revert check .*$name"
        [IO.File]::WriteAllText($target, "value=bad`n")
        $said = @(& powershell.exe -NoProfile -File $check -Restore 2>&1); $problems += & $want "-Restore" "$LASTEXITCODE $said" "^0 restored a mutation .*$name"
        if ([IO.File]::ReadAllText($target) -ne "value=good`n") { $problems += "-Restore did not put the file back" }
        $said = @(& powershell.exe -NoProfile -File $check -Restore 2>&1); $problems += & $want "a second -Restore" "$LASTEXITCODE $said" "^0 nothing to restore"
        $problems += & $want "a commit after the restore" (& $commit) "^0 "
        $problems += & $want "dev.ps1 after the restore" (& $docs) "^0 .*ALL GREEN \(docs\)"
        $status = "$(& $Git -C $dir status --porcelain)"
        if ($status) { $problems += "git sees what the checks left: $status" }
    } finally {
        if ($holder -and -not $holder.HasExited) { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
        $env:RUYA_LOCK_DIR = $oldLockDir
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "revert-check killed run self-check (while a check runs, or after it was killed, the hook, dev.ps1 and a second check refuse and name the file; -Restore ends that, RUY-2049)" (-not $problems)
}

# A fixture checkout (a temp folder with a .git file, so it is a checkout of its own) holding copies of
# revert-check.ps1 and what it dot-sources in scripts\; the command-mode self-checks add their fake children. Returns its path.
function New-RevertCheckFixture([string]$Name) {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-revert-$Name-" + [guid]::NewGuid().ToString("N"))
    $scripts = Join-Path $fx "scripts"
    New-Item -ItemType Directory -Path $scripts | Out-Null
    Set-Content -LiteralPath (Join-Path $fx ".git") -Value "gitdir: elsewhere"
    foreach ($s in $RevertCheckFiles) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $s) -Destination $scripts }
    return $fx
}

# RUY-1221: the command modes (vmchecks, vmlint) run their real $repoCommands rows, not a stand-in -Runner, in a
# fixture checkout whose two child scripts are tiny fakes that print what the real ones print (an `ok` line that
# mentions FAIL, then "    FAIL ..." lines or the lint's indented findings before "    VM check lint: N finding(s)").
# So a wrong Label or Run in a row (another script, another directory) fails here, and the summary is asserted to
# name the child's finding lines (capped at 10) when CAUGHT and to say it found none when NOT CAUGHT.
function Test-RevertCheckCommandModes {
    $fx = New-RevertCheckFixture "cmd"
    $scripts = Join-Path $fx "scripts"
    # RUY-1968: the vmchecks row runs through lib-bash.ps1's Invoke-LinuxBash, says so on a "runs with" line, and the
    # fixture child refuses to run anywhere else: unless `id -un` and `uname -s` say the helper's user on Linux (Git Bash
    # says the Windows user on MINGW64_NT) it prints "FAIL ran as <user> on <kernel>", which no case accepts.
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $target = Join-Path $scripts "target.txt"
    $utf8 = New-Object Text.UTF8Encoding($false)
    # RUY-1217: the vmlint row passes the quick switch; a fixture lint run without it reports a finding, so the row that
    # forgets it turns every case wrong (the value=good case then reads CAUGHT). Like the real one it prints SKIPPED
    # when quick, and it reads vm-queue-lib.ps1, the file the vmlint row may mutate (any other file is refused).
    $libTarget = Join-Path $scripts "vm-queue-lib.ps1"
    [IO.File]::WriteAllText($libTarget, "value=good`n")
    [IO.File]::WriteAllText((Join-Path $scripts "lint-vm-checks.ps1"), @'
param([switch]$Quick)
if (-not $Quick) { Write-Host "    fixture lint ran without the quick switch"; Write-Host "    VM check lint: 1 finding(s)"; exit 1 }
Write-Host "    SKIPPED (-Quick): test-vm-checks.sh"
$t = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "vm-queue-lib.ps1"))
Write-Host "    ok   an assertion that FAILs when the thing is broken"
if ($t -match 'value=bad') { Write-Host "    fixture finding 1"; Write-Host "    fixture finding 2"; Write-Host "    VM check lint: 2 finding(s)"; exit 1 }
if ($t -match 'value=many') { 1..12 | ForEach-Object { Write-Host "    fixture finding $_" }; Write-Host "    VM check lint: 12 finding(s)"; exit 1 }
Write-Host "    VM check lint: ok (fixture)"
exit 0
'@, $utf8)
    [IO.File]::WriteAllText((Join-Path $scripts "test-vm-checks.sh"), "#!/bin/bash`n[ `"`$(id -un) `$(uname -s)`" = '$LinuxBashUser Linux' ] || { echo `"    FAIL ran as `$(id -un) on `$(uname -s)`"; exit 1; }`necho `"    ok   a check that FAILs when the thing is broken`"`nif grep -q 'value=bad' scripts/target.txt; then echo `"    FAIL fixture assertion`"; echo `"vm-check tests: 1 failed`"; exit 1; fi`necho `"vm-check tests: all passed`"`n", $utf8)
    $script = Join-Path $scripts "revert-check.ps1"
    # A `bash` first on PATH that only complains: a row that ran `bash` from PATH (the WSL launcher's place) and not
    # the helper prints this and fails (RUY-1231).
    $shim = Join-Path $fx "shim"
    New-Item -ItemType Directory -Path $shim | Out-Null
    [IO.File]::WriteAllText((Join-Path $shim "bash.cmd"), "@echo WRONG BASH: ran bash from PATH`r`n@exit /b 1`r`n")
    $oldPath = $env:PATH
    $ok = $true
    $cases = @(
        @{ Mode = "vmchecks"; Label = 'bash scripts/test-vm-checks.sh'; New = "value=bad"; Caught = $true; Want = @('^\s+FAIL fixture assertion\s*$'); Lack = @() },
        @{ Mode = "vmchecks"; Label = 'bash scripts/test-vm-checks.sh'; New = "value=good"; Caught = $false; Want = @('\(no finding lines'); Lack = @('fixture assertion') },
        @{ Mode = "vmlint"; Label = 'scripts\\lint-vm-checks\.ps1\s-Quick'; New = "value=bad"; Caught = $true; Want = @('^\s+fixture finding 1\s*$', '^\s+fixture finding 2\s*$', '^\s+SKIPPED \(-Quick\): test-vm-checks\.sh\s*$'); Lack = @('more finding lines') },
        @{ Mode = "vmlint"; Label = 'scripts\\lint-vm-checks\.ps1\s-Quick'; New = "value=many"; Caught = $true; Want = @('^\s+fixture finding 10\s*$', '\(and 2 more finding lines\)'); Lack = @('fixture finding 11') },
        @{ Mode = "vmlint"; Label = 'scripts\\lint-vm-checks\.ps1\s-Quick'; New = "value=good"; Caught = $false; Want = @('\(no finding lines', '^\s+SKIPPED \(-Quick\): test-vm-checks\.sh\s*$', 'NOT CAUGHT: .*test-vm-checks\.sh was SKIPPED'); Lack = @('fixture finding') }
    )
    foreach ($case in $cases) {
        $caseFile = if ($case.Mode -eq "vmlint") { $libTarget } else { $target }
        [IO.File]::WriteAllText($caseFile, "value=good`n")
        $env:PATH = "$shim;$oldPath"
        try { $text = (& $script -File $caseFile -Old "value=good" -New $case.New -Mode $case.Mode *>&1 | Out-String -Width 4096) }
        finally { $env:PATH = $oldPath }
        $code = $LASTEXITCODE
        $wantCode = if ($case.Caught) { 0 } else { 1 }
        $verdict = if ($case.Caught) { '(?m)^CAUGHT' } else { '(?m)^NOT CAUGHT' }
        $problems = @()
        if ($code -ne $wantCode) { $problems += "exit $code, want $wantCode" }
        if ($text -notmatch $verdict) { $problems += "no $verdict line" }
        if ($text -notmatch "(?m)^== mutated .*$([regex]::Escape((Split-Path -Leaf $caseFile))); $($case.Label) ==") { $problems += "the header does not name the row's command" }
        if ($text -match 'child aborted') { $problems += "the row's command did not run (child aborted)" }
        foreach ($w in $case.Want) { if ($text -notmatch "(?m)$w") { $problems += "missing /$w/" } }
        $wantRuns = '(?m)^\s+runs with ' + [regex]::Escape("Invoke-LinuxBash ($LinuxBashDistro as $LinuxBashUser)") + '\s*$'
        if ($case.Mode -eq "vmchecks" -and $text -notmatch $wantRuns) { $problems += "the vmchecks row does not say it runs through Invoke-LinuxBash" }
        if ($case.Mode -ne "vmchecks" -and $text -match '(?m)^\s+runs with ') { $problems += "only a row that runs bash prints a 'runs with' line" }
        foreach ($l in @($case.Lack) + 'an assertion that FAILs' + 'WRONG BASH' + 'FAIL ran as') { if ($l -and $text -match $l) { $problems += "must not print /$l/" } }
        if ([IO.File]::ReadAllText($caseFile) -ne "value=good`n") { $problems += "the file was not restored" }
        if ($problems) { $ok = $false; Write-Host "    mode=$($case.Mode) $($case.New): $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    # RUY-1217: the quick lint does not run test-vm-checks.sh, so vmlint refuses (exit 2, nothing mutated, no child run)
    # a file that only that script, or a vm-*.sh helper, would see: the user wants -Mode vmchecks. The lint's own
    # inputs (the lint, its libraries, the queue, vm-*.ps1) and every file in -Mode vmchecks are not refused.
    $refuse = Join-Path $scripts "test-vm-checks.sh"
    $refuseBefore = [IO.File]::ReadAllText($refuse)
    foreach ($rf in @("test-vm-checks.sh", "vm-sample-check.sh", "play-vm-files.sh", "target.txt")) {
        $rp = Join-Path $scripts $rf
        if (-not (Test-Path -LiteralPath $rp)) { [IO.File]::WriteAllText($rp, "value=bad`n") }
        $rBefore = [IO.File]::ReadAllText($rp)
        $text = (& $script -File $rp -Old "value=bad" -New "value=worse" -Mode vmlint *>&1 | Out-String -Width 4096)
        $code = $LASTEXITCODE
        $problems = @()
        if ($code -ne 2) { $problems += "exit $code, want 2" }
        if ($text -notmatch 'use -Mode vmchecks: .* does not run test-vm-checks\.sh') { $problems += "no 'use -Mode vmchecks' message" }
        if ($text -match '(?m)^== mutated|CAUGHT') { $problems += "the child ran or a verdict was printed" }
        if ([IO.File]::ReadAllText($rp) -ne $rBefore) { $problems += "the file was changed" }
        if ($problems) { $ok = $false; Write-Host "    vmlint refusal of ${rf}: $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    if ([IO.File]::ReadAllText($refuse) -ne $refuseBefore) { $ok = $false; Write-Host "    vmlint refusal changed test-vm-checks.sh" -ForegroundColor Yellow }
    # the same files are fine for -Mode vmchecks (it runs test-vm-checks.sh): not refused, a verdict is printed
    $text = (& $script -File $target -Old "value=good" -New "value=bad" -Mode vmchecks *>&1 | Out-String -Width 4096)
    if ($text -match 'use -Mode vmchecks' -or $text -notmatch '(?m)^CAUGHT') { $ok = $false; Write-Host "    vmchecks must not be refused: $text" -ForegroundColor Yellow }
    [IO.File]::WriteAllText($target, "value=good`n")
    # RUY-1968: a vmchecks child that could not run in Linux (Invoke-LinuxBash's one FAIL line, exit -1; here the
    # fixture's linux-bash.sh needs a command no distribution has) tested nothing: exit 2, never CAUGHT, even for a
    # mutation the child would have caught. On Linux (CI) there is no preflight, so the case applies on Windows only.
    if ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows) {
        $helper = Join-Path $scripts "linux-bash.sh"
        $helperBefore = [IO.File]::ReadAllText($helper)
        if ($helperBefore -notmatch "(?m)^needs=\(\r?$") { $ok = $false; Write-Host "    linux-bash.sh has no 'needs=(' line" -ForegroundColor Yellow }
        [IO.File]::WriteAllText($helper, ($helperBefore -replace "(?m)^needs=\((\r?)$", "needs=(`$1`n    ruya-no-such-command:ruya-no-such-package"), $utf8)
        try { $text = (& $script -File $target -Old "value=good" -New "value=bad" -Mode vmchecks *>&1 | Out-String -Width 4096); $code = $LASTEXITCODE }
        finally { [IO.File]::WriteAllText($helper, $helperBefore, $utf8) }
        $problems = @()
        if ($code -ne 2) { $problems += "exit $code, want 2" }
        if ($text -notmatch '(?m)^\s+FAIL Linux bash: \S+ lacks ruya-no-such-command \(ruya-no-such-package\)') { $problems += "no 'FAIL Linux bash: ... lacks' line" }
        if ($text -notmatch '(?m)^test-vm-checks\.sh could not run in Linux \(the FAIL or NOT RUN line above says why\): nothing was tested\s*$') { $problems += "no 'could not run in Linux' line" }
        if ($text -match '(?m)^(NOT )?CAUGHT') { $problems += "a verdict was printed for a child that did not run" }
        if ([IO.File]::ReadAllText($target) -ne "value=good`n") { $problems += "the file was not restored" }
        if ($problems) { $ok = $false; Write-Host "    vmchecks child that could not run: $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "revert-check command modes self-check (each repoCommands row runs its own child; a CAUGHT names the child's finding lines, capped at 10; a NOT CAUGHT says it found none, RUY-1221; a vmchecks child that could not run in Linux is exit 2, no verdict, RUY-1968)" $ok
}

# RUY-1849: -Mode kit runs the real `kit` branch of revert-check.ps1 against a fixture checkout whose dev.ps1 is a
# tiny fake that prints what the real `dev.ps1 kit` prints (the call it got, "    FAIL: ..." and "FAILED: ..." on a
# red runner, "FAILED: cmake build" on a build break, "no such test file" with exit 2 on an unknown name). So a row
# that calls another command, drops the -Test names, reads a log instead of the exit code, or reads a build break as
# a catch fails here. Resolve-KitRunners (the names `dev.ps1 kit` takes) is checked on its own below.
function Test-RevertCheckKitMode {
    $fx = New-RevertCheckFixture "kit"
    $scripts = Join-Path $fx "scripts"
    $target = Join-Path $scripts "target.txt"
    [IO.File]::WriteAllText((Join-Path $scripts "dev.ps1"), @'
param([Parameter(Position = 0)][string]$Command, [Parameter(ValueFromRemainingArguments = $true)][object[]]$Rest)
Write-Host "fixture dev.ps1: $Command $($Rest -join ',')"
if ($Command -ne "kit") { Write-Host "WRONG COMMAND: $Command"; exit 1 }
if ($Rest -contains "tst_zz") { Write-Host "no such test file: tst_zz. Kit runners: tst_a, tst_b"; exit 2 }
$t = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "target.txt"))
if ($t -match 'value=nobuild') { Write-Host "    FAILED: cmake build (RuyaKit alone)"; Write-Host "FAILED: cmake build (RuyaKit alone)"; exit 1 }
if ($t -match 'value=bad') { Write-Host "    FAIL!  : kit[$($Rest -join ',')]::test_value() wrong"; Write-Host "FAILED: fixture runner"; exit 1 }
Write-Host "PARTIAL PASS (kit: $($Rest -join ', '))"
exit 0
'@, (New-Object Text.UTF8Encoding($false)))
    $script = Join-Path $scripts "revert-check.ps1"
    $ok = $true
    $cases = @(
        @{ Name = "red runner"; New = "value=bad"; Test = @("tst_a", "tst_b"); Code = 0; Want = @('(?m)^CAUGHT', '(?m)^    kit\[tst_a,tst_b\]::test_value\(\)\s*$', '(?m)^== mutated .*target\.txt; building the kit and running tst_a, tst_b \(dev\.ps1 kit\) =='); Lack = @('NOT CAUGHT', 'did not build') },
        @{ Name = "all runners"; New = "value=bad"; Test = @(); Code = 0; Want = @('(?m)^CAUGHT', '(?m)^    kit\[\]::test_value\(\)\s*$', 'running all kit runners'); Lack = @('NOT CAUGHT') },
        @{ Name = "green runner"; New = "value=good"; Test = @("tst_a"); Code = 1; Want = @('(?m)^NOT CAUGHT'); Lack = @('(?m)^CAUGHT', 'did not build') },
        @{ Name = "build break"; New = "value=nobuild"; Test = @("tst_a"); Code = 2; Want = @('did not build'); Lack = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT') },
        # The default mode's shell run, as a stand-in: its build break has no verdict either.
        @{ Name = "build break, default mode"; Mode = "default"; Runner = { "FAILED: cmake build (shell)" }; New = "value=nobuild"; Test = @(); Code = 2; Want = @('did not build'); Lack = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT') },
        @{ Name = "unknown runner"; New = "value=good"; Test = @("tst_zz"); Code = 2; Want = @('is not a kit runner', 'Kit runners: tst_a, tst_b'); Lack = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT') }
    )
    foreach ($case in $cases) {
        [IO.File]::WriteAllText($target, "value=good`n")
        $splat = @{ File = $target; Old = "value=good"; New = $case.New; Mode = "kit"; Test = $case.Test }
        if ($case.Mode) { $splat.Mode = $case.Mode; $splat.Runner = $case.Runner }
        $text = (& $script @splat *>&1 | Out-String -Width 4096)
        $code = $LASTEXITCODE
        $problems = @()
        if ($code -ne $case.Code) { $problems += "exit $code, want $($case.Code)" }
        foreach ($w in $case.Want) { if ($text -notmatch $w) { $problems += "missing /$w/" } }
        foreach ($l in @($case.Lack) + 'WRONG COMMAND') { if ($text -match $l) { $problems += "must not print /$l/" } }
        if ([IO.File]::ReadAllText($target) -ne "value=good`n") { $problems += "the file was not restored" }
        if ($problems) { $ok = $false; Write-Host "    kit mode ($($case.Name)): $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "revert-check kit mode self-check (dev.ps1 kit gets the -Test names; a red runner is CAUGHT, a green one NOT CAUGHT, a build break, also in the default mode, and an unknown runner are neither: exit 2, RUY-1849, RUY-2476)" $ok
    $known = @($KitRunners.Keys)
    $names = @(Resolve-KitRunners @("tst_ruyaplatform", "tst_platform_contract.exe"))
    $okNames = ((Resolve-KitRunners @()) -join ",") -eq ($known -join ",") -and $known.Count -ge 6 -and ($names -join ",") -eq "tst_ruyaplatform,tst_platform_contract" -and
        ((Resolve-KitRunners @("tst_ruyaplatform", "tst_zz")) -join ",") -eq "tst_ruyaplatform,unknown:tst_zz"
    Record "kit runner names self-check (dev.ps1 kit: none named = all, .exe suffix, an unknown name, RUY-1849)" $okNames
}

# RUY-1891: -Mode image-data runs the real Rust branch of revert-check.ps1 for a file under image\, with the crate named by
# -Crate. A fixture checkout (image\, services\) has a fake `cargo` first on PATH that prints the call it got and fails its
# one test when the image file holds value=bad (and runs no test when -Test is "nomatch"), so a row that drops -p <crate> or
# the -Test filters, runs another command, or lets a no-test run read as green fails here. The refusals (a file outside
# image\, no -Crate, a file under image\ in the default mode) are asserted to exit 2 with the file untouched.
function Test-RevertCheckImageDataMode {
    $fx = New-RevertCheckFixture "imgdata"
    $image = Join-Path $fx "image\rootfs\usr\share\ruyaos"
    $shim = Join-Path $fx "shim"
    New-Item -ItemType Directory -Path $image, $shim, (Join-Path $fx "services") -Force | Out-Null
    $target = Join-Path $image "table.toml"
    $outside = Join-Path $fx "scripts\target.txt"
    # the shim finds the image file from its own folder (shim\..\image\...), like cargo would through include_str!
    [IO.File]::WriteAllText((Join-Path $shim "cargo.cmd"), ("@echo off`r`n" +
        "echo %* | findstr /c:nomatch >nul`r`nif not errorlevel 1 (`r`n  echo test result: ok. 0 passed; 0 failed`r`n  exit /b 0`r`n)`r`n" +
        "echo %* | findstr /c:`"-p ruya-fixture --all-features -- the_table`" >nul`r`nif errorlevel 1 exit /b 0`r`n" +
        "findstr /c:value=nobuild `"%~dp0..\image\rootfs\usr\share\ruyaos\table.toml`" >nul`r`nif not errorlevel 1 (`r`n  echo error: could not compile ruya-fixture`r`n  exit /b 101`r`n)`r`n" +
        "findstr /c:value=bad `"%~dp0..\image\rootfs\usr\share\ruyaos\table.toml`" >nul`r`nif not errorlevel 1 (`r`n  echo test the_table_is_good ... FAILED`r`n  echo test result: FAILED. 0 passed; 1 failed`r`n  exit /b 101`r`n)`r`n" +
        "echo test result: ok. 1 passed; 0 failed`r`nexit /b 0`r`n"))
    $script = Join-Path $fx "scripts\revert-check.ps1"
    $oldPath = $env:PATH
    $ok = $true
    $imageRunner = { if ((Get-Content -Raw -LiteralPath $target) -match 'value=bad') { "FAILED: fixture lint" } else { "ALL GREEN" } }.GetNewClosure()
    $cases = @(
        @{ Name = "red test"; Mode = "image-data"; Crate = "ruya-fixture"; File = $target; New = "value=bad"; Test = @("the_table"); Code = 0; Want = @('(?m)^CAUGHT', '(?m)^    the_table_is_good\s*$'); Lack = @('NOT CAUGHT') },
        @{ Name = "green test"; Mode = "image-data"; Crate = "ruya-fixture"; File = $target; New = "value=good"; Test = @("the_table"); Code = 1; Want = @('(?m)^NOT CAUGHT'); Lack = @('(?m)^CAUGHT') },
        @{ Name = "does not compile"; Mode = "image-data"; Crate = "ruya-fixture"; File = $target; New = "value=nobuild"; Test = @("the_table"); Code = 2; Want = @('did not build'); Lack = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT') },
        @{ Name = "no test matched"; Mode = "image-data"; Crate = "ruya-fixture"; File = $target; New = "value=good"; Test = @("nomatch"); Code = 2; Want = @('no test matched -Test nomatch in ruya-fixture'); Lack = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT') },
        @{ Name = "no -Crate"; Mode = "image-data"; Crate = ""; File = $target; New = "value=bad"; Test = @("the_table"); Code = 2; Want = @('needs -Crate'); Lack = @('(?m)^== mutated') },
        @{ Name = "file outside image"; Mode = "image-data"; Crate = "ruya-fixture"; File = $outside; New = "value=bad"; Test = @("the_table"); Code = 2; Want = @('takes a file under image'); Lack = @('(?m)^== mutated') },
        @{ Name = "image file, default mode"; Mode = "default"; Crate = ""; File = $target; New = "value=bad"; Test = @("the_table"); Code = 2; Want = @('use -Mode image-data'); Lack = @('(?m)^== mutated') },
        @{ Name = "image file, kit mode"; Mode = "kit"; Crate = ""; File = $target; New = "value=bad"; Test = @("tst_a"); Code = 2; Want = @('use -Mode image-data'); Lack = @('(?m)^== mutated') },
        # -Mode docs and vmchecks test image files (security-baseline.json, install-runners.sh): taken, judged by the stand-in's "FAILED:" line
        @{ Name = "image file, docs mode"; Mode = "docs"; Crate = ""; File = $target; New = "value=bad"; Test = @(); Code = 0; Runner = $imageRunner; Want = @('(?m)^CAUGHT', '(?m)^== mutated'); Lack = @('use -Mode image-data') },
        @{ Name = "image file, vmchecks mode"; Mode = "vmchecks"; Crate = ""; File = $target; New = "value=good"; Test = @(); Code = 1; Runner = $imageRunner; Want = @('(?m)^NOT CAUGHT', '(?m)^== mutated'); Lack = @('use -Mode image-data') }
    )
    foreach ($case in $cases) {
        [IO.File]::WriteAllText($target, "value=good`n")
        [IO.File]::WriteAllText($outside, "value=good`n")
        $splat = @{ File = $case.File; Old = "value=good"; New = $case.New; Mode = $case.Mode; Test = $case.Test }
        if ($case.Crate) { $splat.Crate = $case.Crate }
        if ($case.Runner) { $splat.Runner = $case.Runner }
        $env:PATH = "$shim;$oldPath"
        try { $text = (& $script @splat *>&1 | Out-String -Width 4096) }
        finally { $env:PATH = $oldPath }
        $code = $LASTEXITCODE
        $problems = @()
        if ($code -ne $case.Code) { $problems += "exit $code, want $($case.Code)" }
        foreach ($w in $case.Want) { if ($text -notmatch $w) { $problems += "missing /$w/" } }
        foreach ($l in $case.Lack) { if ($text -match $l) { $problems += "must not print /$l/" } }
        if ([IO.File]::ReadAllText($target) -ne "value=good`n" -or [IO.File]::ReadAllText($outside) -ne "value=good`n") { $problems += "a file was not restored or was changed" }
        if ($problems) { $ok = $false; Write-Host "    image-data mode ($($case.Name)): $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "revert-check image-data mode self-check (cargo test -p <-Crate> with the -Test filters; a red test is CAUGHT, a green one NOT CAUGHT, a source that does not compile and no test matched are exit 2; no -Crate, a file outside image\, an image file in the default or kit mode are refused; docs and vmchecks take one, RUY-1891)" $ok
}

# RUY-2476: -Mode sdk, without WSL or a container. (1) revert-check.ps1 on a fixture checkout with the real sdk\Makefile and
# a lib-bash.ps1 whose Invoke-LinuxBash prints the plan it was given and ends with the code named in the change: the
# programs come from the Makefile, each exit code of the Linux side has its verdict, the checkout's file is never written.
# (2) revert-check-sdk.sh's own check (`inner`) in Git's bash with a `make` that is a script: green first, then the change.
# (3) lib-podman-image.sh with a stand-in podman.
function Test-RevertCheckSdkMode {
    $utf8 = New-Object Text.UTF8Encoding($false)
    $fx = New-RevertCheckFixture "sdk"
    $scripts = Join-Path $fx "scripts"
    $sdk = Join-Path $fx "sdk"
    New-Item -ItemType Directory -Path (Join-Path $sdk "tests") | Out-Null
    Copy-Item -LiteralPath (Join-Path $Repo "sdk\Makefile") -Destination $sdk
    foreach ($name in "run-cases.py", "check-test-pads.py", "seats.txt") { Copy-Item -LiteralPath (Join-Path $Repo "sdk\tests\$name") -Destination (Join-Path $sdk "tests") }
    $target = Join-Path $sdk "value.c"
    $api = Join-Path $fx "api\saves"
    New-Item -ItemType Directory -Path (Join-Path $api "cases") | Out-Null
    $caseFile = Join-Path $api "cases\x.json"; $schema = Join-Path $api "slot.schema.json"; $readme = Join-Path $api "cases\README.md"
    $runner = Join-Path $sdk "tests\run-cases.py"
    $runnerText = [IO.File]::ReadAllText($runner)
    $outside = Join-Path $scripts "target.txt"
    [IO.File]::WriteAllText((Join-Path $scripts "lib-bash.ps1"), @'
$LinuxBashDistro = "fixture"; $LinuxBashUser = "fixture"
function ConvertTo-WslPath([string]$Path) { return $Path }
function Invoke-LinuxBash([string]$Script, [hashtable]$Environment, [string]$User) {
    $dir = $Environment.RUYA_SDK_PLAN
    "fixture: $(Split-Path -Leaf $Script) as $User"
    "planfolder=$dir"
    Get-Content -LiteralPath (Join-Path $dir "plan") | ForEach-Object { "plan| $_" }
    $code = [int]([regex]::Match([IO.File]::ReadAllText((Join-Path $dir "mutated")), 'code=(-?\d+)').Groups[1].Value)
    if ($code -eq 10) { "RUYA-SDK failed: test-saves (exit 1)" }
    $global:LASTEXITCODE = $code
}
'@, $utf8)
    $script = Join-Path $scripts "revert-check.ps1"
    $ok = $true
    $none = @('(?m)^CAUGHT', '(?m)^NOT CAUGHT')
    $cases = @(
        @{ Name = "a red test"; Change = "code=10"; Test = @("test-saves"); Code = 0; Lack = @('NOT CAUGHT')
           Want = @('(?m)^CAUGHT: 1 failing', '(?m)^    test-saves \(exit 1\)\s*$', 'revert-check-sdk\.sh as root', 'plan\| dir sdk', 'plan\| copy sdk\b', 'plan\| copy api/saves', 'plan\| file sdk/value\.c', '(?m)plan\| build build/test-saves\s*$', '(?m)plan\| run test-saves build/test-saves\s*$') },
        @{ Name = "green"; Change = "code=0"; Test = @("test-roms"); Code = 1; Want = @('(?m)^NOT CAUGHT: test-roms '); Lack = @('(?m)^CAUGHT') },
        @{ Name = "a Python program"; Change = "code=0"; Test = @("run-cases.py"); Code = 1; Want = @('(?m)plan\| build build/case-tool build/example\s*$', 'plan\| run run-cases cd build && python3 \.\./tests/run-cases\.py \.\./\.\./api/saves'); Lack = @('plan\| run test-') },
        @{ Name = "none named"; Change = "code=0"; Test = @(); Code = 1; Want = @('plan\| run test-saves ', 'plan\| run run-cases ', 'plan\| run test-rom-set ', 'plan\| run test-roms-path ', 'plan\| run test-roms '); Lack = @('plan\| run example', 'check-library') },
        @{ Name = "unchanged red"; Change = "code=11"; Test = @("test-saves"); Code = 2; Want = @('unchanged code did not build or pass'); Lack = $none },
        @{ Name = "does not compile"; Change = "code=12"; Test = @("test-saves"); Code = 2; Want = @('did not build'); Lack = $none },
        @{ Name = "not run"; Change = "code=13"; Test = @("test-saves"); Code = 2; Want = @('a test did not run'); Lack = $none },
        @{ Name = "no Linux"; Change = "code=-1"; Test = @("test-saves"); Code = 2; Want = @('could not run in Linux'); Lack = $none },
        @{ Name = "podman's own code"; Change = "code=125"; Test = @("test-saves"); Code = 2; Want = @('ended with exit 125'); Lack = $none },
        @{ Name = "reaches no test"; Change = "code=15"; Test = @("test-saves"); Code = 2; Want = @('reaches none of test-saves'); Lack = $none + 'plan\| reads' },
        # What Windows finds in any case is named to Linux as the disk has it.
        @{ Name = "another case"; Change = "code=0"; File = (Join-Path $fx "SDK\VALUE.C"); Test = @("test-saves"); Code = 1; Want = @('(?-i)plan\| file sdk/value\.c'); Lack = @() },
        @{ Name = "a case file run-cases reads"; Change = "code=0"; File = $caseFile; Test = @("run-cases"); Code = 1; Want = @('(?m)plan\| reads\s*$', 'plan\| file api/saves/cases/x\.json'); Lack = @() },
        @{ Name = "the schema run-cases reads"; Change = "code=0"; File = $schema; Test = @(); Code = 1; Want = @('(?m)plan\| reads\s*$'); Lack = @() },
        @{ Name = "run-cases.py itself"; Change = "code=0"; File = $runner; Old = "def main():"; Test = @("run-cases"); Code = 2; Want = @('(?m)plan\| reads\s*$'); Lack = @() },
        @{ Name = "the words test-input reads"; Change = "code=0"; File = (Join-Path $sdk "tests\seats.txt"); Old = "1 phys ruya-input/pad1"; Test = @("test-input", "check-test-pads"); Code = 2; Want = @('(?m)plan\| reads\s*$', 'plan\| run test-input build/test-input tests/seats\.txt', 'plan\| run check-test-pads cd build && python3 \.\./tests/check-test-pads\.py'); Lack = @() },
        @{ Name = "a case file test-saves does not read"; Change = "code=15"; File = $caseFile; Test = @("test-saves"); Code = 2; Want = @('reaches none of'); Lack = @('plan\| reads') },
        @{ Name = "a file of the cases no test reads"; Change = "code=15"; File = $readme; Test = @("run-cases"); Code = 2; Want = @('reaches none of'); Lack = @('plan\| reads') },
        @{ Name = "a case file in the default mode"; Change = "code=10"; File = $caseFile; Mode = "default"; Test = @(); Code = 2; Want = @('use -Mode sdk'); Lack = $none + '== mutated' },
        @{ Name = "a case file in the kit mode"; Change = "code=10"; File = $caseFile; Mode = "kit"; Test = @(); Code = 2; Want = @('use -Mode sdk'); Lack = $none + '== mutated' },
        @{ Name = "a typo"; Change = "code=10"; Test = @("test-save"); Code = 2; Want = @('no such test program: test-save\. .*test-saves, run-cases'); Lack = $none + 'mutated a copy' },
        @{ Name = "a file outside sdk"; Change = "code=10"; File = $outside; Test = @(); Code = 2; Want = @('takes a file under sdk'); Lack = $none + 'mutated a copy' },
        @{ Name = "an sdk file in the default mode"; Change = "code=10"; Mode = "default"; Test = @(); Code = 2; Want = @('use -Mode sdk'); Lack = $none + '== mutated' }
    )
    foreach ($case in $cases) {
        foreach ($f in $target, $outside, $caseFile, $schema, $readme) { [IO.File]::WriteAllText($f, "code=1`n") }
        $old = if ($case.Old) { $case.Old } else { "code=1" }
        $file = if ($case.File) { $case.File } else { $target }
        $mode = if ($case.Mode) { $case.Mode } else { "sdk" }
        # A case with its own -Old keeps that text and names the stand-in's exit code after it.
        $new = if ($case.Old) { "$($case.Old)  # code=14" } else { $case.Change }
        $text = (& $script -File $file -Old $old -New $new -Mode $mode -Test $case.Test *>&1 | Out-String -Width 4096)
        $code = $LASTEXITCODE
        $problems = @()
        if ($code -ne $case.Code) { $problems += "exit $code, want $($case.Code)" }
        foreach ($w in $case.Want) { if ($text -notmatch $w) { $problems += "missing /$w/" } }
        foreach ($l in $case.Lack) { if ($text -match $l) { $problems += "must not print /$l/" } }
        if (@($target, $outside, $caseFile, $schema, $readme | Where-Object { [IO.File]::ReadAllText($_) -ne "code=1`n" }).Count -gt 0 -or [IO.File]::ReadAllText($runner) -ne $runnerText) { $problems += "a file of the checkout was written" }
        if (Test-Path -LiteralPath (Join-Path $fx "output\revert-check-pending.json")) { $problems += "a record was left" }
        if ($text -match '(?m)planfolder=(.+?)\s*$' -and (Test-Path -LiteralPath $Matches[1])) { $problems += "the plan folder was left" }
        if ($problems) { $ok = $false; Write-Host "    sdk mode ($($case.Name)): $($problems -join '; '), output:`n$text" -ForegroundColor Yellow }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "revert-check sdk mode self-check (the programs come from sdk\Makefile; CAUGHT, NOT CAUGHT and each no-verdict code of the Linux side; the checkout's file is never written, no record; a typo, another folder and another mode are refused, RUY-2476)" $ok

    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $bash = Find-Bash
    if (-not $bash) { Record "revert-check sdk container script self-check: no Git bash found" $false; return }
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-revert-sdksh-" + [guid]::NewGuid().ToString("N"))
    $src = Join-Path $fx "src"; $plan = Join-Path $fx "plan"; $shim = Join-Path $fx "shim"; $empty = Join-Path $fx "empty"
    New-Item -ItemType Directory -Path (Join-Path $src "sdk"), $plan, $shim, $empty -Force | Out-Null
    # `make -C <dir> <target>...` keeps a target that is there, as make does. value.txt is "<word> [<comment>]": "nobuild"
    # does not compile; the built program fails on "bad", cannot be started on "gone" and is killed on "killed". The
    # comment is in the program only as a "#debug" line, which the stand-in objcopy takes out.
    [IO.File]::WriteAllText((Join-Path $shim "make"), "#!/bin/sh`ncd `"`$2`" || exit 2`nshift 2`nread -r v note < value.txt`n[ `"`$v`" = nobuild ] && { echo 'value.txt: error: nobuild'; exit 2; }`nmkdir -p build`nfor t; do`n    [ -e `"`$t`" ] && continue`n    printf '#!/bin/sh\n#debug %s\ncase %s in bad) exit 1 ;; gone) exit 127 ;; killed) exit 137 ;; esac\n' `"`$note`" `"`$v`" > `"`$t`"`n    chmod +x `"`$t`"`ndone`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $shim "objcopy"), "#!/bin/sh`ngrep -v '^#debug' `"`$3`" > `"`$4`"`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $shim "python3"), "#!/bin/sh`n! grep -q syntaxerror `"`$3`"`n", $utf8)
    # A build folder of the checkout's own, older than every change.
    New-Item -ItemType Directory -Path (Join-Path $src "sdk\build") | Out-Null
    $stale = Join-Path $src "sdk\build\test-x"
    [IO.File]::WriteAllText($stale, "#!/bin/sh`nexit 0`n", $utf8)
    $shell = @((Join-Path $PSScriptRoot "revert-check-sdk.sh"), "inner", $src, $plan | ForEach-Object { if ($_ -eq "inner") { $_ } else { "`"$($_ -replace '\\', '/')`"" } })
    $ok = $true
    $oldPath = $env:PATH
    foreach ($case in @(
            @{ Was = "good"; Change = "bad"; Code = 10; Want = 'RUYA-SDK failed: test-x \(exit 1\)' },
            @{ Was = "good"; Change = "other"; Code = 0; Want = 'unchanged: built and green' },
            @{ Was = "good"; Change = "good a comment"; Code = 15; Want = 'unchanged: built and green' },
            @{ Was = "good"; Change = "good a comment"; Code = 0; Reads = $true; Want = 'changed: built and run' },
            @{ Was = "good"; Change = "nobuild"; Code = 12; Want = 'error: nobuild' },
            @{ Was = "good"; Change = "gone"; Code = 13; Want = 'test-x \(exit 127: not started\)' },
            @{ Was = "good"; Change = "killed"; Code = 13; Want = 'test-x \(exit 137: killed\)' },
            @{ Was = "bad"; Change = "good"; Code = 11; Want = 'unchanged: test-x \(exit 1\)' },
            @{ Was = "nobuild"; Change = "good"; Code = 11; Want = 'error: nobuild' },
            @{ Was = "good"; Change = "syntaxerror"; File = "x.py"; Code = 12; Want = 'sdk/x\.py does not parse' },
            @{ Was = "good"; Change = "syntaxerror"; File = "x.json"; Code = 12; Want = 'sdk/x\.json does not parse' },
            @{ Was = "good"; Change = "fine"; File = "x.py"; Code = 15; Want = 'unchanged: built and green' },
            @{ Was = "good"; Change = "bad"; File = "absent.txt"; Code = 14; Want = 'there is no sdk/absent\.txt in the copy' })) {
        $name = if ($case.File) { $case.File } else { "value.txt" }
        [IO.File]::WriteAllText((Join-Path $src "sdk\value.txt"), "$($case.Was)`n")
        foreach ($f in "x.py", "x.json") { [IO.File]::WriteAllText((Join-Path $src "sdk\$f"), "fine`n") }
        [IO.File]::WriteAllText((Join-Path $plan "plan"), "dir sdk`ncopy sdk`nfile sdk/$name`n$(if ($case.Reads) { "reads`n" })build build/test-x`nrun test-x build/test-x`n", $utf8)
        [IO.File]::WriteAllText((Join-Path $plan "mutated"), "$($case.Change)`n")
        $env:PATH = "$shim;$oldPath"
        try { $run = Invoke-NativeCaptured $bash $shell "revert-sdk-sh" -LimitMin 3 }
        finally { $env:PATH = $oldPath }
        $problems = @()
        if ($run.LimitHit -or $run.ExitCode -ne $case.Code) { $problems += "exit $($run.ExitCode), want $($case.Code)" }
        if ($run.Text -notmatch $case.Want) { $problems += "missing /$($case.Want)/" }
        if ($case.Code -ne 10 -and $run.Text -match 'RUYA-SDK failed') { $problems += "names a failed test" }
        if ([IO.File]::ReadAllText((Join-Path $src "sdk\value.txt")) -ne "$($case.Was)`n" -or @(Get-ChildItem -LiteralPath (Join-Path $src "sdk\build")).Count -ne 1 -or
            [IO.File]::ReadAllText($stale) -ne "#!/bin/sh`nexit 0`n") { $problems += "the source folder was written" }
        if ($problems) { $ok = $false; Write-Host "    revert-check-sdk.sh ($name, $($case.Was) -> $($case.Change)): $($problems -join '; '), output:`n$($run.Text)" -ForegroundColor Yellow }
    }
    Record "revert-check sdk container script self-check (works on a copy and builds anew; the unchanged code green first; a red test 10, green 0, no compile or no parse 12, a test not started or killed 13, unchanged red or unbuildable 11, no such file 14, a change in no program and read by no test 15, RUY-2476)" $ok

    # A podman that logs its calls: `image exists` answers as the file says.
    $log = Join-Path $fx "podman.log"; $there = Join-Path $fx "there"
    [IO.File]::WriteAllText((Join-Path $shim "podman"), "#!/bin/sh`necho `"`$*`" >> '$($log -replace '\\', '/')'`ncase `"`$1 `$2`" in`n'image exists') test -f '$($there -replace '\\', '/')' ;;`n'images --format') echo localhost/fixture:old; echo localhost/fixture-other:old ;;`nesac`n", $utf8)
    $call = "`". '$((Join-Path $PSScriptRoot "lib-podman-image.sh") -replace '\\', '/')'; podman_image fixture 'FROM x' '$($empty -replace '\\', '/')' '$((Join-Path $fx 'build.log') -replace '\\', '/')' `$0; echo `$image`""
    $ok = $true
    foreach ($case in @(
            @{ Name = "not there"; There = $false; Cold = "no"; Want = 'built'; Calls = @('(?m)^rmi -f localhost/fixture:old\s*$', '(?m)^build -t fixture:[0-9a-f]{12} '); Lack = @('fixture-other') },
            @{ Name = "there"; There = $true; Cold = "no"; Want = 'cached'; Calls = @('(?m)^image exists fixture:'); Lack = @('(?m)^build', '(?m)^rmi') },
            @{ Name = "--cold"; There = $true; Cold = "--cold"; Want = 'cached'; Calls = @('(?m)^rmi -f fixture:[0-9a-f]{12}'); Lack = @() })) {
        Remove-Item -LiteralPath $log, $there -ErrorAction SilentlyContinue
        if ($case.There) { [IO.File]::WriteAllText($there, "") }
        $env:PATH = "$shim;$oldPath"
        try { $run = Invoke-NativeCaptured $bash @("-c", $call, $case.Cold) "revert-sdk-podman" -LimitMin 3 }
        finally { $env:PATH = $oldPath }
        $calls = if (Test-Path -LiteralPath $log) { [IO.File]::ReadAllText($log) } else { "" }
        $problems = @()
        if ($run.Text -notmatch "(?m)^$($case.Want)\s*$") { $problems += "says not $($case.Want)" }
        foreach ($w in $case.Calls) { if ($calls -notmatch $w) { $problems += "missing call /$w/" } }
        foreach ($l in $case.Lack) { if ($calls -match $l) { $problems += "must not call /$l/" } }
        if ($problems) { $ok = $false; Write-Host "    podman_image ($($case.Name)): $($problems -join '; '), output:`n$($run.Text)`ncalls:`n$calls" -ForegroundColor Yellow }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "podman image self-check (built once per Containerfile text, older tags of that name dropped, --cold rebuilds, RUY-2476)" $ok
}

# RUY-1891: scripts\refresh-libretro-catalogue.ps1 against a fake `gh` first on PATH (no network): it logs the calls it gets
# and lists unsorted names (a non-dat file, the organisation's own repository and a -thumbnail-sources one among them). The
# output must be exactly the sorted, LF, BOM-less text, the same for a second run, every call must page (--paginate), and a
# failing or empty listing must leave the old file untouched with exit 1.
function Test-LostTests {
    & (Join-Path $PSScriptRoot "lost-tests.ps1") -SelfTest
    Record "lost-tests self-test (QML, C++ private slots and Rust tests of the shell, kit, apps and services; a moved test is not lost, one new test for one, RUY-2337)" ($LASTEXITCODE -eq 0)
}

function Test-RefreshLibretroCatalogue {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-catalogue-" + [guid]::NewGuid().ToString("N"))
    $shim = Join-Path $fx "shim"
    New-Item -ItemType Directory -Path $shim | Out-Null
    $log = Join-Path $shim "gh-calls.txt"
    $ghLines = @("@echo off", "echo %* >> `"%~dp0gh-calls.txt`"", "if exist `"%~dp0fail.flag`" exit /b 1")
    $ghLines += "echo %* | findstr /c:metadat/no-intro >nul"
    $ghLines += "if not errorlevel 1 (`r`n  echo Nintendo - NES.dat`r`n  echo Atari - 2600.dat`r`n  echo Atari - 2600 ^(Extra^).dat`r`n  echo README.md`r`n  exit /b 0`r`n)"
    $ghLines += "echo %* | findstr /c:metadat/redump >nul"
    $ghLines += "if not errorlevel 1 (`r`n  if exist `"%~dp0empty.flag`" exit /b 0`r`n  echo Sony - PlayStation.dat`r`n  echo Sony - PlayStation.dat`r`n  exit /b 0`r`n)"
    $ghLines += "echo %* | findstr /c:libretro-thumbnails >nul"
    $ghLines += "if not errorlevel 1 (`r`n  echo Sony_-_PlayStation`r`n  echo mame2003-thumbnail-sources`r`n  echo libretro-thumbnails`r`n  echo Atari_-_2600`r`n  exit /b 0`r`n)"
    $ghLines += "exit /b 3"
    [IO.File]::WriteAllText((Join-Path $shim "gh.cmd"), ($ghLines -join "`r`n") + "`r`n")
    $out = Join-Path $fx "catalogue.txt"
    $script = Join-Path $PSScriptRoot "refresh-libretro-catalogue.ps1"
    $oldPath = $env:PATH
    $ok = $true
    function Invoke-Refresh {
        $env:PATH = "$shim;$oldPath"
        try { $text = (& $script -Out $out *>&1 | Out-String -Width 4096) } finally { $env:PATH = $oldPath }
        return @{ Text = $text; Code = $LASTEXITCODE }
    }
    $run = Invoke-Refresh
    $bytes = if (Test-Path -LiteralPath $out) { [IO.File]::ReadAllBytes($out) } else { @() }
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    $body = @($text -split "`n" | Where-Object { $_ -and -not $_.StartsWith("#") })
    $want = @("no-intro/Atari - 2600", "no-intro/Atari - 2600 (Extra)", "no-intro/Nintendo - NES", "redump/Sony - PlayStation", "thumbnails/Atari - 2600", "thumbnails/Sony - PlayStation")
    $problems = @()
    if ($run.Code -ne 0) { $problems += "exit $($run.Code): $($run.Text)" }
    if (($body -join "|") -ne ($want -join "|")) { $problems += "entries '$($body -join '|')'" }
    if ($text.Contains("`r")) { $problems += "a CR in the file" }
    if ($bytes.Count -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $problems += "a BOM" }
    if ($text -notmatch '(?s)\A#.*\n$') { $problems += "the file does not start with the comment header and end with one LF" }
    $calls = @(Get-Content -LiteralPath $log)
    if ($calls.Count -ne 3) { $problems += "$($calls.Count) gh calls, want 3" }
    foreach ($c in $calls) { if ($c -notmatch '--paginate') { $problems += "a gh call does not page: $c" } }
    if (($calls -join "`n") -match '(?i)authorization|token') { $problems += "a gh call names a token" }
    $first = $bytes
    $run = Invoke-Refresh
    if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($out)) -ne [Convert]::ToBase64String([byte[]]$first)) { $problems += "a second run wrote other bytes" }
    # a failing call and an empty set leave the file as it was
    foreach ($flag in @("fail.flag", "empty.flag")) {
        [IO.File]::WriteAllText((Join-Path $shim $flag), "x")
        $run = Invoke-Refresh
        Remove-Item -LiteralPath (Join-Path $shim $flag)
        if ($run.Code -ne 1) { $problems += "$flag : exit $($run.Code), want 1" }
        if ($run.Text -notmatch 'is unchanged') { $problems += "$flag : no 'is unchanged' line" }
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($out)) -ne [Convert]::ToBase64String([byte[]]$first)) { $problems += "$flag : the file changed" }
    }
    if ($problems) { $ok = $false; Write-Host "    catalogue refresh: $($problems -join '; ')" -ForegroundColor Yellow }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "libretro catalogue refresh self-check (fake gh: every call pages; sorted, deduplicated, LF, no BOM, the same bytes twice; non-dat and non-art repositories left out; a failing or empty listing leaves the file as it was, RUY-1891)" $ok
}

# RUY-1231: the one Find-Bash (lib-bash.ps1) never returns the WSL launcher in System32 (a host script that ran in
# WSL would break "builders run nothing in WSL"). Fake PATHs and a fake %ProgramFiles% (no Git in it): a PATH that
# lists only System32\bash.exe finds nothing; one that lists it first and another bash second finds the second; and
# with the real %ProgramFiles% a System32 bash first on PATH is still not what comes back.
function Test-FindBash {
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-findbash-" + [guid]::NewGuid().ToString("N"))
    $sys32 = Join-Path $fx "Windows\System32"
    $good = Join-Path $fx "tools\bin"
    $noGit = Join-Path $fx "ProgramFiles"
    New-Item -ItemType Directory -Force -Path $sys32, $good, $noGit | Out-Null
    foreach ($d in $sys32, $good) { [IO.File]::WriteAllBytes((Join-Path $d "bash.exe"), [byte[]]@()) }
    $oldPath = $env:PATH; $oldPf = $env:ProgramFiles
    $problems = @()
    try {
        $env:ProgramFiles = $noGit
        $env:PATH = $sys32
        $a = Find-Bash
        if ($a) { $problems += "only System32\bash.exe on PATH: got '$a', want nothing" }
        $env:PATH = "$sys32;$good"
        $b = Find-Bash
        if ($b -ne (Join-Path $good "bash.exe")) { $problems += "System32 first, another bash second: got '$b', want $(Join-Path $good 'bash.exe')" }
        $env:ProgramFiles = $oldPf
        $env:PATH = "$sys32;$oldPath"
        $c = Find-Bash
        if ($c -match 'System32') { $problems += "the real %ProgramFiles% with System32 first on PATH: got '$c'" }
    } finally {
        $env:PATH = $oldPath; $env:ProgramFiles = $oldPf
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "Find-Bash self-check (never the WSL launcher in System32, whatever the PATH order, RUY-1231)" (-not $problems)
}

# RUY-1968: lib-bash.ps1's Invoke-LinuxBash, the one way test-vm-checks.sh runs. A good run is in Linux, as the helper's
# user, in the caller's directory, with the -Environment values (one with a space) and the script's own exit code. Each
# way it cannot run is exactly one "FAIL Linux bash:" line naming the fix and exit -1, and nothing runs: no such
# distribution, no such user, a package missing (a copy of linux-bash.sh that needs one more command), WSL compacting (a
# second process holds a compaction lock of the check's own). free-space.ps1 refuses while a full test holds the lock (a
# lock of the check's own, held here; the distribution it is given does not exist, so a refusal that failed could not
# reach the shutdown either). While an image build runs, a call runs at once and
# says so (RUY-2092). On Linux (CI) the function is plain bash; only the good run applies.
function Test-LinuxBash {
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-linuxbash-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $enc = New-Object System.Text.UTF8Encoding($false)
    $probe = Join-Path $fx "probe.sh"
    [IO.File]::WriteAllText($probe, "#!/bin/bash`necho `"probe `$(id -un) `$(uname -s) [`$PROBE_A] [`$PROBE_B] `$(basename `"`$PWD`")`"`nexit 7`n", $enc)
    $problems = @()
    $holder = $null
    $fixLock = $null
    try {
        Push-Location $fx
        try { $out = @(Invoke-LinuxBash $probe @{ PROBE_A = "one"; PROBE_B = "two words" }); $code = $LASTEXITCODE } finally { Pop-Location }
        $want = "probe $LinuxBashUser Linux [one] [two words] $(Split-Path -Leaf $fx)"
        if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) { $want = $want -replace "^probe $LinuxBashUser ", "probe $(& id -un) " }
        if ($code -ne 7 -or $out -notcontains $want) { $problems += "a good run: exit $code (want 7), output '$($out -join ' | ')' (want '$want')" }
        if ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows) {
            $one = {
                param([string]$Name, [string]$Pattern, [hashtable]$Splat)
                $o = @(Invoke-LinuxBash $probe @Splat); $c = $LASTEXITCODE
                if ($c -ne -1 -or $o.Count -ne 1 -or $o[0] -notmatch "^    FAIL Linux bash: $Pattern") { return "${Name}: exit $c (want -1), output '$($o -join ' | ')' (want one line /$Pattern/)" }
            }
            $setup = [regex]::Escape("run once: wsl -d $LinuxBashDistro -u root bash ") + '\S+/scripts/linux-bash\.sh setup ' + [regex]::Escape($LinuxBashUser) + '$'
            $problems += & $one "no such distribution" ("there is no WSL distribution RuyaOS-no-such-distro: install it \(docs/dev-setup\.md, step 2\), then " + $setup) @{ Distro = "RuyaOS-no-such-distro" }
            $problems += & $one "no such user" ("$LinuxBashDistro has no user ruya-no-such-user: " + $setup) @{ User = "ruya-no-such-user" }
            $helper = Join-Path $fx "scripts\linux-bash.sh"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $helper) | Out-Null
            $real = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "linux-bash.sh")) -replace "`r`n", "`n"
            if ($real -notmatch "(?m)^needs=\($") { $problems += "linux-bash.sh has no 'needs=(' line" }
            [IO.File]::WriteAllText($helper, ($real -replace "(?m)^needs=\($", "needs=(`n    ruya-no-such-command:ruya-no-such-package"), $enc)
            $problems += & $one "a missing package" ("$LinuxBashDistro lacks ruya-no-such-command \(ruya-no-such-package\): " + $setup) @{ Helper = $helper }
            # Compacting: a second process holds the lock (a mutex is re-entrant for its owner, so this one cannot).
            $lockName = "Local\RuyaOS-compactcheck-$([guid]::NewGuid().ToString('N'))"
            $flag = Join-Path $fx "held"
            $holder = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-Command",
                "`$m = New-Object System.Threading.Mutex(`$false, '$lockName'); `$null = `$m.WaitOne(); [IO.File]::WriteAllText('$flag', 'held'); Start-Sleep -Seconds 120")
            $clock = [Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path -LiteralPath $flag) -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 200 }
            if (-not (Test-Path -LiteralPath $flag)) { $problems += "the compaction lock holder never took its lock" }
            else { $problems += & $one "WSL compacting" "free-space\.ps1 is compacting WSL's disk; run again when it has ended$" @{ CompactLock = $lockName } }
            # RUY-1998: the state line is the same twice, another one after one package changed its version, and
            # an exception when rpm, the distribution, the user or the compaction makes it unreadable (then vmlint runs).
            $changed = Join-Path $fx "changed\scripts\linux-bash.sh"; $broken = Join-Path $fx "broken\scripts\linux-bash.sh"
            foreach ($copy in @($changed, "rpm -qa | sed '1s/`$/.upgraded/'"), @($broken, "false")) {
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $copy[0]) | Out-Null
                [IO.File]::WriteAllText($copy[0], $real.Replace('$(rpm -qa)', "`$($($copy[1]))"), $enc)
            }
            $line = Get-LinuxBashState
            if ($line -cne (Get-LinuxBashState) -or $line -notmatch "user $LinuxBashUser, ") { $problems += "the state of Linux is not the same twice, or names another user: $line" }
            if ($line -ceq (Get-LinuxBashState -Helper $changed)) { $problems += "an upgraded package does not change the state of Linux" }
            foreach ($splat in @{ Helper = $broken }, @{ Distro = "RuyaOS-no-such-distro" }, @{ User = "ruya-no-such-user" }, @{ CompactLock = $lockName }) {
                $said = try { Get-LinuxBashState @splat } catch { "" }
                if ($said) { $problems += "the state of Linux with $($splat.Keys) $($splat.Values): $said (want an exception)" }
            }
            # RUY-2092: an image build holds nothing a call needs. With a copy of linux-bash.sh that always sees a build, the
            # call runs at once, its output is only the script's, and the console says once what runs beside it.
            $building = Join-Path $fx "building\scripts\linux-bash.sh"
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $building) | Out-Null
            if ($real -notmatch "(?m)^builds\(\) \{ .*\}$") { $problems += "linux-bash.sh has no 'builds() { ... }' line" }
            [IO.File]::WriteAllText($building, ($real -replace "(?m)^builds\(\) \{ .*\}$", "builds() { echo 'fake build 4242'; }"), $enc)
            Push-Location $fx
            try { $said = @(& { $script:besideBuild = @(Invoke-LinuxBash $probe @{ PROBE_A = "one"; PROBE_B = "two words" } -Helper $building) } 6>&1 | ForEach-Object { "$_" }); $c = $LASTEXITCODE } finally { Pop-Location }
            if ($c -ne 7 -or ($script:besideBuild -join "|") -cne $want -or ($said -join "|") -cne "    an image or disk build runs in WSL; this run goes on beside it, slower: fake build 4242") {
                $problems += "a call while an image build runs: exit $c (want 7), output '$($script:besideBuild -join ' | ')' (want only '$want'), said '$($said -join ' | ')'"
            }
            # free-space.ps1 during a full test: this process holds a full-test lock of its own; the child must refuse.
            $fixLockName = "Local\RuyaOS-fulltestcheck-$([guid]::NewGuid().ToString('N'))"
            $fixLock = New-Object System.Threading.Mutex($false, $fixLockName)
            $null = $fixLock.WaitOne(0)
            $oldDir = $env:RUYA_LOCK_DIR; $env:RUYA_LOCK_DIR = $fx
            try { $fs = (& powershell.exe -NoProfile -File (Join-Path $PSScriptRoot "free-space.ps1") -Distro "RuyaOS-no-such-distro" -KeepWork -FullTestLock $fixLockName *>&1 | Out-String); $fsCode = $LASTEXITCODE }
            finally { $env:RUYA_LOCK_DIR = $oldDir }
            if ($fsCode -ne 1 -or $fs -notmatch 'gave up waiting for the full-test lock' -or $fs -match 'Before:|WSL cleanup|deleted') { $problems += "free-space.ps1 while a full test holds the lock: exit $fsCode (want 1), output: $fs" }
        }
    } finally {
        if ($holder -and -not $holder.HasExited) { Stop-Process -Id $holder.Id -Force -ErrorAction SilentlyContinue }
        if ($fixLock) { try { $fixLock.ReleaseMutex() } catch { }; $fixLock.Dispose() }
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    $problems = @($problems | Where-Object { $_ })
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "Linux bash self-check (Invoke-LinuxBash: a good run in WSL as $LinuxBashUser with its environment, directory and exit code; no distribution, no user, a missing package and WSL compacting are one FAIL line naming the fix; an image build is run beside, never waited for; free-space.ps1 refuses during a full test, RUY-1968, RUY-2092)" (-not $problems)
}

# RUY-2337: a WSL that does not answer (wsl.exe's own message, here from a stand-in for it: no WSL is asked) is one
# "NOT RUN Linux bash:" line and no FAIL, in the preflight and in the run; lint-vm-checks.ps1 then ends 3, dev.ps1 ends
# NOT RUN (exit 3, no ALL GREEN) unless another check is red, and revert-check.ps1 takes that for no verdict. Every other
# launcher error stays a FAIL.
function Test-LinuxNoAnswer {
    if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) { return }
    $oldCompact = $env:RUYA_WSL_COMPACT_MUTEX
    $env:RUYA_WSL_COMPACT_MUTEX = "Local\RuyaOS-noanswer-$([guid]::NewGuid().ToString('N'))"
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $problems = @()
    $timeout = "Foutcode: Wsl/Service/WSAETIMEDOUT"
    # What the stand-in says and how it exits: before the run (`check`) and in the run.
    $fake = @{}
    function wsl.exe {
        $at = if ($args -contains "check") { "Check" } else { "Run" }
        $fake["${at}Says"]
        $global:LASTEXITCODE = $fake["${at}Code"]
    }
    $notRun = "    NOT RUN Linux bash: WSL did not answer (WSAETIMEDOUT); run again when the machine is quieter"
    $cases = @(
        @{ Name = "no answer before the run"; Check = @($timeout, -1); Run = @("", 0); Code = -1; Want = $notRun; Flag = "WSAETIMEDOUT" },
        @{ Name = "no answer in the run"; Check = @("", 0); Run = @($timeout, -1); Code = -1; Want = "$timeout|$notRun"; Flag = "WSAETIMEDOUT" },
        @{ Name = "no answer after two red lines"; Check = @("", 0); Run = @(@("    FAIL first case", "    FAIL second", $timeout), -1); Code = -1; Want = "    FAIL first case|    FAIL second|$timeout|$notRun; before that it printed 2 FAIL line(s), the first: FAIL first case"; Flag = "WSAETIMEDOUT" },
        @{ Name = "another launcher error"; Check = @("", 0); Run = @("gone", -1); Code = -1; Want = "gone|    FAIL Linux bash: wsl.exe ended with its launcher's error (-1) during the run (WSL shut down?); run again"; Flag = "" },
        @{ Name = "a red script"; Check = @("", 0); Run = @("    FAIL WSAETIMEDOUT in a fixture", 7); Code = 7; Want = "    FAIL WSAETIMEDOUT in a fixture"; Flag = "" }
    )
    foreach ($c in $cases) {
        $fake.CheckSays, $fake.CheckCode = $c.Check; $fake.RunSays, $fake.RunCode = $c.Run
        $global:LinuxNoAnswer = $null
        $out = @(Invoke-LinuxBash (Join-Path $PSScriptRoot "test-vm-checks.sh") | Where-Object { $_ }); $code = $LASTEXITCODE
        if ($code -ne $c.Code -or ($out -join "|") -cne $c.Want -or "$global:LinuxNoAnswer" -cne $c.Flag) { $problems += "$($c.Name): exit $code, flag '$global:LinuxNoAnswer', output '$($out -join '|')'" }
    }
    $fake.CheckSays, $fake.CheckCode = $timeout, -1
    $lint = (& (Join-Path $PSScriptRoot "lint-vm-checks.ps1") *>&1 | Out-String -Width 4096); $code = $LASTEXITCODE
    if ($code -ne 3 -or $lint -notmatch 'VM check lint: NOT RUN' -or $lint -match 'finding\(s\)') { $problems += "lint-vm-checks.ps1 with no answer: exit $code (want 3): $lint" }
    $selfTest = (& (Join-Path $PSScriptRoot "lint-vm-checks.ps1") -SelfTest *>&1 | Out-String -Width 4096); $code = $LASTEXITCODE
    if ($code -ne 0) { $problems += "lint-vm-checks.ps1 -SelfTest: exit ${code}: $selfTest" }
    $global:LinuxNoAnswer = $null
    $env:RUYA_WSL_COMPACT_MUTEX = $oldCompact

    $oldLockDir = $env:RUYA_LOCK_DIR
    $dir = ""
    $fx = ""
    try {
        $dir = New-DevFixture "no-answer-check" @'
function Invoke-Stub([string]$Name) {
    Step $Name
    if ($Name -eq "Test-DevDocs") { $global:LinuxNoAnswer = "WSAETIMEDOUT"; Record "a check without an answer" $false; return }
    Record $Name ($Name -ne "Test-ApiChangelog" -or -not $env:RUYA_FIXTURE_RED)
}

'@
        $env:RUYA_LOCK_DIR = Join-Path $dir "output\locks"
        $null = Save-ScriptFixture $dir
        foreach ($red in "", "1") {
            $env:RUYA_FIXTURE_RED = $red
            try { $text = "$(& powershell.exe -NoProfile -File (Join-Path $dir 'scripts\dev.ps1') docs 2>&1)" -replace '\s+', ' '; $code = $LASTEXITCODE }
            finally { $env:RUYA_FIXTURE_RED = $null }
            $want, $says = if ($red) { 1, "FAILED: a check without an answer, Test-ApiChangelog" } else { 3, "NOT RUN: WSL did not answer in: a check without an answer." }
            if ($code -ne $want -or -not $text.Contains($says) -or $text.Contains("ALL GREEN")) { $problems += "dev.ps1 with no answer (another check red: '$red'): exit $code (want $want): $text" }
        }
        $fx = New-RevertCheckFixture "noanswer"
        [IO.File]::WriteAllText((Join-Path $fx "scripts\dev.ps1"), "Write-Host 'NOT RUN: WSL did not answer'; exit 3`n")
        $target = Join-Path $fx "scripts\target.txt"
        [IO.File]::WriteAllText($target, "value=good`n")
        foreach ($mode in "docs", "step") {
            $text = (& (Join-Path $fx "scripts\revert-check.ps1") -File $target -Old "value=good" -New "value=bad" -Mode $mode -Test Test-X *>&1 | Out-String -Width 4096); $code = $LASTEXITCODE
            if ($code -ne 2 -or $text -match 'CAUGHT' -or $text -notmatch 'nothing was proven') { $problems += "revert-check -Mode $mode of a NOT RUN: exit $code (want 2): $text" }
        }
    } finally {
        $env:RUYA_LOCK_DIR = $oldLockDir
        foreach ($d in $dir, $fx) { if ($d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "WSL no answer self-check (NOT RUN, never green and not red: Invoke-LinuxBash, lint-vm-checks.ps1, dev.ps1 and revert-check.ps1; another launcher error and a red check stay red, RUY-2337)" (-not $problems)
}

# RUY-1217: the gate proves its own run. The lint's quick mode (it skips test-vm-checks.sh, the minutes) is for the
# revert-check loop; whatever a call to the lint looks like (a parameter prefix, a splat, a variable), `test` accepts
# only the output of a COMPLETE run: test-vm-checks.sh ran to its summary line, nothing was skipped and the full
# summary line ends it. Returns what is wrong, nothing for a good run.
function Get-VmLintProblem([string]$Text, [int]$Code) {
    $problems = @()
    if ($Code -ne 0) { $problems += "exit code $Code" }
    if ($Text -match 'SKIPPED \(-Quick\)') { $problems += "the lint ran in its quick mode (SKIPPED), which skips test-vm-checks.sh: a gate runs the full lint" }
    if ($Text -notmatch '(?m)^\s*vm-check tests: (all passed|\d+ failed)\s*$') { $problems += "test-vm-checks.sh did not run to its summary line" }
    if ($Code -eq 0 -and $Text -notmatch '(?m)^\s*VM check lint: ok \(\d+ shell scripts, VM check host tests, ISO check refusals\)\s*$') { $problems += "the full 'VM check lint: ok (... VM check host tests ...)' line is missing" }
    return $problems
}

# RUY-1393: test-vm-checks.sh runs its sections in parallel processes (its runner block), prints their logs in the order
# of the file and counts a section that stops before its summary as a failure. The stand-in is the real file's runner
# and prelude, then four sections of its own (a pass, a FAIL, a stop with exit 3, a pass), then the real ending: the
# same output with 1 and with 3 jobs but for the timing line, the summary naming 2 failures, a stop or hang naming the
# section's last ok case (RUY-1949), and a file without
# `#@@ end` refused. It runs where the real one runs, through lib-bash.ps1's Invoke-LinuxBash (RUY-1968), so VMT_JOBS and
# VMT_TIMEOUT are proved to reach Linux: 1 and 3 jobs print their own timing line, and the hang ends at the 10 s given.
function Test-VmCheckRunner {
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-vmt-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $problems = @()
    try {
        $real = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "test-vm-checks.sh")) -replace "`r`n", "`n"
        $firstSection = $real.IndexOf("`n#@@ section ")
        $endMark = $real.IndexOf("`n#@@ end`n")
        if ($firstSection -lt 0 -or $endMark -lt 0) { $problems += "test-vm-checks.sh has no '#@@ section' or no '#@@ end' line" }
        else {
            $sections = "#@@ shared s1`nshout=shared`n#@@ section a-pass uses s1`npass `"one `$shout`"`n#@@ section b-fail`nfail 'two'`n#@@ section c-stops`necho 'before the stop'`nexit 3`n" +
                "#@@ section d-pass slow`necho 'last words'`npass 'four'`n"
            $standIn = Join-Path $fx "test-vm-checks.sh"
            $enc = New-Object System.Text.UTF8Encoding($false)
            [IO.File]::WriteAllText($standIn, $real.Substring(0, $firstSection + 1) + $sections + $real.Substring($endMark + 1), $enc)
            $noEnd = Join-Path $fx "no-end.sh"
            [IO.File]::WriteAllText($noEnd, $real.Substring(0, $firstSection + 1) + $sections, $enc)
            $run = {
                param([string]$File, [string]$Jobs, [string]$Limit = "")
                $vars = @{ VMT_JOBS = $Jobs }
                if ($Limit) { $vars.VMT_TIMEOUT = $Limit }
                $o = (Invoke-LinuxBash $File $vars | Out-String)
                return @{ Out = $o; Code = $LASTEXITCODE }
            }
            $one = & $run $standIn "1"
            $three = & $run $standIn "3"
            if (@($one.Out -split "`r?`n" | Where-Object { $_ -match '^\s*4 sections, 1 at a time, \d+ s; slowest: ' }).Count -ne 1) { $problems += "VMT_JOBS=1 did not reach the runner (no '4 sections, 1 at a time' line): $($one.Out)" }
            $strip = { param($t) (($t -split "`r?`n") | Where-Object { $_ -notmatch '^\s+\d+ sections, \d+ at a time' }) -join "`n" }
            if ((& $strip $one.Out) -ne (& $strip $three.Out)) { $problems += "1 job and 3 jobs print different output:`n$($one.Out)`n---`n$($three.Out)" }
            $lines = @($three.Out -split "`r?`n" | ForEach-Object { $_.TrimEnd() })
            $want = @("    ok   one shared", "    FAIL two", "before the stop", "    FAIL section 'c-stops' stopped before its summary (exit code 3; no ok line before it)", "last words", "    ok   four")
            $at = @($want | ForEach-Object { [array]::IndexOf($lines, $_) })
            if ($at -contains -1) { $problems += "a section's line is missing from the output: $($three.Out)" }
            elseif ((($at | Sort-Object) -join ",") -ne ($at -join ",")) { $problems += "the sections' logs are not in the order of the file: $($three.Out)" }
            if (@($lines | Where-Object { $_ -match '^\s*4 sections, 3 at a time, \d+ s; slowest: ' }).Count -ne 1) { $problems += "no timing line ('4 sections, 3 at a time, N s; slowest: ...')" }
            if ($lines -notcontains "vm-check tests: 2 failed") { $problems += "the summary does not count the FAIL and the stopped section (want 'vm-check tests: 2 failed')" }
            if ($three.Code -ne 1) { $problems += "exit code $($three.Code), want 1" }
            $bad = & $run $noEnd "2"
            if ($bad.Code -eq 0 -or $bad.Out -notmatch "no '#@@ section' lines or no '#@@ end' line") { $problems += "a file without '#@@ end' was not refused: exit $($bad.Code), $($bad.Out)" }
            # RUY-2192: VMT_ONLY runs the sections it names (with their shared blocks), says PARTIAL and never ends with 0.
            $some = (Invoke-LinuxBash $standIn @{ VMT_ONLY = "d-pass a-pass" } | Out-String); $someCode = $LASTEXITCODE
            if ($someCode -ne 3 -or $some -notmatch "ok   one shared" -or $some -notmatch "ok   four" -or $some -match "FAIL two|before the stop" -or
                $some -notmatch "(?m)^vm-check tests: PARTIAL run, only a-pass d-pass \(VMT_ONLY\): all passed; not a test of the checks\s*$") { $problems += "VMT_ONLY of two passing sections (exit $someCode): $some" }
            $some = (Invoke-LinuxBash $standIn @{ VMT_ONLY = "b-fail" } | Out-String); $someCode = $LASTEXITCODE
            if ($someCode -ne 1 -or $some -notmatch "PARTIAL run, only b-fail \(VMT_ONLY\): 1 failed") { $problems += "VMT_ONLY of a failing section (exit $someCode): $some" }
            $some = (Invoke-LinuxBash $standIn @{ VMT_ONLY = "a-pass nothere" } | Out-String); $someCode = $LASTEXITCODE
            if ($someCode -ne 1 -or $some -notmatch "FAIL VMT_ONLY: there is no section 'nothere'; the sections: a-pass b-fail c-stops d-pass" -or $some -match "one shared") { $problems += "VMT_ONLY with an unknown name (exit $someCode): $some" }
            $noShared = Join-Path $fx "no-shared.sh"
            [IO.File]::WriteAllText($noShared, $real.Substring(0, $firstSection + 1) + "#@@ section e uses nothere`npass 'e'`n" + $real.Substring($endMark + 1), $enc)
            $bad = & $run $noShared "2"
            if ($bad.Code -eq 0 -or $bad.Out -notmatch "section 'e' uses 'nothere', which is no '#@@ shared' block") { $problems += "a section that uses a missing shared block was not refused: exit $($bad.Code), $($bad.Out)" }
            # A hung section ends at VMT_TIMEOUT as one named FAIL (exit 124), the others still print. The prelude's sleep is a
            # shim that returns at once, so the section waits in the real one (a PATH without the shims), exec'd so the timeout kills it.
            $hang = Join-Path $fx "hang.sh"
            [IO.File]::WriteAllText($hang, $real.Substring(0, $firstSection + 1) + "#@@ section f-hangs`npass 'f first'`npass 'f second'`nPATH=/usr/bin:/bin exec sleep 120`n#@@ section g-pass`npass 'g'`n" + $real.Substring($endMark + 1), $enc)
            $hung = & $run $hang "2" "10"
            $hungLines = @($hung.Out -split "`r?`n" | ForEach-Object { $_.TrimEnd() })
            if ($hungLines -notcontains "    FAIL section 'f-hangs' stopped before its summary (exit code 124, it hung: killed after 10 s; its last ok: f second)" -or $hungLines -notcontains "    ok   g" -or $hungLines -notcontains "vm-check tests: 1 failed" -or $hung.Code -ne 1) { $problems += "a hung section was not ended as one named FAIL (exit $($hung.Code)): $($hung.Out)" }
            # RUY-1992: nothing a hung section started survives it: a section that ignores TERM is killed (-k), and so are
            # a grandchild that ignores it and one under a timeout of its own, which has a process group of its own (the
            # session kill). A killed runner ends its sections' sessions too. The wrapper asks while it still runs in the same Linux.
            $deaf = Join-Path $fx "deaf.sh"
            [IO.File]::WriteAllText($deaf, $real.Substring(0, $firstSection + 1) + "#@@ section h-deaf-grandchild`nbash -c 'trap `"`" TERM; echo `$`$ > `"`$0`"; exec /usr/bin/sleep 60' `"`$here/grandchild.pid`" &`nPATH=/usr/bin:/bin exec sleep 120`n#@@ section i-deaf-section`ntrap '' TERM`nPATH=/usr/bin:/bin`nsleep 40`ntouch `"`$here/outlived`"`n#@@ section j-nested-timeout`ntimeout 80 bash -c 'echo `$`$ > `"`$0`"; exec /usr/bin/sleep 70' `"`$here/nested.pid`" &`nPATH=/usr/bin:/bin exec sleep 120`n" + $real.Substring($endMark + 1), $enc)
            $killed = Join-Path $fx "killed.sh"
            [IO.File]::WriteAllText($killed, $real.Substring(0, $firstSection + 1) + "#@@ section k-runner-killed`ntrap '' TERM`necho `$BASHPID > `"`$here/killed.pid`"`nPATH=/usr/bin:/bin exec sleep 60`n" + $real.Substring($endMark + 1), $enc)
            $wrapper = Join-Path $fx "wrapper.sh"
            [IO.File]::WriteAllText($wrapper, "d=`"`$(dirname `"`$0`")`"`nalive() { kill -0 `"`$(cat `"`$d/`$1.pid`")`" 2>/dev/null && echo `"SURVIVOR `$1`" || echo `"gone `$1`"; }`nbash `"`$d/deaf.sh`"`nalive grandchild`nalive nested`n[ ! -e `"`$d/outlived`" ] || echo OUTLIVED`nbash `"`$d/killed.sh`" > /dev/null 2>&1 &`nr=`$!`nend=`$((SECONDS + 60))`nwhile [ ! -s `"`$d/killed.pid`" ] && [ `$SECONDS -lt `$end ]; do sleep 0.1; done`nkill `"`$r`"; wait `"`$r`"`nsleep 0.5`nalive killed`n", $enc)
            $deafRun = & $run $wrapper "3" "10"
            if ($deafRun.Out -notmatch 'gone grandchild' -or $deafRun.Out -notmatch 'gone nested' -or $deafRun.Out -notmatch 'gone killed' -or $deafRun.Out -match 'OUTLIVED' -or $deafRun.Out -notmatch "section 'i-deaf-section' stopped before its summary \(exit code 124, it hung") { $problems += "a process of a hung or killed section survived it: $($deafRun.Out)" }
        }
    } finally {
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "VM check runner self-check (test-vm-checks.sh: sections in parallel print in the file's order, same output at 1 and 3 jobs, VMT_ONLY runs only what it names and never ends with 0, a stopped or hung section is a FAIL naming its last ok case and leaves no process behind, no '#@@ end' is refused, RUY-1393)" (-not $problems)
}

function Test-VmLintVerdict {
    $full = "    ok   a thing`n    vm-check tests: all passed`n    VM check lint: ok (29 shell scripts, VM check host tests, ISO check refusals)`n"
    $quick = "    SKIPPED (-Quick): test-vm-checks.sh`n    VM check lint: ok, QUICK (29 shell scripts, ISO check refusals; test-vm-checks.sh SKIPPED)`n"
    $cases = @(
        @{ Name = "a complete run"; Text = $full; Code = 0; Good = $true },
        @{ Name = "a complete run that found problems (its own exit code speaks)"; Text = "    vm-check tests: 2 failed`n    scripts/test-vm-checks.sh failed (see above)`n    VM check lint: 1 finding(s)`n"; Code = 1; Good = $false },
        @{ Name = "a quick run"; Text = $quick; Code = 0; Good = $false },
        @{ Name = "a quick run beside a test-vm-checks.sh summary"; Text = $full + $quick; Code = 0; Good = $false },
        @{ Name = "a run that stops before the summary line"; Text = "    ok   a thing`n"; Code = 0; Good = $false },
        @{ Name = "a full ok line without the test-vm-checks.sh summary"; Text = "    VM check lint: ok (29 shell scripts, VM check host tests, ISO check refusals)`n"; Code = 0; Good = $false },
        @{ Name = "a partial run (VMT_ONLY)"; Text = "    vm-check tests: PARTIAL run, only kit (VMT_ONLY): all passed; not a test of the checks`n    VM check lint: ok (29 shell scripts, VM check host tests, ISO check refusals)`n"; Code = 0; Good = $false },
        @{ Name = "a run without the full ok line"; Text = "    vm-check tests: all passed`n    VM check lint: ok`n"; Code = 0; Good = $false }
    )
    $problems = @()
    foreach ($c in $cases) {
        $got = @(Get-VmLintProblem $c.Text $c.Code)
        if ($c.Good -and $got) { $problems += "$($c.Name) was refused: $($got -join '; ')" }
        if (-not $c.Good -and -not $got) { $problems += "$($c.Name) was accepted" }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "VM check lint verdict self-check (test accepts only a complete run: a quick run, a run without the test-vm-checks.sh summary or without the full ok line fails, RUY-1217)" (-not $problems)
    & (Join-Path $PSScriptRoot "lint-quick-callers.ps1")
    Record "quick-switch lint (only revert-check.ps1 may pass the lint's quick switch; scripts, .github and .githooks, RUY-1217)" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-quick-callers.ps1") -SelfTest
    Record "quick-switch lint self-test (a prefix, a variable, a splat and an array argument, in a script, the workflow and the hook, are found; the exempt files and a full call are not)" ($LASTEXITCODE -eq 0)
}


# -InputFile: one test file (the `qml` fast mode), through the runner's -input, offscreen, with its own log.
# -Exe and -TestDir (RUY-1408): an app's test runner and its tests (the screenshots of `shots`); the shell's by
# default. Logs go to the runner's build folder.
function Run-QmlTests([string]$ShotsDir, [string]$InputFile, [string[]]$ShotFiles = @(),
                      [string]$Exe = (Join-Path $ShellBuild "Release\tst_ruyashell.exe"), [string]$TestDir = (Join-Path $Repo "shell\tests"),
                      [string]$Label = "Qt Quick tests") {
    if (-not $ShotsDir -and -not $InputFile) { Run-QmlShards; return }
    # Per checkout: worktree lanes run `test` at the same time (a shared %TEMP% log collided, 2026-11-04).
    $logDir = Split-Path -Parent (Split-Path -Parent $Exe)
    $log = Join-Path $logDir "ruya-qmltest.txt"
    $only = @()
    $label = $Label
    if ($InputFile) {
        $base = [IO.Path]::GetFileNameWithoutExtension($InputFile)
        $log = Join-Path $logDir "ruya-qmltest-$base.txt"
        $only = @("-input", $InputFile)
        $label = "$Label ($base only)"
    }
    if ($ShotsDir) {
        # Screenshots need a real GPU window (offscreen = software renderer, no MultiEffect).
        # Real windows depend on the desktop: keep it unlocked and don't click other windows.
        # A locked session (LogonUI running) renders nothing and stalls timers: stop at once.
        if (Test-SessionLocked) { Stop-SessionLocked; return }
        # Behaviour is gated offscreen by `test`; here only the screenshot functions run.
        $only = @(Get-ScreenshotFunctions -Dir $TestDir -Only $ShotFiles)
        if ($ShotFiles.Count -gt 0) { $label = "$Label with screenshots ($($ShotFiles -join ', ') only)" }
        New-Item -ItemType Directory -Force $ShotsDir | Out-Null
        $env:RUYA_SHOTS_DIR = $ShotsDir
        # The threaded render loop stalls animations and layout in these test windows on the dev
        # desktop (7-9 timing failures, stale frames; builders T-194/T-199/T-213, 2026-11-07): the
        # basic loop renders on the GUI thread and gave a full green run.
        $env:QSG_RENDER_LOOP = "basic"
    } else {
        # The gate runs offscreen: immune to a locked screen, OS focus changes and other
        # windows, same as CI. Logic and focus are tested; visuals are checked by `shots`.
        $env:QT_QPA_PLATFORM = "offscreen"
    }
    # -o <file>,txt: the runner's stdout is unreliable under PowerShell.
    & $Exe -o "$log,txt" @only | Out-Null
    $code = $LASTEXITCODE
    Get-Content $log | Where-Object { $_ -match '^(FAIL|XPASS|SKIP|Totals)|failure location|QWARN|QCRITICAL' } | ForEach-Object { Write-Host "    $_" }
    # RUY-511: a screenshot function that failed with TEST WINDOW LOST ACTIVATION runs once more, alone (the
    # caller still holds the shots mutex). Any other failure is never retried and keeps the run red.
    $retryNote = $null
    if ($ShotsDir -and $code -ne 0) {
        $logLines = @(Get-Content $log)
        $lostFns = @(Get-LostActivationFailures $logLines)
        $otherFails = @($logLines | Where-Object { $_ -match '^(FAIL!|XPASS)' -and $_ -notmatch '^FAIL!.*TEST WINDOW LOST ACTIVATION' })
        if ($lostFns.Count -gt 0 -and -not (Test-SessionLocked)) {
            $notes = @(); $allPassed = $true
            foreach ($fn in $lostFns) {
                $retryLog = Join-Path $logDir "ruya-qmltest-retry.txt"
                & $Exe -o "$retryLog,txt" $fn | Out-Null
                $passed = ($LASTEXITCODE -eq 0)
                if (-not $passed) {
                    $allPassed = $false
                    $keepR = Join-Path $Repo "output\shots-logs"
                    New-Item -ItemType Directory -Force $keepR | Out-Null
                    Copy-Item -LiteralPath $retryLog -Destination (Join-Path $keepR ("ruya-qmltest-{0}-retry.txt" -f (Get-Date -Format "yyyyMMdd-HHmmss"))) -ErrorAction SilentlyContinue
                }
                $notes += "$fn ($(if ($passed) { 'passed' } else { 'failed again' }))"
            }
            $retryNote = "retried after lost activation: " + ($notes -join "; ")
            if ($allPassed -and $otherFails.Count -eq 0 -and @($logLines | Where-Object { $_ -match '^Totals' }).Count -gt 0) { $code = 0 }
        }
    }
    Remove-Item Env:\RUYA_SHOTS_DIR -ErrorAction SilentlyContinue
    Remove-Item Env:\QSG_RENDER_LOOP -ErrorAction SilentlyContinue
    Remove-Item Env:\QT_QPA_PLATFORM -ErrorAction SilentlyContinue
    if ($retryNote) { Write-Host "    $retryNote" }
    # A red `shots` run keeps its full log (build-win is rebuilt and overwritten): one file per run,
    # the last 5 kept (T-429).
    if ($ShotsDir -and $code -ne 0 -and (Test-Path $log)) {
        $keep = Join-Path $Repo "output\shots-logs"
        New-Item -ItemType Directory -Force $keep | Out-Null
        $saved = Join-Path $keep ("ruya-qmltest-{0}.txt" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
        Copy-Item -LiteralPath $log -Destination $saved
        Get-ChildItem $keep -Filter "ruya-qmltest-*.txt" | Sort-Object Name -Descending | Select-Object -Skip 5 | Remove-Item
        Write-Host "    red run: full log kept in $saved"
    }
    # A run that failed while the desktop is locked says so too; the failures above stay visible,
    # since LogonUI can also belong to another session or a lock that came after a real failure.
    if ($ShotsDir -and $code -ne 0 -and (Test-SessionLocked)) { Stop-SessionLocked; return }
    Record $label ($code -eq 0)
}

# Half-size copies (960x540) in <dir>\review: an AI reviewer reads these instead of the full
# 1920x1080 PNGs, at about a quarter of the image tokens, for every turn they stay in context.
# review\ holds only what belongs to $At (RUY-2286): what this run wrote (not in $Before, Get-ShotTimes from before
# the run, or changed since) and what an earlier run wrote at the same commit with a clean tree. Every other picture
# is listed in review\OLDER.txt with the commit that wrote it. SHOTS-BY.txt remembers that, one "name|time|commit" per
# picture; a file that changed since its line was written is of an unknown commit.
function Get-ShotTimes([string]$Dir) {
    $times = @{}
    foreach ($f in Get-ChildItem $Dir -Filter *.png -ErrorAction SilentlyContinue) { $times[$f.Name] = "$($f.LastWriteTimeUtc.Ticks)" }
    return $times
}
function Save-ReviewCopies([string]$Dir, [hashtable]$Before, [string]$At) {
    Add-Type -AssemblyName System.Drawing
    $out = Join-Path $Dir "review"
    New-Item -ItemType Directory -Force $out | Out-Null
    Remove-Item (Join-Path $out "*.png"), (Join-Path $out "OLDER.txt") -ErrorAction SilentlyContinue
    $by = Join-Path $Dir "SHOTS-BY.txt"
    $known = @{}
    foreach ($line in Get-Content -LiteralPath $by -Encoding UTF8 -ErrorAction SilentlyContinue) {
        $name, $time, $commit = $line.Split("|")
        $known[$name] = @($time, $commit)
    }
    $lines = @(); $older = @()
    foreach ($f in Get-ChildItem $Dir -Filter *.png) {
        $time = "$($f.LastWriteTimeUtc.Ticks)"
        $written = $Before[$f.Name] -ne $time
        $commit = if ($written) { $At } elseif ($known[$f.Name] -and $known[$f.Name][0] -eq $time) { $known[$f.Name][1] }
        if ($commit) { $lines += "$($f.Name)|$time|$commit" }
        # "+ uncommitted changes" names no one state of the code.
        if (-not $written -and ($commit -ne $At -or $At -like "* *")) {
            $older += "$($f.Name): $(if ($commit) { $commit } else { 'unknown commit' })"
            continue
        }
        $src = [System.Drawing.Image]::FromFile($f.FullName)
        $w = [int]($src.Width / 2); $h = [int]($src.Height / 2)
        $dst = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($dst)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.DrawImage($src, 0, 0, $w, $h)
        $dst.Save((Join-Path $out $f.Name), [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $dst.Dispose(); $src.Dispose()
    }
    Set-Content -LiteralPath $by -Value $lines -Encoding utf8
    if ($older) {
        Set-Content -LiteralPath (Join-Path $out "OLDER.txt") -Value $older -Encoding utf8
        Write-Host "    $($older.Count) picture(s) not written at $At are left out of review\ (listed in review\OLDER.txt)"
    }
}

function Test-CiLines {
    Step "CI lines lint (ci.yml and ci-shell-linux.sh keep the same dnf packages and cmake flags, RUY-591)"
    & (Join-Path $PSScriptRoot "lint-ci-lines.ps1")
    Record "CI lines lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-ci-lines.ps1") -SelfTest
    Record "CI lines lint self-test (equal, drifted package, drifted flag, drifted generator, a typed test part)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-tokens.ps1 (shared with CI).
function Test-Tokens {
    Step "token lint (no literal durations or colours outside Theme.qml)"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1")
    Record "token lint" ($LASTEXITCODE -eq 0)

    Step "QML member lint (no property redeclares a member of QQuickItem or of its own base type: CI's Fedora qmllint rejects it)"
    & (Join-Path $PSScriptRoot "lint-qml-members.ps1")
    Record "QML member lint" ($LASTEXITCODE -eq 0)
    $memberFix = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-members-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force (Join-Path $memberFix "qml") | Out-Null
    [IO.File]::WriteAllText((Join-Path $memberFix "qml\Bad.qml"), "import QtQuick`nItem {`n    readonly property string state: `"x`"`n}`n")
    & (Join-Path $PSScriptRoot "lint-qml-members.ps1") -QmlDir $memberFix 6>&1 | Out-Null
    Record "QML member lint self-check (rejects a redeclared state)" ($LASTEXITCODE -ne 0)
    # T-297: a ternary inside a product in an anchor offset is rejected; the working form is accepted.
    [IO.File]::WriteAllText((Join-Path $memberFix "qml\Bad.qml"), "import QtQuick`nItem {`n    anchors.verticalCenterOffset: (flag ? -150 : 40) * u`n}`n")
    & (Join-Path $PSScriptRoot "lint-qml-members.ps1") -QmlDir $memberFix 6>&1 | Out-Null
    $offsetRejected = ($LASTEXITCODE -ne 0)
    [IO.File]::WriteAllText((Join-Path $memberFix "qml\Bad.qml"), "import QtQuick`nItem {`n    anchors.verticalCenterOffset: flag ? -150 * u : 40 * u`n}`n")
    & (Join-Path $PSScriptRoot "lint-qml-members.ps1") -QmlDir $memberFix 6>&1 | Out-Null
    Record "QML member lint self-check (rejects a ternary inside a product in an anchor offset, accepts the working form)" ($offsetRejected -and $LASTEXITCODE -eq 0)
    Remove-Item -Recurse -Force $memberFix -ErrorAction SilentlyContinue

    Step "glyph action lint (hints and glyphs name actions or positions, never letters, RUY-41)"
    & (Join-Path $PSScriptRoot "lint-glyph-actions.ps1")
    Record "glyph action lint" ($LASTEXITCODE -eq 0)
    $glyphFix = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-glyphs-" + [guid]::NewGuid().ToString("N"))
    $glyphForms = [ordered]@{
        "a button letter in a hint" = @("    readonly property var hints: [{ button: `"A`", text: qsTr(`"Select`") }]", $false)
        "two letters in a hint" = @("    readonly property var hints: [{ buttons: [`"LB`", `"RB`"], text: qsTr(`"Sections`") }]", $false)
        "a letter named as an action" = @("    readonly property var hints: [{ action: `"A`", text: qsTr(`"Select`") }]", $false)
        "a letter in an action pair" = @("    readonly property var hints: [{ actions: [`"LB`", `"tabNext`"], text: qsTr(`"Sections`") }]", $false)
        "a letter as a position" = @("    ButtonGlyph { position: `"A`" }", $false)
        "actions and positions" = @("    readonly property var hints: [{ action: `"accept`", text: qsTr(`"Select`") }, { actions: [`"tabPrev`", `"tabNext`"], text: qsTr(`"Sections`") }]`n    ButtonGlyph { position: `"south`" }", $true)
    }
    foreach ($form in $glyphForms.Keys) {
        Remove-Item -Recurse -Force $glyphFix -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $glyphFix | Out-Null
        [IO.File]::WriteAllText((Join-Path $glyphFix "Form.qml"), "import QtQuick`nItem {`n" + $glyphForms[$form][0] + "`n}`n")
        & (Join-Path $PSScriptRoot "lint-glyph-actions.ps1") -QmlDir $glyphFix 6>&1 | Out-Null
        $formOk = if ($glyphForms[$form][1]) { $LASTEXITCODE -eq 0 } else { $LASTEXITCODE -ne 0 }
        Record "glyph action lint self-check ($form)" $formOk
    }
    Remove-Item -Recurse -Force $glyphFix -ErrorAction SilentlyContinue

    Step "setting note lint (a note under a row in a Settings pane is a SettingNote, RUY-590)"
    & (Join-Path $PSScriptRoot "lint-setting-notes.ps1")
    Record "setting note lint" ($LASTEXITCODE -eq 0)
    $noteFix = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-notes-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force $noteFix | Out-Null
    [IO.File]::WriteAllText((Join-Path $noteFix "BadPane.qml"), "import QtQuick`nItem {`n    Text {`n        font.pixelSize: Theme.typeCaption * u`n        wrapMode: Text.Wrap`n    }`n}`n")
    & (Join-Path $PSScriptRoot "lint-setting-notes.ps1") -QmlDir $noteFix 6>&1 | Out-Null
    Record "setting note lint self-check (rejects a raw Text note in a pane)" ($LASTEXITCODE -ne 0)
    # RUY-591: the other raw-note forms (a one-line Text, a `Text { id:` opener, Text.WordWrap) and a Text that is not a note.
    $noteForms = [ordered]@{
        "a one-line Text note" = @("    Text { font.pixelSize: Theme.typeCaption * u; wrapMode: Text.Wrap }", $false)
        "a Text { id: n opener" = @("    Text { id: n`n        font.pixelSize: Theme.typeCaption * u`n        wrapMode: Text.Wrap`n    }", $false)
        "Text.WordWrap" = @("    Text {`n        font.pixelSize: Theme.typeCaption * u`n        wrapMode: Text.WordWrap`n    }", $false)
        "a caption Text without wrapping (a glyph)" = @("    Text { font.pixelSize: Theme.typeCaption * u }", $true)
    }
    foreach ($form in $noteForms.Keys) {
        Remove-Item -Recurse -Force $noteFix -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force $noteFix | Out-Null
        [IO.File]::WriteAllText((Join-Path $noteFix "FormPane.qml"), "import QtQuick`nItem {`n" + $noteForms[$form][0] + "`n}`n")
        & (Join-Path $PSScriptRoot "lint-setting-notes.ps1") -QmlDir $noteFix 6>&1 | Out-Null
        $formOk = if ($noteForms[$form][1]) { $LASTEXITCODE -eq 0 } else { $LASTEXITCODE -ne 0 }
        Record "setting note lint self-check ($form)" $formOk
    }
    Remove-Item -Recurse -Force $noteFix -ErrorAction SilentlyContinue

    # Self-check: the lint must reject a literal font size.
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fixture | Out-Null
    Set-Content -Path (Join-Path $fixture "Bad.qml") -Value 'Text { font.pixelSize: 30 * u }'
    $selfOut = & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1
    $rejected = ($LASTEXITCODE -eq 1)
    Remove-Item -Recurse -Force $fixture
    # The sample is deliberately bad: show the lint's output only when it was NOT rejected.
    if (-not $rejected) { $selfOut | ForEach-Object { Write-Host "    $_" } }
    Record "token lint self-check (rejects a literal font size)" $rejected

    # Self-check (T-209): a hard-coded colour of any spelling is rejected outside Theme.qml and the
    # theme sets, "transparent" and Theme tokens are fine, and the theme sets may hold colours.
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fixture | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $fixture "themes") | Out-Null
    $bad = Join-Path $fixture "Colour.qml"
    $colourCases = @{
        "hex"        = 'Rectangle { color: "#336699" }'
        "name"       = 'Rectangle { color: "white" }'
        "single"     = "Rectangle { color: 'black' }"
        "Qt.rgba"    = 'Rectangle { color: Qt.rgba(1, 1, 1, 0.2) }'
        "Qt.hsla"    = 'Rectangle { color: Qt.hsla(0.5, 0.5, 0.5, 1) }'
    }
    $allColoursRejected = $true
    foreach ($k in $colourCases.Keys) {
        Set-Content -Path $bad -Value $colourCases[$k]
        & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
        if ($LASTEXITCODE -ne 1) { Write-Host "    lint accepted a hard-coded colour: $k" -ForegroundColor Yellow; $allColoursRejected = $false }
    }
    Set-Content -Path $bad -Value 'Rectangle { color: Theme.panel; border.color: "transparent" }'
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $tokensAccepted = ($LASTEXITCODE -eq 0)
    Remove-Item $bad
    Set-Content -Path (Join-Path (Join-Path $fixture "themes") "OneTheme.qml") -Value 'QtObject { property color background: "#05070d" }'
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $themesAccepted = ($LASTEXITCODE -eq 0)
    # A token that ThemeSet.qml declares but Themes.tokenNames forgets is a finding.
    Set-Content -Path (Join-Path (Join-Path $fixture "themes") "ThemeSet.qml") -Value "QtObject {`n    required property color background`n    required property color text`n}"
    Set-Content -Path (Join-Path (Join-Path $fixture "themes") "Themes.qml") -Value "QtObject {`n    readonly property var tokenNames: [`"background`"]`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $listRejected = ($LASTEXITCODE -eq 1)
    Set-Content -Path (Join-Path (Join-Path $fixture "themes") "Themes.qml") -Value "QtObject {`n    readonly property var tokenNames: [`"background`", `"text`"]`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $listAccepted = ($LASTEXITCODE -eq 0)
    Remove-Item -Recurse -Force $fixture
    # "themes" exempts only the directory directly under the scanned root: a root that merely has
    # "themes" somewhere in its path (a checkout in a folder called themes) is still checked.
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-" + [guid]::NewGuid().ToString("N"))
    $inner = Join-Path (Join-Path $fixture "themes") "app"
    New-Item -ItemType Directory -Path $inner | Out-Null
    Set-Content -Path (Join-Path $inner "Colour.qml") -Value 'Rectangle { color: "#336699" }'
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $inner 6>&1 | Out-Null
    $pathThemesRejected = ($LASTEXITCODE -eq 1)
    Remove-Item -Recurse -Force $fixture
    Record "token lint self-check (a root with 'themes' in its path is not exempt)" $pathThemesRejected
    Record "token lint self-check (rejects a hard-coded colour: hex, name, Qt.rgba, Qt.hsla; accepts tokens, transparent and the theme sets)" ($allColoursRejected -and $tokensAccepted -and $themesAccepted)
    Record "token lint self-check (ThemeSet.qml and Themes.tokenNames must agree)" ($listRejected -and $listAccepted)

    # Self-check: the lint must reject a type step without a weight, and accept one with it.
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $bad = Join-Path $fixture "NoWeight.qml"
    Set-Content -Path $bad -Value "Item {`n    Text {`n        font.pixelSize: Theme.typeTitle * u`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $rejectedW = ($LASTEXITCODE -eq 1)
    Set-Content -Path $bad -Value "Item {`n    Text {`n        font.pixelSize: Theme.typeTitle * u`n        font.weight: Theme.weightDemiBold`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $acceptedW = ($LASTEXITCODE -eq 0)
    # The weight must belong to the Text itself: not a child item's, not a comment's; and a
    # pixelSize whose Theme.type* is on the next line is still checked.
    $cases = @{
        "nested child"   = "Item {`n    Text {`n        font.pixelSize: Theme.typeTitle * u`n        Item { font.weight: Theme.weightDemiBold }`n    }`n}"
        "line comment"   = "Item {`n    Text {`n        font.pixelSize: Theme.typeTitle * u`n        // font.weight: Theme.weightDemiBold`n    }`n}"
        "block comment"  = "Item {`n    Text {`n        font.pixelSize: Theme.typeTitle * u`n        /* font.weight: Theme.weightDemiBold */`n    }`n}"
        "two-line size"  = "Item {`n    Text {`n        font.pixelSize:`n            Theme.typeTitle * u`n    }`n}"
    }
    $allRejected = $true
    foreach ($k in $cases.Keys) {
        Set-Content -Path $bad -Value $cases[$k]
        & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
        if ($LASTEXITCODE -ne 1) { Write-Host "    lint accepted: $k" -ForegroundColor Yellow; $allRejected = $false }
    }
    # A two-line size with its own weight is fine.
    Set-Content -Path $bad -Value "Item {`n    Text {`n        font.pixelSize:`n            Theme.typeTitle * u`n        font.weight: Theme.weightDemiBold`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $acceptedTwoLine = ($LASTEXITCODE -eq 0)
    # Capitals come from CapsText (the UI language), never from the font (RUY-804).
    Set-Content -Path $bad -Value "Item {`n    Text {`n        font.capitalization: Font.AllUppercase`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $rejectedCaps = ($LASTEXITCODE -eq 1)
    # Capitals come from CapsText, so a plain .toUpperCase( is refused too, unless it carries token-ok.
    Set-Content -Path $bad -Value "Item {`n    Text {`n        text: name.toUpperCase()`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $rejectedUpper = ($LASTEXITCODE -eq 1)
    Set-Content -Path $bad -Value "Item {`n    Text {`n        text: id.toUpperCase()  // token-ok: an id`n    }`n}"
    & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
    $acceptedUpperId = ($LASTEXITCODE -eq 0)
    # A game or an app is a 2:3 card everywhere (RUY-2083); the kit itself holds the wide card.
    $wideOk = $true
    foreach ($case in @(@("ArtCard { u: 1 }", 1), @("CoverCard { u: 1 }", 0), @("Item { height: Theme.cardArtHeight(width) }", 1),
                        @("Item { height: Theme.cardArtHeight(width) // token-ok: a screenshot`n}", 0))) {
        Set-Content -Path $bad -Value $case[0]
        & (Join-Path $PSScriptRoot "lint-tokens.ps1") -QmlDir $fixture 6>&1 | Out-Null
        if ($LASTEXITCODE -ne $case[1]) { Write-Host "    lint is wrong about: $($case[0])" -ForegroundColor Yellow; $wideOk = $false }
    }
    Remove-Item -Recurse -Force $fixture
    Record "token lint self-check (rejects a 16:9 item card outside the kit; token-ok exempts a picture that is no item)" $wideOk
    Record "token lint self-check (rejects a type step without font.weight)" ($rejectedW -and $acceptedW)
    Record "token lint self-check (weight in a child or comment, or a two-line size, is still rejected)" ($allRejected -and $acceptedTwoLine)
    Record "token lint self-check (rejects Font.AllUppercase and .toUpperCase(: capitals come from CapsText; token-ok exempts an id)" ($rejectedCaps -and $rejectedUpper -and $acceptedUpperId)
}

# The lupdate project (source list for lupdate) is written by the build's lupdate target, which
# also rewrites the tracked .ts files, so `dev.ps1` makes the project itself: from the configure-time
# <name>.Release.cmake, the same script that target runs. It is regenerated when missing (fresh
# worktree), empty (a full disk left 0 bytes) or older than shell\CMakeLists.txt (a merge added a
# source file). The configure that
# refreshes the Release.cmake happens first, explicitly, in the same case.
# RuyaKit's catalogue (RUY-1404) has its own project in the shell build's kit folder:
# -SubDir kit -Name ruyakit -CMakeLists shell\kit\CMakeLists.txt. An app's (RUY-1408) is in its own build:
# -Name <project> -CMakeLists <app>\CMakeLists.txt -Build <app>\build-win -Source <app>.
function Update-LUpdateProject([string]$SubDir = "", [string]$Name = "ruya-shell", [string]$CMakeLists = "shell\CMakeLists.txt",
                               [string]$Build = $ShellBuild, [string]$Source = "shell") {
    $dir = Join-Path (Join-Path $Build $SubDir) ".lupdate"
    $json = Join-Path $dir "${Name}_lupdate_project.json"
    $in = Join-Path $dir "${Name}_lupdate_project.Release.cmake"
    $cml = Join-Path $Repo $CMakeLists
    # RUY-994: a build that ran out of disk leaves a 0-byte json or .Release.cmake with a fresh time: empty is stale.
    $stale = (-not (Test-Path $json)) -or (-not (Test-Path $in)) -or ((Get-Item $json).Length -eq 0) -or ((Get-Item $in).Length -eq 0) -or ((Get-Item $cml).LastWriteTime -gt (Get-Item $json).LastWriteTime)
    if (-not $stale) { return $json }
    if ((Test-Path (Join-Path $Build "CMakeCache.txt")) -and ((-not (Test-Path $in)) -or (Get-Item $in).Length -eq 0 -or (Get-Item $cml).LastWriteTime -gt (Get-Item $in).LastWriteTime)) {
        & $script:CMake -S (Join-Path $Repo $Source) -B $Build | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Host "    CMake reconfigure failed (exit $LASTEXITCODE)" -ForegroundColor Red; return $json }
    }
    $gen = Join-Path $QtDir "lib\cmake\Qt6LinguistTools\GenerateLUpdateProject.cmake"
    & $script:CMake "-DIN_FILE=$($in -replace '\\','/')" "-DOUT_FILE=$($json -replace '\\','/')" -P $gen | Out-Null
    # Touch only on success: a stale json with a fresh time would never be regenerated.
    if ($LASTEXITCODE -ne 0) { Write-Host "    lupdate project generation failed (exit $LASTEXITCODE)" -ForegroundColor Red }
    elseif (Test-Path $json) { (Get-Item $json).LastWriteTime = Get-Date }
    return $json
}

# RUY-994: Update-LUpdateProject on a scratch build folder with a stand-in cmake (no Qt, no real build): a
# 0-byte json is regenerated, a 0-byte .Release.cmake also triggers the reconfigure, a good pair is left alone.
function Test-LUpdateProjectSelfCheck {
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lupdate-" + [guid]::NewGuid().ToString("N"))
    $Repo = $fx; $ShellBuild = Join-Path $fx "shell\build-win"; $QtDir = Join-Path $fx "qt"    # the callee sees these (dynamic scope)
    $dir = Join-Path $ShellBuild ".lupdate"
    New-Item -ItemType Directory -Force $dir | Out-Null
    Set-Content -LiteralPath (Join-Path $fx "shell\CMakeLists.txt") -Value "x"
    Set-Content -LiteralPath (Join-Path $ShellBuild "CMakeCache.txt") -Value "x"
    $json = Join-Path $dir "ruya-shell_lupdate_project.json"
    $in = Join-Path $dir "ruya-shell_lupdate_project.Release.cmake"
    $calls = Join-Path $fx "calls.txt"
    $saved = $script:CMake
    # The stand-in writes what the real calls write: -B reconfigures the .Release.cmake, -P the json.
    $script:CMake = {
        if ($args -contains "-B") { Add-Content -LiteralPath $calls "configure"; Set-Content -LiteralPath $in -Value "cfg" }
        else { Add-Content -LiteralPath $calls "generate"; Set-Content -LiteralPath $json -Value "{}" }
        $global:LASTEXITCODE = 0
    }.GetNewClosure()
    try {
        $later = (Get-Date).AddMinutes(10)
        $cases = @(
            @{ Name = "0-byte json"; Json = ""; In = "cfg"; Calls = "generate" },
            @{ Name = "0-byte .Release.cmake"; Json = "{}"; In = ""; Calls = "configure,generate" },
            @{ Name = "good pair"; Json = "{}"; In = "cfg"; Calls = "" })
        $ok = $true
        foreach ($c in $cases) {
            Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
            [IO.File]::WriteAllText($json, $c.Json); [IO.File]::WriteAllText($in, $c.In)
            foreach ($f in $json, $in) { (Get-Item $f).LastWriteTime = $later }    # newer than CMakeLists.txt: only the size says stale
            $null = Update-LUpdateProject
            $got = if (Test-Path $calls) { (Get-Content -LiteralPath $calls) -join "," } else { "" }
            if ($got -ne $c.Calls) { $ok = $false; Write-Host "    $($c.Name): ran '$got', wanted '$($c.Calls)'" -ForegroundColor Yellow }
            if ($c.Json -eq "" -and (Get-Item $json).Length -eq 0) { $ok = $false; Write-Host "    $($c.Name): json still empty" -ForegroundColor Yellow }
        }
    } finally {
        $script:CMake = $saved
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    Record "lupdate project self-check (a 0-byte json is regenerated, a 0-byte .Release.cmake is reconfigured first, a good pair is left alone)" $ok
}

# The rules live in scripts\lint-translations.ps1 (shared with CI).
# The apps' catalogues (RUY-1408) need the apps' builds (Test-Apps runs first).
function Test-Translations {
    Step "translation lint (shell\i18n, RuyaKit's shell\kit\i18n and the apps' i18n are current with the sources and complete)"
    $dirs = @((Join-Path $Repo "shell\i18n"), (Join-Path $Repo "shell\kit\i18n"))
    $projects = @((Update-LUpdateProject), (Update-LUpdateProject -SubDir "kit" -Name "ruyakit" -CMakeLists "shell\kit\CMakeLists.txt"))
    foreach ($app in $Apps) {
        $dirs += Join-Path (Join-Path $Repo $app.Dir) "i18n"
        $projects += Update-LUpdateProject -Name $app.Project -CMakeLists "$($app.Dir)\CMakeLists.txt" -Build (Get-AppBuild $app) -Source $app.Dir
    }
    & (Join-Path $PSScriptRoot "lint-translations.ps1") -I18nDir $dirs -LUpdateProject $projects
    Record "translation lint" ($LASTEXITCODE -eq 0)
}

# RUY-1182: the self-check needs no lupdate, so it runs with the script self-checks (Test-ScriptSelfChecks).
function Test-TranslationSelfCheck {
    Step "translation lint self-check"
    & (Join-Path $PSScriptRoot "lint-translations.ps1") -SelfCheck
    Record "translation lint self-check (a translated pad button name and a second Turkish word for a controller are rejected)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-text.ps1 (shared with CI).
function Test-Text {
    Step "text lint (tracked files are UTF-8, no stray control characters)"
    & (Join-Path $PSScriptRoot "lint-text.ps1")
    Record "text lint" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-boot.ps1 (shared with CI): the boot experience sources (T-269).
function Test-Boot {
    Step "boot lint (silent kernel arguments, Plymouth theme, GRUB menu policy, splash handover)"
    & (Join-Path $PSScriptRoot "lint-boot.ps1")
    Record "boot lint" ($LASTEXITCODE -eq 0)

    # Self-check: each mistake below, made in a copy of image/, must be reported.
    $lint = Join-Path $PSScriptRoot "lint-boot.ps1"
    $cases = @(
        @{ Name = "a missing silent argument"; File = "rootfs/usr/lib/bootc/kargs.d/10-ruyaos.toml"; From = '"quiet", '; To = "" },
        @{ Name = "the old loglevel"; File = "rootfs/usr/lib/bootc/kargs.d/10-ruyaos.toml"; From = "loglevel=0"; To = "loglevel=3" },
        @{ Name = "a theme image that is not there"; File = "rootfs/usr/share/plymouth/themes/ruyaos/ruyaos.script"; From = 'Image("glow.png")'; To = 'Image("nothere.png")' },
        @{ Name = "a visible boot menu"; File = "rootfs/usr/lib/bootupd/grub2-static/configs.d/07_ruyaos-menu.cfg"; From = "set timeout_style=hidden"; To = "set timeout_style=menu" },
        @{ Name = "a shell that does not wait for Plymouth to quit"; File = "rootfs/usr/lib/systemd/system/ruya-compositor@.service"; From = "After=systemd-user-sessions.service plymouth-quit-wait.service"; To = "After=systemd-user-sessions.service" },
        @{ Name = "a shell without its watchdog"; File = "rootfs/usr/lib/systemd/system/ruya-compositor@.service"; From = "WatchdogSec=30s"; To = "WatchdogSec=0" },
        @{ Name = "a watchdog that ignores the shell's pings"; File = "rootfs/usr/lib/systemd/system/ruya-compositor@.service"; From = "NotifyAccess=main"; To = "NotifyAccess=none" },
        @{ Name = "an input service whose watchdog a slow wake trips"; File = "rootfs/usr/lib/systemd/system/ruya-inputd.service"; From = "WatchdogSec=30s"; To = "WatchdogSec=5s" },
        @{ Name = "an input service without its watchdog"; File = "rootfs/usr/lib/systemd/system/ruya-inputd.service"; From = "WatchdogSec=30s"; To = "" },
        @{ Name = "another unit with a short watchdog"; File = "rootfs/usr/lib/systemd/system/ruya-profiles.service"; From = "[Service]"; To = "[Service]`nWatchdogSec=5s`nNotifyAccess=main`nTimeoutAbortSec=10s" },
        @{ Name = "a console that stands still after a panic"; File = "rootfs/usr/lib/bootc/kargs.d/20-ruyaos-crash.toml"; From = '"panic=10", '; To = "" },
        @{ Name = "a panic without a record"; File = "rootfs/usr/lib/bootc/kargs.d/20-ruyaos-crash.toml"; From = "pstore_disable=0"; To = "pstore_disable=1" },
        @{ Name = "no limit on the oops records of a boot"; File = "rootfs/usr/lib/sysctl.d/63-ruyaos-crash.conf"; From = "oops_limit = 10"; To = "oops_limit = 10000" },
        @{ Name = "crash records without a size limit"; File = "rootfs/usr/lib/systemd/pstore.conf.d/50-ruyaos.conf"; From = "Storage=journal"; To = "Storage=external" },
        @{ Name = "crash records that stay in the firmware's store"; File = "rootfs/usr/lib/systemd/pstore.conf.d/50-ruyaos.conf"; From = "Unlink=yes"; To = "Unlink=no" },
        @{ Name = "a stopped shell left for the 90 s stop timeout"; File = "rootfs/usr/lib/systemd/system/ruya-compositor@.service"; From = "TimeoutAbortSec=10s"; To = "" },
        @{ Name = "a splash that is cleared on quit"; File = "rootfs/usr/lib/systemd/system/plymouth-quit.service.d/10-ruyaos.conf"; From = " --retain-splash"; To = "" },
        @{ Name = "a zero menu timeout"; File = "rootfs/usr/lib/bootupd/grub2-static/configs.d/07_ruyaos-menu.cfg"; From = "set timeout=2"; To = "set timeout=0" },
        @{ Name = "the boot_counter branch removed"; File = "rootfs/usr/lib/ruyaos/grub-menu-custom.cfg"; From = 'if [ -n "${boot_counter}" ]; then'; To = 'if [ -n "${boot_counter_gone}" ]; then' }
    )
    foreach ($c in $cases) {
        $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-boot-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force (Join-Path $fixture "image") | Out-Null
        Copy-Item -Recurse -Path (Join-Path $Repo "image\*") -Destination (Join-Path $fixture "image") -Exclude "bib"
        $target = Join-Path $fixture ("image/" + $c.File)
        $text = [IO.File]::ReadAllText($target)
        if (-not $text.Contains($c.From)) { Record ("boot lint self-check: fixture for " + $c.Name) $false; Remove-Item -Recurse -Force $fixture; continue }
        [IO.File]::WriteAllText($target, $text.Replace($c.From, $c.To))
        & $lint -Root $fixture 6>&1 | Out-Null
        Record ("boot lint reports " + $c.Name) ($LASTEXITCODE -eq 1)
        Remove-Item -Recurse -Force $fixture
    }
}

# The rules live in scripts\lint-bus-policies.ps1 (shared with CI); -SelfTest proves each rule refuses its fixture (T-423).
function Test-BusPolicies {
    Step "bus policy lint (deny-by-default, allow only root/ruya-shell, the per-method callers and declared signals)"
    & (Join-Path $PSScriptRoot "lint-bus-policies.ps1") -SelfTest
    Record "bus policy lint" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-shared-homes.ps1 (shared with CI): profile user names are built only by ruya-ids
# (RUY-1021), every `flatpak run` only by ruya_flatpak::run_command (RUY-1453), no pipe, memfd or socket pair
# in a service outside its Allow table (RUY-1826: no fd leaves but one the fd rule passed).
function Test-SharedHomes {
    Step "shared-homes lint (no hand-built ruya-<id> user name outside ruya-ids, no flatpak run outside ruya-flatpak, no fd maker outside the allow-list)"
    & (Join-Path $PSScriptRoot "lint-shared-homes.ps1")
    Record "shared-homes lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-shared-homes.ps1") -SelfTest
    Record "shared-homes lint self-test (each rule: hits, a marked line, test items, tests.rs, its home crate or allow-list)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-regex-anchors.ps1 (shared with CI): whole-string regexes use anchoredPattern (RUY-709).
function Test-RegexAnchors {
    Step "regex anchor lint (no bare ^...$ pattern in shell C++; anchoredPattern instead)"
    & (Join-Path $PSScriptRoot "lint-regex-anchors.ps1")
    Record "regex anchor lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-regex-anchors.ps1") -SelfTest
    Record "regex anchor lint self-test (a hit, a marked line, one-sided anchors)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-toast-titles.ps1 (shared with CI): a toast about a name goes through showNamed, a title has no full stop (RUY-1712).
function Test-ToastTitles {
    Step "toast title lint (a title that names a thing is a NamedToasts format through showNamed; a title has no full stop, RUY-1712)"
    & (Join-Path $PSScriptRoot "lint-toast-titles.ps1")
    Record "toast title lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-toast-titles.ps1") -SelfTest
    Record "toast title lint self-test (a title built with .arg, a full stop, a format of its own, a helper title with a stop: each found; marked calls, details, comments: not)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-design-exports.ps1 (shared with CI): a canvas a spec cites is a committed export under docs\design (RUY-1742).
function Test-DesignExports {
    Step "design export lint (every claude.ai canvas a spec cites has a docs/design folder and a README row, RUY-1742)"
    & (Join-Path $PSScriptRoot "lint-design-exports.ps1")
    Record "design export lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-design-exports.ps1") -SelfTest
    Record "design export lint self-test (a cited canvas without a row, a row without its folder, canvas.json or .dc.html, a folder without a row: each found)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-app-table.ps1 (shared with CI): per-app launch behaviour is one table (RUY-1050, ADR-043).
function Test-AppTable {
    Step "app table lint (the two retired per-app files stay gone: a per-app behaviour is a key in the apps table)"
    & (Join-Path $PSScriptRoot "lint-app-table.ps1")
    Record "app table lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-app-table.ps1") -SelfTest
    Record "app table lint self-test" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-private-state.ps1 (shared with CI): the PIN store is hidden from every other root unit (RUY-1130),
# and its owner runs as its own user without a capability and starts no program (ADR-049, RUY-1264).
function Test-PrivateState {
    Step "private state lint (every other root ruya-* unit hides /var/lib/ruyaos/profiles with InaccessiblePaths=; ruya-profiles runs as its own user and starts no program)"
    & (Join-Path $PSScriptRoot "lint-private-state.ps1") -SelfTest
    Record "private state lint (with its self-test)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-flatpak-global.ps1 (shared with CI): the console's global Flatpak override holds
# exactly the baseline's denies, tmpfiles links it into /var, no user override is read (ADR-048 A15, RUY-1456).
function Test-FlatpakGlobal {
    Step "Flatpak global override lint (the shipped file equals flatpak_global_denies; the tmpfiles link; FLATPAK_USER_DIR in user.conf.d)"
    & (Join-Path $PSScriptRoot "lint-flatpak-global.ps1") -SelfTest
    Record "Flatpak global override lint (with its self-test)" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-test-parts.ps1: scripts\test-parts.json, the map of what each part of `test`
# reads, is true (ADR-061, RUY-1997). The gates skip tests on its word, so the lint fails when it cannot decide.
function Test-TestParts {
    Step "test parts lint (every step in one part, every file and every read of a part in scripts\test-parts.json)"
    & (Join-Path $PSScriptRoot "lint-test-parts.ps1")
    $script:MapHolds = ($LASTEXITCODE -eq 0)
    Record "test parts lint" $script:MapHolds
    & (Join-Path $PSScriptRoot "lint-test-parts.ps1") -SelfTest
    $script:MapHolds = $script:MapHolds -and ($LASTEXITCODE -eq 0)
    Record "test parts lint self-test (each rule on a repository with one mistake; the parts a changed path touches)" ($LASTEXITCODE -eq 0)
}

# RUY-1969: lib-host-lock.ps1 with real second processes and a short fake body (never a real full run):
# two holders run one after the other, a waiter past its limit fails, a killed holder's mutex is taken over.
function Test-HostLock {
    Step "host lock self-check (two processes, a stand-in body)"
    $dir = Join-Path $Repo "output\host-lock-check"
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $log = Join-Path $dir "order.log"
    $child = Join-Path $dir "holder.ps1"
    Set-Content -LiteralPath $child -Encoding utf8 -Value @'
param($Lib, $Name, $Dir, $Log, $Tag, $HoldSec, $BeatSec = 15, $GoSec = 60)
$env:RUYA_LOCK_DIR = $Dir
. $Lib
$l = Enter-HostLock $Name "check.json" $Tag -Resource "the check lock" -BeatSec $BeatSec
Add-Content -LiteralPath $Log "$Tag start"
# "go": until the check says go, or $GoSec: a check that was killed says nothing (RUY-2055).
$held = [Diagnostics.Stopwatch]::StartNew()
if ($HoldSec -eq "go") { while (-not (Test-Path -LiteralPath "$Log.go") -and $held.Elapsed.TotalSeconds -lt $GoSec) { Start-Sleep -Milliseconds 100 } } else { Start-Sleep -Seconds $HoldSec }
Add-Content -LiteralPath $Log "$Tag end"
Exit-HostLock $l
'@
    $waiterScript = Join-Path $dir "waiter.ps1"
    Set-Content -LiteralPath $waiterScript -Encoding utf8 -Value @'
param($Lib, $Name, $Dir)
$env:RUYA_LOCK_DIR = $Dir
. $Lib
$null = Enter-HostLock $Name "check.json" "K" -Resource "the check lock" -NoteEverySec 1
'@
    $lib = Join-Path $PSScriptRoot "lib-host-lock.ps1"
    $name = "Local\RuyaOS-lockcheck-$([guid]::NewGuid().ToString('N'))"
    $oldDir = $env:RUYA_LOCK_DIR; $env:RUYA_LOCK_DIR = $dir
    $problems = @()
    $procs = @()
    function Start-Holder([string]$Tag, [string]$Hold) {
        Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-File", $child, $lib, $name, $dir, $log, $Tag, $Hold)
    }
    function Wait-LogLine([string]$Text, [int]$Sec) {
        $t = [Diagnostics.Stopwatch]::StartNew()
        while ($t.Elapsed.TotalSeconds -lt $Sec) {
            if ((Test-Path -LiteralPath $log) -and (@(Get-Content -LiteralPath $log) -contains $Text)) { return $true }
            Start-Sleep -Milliseconds 200
        }
        return $false
    }
    try {
        # 1. Two concurrent holders run one after the other.
        # A holds until B is in the queue.
        $a = Start-Holder "A" "go"; $procs += $a
        if (-not (Wait-LogLine "A start" 30)) { $problems += "the first holder never got the lock" }
        $b = Start-Holder "B" 0; $procs += $b
        $t = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath (Join-Path $dir "check.wait-B.$($b.Id).json")) -and $t.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
        Set-Content -LiteralPath "$log.go" -Value ""
        $null = $a.WaitForExit(60000); $null = $b.WaitForExit(60000)
        $order = (@(Get-Content -LiteralPath $log) -join ",")
        if ($order -ne "A start,A end,B start,B end") { $problems += "two holders overlapped or did not both run: $order" }
        # 2. A waiter past its limit fails and starts nothing; the holder is named from the info file.
        Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
        $h = Start-Holder "H" 120; $procs += $h
        if (-not (Wait-LogLine "H start" 30)) { $problems += "the holder for the timeout case never got the lock" }
        else {
            $says = Get-HostLockHolder (Join-Path $dir "check.json")
            if ($says -notmatch "held by H, pid $($h.Id)") { $problems += "the info file does not name the holder: $says" }
            $w = Enter-HostLock $name "check.json" "W" -TimeoutSec 2 -Resource "the check lock" 6>$null
            if ($w.State -ne "timeout") { $problems += "a waiter past its limit got '$($w.State)'" }
            # 3. The holder is killed: its mutex is abandoned and taken over. A waiter keeps its handle open (as a real
            #    one does while it waits), or the kernel frees the mutex with its last holder and there is nothing to take over.
            $waiting = New-Object System.Threading.Mutex($false, $name)
            Stop-Process -Id $h.Id -Force
            $null = $h.WaitForExit(30000)
            $t = Enter-HostLock $name "check.json" "T" -TimeoutSec 30 -Resource "the check lock" 6>$null
            if ($t.State -ne "held" -or -not $t.Abandoned) { $problems += "a dead holder's lock was not taken over (state $($t.State), abandoned $($t.Abandoned))" }
            Exit-HostLock $t
            $waiting.Dispose()
            if (Test-Path -LiteralPath (Join-Path $dir "check.json")) { $problems += "the info file stays after the release" }
        }
        # 4. A waiter that is told to give up does (the shots wait on a locked session).
        $h2 = Start-Holder "G" 120; $procs += $h2
        if (Wait-LogLine "G start" 30) {
            $g = Enter-HostLock $name "check.json" "W" -TimeoutSec 30 -GiveUp { $true } -Resource "the check lock" 6>$null
            if ($g.State -ne "gaveup") { $problems += "a waiter told to give up got '$($g.State)'" }
        if ($h2.HasExited) { $problems += "the holder for the give-up case ended early" } else {
        # 5. (RUY-1989) A waiter killed from outside leaves a wait record; the next run in that worktree says so once.
        #    Every wait that ends in code (the timeout of 2 above) leaves none. $h2 still holds the lock.
        if (@(Get-ChildItem -LiteralPath $dir -Filter "check.wait-W.*.json").Count -gt 0) { $problems += "a waiter that timed out left its wait record" }
        $k = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-File", $waiterScript, $lib, $name, $dir)
        $procs += $k
        $rec = Join-Path $dir "check.wait-K.$($k.Id).json"
        $t = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $rec) -and $t.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 200 }
        if (-not (Test-Path -LiteralPath $rec)) { $problems += "a waiting run wrote no wait record" }
        Stop-Process -Id $k.Id -Force
        $null = $k.WaitForExit(30000)
        $said = @(Show-HostLockWaitRecords "K")
        if ($said.Count -ne 1 -or $said[0] -notmatch "pid $($k.Id)\) was killed while waiting for the check lock") { $problems += "a killed waiter was not reported: $($said -join ' | ')" }
        if (Test-Path -LiteralPath $rec) { $problems += "the wait record of a killed waiter stays after it was reported" }
        if (@(Show-HostLockWaitRecords "K").Count -ne 0) { $problems += "a killed waiter was reported twice" }
        }
        } else { $problems += "the holder for the give-up case never got the lock" }
        # 5b. (RUY-2055) A holder whose check was killed never hears "go": it ends by itself.
        Remove-Item -LiteralPath "$log.go", $log -ErrorAction SilentlyContinue
        $alone = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-File", $child, $lib, "$name-alone", $dir, $log, "L", "go", 15, 1)
        $procs += $alone
        if (-not $alone.WaitForExit(30000)) { $problems += "a holder nobody released is still there" }
        elseif (@(Get-Content -LiteralPath $log) -notcontains "L end") { $problems += "a holder nobody released did not end by its deadline" }
        # 6. The gates' runner shows the wait lines live, keeps the rest, and reports the exit code.
        $stub = Join-Path $dir "stub-dev.ps1"
        Set-Content -LiteralPath $stub -Encoding utf8 -Value @'
param($Cmd)
Write-Host "    waiting for the full test of another worktree (held by X); waited 0 min so far"
Write-Host "some other line"
exit 3
'@
        $live = Invoke-DevTest $stub 6>$null
        if (-not $live.NotRun -or $live.Code -ne $HostLockNotRunExit -or $live.Text -notmatch "some other line") { $problems += "Invoke-DevTest did not report a lock timeout: NotRun $($live.NotRun), code $($live.Code)" }

        # RUY-2011: the queue. This process holds a new mutex while waiters arrive.
        if ($h2 -and -not $h2.HasExited) { Stop-Process -Id $h2.Id -Force; $null = $h2.WaitForExit(30000) }
        $name = "Local\RuyaOS-lockcheck-$([guid]::NewGuid().ToString('N'))"
        Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
        # Starts a waiter and returns once its wait record says it is in the queue.
        function Start-Waiter([string]$Tag, [int]$Beat = 15) {
            $p = Start-Process powershell.exe -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $dir "$Tag.out") `
                -ArgumentList @("-NoProfile", "-File", $child, $lib, $name, $dir, $log, $Tag, 0, $Beat)
            $null = $p.Handle
            if (-not (Wait-Until { Test-Path -LiteralPath (Join-Path $dir "check.wait-$Tag.$($p.Id).json") })) { $script:lockProblems += "waiter $Tag wrote no wait record" }
            return $p
        }
        function Wait-Until([scriptblock]$Done, [int]$Sec = 60) {
            $t = [Diagnostics.Stopwatch]::StartNew()
            while ($t.Elapsed.TotalSeconds -lt $Sec) { if (& $Done) { return $true }; Start-Sleep -Milliseconds 100 }
            return $false
        }
        $script:lockProblems = @()
        # 7. Waiters get the lock in the order they arrived; one killed in the middle blocks nobody, and its record
        #    stays for Show-HostLockWaitRecords. The wait line says the position and who is ahead.
        $held = Enter-HostLock $name "check.json" "P" -TimeoutSec 30 -Resource "the check lock" 6>$null
        $q = @{}
        foreach ($tag in "W1", "W2", "W3", "W4") { $q[$tag] = Start-Waiter $tag; $procs += $q[$tag] }
        $line = "position 4 in the queue \(behind W1, pid $($q.W1.Id) and W2, pid $($q.W2.Id) and W3, pid $($q.W3.Id); held by P, pid $PID"
        if (-not (Wait-Until { "$(Get-Content -Raw -LiteralPath (Join-Path $dir 'W4.out') -ErrorAction SilentlyContinue)" -match $line })) {
            $problems += "the wait line does not say the position and who is ahead: $(Get-Content -Raw -LiteralPath (Join-Path $dir 'W4.out'))"
        }
        Stop-Process -Id $q.W2.Id -Force; $null = $q.W2.WaitForExit(30000)
        Exit-HostLock $held
        foreach ($tag in "W1", "W3", "W4") { if (-not $q[$tag].WaitForExit(60000)) { $problems += "waiter $tag never got the lock" } }
        $order = (@(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue) -match " start$") -join ","
        if ($order -ne "W1 start,W3 start,W4 start") { $problems += "waiters did not get the lock in arrival order: $order" }
        if (-not (Test-Path -LiteralPath (Join-Path $dir "check.wait-W2.$($q.W2.Id).json"))) { $problems += "the queue deleted a killed waiter's record" }
        $null = Show-HostLockWaitRecords "W2" 6>$null
        # 8. On a free lock, a live earlier waiter is not passed, not even without waiting (TimeoutSec 0,
        #    free-space.ps1); a record that is stale, of a reused pid, later or unreadable is ahead of nobody.
        $sleeper = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList @("-NoProfile", "-Command", "Start-Sleep -Seconds 600"); $procs += $sleeper
        $started = $sleeper.StartTime.ToUniversalTime().Ticks
        $fake = Join-Path $dir "check.wait-F.$($sleeper.Id).json"
        $cases = @(
            @{ What = "a live earlier waiter"; Arrival = -60; Last = 0; Start = 0; Want = "timeout" }
            @{ What = "a waiter that stopped updating its record"; Arrival = -900; Last = -600; Start = 0; Want = "held" }
            @{ What = "a record of an earlier process with the same pid"; Arrival = -60; Last = 0; Start = -1; Want = "held" }
            @{ What = "a waiter that arrived later"; Arrival = 600; Last = 0; Start = 0; Want = "held" }
            @{ What = "an unreadable record"; Want = "held" }
        )
        foreach ($c in $cases) {
            if ($c.ContainsKey("Arrival")) {
                $null = Write-JsonFile $fake @{ pid = $sleeper.Id; processStart = $started + $c.Start; arrival = [DateTime]::UtcNow.AddSeconds($c.Arrival).Ticks
                                                          worktree = "F"; last = (Get-Date).AddSeconds($c.Last).ToString("o") }
            } else { [IO.File]::WriteAllText($fake, "{ half a rec") }
            $said = (& { $script:lockCase = Enter-HostLock $name "check.json" "Z" -TimeoutSec 0 -Resource "the check lock" } 6>&1 | Out-String)
            if ($script:lockCase.State -ne $c.Want) { $problems += "$($c.What): got '$($script:lockCase.State)', want '$($c.Want)'" }
            if ($c.Want -eq "timeout" -and $said -notmatch "behind F, pid $($sleeper.Id)") { $problems += "a give-up behind a waiter does not name it: $said" }
            Exit-HostLock $script:lockCase
        }
        Remove-Item -LiteralPath $fake -ErrorAction SilentlyContinue
        # 9. A lock folder that cannot be written leaves the plain mutex.
        $env:RUYA_LOCK_DIR = $child          # a file, so no folder
        $plain = Enter-HostLock $name "check.json" "Z" -TimeoutSec 5 -Resource "the check lock" 6>$null
        if ($plain.State -ne "held") { $problems += "an unwritable lock folder did not fall back to the mutex: $($plain.State)" }
        Exit-HostLock $plain
        $env:RUYA_LOCK_DIR = $dir
        # 10. A waiter refreshes `last` while it waits.
        $held = Enter-HostLock $name "check.json" "P" -TimeoutSec 30 -Resource "the check lock" 6>$null
        $b = Start-Waiter "B" 1; $procs += $b
        $rec = Join-Path $dir "check.wait-B.$($b.Id).json"
        function Read-Last { try { "$((Get-Content -Raw -LiteralPath $rec -ErrorAction Stop | ConvertFrom-Json).last)" } catch { "" } }
        $first = Read-Last
        if (-not (Wait-Until { $now = Read-Last; $now -and $now -ne $first } 30)) { $problems += "a waiter did not refresh its record" }
        Exit-HostLock $held
        if (-not $b.WaitForExit(60000)) { $problems += "waiter B never got the lock" }
        # 11. dev.ps1 test itself, side by side: each case has its own mutex (this process holds it), lock folder and
        #     scratch tree (RUYA_FULLTEST_TREE_REPO). One that gets the lock ends in the hook's refusal (exit 4:
        #     never a test); everything else is NOT RUN with exit 3. A case: Arrange before the child starts, Move
        #     once it waits, Release says when the lock may be let go, After looks at what is left.
        function T { & $Git -C $c.Tree -c user.name=check -c user.email=check@example.org -c core.autocrlf=false @args 2>&1 | Out-Null }
        function Short { "$(& $Git -C $c.Tree rev-parse HEAD)".Substring(0, 8) }
        function Write-Code([string]$Text) { Set-Content -LiteralPath (Join-Path $c.Tree "code.txt") -Value $Text }
        # Spoils a file of the scratch repository (config: every git read fails; index: only status).
        function Break-Tree([string]$File) {
            $c.Broken = Join-Path $c.Tree ".git\$File"
            $c.Bytes = [IO.File]::ReadAllBytes($c.Broken)
            [IO.File]::WriteAllText($c.Broken, "[broken")
        }
        function Get-Index { [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $c.Tree ".git\index"))) }
        function Count-Notes { [regex]::Matches("$(Get-Content -Raw -LiteralPath $c.Out -ErrorAction SilentlyContinue)", "waiting for the full test").Count }
        $left = { param($c) $c.Process.HasExited }
        $notRead = "when it got the full-test lock"
        $cases = @(
            @{ Tag = "timeout"; Wait = 3; Release = $left; Code = 3; Text = "(?m)^NOT RUN: waited \d+ min for the full-test lock" }
            @{ Tag = "moved"; Note = 1; Release = $left; Code = 3; Text = "(?!)"
               Move = { param($c) $old = Short; Write-Code "two"; T commit -q -am two
                        $c.Text = "(?m)^NOT RUN: the tree changed while it waited for the full-test lock \($old -> $(Short)\)" } }
            # The same bytes written again are no change, and the look does not rewrite the index for them.
            @{ Tag = "same"; Code = 4; Text = "self-check hook"
               Arrange = { param($c) Write-Code "dirty"; T status; $c.Index = Get-Index }
               Move = { param($c) Write-Code "dirty"; (Get-Item -LiteralPath (Join-Path $c.Tree "base.txt")).LastWriteTime = (Get-Date).AddMinutes(-5) }
               After = { param($c) if ((Get-Index) -cne $c.Index) { "the look at the tree rewrote its index" } } }
            @{ Tag = "edited"; Code = 3; Text = "(?!)"
               Arrange = { param($c) Write-Code "dirty" }
               Move = { param($c) Write-Code "dirty, then edited"; $c.Text = "(?m)^NOT RUN: the tree changed .*with uncommitted changes -> $(Short) with uncommitted changes" } }
            # A changed file that somebody is writing (the run's own redirected log) is read, on a free lock.
            @{ Tag = "writer"; Free = $true; Code = 4; Text = "self-check hook"
               Arrange = { param($c) Write-Code "dirty"; $c.Held = [IO.File]::Open((Join-Path $c.Tree "code.txt"), "Open", "Write", "Read") } }
            # A tree that cannot be read: at once before queueing ...
            @{ Tag = "before"; Wait = 5; Release = $left; Code = 3; Text = "(?m)^NOT RUN: git could not read the tree \("
               Arrange = { param($c) Break-Tree "config" } }
            # ... no verdict at a look while it waits (it stays through two more notes) ...
            @{ Tag = "blind"; Note = 1; Code = 4; Text = "self-check hook"
               Move = { param($c) Break-Tree "config"; $c.Notes = (Count-Notes) + 3 }
               Release = { param($c)
                   if (-not $c.Process.HasExited -and (Count-Notes) -lt $c.Notes) { return $false }
                   if ($c.Process.HasExited) { $script:lockProblems += "a failed look while waiting took the run out of the queue" }
                   [IO.File]::WriteAllBytes($c.Broken, $c.Bytes); return $true } }
            # ... and nothing tested when the lock is obtained: a failed look, a failed status alone, a file held shut.
            @{ Tag = "unread-config"; Code = 3; Text = "(?m)^NOT RUN: git could not read the tree .*$notRead"
               Move = { param($c) Break-Tree "config" } }
            @{ Tag = "unread-index"; Code = 3; Text = "(?m)^NOT RUN: git could not read the tree .*$notRead"
               Move = { param($c) Set-Content -LiteralPath (Join-Path $c.Tree "new.txt") -Value "added"; Break-Tree "index" } }
            @{ Tag = "shut"; Code = 3; Text = "(?m)^NOT RUN: cannot open .*code\.txt to compare it $notRead"
               Arrange = { param($c) Write-Code "dirty" }
               Move = { param($c) $c.Held = [IO.File]::Open((Join-Path $c.Tree "code.txt"), "Open", "ReadWrite", "None") } }
        )
        $c = @{ Tree = Join-Path $dir "tree" }
        New-Item -ItemType Directory -Force -Path $c.Tree | Out-Null
        T init -q
        Write-Code "one"
        Set-Content -LiteralPath (Join-Path $c.Tree "base.txt") -Value "base"
        T add -A; T commit -q -m base
        $template = $c.Tree
        $script:lockProcs = @()
        try {
            foreach ($c in $cases) {
                $at = Join-Path $dir "case-$($c.Tag)"
                New-Item -ItemType Directory -Force -Path $at | Out-Null
                Copy-Item -LiteralPath $template -Destination (Join-Path $at "tree") -Recurse -Force
                $c.Tree = Join-Path $at "tree"; $c.Out = Join-Path $at "out.txt"
                $env:RUYA_LOCK_DIR = $at
                $env:RUYA_FULLTEST_MUTEX = "$name-$($c.Tag)"; $env:RUYA_FULLTEST_TREE_REPO = $c.Tree
                if (-not $c.Free) { $c.Lock = Enter-HostLock $env:RUYA_FULLTEST_MUTEX "check.json" "P" -TimeoutSec 30 -Resource "the check lock" 6>$null }
                if ($c.Arrange) { & $c.Arrange $c }
                # A case's own limit is past the deadline below: a run that should leave the queue and does not is a failure,
                # not a late timeout with the same message.
                if ($c.Wait) { $env:RUYA_FULLTEST_WAIT_SEC = "$($c.Wait)" } else { $env:RUYA_FULLTEST_WAIT_SEC = "600" }
                if ($c.Note) { $env:RUYA_FULLTEST_NOTE_SEC = "$($c.Note)" } else { Remove-Item Env:\RUYA_FULLTEST_NOTE_SEC -ErrorAction SilentlyContinue }
                $c.Process = Start-Process powershell.exe -PassThru -WindowStyle Hidden -RedirectStandardOutput $c.Out `
                    -ArgumentList @("-NoProfile", "-File", "`"$(Join-Path $PSScriptRoot 'dev.ps1')`"", "test")
                $null = $c.Process.Handle
                $script:lockProcs += $c.Process
            }
            $env:RUYA_LOCK_DIR = $dir
            $t = [Diagnostics.Stopwatch]::StartNew()
            $pending = $cases
            while ($pending.Count -gt 0 -and $t.Elapsed.TotalSeconds -lt 90) {
                foreach ($c in $pending) {
                    # Its wait line, not its record: the record is there before the first try of the mutex, and a
                    # release in between would hand it a free lock (no wait, so no look at the tree).
                    if (-not $c.Waits -and $c.Lock -and ($c.Process.HasExited -or (Count-Notes) -gt 0)) {
                        $c.Waits = $true
                        if ($c.Move) { & $c.Move $c }
                    }
                    if ($c.Waits -and $c.Lock -and ((-not $c.Release) -or (& $c.Release $c))) { Exit-HostLock $c.Lock; $c.Lock = $null }
                }
                $pending = @($pending | Where-Object { $_.Lock -or -not $_.Process.HasExited })
                Start-Sleep -Milliseconds 100
            }
            foreach ($c in $cases) {
                $said = "$(Get-Content -Raw -LiteralPath $c.Out -ErrorAction SilentlyContinue)"
                if ($c.Held) { $c.Held.Dispose() }
                if (-not $c.Process.HasExited) { $problems += "$($c.Tag): dev.ps1 test did not end: $said"; continue }
                if ($c.Process.ExitCode -ne $c.Code -or $said -notmatch $c.Text -or $said -match "FAILED:|ALL GREEN") {
                    $problems += "$($c.Tag): exit $($c.Process.ExitCode), want $($c.Code) and '$($c.Text)': $said"
                }
                if ($c.After) { $problems += & $c.After $c }
            }
        } finally {
            foreach ($c in $cases) { if ($c.Lock) { Exit-HostLock $c.Lock } }
            $procs += $script:lockProcs
            $env:RUYA_LOCK_DIR = $dir
            Remove-Item Env:\RUYA_FULLTEST_MUTEX, Env:\RUYA_FULLTEST_WAIT_SEC, Env:\RUYA_FULLTEST_TREE_REPO, Env:\RUYA_FULLTEST_NOTE_SEC -ErrorAction SilentlyContinue
        }
        $problems += $script:lockProblems
    } finally {
        foreach ($p in $procs) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
        $env:RUYA_LOCK_DIR = $oldDir
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "host lock self-check (two holders run one after the other, a wait over its limit fails, a killed holder's lock is taken over, a waiter can give up, a killed waiter is reported, a lock timeout is NOT RUN with exit 3, waiters are served in arrival order, a dead or stale one is skipped, a queued test whose tree moved or cannot be read is NOT RUN, RUY-1969/1989/2011)" (-not $problems)
}

# RUY-1981, RUY-1998: what proves a tree. The marker: the same tree on another commit is proved, any other tree is not; a
# dirty tree writes none; a train reuses a run only for a tree equal to one tested tree. The parts (ADR-061), on the
# real scripts\test-parts.json: which of them a change makes run again, and which records count. Real git, in a scratch repository.
function Test-GreenMarker {
    Step "green marker self-check (the same tree; the parts a change runs again; which records count)"
    $dir = Join-Path $Repo "output\green-marker-check"
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Join-Path $dir "scripts") | Out-Null
    function G { & $Git -C $dir -c user.name=check -c user.email=check@example.org -c core.autocrlf=false @args 2>&1 | Out-Null }
    function Get-Id([string]$Rev) { return "$(& $Git -C $dir rev-parse $Rev)".Trim() }
    function Expect([string]$Name, $Proof, $Mode) {
        if ($Proof.Mode -ne $Mode) { $script:gmProblems += "$Name : mode '$($Proof.Mode)', wanted '$Mode' ($($Proof.Why))" }
    }
    # A file of the scratch repository with new content, committed; the case puts HEAD back.
    function Save-Change([string]$Path) {
        $file = Join-Path $dir $Path
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
        Add-Content -LiteralPath $file -Value "changed"
        G add -A; G commit -q -m $Path
    }
    $script:gmProblems = @()
    $utf8 = New-Object Text.UTF8Encoding($false)
    Push-Location $dir   # Read-GreenMarker asks the git of the current directory, as the gates do on main
    try {
        G init -q
        $mapFile = Join-Path $dir "scripts\test-parts.json"
        $mapText = [IO.File]::ReadAllText((Join-Path $Repo $TestPartsFile))
        [IO.File]::WriteAllText($mapFile, $mapText, $utf8)
        Save-Change "services\x.rs"
        $stamps = @{ "a.txt" = "1 1" }
        $state = [pscustomobject]@{ Head = (Get-Id HEAD); Tree = (Get-Id "HEAD^{tree}"); Clean = $true; Problem = ""; Stamps = $stamps }
        $mk = Join-Path $dir ".git\marker.txt"
        # A dirty tree, or a moved HEAD, writes no marker.
        $dirty = [pscustomobject]@{ Head = $state.Head; Tree = $state.Tree; Clean = $false; Problem = ""; Stamps = $stamps }
        $moved = [pscustomobject]@{ Head = "0" * 40; Tree = $state.Tree; Clean = $true; Problem = ""; Stamps = $stamps }
        $unread = [pscustomobject]@{ Head = $state.Head; Tree = $state.Tree; Clean = $true; Problem = "cannot open a file"; Stamps = $stamps }
        $blind = [pscustomobject]@{ Head = $state.Head; Tree = $state.Tree; Clean = $true; Problem = ""; Stamps = $null }
        foreach ($pair in @($dirty, $dirty), @($dirty, $state), @($state, $dirty), @($state, $moved), @($state, $unread), @($unread, $state), @($state, $blind), @($blind, $state)) { Write-GreenMarker $pair[0] $pair[1] $mk 6>$null }
        if (Test-Path -LiteralPath $mk) { $script:gmProblems += "a dirty, moved or unread tree wrote a marker" }
        Write-GreenMarker $state $state $mk 6>$null
        if (-not (Test-Path -LiteralPath $mk) -or ((Get-Content -LiteralPath $mk) -notcontains "tree $($state.Tree)")) { $script:gmProblems += "the marker does not record the tree" }
        Expect "the tested commit itself" (Read-GreenMarker -Marker $mk -Head $state.Head -Git $Git) "same"
        # Another commit with the same tree (a merge or rebase that added nothing).
        G commit -q --allow-empty -m same-tree
        $h1 = Get-Id HEAD
        Expect "same tree, new commit" (Read-GreenMarker -Marker $mk -Head $h1 -Git $Git) "same"
        # What a marker holds decides whether it proves anything: a line of its text, or none.
        $now = (Get-Date).ToUniversalTime()
        $good = Format-GreenMarker $state.Head $state.Tree (Format-Stamp $now)
        $part = { param($hours) [pscustomobject]@{ Part = "rust"; Tree = $state.Tree; Time = $now.AddHours($hours) } }
        $texts = [ordered]@{
            "as written" = @($good, "same")
            "without a tree line" = @(($good -replace 'tree .*\n', ''), $null)
            "without a time line (cut off)" = @(($good -replace 'time .*\n', ''), $null)
            "over 24 hours old" = @((Format-GreenMarker $state.Head $state.Tree (Format-Stamp $now.AddHours(-24.1))), $null)
            "a line of another form" = @("${good}reused rust`n", $null)
            "with a part reused from 23 hours ago" = @((Format-GreenMarker $state.Head $state.Tree (Format-Stamp $now) @(& $part -23)), "same")
            "with a part reused from 25 hours ago" = @((Format-GreenMarker $state.Head $state.Tree (Format-Stamp $now) @((& $part -1), (& $part -25))), $null)
            "with a part reused from the future" = @((Format-GreenMarker $state.Head $state.Tree (Format-Stamp $now) @(& $part 1)), $null)
        }
        $mt = Join-Path $dir ".git\text.txt"
        foreach ($k in $texts.Keys) {
            [IO.File]::WriteAllText($mt, $texts[$k][0], $utf8)
            Expect "a marker $k" (Read-GreenMarker -Marker $mt -Head $h1 -Git $Git) $texts[$k][1]
        }
        # A part that was 23.9 hours old when a gate's run began is fine for that run, however long it took.
        [IO.File]::WriteAllText($mt, (Format-GreenMarker $h1 $state.Tree (Format-Stamp $now) @(& $part -24.2)), $utf8)
        $run = [pscustomobject]@{ Started = $now.AddHours(-0.5); Code = 0; Text = "ALL GREEN (test)" }
        $gaps = @(Get-RunGaps -Run $run -Marker $mt -Head $h1 -Git $Git)
        if ($gaps) { $script:gmProblems += "a run that outlived a reused part's 24 hours: $gaps" }
        # Another tree is never proved by a marker, not even when only a doc changed.
        Save-Change "docs\LEAD.md"
        $h2 = Get-Id HEAD
        Expect "docs only" (Read-GreenMarker -Marker $mk -Head $h2 -Git $Git) $null
        # A train: the merged tree must equal one tested tree.
        $other = Join-Path $dir ".git\other.txt"
        [IO.File]::WriteAllText($other, (Format-GreenMarker $h2 (Get-Id "$h2^{tree}") (Format-Stamp $now)), $utf8)
        Expect "train, head equals the second tested tree" (Select-GreenProof -Marker @($mk, $other) -Head $h2 -Git $Git) "same"
        Save-Change "code.txt"
        Expect "train, head equals neither tested tree" (Select-GreenProof -Marker @($mk, $other, (Join-Path $dir "missing.txt")) -Head (Get-Id HEAD) -Git $Git) $null

        # ---- the parts: a green run of everything on $state, then one change.
        G reset -q --hard $h1
        $file = Join-Path $dir ".git\green-parts.json"
        $hash = "a" * 64
        $script:gmStates = @{}          # state name -> hash, for the cases where a tool changed or cannot be read
        $stateOf = { param($names) if ($script:gmStates.ContainsKey("$names")) { $script:gmStates["$names"] } else { "a" * 64 } }
        function Rec([string]$Part, $Hours = -1, [bool]$Green = $true, [string]$Tree = $state.Tree, [string]$State = ("a" * 64)) {
            return @{ part = $Part; tree = $Tree; time = (Format-Stamp $now.AddHours($Hours)); state = $State; green = $Green }
        }
        function Get-Text($Records) { return (@{ version = 1; records = @($Records) } | ConvertTo-Json -Depth 4) }
        # The parts that run, for HEAD and the text of a records file ("" = no file): "rust,vmlint", or "no plan".
        function Get-Runs([string]$Text, [switch]$Full) {
            if ($Text) { [IO.File]::WriteAllText($file, $Text, $utf8) } else { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
            $plan = Get-PartPlan -Root $dir -Git $Git -Tree (Get-Id "HEAD^{tree}") -Reads (Read-PartRecords $file) -Full:$Full -StateOf $stateOf
            if (-not $plan) { return "no plan" }
            return (@($plan.Values | Where-Object { $_.Run } | ForEach-Object { $_.Part }) -join ",")
        }
        function Want([string]$Name, [string]$Runs, [string]$Got) { if ($Got -cne $Runs) { $script:gmProblems += "$Name : runs '$Got', wanted '$Runs'" } }
        $all = "rust,qt,vmlint"
        $three = @((Rec rust), (Rec qt), (Rec vmlint))
        $green = Get-Text $three
        foreach ($change in @(@("services\y.rs", "rust,vmlint"), @("shell\x.cpp", "qt"), @("shell\kit\x.cpp", "qt"), @("shell\art\pads\x.svg", "rust,qt"), @("api\x.xml", $all),
            @("scripts\dev.ps1", $all), @("scripts\lib-test-parts.ps1", $all), @("scripts\test-parts.json.x", $all), @("scripts\vm-x-check.sh", "vmlint"), @("docs\LEAD.md", ""),
            @("docs\specs\03-services-and-apps.md", "rust"), @("docs\specs\04-design-system.md", "qt"), @("docs\image-packages.md", "vmlint"), @("nobody\knows.txt", $all))) {
            if ($change[0] -eq "scripts\test-parts.json.x") { [IO.File]::WriteAllText($mapFile, $mapText + "`n", $utf8); G commit -q -am map } else { Save-Change $change[0] }
            Want "a change of $($change[0])" $change[1] (Get-Runs $green)
            G reset -q --hard $h1
        }
        # HEAD has no map, or no valid one: no plan, so every part runs and nothing is recorded.
        foreach ($broken in @("", "{ not json", $mapText.Replace('"version": 1', '"version": 2'))) {
            if ($broken) { [IO.File]::WriteAllText($mapFile, $broken, $utf8) } else { Remove-Item -LiteralPath $mapFile }
            G commit -q -am broken-map
            Want "the map is '$($broken.Substring(0, [Math]::Min(20, $broken.Length)))'" "no plan" (Get-Runs (Get-Text @((Rec rust -1 $true (Get-Id "HEAD^{tree}")))))
            G reset -q --hard $h1
        }
        # ---- which records count, for HEAD's own tree. Two parts stay green: rust is the one the case is about.
        $rest = @((Rec qt), (Rec vmlint))
        $far = "b" * 40          # a tree this repository does not have
        Save-Change "services\z.rs"; $rustTree = Get-Id "HEAD^{tree}"; G reset -q --hard $h1
        Save-Change "shell\z.cpp"; $qtTree = Get-Id "HEAD^{tree}"; G reset -q --hard $h1
        $cases = [ordered]@{
            "all green" = @("", @(Rec rust))
            "no record" = @("rust", @())
            "a 25 h record" = @("rust", @(Rec rust -25))
            "a 23 h record" = @("", @(Rec rust -23))
            "a record from the future" = @("rust", @(Rec rust 1))
            "a green tree git does not have" = @("rust", @(Rec rust -1 $true $far))
            "the record of other tools" = @("rust", @(Rec rust -1 $true $state.Tree ("c" * 64)))
            "green on another tree with the same inputs" = @("", @(Rec rust -1 $true $qtTree))
            "green on another tree with other inputs" = @("rust", @(Rec rust -1 $true $rustTree))
            "green, later red on this tree" = @("rust", @((Rec rust -2 $true $qtTree), (Rec rust -1 $false)))
            "green, later red on another tree with the same inputs" = @("rust", @((Rec rust -2), (Rec rust -1 $false $qtTree)))
            "green, later red on a tree git does not have" = @("rust", @((Rec rust -2), (Rec rust -1 $false $far)))
            "green, later red with other tools" = @("rust", @((Rec rust -2 $true $qtTree), (Rec rust -1 $false $state.Tree "")))
            "green and red in the same second" = @("rust", @((Rec rust -1), (Rec rust -1 $false $qtTree)))
            "green, later red on other inputs" = @("", @((Rec rust -2), (Rec rust -1 $false $rustTree)))
            "red, later green" = @("", @((Rec rust -2 $false $qtTree), (Rec rust -1)))
            "a newer green on other inputs, an older one on these" = @("", @((Rec rust -1 $true $rustTree), (Rec rust -2)))
            "another part's name in other letters" = @("rust", @(Rec Rust))
        }
        foreach ($k in $cases.Keys) { Want $k $cases[$k][0] (Get-Runs (Get-Text (@($cases[$k][1]) + $rest))) }
        Want "-Full" $all (Get-Runs $green -Full)
        Want "no records file" $all (Get-Runs "")
        $script:gmStates = @{ "wsl" = ""; "rust" = "d" * 64 }
        Want "WSL's state cannot be read, rust's tools changed" "rust,vmlint" (Get-Runs $green)
        $script:gmStates = @{}
        # A file that is not whole, or of another form, proves nothing at all: the bad entry could have been a red one.
        $bad = [ordered]@{ "cut off" = $green.Substring(0, $green.Length - 20); "not JSON" = "green"; "a bare list" = "[]"; "no records" = '{"version":1}'
            "version 2" = $green -replace '"version":\s*1', '"version":2'; "version '1'" = $green -replace '"version":\s*1', '"version":"1"'; "no version" = $green -replace '"version":\s*1,?', '' }
        foreach ($edit in @(@("no green field", { param($r) $r.Remove("green") }), @("green as text", { param($r) $r.green = "true" }), @("a short tree", { param($r) $r.tree = $r.tree.Substring(0, 10) }),
            @("no state", { param($r) $r.state = "" }), @("no part", { param($r) $r.part = "" }), @("a time of another form", { param($r) $r.time = "2026-12-22" }))) {
            $spoiled = Rec qt; & $edit[1] $spoiled
            $bad["one record with $($edit[0])"] = Get-Text ($three + $spoiled)
        }
        foreach ($k in $bad.Keys) { Want "a records file: $k" $all (Get-Runs $bad[$k]) }
        # ---- a train: any worktree's record that matches; one file that cannot be read spoils it all.
        $trees = @(foreach ($n in "a", "b", "c") { $t = Join-Path $dir ".git\$n"; New-Item -ItemType Directory -Force -Path (Join-Path $t "output") | Out-Null; $t })
        [IO.File]::WriteAllText((Get-PartRecordsPath $trees[0]), (Get-Text @((Rec rust -2), (Rec vmlint -3 $true $rustTree))), $utf8)
        [IO.File]::WriteAllText((Get-PartRecordsPath $trees[1]), (Get-Text @((Rec rust -1 $true $rustTree), (Rec qt -2 $true $rustTree))), $utf8)
        $train = Merge-PartRecords -Root $trees[2] -Worktrees $trees[0], $trees[1], (Join-Path $dir "gone")
        if (Test-Path -LiteralPath (Get-PartRecordsPath $trees[2])) { $script:gmProblems += "a merge without -Write wrote the records" }
        $null = Merge-PartRecords -Root $trees[2] -Worktrees $trees[0], $trees[1] -Write
        foreach ($reads in @($train, (Read-PartRecords (Get-PartRecordsPath $trees[2])))) {
            $plan = Get-PartPlan -Root $dir -Git $Git -Tree $state.Tree -Reads $reads -StateOf $stateOf
            Want "a train" "vmlint" (@($plan.Values | Where-Object { $_.Run } | ForEach-Object { $_.Part }) -join ",")
            if ($plan["rust"].Record.Tree -ne $state.Tree -or $plan["qt"].Record.Tree -ne $rustTree) { $script:gmProblems += "a train reuses the wrong records" }
        }
        # Two worktrees with the same tree and the same second: the red one counts, in whatever order they come.
        [IO.File]::WriteAllText((Get-PartRecordsPath $trees[1]), (Get-Text @(Rec rust -2 $false)), $utf8)
        foreach ($order in @($trees[0], $trees[1]), @($trees[1], $trees[0])) {
            $plan = Get-PartPlan -Root $dir -Git $Git -Tree $state.Tree -Reads (Join-PartRecords @($order | ForEach-Object { Read-PartRecords (Get-PartRecordsPath $_) })) -StateOf $stateOf
            if (-not $plan["rust"].Run) { $script:gmProblems += "green and red on one tree in the same second, from two worktrees: reused" }
        }
        [IO.File]::WriteAllText((Get-PartRecordsPath $trees[1]), "{ half", $utf8)
        $train = Merge-PartRecords -Root $trees[2] -Worktrees $trees[0], $trees[1] -Write
        if (-not $train.Problem -or $train.Records -or (Read-PartRecords (Get-PartRecordsPath $trees[2])).Records) { $script:gmProblems += "a train with a records file that cannot be read keeps records" }
        # ---- a verdict replaces the one on the same tree, whatever their times, and leaves the others under 24 h.
        [IO.File]::WriteAllText($file, (Get-Text @((Rec rust 2), (Rec qt -2), (Rec rust -3 $true $qtTree), (Rec vmlint -30))), $utf8)
        Set-PartVerdicts $file @([pscustomobject]@{ Part = "rust"; Tree = $state.Tree; State = $hash; Green = $false })
        $left = (@((Read-PartRecords $file).Records | ForEach-Object { "$($_.Part) $($_.Tree.Substring(0, 6)) $($_.Green)" }) | Sort-Object) -join ","
        $wantLeft = (@("rust $($state.Tree.Substring(0, 6)) False", "qt $($state.Tree.Substring(0, 6)) True", "rust $($qtTree.Substring(0, 6)) True") | Sort-Object) -join ","
        if ($left -ne $wantLeft) { $script:gmProblems += "the records after a verdict: $left, wanted $wantLeft" }

        # ---- RUY-2176: another program has the file open. $release says when it lets go: in the first wait between two
        # tries, or never; no clock decides (RUY-2286): the time limit is out of reach, and when it never lets go, the
        # first wait ends the trying (-Scope 1 is Invoke-FileTries' own). A write that could not replace the file is what
        # the next read finds.
        $script:waits = 0
        function Start-Sleep([int]$Milliseconds) { $script:waits++; if ($release) { $holder.Dispose() } else { Set-Variable PartRecordsTrySec 0 -Scope 1 } }
        # A first try slower than any short time limit (a busy PC) is still followed by a wait.
        $release = $false; $PartRecordsTrySec = 60; $script:slow = 0
        try { Invoke-FileTries { if (-not $script:slow++) { [Threading.Thread]::Sleep(200) }; throw "held" } } catch { }
        if ($script:waits -ne 1) { $script:gmProblems += "a slow first try on a file held all the time: $($script:waits) waits, wanted 1" }
        $red = @([pscustomobject]@{ Part = "rust"; Tree = $state.Tree; State = $hash; Green = $false })
        foreach ($c in @("write", $true, "Read"), @("read", $true, "None"), @("write", $false, "Read"), @("read", $false, "None")) {
            $does, $release, $share = $c
            $what = "a $does while the file is held $(if ($release) { 'for a moment' } else { 'all the time' })"
            [IO.File]::WriteAllText($file, (Get-Text @((Rec rust -1), (Rec qt -2))), $utf8)
            $script:waits = 0
            $holder = [IO.File]::Open($file, "Open", "Read", $share)
            try {
                if ($does -eq "write") { Set-PartVerdicts $file $red 6>$null }
                $reads = Read-PartRecords $file
            } catch { $script:gmProblems += "${what}: $_"; continue } finally { $holder.Dispose() }
            $got = "$($script:waits -gt 0) $([bool]$reads.Problem) " + ((@($reads.Records | ForEach-Object { "$($_.Part) $($_.Green)" }) | Sort-Object) -join ",")
            $want = "True " + $(if ($does -eq "write") { "False qt True,rust False" } elseif ($release) { "False qt True,rust True" } else { "True " })
            if ($got -ne $want) { $script:gmProblems += "${what}: $got, wanted $want" }
            if ($release -and (Test-Path -LiteralPath (Get-JsonTemp $file))) { $script:gmProblems += "${what}: the file beside it is still there" }
            if ($does -eq "write" -and -not $release) {
                # The next write puts everything in place; a text that is cut off beside it hides nothing.
                Set-PartVerdicts $file @([pscustomobject]@{ Part = "vmlint"; Tree = $state.Tree; State = $hash; Green = $true })
                $left = (@((ConvertFrom-PartRecords ([IO.File]::ReadAllText($file))) | ForEach-Object { "$($_.Part) $($_.Green)" }) | Sort-Object) -join ","
                if ($left -ne "qt True,rust False,vmlint True" -or (Test-Path -LiteralPath (Get-JsonTemp $file))) { $script:gmProblems += "the write after ${what}: $left" }
                [IO.File]::WriteAllText((Get-JsonTemp $file), "{ half", $utf8)
                if (-not (Read-PartRecords $file).Problem) { $script:gmProblems += "a half text beside the records is no problem" }
                Remove-Item -LiteralPath (Get-JsonTemp $file)
            }
        }
        # An older green text beside it that cannot be written over is not the red one: the caller must know.
        foreach ($f in $file, (Get-JsonTemp $file)) { [IO.File]::WriteAllText($f, (Get-Text @(Rec rust -1)), $utf8) }
        $release = $false
        $holder = [IO.File]::Open((Get-JsonTemp $file), "Open", "Read", "Read")
        try { Set-PartVerdicts $file $red 6>$null; $script:gmProblems += "a red verdict that an older green text beside the records hides is no error" } catch { } finally { $holder.Dispose() }
        Remove-Item -LiteralPath (Get-JsonTemp $file)
        # Nowhere to write at all: the caller must know.
        New-Item -ItemType Directory -Path (Get-JsonTemp $file) | Out-Null
        try { Write-PartRecords $file @(); $script:gmProblems += "a write that went nowhere is no error" } catch { }
    } finally {
        Pop-Location
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($script:gmProblems) { Write-Host "    $($script:gmProblems -join "`n    ")" -ForegroundColor Yellow }
    Record "green marker self-check (the marker: same tree only, stale, cut off, dirty writes none, train; the parts: each change runs its readers, a red, old, foreign or unreadable record reuses nothing; a records file that another program has open, RUY-1981/1997/1998/2176)" (-not $script:gmProblems)
}

# A scratch repository on main at output\<Name> with this checkout's $Scripts, for the checks that run a gate or
# dev.ps1 itself (RUY-2051); output\ in it is ignored, as here.
function New-ScriptFixture([string]$Name, [string[]]$Scripts) {
    $dir = Join-Path $Repo "output\$Name"
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Join-Path $dir "scripts"), (Join-Path $dir "output"), (Join-Path $dir "docs") | Out-Null
    foreach ($s in $Scripts) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $s) -Destination (Join-Path $dir "scripts") }
    [IO.File]::WriteAllText((Join-Path $dir ".gitignore"), "output/`n")
    & $Git -C $dir init -q -b main
    return $dir
}
# What dev.ps1 test and the gates decide with: every fixture below needs them.
$ProofFiles = @("lib-test-parts.ps1", "green-marker.ps1", "lib-host-lock.ps1", "lib-revert-check.ps1", "test-parts.json")
# Everything in the fixture as one commit; returns its sha.
function Save-ScriptFixture([string]$Dir) {
    & $Git -C $Dir -c core.autocrlf=false -c core.safecrlf=false add -A
    & $Git -C $Dir -c user.name=check -c user.email=check@example.org commit -q -m fixture
    return "$(& $Git -C $Dir rev-parse HEAD)".Trim()
}

# RUY-2051: the gates themselves, with a stand-in dev.ps1. Each case names what the stand-in does: text (prints ALL
# GREEN), red (exit 1), marker (writes one for HEAD), old (its time is before the run), other (it names another
# commit). Only a run with all three proofs is accepted, and push-main pushes nothing else.
function Test-GateProof {
    Step "gate proof self-check (merge-gate and push-main want the exit code, the text and the marker, RUY-2051)"
    $dir = New-ScriptFixture "gate-proof-check" (@("merge-gate.ps1", "push-main.ps1") + $ProofFiles)
    $origin = Join-Path $dir "output\origin.git"
    $problems = @()
    try {
        Set-Content -LiteralPath (Join-Path $dir "scripts\dev.ps1") -Encoding utf8 -Value @'
param($Mode)
. (Join-Path $PSScriptRoot "green-marker.ps1")
Set-Content -LiteralPath (Join-Path $PSScriptRoot "..\output\ran.txt") -Value $Mode
if ($global:Case -match "text") { Write-Host "ALL GREEN ($Mode)" }
if ($global:Case -match "moved") { Write-Host "    no green marker: HEAD moved during the run (push-main.ps1 will run test itself)" }
if ($global:Case -match "marker") {
    $commit = & $global:GitExe rev-parse $(if ($global:Case -match "other") { "HEAD~1" } else { "HEAD" })
    $time = (Get-Date).ToUniversalTime().AddMinutes($(if ($global:Case -match "old") { -5 } else { 0 }))
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot "..\output\last-green-test.txt"),
        (Format-GreenMarker $commit (& $global:GitExe rev-parse "HEAD^{tree}") $time.ToString("yyyy-MM-ddTHH:mm:ssZ")))
}
exit [int]($global:Case -match "red")
'@
        Set-Content -LiteralPath (Join-Path $dir "scripts\scan-secrets.ps1") -Encoding utf8 -Value 'if ($global:Case -match "scan") { [Ruya.NoSuchType]::Scan() }; exit 0'
        $null = Save-ScriptFixture $dir
        # The same tree on a second commit, so that `other` differs by its commit alone.
        & $Git -C $dir -c user.name=check -c user.email=check@example.org commit -q --allow-empty -m second
        $code = "$(& $Git -C $dir rev-parse HEAD)".Trim()
        & $Git init -q --bare $origin
        & $Git -C $dir remote add origin $origin
        # push-main's Linux CI jobs count as done.
        $linuxDone = { foreach ($m in "last-green-linux.txt", "last-green-linux-services.txt") { [IO.File]::WriteAllText((Join-Path $dir "output\$m"), "commit $code`n") } }
        & $linuxDone
        # One child runs every case in turn, without a try or a trap of its own, and writes one line per case.
        $driver = Join-Path $dir "output\driver.ps1"
        Set-Content -LiteralPath $driver -Encoding utf8 -Value @'
param([string]$Cases, [string]$GitExe)
$global:GitExe = $GitExe          # not the `git` on PATH ($Git above)
$out = Split-Path -Parent $PSCommandPath
# push-main's Linux jobs never reach the real WSL: this stands for wsl.exe and ends with the case's "wsl<code>".
function global:wsl {
    Add-Content -LiteralPath (Join-Path (Split-Path -Parent $PSCommandPath) "..\output\wsl.txt") -Value "$args"
    $global:LASTEXITCODE = $global:WslExit
}
$wslFake = ${function:wsl}; $pathWas = $env:PATH
foreach ($c in ($Cases -split ",")) {
    $gate, $global:Case = $c -split ":"
    # "nowsl": no wsl at all, neither the stand-in nor wsl.exe on the PATH.
    if ($global:Case -match "nowsl") { Remove-Item function:wsl; $env:PATH = "" } else { Set-Item function:global:wsl $wslFake; $env:PATH = $pathWas }
    Remove-Item "$out\ran.txt", "$out\wsl.txt", "$out\last-green-test.txt" -ErrorAction SilentlyContinue
    $global:WslExit = if ($global:Case -match "wsl(\d+)") { [int]$Matches[1] } else { 0 }
    if ($global:Case -match "^docs") { Copy-Item "$out\earlier.txt" "$out\last-green-test.txt" }
    $with = @{}
    if ($global:Case -match "^docs" -and $gate -eq "merge-gate") { $with = @{ Worktree = (Split-Path -Parent $out) } }
    $text = (& "$out\..\scripts\$gate.ps1" @with *>&1 | Out-String -Width 2000) -replace "\s+", " "
    $code = $LASTEXITCODE
    $pushed = [bool](& $GitExe --git-dir "$out\origin.git" rev-parse -q --verify refs/heads/main)
    if ($pushed) { & $GitExe --git-dir "$out\origin.git" update-ref -d refs/heads/main }
    "$c|$code|$pushed|$(Get-Content "$out\ran.txt" -ErrorAction SilentlyContinue)|$text"
}
'@
        # case -> what the gate must name as missing ("" = accepted)
        $exit = "exit code 0"; $line = "the line 'ALL GREEN"; $mark = "a green marker for HEAD"; $own = "a green marker written by this run"
        $wantTest = [ordered]@{ "text marker" = ""; "text" = $mark; "text marker other" = $mark; "text marker old" = $own; "marker" = $line; "text marker red" = $exit }
        $wantDocs = [ordered]@{ "docs text marker" = ""; "docs text" = $mark }
        $all = @($exit, $line, $mark, $own)
        function Test-Gates($Want) {
            $cases = @(foreach ($gate in "merge-gate", "push-main") { foreach ($k in $Want.Keys) { "${gate}:$k" } })
            $rows = @(& powershell.exe -NoProfile -File $driver ($cases -join ",") $Git)
            foreach ($c in $cases) {
                $gate, $name = $c -split ":"
                $row = @($rows | Where-Object { $_.StartsWith("$c|") })
                if ($row.Count -ne 1) { "$c : no result"; continue }
                $null, $code, $pushed, $ran, $text = $row[0] -split "\|", 5
                $accept = ($Want[$name] -eq "")
                $named = @($all | Where-Object { $text.Contains($_) })
                if ($ran -ne "test" -or ($code -eq "0") -ne $accept -or $pushed -ne "$($accept -and $gate -eq 'push-main')" -or ($named -join "|") -ne $Want[$name]) {
                    "$c : exit $code, pushed $pushed, ran '$ran', named '$($named -join ' + ')', wanted '$($Want[$name])': $text"
                }
            }
        }
        $problems += @(Test-Gates $wantTest)
        # An exception in the secret scan never ends in a push (the scan stopped, and the exit code before it was 0).
        $scan = "$(& powershell.exe -NoProfile -File $driver "push-main:text marker scan" $Git)"
        if ($scan -notmatch "^push-main:text marker scan\|1\|False\|test\|.*stopped by an exception") { $problems += "an exception in scan-secrets.ps1: $scan" }
        # RUY-2192: each Linux job runs without its marker, is skipped with it, refuses the push when red (10) and only
        # warns when it could not run.
        $wslLog = Join-Path $dir "output\wsl.txt"
        foreach ($job in @(@("CI shell", "last-green-linux.txt", "ci-shell-linux.sh"), @("services", "last-green-linux-services.txt", "ci-services-linux.sh"))) {
            $name, $jobMarker, $script = $job
            foreach ($wsl in "skip", "0", "10", "6", "7", "none") {
                & $linuxDone
                if ($wsl -ne "skip") { Remove-Item -LiteralPath (Join-Path $dir "output\$jobMarker") }
                $case = "push-main:text marker $(if ($wsl -eq 'none') { 'nowsl' } else { "wsl$(if ($wsl -ne 'skip') { $wsl })" })"
                $row = "$(& powershell.exe -NoProfile -File $driver $case $Git)"
                $asked = if (Test-Path -LiteralPath $wslLog) { @(Get-Content -LiteralPath $wslLog) -join " ; " } else { "" }
                $want = switch ($wsl) {
                    "skip" { "0\|True\|test\|.*SKIPPED the Linux $name job" }
                    "0" { "0\|True\|test\|.*Linux $name job: PASSED" }
                    "10" { "1\|False\|test\|.*NOT PUSHED: the Linux $name job \($script\) is red" }
                    # The warning, with its repair, is the last line after `pushed:`.
                    "6" { "0\|True\|test\|.*pushed: .*WARNING the Linux $name job could not run \(exit 6\).*Repair: .*build\.sh; then: wsl .*$([regex]::Escape($script))\s*$" }
                    "7" { "0\|True\|test\|.*pushed: .*WARNING the Linux $name job could not run \(exit 7\).*Repair: cd services; cargo fetch --locked; then: wsl .*$([regex]::Escape($script))\s*$" }
                    "none" { "0\|True\|test\|.*pushed: .*WARNING the Linux $name job could not run \(exit -1\).*Repair: install WSL.*$([regex]::Escape($script))\s*$" }
                }
                $ran = if ($wsl -in "skip", "none") { -not $asked } else { $asked -match "scripts/$([regex]::Escape($script))" -and $asked -notmatch ";" -and $asked -match "RUYA_CI_COMMIT=$code" }
                if ($row -notmatch "\|$want" -or -not $ran) { $problems += "push-main, Linux $name job, $wsl : asked '$asked': $row" }
            }
        }
        # What starts which job: a change of api\ is read by the services' tests only, one of docs\dev-setup.md by neither.
        foreach ($change in @(@("api\x.xml", "would run the Linux services job"), @("docs\dev-setup.md", "SKIPPED the Linux services job"))) {
            & $linuxDone
            $file = Join-Path $dir $change[0]
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
            Set-Content -LiteralPath $file -Value "changed"
            $null = Save-ScriptFixture $dir
            $said = "$(& powershell.exe -NoProfile -File (Join-Path $dir 'scripts\push-main.ps1') -DryRun *>&1)" -replace "\s+", " "
            if (-not $said.Contains($change[1]) -or -not $said.Contains("SKIPPED the Linux CI shell job")) { $problems += "push-main -DryRun after a change of $($change[0]): $said" }
            & $Git -C $dir reset -q --hard $code
        }
        # The reset takes the folder it emptied along; the cases below write into it.
        New-Item -ItemType Directory -Force -Path (Join-Path $dir "docs") | Out-Null
        # Both jobs see a file whose name git quotes, and run when git cannot compare with the marker's commit (one
        # whose tree this repository does not have).
        $accented = "Pok$([char]0x00E9)mon"
        foreach ($change in @("shell\$accented.qml", "services\$accented.rs")) {
            & $linuxDone
            $file = Join-Path $dir $change
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
            Set-Content -LiteralPath $file -Value "changed"
            $null = Save-ScriptFixture $dir
            $said = "$(& powershell.exe -NoProfile -File (Join-Path $dir 'scripts\push-main.ps1') -DryRun *>&1)" -replace "\s+", " "
            $job = if ($change -like "shell*") { "CI shell" } else { "services" }
            if (-not $said.Contains("would run the Linux $job job")) { $problems += "push-main -DryRun after a change of a non-ASCII file in $(Split-Path -Parent $change): $said" }
            & $Git -C $dir reset -q --hard $code
        }
        $object = Join-Path $dir "output\broken-commit"
        [IO.File]::WriteAllText($object, "tree $('1' * 40)`nauthor c <c@example.org> 0 +0000`ncommitter c <c@example.org> 0 +0000`n`nbroken`n")
        $broken = "$(& $Git -C $dir hash-object -t commit -w $object)".Trim()
        foreach ($m in "last-green-linux.txt", "last-green-linux-services.txt") { [IO.File]::WriteAllText((Join-Path $dir "output\$m"), "commit $broken`n") }
        $said = "$(& powershell.exe -NoProfile -File (Join-Path $dir 'scripts\push-main.ps1') -DryRun *>&1)" -replace "\s+", " "
        foreach ($job in "CI shell", "services") {
            if ($said -notmatch "would run the Linux $job job .*?git cannot compare") { $problems += "push-main -DryRun, a marker git cannot compare with, $job : $said" }
        }
        & $linuxDone
        # RUY-2055: a green run whose HEAD moved is no red one: the merge gate says so and does not ask for a revert.
        $said = "$(& powershell.exe -NoProfile -File $driver "merge-gate:text moved" $Git)"
        if ($said -notmatch "^merge-gate:text moved\|1\|.*NOT PROVEN: dev\.ps1 test was green, but HEAD moved during the run" -or $said -cmatch "RED:|revert") { $problems += "a green run whose HEAD moved: $said" }
        $said = "$(& powershell.exe -NoProfile -File $driver "merge-gate:text moved red" $Git)"
        if ($said -notmatch "RED: dev\.ps1 test") { $problems += "a red run whose HEAD moved: $said" }
        # A docs change after a green run: no tree is proved, so the gates run `test` (which reuses the parts, RUY-1998).
        $earlier = Join-Path $dir "output\earlier.txt"
        $stamp = { param($minutes) Format-Stamp (Get-Date).AddMinutes($minutes) }
        $headTree = { "$(& $Git -C $dir rev-parse 'HEAD^{tree}')".Trim() }
        [IO.File]::WriteAllText($earlier, (Format-GreenMarker $code (& $headTree) (& $stamp 0)))
        $testedTree = & $headTree
        Set-Content -LiteralPath (Join-Path $dir "docs\LEAD.md") -Value "doc"
        New-Item -ItemType Directory -Force -Path (Join-Path $dir "services") | Out-Null
        Set-Content -LiteralPath (Join-Path $dir "services\a.rs") -Value "code"
        $null = Save-ScriptFixture $dir
        $problems += @(Test-Gates $wantDocs)

        # The parts (RUY-1998): a worktree with a green rust and qt on the tree before that change. The fixture's
        # library gets a stand-in for the tools' state.
        $lib = Join-Path $dir "scripts\lib-test-parts.ps1"
        Add-Content -LiteralPath $lib -Encoding utf8 -Value "function Get-PartState([string[]]`$Names, [string]`$Root) { 'a' * 64 }"
        $null = Save-ScriptFixture $dir
        $testedTree = & $headTree
        Set-Content -LiteralPath (Join-Path $dir "services\a.rs") -Value "code 2"
        $head = Save-ScriptFixture $dir
        $tree = Join-Path $dir "output\worktree"
        New-Item -ItemType Directory -Force -Path (Join-Path $tree "output") | Out-Null
        $own = Get-PartRecordsPath $dir; $theirs = Get-PartRecordsPath $tree; $ran = Join-Path $dir "output\ran.txt"
        $record = { param($part, $id, $green, $minutes) [pscustomobject]@{ Part = $part; Tree = $id; Time = (Get-Date).ToUniversalTime().AddMinutes($minutes); State = "a" * 64; Green = $green } }
        # Runs a gate in a child; returns its output as one line, "ran" in front when it ran dev.ps1.
        # $Marker: the text of main's own marker, "" for none.
        function Invoke-Gate([string]$Gate, [string]$With, [string]$Marker = "") {
            Remove-Item -LiteralPath $ran, (Join-Path $dir "output\last-green-test.txt") -ErrorAction SilentlyContinue
            if ($Marker) { [IO.File]::WriteAllText((Join-Path $dir "output\last-green-test.txt"), $Marker) }
            $said = "$(& powershell.exe -NoProfile -Command "`$global:GitExe = '$Git'; & '$(Join-Path $dir "scripts\$Gate.ps1")' $With *>&1 | Out-String -Width 500; exit `$LASTEXITCODE" 2>&1)" -replace "\s+", " "
            return "$(if (Test-Path -LiteralPath $ran) { "ran " })exit $LASTEXITCODE $said"
        }
        Write-PartRecords $theirs @((& $record rust $testedTree $true -60), (& $record qt $testedTree $true -120))
        $short = $testedTree.Substring(0, 10)
        $plan = "RUN rust: services/a\.rs changed since the green tree $short.*REUSED qt from tree $short, 2\.0 h ago.*RUN vmlint: no green record"
        Remove-Item -LiteralPath $own -ErrorAction SilentlyContinue
        $said = Invoke-Gate "merge-gate" "-Worktree '$tree' -DryRun"
        if ($said -notmatch "^exit 0 .*$plan" -or (Test-Path -LiteralPath $own)) { $problems += "merge-gate -DryRun does not name the parts, or wrote records: $said" }
        $said = Invoke-Gate "merge-gate" "-Worktree '$tree'"
        if ($said -notmatch "^ran " -or @((Read-PartRecords $own).Records).Count -ne 2) { $problems += "merge-gate did not merge the worktree's records before its run: $said" }
        $said = Invoke-Gate "push-main" "-DryRun"
        if ($said -notmatch "^exit 0 .*$plan") { $problems += "push-main -DryRun does not name the parts: $said" }
        # A marker of HEAD's tree T, 30 min old, made by a run that reused qt: both gates skip the test and name that
        # part, as long as the records prove every part on T. $far differs from T in shell\src\main.cpp only, which is no
        # input of vmlint: a red vmlint there is the newest verdict on T's inputs too (a gate went red, the merge was reverted).
        $now = & $headTree
        New-Item -ItemType Directory -Force -Path (Join-Path $dir "shell\src") | Out-Null
        Set-Content -LiteralPath (Join-Path $dir "shell\src\main.cpp") -Value "code"
        $null = Save-ScriptFixture $dir
        $far = & $headTree
        & $Git -C $dir reset -q --hard $head
        $text = Format-GreenMarker $head $now (& $stamp -30) @(& $record qt $testedTree $true -90)
        [IO.File]::WriteAllText((Join-Path $tree "output\last-green-test.txt"), $text)
        $green = { @((& $record rust $now $true -35), (& $record vmlint $now $true -35), (& $record qt $testedTree $true -90)) }
        $other = & $record rust $now $true -35; $other.State = "b" * 64
        $sets = [ordered]@{
            "every part green" = @((& $green), "")
            "an older red on another tree" = @(((& $green) + (& $record vmlint $far $false -100)), "")
            "a later red qt on another tree with other inputs" = @(((& $green) + (& $record qt $far $false -20)), "")
            "a later red vmlint on another tree with the same inputs" = @(((& $green) + (& $record vmlint $far $false -20)), "vmlint: it did not end green on tree $($far.Substring(0, 10))")
            "a later red vmlint on this tree" = @(((& $green) + (& $record vmlint $now $false -20)), "vmlint: it did not end green on tree $($now.Substring(0, 10))")
            "rust tested with other tools" = @((@($other) + @(& $green)[1, 2]), "rust: its tools")
            "no record of qt" = @(@(& $green)[0, 1], "qt: no green record")
            "no records" = @($null, "rust: no green record")
            "records that cannot be read" = @("{ half", "RUN rust: ")
        }
        foreach ($k in $sets.Keys) {
            $why = $sets[$k][1]
            # The decision is one function (Get-TreeProof): push-main gets the cases that show it asks that function.
            foreach ($gate in @("merge-gate") + @(if ($k -match "every part|later red vmlint on another|other tools") { "push-main" })) {
                # The builder's marker and records for merge-gate, main's own for push-main; the red is main's in both.
                Remove-Item -LiteralPath $own, $theirs -ErrorAction SilentlyContinue
                $set = $sets[$k][0]
                if ($set -is [string]) { [IO.File]::WriteAllText($(if ($gate -eq "push-main") { $own } else { $theirs }), $set) }
                elseif ($set -and $gate -eq "push-main") { Write-PartRecords $own $set }
                elseif ($set) { Write-PartRecords $theirs @($set | Where-Object { $_.Green }); Write-PartRecords $own @($set | Where-Object { -not $_.Green }) }
                $said = if ($gate -eq "push-main") { Invoke-Gate $gate "-DryRun" $text } else { Invoke-Gate $gate "-Worktree '$tree'" }
                $skips = "run itself REUSED qt from tree $short, (9\d min|1\.5 h) ago"
                $ok = if (-not $why) { $said -match "^exit 0 " -and $said -match $skips -and $said -match "the test was skipped|SKIPPED dev\.ps1 test" }
                    elseif ($gate -eq "push-main") { $said.Contains("would run dev.ps1 test") -and $said.Contains($why) -and -not $said.Contains("SKIPPED dev.ps1 test") }
                    else { $said.StartsWith("ran ") -and $said.Contains($why) -and -not $said.Contains("the test was skipped") }
                if (-not $ok) { $problems += "$gate, a marker of this tree and $k : $said" }
            }
        }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "gate proof self-check (the Linux jobs run, are skipped, refuse when red and warn when they cannot run; a run without exit code 0, without ALL GREEN, or without its own marker for HEAD is refused by name; nothing is pushed; the gates merge the worktrees' records, name the parts and skip the test only when the records prove every part)" (-not $problems)
}

# The rules live in scripts\lint-exception-traps.ps1 (shared with CI, which runs it with pwsh): RUY-2051.
function Test-ExceptionTraps {
    Step "exception trap lint (every lint and gate script ends with exit 1 on an uncaught exception)"
    & (Join-Path $PSScriptRoot "lint-exception-traps.ps1")
    Record "exception trap lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-exception-traps.ps1") -SelfTest
    Record "exception trap lint self-test" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-linux-paths.ps1 (shared with CI, which runs it with pwsh): RUY-2186.
function Test-LinuxPaths {
    Step "Linux path lint (no script that CI runs on Linux gives .NET a path with a backslash)"
    & (Join-Path $PSScriptRoot "lint-linux-paths.ps1")
    Record "Linux path lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-linux-paths.ps1") -SelfTest
    Record "Linux path lint self-test" ($LASTEXITCODE -eq 0)
}

# A script fixture whose dev.ps1 is this file with every step replaced by `Invoke-Stub '<its name>'`; $Stubs defines
# Invoke-Stub and what else the check replaces. The copy has its own mutex; the caller
# sets RUYA_LOCK_DIR and commits.
function New-DevFixture([string]$Name, [string]$Stubs, [string[]]$Scripts = @(), [string[]]$Keep = @()) {
    $dir = New-ScriptFixture $Name ($ProofFiles + $Scripts)
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "dev.ps1"))
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)
    $steps = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $_.Name -match '^(Test|Do)-' -and $_.Name -notin (@("Do-Docs", "Test-SessionLocked") + $Keep) } | ForEach-Object { $_.Name })
    $Stubs += (@($steps | ForEach-Object { "function $_ { Invoke-Stub '$_' }`r`n" }) -join "")
    $switch = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.SwitchStatementAst] -and $n.Condition.Extent.Text -eq '$Command' }, $true))[0]
    $at = $switch
    while ($at.Parent -ne $ast.EndBlock) { $at = $at.Parent }
    $mutex = '"Local\RuyaOS-fulltest"'
    $copy = $source.Insert($at.Extent.StartOffset, $Stubs).Replace($mutex, "`"Local\RuyaOS-devfixture-$([guid]::NewGuid().ToString('N'))`"")
    if ($copy -notmatch '(?m)^\$FullTestMutex = .*RuyaOS-devfixture-') { throw "the copy of dev.ps1 would take the real full-test lock" }
    [IO.File]::WriteAllText((Join-Path $dir "scripts\dev.ps1"), $copy, (New-Object Text.UTF8Encoding($false)))
    return $dir
}

# RUY-2051, RUY-2055: dev.ps1 with one mistake planted in a step
# or in a lint that step runs. `test` (a full run: lock, tree state, marker) and `docs` must both end red.
function Test-ExceptionStops {
    Step "exception self-check (a mistake planted in a step or a lint fails dev.ps1 test and docs)"
    $problems = @()
    $oldLockDir = $env:RUYA_LOCK_DIR
    $dir = ""
    try {
        $dir = New-DevFixture "exception-check" @'
function Invoke-Stub([string]$Name) {
    Step $Name
    if ($Name -eq "Test-DevDocs") {
        # No switch or loop here: a planted break must leave this step, as one in a real step would.
        if ($global:Case -eq "step type") { [Ruya.NoSuchType]::Check() }
        if ($global:Case -eq "step throw") { throw "planted" }
        if ($global:Case -eq "step exit") { exit 1 }
        if ($global:Case -eq "step exit 0") { exit 0 }
        if ($global:Case -eq "step stop") { Stop-Run 2 }
        if ($global:Case -eq "step break") { break }
        if ($global:Case -eq "step continue") { continue }
        if ($global:Case -match "lint") { & (Join-Path $PSScriptRoot "lint-planted.ps1") ($global:Case -split " ")[1]; Record "planted lint" ($LASTEXITCODE -eq 0) }
        if ($global:Case -match "bare") { & (Join-Path $PSScriptRoot "bare-planted.ps1") ($global:Case -split " ")[1]; Record "planted script" ($LASTEXITCODE -eq 0) }
        if ($global:Case -eq "native") { cmd.exe /c "echo a warning 1>&2"; $null = cmd.exe /c "echo a warning 1>&2" 2>&1; Get-Item "Q:\planted" }
    }
    if ($Name -eq "Do-Rust" -and $global:Case -eq "part exit 0") { exit 0 }
    Record $Name $true
}
if ($global:Case -eq "release") { function Exit-HostLock($Lock) { $Lock.Mutex.ReleaseMutex(); throw "planted" } }

'@
        $env:RUYA_LOCK_DIR = Join-Path $dir "output\locks"
        $utf8 = New-Object Text.UTF8Encoding($false)
        # The planted lint as the trap lint's rule makes it, and the same script without the trap.
        $trap = @(Get-Content -LiteralPath (Join-Path $PSScriptRoot "lint-text.ps1") | Where-Object { $_ -match '^trap \{' })[0]
        $body = 'if ($Kind -eq "break") { 1 | ForEach-Object { break } }; switch ($Kind) { "type" { [Ruya.NoSuchType]::Check() } "throw" { throw "planted" } "exit" { exit 1 } }' + "`r`nexit 0`r`n"
        [IO.File]::WriteAllText((Join-Path $dir "scripts\lint-planted.ps1"), "param([string]`$Kind)`r`n$trap`r`n$body", $utf8)
        [IO.File]::WriteAllText((Join-Path $dir "scripts\bare-planted.ps1"), "param([string]`$Kind)`r`n$body", $utf8)
        $null = Save-ScriptFixture $dir
        # In one child, in-process as the gates call dev.ps1, without a try or a trap of its own.
        $driver = Join-Path $dir "output\driver.ps1"
        Set-Content -LiteralPath $driver -Encoding utf8 -Value @'
param([string]$Cases, [string]$Dev, [string]$Marker)
foreach ($c in ($Cases -split ",")) {
    $mode, $global:Case = $c -split ":"
    $global:LASTEXITCODE = -1
    $text = (& $Dev $mode *>&1 | Out-String) -replace "\s+", " "
    "$c|$LASTEXITCODE|$(Test-Path -LiteralPath $Marker)|$text"
}
'@
        $devCopy = Join-Path $dir "scripts\dev.ps1"; $markerCopy = Join-Path $dir "output\last-green-test.txt"
        # case -> what the run must say; "" = it is green (harmless stderr and a cmdlet error stay green).
        $left = "left before its last step, after 'Test-DevDocs': a break or continue outside a loop"
        $out = "FAILED: dev.ps1 {0} ended before its last step, in 'Test-DevDocs': an exit in a step"
        $want = [ordered]@{ "none" = ""; "native" = ""; "step type" = "stopped by an exception: Unable to find type"; "step throw" = "stopped by an exception: planted"
            "step exit" = $out; "step exit 0" = $out; "part exit 0" = "in 'Do-Rust': an exit in a step"; "step stop" = "==> Test-DevDocs"; "step break" = $left; "step continue" = $left; "lint break" = $left; "lint type" = "FAILED: planted lint"; "lint throw" = "FAILED: planted lint"; "lint exit" = "FAILED: planted lint"
            "bare type" = "stopped by an exception: Unable to find type"; "bare throw" = "stopped by an exception: planted" }
        $cases = @(foreach ($mode in "test", "docs") { foreach ($k in $want.Keys) { if ("${mode}:$k" -ne "docs:part exit 0") { "${mode}:$k" } } }) + "test:release"
        $rows = @(& powershell.exe -NoProfile -File $driver ($cases -join ",") $devCopy $markerCopy 2>&1 | ForEach-Object { "$_" })
        foreach ($c in $cases) {
            $mode, $name = $c -split ":"
            $says = if ($name -eq "release") { "stopped by an exception: planted" } else { $want[$name].Replace("{0}", $mode) }
            $row = @($rows | Where-Object { $_.StartsWith("$c|") })
            if ($row.Count -ne 1) { $problems += "$c : no result"; continue }
            $null, $code, $marked, $text = $row[0] -split "\|", 4
            $green = ($says -eq "")
            $wantMarker = "$($green -and $mode -eq 'test')"
            $wantCode = if ($green) { "0" } elseif ($name -eq "step stop") { "2" } else { "1" }
            if ($code -ne $wantCode -or $text.Contains("ALL GREEN ($mode)") -ne $green -or -not $text.Contains($says) -or ($mode -eq "test" -and $marked -ne $wantMarker)) {
                $problems += "$c : exit $code, marker $marked, wanted '$says': $text"
            }
        }
        # The same from the command line, where an uncaught exception has other exit rules.
        $direct = "$(& powershell.exe -NoProfile -Command "`$global:Case = 'step type'; & '$devCopy' test; exit `$LASTEXITCODE" 2>&1)"
        if ($LASTEXITCODE -ne 1 -or $direct.Contains("ALL GREEN")) { $problems += "a direct run: exit $LASTEXITCODE, $direct" }
    } finally {
        $env:RUYA_LOCK_DIR = $oldLockDir
        if ($dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "exception self-check (an unknown type, a throw, an exit and a break outside a loop in a step, a lint and a script without the trap each fail test and docs; native stderr does not)" (-not $problems)
}

# ADR-061 points 2-3 (RUY-1998): dev.ps1 test itself, with every step a stand-in, on the real scripts\test-parts.json. Which
# parts run, what the marker says it reused, and whether the records changed, over a line of runs in one checkout. A case:
# Do (before the run: save <file> commits a change; dirty, clean, spoil: an untracked file, none, a records file that is cut
# off; hold, release: another program has the records file open; unblock: undo a step's `block`, which
# leaves no place to write the records; tools <letter>: another state of WSL), Case (what the steps do: "red|throw|break|move|tools <step>", "map" = the test parts lint is red), Full; and what
# must come out: Ran (the parts), Code, Reused (part and the tag of the run whose tree the marker names; $null = no
# marker), Kept (the records are byte for byte what they were).
function Test-PartReuse {
    Step "part reuse self-check (dev.ps1 test on stand-in steps: what runs, what is reused, what is recorded, RUY-1998)"
    $problems = @()
    $oldLockDir = $env:RUYA_LOCK_DIR
    $dir = ""
    try {
        $dir = New-DevFixture "part-reuse-check" @'
function Invoke-Stub([string]$Name) {
    Step $Name
    $what = if ($global:Case -match "\b(\w+) $Name\b") { $Matches[1] }
    if ($Name -eq "Test-TestParts") { $script:MapHolds = ($global:Case -notmatch "map") }
    if ($what -eq "throw") { throw "planted" }
    if ($what -eq "break") { break }
    if ($what -eq "kill") { Stop-Process -Id $PID -Force }
    if ($what -eq "move") { & $Git -C $Repo -c user.name=check -c user.email=check@example.org commit -q --allow-empty -m moved }
    if ($what -eq "edit") { $f = "$Repo\services\a.rs"; $was = [IO.File]::ReadAllBytes($f); [IO.File]::WriteAllText($f, "other"); [IO.File]::WriteAllBytes($f, $was) }
    if ($what -eq "build") { Set-Content -LiteralPath "$Repo\output\built.txt" -Value (Get-Date); $null = & $Git -C $Repo status; $null = & $Git -C $Repo update-index --refresh }
    if ($what -eq "tools") { $global:Tools = "b" * 64 }
    if ($what -eq "block") { $null = New-Item -ItemType Directory -Path "$Repo\output\green-parts.tmp" }
    Record $Name ($what -ne "red")
}
function Get-PartState([string[]]$Names, [string]$Root) { if ("$Names" -eq "wsl") { $global:Tools } else { "a" * 64 } }
$PartRecordsTrySec = 0.3

'@
        $env:RUYA_LOCK_DIR = Join-Path $dir "output\locks"
        foreach ($d in "services", "shell") { New-Item -ItemType Directory -Force -Path (Join-Path $dir $d) | Out-Null }
        $null = Save-ScriptFixture $dir
        $driver = Join-Path $dir "output\driver.ps1"
        Set-Content -LiteralPath $driver -Encoding utf8 -Value @'
param([string]$Cases, [string]$GitExe)
$out = Split-Path -Parent $PSCommandPath; $root = Split-Path -Parent $out
$global:Tools = "a" * 64
foreach ($c in (Get-Content -Raw -LiteralPath $Cases | ConvertFrom-Json)) {
    $verb, $file = "$($c.Do)" -split " "
    if ($verb -eq "save") {
        Add-Content -LiteralPath "$root\$file" -Value "# changed"
        & $GitExe -C $root -c core.safecrlf=false add -A; & $GitExe -C $root -c user.name=check -c user.email=check@example.org commit -q -m $file
    }
    if ($verb -eq "tools") { $global:Tools = $file * 64 }
    if ($verb -eq "dirty") { Set-Content -LiteralPath "$root\new.txt" -Value "x" }
    if ($verb -eq "clean") { Remove-Item -LiteralPath "$root\new.txt" }
    if ($verb -eq "spoil") { Set-Content -LiteralPath "$out\green-parts.json" -Value '{"version":1,"records":[' }
    if ($verb -eq "hold") { $holder = [IO.File]::Open("$out\green-parts.json", "Open", "Read", "Read") }
    if ($verb -eq "release") { $holder.Dispose() }
    if ($verb -eq "unblock") { Remove-Item -LiteralPath "$out\green-parts.tmp" }
    $global:Case = "$($c.Case)"; $full = @{}; if ($c.Full) { $full = @{ Full = $true } }
    $before = "$(Get-Content -Raw -LiteralPath "$out\green-parts.json" -ErrorAction SilentlyContinue)"
    $text = (& "$root\scripts\dev.ps1" test @full *>&1 | Out-String) -replace "\s+", " "
    $code = $LASTEXITCODE
    $marker = if (Test-Path -LiteralPath "$out\last-green-test.txt") { "marker " + (@(Get-Content -LiteralPath "$out\last-green-test.txt") -match "^reused" -replace "^reused (\S+) (\S+) .*", '$1=$2' -join " ") }
    "$($c.Tag)|$code|$(& $GitExe -C $root rev-parse 'HEAD^{tree}')|$marker|$($before -ceq "$(Get-Content -Raw -LiteralPath "$out\green-parts.json" -ErrorAction SilentlyContinue)")|$text"
}
'@
        $all = "vmlint rust qt"
        $cases = @(
            @{ Tag = "first"; Ran = $all; Reused = "" }
            @{ Tag = "again"; Ran = ""; Reused = "rust=first qt=first vmlint=first"; Kept = $true }
            @{ Tag = "services"; Do = "save services\a.rs"; Ran = "vmlint rust"; Reused = "qt=first" }
            # qt's record is from `first`, rust's and vmlint's from `services`: a reuse never names the run that reused.
            @{ Tag = "shell"; Do = "save shell\a.cpp"; Ran = "qt"; Reused = "rust=services vmlint=services" }
            @{ Tag = "doc"; Do = "save docs\LEAD.md"; Ran = ""; Reused = "rust=services qt=shell vmlint=services"; Kept = $true }
            @{ Tag = "harness"; Do = "save scripts\dev.ps1"; Ran = $all; Reused = "" }
            @{ Tag = "dirty"; Do = "dirty"; Ran = $all; Reused = $null; Kept = $true }
            @{ Tag = "full"; Do = "clean"; Full = $true; Ran = $all; Reused = "" }
            # A part that goes red is not covered by its older green record; the other parts of a red run are recorded.
            @{ Tag = "part red"; Full = $true; Case = "red Do-Rust"; Code = 1; Ran = $all; Reused = $null }
            @{ Tag = "after part red"; Ran = "rust"; Reused = "qt=full vmlint=full" }
            @{ Tag = "core red"; Full = $true; Case = "red Test-Conformance"; Code = 1; Ran = $all; Reused = $null }
            @{ Tag = "after core red"; Ran = ""; Reused = "rust=full qt=full vmlint=full"; Kept = $true }
            @{ Tag = "core red, all reused"; Case = "red Test-CargoDeny"; Code = 1; Ran = ""; Reused = $null; Kept = $true }
            # A part is red from its start to its own green end: what stops the run later takes nothing from it (RUY-2176).
            @{ Tag = "left"; Full = $true; Case = "break Do-Shell"; Code = 1; Ran = $all; Reused = $null }
            @{ Tag = "after left"; Ran = "qt"; Reused = "rust=full vmlint=full" }
            @{ Tag = "thrown"; Full = $true; Case = "throw Do-Rust"; Code = 1; Ran = "vmlint rust"; Reused = $null }
            @{ Tag = "after thrown"; Ran = "rust"; Reused = "qt=full vmlint=full" }
            @{ Tag = "core thrown"; Full = $true; Case = "throw Test-Conformance"; Code = 1; Ran = "vmlint rust"; Reused = $null }
            @{ Tag = "after core thrown"; Ran = ""; Reused = "rust=full qt=full vmlint=full"; Kept = $true }
            # HEAD moved, or a file was changed and put back (RUY-2071, with its name): that part and all after it.
            @{ Tag = "moved"; Full = $true; Case = "move Do-Rust"; Ran = $all; Reused = $null }
            @{ Tag = "after moved"; Ran = "rust qt"; Reused = "vmlint=full" }
            @{ Tag = "edited"; Full = $true; Case = "edit Do-Rust"; Ran = $all; Reused = $null; Says = "rust is not recorded green: services/a.rs was written during the run"; Also = "no green marker: services/a.rs was written during the run" }
            @{ Tag = "after edited"; Case = "build Do-Rust"; Ran = "rust qt"; Reused = "vmlint=full" }
            @{ Tag = "edited between"; Full = $true; Case = "edit Test-Conformance"; Ran = $all; Reused = $null; Says = "qt is not recorded green: services/a.rs was written during the run" }
            @{ Tag = "after edited between"; Ran = "qt"; Reused = "rust=full vmlint=full" }
            @{ Tag = "tools"; Full = $true; Case = "tools Test-VmChecks"; Ran = $all; Reused = "" }
            # Its tools changed under it and are back: nobody knows which it was tested with, so it is not recorded.
            @{ Tag = "after tools"; Do = "tools a"; Ran = "vmlint"; Reused = "rust=full qt=full" }
            # Another program has the records open for the whole run: the run ends green, and its verdicts count.
            @{ Tag = "held"; Do = "hold"; Full = $true; Ran = $all; Reused = ""; Kept = $true; Says = "cannot replace" }
            @{ Tag = "held red"; Full = $true; Case = "red Do-Rust"; Code = 1; Ran = $all; Reused = $null; Kept = $true }
            @{ Tag = "after held red"; Do = "release"; Ran = "rust"; Reused = "qt=full vmlint=full" }
            # A green verdict that can be written nowhere: the run ends green without that record.
            @{ Tag = "blocked"; Full = $true; Case = "block Do-Shell"; Ran = $all; Reused = ""; Says = "qt is not recorded green: cannot write" }
            @{ Tag = "after blocked"; Do = "unblock"; Ran = "qt"; Reused = "rust=full vmlint=full" }
            # A red verdict that can be written nowhere: the part does not start, for its older green one would cover it.
            @{ Tag = "blocked red"; Full = $true; Case = "block Test-Conformance"; Code = 1; Ran = "vmlint rust"; Reused = $null; Says = "stopped by an exception: cannot write" }
            @{ Tag = "after blocked red"; Do = "unblock"; Ran = ""; Reused = "rust=full qt=full vmlint=full"; Kept = $true }
            @{ Tag = "map"; Case = "map red Test-TestParts"; Code = 1; Ran = $all; Reused = $null; Kept = $true }
            @{ Tag = "spoiled"; Do = "spoil"; Ran = $all; Reused = "" }
            @{ Tag = "other tools"; Do = "tools b"; Ran = "vmlint"; Reused = "rust=full qt=full" }
        )
        $caseFile = Join-Path $dir "output\cases.json"
        function Invoke-Cases($List) {
            [IO.File]::WriteAllText($caseFile, (ConvertTo-Json @($List | ForEach-Object { @{ Tag = $_.Tag; Do = $_.Do; Case = $_.Case; Full = [bool]$_.Full } })))
            return @(& powershell.exe -NoProfile -File $driver $caseFile $Git 2>&1 | ForEach-Object { "$_" })
        }
        $rows = Invoke-Cases $cases
        # A run killed in a part, in a process of its own, and the next one.
        $killed = Invoke-Cases @{ Tag = "killed"; Full = $true; Case = "kill Do-Rust" }
        if ($killed) { $problems += "the killed run ended: $killed" }
        $cases += @{ Tag = "after killed"; Ran = "rust"; Reused = "qt=full vmlint=full" }
        $rows += Invoke-Cases $cases[-1]
        $trees = @{}
        foreach ($c in $cases) {
            $row = @($rows | Where-Object { $_.StartsWith("$($c.Tag)|") })
            if ($row.Count -ne 1) { $problems += "$($c.Tag): no result ($(@($rows | Select-Object -Last 2) -join ' '))"; continue }
            $null, $code, $tree, $marker, $kept, $text = $row[0] -split "\|", 6
            $trees[$c.Tag] = $tree
            $ran = @(foreach ($p in @("vmlint", "Test-VmChecks"), @("rust", "Do-Rust"), @("qt", "Do-Shell")) { if ($text.Contains("==> $($p[1]) ")) { $p[0] } }) -join " "
            $want = "exit $([int]$c.Code), ran '$($c.Ran)', marker '$(if ($null -ne $c.Reused) { "marker " + ((@($c.Reused -split " " | Where-Object { $_ }) | ForEach-Object { $p, $t = $_ -split "="; "$p=$($trees[$t])" }) -join " ") })'"
            $got = "exit $code, ran '$ran', marker '$marker'"
            if ($got -cne $want) { $problems += "$($c.Tag): $got, wanted $want : $text" }
            foreach ($s in @($c.Says, $c.Also)) { if ($s -and -not $text.Contains($s)) { $problems += "$($c.Tag): does not say '$s': $text" } }
            $lints = $text.IndexOf("==> Test-SourceLints "); $first = $text.IndexOf("==> parts to run ")
            if ($lints -lt 0 -or $lints -gt $first) { $problems += "$($c.Tag): the lints that need no build do not run before the parts" }
            if ($c.Kept -and $kept -ne "True") { $problems += "$($c.Tag): the records changed" }
            if ($text.Contains("ALL GREEN") -ne (-not $c.Code)) { $problems += "$($c.Tag): ALL GREEN is there, or is not: $text" }
            $said = @([regex]::Matches($text.Substring([Math]::Max(0, $text.LastIndexOf(" time: "))), "REUSED (\w+) from tree [0-9a-f]{10}, \S+ (?:min|h) ago") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique).Count
            # After an exception a part may have neither run nor been reused.
            if (-not $text.Contains("stopped by an exception") -and $said -ne 3 - @($ran -split " " | Where-Object { $_ }).Count) { $problems += "$($c.Tag): $said REUSED lines at the end: $text" }
        }
    } finally {
        $env:RUYA_LOCK_DIR = $oldLockDir
        if ($dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "part reuse self-check (a change runs the parts it touches; a part that went red or was cut off runs again, one that ended green before that does not; a moved HEAD, a file edited and restored, changed tools, a dirty tree, a refused map or a spoiled file prove nothing; a held file loses nothing; a reuse keeps the first run's tree)" (-not $problems)
}

# RUY-2337: the self-checks of `docs` that start a job in WSL, on a dev.ps1 whose Test-ScriptSelfChecks is the real one
# and whose checks are stubs; wsl.exe is a stand-in (no WSL is asked).
function Test-DocsLeftOut {
    if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) { return }
    $problems = @()
    $oldLockDir = $env:RUYA_LOCK_DIR
    $dir = ""
    $linux = @("Test-RevertCheckCommandModes", "Test-LinuxBash", "Test-VmCheckRunner")
    # The fixture's own name for the compaction lock: the real disk may be compacted while this runs.
    $oldCompact = $env:RUYA_WSL_COMPACT_MUTEX
    $env:RUYA_WSL_COMPACT_MUTEX = "Local\RuyaOS-leftout-$([guid]::NewGuid().ToString('N'))"
    $compacting = $null
    try {
        $dir = New-DevFixture "docs-leftout" @'
function Invoke-Stub([string]$Name) { Record $Name $true }
function wsl.exe {
    Add-Content -LiteralPath (Join-Path $Repo "output\asked.txt") -Value "$args"
    if ($env:RUYA_FIXTURE_NOANSWER) { "Foutcode: Wsl/Service/WSAETIMEDOUT"; $global:LASTEXITCODE = -1 }
    elseif ($args -contains "check") { $global:LASTEXITCODE = 0 }
    elseif ($env:RUYA_FIXTURE_BUILD) { "4242 podman build fixture"; $global:LASTEXITCODE = 0 } else { $global:LASTEXITCODE = 1 }
}
function Use-KitLibraries { }
function Build-Apps { }
$Apps = @()

'@ @("lib-bash.ps1", "linux-bash.sh") -Keep "Test-ScriptSelfChecks"
        $env:RUYA_LOCK_DIR = Join-Path $dir "output\locks"
        $null = Save-ScriptFixture $dir
        $asked = Join-Path $dir "output\asked.txt"
        $dev = Join-Path $dir "scripts\dev.ps1"
        $cases = @(
            @{ Name = "a build"; Build = "1"; Args = @("docs"); Code = 3; Ran = $false; Asked = $true; Says = "NOT RUN: left out of docs: $($linux -join ', ')."; Why = "an image or disk build runs in WSL: 4242 podman build fixture" },
            @{ Name = "WSL does not answer"; Build = ""; NoAnswer = "1"; Args = @("docs"); Code = 3; Ran = $false; Asked = $true; Says = "NOT RUN: left out of docs: $($linux -join ', ')."; Why = "WSAETIMEDOUT" },
            @{ Name = "the disk is compacted"; Build = ""; Compacting = $true; Args = @("docs"); Code = 3; Ran = $false; Asked = $false; Says = "NOT RUN: left out of docs: $($linux -join ', ')."; Why = "free-space.ps1 is compacting" },
            @{ Name = "no build"; Build = ""; Args = @("docs"); Code = 0; Ran = $true; Asked = $true; Says = "ALL GREEN (docs)" },
            @{ Name = "-NoLinux"; Build = "1"; Args = @("docs", "-NoLinux"); Code = 0; Ran = $false; Asked = $false; Says = "PARTIAL PASS (docs -NoLinux, left out: $($linux -join ', '))" },
            @{ Name = "-NoLinux for test"; Build = ""; Args = @("test", "-NoLinux"); Code = 1; Ran = $false; Asked = $false; Says = "-NoLinux is for dev.ps1 docs only" }
        )
        foreach ($c in $cases) {
            Remove-Item -LiteralPath $asked -ErrorAction SilentlyContinue
            $env:RUYA_FIXTURE_BUILD = $c.Build
            $env:RUYA_FIXTURE_NOANSWER = $c.NoAnswer
            if ($c.Compacting) { $compacting = New-Object System.Threading.Mutex($true, $env:RUYA_WSL_COMPACT_MUTEX) }
            $callArgs = $c.Args
            try { $text = "$(& powershell.exe -NoProfile -File $dev @callArgs 2>&1)" -replace '\s+', ' '; $code = $LASTEXITCODE }
            finally {
                $env:RUYA_FIXTURE_BUILD = $null; $env:RUYA_FIXTURE_NOANSWER = $null
                if ($compacting) { $compacting.ReleaseMutex(); $compacting.Dispose(); $compacting = $null }
            }
            $wrong = @()
            if ($c.Why -and -not $text.Contains($c.Why)) { $wrong += "does not give the reason '$($c.Why)'" }
            if ($code -ne $c.Code) { $wrong += "exit $code, want $($c.Code)" }
            if (-not $text.Contains($c.Says)) { $wrong += "does not say '$($c.Says)'" }
            if ($text.Contains("ALL GREEN") -ne ($c.Name -eq "no build")) { $wrong += "ALL GREEN is there, or is not" }
            foreach ($n in $linux) {
                if ($text.Contains("ok: $n") -ne $c.Ran) { $wrong += "$n ran: $(-not $c.Ran)" }
                if ($c.Args[0] -eq "docs" -and $text.Contains("LEFT OUT: $n") -eq $c.Ran) { $wrong += "$n named as left out: $($c.Ran)" }
            }
            $queries = @(if (Test-Path -LiteralPath $asked) { Get-Content -LiteralPath $asked })
            if (($queries.Count -gt 0) -ne $c.Asked -or @($queries -notmatch 'linux-bash\.sh (check|builds)$').Count) { $wrong += "WSL was asked: $($queries -join ' ; ')" }
            if ($wrong) { $problems += "$($c.Name): $($wrong -join '; '): $text" }
        }
    } finally {
        $env:RUYA_LOCK_DIR = $oldLockDir
        $env:RUYA_WSL_COMPACT_MUTEX = $oldCompact
        if ($dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    if ($problems) { Write-Host "    $($problems -join "`n    ")" -ForegroundColor Yellow }
    Record "docs beside an image build self-check (no WSL job is started, also while WSL cannot be asked (no answer; a compaction starts no wsl.exe); each self-check left out is named and the run ends NOT RUN; -NoLinux ends PARTIAL; without a build all run, RUY-2337)" (-not $problems)
}

# The rules live in scripts\lint-vm-checks.ps1 (shared with CI): the lead-run VM check scripts (T-296).
function Test-VmChecks {
    Step "VM check lint (vm-*.sh syntax and exec bit, host tests on canned data, ISO check refusals)"
    # RUY-1217: the output is read, not only the exit code: only a complete run of the lint counts (Get-VmLintProblem).
    $lines = @(& (Join-Path $PSScriptRoot "lint-vm-checks.ps1") *>&1 | Out-String -Stream)
    $code = $LASTEXITCODE
    $lines | ForEach-Object { Write-Host $_ }
    $problems = @(Get-VmLintProblem ($lines -join "`n") $code)
    if ($code -eq 1) { $global:LinuxNoAnswer = $null }      # the lint has findings beside it: red
    if ($problems) { Write-Host "    VM check lint is not a complete run: $($problems -join '; ')" -ForegroundColor Yellow }
    Record "VM check lint" (-not $problems)
}

# The rules live in scripts\lint-dev-docs.ps1 (shared with CI): the developer guide (T-214).
function Test-DevDocs {
    Step "developer guide lint (docs\developers: links, code blocks, sources)"
    & (Join-Path $PSScriptRoot "lint-dev-docs.ps1")
    Record "developer guide lint" ($LASTEXITCODE -eq 0)

    # Self-check: a clean folder is accepted; each fixture below adds one mistake the lint must report.
    $lint = Join-Path $PSScriptRoot "lint-dev-docs.ps1"
    $chapter = @'
# A

Body, see [the other](other.md#other-chapter).

```python
print(1)
```

```xml
<a><b/></a>
```

```sh
if true; then echo hi; fi
```

```json
{"a": 1}
```

## Sources

Checked 2026-11-06.
'@
    $other = "# Other chapter`n`nText.`n`n## Sources`n`nChecked 2026-11-06.`n"
    $fence = '```'
    $cases = @(
        @{ name = "a clean folder"; a = $chapter; other = $other; expect = 0; text = "" },
        @{ name = "a broken link"; a = $chapter + "`n[x](missing.md)`n"; other = $other; expect = 1; text = "broken link: missing.md" },
        @{ name = "a broken anchor"; a = $chapter + "`n[x](other.md#nowhere)`n"; other = $other; expect = 1; text = "broken anchor" },
        @{ name = "a python syntax error"; a = $chapter + "`n${fence}python`ndef f(:`n${fence}`n"; other = $other; expect = 1; text = "python block does not parse" },
        @{ name = "a shell syntax error"; a = $chapter + "`n${fence}sh`nif then fi (`n${fence}`n"; other = $other; expect = 1; text = "fails bash -n" },
        @{ name = "ill-formed xml"; a = $chapter + "`n${fence}xml`n<a><b></a>`n${fence}`n"; other = $other; expect = 1; text = "not well-formed" },
        @{ name = "invalid json"; a = $chapter + "`n${fence}json`n{`"a`": }`n${fence}`n"; other = $other; expect = 1; text = "json block does not parse" },
        @{ name = "a chapter the README does not list"; a = $chapter; other = $other; extra = "orphan.md"; expect = 1; text = "is not listed" },
        @{ name = "a chapter without a Sources footer"; a = $chapter; other = "# Other chapter`n`nText.`n"; expect = 1; text = "no '## Sources'" },
        # T-297: the `/* sample: <path> */` C block must be the sample's own code, in order.
        @{ name = "a C block that is the sample's code"; a = $chapter + "`n${fence}c`n/* sample: s/game.c */`nint main(void) {`n...`n    return 0;`n}`n${fence}`n"; other = $other;
           files = @{ "s/game.c" = "#include <stdio.h>`nint main(void) {`n    puts(`"hi`");`n    return 0;`n}`n" }; expect = 0; text = "" },
        @{ name = "a C block whose code differs from the sample file"; a = $chapter + "`n${fence}c`n/* sample: s/game.c */`nint main(void) {`n    return 1;`n}`n${fence}`n"; other = $other;
           files = @{ "s/game.c" = "#include <stdio.h>`nint main(void) {`n    puts(`"hi`");`n    return 0;`n}`n" }; expect = 1; text = "line is not in s/game.c" },
        @{ name = "a C block that is the whole of a sample"; a = $chapter + "`n${fence}c`n/* sample: s/game.c (whole) */`n#include <stdio.h>`n`nint main(void) {`n    return 0;`n}`n${fence}`n"; other = $other;
           files = @{ "s/game.c" = "/* About it. */`n#include <stdio.h>`nint main(void) {`n    return 0;`n}`n" }; expect = 0; text = "" },
        @{ name = "a C block that lacks a line of the whole sample"; a = $chapter + "`n${fence}c`n/* sample: s/game.c (whole) */`n#include <stdio.h>`nint main(void) {`n    return 0;`n}`n${fence}`n"; other = $other;
           files = @{ "s/game.c" = "/* About it. */`n#include <stdio.h>`nint main(void) {`n    puts(`"hi`");`n    return 0;`n}`n" }; expect = 1; text = "is not the whole of s/game.c" },
        @{ name = "a QML block whose code differs from the sample file"; a = $chapter + "`n${fence}qml`n// sample: s/Page.qml`nItem { width: 2 }`n${fence}`n"; other = $other;
           files = @{ "s/Page.qml" = "import QtQuick`nItem { width: 1 }`n" }; expect = 1; text = "line is not in s/Page.qml" },
        # T-297: an AppStream example is compared with the sample's real metainfo (names and attributes, not text).
        @{ name = "an AppStream example with the sample's elements and other text"; a = $chapter + "`nThe file (``samples/s/data/x.metainfo.xml``):`n`n${fence}xml`n<component type=`"desktop-application`"><id>a</id><name>Other name</name><releases><release version=`"2`" date=`"2030-01-01`"/></releases></component>`n${fence}`n"; other = $other;
           files = @{ "samples/s/data/x.metainfo.xml" = "<component type=`"desktop-application`"><id>b</id><name>Name</name><releases><release version=`"1`" date=`"2026-11-06`"/></releases></component>`n" }; expect = 0; text = "" },
        @{ name = "an AppStream example with a renamed element"; a = $chapter + "`nThe file (``samples/s/data/x.metainfo.xml``):`n`n${fence}xml`n<component type=`"desktop-application`"><id>a</id><title>Name</title><releases><release version=`"1`" date=`"2026-11-06`"/></releases></component>`n${fence}`n"; other = $other;
           files = @{ "samples/s/data/x.metainfo.xml" = "<component type=`"desktop-application`"><id>b</id><name>Name</name><releases><release version=`"1`" date=`"2026-11-06`"/></releases></component>`n" }; expect = 1; text = "the example differs from samples/s/data/x.metainfo.xml" },
        @{ name = "an AppStream example that drops a required attribute"; a = $chapter + "`nThe file (``samples/s/data/x.metainfo.xml``):`n`n${fence}xml`n<component type=`"desktop-application`"><id>a</id><name>Name</name><releases><release version=`"1`"/></releases></component>`n${fence}`n"; other = $other;
           files = @{ "samples/s/data/x.metainfo.xml" = "<component type=`"desktop-application`"><id>b</id><name>Name</name><releases><release version=`"1`" date=`"2026-11-06`"/></releases></component>`n" }; expect = 1; text = "/component/releases/release[date,version]" }
    )
    # RUY-155: public API elements (org.ruyaos.Stability on a method, signal or property).
    $xmlHead = "<node><interface name=`"org.ruyaos.T1`">"
    $xmlTail = "</interface></node>`n"
    $pub = { param($ann) $xmlHead + "<method name=`"Do`">$ann</method><method name=`"Hidden`"/>" + $xmlTail }
    $stabOk = "<annotation name=`"org.ruyaos.Stability`" value=`"experimental`"/>"
    $sinceOk = "<annotation name=`"org.ruyaos.Since`" value=`"1`"/>"
    $spanDo = "`nUse ``org.ruyaos.T1.Do`` to do it.`n"
    $cases += @(
        @{ name = "a tagged and documented API element"; a = $chapter + $spanDo; other = $other;
           files = @{ "api/dbus/t1.xml" = (& $pub ($stabOk + $sinceOk)) }; expect = 0; text = "" },
        @{ name = "a tagged API element no chapter documents"; a = $chapter; other = $other;
           files = @{ "api/dbus/t1.xml" = (& $pub ($stabOk + $sinceOk)) }; expect = 1; text = "org.ruyaos.T1.Do is public but no chapter" },
        @{ name = "a bad Stability value"; a = $chapter + $spanDo; other = $other;
           files = @{ "api/dbus/t1.xml" = (& $pub ("<annotation name=`"org.ruyaos.Stability`" value=`"beta`"/>" + $sinceOk)) }; expect = 1; text = "org.ruyaos.T1.Do has org.ruyaos.Stability 'beta'" },
        @{ name = "a tagged element without Since"; a = $chapter + $spanDo; other = $other;
           files = @{ "api/dbus/t1.xml" = (& $pub $stabOk) }; expect = 1; text = "org.ruyaos.T1.Do has no integer org.ruyaos.Since" },
        @{ name = "a Since that is not an integer"; a = $chapter + $spanDo; other = $other;
           files = @{ "api/dbus/t1.xml" = (& $pub ($stabOk + "<annotation name=`"org.ruyaos.Since`" value=`"one`"/>")) }; expect = 1; text = "org.ruyaos.T1.Do has no integer org.ruyaos.Since" },
        @{ name = "an untagged element and an interface-level tag (private)"; a = $chapter; other = $other;
           files = @{ "api/dbus/t1.xml" = ($xmlHead + $stabOk + "<method name=`"Do`"/>" + $xmlTail) }; expect = 0; text = "" }
    )
    # RUY-467: an api/dbus file must be well-formed; "--" inside a comment is not.
    $cases += @(
        @{ name = "an api/dbus file with -- inside a comment"; a = $chapter; other = $other;
           files = @{ "api/dbus/t2.xml" = ($xmlHead + "<!-- runs ruya-devices --display-guard -->" + $xmlTail) }; expect = 1; text = "api/dbus/t2.xml: is not well-formed xml (line 1)" }
    )
    # RUY-105: a json block that is a whole play.json must satisfy api/play/play.schema.json.
    $playSchema = '{"type":"object","required":["format","id","run"],"additionalProperties":true,"properties":{"format":{"const":1},"id":{"type":"string","pattern":"^[a-z]+(\\.[a-z]+){2,}$"},"build":{"$ref":"#/$defs/build"},"run":{"type":"object","additionalProperties":false,"required":["runner"],"properties":{"runner":{"enum":["native","wine"]}}}},"$defs":{"build":{"type":"integer","minimum":1}}}'
    $runnerSchema = '{"type":"object","additionalProperties":false,"required":["format","family","kind"],"properties":{"format":{"const":1},"family":{"type":"string"},"kind":{"enum":["wine","proton"]}}}'
    $manifestBlock = { param($m) $chapter + "`n${fence}json`n$m`n${fence}`n" }
    $cases += @(
        @{ name = "a play.json block that satisfies the schema"; a = (& $manifestBlock '{"format":1,"id":"com.example.game","build":3,"run":{"runner":"wine"}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 0; text = "" },
        @{ name = "a play.json block below a minimum"; a = (& $manifestBlock '{"format":1,"id":"com.example.game","build":0,"run":{"runner":"wine"}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 1; text = "play.json block does not satisfy play.schema.json: /build: below 1" },
        @{ name = "a play.json block with a value outside an enum"; a = (& $manifestBlock '{"format":1,"id":"com.example.game","run":{"runner":"dos"}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 1; text = "/run/runner: not one of the allowed values" },
        @{ name = "a play.json block with an unknown key in a strict object"; a = (& $manifestBlock '{"format":1,"id":"com.example.game","run":{"runner":"wine","extra":true}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 1; text = "/run/extra: false schema" },
        @{ name = "a play.json block that fails a pattern"; a = (& $manifestBlock '{"format":1,"id":"Game","run":{"runner":"wine"}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 1; text = "/id: does not match" },
        @{ name = "a play.json block with a fractional integer"; a = (& $manifestBlock '{"format":1,"id":"com.example.game","build":1.5,"run":{"runner":"wine"}}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 1; text = "/build: not a integer" },
        @{ name = "a json block that is not a play.json is only parsed"; a = (& $manifestBlock '{"format":1,"other":true}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema }; expect = 0; text = "" },
        # RUY-898: a whole runner.json (format, family and kind) is checked against its own schema.
        @{ name = "a runner.json block that satisfies its schema"; a = (& $manifestBlock '{"format":1,"family":"wine","kind":"wine"}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema; "api/play/runner.schema.json" = $runnerSchema }; expect = 0; text = "" },
        @{ name = "a runner.json block with a kind outside the enum"; a = (& $manifestBlock '{"format":1,"family":"wine","kind":"native"}'); other = $other;
           files = @{ "api/play/play.schema.json" = $playSchema; "api/play/runner.schema.json" = $runnerSchema }; expect = 1; text = "runner.json block does not satisfy runner.schema.json: /kind: not one of the allowed values" }
    )
    # RUY-2205: a whole slot.json of a save (format and current) is checked against api/saves/slot.schema.json.
    $slotSchema = '{"type":"object","required":["format","current"],"properties":{"format":{"const":1},"current":{"type":"object","required":["n"],"properties":{"n":{"type":"integer","minimum":0}}}}}'
    $cases += @(
        @{ name = "a slot.json block that satisfies its schema"; a = (& $manifestBlock '{"format":1,"current":{"n":7}}'); other = $other;
           files = @{ "api/saves/slot.schema.json" = $slotSchema }; expect = 0; text = "" },
        @{ name = "a slot.json block without its number"; a = (& $manifestBlock '{"format":1,"current":{"title":"x"}}'); other = $other;
           files = @{ "api/saves/slot.schema.json" = $slotSchema }; expect = 1; text = "slot.json block does not satisfy slot.schema.json" }
    )
    # RUY-36: a sample's `# sample: <path>` python block is the sample's own code, like the C block.
    $pySample = "import os`ndef pick(root):`n    return None`n"
    $cases += @(
        @{ name = "a python block that is the sample's code"; a = $chapter + "`n${fence}python`n# sample: s/run.py`ndef pick(root):`n    # ...`n    return None`n${fence}`n"; other = $other;
           files = @{ "s/run.py" = $pySample }; expect = 0; text = "" },
        @{ name = "a python block whose code differs from the sample file"; a = $chapter + "`n${fence}python`n# sample: s/run.py`ndef pick(root):`n    return 1`n${fence}`n"; other = $other;
           files = @{ "s/run.py" = $pySample }; expect = 1; text = "line is not in s/run.py" }
    )
    # RUY-36: a sample Flatpak manifest that names the console's runner point must match the image
    # (the point and branch of commit.rs, the runner folders of image/play/runners/).
    $commitFx = "pub const PLAY_EXTENSION_BRANCH: &str = `"1`";`npub const RUNNER_EXTENSION: &str = `"org.ruyaos.Play.Runner`";`n"
    $runnerFx = "image/play/runners/ProtonGE11/runner.json"
    $manifestFx = { param($id, $keys) "{`"app-id`":`"org.example.App`",`"add-extensions`":{`"$id`":{`"directory`":`"runners`",$keys}}}`n" }
    $goodKeys = "`"version`":`"1`",`"subdirectories`":true,`"no-autodownload`":true"
    $runnerFiles = { param($manifest) @{ "services/ruya-play/src/service/commit.rs" = $commitFx; $runnerFx = "{}"; "samples/s/app.json" = $manifest } }
    $cases += @(
        @{ name = "a sample manifest with the runner point"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner" $goodKeys)); expect = 0; text = "" },
        @{ name = "a sample manifest with one runner id of the image"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner.ProtonGE11" "`"version`":`"1`",`"no-autodownload`":true")); expect = 0; text = "" },
        @{ name = "a sample manifest whose runner id is changed"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner.ProtonGE99" "`"version`":`"1`",`"no-autodownload`":true")); expect = 1; text = "names a runner that is not in image/play/runners/" },
        @{ name = "a sample manifest whose runner point is misspelled"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runnr" $goodKeys)); expect = 1; text = "neither org.ruyaos.Play.Runner nor one of its ids" },
        @{ name = "a sample manifest whose runner point has another branch"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner" "`"version`":`"2`",`"subdirectories`":true,`"no-autodownload`":true")); expect = 1; text = "the image's branch is '1'" },
        @{ name = "a sample manifest whose runner point mounts no subdirectories"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner" "`"version`":`"1`",`"no-autodownload`":true")); expect = 1; text = "must set subdirectories to true" },
        @{ name = "a sample manifest that would download the runner"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner" "`"version`":`"1`",`"subdirectories`":true")); expect = 1; text = "must set no-autodownload to true" },
        # RUY-36 round 2: the extensions of other vendors are not checked, a pinned id is one runner
        # (no subdirectories), and only an org.ruyaos.* extension makes a manifest a runner sample.
        @{ name = "a sample manifest with the runner point and an unrelated extension"; a = $chapter; other = $other;
           files = (& $runnerFiles ("{`"app-id`":`"org.example.App`",`"add-extensions`":{`"org.ruyaos.Play.Runner`":{`"directory`":`"runners`",$goodKeys},`"org.freedesktop.Platform.Compat.i386`":{`"directory`":`"lib/i386-linux-gnu`",`"version`":`"26.08`"}}}`n")); expect = 0; text = "" },
        @{ name = "a sample manifest with a pinned runner id that sets subdirectories"; a = $chapter; other = $other;
           files = (& $runnerFiles (& $manifestFx "org.ruyaos.Play.Runner.ProtonGE11" $goodKeys)); expect = 1; text = "is one runner and must not set subdirectories" },
        @{ name = "a sample manifest that only names the console's id in its app-id"; a = $chapter; other = $other;
           files = (& $runnerFiles "{`"app-id`":`"org.ruyaos.Play.Runner.Tool`",`"command`":`"x`"}`n"); expect = 0; text = "" }
    )
    # RUY-1315: samples/chip8's test ROM is never shipped: a .ch8 anywhere under image/ is a finding
    # (any case), a .ch8 elsewhere (the sample's own folder) is not.
    $cases += @(
        @{ name = "a .ch8 file under image/"; a = $chapter; other = $other;
           files = @{ "image/rootfs/usr/share/ruyaos/roms/test.ch8" = "x" }; expect = 1; text = "image/rootfs/usr/share/ruyaos/roms/test.ch8: is a CHIP-8 ROM under image/" },
        @{ name = "a .CH8 file under image/ in any case"; a = $chapter; other = $other;
           files = @{ "image/play/Game.CH8" = "x" }; expect = 1; text = "image/play/Game.CH8: is a CHIP-8 ROM under image/" },
        @{ name = "a .ch8 file in the sample's folder and other files under image/"; a = $chapter; other = $other;
           files = @{ "samples/chip8/tests/test.ch8" = "x"; "image/rootfs/usr/share/ruyaos/systems.toml" = "x" }; expect = 0; text = "" }
    )
    # RUY-656: apis.json carries the normalised argument signature of each element.
    $sigXml = $xmlHead + "<method name=`"Do`"><arg name=`"a`" type=`"s`" direction=`"in`"/><arg name=`"b`" type=`"i`"/><arg name=`"r`" type=`"b`" direction=`"out`"/>$stabOk$sinceOk</method>" +
        "<signal name=`"Sig`"><arg name=`"x`" type=`"s`"/><arg name=`"y`" type=`"u`"/>$stabOk$sinceOk</signal>" +
        "<property name=`"Prop`" type=`"as`" access=`"read`">$stabOk$sinceOk</property>" + $xmlTail
    $cases += @(
        @{ name = "apis.json carries method, signal and property signatures"; a = $chapter + "`n``org.ruyaos.T1.Do`` ``org.ruyaos.T1.Sig`` ``org.ruyaos.T1.Prop``.`n"; other = $other;
           files = @{ "api/dbus/t1.xml" = $sigXml }; expect = 0; text = "";
           sigs = @{ "Do" = "in:a:s,b:i;out:r:b"; "Sig" = "x:s,y:u"; "Prop" = "as:read" } }
    )
    foreach ($c in $cases) {
        $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-devdocs-fx-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $fx | Out-Null
        [IO.File]::WriteAllText((Join-Path $fx "README.md"), "# Guide`n`n| Chapter |`n|---|`n| [A](a.md) |`n| [Other](other.md) |`n")
        [IO.File]::WriteAllText((Join-Path $fx "a.md"), $c.a)
        [IO.File]::WriteAllText((Join-Path $fx "other.md"), $c.other)
        if ($c.extra) { [IO.File]::WriteAllText((Join-Path $fx $c.extra), $other) }
        if ($c.files) {
            foreach ($rel in $c.files.Keys) {
                $dest = Join-Path $fx ($rel -replace '/', [IO.Path]::DirectorySeparatorChar)
                New-Item -ItemType Directory -Force (Split-Path -Parent $dest) | Out-Null
                [IO.File]::WriteAllText($dest, $c.files[$rel])
            }
        }
        $out = & $lint -Dir $fx -Repo $fx *>&1 | Out-String
        $code = $LASTEXITCODE
        $sigOk = $true
        if ($c.sigs) {
            $list = New-Object System.Collections.Generic.List[object]
            foreach ($x in (ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $fx "output\apis.json"))))) { $list.Add($x) }
            foreach ($k in $c.sigs.Keys) {
                $e = $list | Where-Object { $_.member -eq $k }
                if (-not $e -or $e.signature -ne $c.sigs[$k]) { $sigOk = $false; Write-Host "    signature of $k is '$($e.signature)', expected '$($c.sigs[$k])'" }
            }
        }
        Remove-Item -Recurse -Force $fx
        $ok = ($code -eq $c.expect) -and $out.Contains($c.text) -and $sigOk
        if (-not $ok) { Write-Host $out }
        Record "developer guide lint self-check ($($c.name): $(if ($c.expect -eq 0) { 'accepted' } else { 'rejected' }))" $ok
    }

    # RUY-158: -Samples -SkipSample leaves a sample out and says so; without it the same sample
    # (a Makefile whose test cannot pass) is a finding, whether make is installed or not.
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-devdocs-fx-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force (Join-Path $fx "samples\s") | Out-Null
    [IO.File]::WriteAllText((Join-Path $fx "README.md"), "# Guide`n`n| Chapter |`n|---|`n| [A](a.md) |`n| [Other](other.md) |`n")
    [IO.File]::WriteAllText((Join-Path $fx "a.md"), $chapter)
    [IO.File]::WriteAllText((Join-Path $fx "other.md"), $other)
    [IO.File]::WriteAllText((Join-Path $fx "samples\s\Makefile"), "test:`n`tfalse`n")
    $skipOut = & $lint -Dir $fx -Repo $fx -Samples -SkipSample s *>&1 | Out-String
    $skipCode = $LASTEXITCODE
    # RUY-1308: CI's `pwsh -File ... -SkipSample a,b` hands the list over as one string.
    $listOut = & $lint -Dir $fx -Repo $fx -Samples -SkipSample "other,s" *>&1 | Out-String
    $listCode = $LASTEXITCODE
    $runOut = & $lint -Dir $fx -Repo $fx -Samples *>&1 | Out-String
    $runCode = $LASTEXITCODE
    Remove-Item -Recurse -Force $fx
    $ok = ($skipCode -eq 0) -and $skipOut.Contains("samples/s: make test not run here (-SkipSample)") -and ($listCode -eq 0) -and $listOut.Contains("samples/s: make test not run here (-SkipSample)") -and ($runCode -eq 1) -and $runOut.Contains("samples/s")
    if (-not $ok) { Write-Host $skipOut; Write-Host $listOut; Write-Host $runOut }
    Record "developer guide lint self-check (-SkipSample leaves a sample out and says so, one or a comma list; without it the sample is run)" $ok
}

# RUY-625: scripts\api-changelog.ps1 diffs the public elements of two sets of api/dbus files.
function Test-ApiChangelog {
    Step "API changelog self-check"
    $script = Join-Path $PSScriptRoot "api-changelog.ps1"
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-apichg-" + [guid]::NewGuid().ToString("N"))
    $mk = {
        param($name, $body)
        $d = Join-Path $fx $name
        New-Item -ItemType Directory -Force $d | Out-Null
        [IO.File]::WriteAllText((Join-Path $d "t.xml"), "<node><interface name=`"org.ruyaos.T1`">$body</interface></node>`n")
        return $d
    }
    $ann = { param($s, $n) "<annotation name=`"org.ruyaos.Stability`" value=`"$s`"/><annotation name=`"org.ruyaos.Since`" value=`"$n`"/>" }
    $oldBody = "<method name=`"Keep`">" + (& $ann "experimental" 1) + "</method><method name=`"Bump`">" + (& $ann "experimental" 1) + "</method><method name=`"Old`">" + (& $ann "stable" 1) + "</method><method name=`"Gone`">" + (& $ann "stable" 1) + "</method><method name=`"Private`"/>"
    $newBody = "<method name=`"Keep`">" + (& $ann "experimental" 1) + "</method><method name=`"Bump`">" + (& $ann "experimental" 2) + "</method><method name=`"Old`">" + (& $ann "deprecated" 1) + "</method><signal name=`"Fresh`">" + (& $ann "experimental" 2) + "</signal><method name=`"Private`"/><method name=`"Private2`"/>"
    $oldDir = & $mk "old" $oldBody
    $newDir = & $mk "new" $newBody
    $out = & $script -OldApiDir $oldDir -NewApiDir $newDir *>&1 | Out-String
    $ok = $out.Contains("org.ruyaos.T1.Fresh") -and $out.Contains("### Added") -and
          $out.Contains("org.ruyaos.T1.Bump") -and $out.Contains("### Changed") -and $out.Contains("since 1 -> 2") -and
          $out.Contains("### Deprecated") -and $out.Contains("org.ruyaos.T1.Old") -and
          $out.Contains("org.ruyaos.T1.Gone") -and $out.Contains("### Removed") -and
          $out.Contains("## API level 2") -and
          -not $out.Contains("T1.Keep") -and -not $out.Contains("Private")
    if (-not $ok) { Write-Host $out }
    Record "API changelog self-check (added, changed, deprecated and removed elements are listed by level; private and unchanged are not)" $ok
    $same = & $script -OldApiDir $oldDir -NewApiDir $oldDir *>&1 | Out-String
    $okSame = $same.Trim() -eq "no public API changes"
    if (-not $okSame) { Write-Host $same }
    Record "API changelog self-check (identical sets print 'no public API changes')" $okSame
    # RUY-656: a changed argument type and a gained argument are reported with both signatures.
    $m = { param($name, $args1) "<method name=`"$name`">$args1" + (& $ann "experimental" 1) + "</method>" }
    $oldSig = & $mk "oldsig" ((& $m "Typed" "<arg name=`"a`" type=`"s`"/>") + (& $m "Gains" "<arg name=`"a`" type=`"s`"/>") + (& $m "Same" "<arg name=`"a`" type=`"s`"/>"))
    $newSig = & $mk "newsig" ((& $m "Typed" "<arg name=`"a`" type=`"i`"/>") + (& $m "Gains" "<arg name=`"a`" type=`"s`"/><arg name=`"b`" type=`"s`"/>") + (& $m "Same" "<arg name=`"a`" type=`"s`"/>"))
    $sgOut = & $script -OldApiDir $oldSig -NewApiDir $newSig *>&1 | Out-String
    $okSig = $sgOut.Contains("### Changed") -and
             $sgOut.Contains("org.ruyaos.T1.Typed") -and $sgOut.Contains("in:a:s;out:") -and $sgOut.Contains("in:a:i;out:") -and
             $sgOut.Contains("org.ruyaos.T1.Gains") -and $sgOut.Contains("in:a:s,b:s;out:") -and
             -not $sgOut.Contains("T1.Same")
    if (-not $okSig) { Write-Host $sgOut }
    Record "API changelog self-check (a changed argument type and a gained argument are Changed, with both signatures)" $okSig
    Remove-Item -Recurse -Force $fx

    # Refs: the same script reads two git refs (this repo's HEAD against itself: nothing changed).
    $head = & $script HEAD HEAD *>&1 | Out-String
    Record "API changelog self-check (the same ref twice prints 'no public API changes')" ($head.Trim() -eq "no public API changes")
}

# RUY-158: every public element of org.ruyaos.Platform1.xml has a conformance case. The public
# elements come from the apis.json that Test-DevDocs wrote (lint-dev-docs.ps1, the one parser of
# the stability tags; not run here, as this step reads no docs: test-parts.json); the
# cases from ruya-platform-conformance. The run against the mock needs a
# Linux session bus (scripts/conformance.sh, CI's samples job).
function Test-Conformance {
    Step "Platform conformance coverage (a case for every public Platform1 element)"
    $apis = Join-Path $Repo "output\apis.json"
    if (-not (Test-Path $apis)) {
        Record "conformance coverage: no output\apis.json yet, run 'dev.ps1 step Test-DevDocs' first (it writes it)" $false
        return
    }
    Push-Location $Services
    try { Invoke-ConformanceCoverage $apis } finally { Pop-Location }
}

# Test-Conformance's runs, in services\.
function Invoke-ConformanceCoverage([string]$apis) {
    $runner = { param($file) cargo run -q --locked -p ruya-platform --features dev-mock --bin ruya-platform-conformance -- coverage --apis $file 2>&1 | Out-String }
    $out = & $runner $apis
    $code = $LASTEXITCODE
    if ($code -ne 0) { Write-Host $out }
    Record "conformance coverage of api\dbus\org.ruyaos.Platform1.xml" ($code -eq 0)

    # Self-check: a fixture contract with one more tagged element, documented, so lint-dev-docs
    # lists it: the coverage must fail and name it.
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-conformance-fx-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force (Join-Path $fx "api\dbus") | Out-Null
    $xml = [IO.File]::ReadAllText((Join-Path $Repo "api\dbus\org.ruyaos.Platform1.xml"))
    $extra = "    <method name=`"Extra`">`n      <annotation name=`"org.ruyaos.Stability`" value=`"experimental`"/>`n      <annotation name=`"org.ruyaos.Since`" value=`"1`"/>`n    </method>`n  </interface>"
    $at = $xml.IndexOf("  </interface>")
    $xml = $xml.Substring(0, $at) + $extra + $xml.Substring($at + "  </interface>".Length)
    [IO.File]::WriteAllText((Join-Path $fx "api\dbus\org.ruyaos.Platform1.xml"), $xml)
    # The fixture's chapter documents every public element the real run listed (apis.json, from the
    # one tag parser) and the extra one, so only the missing case can fail it.
    # (Windows PowerShell's ConvertFrom-Json writes a JSON array as one object: piping the variable
    # enumerates it.)
    $listed = [IO.File]::ReadAllText($apis) | ConvertFrom-Json
    $public = $listed | Where-Object { $_.file -like "*/org.ruyaos.Platform1.xml" }
    $names = @($public | ForEach-Object { "``$($_.interface).$($_.member)``" }) + "``org.ruyaos.Platform1.Lifecycle.Extra``"
    [IO.File]::WriteAllText((Join-Path $fx "README.md"), "# Guide`n`n| Chapter |`n|---|`n| [A](a.md) |`n")
    [IO.File]::WriteAllText((Join-Path $fx "a.md"), "# A`n`n$($names -join ' ')`n`n## Sources`n`nChecked 2026-11-23.`n")
    & (Join-Path $PSScriptRoot "lint-dev-docs.ps1") -Dir $fx -Repo $fx *>&1 | Out-Null
    $lintCode = $LASTEXITCODE
    $out = & $runner (Join-Path $fx "output\apis.json")
    $code = $LASTEXITCODE
    Remove-Item -Recurse -Force $fx
    $ok = ($lintCode -eq 0) -and ($code -ne 0) -and $out.Contains("no conformance case for org.ruyaos.Platform1.Lifecycle.Extra")
    if (-not $ok) { Write-Host "    lint exit $lintCode, coverage exit $code"; Write-Host $out }
    Record "conformance coverage self-check (a new tagged element without a case is named)" $ok
}

# The rules live in scripts\lint-tests.ps1 (shared with CI).
function Test-QmlTests {
    Step "test lint (no key presses in unbounded loops)"
    & (Join-Path $PSScriptRoot "lint-tests.ps1")
    Record "test lint" ($LASTEXITCODE -eq 0)
}

# One module: qmllint in its context (zero warnings) and the test member lint over its tests (the rules live in
# scripts\lint-test-members.ps1, shared with CI). $Rsp is the response file its build wrote; $Name "" is the shell.
function Test-ModuleLints([string]$Name, [string]$Rsp, [string]$TestDir, [string]$CanaryType) {
    $module = if ($Name) { " ($Name)" } else { "" }
    Step "qmllint and test member lint$module"
    $lint = Invoke-QmlLint "@$Rsp"
    # The report goes through Write-Host (the information stream), so a run redirected to a file keeps it.
    if ($lint.Text) { Write-Host $lint.Text }
    Record "qmllint$module" ($lint.ExitCode -eq 0)
    & $TestMemberLint -RspFile $Rsp -TestDir $TestDir -CanaryType $CanaryType
    Record "test member lint$(if ($Name) { " ($Name's tests)" })" ($LASTEXITCODE -eq 0)
}
$TestMemberLint = Join-Path $PSScriptRoot "lint-test-members.ps1"
# After Do-Build (any target) for the shell, which holds RuyaKit too; after Build-Apps for an app.
function Test-ShellLints {
    Test-ModuleLints "" (Join-Path $ShellBuild ".rcc\qmllint\ruyashell.rsp") (Join-Path $Repo "shell\tests") "Storage"
    Test-KitLints (Join-Path $ShellBuild "kit")
}
function Test-KitLints([string]$Build) {
    Test-ModuleLints "RuyaKit" (Join-Path $Build ".rcc\qmllint\ruyakit.rsp") (Join-Path $Repo "shell\kit\tests") "Theme"
}
function Test-AppLints($App) {
    Test-ModuleLints $App.Name (Join-Path (Get-AppBuild $App) ".rcc\qmllint\$($App.Module).rsp") (Join-Path (Join-Path $Repo $App.Dir) "tests") "Theme"
}
# The lints of what `qml` and `kit` built (RUY-2077: three findings reached main behind green targeted runs). Not in a
# revert check: it asks whether a test sees the mutation, and a lint's red would read as CAUGHT.
function Test-TargetedLints([string]$Mode, $App) {
    if ($env:RUYA_REVERT_CHECK_PID) { Write-Host "    no lints in a revert check: the tests alone judge the mutation"; return }
    if ($App) { Test-AppLints $App } elseif ($Mode -eq "kit") { Test-KitLints $KitBuild } else { Test-ShellLints }
}

# Self-check: a finding of either lint makes the run red, each targeted mode lints its own modules (the mode calls it
# after its tests) and a revert check none.
function Test-TargetedLintsSelfCheck {
    $savedFailures = $script:Failures; $savedPid = $env:RUYA_REVERT_CHECK_PID
    $env:RUYA_REVERT_CHECK_PID = $null
    $app = [pscustomobject]@{ Name = "Fixture"; Dir = "apps\fixture"; Module = "fixture" }
    $wrong = @()
    try {
        # The functions called below see these stand-ins (dynamic scope).
        function Step([string]$Name) { }
        function Invoke-QmlLint([string]$Target) { return @{ ExitCode = $qmllintCode; Text = "" } }
        $TestMemberLint = { param($RspFile, $TestDir, $CanaryType) $global:LASTEXITCODE = $memberCode }
        foreach ($case in @(@(0, 0, ""), @(1, 0, "qmllint (X)"), @(0, 1, "test member lint (X's tests)"))) {
            $qmllintCode = $case[0]; $memberCode = $case[1]
            $script:Failures = @()
            Test-ModuleLints "X" "x.rsp" "tests" "Theme" 6>&1 | Out-Null
            if (($script:Failures -join ", ") -cne $case[2]) { $wrong += "exit codes $($case[0]) and $($case[1]) gave '$($script:Failures -join ', ')'" }
        }
        function Test-ModuleLints([string]$Name, [string]$Rsp) { $linted.Add("$Name@$Rsp") }
        foreach ($case in @(
            @("qml", $null, "", "@$ShellBuild\.rcc\qmllint\ruyashell.rsp, RuyaKit@$ShellBuild\kit\.rcc\qmllint\ruyakit.rsp"),
            @("kit", $null, "", "RuyaKit@$KitBuild\.rcc\qmllint\ruyakit.rsp"),
            @("qml", $app, "", "Fixture@$(Get-AppBuild $app)\.rcc\qmllint\fixture.rsp"),
            @("qml", $null, "1", ""), @("kit", $null, "1", ""), @("qml", $app, "1", ""))) {
            $linted = New-Object Collections.Generic.List[string]
            $env:RUYA_REVERT_CHECK_PID = $case[2]
            Test-TargetedLints $case[0] $case[1] 6>&1 | Out-Null
            if (($linted -join ", ") -cne $case[3]) { $wrong += "$($case[0])$(if ($case[1]) { ' -App' })$(if ($case[2]) { ' in a revert check' }) linted '$($linted -join ', ')'" }
        }
    } finally {
        $script:Failures = $savedFailures; $env:RUYA_REVERT_CHECK_PID = $savedPid
    }
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "dev.ps1"), [ref]$null, [ref]$null)
    $modes = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.SwitchStatementAst] -and $n.Condition.Extent.Text -eq '$Command' }, $true) | ForEach-Object { $_.Clauses }
    foreach ($mode in "qml", "kit") {
        $body = $modes | Where-Object { $_.Item1.Extent.Text -eq "`"$mode`"" } | ForEach-Object { $_.Item2 }
        $called = $body -and $body.Find({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq "Test-TargetedLints" }, $true)
        if (-not $called) { $wrong += "the mode $mode does not call Test-TargetedLints" }
    }
    $wrong | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    Record "targeted lints self-check (qml and kit end red on a qmllint or member lint finding; a revert check lints nothing)" ($wrong.Count -eq 0)
}

# The test member lint's self-check; it needs the shell build's qmllint response file, so it runs after Do-Build.
function Test-TestMembers {
    Step "test member lint self-check"
    $rspFile = Join-Path $ShellBuild ".rcc\qmllint\ruyashell.rsp"
    $lint = $TestMemberLint

    # The lint must reject a test that waits on a member Storage does not expose (the
    # T-184 round-1 mistake: `wait(Storage.groupWindowMs + 200)` waited nothing because QML could
    # not see the member), a wait whose timeout is NaN from a typo on the shell, and accept
    # the same test reading a member that exists.
    $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fixture | Out-Null
    $bad = Join-Path $fixture "tst_bad.qml"
    $head = "import QtQuick`nimport QtTest`nimport RuyaShell`nItem {`n    TestCase {`n        name: `"Fixture`"`n"
    $tail = "    }`n}`n"
    $cases = @{
        "an unexposed singleton member" = "        function test_x() { wait(Storage.noSuchWindowMs + 200) }`n"
        "a misspelled shell property" = "        property Shell shell: null`n        function test_x() { tryVerify(() => shell.currentPag === `"`") }`n"
        "a nested function (qmllint stops checking the file)" = "        function test_x() {`n            function run(id) { const s = id.status }`n            run(1)`n        }`n"
    }
    $allRejected = $true
    foreach ($k in $cases.Keys) {
        [IO.File]::WriteAllText($bad, $head + $cases[$k] + $tail, (New-Object System.Text.UTF8Encoding($false)))
        & $lint -RspFile $rspFile -TestDir $fixture 6>&1 | Out-Null
        if ($LASTEXITCODE -ne 1) { Write-Host "    lint accepted: $k" -ForegroundColor Yellow; $allRejected = $false }
    }
    # The same tests reading members that exist, and the two context properties of the test
    # engine, are clean.
    $good = "        property Shell shell: null`n        function test_x() {`n            verify(windowGuard.ensureActive() === `"`")`n            wait(Storage.groupWindowMs + 200)`n            tryVerify(() => shell.currentPage === `"`")`n            if (shotsDir) skip(`"x`")`n        }`n"
    [IO.File]::WriteAllText($bad, $head + $good + $tail, (New-Object System.Text.UTF8Encoding($false)))
    $goodOut = & $lint -RspFile $rspFile -TestDir $fixture 6>&1
    $accepted = ($LASTEXITCODE -eq 0)
    Remove-Item -Recurse -Force $fixture
    if (-not $accepted) { $goodOut | ForEach-Object { Write-Host "    $_" } }
    Record "test member lint self-check (rejects unexposed reads, accepts exposed ones)" ($allRejected -and $accepted)
}

# The rules live in scripts\lint-sound-themes.ps1 (T-227): the generator, the bundled and example
# themes and the checker's fixtures. It runs the built ruya-shell, so it comes after the build.
function Test-SoundThemes {
    Step "sound themes (generator, bundled and example theme, checker fixtures)"
    & (Join-Path $PSScriptRoot "lint-sound-themes.ps1") -Exe (Join-Path $ShellBuild "Release\ruya-shell.exe")
    Record "sound theme lint" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-icons.ps1 (shared with CI).
function Test-Icons {
    Step "icon lint (shell\kit\fonts\icons.txt and the Icon.qml table agree)"
    & (Join-Path $PSScriptRoot "lint-icons.ps1")
    Record "icon lint" ($LASTEXITCODE -eq 0)
}

# Every character the shell shows must be in the bundled Inter cuts (T-145; pure Python, no packages).
function Test-FontCoverage {
    Step "font coverage (every character in shell\qml, i18n and src is in the Inter cuts)"
    $py = Get-Command python -ErrorAction SilentlyContinue
    if (-not $py) {
        Write-Host "FAIL: python is not on PATH; scripts\check-font-coverage.py needs it" -ForegroundColor Red
        Record "font coverage (python missing)" $false
        return
    }
    & $py.Source -I (Join-Path $PSScriptRoot "check-font-coverage.py") (Join-Path $PSScriptRoot "..")
    Record "font coverage" ($LASTEXITCODE -eq 0)
    # T-297: the overlap geometry on hand-made outlines (two overlapping squares flagged, two disjoint not).
    & $py.Source -I (Join-Path $PSScriptRoot "check-font-coverage.py") --self-test
    Record "font coverage self-test (overlap helper: overlapping squares flagged, disjoint ones not)" ($LASTEXITCODE -eq 0)
}

# The game settings schema (RUY-406): the sample, the mock game's file and the chapter's example pass
# api\settings\game-settings.schema.json, and the schema refuses the bad cases (pure Python, no packages).
function Test-GameSettingsSchema {
    Step "game settings schema (sample, mock game, chapter example; refusals)"
    $py = Get-Command python -ErrorAction SilentlyContinue
    if (-not $py) {
        Write-Host "FAIL: python is not on PATH; scripts\check-game-settings-schema.py needs it" -ForegroundColor Red
        Record "game settings schema (python missing)" $false
        return
    }
    & $py.Source -I (Join-Path $PSScriptRoot "check-game-settings-schema.py") (Join-Path $PSScriptRoot "..")
    Record "game settings schema" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-looks.ps1 (shared with CI): the avatars of looks.toml and their files (RUY-2359).
function Test-Looks {
    Step "looks lint (avatars: catalogue and files, licence, contrast on every profile colour; self-test)"
    & (Join-Path $PSScriptRoot "lint-looks.ps1") -SelfTest
    Record "looks lint" ($LASTEXITCODE -eq 0)
}

# The installer erases only the chosen drive (RUY-2404): scripts\lint-installer-disks.ps1 (shared with CI) and the
# host tests of image\bib\installer-disks.py on made-up drives (pure Python, no packages).
function Test-InstallerDisks {
    Step "installer drives (lint and self-test; the choice of the one erased drive on made-up drives)"
    & (Join-Path $PSScriptRoot "lint-installer-disks.ps1") -SelfTest
    Record "installer drive lint" ($LASTEXITCODE -eq 0)
    $py = Get-Command python -ErrorAction SilentlyContinue
    if (-not $py) {
        Write-Host "FAIL: python is not on PATH; scripts\test-installer-disks.py needs it" -ForegroundColor Red
        Record "installer drive tests (python missing)" $false
        return
    }
    $old = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $out = & $py.Source -I (Join-Path $PSScriptRoot "test-installer-disks.py") 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $old
    if ($code -ne 0) { $out | ForEach-Object { Write-Host "  $_" } }
    Record "installer drive tests" ($code -eq 0)
}

# Every QML file is named in 04-design-system.md (or on the baseline): scripts\lint-spec-components.ps1 (shared with CI).
function Test-SpecComponents {
    Step "spec lint (every shell\qml file is named in 04-design-system.md)"
    & (Join-Path $PSScriptRoot "lint-spec-components.ps1")
    Record "spec lint" ($LASTEXITCODE -eq 0)

    # Self-check: a new, unlisted component must be rejected.
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-spec-fx-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fx | Out-Null
    Set-Content -LiteralPath (Join-Path $fx "BrandNewThing.qml") -Value "import QtQuick`nItem {}" -Encoding UTF8
    & (Join-Path $PSScriptRoot "lint-spec-components.ps1") -QmlDir $fx 6>&1 | Out-Null
    $rejected = ($LASTEXITCODE -eq 1)
    Remove-Item -Recurse -Force $fx
    Record "spec lint self-check (rejects an unlisted component)" $rejected
}

# RUY-889: no new copied block of 80+ tokens in shell, services or scripts: scripts\lint-duplicates.ps1 (shared with CI).
# The rules live in scripts\lint-adr-refs.ps1 (shared with CI, which runs it with pwsh): RUY-1921.
function Test-AdrRefs {
    Step "ADR reference lint (every ADR, amendment and point named in a tracked file is in 00-overview.md)"
    & (Join-Path $PSScriptRoot "lint-adr-refs.ps1")
    Record "ADR reference lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-adr-refs.ps1") -SelfTest
    Record "ADR reference lint self-test" ($LASTEXITCODE -eq 0)
}

# The rules live in scripts\lint-stream-rules.ps1 (shared with CI): the sound files of ADR-074 point 2 (RUY-2535, RUY-2536).
function Test-StreamRules {
    Step "stream rules lint (both sound servers drop the same properties from an app's stream; every app is marked, the script that reads the mark is required)"
    & (Join-Path $PSScriptRoot "lint-stream-rules.ps1")
    Record "stream rules lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-stream-rules.ps1") -SelfTest
    Record "stream rules lint self-test (a missing key, an extra key, a value that is not null, a list that is not found, another match, an unmarked address, an optional script)" ($LASTEXITCODE -eq 0)
}

function Test-Duplicates {
    Step "duplicate-code lint (new copied blocks fail; old ones are on the baseline)"
    & (Join-Path $PSScriptRoot "lint-duplicates.ps1")
    Record "duplicate lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-duplicates.ps1") -SelfTest
    Record "duplicate lint self-check (rejects a planted copy, passes a near-copy, shrinks the baseline)" ($LASTEXITCODE -eq 0)
}

# RUY-1404: shell\kit (RuyaKit) reaches no shell code and shares no file with it: scripts\lint-kit-boundary.ps1
# (shared with CI). No build needed, so `docs` runs it too (revert-check -Mode docs).
function Test-KitBoundary {
    Step "kit boundary lint (shell\kit reaches no shell code, no QtNetwork or QtDBus, and shares no file with it, RUY-1404)"
    & (Join-Path $PSScriptRoot "lint-kit-boundary.ps1")
    Record "kit boundary lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-kit-boundary.ps1") -SelfTest
    Record "kit boundary lint self-test (a member access, a shell type, an import of RuyaShell, a shell #include, a QtNetwork or QtDBus include, a QtMultimedia include outside the cue player, a cue player include in the kit, an app or a sample, a SoundEffect, a duplicate basename, a source in both modules and a kit file named like a shell singleton are caught; in an app, RUY-1408: an import of RuyaShell, a shell #include and a file copied from the shell or the kit)" ($LASTEXITCODE -eq 0)
}

# RUY-1733: the hint bar's dimmed rule lives in ControlState.resolveHints only (ADR-054): scripts\lint-hint-resolver.ps1
# (shared with CI) refuses a hint list filtered by `dimmed` or a hints binding conditioned on it anywhere else.
function Test-HintResolver {
    Step "hint resolver lint (no hint list is filtered by dimmed outside ControlState.resolveHints, RUY-1733)"
    & (Join-Path $PSScriptRoot "lint-hint-resolver.ps1")
    Record "hint resolver lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-hint-resolver.ps1") -SelfTest
    Record "hint resolver lint self-test (a filter by dimmed or by the accept verb and a hints binding conditioned on dimmed, one line or several, are caught; a hint-ok line, a plain binding and ControlState.qml pass)" ($LASTEXITCODE -eq 0)
}

# RUY-1613: every QML module of C++ types calls ruya_guard_stale_qmltypes (the Visual Studio generator skips
# qmltyperegistrar on the first build after a header changed): scripts\lint-qmltypes-guard.ps1 (shared with CI).
function Test-QmlTypesGuard {
    Step "QML type registration guard lint (every module of C++ types has ruya_guard_stale_qmltypes, RUY-1613)"
    & (Join-Path $PSScriptRoot "lint-qmltypes-guard.ps1")
    Record "qmltypes guard lint" ($LASTEXITCODE -eq 0)
    & (Join-Path $PSScriptRoot "lint-qmltypes-guard.ps1") -SelfTest
    Record "qmltypes guard lint self-test (a module with headers and no guard is caught; a guarded one, a QML-only one and a commented call are judged right)" ($LASTEXITCODE -eq 0)
}

# RUY-2080: a lint's C# in a session that has already run another version of it, as after a revert-check.ps1 mutation.
function Test-LintCSharp {
    Step "lint C# self-check (changed source is compiled again, the same source is not)"
    . (Join-Path $PSScriptRoot "lib-lint.ps1")
    $types = foreach ($n in 1, 2, 1) { Get-CSharpType "LintProbe" "using System; public static class LintProbe { public static int Answer() { return $n; } }" }
    Record "lint C# self-check (each version answers for itself: 1, 2, 1)" ((@($types | ForEach-Object { $_::Answer() }) -join ",") -eq "1,2,1" -and $types[0] -eq $types[2])
}

# RUY-2080: the member lint's base type rule (its other rules have their fixtures in Test-Tokens).
function Test-QmlMembers {
    Step "QML member lint self-test (a property that a project base type already has)"
    & (Join-Path $PSScriptRoot "lint-qml-members.ps1") -SelfTest
    Record "QML member lint self-test (a delegate two levels under the kit's card, inline components, code that only looks like it)" ($LASTEXITCODE -eq 0)
}

# RUY-1408: the QML lints read the first-party apps by default (apps\<app>\qml, apps\<app>\tests). Each lint runs
# with only -Root on a temporary repo whose one finding is in an app, and must find it.
function Test-AppLintCoverage {
    Step "App lint coverage self-check (the QML lints read apps\*, RUY-1408)"
    $cases = [ordered]@{
        "lint-tokens.ps1" = @("apps\demo\qml\Bad.qml", "import QtQuick`nRectangle { color: `"#336699`" }`n")
        "lint-glyph-actions.ps1" = @("apps\demo\qml\Bad.qml", "import QtQuick`nItem {`n    readonly property var hints: [{ button: `"A`", text: qsTr(`"Select`") }]`n}`n")
        "lint-hint-resolver.ps1" = @("apps\demo\qml\Bad.qml", "import QtQuick`nItem {`n    readyHints: dimmed ? [] : [{ action: `"accept`", text: qsTr(`"Open`") }]`n}`n")
        "lint-setting-notes.ps1" = @("apps\demo\qml\BadPane.qml", "import QtQuick`nItem {`n    Text {`n        font.pixelSize: Theme.typeCaption * u`n        wrapMode: Text.Wrap`n    }`n}`n")
        "lint-qml-members.ps1" = @("apps\demo\tests\tst_bad.qml", "import QtQuick`nItem {`n    readonly property string state: `"x`"`n}`n")
        "lint-tests.ps1" = @("apps\demo\tests\tst_bad.qml", "import QtTest`nTestCase {`n    function test_x() {`n        while (!list.activeFocus)`n            keyClick(Qt.Key_Down)`n    }`n}`n")
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    foreach ($lint in $cases.Keys) {
        $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-app-lints-" + [guid]::NewGuid().ToString("N"))
        # A clean file in each folder: a lint that found nothing to read ends red too (RUY-2054).
        $clean = @{ "shell\qml\CleanPane.qml" = "Item { }"; "shell\kit\qml\Clean.qml" = "Item { }"; "shell\tests\tst_clean.qml" = "Item { }"
                    "shell\qml\themes\ThemeSet.qml" = "QtObject { required property color ink }"; "shell\qml\themes\Themes.qml" = "QtObject { readonly property var tokenNames: [`"ink`"] }" }
        foreach ($k in $clean.Keys) {
            New-Item -ItemType Directory -Force (Split-Path -Parent (Join-Path $fx $k)) | Out-Null
            [IO.File]::WriteAllText((Join-Path $fx $k), "import QtQuick`n$($clean[$k])`n", $utf8)
        }
        $file = Join-Path $fx $cases[$lint][0]
        New-Item -ItemType Directory -Force (Split-Path -Parent $file) | Out-Null
        [IO.File]::WriteAllText($file, $cases[$lint][1], $utf8)
        $said = @(& (Join-Path $PSScriptRoot $lint) -Root $fx 6>&1 | ForEach-Object { "$_" }) -join "`n"
        $found = ($LASTEXITCODE -eq 1) -and $said.Contains((Split-Path -Leaf $file)) -and -not $said.Contains("stopped by an exception")
        if (-not $found) { Write-Host "    ${lint}: exit $LASTEXITCODE, $said" -ForegroundColor Yellow }
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
        Record "app lint coverage self-check ($lint finds a finding planted in $($cases[$lint][0]))" $found
    }
}

# RUY-2176: the lints that need no build, seconds each. `test` runs them before its long parts, so a small red shows in
# the first minutes; and as a core step, so it is no part's red.
function Test-SourceLints {
    Test-CiLines
    Test-Tokens
    Test-Icons
    Test-SpecComponents
    Test-FontCoverage
    Test-InstallerDisks
    Test-Looks
    Test-QmlTests
    Test-ExceptionTraps
    Test-LinuxPaths
    Test-AppLintCoverage
    Test-LintCSharp
    Test-QmlMembers
    Test-Duplicates
    Test-KitBoundary
    Test-QmlTypesGuard
    Test-SharedHomes
    Test-RegexAnchors
    Test-ToastTitles
    Test-DesignExports
    Test-HintResolver
    Test-AppTable
    Test-PrivateState
    Test-FlatpakGlobal
    Test-BusPolicies
    Test-AdrRefs
    Test-StreamRules
}

# RUY-2293: scripts\wait-for.sh, the agents' one way to wait, in Git's bash. No case depends on a time: the step
# between two looks is a stand-in `sleep` where the case is about what happens during it.
function Test-WaitFor {
    . (Join-Path $PSScriptRoot "lib-bash.ps1")
    $bash = Find-Bash
    if (-not $bash) { Record "wait-for self-check: no bash found (Git for Windows' bash.exe)" $false; return }
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-waitfor-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $fx | Out-Null
    # As PowerShell 5.1's > and Tee-Object write it: UTF-16 with a byte order mark and CRLF.
    Set-Content -LiteralPath (Join-Path $fx "a log.txt") -Value "start", "done: 7" -Encoding Unicode
    $driver = @'
cd "$1" || exit 9
w=$2
run() { echo "== $1"; shift; "$@" 2>&1; echo "exit $?"; }
run utf16 bash "$w" "a log.txt" '^start' 60
echo go > grow.txt
run meanwhile bash -c 'sleep() { echo DONE >> grow.txt; }; export -f sleep; exec bash "$0" grow.txt "^DONE$" 60' "$w"
printf 'one\ntwo\nthree\n' > short.txt
run late bash "$w" short.txt never 3
run nofile bash "$w" none.txt never 1
# A step that takes 200 s of the clock ends the longest wait, whatever was asked: one step, not a count of them.
run clock bash -c 'sleep() { echo x >> steps.txt; SECONDS=$((SECONDS + 200)); }; export -f sleep; exec bash "$0" short.txt never 9999' "$w"
echo "steps $(wc -l < steps.txt)"
run pattern bash "$w" short.txt 'x(' 1
run args bash "$w" short.txt
'@
    $driverPath = Join-Path $fx "driver.sh"
    [IO.File]::WriteAllText($driverPath, ($driver -replace "`r", "") + "`n", (New-Object System.Text.UTF8Encoding($false)))
    $argv = @($driverPath, $fx, (Join-Path $PSScriptRoot "wait-for.sh") | ForEach-Object { "`"$($_ -replace '\\', '/')`"" })
    $r = Invoke-NativeCaptured $bash $argv "wait-for" -LimitMin 3
    $case = @{}
    foreach ($part in (($r.Text -replace "`r", "") -split '(?m)^== ')) {
        if ($part -match '(?s)^(\w+)\n(.*)$') { $case[$Matches[1]] = $Matches[2].TrimEnd() }
    }
    $bad = @()
    $want = [ordered]@{
        utf16     = '^FOUND after \d+ s\nstart\ndone: 7\nexit 0$'
        meanwhile = '^FOUND after \d+ s\ngo\nDONE\nexit 0$'
        late      = '^STILL WAITING after \d+ s\ntwo\nthree\nexit 1$'
        nofile    = '^NO FILE after \d+ s: none\.txt [^\n]*\nexit 3$'
        clock     = '^STILL WAITING after 2\d\d s\ntwo\nthree\nexit 1\nsteps 1$'
        pattern   = '(?s)usage: wait-for\.sh.*\nexit 2$'
        args      = '(?s)^usage: wait-for\.sh.*\nexit 2$'
    }
    foreach ($name in $want.Keys) { if ("$($case[$name])" -notmatch $want[$name]) { $bad += "${name}: $($case[$name])" } }
    if ($bad) { Write-Host "    $($bad -join "`n    ")" -ForegroundColor Yellow }
    Record "wait-for self-check (found at once in a UTF-16 log and while waiting; not in time; no such file; by the clock, at most 180 s; wrong arguments)" (-not $bad)
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
}

# RUY-2293: scripts\cache-gaps.py on its own made-up session logs (pure Python, no packages).
function Test-CacheGaps {
    $py = Get-Command python -ErrorAction SilentlyContinue
    if (-not $py) {
        Write-Host "FAIL: python is not on PATH; scripts\cache-gaps.py needs it" -ForegroundColor Red
        Record "cache-gaps self-check (python missing)" $false
        return
    }
    & $py.Source -I (Join-Path $PSScriptRoot "cache-gaps.py") --self-test
    Record "cache-gaps self-check (an expired cache, a compaction, a resumed agent, waits asked and run, --since)" ($LASTEXITCODE -eq 0)
}

# RUY-2337: whether a self-check that starts a job in WSL runs. `docs` starts none while an image or disk build runs
# there, while it cannot ask whether one does, or with -NoLinux, and names each one it left out; `test`, `shell` and `step` run it as ever (RUY-2092).
function Use-LinuxSelfCheck([string]$Name) {
    if ($Command -ne "docs") { return $true }
    $why = "-NoLinux"
    if (-not $NoLinux) {
        . (Join-Path $PSScriptRoot "lib-bash.ps1")
        $asked = Get-LinuxBuild
        if (-not $asked.Build -and -not $asked.Why) { return $true }
        $why = if ($asked.Why) { "could not ask WSL for image or disk builds: $($asked.Why)" } else { "an image or disk build runs in WSL: $($asked.Build)" }
    }
    $script:LeftOut += $Name
    Write-Host "    LEFT OUT: $Name ($why)" -ForegroundColor Yellow
    return $false
}

# RUY-660: the self-checks of the scripts themselves need no build, so `docs` runs them too (revert-check
# -Mode docs relies on it).
function Test-ScriptSelfChecks {
    Test-GreenMarker
    Test-GateProof
    Test-ExceptionStops
    Test-PartReuse
    Step "Shard runner self-check (T-463)"
    Test-QmlShardRunner
    Step "Revert check self-check (RUY-654)"
    Test-RevertCheckPiping
    Step "Revert check restore self-check (RUY-752)"
    Test-RevertCheckRestore
    Step "Revert check killed run self-check (RUY-2049)"
    Test-RevertCheckKilled
    Step "Revert check command modes self-check (RUY-1221)"
    if (Use-LinuxSelfCheck "Test-RevertCheckCommandModes") { Test-RevertCheckCommandModes }
    Step "Revert check kit mode self-check (RUY-1849)"
    Test-RevertCheckKitMode
    Step "Revert check image-data mode self-check (RUY-1891)"
    Test-RevertCheckImageDataMode
    Step "Revert check sdk mode self-check (RUY-2476)"
    Test-RevertCheckSdkMode
    Step "Libretro catalogue refresh self-check (RUY-1891)"
    Test-RefreshLibretroCatalogue
    Step "lost-tests self-test (RUY-2337)"
    Test-LostTests
    Step "Find-Bash self-check (RUY-1231)"
    Test-FindBash
    Step "Linux bash self-check (RUY-1968)"
    if (Use-LinuxSelfCheck "Test-LinuxBash") { Test-LinuxBash }
    Step "WSL no answer self-check (RUY-2337)"
    Test-LinuxNoAnswer
    Step "VM check runner self-check (RUY-1393)"
    if (Use-LinuxSelfCheck "Test-VmCheckRunner") { Test-VmCheckRunner }
    Step "docs beside an image build self-check (RUY-2337)"
    Test-DocsLeftOut
    Step "VM check lint verdict and quick-switch lint (RUY-1217)"
    Test-VmLintVerdict
    Step "Shots filter and retry self-check (RUY-511)"
    Test-ShotsFilterAndRetry
    Test-ShotsFreshness
    Test-StageTimesFormat
    Test-NativeCapture
    Test-NativeCaptureStalls
    Test-NativeCaptureLimit
    Step "services\target limit self-check (RUY-2066)"
    Test-RustTargetLimit
    Test-CMakeConfigureCapture
    Test-QmlNameParsing
    Step "Targeted lints self-check (RUY-2077)"
    Test-TargetedLintsSelfCheck
    Step "wait-for self-check (RUY-2293)"
    Test-WaitFor
    Step "cache-gaps self-check (RUY-2293)"
    Test-CacheGaps
    Test-TranslationSelfCheck
    Test-LUpdateProjectSelfCheck
    Step "worktree reuse self-check (RUY-2346)"
    Test-WorktreeReuse
}

# RUY-2346: what the lead's lane reuse keeps and moves out of output\; the cases are in the script.
function Test-WorktreeReuse {
    & (Join-Path $PSScriptRoot "worktree-reuse.ps1") -SelfTest
    Record "worktree reuse self-check (another ticket's loose files leave output\, the same ticket's stay; no link is followed)" ($LASTEXITCODE -eq 0)
}

# RUY-1586: the stage table lists a long step with its share, sums the steps under 1 s into one line and
# prints nothing for a step that is not there.
function Test-StageTimesFormat {
    $steps = @(
        [pscustomobject]@{ Name = "Rust: tests"; Sec = 150.0 },
        [pscustomobject]@{ Name = "tiny a"; Sec = 0.25 },
        [pscustomobject]@{ Name = "tiny b"; Sec = 0.5 },
        [pscustomobject]@{ Name = "Qt Quick tests (offscreen)"; Sec = 50.0 })
    $lines = @(Format-StageTimes $steps 200.0)
    $ok = ($lines.Count -eq 4) `
        -and ($lines[0] -eq "stage times (4 steps, 200 s wall):") `
        -and ($lines[1] -match '^\s+150 s\s+75\.0 %\s+Rust: tests$') `
        -and ($lines[2] -match '^\s+50 s\s+25\.0 %\s+Qt Quick tests \(offscreen\)$') `
        -and ($lines[3] -match '^\s+1 s\s+2 steps under 1 s each$') `
        -and (-not ($lines -match 'tiny'))
    Record "stage times table (long steps with their share, short ones summed)" $ok
}

# Runs qmllint on one target (a .qml file, or "@<response file>") and returns the exit code and the whole
# report. --max-warnings 0: without it qmllint exits 0 even when it reports warnings.
# Through Invoke-NativeCaptured (RUY-582, RUY-1223): qmllint's Info/Warning lines go to stderr.
function Invoke-QmlLint([string]$Target) {
    Invoke-NativeCaptured (Get-Command qmllint).Source @("--max-warnings", "0", "`"$Target`"") "qmllint"
}

# Self-check (RUY-1657): a tool that writes to stderr and exits non-zero comes back as its text and its exit
# code, a quiet one as an empty text; and neither leaves an error record behind (PowerShell 5.1 would wrap
# a native stderr line in a NativeCommandError record, `cargo deny` printed a stack trace around its warnings).
function Test-NativeCapture {
    $ps = (Get-Command powershell).Source
    $errBefore = $global:Error.Count
    $bad = Invoke-NativeCaptured $ps @("-NoProfile", "-Command", "`"[Console]::Error.WriteLine('deny-fixture finding'); exit 3`"") "native-capture-selfcheck"
    $good = Invoke-NativeCaptured $ps @("-NoProfile", "-Command", "`"exit 0`"") "native-capture-selfcheck"
    $ok = ($bad.ExitCode -eq 3) -and ($bad.Text -eq "deny-fixture finding") -and ($good.ExitCode -eq 0) -and (-not $good.Text) `
        -and ($global:Error.Count -eq $errBefore)
    if (-not $ok) { Write-Host "    bad: exit $($bad.ExitCode), text '$($bad.Text)'; good: exit $($good.ExitCode), text '$($good.Text)'; new errors $($global:Error.Count - $errBefore)" -ForegroundColor Yellow }
    Record "native capture self-check (stderr comes back as text and an exit code, with no error record)" $ok
}

# Self-check (RUY-2197): past -LimitMin a step ends with everything it started, also a process whose parent is gone. The
# clock passes the limit when that process has written its pid, so a slow PC decides nothing.
function Test-NativeCaptureLimit {
    $ps = (Get-Command powershell).Source
    $fx = Join-Path $Repo "output\native-capture-limit-fixture"
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $pidFile = Join-Path $fx "orphan.pid"
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $start = "`$i = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', '-NoProfile {0}'; `$i.UseShellExecute = `$false; `$c = [Diagnostics.Process]::Start(`$i)`n"
    $middle = Join-Path $fx "middle.ps1"
    [IO.File]::WriteAllText($middle, ($start -f "-Command Start-Sleep 120") + "[IO.File]::WriteAllText('$($pidFile -replace "'", "''")', [string]`$c.Id)`n", $utf8)
    $top = Join-Path $fx "top.ps1"
    [IO.File]::WriteAllText($top, ($start -f "-File `"$($middle -replace "'", "''")`"") + "`$c.WaitForExit(); 'middle gone'; Start-Sleep 120`n", $utf8)
    $topOut = Join-Path $Repo "output\native-capture-limit.out.txt"
    $clock = { if ((Read-SharedText $topOut) -match "middle gone") { 5 } else { 0 } }
    $orphan = $null; $one = $null
    try {
        $r = Invoke-NativeCaptured $ps @("-NoProfile", "-File", "`"$top`"") "native-capture-limit" $clock -LimitMin 5
        $orphanPid = [int](Get-Content -LiteralPath $pidFile)
        $orphan = Get-Process -Id $orphanPid -ErrorAction SilentlyContinue
        $orphanGone = -not $orphan -or $orphan.WaitForExit(10000)
        $quick = Invoke-NativeCaptured $ps @("-NoProfile", "-Command", "`"exit 3`"") "native-capture-limit" -LimitMin 5
        # The list of survivors is read from the job: it names a process that is there, and none once it is ended.
        $job = New-ProcessJob
        $one = Start-Process $ps -ArgumentList "-NoProfile", "-Command", "Start-Sleep 120" -NoNewWindow -PassThru
        $null = $one.Handle
        $null = [RuyaOS.ProcessJob]::AssignProcessToJobObject($job, $one.Handle)
        $listed = @(Get-ProcessJobPids $job) -contains $one.Id
        $left = @(Stop-ProcessJob $job)
        $null = [RuyaOS.ProcessJob]::CloseHandle($job)
        $ok = $r.LimitHit -and $orphanGone -and $r.Survivors.Count -eq 0 -and $listed -and $left.Count -eq 0 -and $one.HasExited `
            -and -not $quick.LimitHit -and $quick.ExitCode -eq 3
        if (-not $ok) { Write-Host "    limit hit $($r.LimitHit), orphan gone $orphanGone, survivors '$($r.Survivors -join ', ')'; one process: listed $listed, left '$($left -join ', ')', exited $($one.HasExited); a quick step: limit hit $($quick.LimitHit), exit $($quick.ExitCode)" -ForegroundColor Yellow }
    } finally {
        foreach ($q in $orphan, $one) { if ($q -and -not $q.HasExited) { $q.Kill() } }
    }
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    Record "native capture limit self-check (a step past its limit ends with a process whose parent is gone; one inside it keeps its exit code)" $ok
}

# Self-check (RUY-1714): a step returns when its own process exits even though a child it left behind (the
# stand-in for vctip.exe) still holds the inherited output handles; a step silent for RUYA_STALL_MINUTES prints
# one STALLED line naming it and is not killed; a step that keeps writing prints none. Nothing here is decided by how
# fast the PC is (RUY-2048): the children end on a flag file, and the writing step's clock is counted in its own lines.
function Test-NativeCaptureStalls {
    $fx = Join-Path $Repo "output\native-capture-stall-fixture"
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $ps = (Get-Command powershell).Source
    $pidFile = Join-Path $fx "orphan.pid"
    # The parent starts a child with no redirection (it inherits the parent's output handles), notes its pid, exits.
    $parentScript = Join-Path $fx "parent.ps1"
    [IO.File]::WriteAllText($parentScript, @"
`$i = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', '-NoProfile -Command Start-Sleep 120'
`$i.UseShellExecute = `$false
`$c = [Diagnostics.Process]::Start(`$i)
[IO.File]::WriteAllText('$($pidFile -replace "'", "''")', [string]`$c.Id)
'parent done'
exit 4
"@, $utf8)
    $stallScript = Join-Path $fx "silent.ps1"
    # Both children wait for their flag file: 2 min at most, so a rule that never fires ends the check red, not hung.
    $untilFlag = "`$w = [Diagnostics.Stopwatch]::StartNew(); while (-not (Test-Path -LiteralPath '{0}') -and `$w.Elapsed.TotalMinutes -lt 2) {{ Start-Sleep -Milliseconds 100 }}`n"
    $stallFlag = Join-Path $fx "stalled"; $chattyFlag = Join-Path $fx "seen"
    [IO.File]::WriteAllText($stallScript, "'start'`n$($untilFlag -f $stallFlag)'end'`n", $utf8)
    $chattyScript = Join-Path $fx "chatty.ps1"
    [IO.File]::WriteAllText($chattyScript, "1..8 | ForEach-Object { 'tick'; Start-Sleep -Milliseconds 300 }`n$($untilFlag -f $chattyFlag)", $utf8)
    # 0.6 of the limit goes by per line written, so 4.8 limits in all, and none between two lines. The step may end once
    # the loop has looked three times after the last line.
    $chattyOut = Join-Path $Repo "output\native-capture-chatty.out.txt"
    $looks = @{ Last = 0 }
    $lineClock = {
        $lines = [regex]::Matches((Read-SharedText $chattyOut), "tick").Count
        if ($lines -eq 8 -and (++$looks.Last) -eq 3) { [IO.File]::WriteAllText($chattyFlag, "") }
        return 0.03 * 0.6 * $lines
    }
    # And one where 0.6 of the limit goes by per look, for ten looks after the step's only line: silent for long, one line.
    $silentOut = Join-Path $Repo "output\native-capture-once.out.txt"
    $turns = @{ All = 0; Quiet = 0 }
    $lookClock = {
        if ((Read-SharedText $silentOut) -match "start" -and (++$turns.Quiet) -eq 10) { [IO.File]::WriteAllText($stallFlag, "") }
        return 0.03 * 0.6 * (++$turns.All)
    }
    $savedStall = $env:RUYA_STALL_MINUTES
    $orphanPid = 0
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $o = Invoke-NativeCaptured $ps @("-NoProfile", "-File", "`"$parentScript`"") "native-capture-orphan"
        $orphanSec = $sw.Elapsed.TotalSeconds
        if (Test-Path $pidFile) { $orphanPid = [int][IO.File]::ReadAllText($pidFile) }
        $orphanAlive = $orphanPid -gt 0 -and [bool](Get-Process -Id $orphanPid -ErrorAction SilentlyContinue)
        $env:RUYA_STALL_MINUTES = "0.03"   # 1.8 s
        $all = @(Invoke-NativeCaptured $ps @("-NoProfile", "-File", "`"$stallScript`"") "native-capture-silent" 6>&1 |
            ForEach-Object { if ("$_" -match '^STALLED: ') { [IO.File]::WriteAllText($stallFlag, "") }; $_ })
        $silent = $all | Where-Object { $_ -isnot [Management.Automation.InformationRecord] }
        $stalled = @($all | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$_" } | Where-Object { $_ -match '^STALLED: ' })
        Remove-Item -LiteralPath $stallFlag -ErrorAction SilentlyContinue
        $all = @(Invoke-NativeCaptured $ps @("-NoProfile", "-File", "`"$stallScript`"") "native-capture-once" $lookClock 6>&1)
        $once = @($all | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$_" } | Where-Object { $_ -match '^STALLED: ' })
        $all = @(Invoke-NativeCaptured $ps @("-NoProfile", "-File", "`"$chattyScript`"") "native-capture-chatty" $lineClock 6>&1)
        $chatty = $all | Where-Object { $_ -isnot [Management.Automation.InformationRecord] }
        $chattyStalled = @($all | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$_" } | Where-Object { $_ -match '^STALLED: ' })
    } finally {
        if ($orphanPid -gt 0) { Stop-Process -Id $orphanPid -Force -ErrorAction SilentlyContinue }   # by pid, never by name
        if ($null -eq $savedStall) { Remove-Item Env:\RUYA_STALL_MINUTES -ErrorAction SilentlyContinue } else { $env:RUYA_STALL_MINUTES = $savedStall }
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    $ok = ($o.ExitCode -eq 4) -and ($o.Text -match 'parent done') -and $orphanAlive
    Record "native capture returns when the step's process exits, though an orphan child keeps its output handles open (RUY-1714)" $ok
    if (-not $ok) { Write-Host "    orphan: exit $($o.ExitCode), $([int]$orphanSec) s, child alive $orphanAlive, text '$($o.Text)'" -ForegroundColor Yellow }
    $ok = ($silent.ExitCode -eq 0) -and ($silent.Text -match 'end') -and ($stalled.Count -eq 1) -and ($once.Count -eq 1) -and ($turns.Quiet -ge 10) `
        -and ($stalled[0] -match '^STALLED: .+ silent for 0\.03 min \(native-capture-silent, pid \d+, children: ')
    Record "a step silent for RUYA_STALL_MINUTES prints one STALLED line naming it and is not killed (RUY-1714)" $ok
    if (-not $ok) { Write-Host "    silent: exit $($silent.ExitCode), text '$($silent.Text)', STALLED lines: $($stalled -join ' | '); in ten looks: $($once -join ' | ')" -ForegroundColor Yellow }
    $ok = ($chattyStalled.Count -eq 0) -and $looks.Last -ge 3 -and ([regex]::Matches($chatty.Text, "tick").Count -eq 8)
    Record "a step that keeps writing prints no STALLED line (RUY-1714)" $ok
    if (-not $ok) { Write-Host "    writing: $($looks.Last) looks after the last line, text '$($chatty.Text)', STALLED lines: $($chattyStalled -join ' | ')" -ForegroundColor Yellow }
}

# Self-check (RUY-1660): a configure whose CMake prints a warning on stderr stays green, shows the warning as
# plain text and leaves no error record behind (a fresh build folder printed a NativeCommandError block).
function Test-CMakeConfigureCapture {
    $fx = Join-Path $Repo "output\cmake-configure-fixture"
    Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Join-Path $fx "src") | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $fx "src\CMakeLists.txt"), "cmake_minimum_required(VERSION 3.16)`nproject(Fixture NONE)`nmessage(WARNING `"fixture-configure-warning`")`n", $utf8)
    $savedCMake = $script:CMake; $savedFailures = $script:Failures; $script:Failures = @()
    $script:CMake = Find-CMake
    $errBefore = $global:Error.Count
    $log = Initialize-CMakeBuild "cmake configure fixture" (Join-Path $fx "src") (Join-Path $fx "build with space") @("-DFIXTURE_DEFINE=a b") 6>&1 | Out-String
    $ok = ($script:Failures.Count -eq 0) -and ($log -match "fixture-configure-warning") -and ($global:Error.Count -eq $errBefore) `
        -and (Test-Path (Join-Path $fx "build with space\CMakeCache.txt"))
    $script:CMake = $savedCMake; $script:Failures = $savedFailures
    if (-not $ok) { Write-Host "    configure log: $log; new errors $($global:Error.Count - $errBefore)" -ForegroundColor Yellow }
    Record "cmake configure self-check (a CMake warning on stderr is plain text, the step stays green, no error record)" $ok
}

# Self-check (RUY-1223): a file with an unqualified access gives a non-zero exit code and its warning text
# comes back; a clean file gives exit code 0 and no text.
function Test-QmlLintCapture {
    $fx = Join-Path $Repo "output\qmllint-fixture"
    New-Item -ItemType Directory -Force -Path $fx | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $fx "Bad.qml"), "import QtQuick`nItem {`n    property int a: undefinedName`n}`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $fx "Good.qml"), "import QtQuick`nItem {`n    property int a: 1`n}`n", $utf8)
    $bad = Invoke-QmlLint (Join-Path $fx "Bad.qml")
    $good = Invoke-QmlLint (Join-Path $fx "Good.qml")
    Remove-Item -Recurse -Force $fx
    $ok = ($bad.ExitCode -ne 0) -and ($bad.Text -match "Unqualified access") -and ($good.ExitCode -eq 0) -and (-not $good.Text)
    if (-not $ok) { Write-Host "    bad: exit $($bad.ExitCode), text '$($bad.Text)'; good: exit $($good.ExitCode), text '$($good.Text)'" -ForegroundColor Yellow }
    Record "qmllint capture self-check (a warning comes back as text and a red exit code, a clean file as neither)" $ok
}

function Do-Shell {
    Do-Build
    Test-SoundThemes
    Test-ShellLints
    Test-TestMembers
    Test-QmlLintCapture
    Test-RuyaKitModule
    Test-Apps
    # After Test-Apps: the apps' catalogues need their builds.
    Test-Translations
    # T-462: the probe path of `shots` (a window that presents no frames stops it), without a display:
    # the window is never shown, so the probe must report "no frames" even though offscreen draws.
    Step "Display probe self-check (no frames -> asleep)"
    Record "display probe self-check (a window that presents no frames is reported)" ((Test-DisplayPresentsFrames -NoFrames -Offscreen) -eq 3)
    Step "Qt Quick tests (offscreen)"
    Run-QmlTests $null
}

# RUY-1404 (ADR-015 A2): RuyaKit as the runtime extension carries it, a SHARED module configured from
# shell\kit alone into its own build folder; tst_ruyakit links neither the kit nor its plugin, loads the
# module from that folder offscreen, instantiates every type of the generated qmldir and checks that
# ThemeSource and the kit's other singletons resolve. RUY-1469: tst_ruyakit_hooks links the shared
# library and registers test providers (ThemeSource, Sfx, InputSource): the host hooks' own tests.
# RUY-1784 (A3.3): tst_kitpads tests the kit's private pad library (RuyaKitPads: PadMapper, PadDevices),
# RUY-2200: tst_kitcues its private cue player (RuyaKitCues).
# RUY-1407 (ADR-015 A3.1): the same build makes RuyaPlatform (shell\kit\platform), the Platform1 bindings;
# tst_ruyaplatform runs its QML tests on the mock backends, tst_platform_contract checks its member table
# against api\dbus\org.ruyaos.Platform1.xml and the facades against the table; tst_boxart (RUY-1800) plays the door for the box art's loader. RUY-1783 (ADR-015 A4): the same
# build makes RuyaAppHost (shell\kit\apphost), the app's host library; tst_ruyaapphost is its conformance test, tst_apphost_library loads the built library.
function Test-RuyaKitModule {
    Step "RuyaKit, RuyaPlatform and RuyaAppHost (shell\kit alone, SHARED; their tests offscreen)"
    Build-RuyaKitModule
    if ($LASTEXITCODE -ne 0) { return }
    Invoke-KitRunners @($KitRunners.Keys)
}

# The kit build's test executables and their labels (RUY-1849: `dev.ps1 kit tst_x` and revert-check -Mode kit name them).
# Not every one prints a Totals line: the exit code is the result.
$KitRunners = [ordered]@{
    "tst_ruyakit" = "RuyaKit dynamic module test (tst_ruyakit)"
    "tst_ruyakit_hooks" = "RuyaKit host hooks test (tst_ruyakit_hooks: test theme, sound and input providers, art fetchers)"
    "tst_kitpads" = "RuyaKit pad library (tst_kitpads: the navigation table, the device source's teardown, the app's pad1 mode)"
    "tst_kitcues" = "RuyaKit cue player (tst_kitcues: the WAV reader, the mixer, a stalled and a changed output, the connection to the sound server)"
    "tst_ruyaplatform" = "RuyaPlatform bindings on their mocks (tst_ruyaplatform: Lifecycle, RomsManage, SavesManage)"
    "tst_platform_contract" = "RuyaPlatform contract (tst_platform_contract: member table = Platform1.xml, facades = table)"
    "tst_boxart" = "RuyaPlatform box art (tst_boxart: the loader's batches, rate and refusals, the cache, the picture checks)"
    "tst_ruyaapphost" = "RuyaAppHost conformance (tst_ruyaapphost: the ui.json ThemeSource and InputSource providers, the app's pad, the AppSfx cues, install())"
    "tst_apphost_library" = "RuyaAppHost library (tst_apphost_library: the built library as an app links it; install() fills the kit's hooks)"
}

# Runs the named kit runners (keys of $KitRunners) from the kit build, offscreen on the mocks, one Record each.
function Invoke-KitRunners([string[]]$Names) {
    foreach ($exe in $Names) {
        Invoke-OffscreenTestExe (Join-Path $KitBuild "Release\$exe.exe") (Join-Path $KitBuild "ruya-$exe.txt") $KitRunners[$exe]
    }
}

# The runner names of `dev.ps1 kit` (tst_ruyaplatform, tst_ruyaplatform.exe); none named = all of them. An unknown
# name is "unknown:<base>" (the caller stops at once, exit 2, before anything is built).
function Resolve-KitRunners([string[]]$Names) {
    if ($Names.Count -eq 0) { return @($KitRunners.Keys) }
    return @($Names | ForEach-Object {
        $base = [IO.Path]::GetFileNameWithoutExtension($_.Trim())
        if ($KitRunners.Contains($base)) { $base } else { "unknown:$base" }
    })
}

# Configures (once) and builds RuyaKit and RuyaPlatform alone into $KitBuild; $LASTEXITCODE is the build's.
# Call it as a statement: the tools' output goes to the console.
function Build-RuyaKitModule {
    Initialize-CMakeBuild "cmake configure (RuyaKit alone)" (Join-Path $Repo "shell\kit") $KitBuild
    Invoke-Native "cmake build (RuyaKit alone)" { & $script:CMake --build $KitBuild --config Release -- -m '-v:minimal' -nologo }
}

# Runs one Qt Quick test executable offscreen on the mock services, prints the failures and totals of its log
# and records the run under -Label (the kit's runners, an app's).
function Invoke-OffscreenTestExe([string]$Exe, [string]$Log, [string]$Label, [string[]]$RunnerArgs = @()) {
    $saved = @{ QPA = $env:QT_QPA_PLATFORM; Services = $env:RUYA_SERVICES }
    $env:QT_QPA_PLATFORM = "offscreen"; $env:RUYA_SERVICES = "mock"
    try {
        & $Exe -o "$Log,txt" @RunnerArgs | Out-Null
        $code = $LASTEXITCODE
    } finally {
        $env:QT_QPA_PLATFORM = $saved.QPA; $env:RUYA_SERVICES = $saved.Services
    }
    if (Test-Path -LiteralPath $Log) {
        Get-Content $Log | Where-Object { $_ -match '^(FAIL|XPASS|SKIP|Totals)|failure location|QWARN|QCRITICAL' } | ForEach-Object { Write-Host "    $_" }
    }
    Record $Label ($code -eq 0)
}

# The first-party apps (RUY-1408). An app's executables load ruyakit.dll and ruyaplatform.dll (the kit build's
# Release folder) the way the runtime extension's library folder serves them; the kit's own tests sit beside them.
function Use-KitLibraries {
    $lib = Join-Path $KitBuild "Release"
    if (-not ($env:PATH -like "*$lib;*")) { $env:PATH = "$lib;$env:PATH" }
}
function Get-AppBuild($App) { return (Join-Path (Join-Path $Repo $App.Dir) "build-win") }

# Configures (once) and builds every app against the kit's build (RUYAKIT_IMPORT_DIR); needs Build-RuyaKitModule.
function Build-Apps {
    foreach ($app in $Apps) {
        $build = Get-AppBuild $app
        Initialize-CMakeBuild "cmake configure ($($app.Name))" (Join-Path $Repo $app.Dir) $build @("-DRUYAKIT_IMPORT_DIR=$($KitBuild -replace '\\','/')")
        Invoke-Native "cmake build ($($app.Name))" { & $script:CMake --build $build --config Release -- -m '-v:minimal' -nologo }
    }
}

# Each app: its Qt Quick tests offscreen on the mocks, qmllint in its module context (zero warnings) and the test
# member lint over its tests (with a planted unexposed read that must be caught in the app's module context).
function Test-Apps {
    Step "First-party apps (apps\*: build on the kit's build, tests offscreen, qmllint, test member lint)"
    if (-not (Test-Path (Join-Path $KitBuild "Release\ruyakit.dll"))) { Record "apps (no kit build to build them on)" $false; return }
    Use-KitLibraries
    Build-Apps
    foreach ($app in $Apps) {
        $build = Get-AppBuild $app
        $exe = Join-Path $build "Release\$($app.Test).exe"
        if (-not (Test-Path $exe)) { Record "$($app.Name) tests (no $($app.Test).exe: the build failed)" $false; continue }
        Invoke-OffscreenTestExe $exe (Join-Path $build "ruya-$($app.Test).txt") "$($app.Name) tests ($($app.Test), offscreen, mock services)"
        Test-AppLints $app
        # Self-check: in the app's module context, a test that reads a member a Platform1 binding does not
        # expose is caught (the lint sees RuyaPlatform there, not only the shell's types).
        $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-app-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $fx | Out-Null
        [IO.File]::WriteAllText((Join-Path $fx "tst_bad.qml"), "import QtQuick`nimport QtTest`nimport RuyaKit`nimport RuyaPlatform`nTestCase {`n    name: `"Fixture`"`n    function test_x() { verify(Lifecycle.noSuchMember) }`n}`n", (New-Object System.Text.UTF8Encoding($false)))
        & $TestMemberLint -RspFile (Join-Path $build ".rcc\qmllint\$($app.Module).rsp") -TestDir $fx -CanaryType Theme 6>&1 | Out-Null
        $rejected = ($LASTEXITCODE -eq 1)
        Remove-Item -Recurse -Force $fx
        Record "test member lint self-check ($($app.Name): an unexposed Lifecycle member is rejected)" $rejected
    }
}

# Every check that reads docs\ (text lint: all tracked files;
# developer guide lint: docs\developers; the game settings chapter; spec lint: 04-design-system.md). A check that starts
# reading docs\ belongs here too: the reviewer's round 2 runs only this group when nothing but docs\*.md changed. The
# gates run `test`, which leaves out the parts such a change does not touch (RUY-1998).
function Do-Docs { Test-Text; Test-DevDocs; Test-ApiChangelog; Test-TestParts; Test-GameSettingsSchema; Test-SourceLints; Test-ScriptSelfChecks }

# path -> "<last write, UTC ticks> <bytes>" of every tracked file; $null when git cannot list them.
function Get-FileStamps([string]$Root) {
    $files = ("$(& $Git -C $Root ls-files -z 2>$null)").Split([char[]]@([char]0), [StringSplitOptions]::RemoveEmptyEntries)
    if ($LASTEXITCODE -ne 0) { return $null }
    $stamps = @{}
    foreach ($f in $files) {
        $info = New-Object IO.FileInfo ([IO.Path]::Combine($Root, $f))
        $stamps[$f] = if ($info.Exists) { "$($info.LastWriteTimeUtc.Ticks) $($info.Length)" } else { "missing" }
    }
    return $stamps
}

# HEAD and whether the working tree is clean (no tracked change, no untracked file that is not ignored). Changes
# names every changed or untracked file with a hash of its content, so two states of a dirty tree compare. Problem
# says what could not be read (git, or the first such file); then the other fields are no state to compare. No optional locks:
# a queued run looks while its worktree is in use, and a plain status may take index.lock under a commit (RUY-2011).
# -Stamps (RUY-2071): also when each tracked file was last written and its size, so two states tell that a file was
# written in between although its content is the same again. Read first: a write after it counts.
function Get-TreeState([string]$Root = $Repo, [switch]$Stamps) {
    $written = if ($Stamps) { Get-FileStamps $Root }
    $head = "$(& $Git -C $Root rev-parse HEAD 2>$null)".Trim()
    $okHead = ($LASTEXITCODE -eq 0) -and ($head -match '^[0-9a-f]{40}$')
    $dirty = @(& $Git -C $Root --no-optional-locks -c core.quotepath=false status --porcelain --untracked-files=all 2>$null)
    $okStatus = ($LASTEXITCODE -eq 0)
    $unopened = ""
    $sha = [Security.Cryptography.SHA1]::Create()
    $changes = @($dirty | ForEach-Object {
        $path = Join-Path $Root (($_.Substring(3) -split ' -> ')[-1].Trim('"'))
        $content = ""      # a deleted file has none
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            # A stream that shares with a writer (a log being written is a file of the tree too) and takes any size.
            try {
                $stream = [IO.File]::Open($path, "Open", "Read", "ReadWrite, Delete")
                try { $content = [Convert]::ToBase64String($sha.ComputeHash($stream)) } finally { $stream.Dispose() }
            } catch { if (-not $unopened) { $unopened = $path } }
        }
        "$_ $content"
    }) -join "`n"
    # The tree of the commit already read, so a commit between two reads cannot pair this HEAD with another tree.
    $tree = ""
    if ($okHead) { $tree = "$(& $Git -C $Root rev-parse "$head^{tree}" 2>$null)".Trim(); if ($LASTEXITCODE -ne 0) { $tree = "" } }
    return [pscustomobject]@{ Head = $head; Tree = $tree; Clean = $okHead -and $okStatus -and [bool]$tree -and (-not $dirty); Changes = $changes; Stamps = $written
        Problem = $(if (-not ($okHead -and $okStatus -and $tree)) { "git could not read the tree ($Root)" } elseif ($unopened) { "cannot open $unopened to compare it" }) }
}

# RUY-2011: the tree a `test` is asked to test. A run that cannot read it could not tell whether it moved: it stops.
function Get-AskedTree([string]$Root = $Repo) {
    $asked = Get-TreeState $Root
    if ($asked.Problem) {
        Write-Host "NOT RUN: $($asked.Problem); nothing was queued or tested (exit $HostLockNotRunExit); run it again." -ForegroundColor Yellow
        Stop-Run $HostLockNotRunExit
    }
    return $asked
}

# RUY-2011: why a queued `test` asked to test $Asked must not run now, or $null. A tree that cannot be read is no
# verdict while the run still waits (it keeps its place and looks again); with the lock in hand (-Last) nothing is tested.
function Get-TreeMove($Asked, [string]$Root = $Repo, [switch]$Last) {
    $now = Get-TreeState $Root
    if ($now.Problem) {
        if ($Last) { return "$($now.Problem) when it got the full-test lock" }
        return $null
    }
    if ($now.Head -eq $Asked.Head -and $now.Changes -ceq $Asked.Changes) { return $null }
    $moved = (@($Asked, $now) | ForEach-Object { ($_.Head -replace '^(.{8}).*', '$1') + $(if (-not $_.Clean) { " with uncommitted changes" }) }) -join " -> "
    return "the tree changed while it waited for the full-test lock ($moved)"
}

# Why a run between these two states of the tree proves nothing about its commit; "" when it does.
function Get-RunDoubt($Before, $After) {
    if (-not $Before.Clean -or $Before.Problem) { return "the tree was not clean when the run started" }
    if (-not $After.Clean -or $After.Problem) { return "the tree changed during the run" }
    if ($Before.Head -ne $After.Head) { return "HEAD moved during the run" }
    # RUY-2071: the content is the same at both ends, but a part may have read what stood there in between.
    if (-not $Before.Stamps -or -not $After.Stamps) { return "nobody can tell which files were written during the run" }
    foreach ($f in $After.Stamps.Keys) {
        if ($After.Stamps[$f] -eq "missing" -or $After.Stamps[$f] -cne $Before.Stamps[$f]) { return "$f was written during the run" }
    }
    return ""
}

# -Reused: the records of the parts this run did not test itself.
function Write-GreenMarker($Before, $After, [string]$Path = $GreenMarker, $Reused = @()) {
    $why = Get-RunDoubt $Before $After
    if ($why) { Write-Host "    no green marker: $why (push-main.ps1 will run test itself)"; return }
    New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null
    [IO.File]::WriteAllText($Path, (Format-GreenMarker $After.Head $After.Tree (Format-Stamp (Get-Date)) $Reused), (New-Object Text.UTF8Encoding($false)))
    Write-Host "    green marker: $($After.Head) tree $($After.Tree) ($Path)"
}

# ---- the parts of `test` (ADR-061, RUY-1998) ---------------------------------------------------------------
# Start-Parts decides for the tree the run began with, Invoke-Part runs a part and records it, or leaves it out,
# Complete-Parts writes the marker. Only for a clean tree and a map the lint has just passed: else every part runs
# and no record is written. The rules of reuse are lib-test-parts.ps1's.
$script:MapHolds = $false       # Test-TestParts: scripts\test-parts.json is true for this tree
$script:PartPlan = $null        # Get-PartPlan's, $null = run everything and record nothing
$script:PartsDone = @{}         # part -> "green" (ran) or "reused"
$PartRecords = Get-PartRecordsPath $Repo
function Start-Parts($Tree, [switch]$Full) {
    Step "parts to run or to reuse (scripts\test-parts.json, ADR-061)"
    $script:PartPlan = $null
    if (-not $Tree.Clean -or $Tree.Problem) { Write-Host "    every part runs and none is recorded: the tree is not clean"; return }
    if (-not $script:MapHolds) { Write-Host "    every part runs and none is recorded: the test parts lint is red"; return }
    $reads = Use-PartRecords { Read-PartRecords $PartRecords }
    $script:PartPlan = Get-PartPlan -Root $Repo -Git $Git -Tree $Tree.Tree -Reads $reads -Full:$Full
    Format-PartPlan $script:PartPlan | ForEach-Object { Write-Host "    $_" }
    $script:PartsFrom = $Tree
}
# The verdict on a part that runs now: red when it starts, so a run that is killed in it leaves red; green as soon as its
# steps have ended green on the tree and with the tools the run began with, whatever fails after it (RUY-2176).
function Invoke-Part([string]$Name, [scriptblock]$Steps) {
    $plan = if ($script:PartPlan) { $script:PartPlan[$Name] }
    if ($plan -and -not $plan.Run) { $script:PartsDone[$Name] = "reused"; return }
    # Not caught: without the red verdict an older green one would speak for a part that goes red now.
    if ($plan) { Set-PartVerdicts $PartRecords @([pscustomobject]@{ Part = $Name; Tree = $script:PartsFrom.Tree; State = $plan.State; Green = $false }) }
    $before = $script:Failures.Count
    & $Steps
    if ($script:Failures.Count -gt $before) { return }
    $script:PartsDone[$Name] = "green"
    if (-not $plan) { return }
    Step "record of the part $Name"
    $doubt = Get-RunDoubt $script:PartsFrom (Get-TreeState -Stamps)
    $names = (ConvertFrom-TestParts ([IO.File]::ReadAllText((Join-Path $Repo $TestPartsFile)))).Parts[$Name].State
    if (-not $doubt -and (-not $plan.State -or (Get-PartState $names $Repo) -cne $plan.State)) { $doubt = "its tools changed during the run or cannot be read" }
    if (-not $doubt) {
        try { Set-PartVerdicts $PartRecords @([pscustomobject]@{ Part = $Name; Tree = $script:PartsFrom.Tree; State = $plan.State; Green = $true }) } catch { $doubt = "$_" }
    }
    if ($doubt) { Write-Host "    $Name is not recorded green: $doubt" -ForegroundColor Yellow }      # it stays red there: it runs again
    else { Write-Host "    recorded green: $Name ($PartRecords)" }
}
function Complete-Parts($Before) {
    Step "green marker"
    if ($script:Failures.Count -gt 0) { return }
    # Every part, by this run or by a record; also when there was no plan and all of them ran.
    $map = ConvertFrom-TestParts ([IO.File]::ReadAllText((Join-Path $Repo $TestPartsFile)))
    $missing = @($map.Parts.Keys | Where-Object { -not $script:PartsDone[$_] })
    if ($missing) { Record "every part of test ran or was reused (missing: $($missing -join ', '))" $false; return }
    $reused = @(if ($script:PartPlan) { $script:PartPlan.Values | Where-Object { $script:PartsDone[$_.Part] -eq "reused" } | ForEach-Object { $_.Record } })
    Write-GreenMarker $Before (Get-TreeState -Stamps) -Reused $reused
}

# RUY-725: the one place that turns the test names of `qml` and `shots` into a flat list. PowerShell passes
# `a,b` as ONE array argument, so an element can itself be an array: flatten before splitting on commas.
function ConvertTo-TestNames($Raw) {
    $out = @()
    foreach ($item in @($Raw)) {
        if ($null -eq $item) { continue }
        if ($item -is [System.Collections.IEnumerable] -and $item -isnot [string]) { $out += @(ConvertTo-TestNames @($item)) }
        else { foreach ($p in ("$item" -split ',')) { if ($p.Trim()) { $out += $p.Trim() } } }
    }
    return $out
}

# shell\tests\<name>.qml for each name; an unknown name is a failure, not a silent skip.
# -NoRecord (the self-check): an unknown name comes back as "unknown:<base>" and records nothing.
function Resolve-QmlTestFiles([string[]]$Names, [string]$Dir = (Join-Path $Repo "shell\tests"), [switch]$NoRecord) {
    $files = @()
    foreach ($n in $Names) {
        $base = [IO.Path]::GetFileNameWithoutExtension($n.Trim())
        $path = Join-Path $Dir "$base.qml"
        if ($base -and (Test-Path -LiteralPath $path)) { $files += $path }
        elseif ($NoRecord) { $files += "unknown:$base" }
        else { Write-Host "    no such test file: $($Dir.Replace("$Repo\", ''))\$base.qml" -ForegroundColor Red; Record "test file $n" $false }
    }
    return $files
}

# RUY-1649: the app row of $Apps for `-App <folder under apps\>`, $null when none is named like that.
function Get-AppRow([string]$Name) {
    return @($Apps | Where-Object { (Split-Path -Leaf $_.Dir) -eq $Name.Trim() })[0]
}
function Get-AppTestDir($AppRow) { return (Join-Path (Join-Path $Repo $AppRow.Dir) "tests") }

function Test-QmlNameParsing {
    $dir = Join-Path $Repo "output\qml-names-fixture"
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $dir | Out-Null
    foreach ($x in @("a", "b", "c")) { [IO.File]::WriteAllText((Join-Path $dir "tst_$x.qml"), "TestCase {}`n") }
    $resolve = { param($raw) (@(Resolve-QmlTestFiles @(ConvertTo-TestNames $raw) $dir -NoRecord) | ForEach-Object { Split-Path $_ -Leaf }) -join "," }
    $space = & $resolve @("tst_a", "tst_b", "tst_c")
    $commaArray = & $resolve @(, @("tst_a", "tst_b"))
    $commaString = & $resolve @("tst_a,tst_b.qml")
    $suffix = & $resolve @("tst_a.qml", "tst_c.qml")
    $unknown = & $resolve @("tst_a", "tst_zz")
    $ok = $space -eq "tst_a.qml,tst_b.qml,tst_c.qml" -and $commaArray -eq "tst_a.qml,tst_b.qml" -and
        $commaString -eq "tst_a.qml,tst_b.qml" -and $suffix -eq "tst_a.qml,tst_c.qml" -and $unknown -eq "tst_a.qml,unknown:tst_zz"
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    Record "qml test names self-check (several names, a comma list passed as an array, a comma string, .qml suffixes, an unknown name)" $ok
    # RUY-1649: -App names an app by its folder under apps\; its test names resolve in that app's tests folder.
    $row = Get-AppRow "rom-manager"
    $appFile = if ($row) { @(Resolve-QmlTestFiles @("tst_rommanager_game.qml") (Get-AppTestDir $row) -NoRecord)[0] } else { "" }
    $appUnknown = if ($row) { @(Resolve-QmlTestFiles @("tst_zz") (Get-AppTestDir $row) -NoRecord)[0] } else { "" }
    $okApp = $row -and $row.Test -eq "tst_rommanager" -and $appFile -eq (Join-Path $Repo "apps\rom-manager\tests\tst_rommanager_game.qml") -and
        $appUnknown -eq "unknown:tst_zz" -and -not (Get-AppRow "no-such-app") -and -not (Get-AppRow "ROM Manager")
    Record "qml -App self-check (an app by its apps\ folder name, its tests folder, an unknown app and an unknown file)" $okApp
}

# The functions `dev.ps1 step` runs: the map's core steps, and what Test-SourceLints and Test-ScriptSelfChecks call.
function Get-NamedSteps {
    $map = Get-Content -Raw -LiteralPath (Join-Path $Repo $TestPartsFile) | ConvertFrom-Json
    $calls = ${function:Test-SourceLints}, ${function:Test-ScriptSelfChecks} | ForEach-Object { $_.Ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) } | ForEach-Object { $_.GetCommandName() }
    return @(@($map.core.steps) + @($calls) | Where-Object { $_ -match '^Test-' } | Select-Object -Unique)
}

$PartialBanner = "PARTIAL: dev.ps1 qml ran only the named test files, qmllint and the test member lint (no other lint, no Rust, no other tests). NOT a substitute for dev.ps1 test."
$KitPartialBanner = "PARTIAL: dev.ps1 kit ran only the named kit runners and the kit's qmllint and test member lint (no other lint, no Rust, no shell tests). NOT a substitute for dev.ps1 test."
$TestNames = @(ConvertTo-TestNames $Tests)
if ($PSBoundParameters.ContainsKey("Repeat") -and $Command -ne "qml") {
    Write-Host "-Repeat only applies to 'qml': .\scripts\dev.ps1 qml tst_themes -Repeat 20" -ForegroundColor Red
    exit 2
}
if ($Full -and $Command -ne "test") {
    Write-Host "-Full only applies to 'test': the other modes reuse nothing" -ForegroundColor Red
    exit 2
}
if ($TestNames.Count -gt 0 -and $Command -notin "qml", "shots", "kit", "step") {
    Write-Host "Only 'qml', 'shots', 'kit' and 'step' take test names: .\scripts\dev.ps1 qml tst_themes" -ForegroundColor Red
    exit 2
}
# RUY-1849: `kit` takes the kit build's runner names; an unknown one stops at once, before anything is built.
$KitNames = @()
if ($Command -eq "kit") {
    $KitNames = @(Resolve-KitRunners $TestNames)
    $unknownKit = @($KitNames | Where-Object { $_ -like "unknown:*" } | ForEach-Object { $_.Substring(8) })
    if ($unknownKit.Count -gt 0) {
        Write-Host "no such test file: $($unknownKit -join ', '). Kit runners: $(@($KitRunners.Keys) -join ', ')" -ForegroundColor Red
        exit 2
    }
}
# RUY-2049: `step` takes the core steps of `test` and what Test-SourceLints and Test-ScriptSelfChecks call, by function name.
$StepPartialBanner = "PARTIAL: dev.ps1 step ran only the named steps. NOT a substitute for dev.ps1 test."
if ($Command -eq "step") {
    $known = @(Get-NamedSteps)
    $unknownStep = @($TestNames | Where-Object { $_ -notin $known })
    if ($unknownStep.Count -gt 0 -or $TestNames.Count -eq 0) {
        Write-Host "no such self-check: $(if ($unknownStep) { $unknownStep -join ', ' } else { 'name at least one' }). Steps: $($known -join ', ')" -ForegroundColor Red
        exit 2
    }
}
# RUY-1649: -App names an app by its folder under apps\: `qml` and `shots` then take that app's test files.
$AppRow = $null
$NamedTestsDir = Join-Path $Repo "shell\tests"
if ($AppFolder) {
    if ($Command -ne "qml" -and $Command -ne "shots") {
        Write-Host "-App only applies to 'qml' and 'shots': .\scripts\dev.ps1 qml -App rom-manager tst_rommanager_game" -ForegroundColor Red
        exit 2
    }
    $AppRow = Get-AppRow $AppFolder
    if (-not $AppRow) {
        Write-Host "No such app: $AppFolder. Apps: $((@($Apps | ForEach-Object { Split-Path -Leaf $_.Dir })) -join ', ')" -ForegroundColor Red
        exit 2
    }
    $NamedTestsDir = Get-AppTestDir $AppRow
}
# RUY-511: `shots tst_x` runs only those files' screenshot functions; an unknown name stops at once.
$ShotFiles = @()
if ($Command -eq "shots" -and $TestNames.Count -gt 0) {
    $testDir = $NamedTestsDir
    $sel = Resolve-ShotsFilter $TestNames $testDir
    if ($sel.Unknown.Count -gt 0) {
        Write-Host "No such test file: $($sel.Unknown -join ', '). Test files:" -ForegroundColor Red
        Write-Host ("    " + ((Get-ChildItem $testDir -Filter tst_*.qml | ForEach-Object { $_.BaseName }) -join ", "))
        exit 2
    }
    $ShotFiles = @($sel.Files)
}
# RUY-2286: a picture no selected function writes stays what an earlier run left: stop before anything is built.
if ($Command -eq "shots") {
    $shotDirs = @($NamedTestsDir)
    if (-not $AppRow -and $ShotFiles.Count -eq 0) { $shotDirs += @($Apps | ForEach-Object { Get-AppTestDir $_ }) }
    $unselected = @($shotDirs | ForEach-Object { (Get-ShotsPlan $_ $ShotFiles).Unselected })
    if ($unselected) {
        Write-Host "These save a picture, but 'shots' does not run them (no shotsDir + `"/`" in the test or in what it calls, or no TestCase name):" -ForegroundColor Red
        Write-Host "    $($unselected -join "`n    ")" -ForegroundColor Red
        exit 1
    }
    foreach ($b in $ShotFiles) {
        if (@(Get-ScreenshotFunctions $NamedTestsDir @($b)).Count -eq 0) {
            Write-Host "$b has no screenshot function (none saves to shotsDir)." -ForegroundColor Red
            exit 2
        }
    }
}

# One catch around every mode (RUY-2051); the switch keeps its indentation. PowerShell only prints a statement-
# terminating error (an unknown type, a failed .NET call or cast, a missing command or script) and goes on with the
# next statement, or, inside a try without a catch, leaves that try and goes on after it: a `test` cut short like
# that printed ALL GREEN. Under a catch every such error, and every `throw`, in any function or script a step calls
# ends here. Cmdlet errors and the stderr of native tools are not exceptions and do not (ErrorActionPreference above).
# A `break` or `continue` outside a loop, in a step or in a script it calls, leaves the switch instead (RUY-2055): every
# mode says at its end that it got there, and one that does not is red.
# An `exit` in a step ends dev.ps1 at once, with that code, 0 included: the `finally` makes it red. Stop-Run is the way out.
$script:Ended = ""          # "done", "left", "exception", "stopped" (Stop-Run), or "" while the mode runs
try {
switch ($Command) {
    "check" { Do-Check; $script:Ended = "done" }
    "build" { Do-Build; $script:Ended = "done" }
    "rust" { Do-Rust; Test-CargoDeny; $script:Ended = "done" }
    "shell" { Test-SourceLints; Test-ScriptSelfChecks; Do-Shell; $script:Ended = "done" }
    "docs" { Do-Docs; $script:Ended = "done" }
    "step" {
        Write-Host $StepPartialBanner -ForegroundColor Yellow
        foreach ($name in $TestNames) { Step $name; & $name }
        $script:Ended = "done"
    }
    "kit" {
        Write-Host $KitPartialBanner -ForegroundColor Yellow
        Use-Qt     # the runners load the Qt DLLs from PATH (without it they die with exit -1073741515)
        Step "Build the kit (shell\kit alone)"
        Build-RuyaKitModule
        if ($LASTEXITCODE -eq 0) {
            Step "Kit runners (offscreen): $($KitNames -join ', ') only"
            Invoke-KitRunners $KitNames
            Test-TargetedLints "kit"
        }
        $script:Ended = "done"
    }
    "qml" {
        Write-Host $PartialBanner -ForegroundColor Yellow
        if ($TestNames.Count -eq 0) { Write-Host "Name at least one test file: .\scripts\dev.ps1 qml tst_themes" -ForegroundColor Red; Stop-Run 2 }
        $files = @(Resolve-QmlTestFiles $TestNames $NamedTestsDir)
        if ($script:Failures.Count -eq 0) {
            if ($AppRow) {
                # RUY-1649: an app's runner, built on the kit's build as `test` and `shots` do.
                Use-Qt
                Step "Build the kit and $($AppRow.Name)"
                Build-RuyaKitModule
                if ($LASTEXITCODE -eq 0) { Use-KitLibraries; Build-Apps }
            } else {
                Remove-Item (Join-Path $ShellBuild "ruya-qmltest-*.txt") -ErrorAction SilentlyContinue
                Do-Build "tst_ruyashell"
            }
            if ($script:Failures.Count -eq 0) {
                $runs = 0
                for ($i = 1; $i -le $Repeat -and $script:Failures.Count -eq 0; $i++) {
                    $runs++
                    foreach ($f in $files) {
                        Step "Qt Quick tests (offscreen): $([IO.Path]::GetFileName($f)) only$(if ($Repeat -gt 1) { " (run $i of $Repeat)" })"
                        if ($AppRow) {
                            $build = Get-AppBuild $AppRow
                            $base = [IO.Path]::GetFileNameWithoutExtension($f)
                            $log = Join-Path $build "ruya-$($AppRow.Test)-$base.txt"
                            Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue      # a stale log is never read as this run's
                            Invoke-OffscreenTestExe (Join-Path $build "Release\$($AppRow.Test).exe") $log "$($AppRow.Name) tests ($base only)" @("-input", $f)
                        } else {
                            Run-QmlTests $null $f
                        }
                    }
                }
                if ($Repeat -gt 1) {
                    $red = if ($script:Failures.Count -gt 0) { 1 } else { 0 }
                    Close-Step
                    Write-Host "qml repeat: $runs runs, $($runs - $red) passed, $red failed"
                }
                Test-TargetedLints "qml" $AppRow
            }
        }
        $script:Ended = "done"
    }
    "test" {
        # A stale marker must never outlive a run that did not finish green.
        Remove-Item $GreenMarker -ErrorAction SilentlyContinue
        # One full test at a time on this PC (RUY-1969; merge-gate.ps1 and push-main.ps1 run this mode, so
        # they queue too). Targeted modes never take it. A wait over the limit is "NOT RUN" (exit 3), never a red
        # run: nothing was tested and no green marker exists.
        # A run that had to wait tests only the tree it was asked to test (RUY-2011): looked at again at every note
        # while it waits (git status costs) and when it gets the lock.
        $treeRoot = $Repo; $staleEverySec = 180
        if ($env:RUYA_FULLTEST_MUTEX -and $env:RUYA_FULLTEST_TREE_REPO) { $treeRoot = $env:RUYA_FULLTEST_TREE_REPO }
        if ($env:RUYA_FULLTEST_MUTEX -and $env:RUYA_FULLTEST_NOTE_SEC) { $staleEverySec = [double]$env:RUYA_FULLTEST_NOTE_SEC }
        $askedTree = Get-AskedTree $treeRoot
        $staleClock = [Diagnostics.Stopwatch]::StartNew()
        $script:StaleAt = $staleEverySec
        $fullLock = Enter-HostLock $FullTestMutex "fulltest.json" $Repo -TimeoutSec $FullTestWaitSec `
            -Resource "the full test of another worktree" -NoteEverySec $staleEverySec -GiveUp {
                if ($staleClock.Elapsed.TotalSeconds -lt $script:StaleAt) { return $false }
                $script:StaleAt = $staleClock.Elapsed.TotalSeconds + $staleEverySec
                $script:TreeMove = Get-TreeMove $askedTree $treeRoot
                return [bool]$script:TreeMove
            }
        if ($fullLock.State -eq "held" -and $fullLock.Waited) { $script:TreeMove = Get-TreeMove $askedTree $treeRoot -Last }
        if ($script:TreeMove) { Exit-HostLock $fullLock }
        elseif ($fullLock.State -eq "held" -and $env:RUYA_FULLTEST_MUTEX) {
            # The host-lock self-check's child must never get the lock (it would run a whole full test beside its parent).
            Exit-HostLock $fullLock
            Write-Host "ERROR: RUYA_FULLTEST_MUTEX is set (self-check hook) and the lock was free: not running a full test" -ForegroundColor Red
            Stop-Run 4
        }
        if ($script:TreeMove) { }
        elseif ($fullLock.State -ne "held") { $script:LockNotRun = $fullLock } else {
            try {
                $treeBefore = Get-TreeState -Stamps
                Test-Text; Test-SourceLints; Test-Boot; Test-DevDocs; Test-ApiChangelog; Test-GameSettingsSchema; Test-TestParts; Test-HostLock
                Start-Parts $treeBefore -Full:$Full
                Invoke-Part "vmlint" { Test-VmChecks }
                Invoke-Part "rust" { Limit-RustTarget; Do-Rust }
                Test-CargoDeny; Test-Conformance; Test-ScriptSelfChecks
                Invoke-Part "qt" { Do-Shell }
                Complete-Parts $treeBefore
            } finally { Exit-HostLock $fullLock }
        }
        $script:Ended = "done"
    }
    "shots" {
        if (Test-SessionLocked) { Stop-SessionLocked } else {
            # -App: only the shell's test runner (the display probe below is its window), not the whole shell.
            if ($AppRow) { Do-Build "tst_ruyashell" } else { Do-Build }
            # One shots run per desktop: two builders' windows (parallel worktrees, LEAD.md 4b) would
            # take each other's activation. A run killed while holding the lock counts as released.
            # A session that locks while we wait ends the wait (lib-host-lock.ps1, RUY-1969).
            $shotsLock = Enter-HostLock "Local\RuyaOS-shots" "shots.json" $Repo -TimeoutSec ([double]::MaxValue) `
                -GiveUp { Test-SessionLocked } -Resource "another shots run (it is using the desktop)"
            if ($shotsLock.State -ne "held") { Stop-SessionLocked } else {
                try {
                    Step "Display presents frames?"
                    $probe = Test-DisplayPresentsFrames -NoFrames:$NoFramesProbe
                    if ($probe -eq 3) { Stop-DisplayAsleep }
                    elseif ($probe -ne 0) { Record "shots (the display probe failed: exit $probe)" $false }
                    else {
                        # Start empty: a screenshot no test writes any more must not be reviewed as current.
                        # A filtered run keeps the others' PNGs: only the ones its functions write are replaced.
                        if ($ShotFiles.Count -eq 0 -and -not $AppRow) { Remove-Item (Join-Path $Repo "output\shell-shots\*.png") -ErrorAction SilentlyContinue }
                        $shotsBefore = Get-ShotTimes (Join-Path $Repo "output\shell-shots")
                        if (-not $AppRow) {
                            Step "Qt Quick tests with screenshots"
                            Run-QmlTests (Join-Path $Repo "output\shell-shots") $null $ShotFiles
                        }
                        # The apps' screenshots (RUY-1408), into the same folder, on an unfiltered run (a file
                        # filter names shell\tests files). RUY-1649: -App runs only that app's, all of its
                        # screenshot functions or the files named.
                        if ($ShotFiles.Count -eq 0 -or $AppRow) {
                            Step "App screenshots ($(if ($AppRow) { "apps\$(Split-Path -Leaf $AppRow.Dir)" } else { "apps\*" }), built on the kit's build)"
                            Build-RuyaKitModule
                            if ($LASTEXITCODE -eq 0) {
                                Use-KitLibraries
                                Build-Apps
                                foreach ($app in $Apps) {
                                    if ($AppRow -and $app -ne $AppRow) { continue }
                                    Run-QmlTests (Join-Path $Repo "output\shell-shots") $null $ShotFiles -Exe (Join-Path (Get-AppBuild $app) "Release\$($app.Test).exe") `
                                        -TestDir (Get-AppTestDir $app) -Label "$($app.Name) tests"
                                }
                            }
                        }
                        # Which code the PNGs show (lead-30: review shots older than the last commit were
                        # reviewed twice): the commit, and "+ uncommitted changes" when the tree was dirty.
                        $shotHead = (& git -C $Repo rev-parse --short=8 HEAD 2>$null)
                        $shotDirty = (& git -C $Repo status --porcelain --untracked-files=no 2>$null)
                        $shotAt = if ($shotDirty) { "$shotHead + uncommitted changes" } else { "$shotHead" }
                        Save-ReviewCopies (Join-Path $Repo "output\shell-shots") $shotsBefore $shotAt
                        Write-Host "    screenshots: $(Join-Path $Repo 'output\shell-shots') (half size for review: review\)"
                        Set-Content -Path (Join-Path $Repo "output\shell-shots\review\SHOTS-AT.txt") -Value $shotAt -Encoding utf8
                        Write-Host "    shots taken at: $shotAt (review\SHOTS-AT.txt; a reviewer compares it with the branch head)"
                    }
                } finally {
                    Exit-HostLock $shotsLock
                }
            }
        }
        $script:Ended = "done"
    }
    "run" {
        Do-Build
        Step "Run shell (windowed, mock services; Alt+F4 quits)"
        $env:RUYA_SERVICES = "mock"
        & (Join-Path $ShellBuild "Release\ruya-shell.exe") --windowed
        $script:Ended = "done"
    }
}
if (-not $script:Ended) {
    $script:Ended = "left"
    Record "dev.ps1 $Command left before its last step, after '$($script:StepName)': a break or continue outside a loop" $false
}
} catch {
    $script:Ended = "exception"
    Record "dev.ps1 $Command stopped by an exception: $_" $false
    Write-Host "    $($_.InvocationInfo.PositionMessage)`n$($_.ScriptStackTrace)" -ForegroundColor Red
} finally {
    if (-not $script:Ended) {
        if ($Command -eq "test") { Remove-Item $GreenMarker -ErrorAction SilentlyContinue }
        Write-Host "FAILED: dev.ps1 $Command ended before its last step, in '$($script:StepName)': an exit in a step, or the run was stopped" -ForegroundColor Red
        exit 1
    }
}
# A red run leaves no marker, also when it went red after it was written (the release of the lock).
if ($Command -eq "test" -and $script:Failures.Count -gt 0) { Remove-Item $GreenMarker -ErrorAction SilentlyContinue }

Close-Step
Write-Host ""
if ($script:TreeMove) {
    Write-Host "NOT RUN: $($script:TreeMove). No test ran and none failed (exit $HostLockNotRunExit); run it again." -ForegroundColor Yellow
    exit $HostLockNotRunExit
}
if ($script:LockNotRun) {
    Write-Host ("NOT RUN: waited {0:N0} min for the full-test lock, {1}. No test ran and none failed (exit {2}); run it again when the other run is done." -f $script:LockNotRun.WaitedMin, $script:LockNotRun.Holder, $HostLockNotRunExit) -ForegroundColor Yellow
    exit $HostLockNotRunExit
}
if ($Command -ne "run" -and $script:StepTimes.Count -gt 0) {
    $slow = $script:StepTimes | Sort-Object Sec -Descending | Select-Object -First 5 | ForEach-Object { "$($_.Name) $([int]$_.Sec) s" }
    Write-Host "time: $([int]$script:Clock.Elapsed.TotalSeconds) s; slowest steps: $($slow -join '; ')"
    # RUY-1586: the whole run, step by step, in run order (the audit in docs\test-audit.md reads it).
    if ($Command -eq "test" -or $Command -eq "shots") { Write-StageTimes $script:StepTimes $script:Clock.Elapsed.TotalSeconds }
}
foreach ($p in @(if ($script:PartPlan) { Format-PartPlan $script:PartPlan })) { if ($p -like "REUSED *") { Write-Host $p -ForegroundColor Yellow } }
if ($script:Failures.Count -gt 0 -and $script:Failures.Count -eq $script:NoAnswer.Count) {
    Write-Host "NOT RUN: WSL did not answer in: $($script:Failures -join ', '). No verdict on these (exit $HostLockNotRunExit); run again." -ForegroundColor Yellow
    exit $HostLockNotRunExit
}
if ($script:Failures.Count -gt 0) {
    Write-Host "FAILED: $($script:Failures -join ', ')" -ForegroundColor Red
    if ($Command -eq "qml") { Write-Host $PartialBanner -ForegroundColor Yellow }
    if ($Command -eq "kit") { Write-Host $KitPartialBanner -ForegroundColor Yellow }
    if ($Command -eq "step") { Write-Host $StepPartialBanner -ForegroundColor Yellow }
    exit 1
}
# The fast modes never print ALL GREEN: that phrase means a full gate (push-main.ps1 matches it).
if ($Command -eq "qml") {
    Write-Host "PARTIAL PASS (qml: $($TestNames -join ', '))" -ForegroundColor Yellow
    Write-Host $PartialBanner -ForegroundColor Yellow
    exit 0
}
if ($Command -eq "kit") {
    Write-Host "PARTIAL PASS (kit: $($KitNames -join ', '))" -ForegroundColor Yellow
    Write-Host $KitPartialBanner -ForegroundColor Yellow
    exit 0
}
if ($Command -eq "step") {
    Write-Host "PARTIAL PASS (step: $($TestNames -join ', '))" -ForegroundColor Yellow
    Write-Host $StepPartialBanner -ForegroundColor Yellow
    exit 0
}
if ($script:LeftOut.Count -gt 0) {
    if ($NoLinux) { Write-Host "PARTIAL PASS (docs -NoLinux, left out: $($script:LeftOut -join ', '))" -ForegroundColor Yellow; exit 0 }
    Write-Host "NOT RUN: left out of docs: $($script:LeftOut -join ', '). Nothing that ran failed (exit $HostLockNotRunExit); run it again when what the LEFT OUT lines name has ended, or leave them out on purpose with: dev.ps1 docs -NoLinux" -ForegroundColor Yellow
    exit $HostLockNotRunExit
}
if ($Command -ne "run") { Write-Host "ALL GREEN ($Command)" -ForegroundColor Green }
exit 0
