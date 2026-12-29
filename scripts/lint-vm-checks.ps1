# VM check lint (T-296): the lead-run VM checks (scripts\vm-*-check.sh, vm-*.ps1) are checked on the
# host as far as a host can:
#   - every scripts\vm-*.sh passes `bash -n` and is tracked with the exec bit (100755);
#   - every scripts\vm-*.ps1 parses;
#   - scripts\test-vm-checks.sh runs the parts that work on canned data (volume records by key, a
#     refusal is pkcheck exit 1, an error reply from ListVolumes is not an empty list, cleanup on an
#     early failure);
#   - vm-iso-check.ps1 refuses the development disks as -Disk (Windows only: the script is Windows-only).
# Used by dev.ps1 (test) and by the CI workflow. Works on Windows PowerShell 5.1 and on pwsh.
#   - every scripts\vm-*.sh has the `# modes:` line vm-queue.ps1 reads, and it lists exactly the modes the
#     script dispatches (RUY-860); the queue's skip rules (a mode not listed, the .play files missing) are
#     tested on temporary folders.
# Exit code 0 = fine, 1 = findings.
#
#   .\scripts\lint-vm-checks.ps1
#   .\scripts\lint-vm-checks.ps1 -Quick     # skips only section 2 (test-vm-checks.sh, the minutes); prints a SKIPPED line
# -Quick (RUY-1217) is for the loop that edits this lint or vm-queue-lib.ps1 (revert-check.ps1 -Mode vmlint passes it).
# It is never a gate: dev.ps1 (test) and CI run the full lint. dev.ps1's Test-VmChecks fails unless the output is that
# of a complete run (no SKIPPED line, the test-vm-checks.sh summary, the full ok line), and lint-quick-callers.ps1
# fails if any script, workflow or hook but revert-check.ps1 passes the switch.
# -SelfTest (RUY-2337, dev.ps1's Test-LinuxNoAnswer runs it): a -Quick run after one that got no answer from WSL still
# reports its finding. It lives here because no other script may pass -Quick.
param([switch]$Quick, [switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
$Scripts = Join-Path $Repo "scripts"
if ($SelfTest) {
    # The one finding is a script the index does not track as executable; the index is a copy, for this run only.
    $index = Join-Path $Repo "output\noanswer-index"
    # Git for Windows: another git in the PATH (MSYS) answers with /d/... paths.
    $git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
    New-Item -ItemType Directory -Force (Split-Path -Parent $index) | Out-Null
    Copy-Item -LiteralPath "$(& $git -C $Repo rev-parse --path-format=absolute --git-path index)".Trim() -Destination $index -Force
    $oldIndex = $env:GIT_INDEX_FILE
    try {
        $env:GIT_INDEX_FILE = $index
        & $git -C $Repo update-index --chmod=-x scripts/linux-bash.sh
        $global:LinuxNoAnswer = "WSAETIMEDOUT"
        $said = (& $PSCommandPath -Quick *>&1 | Out-String -Width 4096); $code = $LASTEXITCODE
    } finally {
        $env:GIT_INDEX_FILE = $oldIndex
        $global:LinuxNoAnswer = $null
        Remove-Item -LiteralPath $index -ErrorAction SilentlyContinue
    }
    if ($code -ne 1 -or $said -notmatch 'VM check lint: 1 finding\(s\)') {
        Write-Host "    lint-vm-checks self-test: -Quick after a run with no answer: exit $code (want 1, one finding): $said"
        exit 1
    }
    Write-Host "    lint-vm-checks self-test: ok"
    exit 0
}
$problems = New-Object System.Collections.Generic.List[string]
. (Join-Path $Scripts "vm-queue-lib.ps1")
. (Join-Path $Scripts "lib-bash.ps1")

$bash = Find-Bash
if (-not $bash) { Write-Host "    bash was not found: the VM check scripts cannot be checked" -ForegroundColor Yellow; exit 1 }
$bashScripts = @(Get-ChildItem $Scripts -Filter "vm-*.sh") + @(Get-Item (Join-Path $Scripts "test-vm-checks.sh"), (Join-Path $Scripts "play-vm-files.sh"), (Join-Path $Scripts "sample-vm-files.sh"), (Join-Path $Scripts "lib-samples.sh"), (Join-Path $Scripts "linux-bash.sh"))

# 1. syntax and exec bit
$modes = @{}
$list = Run-Native "git" @("-C", $Repo, "ls-files", "-s", "--", "scripts/vm-*.sh", "scripts/test-vm-checks.sh", "scripts/play-vm-files.sh", "scripts/sample-vm-files.sh", "scripts/lib-samples.sh", "scripts/linux-bash.sh")
if ($list.code -ne 0) { throw "git ls-files failed ($($list.code)): $($list.out)" }
foreach ($line in $list.out -split "`n") {
    if ($line -match '^(\d+) [0-9a-f]+ \d+\t(.+)$') { $modes[$Matches[2]] = $Matches[1] }
}
foreach ($f in $bashScripts) {
    $rel = "scripts/$($f.Name)"
    $r = Run-Native $bash @("-n", ($f.FullName -replace '\\', '/'))
    if ($r.code -ne 0) { $problems.Add("${rel}: fails bash -n: $(($r.out -split "`n" | Select-Object -First 1))") }
    if (-not $modes.ContainsKey($rel)) { $problems.Add("${rel}: not tracked by git (git add it, then the exec bit can be checked)") }
    elseif ($modes[$rel] -ne "100755") { $problems.Add("${rel}: mode $($modes[$rel]), want 100755 (git update-index --chmod=+x $rel)") }
}
# 1b. A check that passes without checking (lead-6 T-322, lead-7 T-376): the image has no jq, so a
# step that needs it must fail, not skip; parse JSON with python3 (PLANNING.md, Lessons).
foreach ($f in $bashScripts) {
    $n = 0
    foreach ($l in [IO.File]::ReadAllLines($f.FullName)) {
        $n++
        if ($l -match '^\s*#') { continue }
        if ($l -match '(^|[\s|;(&`$])jq(\s|$)') { $problems.Add("scripts/$($f.Name):${n}: uses jq, which the image does not have (parse with python3 -I -c)") }
    }
}
foreach ($f in Get-ChildItem $Scripts -Filter "vm-*.ps1") {
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) { $problems.Add("scripts/$($f.Name): does not parse: $($errors[0].Message)") }
}

