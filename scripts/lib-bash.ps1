# The two bashes of the host scripts. Dot-source it:
#   . (Join-Path $PSScriptRoot "lib-bash.ps1")
#
# Invoke-LinuxBash (RUY-1968): the one way a host script runs scripts/test-vm-checks.sh (lint-vm-checks.ps1,
# revert-check.ps1 -Mode vmchecks, dev.ps1's runner self-check). On Windows it runs in the Fedora 44 WSL distribution
# as the user $LinuxBashUser, on the checkout's own files (/mnt/d/...): the fixtures start thousands of processes, and a
# process start in Git Bash costs many times a Linux one (the fixtures were 1067-5084 s of every full test in Git Bash,
# about 3 minutes in WSL). On Linux (CI, as `runner`) it is plain bash. No fallback to Git Bash: a missing distribution,
# user or package, WSL being compacted by free-space.ps1, or a launcher failure is one "    FAIL Linux bash: ..." line
# naming the fix, with $LASTEXITCODE -1 (no Linux exit code is -1, so a caller tells "could not run" from "ran and
# failed"). An image or disk build running in WSL is waited for once per run (Wait-LinuxBashBuilds), never skipped.
# dev.ps1's Test-LinuxBash proves each of those lines.
#
# Find-Bash (RUY-1231): Git for Windows' bash, for what stays on the host: `bash -n` syntax checks (lint-vm-checks.ps1,
# lint-dev-docs.ps1: one cheap process per file, and the quick lint keeps working while WSL is down or compacting) and
# CI's twin scripts/run-qml-tests.sh (dev.ps1's shard runner self-check). Git for Windows' bash first, then a bash on
# PATH that is not the WSL launcher: System32\bash.exe (and the WindowsApps stubs) would run the code in WSL's default
# distribution as its default user, which is not Invoke-LinuxBash's one way. Returns the full path, or $null when there
# is none; the caller says what it could not check. dev.ps1's `docs` self-check proves the rule on a fake PATH.
function Find-Bash {
    foreach ($p in "$env:ProgramFiles\Git\bin\bash.exe", "$env:ProgramFiles\Git\usr\bin\bash.exe") {
        if ($p -and (Test-Path $p)) { return $p }
    }
    # -All: without it Get-Command returns only the first bash on PATH, so a System32 one in front would hide the rest.
    $c = Get-Command bash -All -ErrorAction SilentlyContinue |
        Where-Object { $_.Source -notmatch 'System32|WindowsApps' } | Select-Object -First 1
    if ($c) { return $c.Source }
    return $null
}

# A drive path as WSL sees it: D:\dev\RuyaOS-worktrees\RUY-1 is /mnt/d/dev/RuyaOS-worktrees/RUY-1.
# A path that already starts with "/" is a Linux path (pwsh on a Linux runner, the lint's temporary tree): it IS the
# path WSL would see, so it is returned as it is.
function ConvertTo-WslPath([string]$Path) {
    if ($Path.StartsWith('/')) { return $Path.TrimEnd('/') }
    if ($Path -notmatch '^([A-Za-z]):[\\/]*(.*?)[\\/]*$') { throw "not a drive path: $Path" }
    $rest = $Matches[2] -replace '\\', '/'
    return "/mnt/$($Matches[1].ToLower())" + $(if ($rest) { "/$rest" } else { "" })
}

$LinuxBashDistro = "FedoraLinux-44"
# Not root: CI runs the fixtures as `runner`, and a fixture that passes as root can hide a permission bug. The one-time
# step below creates the user.
$LinuxBashUser = "vmtest"
# free-space.ps1 holds this mutex while it shuts WSL down and compacts its disk; a run that starts then fails at once.
$LinuxBashCompactLock = "Local\RuyaOS-wsl-compact"

# The one-time step (root): creates $LinuxBashUser and installs the packages scripts/linux-bash.sh lists (a step done
# twice changes nothing). Every
# "missing" FAIL line names it; docs/dev-setup.md quotes the main checkout's, and lint-vm-checks.ps1 checks that it does.
function Get-LinuxBashSetupCommand([string]$Repo) {
    return "wsl -d $LinuxBashDistro -u root bash $(ConvertTo-WslPath $Repo)/scripts/linux-bash.sh setup $LinuxBashUser"
}

