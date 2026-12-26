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
# failed"). WSL that does not answer (wsl.exe's own timeout or lost connection, as on a loaded machine) is no failure of
# anything that was to run: the line is "    NOT RUN Linux bash: ..." and $global:LinuxNoAnswer holds wsl.exe's code, so
# dev.ps1 and lint-vm-checks.ps1 end NOT RUN (exit 3), never green and not red (RUY-2337). An image or disk build running in WSL is named, not waited for: it uses root's podman storage and the image,
# the fixtures run as $LinuxBashUser on fakes and temp directories and need no podman (RUY-2092).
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
# RUYA_WSL_COMPACT_MUTEX is for dev.ps1's Test-LinuxNoAnswer only: its stand-in for wsl.exe runs while the real disk is
# compacted too.
$LinuxBashCompactLock = if ($env:RUYA_WSL_COMPACT_MUTEX) { $env:RUYA_WSL_COMPACT_MUTEX } else { "Local\RuyaOS-wsl-compact" }

# wsl.exe's error codes for "it did not answer"; the text around them is in Windows' language, the codes are not.
$LinuxNoAnswerCodes = 'WSAETIMEDOUT|WSAECONNRESET|WSAECONNABORTED|0x8007274c|HCS_E_CONNECTION_TIMEOUT'

# The line for a WSL that did not answer, or $null when $Said is something else.
function Get-LinuxNoAnswer([string]$Said) {
    if ($Said -notmatch $LinuxNoAnswerCodes) { return $null }
    $global:LinuxNoAnswer = $Matches[0]
    return "    NOT RUN Linux bash: WSL did not answer ($($Matches[0])); run again when the machine is quieter"
}

# The one-time step (root): creates $LinuxBashUser and installs the packages scripts/linux-bash.sh lists (a step done
# twice changes nothing). Every
# "missing" FAIL line names it; docs/dev-setup.md quotes the main checkout's, and lint-vm-checks.ps1 checks that it does.
function Get-LinuxBashSetupCommand([string]$Repo) {
    return "wsl -d $LinuxBashDistro -u root bash $(ConvertTo-WslPath $Repo)/scripts/linux-bash.sh setup $LinuxBashUser"
}

# The preflight in Linux (scripts/linux-bash.sh check): WSL not being compacted, the distribution, the user, the packages.
# Returns @{ Why = the FAIL text or $null; Notes = the lines to show (that a build runs beside this run) }.
function Invoke-LinuxBashPreflight([string]$Distro, [string]$User, [string]$Helper, [string]$CompactLock) {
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
    if (-not $free) { return @{ Why = "free-space.ps1 is compacting WSL's disk; run again when it has ended"; Notes = @() } }
    $oldUtf8 = $env:WSL_UTF8
    $env:WSL_UTF8 = "1"   # wsl.exe's own messages are UTF-16 otherwise
    try {
        $pre = $null
        try { $pre = @(& wsl.exe -d $Distro -u $User --cd / -e bash (ConvertTo-WslPath $Helper) check 2>&1 | ForEach-Object { "$_" }) }
        catch { return @{ Why = "wsl.exe was not found: install WSL2 and the $Distro distribution (docs/dev-setup.md, steps 1-2)"; Notes = @() } }
        $code = $LASTEXITCODE
    } finally { $env:WSL_UTF8 = $oldUtf8 }
    $said = ($pre -join " ") -replace '\s+', ' '
    $last = (@($pre | Where-Object { $_.Trim() } | Select-Object -Last 2) -join " ") -replace '\s+', ' '
    $why = $null
    if ($said -match 'WSL_E_DISTRO_NOT_FOUND') { $why = "there is no WSL distribution ${Distro}: install it (docs/dev-setup.md, step 2), then run once: $setup" }
    elseif ($said -match 'WSL_E_USER_NOT_FOUND') { $why = "$Distro has no user ${User}: run once: $setup" }
    elseif ($code -eq 3) { $why = "$Distro lacks $((@($pre | Where-Object { $_ -match '^missing ' } | ForEach-Object { $_ -replace '^missing ', '' })) -join ', '): run once: $setup" }
    elseif ($code -ne 0) { $why = "the preflight in $Distro ended with exit ${code}$(if ($last) { ": $last" }); if WSL is shutting down or compacting, run again when it has ended" }
    return @{ Why = $why; Notes = @($pre | Where-Object { $_.Trim() }) }
}