# 1b2. No fixture asks for a permission the image's global override denies (RUY-1515, ADR-048 A15 (i) point 5): the
# override negates it whatever the app's metadata says, so the grant would only break the check on the first image
# that ships the global. A fixture that needs the permission carries what it needs (scripts/lib/vm-flatpak-rt.sh).
# The tokens are read from image/security-baseline.json (flatpak_global_denies), so the list grows with the baseline.
# The one exception is a fixture that tests the deny itself: its function header carries
# `# lint-vm-checks: global-deny-probe`, which exempts that function (up to its closing `}` in column 0).
function Get-VmGlobalDenyProblems([string]$Path, [string[]]$Denied) {
    $found = New-Object System.Collections.Generic.List[string]
    $exempt = $false
    $markedAt = 0
    $n = 0
    foreach ($l in [IO.File]::ReadAllLines($Path)) {
        $n++
        if ($l -match '^\s*[A-Za-z_][A-Za-z0-9_]*\(\)\s*\{.*#\s*lint-vm-checks:\s*global-deny-probe') { $exempt = $true; $markedAt = $n; continue }
        if ($exempt) { if ($l -match '^\}') { $exempt = $false }; continue }
        if ($l -match '^\s*#') { continue }
        foreach ($t in $Denied) {
            if ($l -match ('--filesystem=' + [regex]::Escape($t) + '(:(ro|rw|create))?(?![A-Za-z0-9_/.-])')) { $found.Add("${n}: grants --filesystem=$t, which the image's global override denies (carry what the fixture needs in its runtime: scripts/lib/vm-flatpak-rt.sh)") }
        }
    }
    # fail closed: a marked function that never closes would exempt the rest of the file
    if ($exempt) { $found.Add("${markedAt}: the global-deny-probe function has no closing } in column 0, so it exempts nothing") }
    return $found
}
$baseline = Get-Content -Raw (Join-Path $Repo "image\security-baseline.json") | ConvertFrom-Json
$deniedFs = @($baseline.flatpak_global_denies | ForEach-Object { $_.token } | Where-Object { $_ -like "--nofilesystem=*" } | ForEach-Object { $_.Substring("--nofilesystem=".Length) })
if ($deniedFs.Count -eq 0) { $problems.Add("image/security-baseline.json: flatpak_global_denies lists no --nofilesystem= token (the global-deny rule has nothing to check)") }
foreach ($f in @(Get-ChildItem $Scripts -Filter "vm-*.sh") + @(Get-ChildItem (Join-Path $Scripts "spikes") -Filter "*.sh" -Recurse)) {
    foreach ($p in @(Get-VmGlobalDenyProblems $f.FullName $deniedFs)) { $problems.Add("$($f.FullName.Substring($Repo.Length + 1) -replace '\\', '/'):$p") }
}
# the rule on fixtures: a planted grant (bare, with a mode, in a command that continues a line) fails, a token that only starts
# like a denied one does not, a comment does not, and the marked function passes while a function after it does not
$gd = Join-Path ([IO.Path]::GetTempPath()) ("ruya-globaldeny-" + [guid]::NewGuid().ToString("N") + ".sh")
try {
    $gdCases = @(
        @{ name = "bare"; want = 1; lines = @('flatpak build-finish --command=run --filesystem=host-os "$d"') },
        @{ name = "ro"; want = 1; lines = @('flatpak build-finish --command=run --socket=x11 --filesystem=host-os:ro "$d"') },
        @{ name = "override"; want = 1; lines = @('flatpak override --system --filesystem=xdg-data:rw "$app"') },
        @{ name = "continued"; want = 1; lines = @('flatpak build-finish --command=sh \', '    --filesystem=home \', '    "$d"') },
        @{ name = "host"; want = 1; lines = @('flatpak build-finish --filesystem=host "$d"') },
        @{ name = "allowed-token"; want = 0; lines = @('flatpak build-finish --command=run --filesystem=/var/tmp/x:ro --filesystem=xdg-data/sub "$d"') },
        @{ name = "prefix-run-media"; want = 0; lines = @('flatpak build-finish --filesystem=/run/media:ro "$d"') },
        @{ name = "prefix-xdg-run-sub"; want = 0; lines = @('flatpak build-finish --filesystem=xdg-run/pipewire-0 "$d"') },
        @{ name = "exact-run"; want = 1; lines = @('flatpak build-finish --filesystem=/run:ro "$d"') },
        @{ name = "exact-xdg-run"; want = 1; lines = @('flatpak override --filesystem=xdg-run "$d"') },
        @{ name = "exact-tilde"; want = 1; lines = @('flatpak override --filesystem=~:rw "$d"') },
        @{ name = "comment"; want = 0; lines = @('# the old fixture used --filesystem=host-os:ro') },
        @{ name = "marked-function"; want = 0; lines = @('sb_setup() {   # lint-vm-checks: global-deny-probe (tests the deny)', '    flatpak build-finish --filesystem=host --filesystem=host-os "$d"', '}') },
        @{ name = "marked-never-closed"; want = 1; lines = @('sb_setup() {   # lint-vm-checks: global-deny-probe', '    flatpak build-finish --filesystem=host-os "$d"') },
        @{ name = "function-after-marked"; want = 1; lines = @('sb_setup() {   # lint-vm-checks: global-deny-probe', '    :', '}', 'other() {', '    flatpak build-finish --filesystem=host-os "$d"', '}') }
    )
    foreach ($c in $gdCases) {
        [IO.File]::WriteAllText($gd, "#!/usr/bin/env bash`n" + ($c.lines -join "`n") + "`n")
        $got = @(Get-VmGlobalDenyProblems $gd @("host", "host-os", "home", "xdg-data", "/run", "xdg-run", "~")).Count
        if ($got -ne $c.want) { $problems.Add("global-deny fixture '$($c.name)': $got finding(s), want $($c.want)") }
    }
} finally { Remove-Item $gd -ErrorAction SilentlyContinue }

# 1b3. No VM check reaches the host's /usr through /run/host/usr (RUY-1549): the image's global override denies host-os,
# so the path is not in a sandbox and the line fails on the first image that ships the global (RUY-1515 left one in
# vm-platform-check.sh). A fixture carries its own interpreter (scripts/lib/vm-flatpak-rt.sh) and runs it by
# `flatpak run --command=python3`. A line that only tests whether the path is visible says so in a marker
# `# lint-vm-checks: host-usr-probe` at its end (inside a probe's sh text it is an sh comment); comment lines are skipped.
function Get-VmHostUsrProblems([string]$Path) {
    $found = New-Object System.Collections.Generic.List[string]
    $n = 0
    foreach ($l in [IO.File]::ReadAllLines($Path)) {
        $n++
        if ($l -match '^\s*#') { continue }
        if ($l -notmatch '/run/host/usr') { continue }
        if ($l -match '#\s*lint-vm-checks:\s*host-usr-probe\s*$') { continue }
        $found.Add("${n}: reaches the host's /usr through /run/host/usr, which the global override hides (run the runtime's own program: flatpak run --command=python3; a visibility probe carries # lint-vm-checks: host-usr-probe at its end)")
    }
    return $found
}
foreach ($f in @(Get-ChildItem $Scripts -Filter "vm-*.sh") + @(Get-ChildItem (Join-Path $Scripts "spikes") -Filter "*.sh" -Recurse)) {
    foreach ($p in @(Get-VmHostUsrProblems $f.FullName)) { $problems.Add("$($f.FullName.Substring($Repo.Length + 1) -replace '\\', '/'):$p") }
}
# the rule on fixtures: the path in a command fails, in a probe line with the marker it does not, a marker on another line
# does not cover it, a comment does not count, and every line is counted
$hu = Join-Path ([IO.Path]::GetTempPath()) ("ruya-hostusr-" + [guid]::NewGuid().ToString("N") + ".sh")
try {
    $huCases = @(
        @{ name = "command"; want = 1; lines = @('flatpak run --command=sh "$app" -c "PYTHONHOME=/run/host/usr /run/host/usr/bin/python3 -I x"') },
        @{ name = "probe-marked"; want = 0; lines = @('[ -e /run/host/usr/bin ] && echo visible || echo hidden   # lint-vm-checks: host-usr-probe') },
        @{ name = "marker-elsewhere"; want = 1; lines = @('# lint-vm-checks: host-usr-probe', '[ -e /run/host/usr/bin ] && echo visible') },
        @{ name = "comment"; want = 0; lines = @('# the old check ran /run/host/usr/bin/python3') },
        @{ name = "two-lines"; want = 2; lines = @('a=/run/host/usr/lib64', 'b=/run/host/usr/bin') }
    )
    foreach ($c in $huCases) {
        [IO.File]::WriteAllText($hu, "#!/usr/bin/env bash`n" + ($c.lines -join "`n") + "`n")
        $got = @(Get-VmHostUsrProblems $hu).Count
        if ($got -ne $c.want) { $problems.Add("host-usr fixture '$($c.name)': $got finding(s), want $($c.want)") }
    }
} finally { Remove-Item $hu -ErrorAction SilentlyContinue }

# 1b3b. No short wait (ADR-058): a `<NAME>_WAIT=<n>` or `<name>_wait=<n>` below 10 s (also quoted either way, or as a
# `"${1:-<n>}"` or `"${X_WAIT:-<n>}"` default) in test-vm-checks.sh or a vm-*.sh is a wait a loaded host misses (RUY-1917,
# RUY-1893) or a quiet period that stands in for a fence; a wait ends on its event or a sentinel its fake writes, and the
# deadline only bounds it. A wait value compared with a counter (`-lt "$x_wait"`) is a number of polls, not seconds
# (RUY-1979: NOTIF_WAIT=10 polls of 0.2 s were 2 s): wait_for (lib/vm-wait.sh) waits by the clock. So is a loop counter (`x=$((x + 1))`)
# compared with a positional parameter, the parameter itself, scaled, or a name assigned from it (RUY-1992: wait_file's "20 s"
# ran out in under 6 s). A line that must keep one says why and
# names the ticket that removes it, `# vmt-wait: RUY-<n> <why>`, at its end or on the comment line right above the command
# (it covers the lines the command continues onto with \, which cannot carry a comment); a marker without a ticket and a
# reason does not count.
function Get-VmShortWaitProblems([string]$Path) {
    $found = New-Object System.Collections.Generic.List[string]
    $marker = '#\s*vmt-wait:\s*RUY-\d+\s+\S'
    $above = $false
    $command = $false
    $n = 0
    $lines = [IO.File]::ReadAllLines($Path)
    # The file's loop counters, and the names that hold a positional parameter.
    $counters = @{}; $positional = @{}
    foreach ($l in $lines) {
        foreach ($m in [regex]::Matches($l, '\b(\w+)=\$\(\(\s*\1\s*\+')) { $counters[$m.Groups[1].Value] = $true }
        foreach ($m in [regex]::Matches($l, '\b([A-Za-z_]\w*)="?\$\{?[1-9]')) { $positional[$m.Groups[1].Value] = $true }
    }
    $operand = '"?\$(?:\(\(\s*\$)?\{?(\w+)[^\s\]]*(?:\s*[*+/]\s*\d+\s*\)\)"?)?'
    foreach ($l in $lines) {
        $n++
        if ($l -match '^\s*#') { $above = $l -match $marker; $command = $false; continue }
        $marked = $above -or $command -or ($l -match $marker)
        $above = $false
        $command = $marked -and ($l -match '\\$')
        if ($marked) { continue }
        foreach ($m in [regex]::Matches($l, "$operand\s+-(?:lt|le|gt|ge)\s+$operand")) {
            $a = $m.Groups[1].Value; $b = $m.Groups[2].Value
            foreach ($pair in @(@($a, $b), @($b, $a))) {
                if ($counters[$pair[0]] -and ($pair[1] -match '^\d+$' -or $positional[$pair[1]])) {
                    $found.Add("${n}: $($pair[0]) counts polls up to a positional parameter, not seconds (ADR-058: wait_for of lib/vm-wait.sh waits by the clock; a line that must keep it carries # vmt-wait: RUY-<n> <why>)")
                    break
                }
            }
        }
        foreach ($m in [regex]::Matches($l, '-(?:lt|le|gt|ge)\s+["'']?\$\{?([A-Za-z0-9_]*(?:WAIT|wait))\b')) {
            $found.Add("${n}: $($m.Groups[1].Value) is compared with a counter, so it counts polls, not seconds (ADR-058: wait_for of lib/vm-wait.sh waits by the clock; a line that must keep it carries # vmt-wait: RUY-<n> <why>)")
        }
        foreach ($m in [regex]::Matches($l, '\b([A-Za-z0-9_]*(?:WAIT|wait))=(["'']?)(\$\{[A-Za-z0-9_]+:-)?([0-9]+(\.[0-9]+)?)')) {
            if ([double]::Parse($m.Groups[4].Value, [Globalization.CultureInfo]::InvariantCulture) -ge 10) { continue }
            $found.Add("${n}: $($m.Groups[1].Value)=$($m.Groups[4].Value) is a wait under 10 s (ADR-058: wait for the event or a sentinel; a line that must keep it carries # vmt-wait: RUY-<n> <why>)")
        }
    }
    return $found
}
foreach ($f in @(Get-ChildItem $Scripts -Filter "vm-*.sh") + @(Get-Item (Join-Path $Scripts "test-vm-checks.sh"))) {
    foreach ($p in @(Get-VmShortWaitProblems $f.FullName)) { $problems.Add("scripts/$($f.Name):$p") }
}
# the rule on fixtures: a short value and a short default fail, 10 s and more pass, a marker with a ticket and a reason on
# the line or on the comment line right above passes, a bare marker or one without a ticket does not, nor one two lines up;
# a comment does not count, a variable is no number, and each short wait of a line is one finding
$sw = Join-Path ([IO.Path]::GetTempPath()) ("ruya-shortwait-" + [guid]::NewGuid().ToString("N") + ".sh")
try {
    $swCases = @(
        @{ name = "short"; want = 1; lines = @('PLAT_MG_WAIT=3 bash "$here/vm-platform-check.sh" manage') },
        @{ name = "short-default"; want = 1; lines = @('    NOTIF_WAIT="${1:-3}" \', '        bash x.sh') },
        @{ name = "fraction"; want = 1; lines = @('X_WAIT=0.5 run') },
        @{ name = "zero"; want = 1; lines = @('PLAT_RESTART_WAIT=0 run') },
        @{ name = "ten"; want = 0; lines = @('X_WAIT=10 run') },
        @{ name = "long-default"; want = 0; lines = @('X_WAIT="${2:-60}" run') },
        @{ name = "variable"; want = 0; lines = @('X_WAIT="$wait" run') },
        @{ name = "marked"; want = 0; lines = @('X_WAIT=2 run   # vmt-wait: RUY-1 the fake answers at once') },
        @{ name = "marked-above"; want = 0; lines = @('# vmt-wait: RUY-1 the fake answers at once', 'X_WAIT=2 Y=1 \', '    run') },
        @{ name = "marked-above-continued"; want = 0; lines = @('# vmt-wait: RUY-1 the fake answers at once', 'A=1 \', '    X_WAIT=2 \', '    run') },
        @{ name = "after-the-command"; want = 1; lines = @('# vmt-wait: RUY-1 the fake answers at once', 'A=1 run', 'X_WAIT=2 run') },
        @{ name = "bare-marker"; want = 1; lines = @('X_WAIT=2 run   # vmt-wait:') },
        @{ name = "marker-no-ticket"; want = 1; lines = @('X_WAIT=2 run   # vmt-wait: the fake answers at once') },
        @{ name = "marker-two-up"; want = 1; lines = @('# vmt-wait: RUY-1 the fake answers at once', 'other', 'X_WAIT=2 run') },
        @{ name = "comment"; want = 0; lines = @('# the old fixture had X_WAIT=2') },
        @{ name = "two-on-a-line"; want = 2; lines = @('A_WAIT=2 B_WAIT=3 KIT_WAIT=20 run') },
        @{ name = "named-default"; want = 1; lines = @('x_wait="${X_WAIT:-3}"') },
        @{ name = "named-default-long"; want = 0; lines = @('mg_wait="${PLAT_MG_WAIT:-60}"') },
        @{ name = "single-quoted"; want = 1; lines = @('X_WAIT=''3'' run') },
        @{ name = "lower-case"; want = 1; lines = @('kwait=3') },
        @{ name = "poll-count"; want = 1; lines = @('    while [ "$n" -lt "${NOTIF_WAIT:-25}" ]; do sleep 0.2; done') },
        @{ name = "poll-count-variable"; want = 1; lines = @('until seen || [ "$n" -ge "$c8_wait" ]; do sleep 1; done') },
        @{ name = "poll-count-marked"; want = 0; lines = @('# vmt-wait: RUY-1 a counted quiet period', 'while [ "$n" -lt "$x_wait" ]; do :; done') },
        @{ name = "not-a-wait"; want = 0; lines = @('[ "$waited" -ge "$cap_min" ] && [ "$SECONDS" -gt "$end" ]') },
        @{ name = "positional-count"; want = 1; lines = @('[ "$n" -ge "$3" ] && return 1', 'sleep 1; n=$((n + 1))') },
        @{ name = "positional-alias"; want = 1; lines = @('local s="$1"', '[ "$n" -ge "$s" ] && return 1', 'n=$((n + 1))') },
        @{ name = "positional-scaled"; want = 1; lines = @('while [ "$n" -lt "$(( $2 * 10 ))" ]; do n=$((n + 1)); done') },
        @{ name = "positional-first"; want = 1; lines = @('[ "$4" -gt "$n" ] || return 1', 'n=$((n + 1))') },
        @{ name = "positional-marked"; want = 0; lines = @('# vmt-wait: RUY-1 a counted quiet period', '[ "$n" -ge "$3" ] && return 1', 'n=$((n + 1))') },
        @{ name = "positional-no-counter"; want = 0; lines = @('[ "$(held_count)" -gt "$1" ] && [ "$got" -ge "$2" ]') }
    )
    foreach ($c in $swCases) {
        [IO.File]::WriteAllText($sw, "#!/usr/bin/env bash`n" + ($c.lines -join "`n") + "`n")
        $got = @(Get-VmShortWaitProblems $sw).Count
        if ($got -ne $c.want) { $problems.Add("short-wait fixture '$($c.name)': $got finding(s), want $($c.want)") }
    }
} finally { Remove-Item $sw -ErrorAction SilentlyContinue }

# 1b4. No fixture app under the image's namespace (RUY-1642): ruya_flatpak::installation_for answers the image installation
# for every org.ruyaos.* id (RUY-1368), so a fixture installed into /var under one would be launched from the wrong
# installation. A VM check spells an org.ruyaos.* name only when it is a bus name or interface of api/dbus (every file
# there is org.ruyaos.<Name>.xml; the name and everything below it at a dot) or an entry of scripts/vm-first-party-ids.txt
# (a real first-party id, an annotation, an extension point); every other fixture id lives under the one prefix
# $FixtureNs, which a file spells at most once outside its comments (its constant: fixture_ns, FIXTURE_NS, $waylandApp).
# Escaped dots (org\.ruyaos\.X, org[.]ruyaos[.]X) count as dots, and a built name (org.ruyaos.$x) is refused.
$FixtureNs = "test.ruyaos.fixture"
function Get-VmFixtureIdProblems([string]$Path, [string[]]$Allowed, [hashtable]$Used) {
    $found = New-Object System.Collections.Generic.List[string]
    $n = 0
    $literals = 0
    foreach ($raw in [IO.File]::ReadAllLines($Path)) {
        $n++
        $l = $raw.Replace('\.', '.').Replace('[.]', '.')
        foreach ($m in [regex]::Matches($l, '(?<![A-Za-z0-9_.$-])org\.ruyaos\.(?:[A-Za-z0-9_-]|\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*)+(?:\.(?:[A-Za-z0-9_-]|\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*)+)*')) {
            $tok = $m.Value
            $hit = @($Allowed | Where-Object { $tok -ceq $_ -or $tok.StartsWith($_ + ".", [StringComparison]::Ordinal) })
            if ($hit.Count -eq 0) {
                $found.Add("${n}: $tok is under the image's namespace org.ruyaos.*, where a fixture app must not live (installation_for answers the image installation): name the fixture under $FixtureNs (the file's fixture_ns), or add a real first-party id to scripts/vm-first-party-ids.txt")
            } elseif ($Used) { foreach ($h in $hit) { $Used[$h] = $true } }
        }
        if ($raw -notmatch '^\s*#' -and $raw.Contains($FixtureNs)) { $literals++; if ($literals -eq 2) { $found.Add("${n}: spells $FixtureNs a second time outside a comment (one constant per file: fixture_ns, FIXTURE_NS; build every fixture id from it)") } }
    }
    return $found
}
$apiNames = @(Get-ChildItem (Join-Path $Repo "api\dbus") -Filter "org.ruyaos.*.xml" | ForEach-Object { $_.Name.Substring(0, $_.Name.Length - 4) })
if ($apiNames.Count -eq 0) { $problems.Add("api/dbus: no org.ruyaos.*.xml (the fixture-id rule has no bus names to allow)") }
$firstPartyFile = Join-Path $Scripts "vm-first-party-ids.txt"
$firstParty = @([IO.File]::ReadAllLines($firstPartyFile) | Where-Object { $_ -match '^org\.ruyaos\.\S+' } | ForEach-Object { ($_ -split '\s+')[0] })
$usedIds = @{}
$fixtureFiles = @(Get-ChildItem $Scripts -File | Where-Object { $_.Name -match '^(vm[-_]|test-vm-checks\.sh$|play-vm-files\.sh$|sample-vm-files\.sh$)' -and $_.Extension -in ".sh", ".py", ".ps1", ".qml" }) + @(Get-ChildItem (Join-Path $Scripts "lib") -File -Filter "vm-*")
foreach ($f in $fixtureFiles) {
    foreach ($p in @(Get-VmFixtureIdProblems $f.FullName ($apiNames + $firstParty) $usedIds)) { $problems.Add("$($f.FullName.Substring($Repo.Length + 1) -replace '\\', '/'):$p") }
}
foreach ($id in $firstParty) {
    if (-not $usedIds.ContainsKey($id)) { $problems.Add("scripts/vm-first-party-ids.txt: $id is spelled by no VM check (delete the entry)") }
}
# the rule on fixtures: a fixture id fails (bare, in a comment, with escaped dots, built from a variable, a name only
# starting like an allowed one), a bus name, a name below an allowed entry and the prefix's constant pass, a second literal fails
$fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-fixtureid-" + [guid]::NewGuid().ToString("N") + ".sh")
try {
    $fxCases = @(
        @{ name = "fixture"; want = 1; lines = @('rt=org.ruyaos.TestRuntime') },
        @{ name = "fixture-in-comment"; want = 1; lines = @('# installs org.ruyaos.TestWaylandClient') },
        @{ name = "fixture-escaped"; want = 1; lines = @('grep -E ''pads for org\.ruyaos\.VmCheck'' x') },
        @{ name = "fixture-bracketed"; want = 1; lines = @('grep -E ''^org[.]ruyaos[.]Test'' x') },
        @{ name = "fixture-built"; want = 1; lines = @('app=org.ruyaos.${name}') },
        @{ name = "fixture-with-dash"; want = 1; lines = @('sleeper=org.ruyaos.Test-Sleeper') },
        @{ name = "two-on-a-line"; want = 2; lines = @('a=org.ruyaos.TestA b=org.ruyaos.TestB') },
        @{ name = "bus-name"; want = 0; lines = @('svc=org.ruyaos.Session1', 'busctl call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1.Sub X') },
        @{ name = "bus-name-file"; want = 0; lines = @('cp /usr/share/dbus-1/system.d/org.ruyaos.Session1.conf x') },
        @{ name = "bus-name-only-at-a-dot"; want = 1; lines = @('app=org.ruyaos.Session1Test') },
        @{ name = "allowed-below"; want = 0; lines = @('ext=org.ruyaos.Play.Runner.Wine11') },
        @{ name = "allowed-only-at-a-dot"; want = 1; lines = @('ext=org.ruyaos.Play.Runnerx') },
        @{ name = "glob"; want = 0; lines = @('ls /usr/share/dbus-1/system.d/org.ruyaos.*.conf') },
        @{ name = "not-ours"; want = 0; lines = @('flatpak install play.org.ruyaos.Test x', 'x=notorg.ruyaos.Test') },
        @{ name = "prefix-constant"; want = 0; lines = @('fixture_ns=test.ruyaos.fixture', 'rt=${fixture_ns}.TestRuntime', '# ids live under test.ruyaos.fixture') },
        @{ name = "prefix-spelled-twice"; want = 1; lines = @('fixture_ns=test.ruyaos.fixture', 'app=test.ruyaos.fixture.TestApp') }
    )
    foreach ($c in $fxCases) {
        [IO.File]::WriteAllText($fx, "#!/usr/bin/env bash`n" + ($c.lines -join "`n") + "`n")
        $got = @(Get-VmFixtureIdProblems $fx @("org.ruyaos.Session1", "org.ruyaos.Play.Runner") $null).Count
        if ($got -ne $c.want) { $problems.Add("fixture-id fixture '$($c.name)': $got finding(s), want $($c.want)") }
    }
} finally { Remove-Item $fx -ErrorAction SilentlyContinue }

# 1c. The modes line (RUY-860): the queue reads it, so it must say what the script dispatches.
foreach ($f in Get-ChildItem $Scripts -Filter "vm-*.sh") {
    foreach ($p in @(Get-VmModesProblems $f.FullName)) { $problems.Add("scripts/$($f.Name): $p") }
    if ($null -eq (Get-VmModes $f.FullName)) { continue }
    # the `# needs:` lines (RUY-1163): readable, a known keyword, every mode named is one the script lists
    foreach ($p in @(Get-VmNeedsProblems $f.FullName)) { $problems.Add("scripts/$($f.Name): $p") }
    foreach ($p in @(Get-VmSignsOutProblems $f.FullName)) { $problems.Add("scripts/$($f.Name): $p") }
    foreach ($p in @(Get-VmResetsHomeProblems $f.FullName)) { $problems.Add("scripts/$($f.Name): $p") }
}

# 1d. The queue's skip rules on a temporary tree: a mode not listed, no modes line, a missing script,
# the .play checks without the package and ruya-pack (and with them).
$qt = Join-Path ([IO.Path]::GetTempPath()) ("ruya-queue-lint-" + [guid]::NewGuid().ToString("N"))
try {
    $qs = Join-Path $qt "scripts"
    New-Item -ItemType Directory -Force $qs | Out-Null
    [IO.File]::WriteAllText((Join-Path $qs "vm-a-check.sh"), "#!/usr/bin/env bash`n# modes: check other`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-b-check.sh"), "#!/usr/bin/env bash`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-play-check.sh"), "#!/usr/bin/env bash`n# modes: check helper verify perms remove launch running rollback launch-windows bundled exit-codes exit-codes-windows registry-cut rom-build rom-door rom-tile lifecycle parse`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-library-check.sh"), "#!/usr/bin/env bash`n# modes: check play romlink`n")
    # The `# needs:` reader (RUY-1163): a listed mode, a mode not listed, `all`, no line, the default mode of
    # a bare call, and the lines that cannot be read (each must carry an error; the 1c loop fails on it).
    $needsHead = "#!/usr/bin/env bash`n"
    $needFixtures = @(
        @{ name = "needs-listed"; head = "# modes: check other`n# needs: profile check`n"; check = "vm-n-check.sh check"; want = $true },
        @{ name = "needs-other-mode"; head = "# modes: check other`n# needs: profile check`n"; check = "vm-n-check.sh other"; want = $false },
        @{ name = "needs-bare-default"; head = "# modes: other check`n# needs: profile check`nmode=`"`${1:-check}`"`n"; check = "vm-n-check.sh"; want = $true },
        @{ name = "needs-bare-not-default"; head = "# modes: other check`n# needs: profile other`nmode=`"`${1:-check}`"`n"; check = "vm-n-check.sh"; want = $false },
        @{ name = "needs-bare-after-function-default"; head = "# modes: check other`n# needs: profile check`nwho() { local u=`"`${1:-root}`"; }`nmode=`"`${1:-check}`"`n"; check = "vm-n-check.sh"; want = $true },
        @{ name = "needs-all"; head = "# modes: check other`n# needs: profile all`n"; check = "vm-n-check.sh other"; want = $true },
        @{ name = "needs-none"; head = "# modes: check other`n"; check = "vm-n-check.sh check"; want = $false },
        @{ name = "needs-prose-comment"; head = "# modes: check`n# needs the shell running`n"; check = "vm-n-check.sh check"; want = $false },
        @{ name = "needs-unlisted-mode"; head = "# modes: check`n# needs: profile check ghost`n"; check = "vm-n-check.sh ghost"; want = $true; bad = "does not list: ghost" },
        @{ name = "needs-unknown-keyword"; head = "# modes: check`n# needs: pad check`n"; check = "vm-n-check.sh check"; want = $false; bad = "unknown need 'pad'" },
        @{ name = "needs-empty"; head = "# modes: check`n# needs:`n"; check = "vm-n-check.sh check"; want = $false; bad = "no keyword" },
        @{ name = "needs-no-mode"; head = "# modes: check`n# needs: profile`n"; check = "vm-n-check.sh check"; want = $false; bad = "lists no mode" },
        @{ name = "needs-all-and-mode"; head = "# modes: check`n# needs: profile all check`n"; check = "vm-n-check.sh check"; want = $false; bad = "cannot be combined" },
        @{ name = "needs-twice"; head = "# modes: check other`n# needs: profile check`n# needs: profile other`n"; check = "vm-n-check.sh check"; want = $true; bad = "declared twice" }
    )
    foreach ($nf in $needFixtures) {
        [IO.File]::WriteAllText((Join-Path $qs "vm-n-check.sh"), $needsHead + $nf.head)
        $got = Get-CheckNeedsProfile $nf.check $qs
        if ($got -ne $nf.want) { $problems.Add("needs fixture '$($nf.name)': '$($nf.check)' needs a profile = $got, want $($nf.want)") }
        $bad = @(Get-VmNeedsProblems (Join-Path $qs "vm-n-check.sh"))
        if ($nf.bad) {
            if (-not ($bad | Where-Object { $_ -like "*$($nf.bad)*" })) { $problems.Add("needs fixture '$($nf.name)': the lint would not report '$($nf.bad)', got: $($bad -join ' | ')") }
        } elseif ($bad) { $problems.Add("needs fixture '$($nf.name)': reported a problem on a good line: $($bad -join ' | ')") }
    }
    # `# needs: no-profile` (RUY-1667): a mode that needs an empty profile store. The queue runs it before the sign-in:
    # Get-QueueOrder puts it before every other check, each group in the order given; one mode cannot need both.
    $noProfileFixtures = @(
        @{ name = "np-listed"; head = "# modes: check other`n# needs: no-profile check`n"; check = "vm-n-check.sh check"; want = $true },
        @{ name = "np-other-mode"; head = "# modes: check other`n# needs: no-profile check`n"; check = "vm-n-check.sh other"; want = $false },
        @{ name = "np-all"; head = "# modes: check other`n# needs: no-profile all`n"; check = "vm-n-check.sh other"; want = $true },
        @{ name = "np-bare-default"; head = "# modes: other check`n# needs: no-profile check`nmode=`"`${1:-check}`"`n"; check = "vm-n-check.sh"; want = $true },
        @{ name = "np-beside-profile-on-another-mode"; head = "# modes: check other`n# needs: profile other`n# needs: no-profile check`n"; check = "vm-n-check.sh check"; want = $true },
        @{ name = "np-no-mode"; head = "# modes: check`n# needs: no-profile`n"; check = "vm-n-check.sh check"; want = $false; bad = "lists no mode" },
        @{ name = "np-twice"; head = "# modes: check other`n# needs: no-profile check`n# needs: no-profile other`n"; check = "vm-n-check.sh check"; want = $true; bad = "declared twice" },
        @{ name = "np-and-profile-on-one-mode"; head = "# modes: check other`n# needs: profile check`n# needs: no-profile check`n"; check = "vm-n-check.sh check"; want = $true; bad = "both name: check" },
        @{ name = "np-and-profile-all"; head = "# modes: check other`n# needs: profile all`n# needs: no-profile other`n"; check = "vm-n-check.sh other"; want = $true; bad = "both name: other" }
    )
    foreach ($nf in $noProfileFixtures) {
        [IO.File]::WriteAllText((Join-Path $qs "vm-n-check.sh"), $needsHead + $nf.head)
        $got = Get-CheckNeedsNoProfile $nf.check $qs
        if ($got -ne $nf.want) { $problems.Add("needs fixture '$($nf.name)': '$($nf.check)' needs no profile = $got, want $($nf.want)") }
        $bad = @(Get-VmNeedsProblems (Join-Path $qs "vm-n-check.sh"))
        if ($nf.bad) {
            if (-not ($bad | Where-Object { $_ -like "*$($nf.bad)*" })) { $problems.Add("needs fixture '$($nf.name)': the lint would not report '$($nf.bad)', got: $($bad -join ' | ')") }
        } elseif ($bad) { $problems.Add("needs fixture '$($nf.name)': reported a problem on a good line: $($bad -join ' | ')") }
    }
    # `# needs: stick` (RUY-1762): a mode that needs a formatted USB stick the queue hot-plugs. Same grammar as the other
    # needs; it is independent of `profile` (a mode may name both) and the lint refuses a mode `# modes:` does not list.
    $stickFixtures = @(
        @{ name = "st-listed"; head = "# modes: check other`n# needs: stick check`n"; check = "vm-n-check.sh check"; want = $true },
        @{ name = "st-other-mode"; head = "# modes: check other`n# needs: stick check`n"; check = "vm-n-check.sh other"; want = $false },
        @{ name = "st-all"; head = "# modes: check other`n# needs: stick all`n"; check = "vm-n-check.sh other"; want = $true },
        @{ name = "st-bare-default"; head = "# modes: other check`n# needs: stick check`nmode=`"`${1:-check}`"`n"; check = "vm-n-check.sh"; want = $true },
        @{ name = "st-beside-profile"; head = "# modes: check other`n# needs: profile check`n# needs: stick check`n"; check = "vm-n-check.sh check"; want = $true },
        @{ name = "st-profile-alone-is-no-stick"; head = "# modes: check other`n# needs: profile check`n"; check = "vm-n-check.sh check"; want = $false },
        @{ name = "st-unlisted-mode"; head = "# modes: check`n# needs: stick check ghost`n"; check = "vm-n-check.sh ghost"; want = $true; bad = "does not list: ghost" },
        @{ name = "st-no-mode"; head = "# modes: check`n# needs: stick`n"; check = "vm-n-check.sh check"; want = $false; bad = "lists no mode" },
        @{ name = "st-all-and-mode"; head = "# modes: check`n# needs: stick all check`n"; check = "vm-n-check.sh check"; want = $false; bad = "cannot be combined" },
        @{ name = "st-twice"; head = "# modes: check other`n# needs: stick check`n# needs: stick other`n"; check = "vm-n-check.sh check"; want = $true; bad = "declared twice" }
    )
    foreach ($nf in $stickFixtures) {
        [IO.File]::WriteAllText((Join-Path $qs "vm-n-check.sh"), $needsHead + $nf.head)
        $got = Get-CheckNeedsStick $nf.check $qs
        if ($got -ne $nf.want) { $problems.Add("needs fixture '$($nf.name)': '$($nf.check)' needs a stick = $got, want $($nf.want)") }
        $bad = @(Get-VmNeedsProblems (Join-Path $qs "vm-n-check.sh"))
        if ($nf.bad) {
            if (-not ($bad | Where-Object { $_ -like "*$($nf.bad)*" })) { $problems.Add("needs fixture '$($nf.name)': the lint would not report '$($nf.bad)', got: $($bad -join ' | ')") }
        } elseif ($bad) { $problems.Add("needs fixture '$($nf.name)': reported a problem on a good line: $($bad -join ' | ')") }
    }
    # the real ROM check: its stick modes (check runs import and scan) and only those; no profile need was added with it
    foreach ($e in @(@("vm-roms-check.sh check", $true), @("vm-roms-check.sh import", $true), @("vm-roms-check.sh scan", $true), @("vm-roms-check.sh policy", $false), @("vm-roms-check.sh access", $false), @("vm-roms-check.sh clean", $false), @("vm-storage-check.ps1 scan", $false), @("vm-session-check.sh check", $false))) {
        $got = Get-CheckNeedsStick $e[0] $Scripts
        if ($got -ne $e[1]) { $problems.Add("vm-queue needs: '$($e[0])' needs a stick = $got, want $($e[1]) (its '# needs: stick' line)") }
    }
    # what the queue does about the stick before each check (Get-QueueStickAction): attach once, detach before the storage check
    foreach ($ac in @(
        @{ check = "vm-roms-check.sh import"; up = $false; failed = $false; want = "attach" },
        @{ check = "vm-roms-check.sh import"; up = $true; failed = $false; want = "none" },
        @{ check = "vm-roms-check.sh scan"; up = $false; failed = $true; want = "refuse" },
        @{ check = "vm-roms-check.sh policy"; up = $false; failed = $false; want = "none" },
        @{ check = "vm-roms-check.sh policy"; up = $false; failed = $true; want = "none" },
        @{ check = "vm-storage-check.ps1 scan"; up = $true; failed = $false; want = "detach" },
        @{ check = "vm-storage-check.ps1 scan"; up = $false; failed = $false; want = "none" }
    )) {
        $got = Get-QueueStickAction $ac.check $Scripts $ac.up $ac.failed
        if ($got -ne $ac.want) { $problems.Add("stick action: '$($ac.check)' with the stick up=$($ac.up) failed=$($ac.failed) is '$got', want '$($ac.want)'") }
    }
    # the SKIP lines a passing check printed itself (RUY-1762): `SKIP:` / `SKIPPED:` at the start of a line only
    $skipCases = @(
        @{ name = "a SKIP line in a passing run"; text = @("PASS: a", "SKIP: Devices1 lists no mounted removable volume", "ALL CHECKS PASSED"); want = 1 },
        @{ name = "a SKIPPED line, indented"; text = @("  SKIPPED: no rom-reader at /root/rom-reader"); want = 1 },
        @{ name = "two SKIP lines"; text = @("SKIP: a", "PASS: b", "SKIP: c"); want = 2 },
        @{ name = "no SKIP"; text = @("PASS: a", "ALL CHECKS PASSED"); want = 0 },
        @{ name = "an env name is no SKIP line"; text = @("(SKIP_APPS_GROWTH=1: no install)", "SKIP_APPS_GROWTH is set"); want = 0 },
        @{ name = "a SKIP inside a PASS line is text"; text = @("PASS: the step may SKIP: nothing"); want = 0 },
        @{ name = "lower case is text"; text = @("skip: x"); want = 0 },
        @{ name = "no output"; text = @(); want = 0 }
    )
    foreach ($sc in $skipCases) {
        $got = @(Get-InnerSkips $sc.text).Count
        if ($got -ne $sc.want) { $problems.Add("inner skips fixture '$($sc.name)': $got line(s), want $($sc.want)") }
    }
    # the monitor commands: forward slashes in the image path, the legacy drive, removable=on, the detach of the same id
    $att = @(Get-StickAttachCommands "C:\a\b.img" "sid" "sdrv")
    if ($att.Count -ne 2 -or $att[0] -ne "drive_add 0 if=none,id=sdrv,format=raw,file=C:/a/b.img" -or $att[1] -ne "device_add usb-storage,id=sid,drive=sdrv,removable=on") { $problems.Add("stick: Get-StickAttachCommands gave: $($att -join ' | ')") }
    if ((@(Get-StickDetachCommands "sid") -join "|") -ne "device_del sid") { $problems.Add("stick: Get-StickDetachCommands gave: $(@(Get-StickDetachCommands 'sid') -join '|')") }
    # Start-QueueStick against a fake guest and a fake monitor: the order of the steps (format, detach, gone, attach again,
    # mounted), and what each failing step leaves: its own message and the stick detached again (the bounded wait itself is
    # the guest's `mounted` step, tested in test-vm-checks.sh)
    $stickImg = Join-Path $qt "stick.img"
    $runStick = {
        param([hashtable]$GuestCodes, [int]$MonitorErrorOnCall = 0)
        $events = New-Object System.Collections.Generic.List[string]
        $state = @{ monitorCalls = 0 }
        $guest = {
            param($step)
            $events.Add("guest:$step")
            $c = 0
            if ($GuestCodes.ContainsKey($step)) { $c = $GuestCodes[$step] }
            return @{ code = $c; out = @("output of $step") }
        }.GetNewClosure()
        $monitor = {
            param($commands)
            $state.monitorCalls++
            $events.Add("monitor:" + ($commands -join ";"))
            if ($state.monitorCalls -eq $MonitorErrorOnCall) { return @("monitor: Error: no such device") }
            return @()
        }.GetNewClosure()
        $log = New-Object System.Collections.Generic.List[string]
        $res = Start-QueueStick $stickImg $guest $monitor $log 1MB
        $seq = @($events | ForEach-Object {
            if ($_ -like "monitor:*device_add*") { "attach" } elseif ($_ -like "monitor:device_del*") { "detach" } else { $_ -replace "^guest:", "" }
        }) -join " "
        return @{ result = $res; seq = $seq; log = ($log -join "`n") }
    }
    $stickCases = @(
        @{ name = "all steps pass"; codes = @{}; err = 0; seq = "attach format detach gone attach mounted"; msg = $null },
        @{ name = "format fails"; codes = @{ format = 1 }; err = 0; seq = "attach format detach"; msg = "*format failed*" },
        @{ name = "gone fails"; codes = @{ gone = 1 }; err = 0; seq = "attach format detach gone"; msg = "*gone failed*" },
        @{ name = "the stick never mounts"; codes = @{ mounted = 1 }; err = 0; seq = "attach format detach gone attach mounted detach"; msg = "*never listed the stick mounted*" },
        @{ name = "the monitor refuses the blank stick"; codes = @{}; err = 1; seq = "attach"; msg = "*monitor refused the stick*" },
        @{ name = "the monitor refuses the formatted stick"; codes = @{}; err = 3; seq = "attach format detach gone attach"; msg = "*refused the formatted stick*" }
    )
    foreach ($sc in $stickCases) {
        $r = & $runStick $sc.codes $sc.err
        if ($r.seq -ne $sc.seq) { $problems.Add("stick fixture '$($sc.name)': steps '$($r.seq)', want '$($sc.seq)'") }
        if ($null -eq $sc.msg) { if ($r.result) { $problems.Add("stick fixture '$($sc.name)': failed with '$($r.result)'") } }
        elseif (-not $r.result -or $r.result -notlike $sc.msg) { $problems.Add("stick fixture '$($sc.name)': '$($r.result)', want it to match $($sc.msg)") }
    }
    if (-not (Test-Path $stickImg) -or (Get-Item $stickImg).Length -ne 1MB) { $problems.Add("stick: Start-QueueStick did not leave a blank image of the size it was given at $stickImg") }
    # vm-queue.ps1 and vm-storage-check.ps1 use the lib's functions (the one way to hot-plug a stick): read with the parser
    $calls = @{}
    foreach ($f in @("vm-queue.ps1", "vm-storage-check.ps1")) {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Scripts $f), [ref]$null, [ref]$null)
        $calls[$f] = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
        if (@(Get-Content (Join-Path $Scripts $f) | Where-Object { $_ -notmatch '^\s*#' -and $_ -match "drive_add|device_add" })) { $problems.Add("scripts/${f}: spells a monitor attach command; Get-StickAttachCommands (vm-queue-lib.ps1) is the one place") }
    }
    foreach ($fn in @("Get-QueueStickAction", "Start-QueueStick", "Stop-QueueStick", "Get-InnerSkips")) {
        if ($fn -notin $calls["vm-queue.ps1"]) { $problems.Add("scripts/vm-queue.ps1 does not call $fn (the stick or the inner SKIP lines would not reach the queue)") }
    }
    if ("Get-CheckResetsHome" -notin $calls["vm-queue.ps1"]) { $problems.Add("scripts/vm-queue.ps1 does not call Get-CheckResetsHome (the '# resets-home:' headers would reset nothing)") }
    foreach ($fn in @("Send-StickMonitor", "New-StickImage", "Get-StickAttachCommands", "Get-StickDetachCommands")) {
        if ($fn -notin $calls["vm-storage-check.ps1"]) { $problems.Add("scripts/vm-storage-check.ps1 does not call $fn (it hot-plugs its own way)") }
    }
    [IO.File]::WriteAllText((Join-Path $qs "vm-e-check.sh"), "#!/usr/bin/env bash`n# modes: check other`n# needs: no-profile check`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-p-check.sh"), "#!/usr/bin/env bash`n# modes: check other`n# needs: profile check`n")
    $profileOrder = @(
        @{ name = "an empty-store check queued after a profile one comes first"; checks = @("vm-p-check.sh check", "vm-e-check.sh check"); want = "vm-e-check.sh check|vm-p-check.sh check" },
        @{ name = "the other checks keep their order"; checks = @("vm-a-check.sh", "vm-p-check.sh check", "vm-e-check.sh check", "vm-a-check.sh other"); want = "vm-e-check.sh check|vm-a-check.sh|vm-p-check.sh check|vm-a-check.sh other" },
        @{ name = "two empty-store checks keep theirs"; checks = @("vm-p-check.sh check", "vm-e-check.sh check", "vm-a-check.sh", "vm-e-check.sh check"); want = "vm-e-check.sh check|vm-e-check.sh check|vm-p-check.sh check|vm-a-check.sh" },
        @{ name = "a mode that needs a profile stays where it is"; checks = @("vm-e-check.sh other", "vm-p-check.sh check"); want = "vm-e-check.sh other|vm-p-check.sh check" },
        @{ name = "no queue at all"; checks = @(); want = "" }
    )
    foreach ($po in $profileOrder) {
        $got = (@(Get-QueueOrder $po.checks $qs) -join "|")
        if ($got -ne $po.want) { $problems.Add("queue order fixture '$($po.name)': '$got', want '$($po.want)'") }
    }
    # `# signs-out:` and the queue's order warning (RUY-1318): a check that needs a profile queued after a mode that
    # leaves the console locked is named; the other order, a signing-out mode alone and an unlisted mode are not
    [IO.File]::WriteAllText((Join-Path $qs "vm-s-check.sh"), "#!/usr/bin/env bash`n# modes: check out other`n# signs-out: out`nmode=`"`${1:-check}`"`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-p-check.sh"), "#!/usr/bin/env bash`n# modes: check other`n# needs: profile check`n")
    $orderCases = @(
        @{ name = "needing after a signing-out mode"; checks = @("vm-s-check.sh out", "vm-p-check.sh check"); warn = 1 },
        @{ name = "needing before it"; checks = @("vm-p-check.sh check", "vm-s-check.sh out"); warn = 0 },
        @{ name = "a mode that does not sign out"; checks = @("vm-s-check.sh other", "vm-p-check.sh check"); warn = 0 },
        @{ name = "the bare call runs the default mode"; checks = @("vm-s-check.sh", "vm-p-check.sh check"); warn = 0 },
        @{ name = "a mode that needs no profile after it"; checks = @("vm-s-check.sh out", "vm-p-check.sh other"); warn = 0 },
        @{ name = "two needing after it"; checks = @("vm-s-check.sh out", "vm-p-check.sh check", "vm-p-check.sh check"); warn = 2 }
    )
    foreach ($oc in $orderCases) {
        $got = @(Get-QueueOrderWarnings $oc.checks $qs)
        if ($got.Count -ne $oc.warn) { $problems.Add("queue order fixture '$($oc.name)': $($got.Count) warning(s), want $($oc.warn): $($got -join ' | ')") }
    }
    if (-not (@(Get-QueueOrderWarnings @("vm-s-check.sh out", "vm-p-check.sh check") $qs) -like "*vm-s-check.sh out*signs out*")) { $problems.Add("queue order: the warning does not name the signing-out check") }
    [IO.File]::WriteAllText((Join-Path $qs "vm-t-check.sh"), "#!/usr/bin/env bash`n# modes: check`n# signs-out: ghost`n")
    if (-not (@(Get-VmSignsOutProblems (Join-Path $qs "vm-t-check.sh")) -like "*does not list: ghost*")) { $problems.Add("signs-out fixture: the lint would not report an unlisted mode") }
    # the real scripts that sign out say so (the modes the 0.0.110 queue found), the default queue puts none before a needing check
    foreach ($e in @(@("vm-profiles-check.sh guests", $true), @("vm-profiles-check.sh follow", $true), @("vm-profiles-check.sh lifecycle", $false), @("vm-profiles-check.sh create", $false), @("vm-session-check.sh shutdown", $true), @("vm-session-check.sh check", $false), @("vm-input-check.sh shell", $true), @("vm-input-check.sh fallback", $true))) {
        if ((Get-CheckSignsOut $e[0] $Scripts) -ne $e[1]) { $problems.Add("signs-out: '$($e[0])' signs out = $(Get-CheckSignsOut $e[0] $Scripts), want $($e[1]) (its '# signs-out:' line)") }
    }
    # `# resets-home:` (RUY-1835): the queue runs vm-goto.ps1 home after exactly the modes a script names, none for another
    # mode, the bare call's default mode counts, and a mode `# modes:` does not list is a lint finding. Same parser as `# signs-out:`.
    [IO.File]::WriteAllText((Join-Path $qs "vm-r-check.sh"), "#!/usr/bin/env bash`n# modes: check pad other`n# resets-home: check pad`nmode=`"`${1:-check}`"`n")
    [IO.File]::WriteAllText((Join-Path $qs "vm-g-check.sh"), "#!/usr/bin/env bash`n# modes: check`n# resets-home: ghost`n")
    foreach ($e in @(@("vm-r-check.sh check", $true), @("vm-r-check.sh pad", $true), @("vm-r-check.sh other", $false), @("vm-r-check.sh", $true), @("vm-a-check.sh check", $false), @("vm-r-check.ps1", $false), @("vm-s-check.sh out", $false))) {
        if ((Get-CheckResetsHome $e[0] $qs) -ne $e[1]) { $problems.Add("resets-home fixture: '$($e[0])' resets home = $(Get-CheckResetsHome $e[0] $qs), want $($e[1]) (its '# resets-home:' line)") }
    }
    if (-not (@(Get-VmResetsHomeProblems (Join-Path $qs "vm-g-check.sh")) -like "*does not list: ghost*")) { $problems.Add("resets-home fixture: the lint would not report an unlisted mode") }
    if (@(Get-VmResetsHomeProblems (Join-Path $qs "vm-r-check.sh")).Count) { $problems.Add("resets-home fixture: the lint reports a listed mode") }
    # `# resets-home:` and `# signs-out:` are the same header read by one parser: a mode named in one is not named in the other
    if (Get-CheckSignsOut "vm-r-check.sh check" $qs) { $problems.Add("resets-home fixture: '# resets-home:' was read as '# signs-out:'") }
    # the real scripts: the kit's pad modes end the seated pad while the app is in front, which opens a Hub over Home (RUY-1828)
    foreach ($e in @(@("vm-kit-check.sh check", $true), @("vm-kit-check.sh pad", $true), @("vm-kit-check.sh sound", $true), @("vm-kit-check.sh ui", $false), @("vm-kit-check.sh clean", $false), @("vm-session-check.sh check", $false))) {
        if ((Get-CheckResetsHome $e[0] $Scripts) -ne $e[1]) { $problems.Add("resets-home: '$($e[0])' resets home = $(Get-CheckResetsHome $e[0] $Scripts), want $($e[1]) (its '# resets-home:' line)") }
    }
    # the summary's key line and the exit codes (RUY-1318)
    $kl = Keyline @("PASS: a", "PASS: the helper reads the passed descriptor", "vm-play-check helper: PASS")
    if ($kl -ne "vm-play-check helper: PASS") { $problems.Add("Keyline picked '$kl' from a passing helper run, want its verdict line") }
    $kl = Keyline @("PASS: a", "FAIL: b", "ALL CHECKS PASSED")
    if ($kl -ne "1 FAIL line(s); ALL CHECKS PASSED") { $problems.Add("Keyline: '$kl' for a run with a FAIL line and ALL CHECKS PASSED") }
    $kl = Keyline @("PASS: x", "SOME CHECKS FAILED")
    if ($kl -ne "SOME CHECKS FAILED") { $problems.Add("Keyline: '$kl' for SOME CHECKS FAILED") }
    foreach ($e in @(@(0, "PASS"), @(1, "FAIL"), @(2, "SKIPPED"), @(3, "FAIL"), @(255, "FAIL"))) {
        if ((Get-CheckResult $e[0]) -ne $e[1]) { $problems.Add("Get-CheckResult $($e[0]) = $(Get-CheckResult $e[0]), want $($e[1])") }
    }
    # the manual checks are never run by the queue; the default queue lists none of them
    $manual = Get-CheckSkip "vm-session-check.sh steam-pause" $Scripts $Repo
    if (-not $manual -or $manual -notlike "*Steam*") { $problems.Add("vm-queue rules: 'vm-session-check.sh steam-pause' should be SKIPPED (needs Steam), got: $manual") }
    # vm-update-check.sh needs a prepared VM (registry, bootc switch, reboot, no profile): the modes that need it,
    # bare call included (its default mode is check), are SKIPPED; security and parse need nothing (RUY-1373)
    foreach ($u in @("vm-update-check.sh", "vm-update-check.sh check", "vm-update-check.sh download", "vm-update-check.sh settings", "vm-update-check.sh reboot")) {
        $m = Get-CheckSkip $u $Scripts $Repo
        if (-not $m -or $m -notlike "*registry*") { $problems.Add("vm-queue rules: '$u' should be SKIPPED (needs the update prep), got: $m") }
    }
    foreach ($u in @("vm-update-check.sh security", "vm-update-check.sh parse")) {
        $m = Get-CheckSkip $u $Scripts $Repo
        if ($m) { $problems.Add("vm-queue rules: '$u' needs no prep and should run, got: $m") }
    }
    # the real scripts, the answers the hard-coded list of vm-queue.ps1 gave (the default queue and the
    # modes around it); a bare vm-platform-check.sh and vm-runner-check.sh run `check`, which needs it
    foreach ($e in @(
        @("vm-x11-check.sh", $true), @("vm-x11-check.sh check", $true), @("vm-x11-check.sh clean", $true),
        @("vm-runner-check.sh check", $true), @("vm-runner-check.sh sample", $true), @("vm-runner-check.sh newest", $false), @("vm-runner-check.sh steam", $false),
        @("vm-library-check.sh steam", $true), @("vm-library-check.sh firstparty", $false), @("vm-library-check.sh installations", $true), @("vm-library-check.sh home", $true), @("vm-library-check.sh views", $true), @("vm-library-check.sh runners", $true), @("vm-library-check.sh playwith", $true), @("vm-library-check.sh check", $false), @("vm-library-check.sh play", $false), @("vm-library-check.sh seed", $false),
        @("vm-platform-check.sh check", $true), @("vm-platform-check.sh identity", $true), @("vm-platform-check.sh deputy", $true), @("vm-platform-check.sh clean", $false), @("vm-platform-check.sh", $true),
        @("vm-session-check.sh check", $false), @("vm-notifications-check.sh check", $false), @("vm-sounds-check.sh", $false), @("vm-storage-check.ps1 scan", $false), @("vm-reboot-check.ps1 -SavedOutput", $false)
    )) {
        $got = Get-CheckNeedsProfile $e[0] $Scripts
        if ($got -ne $e[1]) { $problems.Add("vm-queue needs: '$($e[0])' needs a profile = $got, want $($e[1]) (its '# needs:' line)") }
    }
    # vm-usage-check.sh check creates and deletes its own profiles: it needs an empty store, the queue orders it first (RUY-1667)
    foreach ($e in @(@("vm-usage-check.sh check", $true), @("vm-usage-check.sh", $true), @("vm-usage-check.sh security", $false), @("vm-usage-check.sh clean", $false), @("vm-session-check.sh check", $false))) {
        $got = Get-CheckNeedsNoProfile $e[0] $Scripts
        if ($got -ne $e[1]) { $problems.Add("vm-queue needs: '$($e[0])' needs an empty profile store = $got, want $($e[1]) (its '# needs: no-profile' line)") }
    }
    # The real default queue of vm-queue.ps1 (read with the parser, not a pattern): exactly these checks
    # sign a profile in, the ones the old hard-coded list matched plus the bare vm-platform-check.sh
    $qa = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Scripts "vm-queue.ps1"), [ref]$null, [ref]$null)
    $checksParam = $qa.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq "Checks" }
    $defaultChecks = @(& ([scriptblock]::Create($checksParam.DefaultValue.Extent.Text)))
    $needing = @($defaultChecks | Where-Object { Get-CheckNeedsProfile $_ $Scripts })
    $wantNeeding = @("vm-session-check.sh services-lost", "vm-x11-check.sh", "vm-library-check.sh steam", "vm-platform-check.sh")
    $orderWarn = @(Get-QueueOrderWarnings $defaultChecks $Scripts)
    if ($orderWarn) { $problems.Add("vm-queue.ps1's default queue puts a check that needs a profile after one that signs out: $($orderWarn -join ' | ')") }
    foreach ($d in $defaultChecks) { if ($script:VmManualChecks.ContainsKey($d)) { $problems.Add("vm-queue.ps1's default queue lists '$d', which needs a person or a machine the queue lacks") } }
    # `display` leaves its app open on purpose; the checks after it need a console on which nothing runs (RUY-2281).
    $displayProblem = Get-QueueDisplayProblem $defaultChecks
    if ($displayProblem) { $problems.Add("vm-queue.ps1's default queue: $displayProblem") }
    # A list given with -Checks: refused, with what to add (RUY-2308).
    $dq = "vm-session-check.sh display"
    foreach ($e in @(
        @(@("vm-a.sh", $dq, "$dq-clean", "vm-b.sh"), ""), @(@("vm-a.sh", "vm-session-check.sh check"), ""),
        @(@($dq, "vm-b.sh check", "$dq-clean"), "*display-clean' right after it: 'vm-b.sh check' would run*Add it there*-KeepDisplay*"),
        @(@("vm-a.sh", $dq), "*its app would stay*"), @(@("vm-session-check.sh  display ", "vm-b.sh"), "*'vm-b.sh' would run*"),
        @(@($dq, "$dq-clean", $dq, "vm-c.sh"), "*'vm-c.sh' would run*")
    )) {
        $got = "$(Get-QueueDisplayProblem $e[0])"
        if (($e[1] -eq "" -and $got) -or ($e[1] -and $got -notlike $e[1])) { $problems.Add("queue display: '$($e[0] -join ', ')' gives '$got', want '$($e[1])'") }
    }
    # The refusal stands before the first thing the queue touches (read, not run: a queue that did not refuse would boot a VM).
    if ([IO.File]::ReadAllText((Join-Path $Scripts "vm-queue.ps1")) -notmatch '(?s)^(?:(?!Get-Process qemu|Remove-Item|smoke-test\.ps1"\)).)*\n\$Checks = @\(Get-QueueOrder [^\n]*\n\$displayProblem = Get-QueueDisplayProblem \$Checks\r?\nif \(\$displayProblem -and -not \$KeepDisplay\) \{ Write-Host "REFUSED [^\n]*; exit 1 \}') {
        $problems.Add("vm-queue.ps1 does not refuse a -Checks list with an uncleaned 'display' before it does anything else")
    }
    if ($defaultChecks.Count -lt 10 -or ($needing -join "|") -ne ($wantNeeding -join "|")) { $problems.Add("vm-queue.ps1 default checks ($($defaultChecks.Count)): those that sign a profile in are '$($needing -join ' | ')', want '$($wantNeeding -join ' | ')'") }
    # The dispatch reader on one fixture per shape (RUY-890): the canonical forms are read, every other
    # top-level mention of $1 (or of a name assigned from it) fails, never counts as single-mode.
    # Lines are single-quoted PowerShell strings, so the shell text needs no escaping.
    $shapes = @(
        # PASS: the canonical forms, and function bodies
        @{ name = "canonical-assigned"; modes = "check extra"; unreadable = 0; lines = @('mode="${1:-check}"', 'case "$mode" in', '    check) ;;', '    extra) ;;', 'esac') },
        @{ name = "canonical-assigned-no-colon"; modes = "check extra"; unreadable = 0; lines = @('mode="${1-check}"', 'case "$mode" in', '    check) ;;', '    extra) ;;', 'esac') },
        @{ name = "default-after-function-body"; modes = "check"; default = "check"; unreadable = 0; lines = @('who() { local u="${1:-root}"; }', 'g() {', '    local v="${1:-other}"', '}', 'mode="${1:-check}"', 'case "$mode" in', '    check) ;;', 'esac') },
        @{ name = "default-after-heredoc"; modes = "check"; default = "check"; unreadable = 0; lines = @('cat <<EOF', 'x="${1:-root}"', 'EOF', 'case "${1:-check}" in', '    check) ;;', 'esac') },
        @{ name = "default-of-none"; modes = ""; default = $null; unreadable = 0; lines = @('# modes: none', 'echo hi') },
        @{ name = "canonical-case"; modes = "check other"; unreadable = 0; lines = @('case "${1:-check}" in', '    check) ;;', '    other) ;;', 'esac') },
        @{ name = "canonical-test"; modes = "check extra"; unreadable = 0; lines = @('if [ "${1:-check}" = extra ]; then :; fi') },
        @{ name = "canonical-assigned-test"; modes = "check extra"; unreadable = 0; lines = @('mode="${1:-check}"', 'if [ "$mode" == extra ]; then :; fi', 'run_it "$mode"', 'echo "the mode is $mode"') },
        @{ name = "function-bodies"; modes = ""; unreadable = 0; lines = @('f() { echo "$1" "$@"; }', 'g() {', '    local x="$1"', '    case "$x" in a) ;; esac', '    set -- "$@" more', '}', 'h() { for a in "$@"; do :; done', '}') },
        @{ name = "heredoc-and-python"; modes = ""; unreadable = 0; lines = @('f() {', '    python3 -c ''', 'print("$1")', ''' "$1"', '}', 'cat <<EOF', '[ "$1" = x ]', 'EOF') },
        @{ name = "none-with-function"; modes = ""; unreadable = 0; lines = @('# modes: none', 'f() { echo "$1"; }', 'f a') },
        # FAIL: the reviewer's shapes (round 1 a-f, round 2 g-l) and the rest
        @{ name = "unquoted-case"; unreadable = 1; lines = @('case ${1:-check} in', '    check) ;;', 'esac') },
        @{ name = "case-on-positional"; unreadable = 1; lines = @('case "$1$2" in', '    extra) ;;', 'esac') },
        @{ name = "assigned-unquoted-case"; unreadable = 1; lines = @('mode="${1:-check}"', 'case $mode in', '    extra) ;;', 'esac') },
        @{ name = "assigned-braced-case"; unreadable = 1; lines = @('mode="${1:-check}"', 'case "${mode}" in', '    extra) ;;', 'esac') },
        @{ name = "assigned-not-equal"; unreadable = 1; lines = @('mode="${1:-check}"', 'if [ "$mode" != extra ]; then :; fi') },
        @{ name = "assigned-via-unquoted-no-colon"; unreadable = 1; lines = @('mode=${1-check}', 'case "$mode" in', '    extra) ;;', 'esac') },
        @{ name = "toplevel-not-equal"; unreadable = 1; lines = @('[ "$1" != extra ] && exit 2') },
        @{ name = "toplevel-double-bracket"; unreadable = 1; lines = @('[[ $1 == extra ]] && exit 2') },
        @{ name = "toplevel-plain-positional"; unreadable = 1; lines = @('if [ "$1" = extra ]; then :; fi') },
        @{ name = "toplevel-echo"; unreadable = 1; lines = @('echo "mode: ${1:-check}"') },
        @{ name = "toplevel-multiline-string-tail"; unreadable = 1; lines = @('python3 -c ''import sys', 'print(1)'' "$1"') },
        @{ name = "multiline-single-quote-then-case"; unreadable = 2; lines = @('python3 -c ''import sys', 'print(1)'' "$1"', 'case "$1" in', '  extra) ;;', 'esac') },
        @{ name = "indented-block"; unreadable = 1; lines = @('if true; then', '    case "$1" in', '      check) ;;', '      extra) ;;', '    esac', 'fi') },
        @{ name = "main-function-and-all-args"; unreadable = 1; lines = @('main() {', '    case "$1" in', '      check) ;;', '    esac', '}', 'main "$@"') },
        @{ name = "case-on-all-args"; unreadable = 1; lines = @('case "$*" in', '  check) ;;', '  extra) ;;', 'esac') },
        @{ name = "set-rebinds"; unreadable = 2; lines = @('set -- "${1:-check}"', 'case "$1" in', '  check) ;;', 'esac') },
        @{ name = "set-with-positionals"; unreadable = 1; lines = @('set -- $other', 'echo done') },
        @{ name = "function-uses-selector"; unreadable = 1; lines = @('mode="${1:-check}"', 'run() { case "$mode" in', '  extra) echo ;;', '  esac; }', 'run') },
        @{ name = "for-all-args"; unreadable = 1; lines = @('for m in "$@"; do', '  case "$m" in', '    extra) ;;', '  esac', 'done') },
        @{ name = "none-uses-positional"; unreadable = 1; lines = @('# modes: none', 'echo "$1"') },
        @{ name = "none-with-canonical-dispatch"; unreadable = 1; lines = @('# modes: none', 'mode="${1:-check}"', 'case "$mode" in', '  check) ;;', 'esac') },
        @{ name = "selector-into-own-function"; unreadable = 1; lines = @('mode="${1:-check}"', 'run() { case "$1" in check) ;; extra) ;; esac; }', 'run "$mode"') },
        @{ name = "selector-into-eval"; unreadable = 1; lines = @('mode="${1:-check}"', 'do_check() { :; }', 'do_extra() { :; }', 'eval "do_$mode"') }
    )
    foreach ($s in $shapes) {
        $sp = Join-Path $qs "shape-$($s.name).sh"
        [IO.File]::WriteAllText($sp, "#!/usr/bin/env bash`n" + ($s.lines -join "`n") + "`n")
        $d = Get-VmDispatchedModes $sp
        if ($s.unreadable -eq 0 -and ($d.modes -join " ") -ne $s.modes) { $problems.Add("mode dispatch fixture '$($s.name)': read modes '$($d.modes -join ' ')', want '$($s.modes)'") }
        if ($s.ContainsKey("default") -and $d.default -ne $s.default) { $problems.Add("mode dispatch fixture '$($s.name)': default mode '$($d.default)', want '$($s.default)'") }
        if ($d.unreadable.Count -ne $s.unreadable) { $problems.Add("mode dispatch fixture '$($s.name)': $($d.unreadable.Count) unreadable lines, want $($s.unreadable)") }
    }
    # The header against the case, both directions (RUY-1287): a clean pair has no problem, a header naming a mode
    # the case does not handle and a case handling a mode the header does not name each fail, a missing line fails.
    $agree = @(
        @{ name = "agree"; want = ""; header = "# modes: check extra"; labels = @("check", "extra") },
        @{ name = "header-only"; want = "lists in '# modes:' but does not dispatch: ghost"; header = "# modes: check extra ghost"; labels = @("check", "extra") },
        @{ name = "case-only"; want = "dispatches but does not list in '# modes:': extra"; header = "# modes: check"; labels = @("check", "extra") },
        @{ name = "no-header"; want = "no '# modes:"; header = "# a comment"; labels = @("check") }
    )
    foreach ($a in $agree) {
        $ap = Join-Path $qs "agree-$($a.name).sh"
        [IO.File]::WriteAllText($ap, "#!/usr/bin/env bash`n$($a.header)`nmode=`"`${1:-check}`"`ncase `"`$mode`" in`n" + (($a.labels | ForEach-Object { "    $_) ;;`n" }) -join "") + "esac`n")
        $got = (@(Get-VmModesProblems $ap) -join " | ")
        if ($a.want -eq "" -and $got) { $problems.Add("modes fixture '$($a.name)': a header that agrees with its case has a problem: $got") }
        if ($a.want -ne "" -and $got -notlike "*$($a.want)*") { $problems.Add("modes fixture '$($a.name)': want a problem containing '$($a.want)', got: '$got'") }
    }
    $rules = @(
        @{ check = "vm-a-check.sh"; skip = $false },
        @{ check = "vm-a-check.sh other"; skip = $false },
        @{ check = "vm-a-check.sh nope"; skip = $true; why = "mode 'nope' not in vm-a-check.sh" },
        @{ check = "vm-b-check.sh check"; skip = $true; why = "no '# modes:' line" },
        @{ check = "vm-missing-check.sh"; skip = $true; why = "does not exist" },
        @{ check = "vm-play-check.sh parse"; skip = $false },
        @{ check = "vm-library-check.sh check"; skip = $false }
    )
    foreach ($c in @("vm-play-check.sh", "vm-play-check.sh check", "vm-play-check.sh helper", "vm-play-check.sh verify", "vm-play-check.sh perms", "vm-play-check.sh remove", "vm-play-check.sh launch", "vm-play-check.sh running", "vm-play-check.sh rollback", "vm-play-check.sh launch-windows", "vm-play-check.sh bundled", "vm-play-check.sh exit-codes", "vm-play-check.sh exit-codes-windows", "vm-play-check.sh registry-cut", "vm-play-check.sh rom-build", "vm-play-check.sh rom-door", "vm-play-check.sh rom-tile", "vm-play-check.sh lifecycle", "vm-library-check.sh play", "vm-library-check.sh romlink")) {
        $rules += @{ check = $c; skip = $true; why = "scripts/play-vm-files.sh" }
    }
    foreach ($r in $rules) {
        $got = Get-CheckSkip $r.check $qs $qt
        if ($r.skip -and (-not $got -or $got -notlike "*$($r.why)*")) { $problems.Add("vm-queue rules: '$($r.check)' should be SKIPPED ($($r.why)), got: $got") }
        if (-not $r.skip -and $got) { $problems.Add("vm-queue rules: '$($r.check)' should run, got: $got") }
    }
    # the SKIPPED text names the build command of the checkout the queue runs in, not the main checkout's (RUY-1667)
    $skipText = Get-CheckSkip "vm-play-check.sh check" $qs $qt
    if ($skipText -notlike "*bash $(ConvertTo-WslPath $qt)/scripts/play-vm-files.sh") { $problems.Add("vm-queue rules: the .play SKIPPED text does not name this checkout's command: $skipText") }
    # one of the two files is not enough; both are
    $pd = Join-Path $qt "output\play-vm"
    New-Item -ItemType Directory -Force $pd | Out-Null
    [IO.File]::WriteAllText((Join-Path $pd "ruya-pack"), "x")
    if (-not (Get-CheckSkip "vm-play-check.sh verify" $qs $qt)) { $problems.Add("vm-queue rules: ruya-pack alone must not be enough for the .play checks") }
    [IO.File]::WriteAllText((Join-Path $pd "hello-play-native.play.zip"), "x")
    foreach ($c in @("vm-play-check.sh", "vm-play-check.sh helper", "vm-play-check.sh launch", "vm-library-check.sh play")) {
        $got = Get-CheckSkip $c $qs $qt
        if ($got) { $problems.Add("vm-queue rules: '$c' should run with both files, got: $got") }
    }
    if ((Get-PlayVmFiles $qt).files.Count -ne 2) { $problems.Add("vm-queue rules: Get-PlayVmFiles does not list both files") }
    # launch-windows (RUY-902), bundled (RUY-1248), exit-codes-windows (RUY-2022) and registry-cut (RUY-2375) also need the Windows sample, and only they: the other checks run without it
    foreach ($m in @("launch-windows", "bundled", "exit-codes-windows", "registry-cut")) {
        $got = Get-CheckSkip "vm-play-check.sh $m" $qs $qt
        if (-not $got -or $got -notlike "*hello-play-wine.play.zip*") { $problems.Add("vm-queue rules: 'vm-play-check.sh $m' should be SKIPPED without the Windows sample, got: $got") }
    }
    [IO.File]::WriteAllText((Join-Path $pd "hello-play-wine.play.zip"), "x")
    foreach ($m in @("launch-windows", "bundled", "exit-codes-windows", "registry-cut")) {
        $got = Get-CheckSkip "vm-play-check.sh $m" $qs $qt
        if ($got) { $problems.Add("vm-queue rules: 'vm-play-check.sh $m' should run with the Windows sample, got: $got") }
    }
    if ((Get-PlayVmFiles $qt).files.Count -ne 3) { $problems.Add("vm-queue rules: Get-PlayVmFiles does not list the Windows sample") }
    # The C samples' binaries (RUY-1531): none, either one, both. The checks that use them are never skipped by the queue
    # (they say SKIPPED themselves, exit 2), and the queue copies exactly the ones that exist.
    if ((Get-SampleVmFiles $qt).files.Count -ne 0) { $problems.Add("vm-queue rules: Get-SampleVmFiles lists a file when output\sample-vm does not exist") }
    foreach ($c in @("vm-a-check.sh", "vm-platform-check.sh rom-reader", "vm-platform-check.sh chip8")) {
        if ((Get-CheckSkip $c $qs $qt) -like "*sample-vm*") { $problems.Add("vm-queue rules: '$c' is skipped by the queue for want of a sample binary; the check says SKIPPED itself") }
    }
    $sd = Join-Path $qt "output\sample-vm"
    New-Item -ItemType Directory -Force $sd | Out-Null
    [IO.File]::WriteAllText((Join-Path $sd "chip8"), "x")
    $got = @((Get-SampleVmFiles $qt).files | ForEach-Object { Split-Path $_ -Leaf })
    if ($got.Count -ne 1 -or $got[0] -ne "chip8") { $problems.Add("vm-queue rules: Get-SampleVmFiles with chip8 alone lists: $($got -join ' ')") }
    [IO.File]::WriteAllText((Join-Path $sd "rom-reader"), "x")
    $got = @((Get-SampleVmFiles $qt).files | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
    if ($got.Count -ne 2 -or $got[0] -ne "chip8" -or $got[1] -ne "rom-reader") { $problems.Add("vm-queue rules: Get-SampleVmFiles with both lists: $($got -join ' ')") }
    # Built files older than their sources (RUY-2168): every file the queue copies, whatever is queued. Names are joined
    # with "/": [IO.File] takes a backslash as part of the name on CI's Linux runner.
    New-Item -ItemType Directory -Force (Join-Path $qt "samples\src") | Out-Null
    $source = Join-Path $qt "samples\src\a.c"
    $write = { [IO.File]::WriteAllText($source, "old"); $h = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLower()
        foreach ($b in "$pd/ruya-pack", "$pd/hello-play-native.play.zip", "$pd/hello-play-wine.play.zip", "$sd/rom-reader", "$sd/chip8") { [IO.File]::WriteAllText("$b.sources", "$h  samples/src/a.c`n") } }
    $expect = { param($Name, [string[]]$Want)
        $got = @(Get-StaleVmFiles $qt)
        $ok = $got.Count -eq $Want.Count; for ($i = 0; $ok -and $i -lt $got.Count; $i++) { $ok = $got[$i] -match $Want[$i] }
        if (-not $ok) { $problems.Add("vm-queue rules: stale files, ${Name}: got $($got -join ' | ') (want $($Want.Count): $($Want -join ' | '))") } }
    & $write
    & $expect "fresh" @()
    [IO.File]::WriteAllText($source, "new")
    & $expect "a changed source" @("native\.play\.zip is older than its sources: samples/src/a\.c has changed; build it again: wsl .*/play-vm-files\.sh$", "ruya-pack is", "wine\.play\.zip is", "rom-reader is .*/sample-vm-files\.sh$", "chip8 is")
    Remove-Item -LiteralPath $source
    & $expect "a source that is gone" @("native\.play\.zip was built from samples/src/a\.c, which is not there", "ruya-pack", "wine", "rom-reader", "chip8")
    & $write; Remove-Item -LiteralPath "$sd/chip8.sources"; [IO.File]::WriteAllText("$sd/rom-reader.sources", "")
    & $expect "an empty list, no list" @("rom-reader has an empty \.sources list", "chip8 has no \.sources list")
    & $write; [IO.File]::WriteAllText("$sd/chip8.sources", "abc samples/src/a.c`n")
    & $expect "a broken list" @("chip8\.sources has a line that is no hash")
    # The queue itself, in the stand-in checkout with only chip8 stale: refused before the boot. The boot is a stand-in, and
    # so are the two commands with which a queue that went on would find and end the VMs of this PC.
    & $write; [IO.File]::WriteAllText("$sd/chip8.sources", "$("0" * 64)  samples/src/a.c`n")
    foreach ($s in "vm-queue.ps1", "vm-queue-lib.ps1", "lib-bash.ps1", "vm-lib.ps1") { Copy-Item -LiteralPath (Join-Path $Scripts $s) -Destination $qs }
    [IO.File]::WriteAllText((Join-Path $qs "smoke-test.ps1"), "Set-Content -LiteralPath '$(Join-Path $qt "booted")' -Value x; exit 1`n")
    Push-Location $qt
    try {
        $said = & { function Get-Process { }; function Stop-Process { }; & (Join-Path $qs "vm-queue.ps1") -Checks "vm-play-check.sh rom-tile" -Key "none" } *>&1 | Out-String -Width 4096
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    if ($code -ne 1 -or $said -notmatch 'REFUSED output.sample-vm.chip8 is older than its sources' -or $said -match 'REFUSED .*(ruya-pack|play\.zip|rom-reader) ' -or (Test-Path (Join-Path $qt "booted"))) {
        $problems.Add("vm-queue rules: a queue of rom-tile with a stale chip8 was not refused before the boot: exit $code, booted $(Test-Path (Join-Path $qt "booted")), said: $said")
    }
    # chip8's test ROM text (RUY-1534) is copied when the repository has it, as data (no chmod), never as a built file.
    if (@((Get-SampleVmFiles $qt).data).Count -ne 0) { $problems.Add("vm-queue rules: Get-SampleVmFiles lists the ROM text when samples\chip8\rom\test.ch8.hex does not exist") }
    $rd = Join-Path $qt "samples\chip8\rom"
    New-Item -ItemType Directory -Force $rd | Out-Null
    [IO.File]::WriteAllText((Join-Path $rd "test.ch8.hex"), "12 0A")
    $got = @((Get-SampleVmFiles $qt).data | ForEach-Object { Split-Path $_ -Leaf })
    if ($got.Count -ne 1 -or $got[0] -ne "test.ch8.hex") { $problems.Add("vm-queue rules: Get-SampleVmFiles data with the ROM text lists: $($got -join ' ')") }
    # The ROM-door sample's package is zipped as data (RUY-1973): play.json and art/ with "/" names, no payload.
    $pd = Join-Path $qt "samples\hello-recomp\package"
    New-Item -ItemType Directory -Force (Join-Path $pd "art") | Out-Null
    New-Item -ItemType Directory -Force (Join-Path $pd "payload") | Out-Null
    [IO.File]::WriteAllText((Join-Path $pd "play.json"), "{}")
    [IO.File]::WriteAllText((Join-Path $pd "art\icon.png"), "x")
    [IO.File]::WriteAllText((Join-Path $pd "payload\chip8"), "x")
    $got = @((Get-SampleVmFiles $qt).data | ForEach-Object { Split-Path $_ -Leaf } | Sort-Object)
    if ($got.Count -ne 2 -or $got[0] -ne "hello-recomp-package.zip" -or $got[1] -ne "test.ch8.hex") { $problems.Add("vm-queue rules: Get-SampleVmFiles data with the sample package lists: $($got -join ' ')") }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zr = [IO.Compression.ZipFile]::OpenRead((Join-Path $qt "output\sample-vm\hello-recomp-package.zip"))
    $names = @($zr.Entries | ForEach-Object { $_.FullName } | Sort-Object); $zr.Dispose()
    if (($names -join ",") -ne "art/icon.png,play.json") { $problems.Add("vm-queue rules: the sample package zip holds: $($names -join ',') (want art/icon.png and play.json, no payload, '/' names)") }
    Remove-Item -Recurse -Force (Join-Path $qt "samples\hello-recomp") -ErrorAction SilentlyContinue
    if (@((Get-SampleVmFiles $qt).files | Where-Object { (Split-Path $_ -Leaf) -eq "test.ch8.hex" }).Count -ne 0) { $problems.Add("vm-queue rules: the ROM text is listed as a built file (it would be chmod +x'ed)") }
} finally { Remove-Item -Recurse -Force $qt -ErrorAction SilentlyContinue }

# 1e. One WSL command builds the .play files (RUY-890): dev-setup.md quotes the very string the queue's
# SKIP text prints.
$devSetup = [IO.File]::ReadAllText((Join-Path $Repo "docs\dev-setup.md"))
# The commands name the checkout the queue runs from (RUY-1667); the doc quotes the main checkout's.
$mainPlayCommand = Get-PlayCommand "D:\dev\RuyaOS"
$mainSampleCommand = Get-SampleCommand "D:\dev\RuyaOS"
if (-not $devSetup.Contains($mainPlayCommand)) { $problems.Add("docs/dev-setup.md does not quote the queue's play-vm-files command: $mainPlayCommand") }
if (@([regex]::Matches($devSetup, 'wsl -d FedoraLinux-44[^\r\n`]*play-vm-files\.sh') | ForEach-Object { $_.Value } | Sort-Object -Unique).Count -gt 1) { $problems.Add("docs/dev-setup.md gives more than one WSL command for play-vm-files.sh") }
# Likewise the one command that builds the C samples' binaries (RUY-1531).
if (-not $devSetup.Contains($mainSampleCommand)) { $problems.Add("docs/dev-setup.md does not quote the queue's sample-vm-files command: $mainSampleCommand") }
# ... and from a worktree the command names the worktree, not the main checkout, or the binaries land where the queue does not look (RUY-1667).
$wtRepo = "D:\dev\RuyaOS-worktrees\RUY-1667"
$wtSample = Get-SampleCommand $wtRepo
if ($wtSample -ne "wsl -d FedoraLinux-44 -u root bash /mnt/d/dev/RuyaOS-worktrees/RUY-1667/scripts/sample-vm-files.sh") { $problems.Add("vm-queue rules: Get-SampleCommand of a worktree: $wtSample") }
$wtPlay = Get-PlayCommand $wtRepo
if ($wtPlay -ne "wsl -d FedoraLinux-44 -u root bash /mnt/d/dev/RuyaOS-worktrees/RUY-1667/scripts/play-vm-files.sh") { $problems.Add("vm-queue rules: Get-PlayCommand of a worktree: $wtPlay") }
if ((Get-SampleCommand "d:/dev/RuyaOS/") -ne $mainSampleCommand) { $problems.Add("vm-queue rules: Get-SampleCommand of 'd:/dev/RuyaOS/' differs from the main checkout's") }
# ... and the one-time step of the Linux bash the fixtures run in (RUY-1968): every "missing" FAIL line of Invoke-LinuxBash
# prints it, the doc quotes the main checkout's, and a worktree's names the worktree.
$mainLinuxSetup = Get-LinuxBashSetupCommand "D:\dev\RuyaOS"
if (-not $devSetup.Contains($mainLinuxSetup)) { $problems.Add("docs/dev-setup.md does not quote the Linux bash setup command: $mainLinuxSetup") }
if (@([regex]::Matches($devSetup, 'wsl -d FedoraLinux-44[^\r\n`]*linux-bash\.sh setup[^\r\n`]*') | ForEach-Object { $_.Value } | Sort-Object -Unique).Count -gt 1) { $problems.Add("docs/dev-setup.md gives more than one command for linux-bash.sh setup") }
$wtLinuxSetup = Get-LinuxBashSetupCommand $wtRepo
if ($wtLinuxSetup -ne "wsl -d FedoraLinux-44 -u root bash /mnt/d/dev/RuyaOS-worktrees/RUY-1667/scripts/linux-bash.sh setup vmtest") { $problems.Add("lib-bash rules: Get-LinuxBashSetupCommand of a worktree: $wtLinuxSetup") }
# 2. the host tests on canned data
# Reset for both branches: the verdict below reads it, also with -Quick (RUY-2337).
$global:LinuxNoAnswer = $null
if ($Quick) {
    Write-Host "    SKIPPED (-Quick): test-vm-checks.sh" -ForegroundColor Yellow
} else {
    # RUY-1968: in the Fedora WSL distribution on Windows (Invoke-LinuxBash, lib-bash.ps1), plain bash on Linux.
    $out = @(Invoke-LinuxBash (Join-Path $Scripts "test-vm-checks.sh"))
    $code = $LASTEXITCODE
    $out | ForEach-Object { Write-Host "    $_" }
    if ($code -eq -1) { $problems.Add("scripts/test-vm-checks.sh could not run in Linux (see the FAIL or NOT RUN line above)") }
    elseif ($code -ne 0) { $problems.Add("scripts/test-vm-checks.sh failed (see above)") }
}

# 3. vm-iso-check.ps1 refuses the development disks (it erases its -Disk). The throw happens before
# anything else, so no QEMU is started; the control runs use a QemuDir that does not exist, so a disk
# that is NOT refused stops at "missing:" before it creates or deletes anything.
if ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows) {
    $ps = (Get-Process -Id $PID).Path
    $iso = Join-Path $Scripts "vm-iso-check.ps1"
    $none = Join-Path ([IO.Path]::GetTempPath()) "ruya-no-qemu-here"
    $cases = @(
        @{ disk = "output\qcow2\disk.qcow2"; refused = $true },
        @{ disk = "output\qcow2\work.qcow2"; refused = $true },
        @{ disk = "OUTPUT\QCOW2\Disk.qcow2"; refused = $true },
        @{ disk = "output\x\..\qcow2\work.qcow2"; refused = $true },
        @{ disk = (Join-Path $Repo "output\qcow2\disk.qcow2"); refused = $true },
        @{ disk = "output\iso-test.qcow2"; refused = $false },
        @{ disk = "output\qcow2\drill.qcow2"; refused = $false }
    )
    foreach ($c in $cases) {
        $r = Run-Native $ps @("-NoProfile", "-File", $iso, "-Disk", $c.disk, "-QemuDir", $none)
        $r.out = $r.out -replace '\s+', ' '   # PowerShell wraps a long error message at the console width
        $refused = ($r.out -match "refusing -Disk") -and ($r.out -match "development disk")
        if ($c.refused -and -not ($refused -and $r.code -ne 0)) { $problems.Add("vm-iso-check.ps1 -Disk $($c.disk) was not refused (exit $($r.code)): $($r.out)") }
        if (-not $c.refused -and ($r.out -match "refusing" -or $r.out -notmatch "missing:")) { $problems.Add("vm-iso-check.ps1 -Disk $($c.disk) should reach the tool check, got: $($r.out)") }
    }
}

# The one finding is a WSL that did not answer: no verdict on the fixtures (RUY-2337).
if ($global:LinuxNoAnswer -and $problems.Count -eq 1) {
    Write-Host "    VM check lint: NOT RUN, WSL did not answer ($global:LinuxNoAnswer): test-vm-checks.sh has no verdict" -ForegroundColor Yellow
    exit 3
}
if ($problems.Count -gt 0) {
    foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
    Write-Host "    VM check lint: $($problems.Count) finding(s)" -ForegroundColor Red
    exit 1
}
if ($Quick) { Write-Host "    VM check lint: ok, QUICK ($($bashScripts.Count) shell scripts, ISO check refusals; test-vm-checks.sh SKIPPED)" }
else { Write-Host "    VM check lint: ok ($($bashScripts.Count) shell scripts, VM check host tests, ISO check refusals)" }
exit 0