# The image-build wait happens once per process (RUY-1968 review): a full dev.ps1 test makes about 9 calls, all while it
# holds the full-test lock, and a wait in each would stall every lane on the PC for up to 9 x 90 min. It is $global:,
# not $script:, because dev.ps1, lint-vm-checks.ps1 and revert-check.ps1 each dot-source this file in their own script
# scope inside the one process (dev.ps1 runs the other two with `&`). $null: no call has waited yet, so the next one
# does; "done": a wait ended (or found no build), so later calls only say when a build runs beside them; anything else
# is the FAIL text of a give-up, which every later call prints at once without asking WSL again. A new top-level script
# run starts at $null again (RUY-2008: an interactive shell lives longer than one run): the outermost script on the call
# stack has an InvocationInfo of its own in every run, the same one for every dot-source inside it. dev.ps1's
# Test-LinuxBash proves the rule.
$run = @(Get-PSCallStack | Where-Object { $_.ScriptName })[-1].InvocationInfo
if (-not [object]::ReferenceEquals($run, $global:LinuxBashBuildRun)) { $global:LinuxBashBuildRun = $run; $global:LinuxBashBuildWait = $null }

# The preflight in Linux (scripts/linux-bash.sh check [wait]): WSL not being compacted, the distribution, the user, the
# packages, and (with -Wait) the wait for an image or disk build. Returns @{ Why = the FAIL text or $null; GaveUp =
# the wait gave up; Notes = the lines to show (the wait's notes, or that a build runs beside this run) }.
function Invoke-LinuxBashPreflight([string]$Distro, [string]$User, [string]$Helper, [string]$CompactLock, [switch]$Wait) {
    $ErrorActionPreference = "Continue"
    $setup = Get-LinuxBashSetupCommand (Split-Path -Parent (Split-Path -Parent $Helper))
    # While free-space.ps1 compacts the disk file, wsl.exe would wait on it or start a distribution the compaction breaks.
    # Taking the mutex is the only way to ask whether it is held, and another run's own question holds it for a moment:
    # wait up to 5 s (free-space.ps1 holds it for minutes), so two runs that start together do not fail each other.
    $m = New-Object System.Threading.Mutex($false, $CompactLock)
    $free = $false
    try {
        try { $free = $m.WaitOne(5000) } catch [System.Threading.AbandonedMutexException] { $free = $true }
        if ($free) { $m.ReleaseMutex() }
    } finally { $m.Dispose() }
    if (-not $free) { return @{ Why = "free-space.ps1 is compacting WSL's disk; run again when it has ended"; GaveUp = $false; Notes = @() } }
    $oldUtf8 = $env:WSL_UTF8
    $env:WSL_UTF8 = "1"   # wsl.exe's own messages are UTF-16 otherwise
    try {
        $mode = @("check") + $(if ($Wait) { @("wait") } else { @() })
        $pre = $null
        try { $pre = @(& wsl.exe -d $Distro -u $User --cd / -e bash (ConvertTo-WslPath $Helper) @mode 2>&1 | ForEach-Object { "$_" }) }
        catch { return @{ Why = "wsl.exe was not found: install WSL2 and the $Distro distribution (docs/dev-setup.md, steps 1-2)"; GaveUp = $false; Notes = @() } }
        $code = $LASTEXITCODE
    } finally { $env:WSL_UTF8 = $oldUtf8 }
    $said = ($pre -join " ") -replace '\s+', ' '
    $last = (@($pre | Where-Object { $_.Trim() } | Select-Object -Last 2) -join " ") -replace '\s+', ' '
    $why = $null
    if ($said -match 'WSL_E_DISTRO_NOT_FOUND') { $why = "there is no WSL distribution ${Distro}: install it (docs/dev-setup.md, step 2), then run once: $setup" }
    elseif ($said -match 'WSL_E_USER_NOT_FOUND') { $why = "$Distro has no user ${User}: run once: $setup" }
    elseif ($code -eq 3) { $why = "$Distro lacks $((@($pre | Where-Object { $_ -match '^missing ' } | ForEach-Object { $_ -replace '^missing ', '' })) -join ', '): run once: $setup" }
    elseif ($Wait -and $code -eq 4) { return @{ Why = "$(@($pre | Where-Object { $_.Trim() } | Select-Object -Last 1)); run again when it has ended"; GaveUp = $true; Notes = @() } }
    elseif ($code -ne 0) { $why = "the preflight in $Distro ended with exit ${code}$(if ($last) { ": $last" }); if WSL is shutting down or compacting, run again when it has ended" }
    return @{ Why = $why; GaveUp = $false; Notes = @($pre | Where-Object { $_.Trim() }) }
}

# Records a preflight that waited: "done" when it ran clean, the FAIL text when it gave up; any other failure (no
# distribution, compacting) records nothing, so the next call waits once it can and names that failure itself.
function Set-LinuxBashBuildWait($Preflight) {
    if ($Preflight.GaveUp) { $global:LinuxBashBuildWait = $Preflight.Why } elseif (-not $Preflight.Why) { $global:LinuxBashBuildWait = "done" }
}