# One call of wsl.exe for a file of the checkout, in the current directory; stdout and stderr as lines.
function Invoke-WslBash([string]$Distro, [string]$User, [string]$Script, [string[]]$Arguments = @(), [string[]]$EnvArgs = @()) {
    $oldUtf8 = $env:WSL_UTF8
    $env:WSL_UTF8 = "1"
    try {
        & wsl.exe -d $Distro -u $User --cd (Get-Location).ProviderPath -e env @EnvArgs bash (ConvertTo-WslPath $Script) @Arguments 2>&1 | ForEach-Object { "$_" }
    } finally { $env:WSL_UTF8 = $oldUtf8 }
}

# The image or disk build that runs in WSL (linux-bash.sh `builds`), asked after Invoke-LinuxBash's preflight, so no
# wsl.exe starts while the disk is compacted: dev.ps1 `docs` starts no other WSL job beside one (RUY-2337).
# Returns @{ Build = the first one, or $null; Why = why it could not ask, or $null }. "Could not ask" is never "none".
function Get-LinuxBuild([string]$Helper = (Join-Path $PSScriptRoot "linux-bash.sh"), [string]$CompactLock = $LinuxBashCompactLock) {
    $ErrorActionPreference = "Continue"
    if (-not ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) { return @{ Build = $null; Why = $null } }
    $p = Invoke-LinuxBashPreflight $LinuxBashDistro $LinuxBashUser $Helper $CompactLock
    if ($p.Why) { return @{ Build = $null; Why = $p.Why } }
    $said = @(Invoke-WslBash $LinuxBashDistro $LinuxBashUser $Helper "builds" | Where-Object { $_.Trim() })
    if ($LASTEXITCODE -eq 0) { return @{ Build = $said[0]; Why = $null } }
    # pgrep's "nothing matches" is exit 1 and says nothing.
    if ($LASTEXITCODE -eq 1 -and $said.Count -eq 0) { return @{ Build = $null; Why = $null } }
    return @{ Build = $null; Why = "linux-bash.sh builds ended with exit ${LASTEXITCODE}: $($said -join ' ')" }
}

# What the fixtures' Linux is made of (RUY-1998): the line linux-bash.sh `state` prints, the packages and the user. A
# green vmlint part is reused only while it stays the same (lib-test-parts.ps1). Throws when it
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
    $p = Invoke-LinuxBashPreflight $Distro $User $Helper $CompactLock
    if ($p.Why) {
        $noAnswer = Get-LinuxNoAnswer $p.Why
        if ($noAnswer) { $noAnswer } else { "    FAIL Linux bash: $($p.Why)" }
        $global:LASTEXITCODE = -1; return
    }
    # Not into the pipeline: the script's own output is what the caller reads and compares.
    $p.Notes | ForEach-Object { Write-Host $_ }
    $lost = ""
    $red = @()
    Invoke-WslBash $Distro $User $Script -EnvArgs $envArgs | ForEach-Object {
        if ($_ -match $LinuxNoAnswerCodes) { $lost = $_ }
        if ($_ -cmatch '^\s*FAIL ') { $red += $_.Trim() }
        $_
    }
    if ($LASTEXITCODE -eq -1) {
        $noAnswer = Get-LinuxNoAnswer $lost
        # What was red before WSL dropped out stays said on the verdict's line.
        if ($noAnswer -and $red) { $noAnswer += "; before that it printed $($red.Count) FAIL line(s), the first: $($red[0])" }
        if ($noAnswer) { $noAnswer } else { "    FAIL Linux bash: wsl.exe ended with its launcher's error (-1) during the run (WSL shut down?); run again" }
        $global:LASTEXITCODE = -1
    }
}