# The run's one wait for an image or disk build in WSL. dev.ps1 test calls it before it queues for the full-test lock,
# so a build never holds that lock (and every lane behind it). Output: the wait's notes, and the FAIL line of a give-up.
function Wait-LinuxBashBuilds([string]$Distro = $LinuxBashDistro, [string]$User = $LinuxBashUser,
                              [string]$Helper = (Join-Path $PSScriptRoot "linux-bash.sh"), [string]$CompactLock = $LinuxBashCompactLock) {
    if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) { $global:LinuxBashBuildWait = "done"; return }
    $p = Invoke-LinuxBashPreflight $Distro $User $Helper $CompactLock -Wait
    Set-LinuxBashBuildWait $p
    $p.Notes
    if ($p.GaveUp) { "    FAIL Linux bash: $($p.Why)" }
}

# One call of wsl.exe for a file of the checkout, in the current directory; stdout and stderr as lines.
function Invoke-WslBash([string]$Distro, [string]$User, [string]$Script, [string[]]$Arguments = @(), [string[]]$EnvArgs = @()) {
    $oldUtf8 = $env:WSL_UTF8
    $env:WSL_UTF8 = "1"
    try {
        & wsl.exe -d $Distro -u $User --cd (Get-Location).ProviderPath -e env @EnvArgs bash (ConvertTo-WslPath $Script) @Arguments 2>&1 | ForEach-Object { "$_" }
    } finally { $env:WSL_UTF8 = $oldUtf8 }
}

# What the fixtures' Linux is made of (RUY-1998): the line linux-bash.sh `state` prints, the packages and the user. A
# green vmlint part is reused only while it stays the same (lib-test-parts.ps1). It waits for no build. Throws when it
# cannot be read: no distribution or user, WSL being compacted.
function Get-LinuxBashState([string]$Distro = $LinuxBashDistro, [string]$User = $LinuxBashUser,
                            [string]$Helper = (Join-Path $PSScriptRoot "linux-bash.sh"), [string]$CompactLock = $LinuxBashCompactLock) {
    $ErrorActionPreference = "Continue"
    if ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows) {
        $p = Invoke-LinuxBashPreflight $Distro $User $Helper $CompactLock
        if ($p.Why) { throw $p.Why }
        $said = @(Invoke-WslBash $Distro $User $Helper "state")
    } else { $said = @(& bash $Helper state 2>&1 | ForEach-Object { "$_" }) }
    $line = @($said -cmatch '^linux state: user \S+, \d+ packages [0-9a-f]{64}$')
    if ($LASTEXITCODE -ne 0 -or $line.Count -ne 1) { throw "linux-bash.sh state in ${Distro}: $($said -join ' ')" }
    return $line[0]
}

# Runs `bash $Script` in Linux with $Environment (name -> value; the Windows environment does not cross into WSL, so it
# is passed as `env NAME=VALUE`), in the current directory. Its output lines (stdout and stderr) go to the pipeline and
# $LASTEXITCODE is its exit code, or -1 after one "    FAIL Linux bash: ..." line when it could not run.
# $Distro, $User, $Helper and $CompactLock are for dev.ps1's Test-LinuxBash, which makes each failure happen.
function Invoke-LinuxBash([string]$Script, [hashtable]$Environment = @{}, [string]$Distro = $LinuxBashDistro,
                          [string]$User = $LinuxBashUser, [string]$Helper = (Join-Path $PSScriptRoot "linux-bash.sh"),
                          [string]$CompactLock = $LinuxBashCompactLock) {
    $ErrorActionPreference = "Continue"   # bash's stderr lines must not end the caller (5.1 makes them error records)
    $envArgs = @($Environment.Keys | Sort-Object | ForEach-Object { "$_=$($Environment[$_])" })
    if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) {
        & env @envArgs bash $Script 2>&1 | ForEach-Object { "$_" }
        return
    }
    # A give-up earlier in this run: the same line at once, no second wait.
    if ($global:LinuxBashBuildWait -and $global:LinuxBashBuildWait -ne "done") { "    FAIL Linux bash: $global:LinuxBashBuildWait"; $global:LASTEXITCODE = -1; return }
    $first = -not $global:LinuxBashBuildWait
    $p = Invoke-LinuxBashPreflight $Distro $User $Helper $CompactLock -Wait:$first
    if ($first) { Set-LinuxBashBuildWait $p }
    if ($p.Why) { "    FAIL Linux bash: $($p.Why)"; $global:LASTEXITCODE = -1; return }
    $p.Notes   # the wait's notes, or that a build runs beside this run
    Invoke-WslBash $Distro $User $Script -EnvArgs $envArgs
    if ($LASTEXITCODE -eq -1) { "    FAIL Linux bash: wsl.exe ended with its launcher's error (-1) during the run (WSL shut down?); run again"; $global:LASTEXITCODE = -1 }
}
