# Revert check (lead, 2026-11-07, retrospective): proves that a new test fails without the change it covers,
# without the mistakes seen in T-247 round 1 (a mutated source that was never rebuilt, so "still green" meant
# nothing) and T-198/T-202 (a mutation that was not restored):
#   1. replaces the text -Old (must occur exactly once) with -New in -File,
#   2. runs `dev.ps1 shell` (it rebuilds the changed file, then lints and runs the Qt Quick tests),
#   3. prints the tests that failed, and ALWAYS restores the file (and touches it so the next build recompiles),
#   4. runs `dev.ps1 build` again so the build directory matches the restored source.
# A run that is killed (an outer `timeout`) cannot restore: step 1 first writes output\revert-check-pending.json
# (the file, its original bytes, the mutated content's hash and this process) and the next run applies it before anything else
# (RUY-752). Until then dev.ps1 and the pre-commit hook refuse (RUY-2049); `-Restore` puts the file back and does no more.
# A file that is no longer the mutated one is left alone, and the record stays until the file is right (exit 2):
#   .\scripts\revert-check.ps1 -Restore
# One run at a time per checkout: while the process of the record is alive, a second run is refused (exit 2).
# Exit code 0 = the mutation was caught (at least one test failed, or the child exited non-zero or died on a terminating
# error: "child aborted"), 1 = the child finished and nothing failed (the test cannot fail),
# 2 = no verdict: the mutation could not be applied (an empty -Old or -New, or a -Test name that is not a test file), or
# the mutated source did not compile, so no test judged it. Run it from the checkout (worktree) that holds the change.
#
#   .\scripts\revert-check.ps1 -File shell\src\usage\Usage.cpp -Old 'if (profile != activeProfile())' -New 'if (false)'
# -Test tst_usage[,tst_x]: step 2 runs only those test files (`dev.ps1 qml`) instead of `dev.ps1 shell`,
# much faster; name the file that holds the new test, since nothing else runs. A -File under apps\<app>\ runs
# `dev.ps1 qml -App <app>`, so -Test names that app's test files (RUY-1649).
# -Mode docs: step 2 is `dev.ps1 docs` (text and dev-docs lints, api-changelog, script self-checks incl. the translation and bus-policy lints), for a mutation of
# a lint or a scripts\*.ps1 file; -Mode vmchecks: step 2 is `bash scripts/test-vm-checks.sh`, for a scripts\vm-*.sh
# mutation (in Linux through lib-bash.ps1's Invoke-LinuxBash, the Fedora WSL distribution on Windows, named on a "runs with"
# line, never the first `bash` on PATH; a child that could not run there is exit 2, RUY-1968); -Mode vmlint: step 2 is `scripts\lint-vm-checks.ps1 -Quick` alone (RUY-1217: every section but the
# test-vm-checks.sh run, which is the 4 minutes), for a mutation of that lint, vm-queue-lib.ps1, vm-queue.ps1, lib-bash.ps1 or
# a vm-*.ps1; any other -File is refused (exit 2, "use -Mode vmchecks"), since only test-vm-checks.sh sees it, and a NOT
# CAUGHT says test-vm-checks.sh was SKIPPED. The gates (dev.ps1 test, docs, CI) run the full lint. None of them builds or rebuilds anything; the verdict is the child's exit code (nonzero = CAUGHT).
# vmchecks and vmlint also print the child's finding lines (up to 10) before the verdict, so a CAUGHT shows why, or say
# that the child printed none (RUY-1221; the self-check in dev.ps1 runs both rows on fixture children).
#   .\scripts\revert-check.ps1 -Mode docs -File scripts\lint-dev-docs.ps1 -Old '<a rule>' -New '<nothing>'
#   .\scripts\revert-check.ps1 -Mode docs -File scripts\lint-translations.ps1 -Old '<a Get-PadNameFindings rule>' -New '<nothing>'
#   .\scripts\revert-check.ps1 -Mode docs -File scripts\lint-bus-policies.ps1 -Old '<a rule>' -New '<nothing>'
#   .\scripts\revert-check.ps1 -Mode vmlint -File scripts\vm-queue-lib.ps1 -Old '<a Get-VmNeedsProblems rule>' -New '<nothing>'
# -Mode step (RUY-2049): step 2 is `dev.ps1 step <-Test names>`: only the named self-checks of dev.ps1, also those `docs`
# does not run (Test-HostLock). An unknown name is exit 2.
#   .\scripts\revert-check.ps1 -Mode step -File scripts\lib-host-lock.ps1 -Old '<a rule>' -New '<nothing>' -Test Test-HostLock
# -Mode kit (RUY-1849): a -File under shell\kit\ (RuyaKit, RuyaPlatform, RuyaAppHost, their mocks and tests), which the shell's
# own `dev.ps1 qml` run never tests. Step 2 is `dev.ps1 kit <-Test names>`: it builds the kit alone (shell\build-kit-win) and runs
# the named kit runners offscreen (tst_ruyakit, tst_ruyakit_hooks, tst_kitpads, tst_kitcues, tst_ruyaplatform, tst_platform_contract,
# tst_boxart, tst_ruyaapphost, tst_apphost_library: dev.ps1's $KitRunners; none named: all). Not every runner prints a Totals line: their exit code is the verdict (nonzero = CAUGHT). A build
# break is not a catch; an unknown -Test name is exit 2. Nothing is rebuilt afterwards (the next kit build takes the restored file).
#   .\scripts\revert-check.ps1 -Mode kit -File shell\kit\platform\qml\Foo.qml -Old '<a rule>' -New '<nothing>' -Test tst_ruyaplatform
# -Mode image-data (RUY-1891): a -File under image\ (the data the image ships and a service's tests read, e.g. the systems table
# image\rootfs\usr\share\ruyaos\systems.toml, an include_str! of a crate's test). Step 2 is the Rust run below, for the crate named
# with -Crate (mandatory: the file is not under services\<crate>\, so the crate cannot be read from the path), with -Test as name
# filters; no build of the shell, nothing rebuilt afterwards. A -File under image\ in the default and kit modes (which build the
# shell or the kit and never read it) is refused (exit 2, "use -Mode image-data"), as is a -File outside image\ in this mode; -Mode
# vmchecks, docs and vmlint take image files as before.
#   .\scripts\revert-check.ps1 -Mode image-data -Crate ruya-systems -File image\rootfs\usr\share\ruyaos\systems.toml -Old '<a row>' -New '<nothing>' -Test the_image_file
# -Mode sdk (RUY-2476): a -File under sdk\ or api\saves\ (the save format's case files), for the C library's test programs.
# The file in the checkout is never changed, so there is no record and nothing to restore: scripts\revert-check-sdk.sh runs a
# Fedora 44 container (podman, in Linux through Invoke-LinuxBash as root; the image is made once) that works on a copy. It
# builds what the named tests need, runs them unchanged (they must be green), then puts the mutation into the copy, builds and
# runs them again. -Test names the programs of sdk/Makefile's `test:` rule (test-saves, run-cases, test-roms, ...; none
# named: all). Exit 2, no verdict: an unknown name, unchanged code that is not green, a mutation that does not compile, one
# that reaches no named test (the built programs stay the same and the test reads the file not, so also a comment), a test
# that did not run to its end, or no container. A file of api\saves\ is refused in the default and kit modes too.
#   .\scripts\revert-check.ps1 -Mode sdk -File sdk\ruya-saves.c -Old '<a rule>' -New '<nothing>' -Test test-saves
# A -File under services\<crate>\ is Rust: step 2 is `cargo test -p <crate> --all-features -- <-Test name filters>`
# (every feature, so code behind one, like ruya-platform's dev-mock, is tested too), e.g.
#   .\scripts\revert-check.ps1 -File services\ruya-session\src\spawner.rs -Old '...' -New '...' -Test scope_names
[CmdletBinding(DefaultParameterSetName = "Check", PositionalBinding = $true)]
param(
    [Parameter(Mandatory = $true, ParameterSetName = "Check")][string]$File,
    # [AllowEmptyString()]: an empty value is refused below with exit 2. Refused by the parameter binder instead, the
    # call leaves $LASTEXITCODE as it was, so a batch read the previous check's 0 as CAUGHT (RUY-2337).
    [Parameter(Mandatory = $true, ParameterSetName = "Check")][AllowEmptyString()][string]$Old,
    [Parameter(Mandatory = $true, ParameterSetName = "Check")][AllowEmptyString()][string]$New,
    # Only restore what a killed run left in this checkout.
    [Parameter(Mandatory = $true, ParameterSetName = "Restore")][switch]$Restore,
    [string[]]$Test = @(),
    [ValidateSet("default", "docs", "vmchecks", "vmlint", "step", "kit", "image-data", "sdk")][string]$Mode = "default",
    [string]$Crate = "",   # -Mode image-data only: the cargo package whose tests read the image file
    # Self-check only (dev.ps1): a script block that stands in for the build and test run and returns its
    # console text, with "FAIL!  : name" lines for failed tests. Nothing is rebuilt afterwards.
    [scriptblock]$Runner,
    [string]$LogDir   # self-check only: where the ruya-qmltest-<name>.txt logs live (default shell\build-win)
)
# The verdict is the exit code of this script (0 CAUGHT, 1 NOT CAUGHT, 2 unusable) and the CAUGHT / NOT CAUGHT
# line; both come from the test logs and the child's own exit code read inside this script, never from console
# text a caller's pipe (`| Select-Object -Last 3`) could cut (RUY-654).

$Repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "lib-revert-check.ps1")
# The test programs of sdk\Makefile's `test:` rule, so there is no second list of them: a recipe line that starts with a
# test-* program of $(B), or that runs a Python file of tests\. Name -> @{ Targets = what make must build; Run = the line }.
function Get-SdkTests([string]$Folder) {
    $lines = [IO.File]::ReadAllText((Join-Path $Folder "Makefile")) -split "`r?`n"
    $build = @($lines | ForEach-Object { if ($_ -match '^B\s*=\s*(\S+)\s*$') { $Matches[1] } })[0]
    $tests = [ordered]@{}
    $inRule = $false
    foreach ($line in $lines) {
        if ($line -match '^test:') { $inRule = $true; continue }
        if (-not $inRule) { continue }
        if ($line -notmatch '^>') { break }
        $command = $line.Substring(1).Replace('$(B)', $build)
        if ($command -match "^$build/(test-[\w-]+)(\s|$)") {
            $tests[$Matches[1]] = @{ Targets = @("$build/$($Matches[1])"); Run = $command }
        } elseif ($command -match 'python3 \.\./(tests/([\w-]+)\.py)(\s|$)') {
            $name = $Matches[2]
            # The script runs its programs from the build folder, as "./<name>".
            $uses = [regex]::Matches([IO.File]::ReadAllText((Join-Path $Folder $Matches[1])), '"\./([\w-]+)"')
            $tests[$name] = @{ Targets = @($uses | ForEach-Object { "$build/$($_.Groups[1].Value)" } | Sort-Object -Unique); Run = $command }
        }
    }
    return $tests
}

# RUY-765: a relative -File is the caller's, so it resolves against the current location (never against this
# script's checkout: the main checkout's script run from a worktree once wrote an empty file into main). The
# file must exist (nothing is ever created) and belong to the checkout this script and its dev.ps1 build.
$Path = ""; $owner = $Repo
if (-not $Restore) {
    $here = (Get-Location -PSProvider FileSystem).ProviderPath
    $Path = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($File)) { $File } else { Join-Path $here $File }))
    $owner = Split-Path -Parent $Path
    while ($owner -and -not (Test-Path -LiteralPath (Join-Path $owner ".git"))) { $owner = Split-Path -Parent $owner }
    if ($owner -and [IO.Path]::GetFullPath($owner).TrimEnd('\') -ne [IO.Path]::GetFullPath($Repo).TrimEnd('\')) {
        Write-Host "$Path is in the checkout $owner, but this script is ${Repo}'s: run $owner\scripts\revert-check.ps1"; exit 2
    }
}

# RUY-752: the restore in the `finally` below cannot run when this process is killed (an outer `timeout`, a closed
# terminal), which left a mutation in the file. So the mutation is announced in a pending record first and the record is
# deleted after the restore (Restore-RevertRecord). The next run starts by applying a record whose process is gone: a file
# that still is the mutated one is restored, one that is the original just loses the record, any other is refused. A record whose
# process runs is another run's in this checkout, and its mutation is not ours to restore (RUY-2049): refused. The record
# lives in the checkout's git-ignored output\ (every worktree has its own), whatever the runner; a self-check's fixture
# file that is in no checkout has it beside it.
$recordDir = if ($owner) { Join-Path $Repo "output" } else { Split-Path -Parent $Path }
$left = Read-RevertRecord $recordDir
if ($left -and $left.Alive) {
    Write-Host "another revert check (pid $($left.Owner)) is running in this checkout, on $($left.File): one at a time, run this again when it has ended"; exit 2
}
if ($left) {
    $back = Restore-RevertRecord $left
    if (-not $back.Done) { Write-Host $back.Text; exit 2 }
    if ($back.Restored) { Write-Host "restored a mutation left by a killed revert-check run: $($left.File)" }
}
if ($Restore) {
    if (-not $left) { Write-Host "nothing to restore: no killed revert check left a record in this checkout" }
    exit 0
}

if (-not $Old -or -not $New) {
    Write-Host "-Old and -New must not be empty (to take a text out, replace it with a space or a comment): nothing was tested"; exit 2
}
if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Write-Host "no such file: $Path"; exit 2 }
if (-not $owner -and -not $Runner) { Write-Host "$Path is in no checkout"; exit 2 }
$rel = [IO.Path]::GetFullPath($Path).Substring([IO.Path]::GetFullPath($Repo).TrimEnd('\').Length).TrimStart('\')
# RUY-2476: Windows finds a file whatever case was typed; the sdk mode's copy is on Linux, where another case is another
# file, so the name is the disk's.
if ($owner -and ($PSVersionTable.PSEdition -eq "Desktop" -or $IsWindows)) {
    $at_ = [IO.Path]::GetFullPath($Repo).TrimEnd('\')
    $rel = @($rel -split '\\' | ForEach-Object { $at_ = @([IO.Directory]::GetFileSystemEntries($at_, $_))[0]; Split-Path -Leaf $at_ }) -join '\'
}
# RUY-1217: -Mode vmlint runs the lint in its quick mode, which does not run test-vm-checks.sh, so a mutation that only
# that script (or a vm-*.sh helper it exercises) sees would read NOT CAUGHT whatever the test is worth. The mode takes
# only the files the quick run reads or runs: the lint, vm-queue-lib.ps1 and vm-queue.ps1 (section 1d), lib-bash.ps1
# (Find-Bash, Invoke-LinuxBash) and vm-*.ps1 (parsed, vm-iso-check.ps1 run); anything else is -Mode vmchecks (or `docs`, the gates' lint).
# Refused before -Old is looked for, so a typo in -Old does not hide the advice.
if ($Mode -eq "vmlint" -and -not $Runner -and $rel -notmatch '^scripts\\(lint-vm-checks|vm-queue-lib|vm-queue|lib-bash|vm-[^\\]+)\.ps1$') {
    Write-Host "use -Mode vmchecks: the quick lint (-Mode vmlint) does not run test-vm-checks.sh, which is what sees ${rel}; -Mode vmlint takes scripts\lint-vm-checks.ps1, vm-queue-lib.ps1, vm-queue.ps1, lib-bash.ps1 and vm-*.ps1"
    exit 2
}

# RUY-1891: a file of the image's data is tested by a crate's cargo tests, not by the shell build the default mode would run
# (which never reads it, so every mutation was NOT CAUGHT); the mode takes only such a file and says which crate runs.
if ($Mode -eq "image-data") {
    if ($rel -notmatch '^image\\') { Write-Host "-Mode image-data takes a file under image\, not ${rel}"; exit 2 }
    if (-not $Crate) { Write-Host "-Mode image-data needs -Crate <cargo package>: the crate whose tests read ${rel}"; exit 2 }
} elseif ($rel -match '^image\\' -and ($Mode -eq "default" -or $Mode -eq "kit")) {
    # Only the modes that build the shell or the kit: -Mode vmchecks (install-runners.sh, units, tmpfiles) and -Mode docs
    # (security-baseline.json, system.d/*.conf) do read files under image\, so they take them.
    Write-Host "use -Mode image-data -Crate <cargo package>: ${rel} is image data a crate's tests read, which the $Mode mode does not run"; exit 2
}

if ($rel -match '^(sdk|api\\saves)\\' -and ($Mode -eq "default" -or $Mode -eq "kit")) {
    Write-Host "use -Mode sdk: ${rel} is the C library's or its save format's, which the $Mode mode does not run"; exit 2
}
if ($Mode -eq "sdk") {
    if ($rel -notmatch '^(sdk|api\\saves)\\') { Write-Host "-Mode sdk takes a file under sdk\ or api\saves\, not ${rel}"; exit 2 }
    # A later samples\<name> adds its folders here and its own way to read its tests.
    # Reads: what a test reads when it runs, so a change of it leaves the programs as they are and is judged all the same.
    $sdk = @{ Dir = "sdk"; Copy = @("sdk", "api/saves")
        Reads = @{ "run-cases" = '^(sdk\\tests\\run-cases\.py|api\\saves\\(slot\.schema|cases\\[^\\]+)\.json)$'
            "test-input" = '^sdk\\tests\\seats\.txt$'
            "check-test-pads" = '^sdk\\(tests\\(check-test-pads\.py|seats\.txt)|tools\\test-pads\.py)$' } }
    $sdkTests = Get-SdkTests (Join-Path $Repo $sdk.Dir)
    $names = @($Test | ForEach-Object { $_ -replace '\.(c|py|exe)$', '' })
    $unknown = @($names | Where-Object { -not $sdkTests.Contains($_) })
    if ($unknown.Count -gt 0 -or $sdkTests.Count -eq 0) {
        Write-Host "no such test program: $($unknown -join ', '). The programs of $($sdk.Dir)\Makefile: $($sdkTests.Keys -join ', ')"; exit 2
    }
    if ($names.Count -eq 0) { $names = @($sdkTests.Keys) }
}

if ($Mode -eq "step" -and $Test.Count -eq 0) { Write-Host "-Mode step needs -Test <self-check>: the functions of dev.ps1 to run"; exit 2 }

$bytes = [IO.File]::ReadAllBytes($Path)
$text = [Text.Encoding]::UTF8.GetString($bytes)
$at = $text.IndexOf($Old, [StringComparison]::Ordinal)
if ($at -lt 0) { Write-Host "-Old does not occur in ${File}"; exit 2 }
if ($text.IndexOf($Old, $at + 1, [StringComparison]::Ordinal) -ge 0) { Write-Host "-Old occurs more than once in ${File}: make it unique"; exit 2 }

$caught = $false
$badName = $false
$buildBroke = $false
# A file under services\<crate>\ is Rust (lead-18: three builders reported NOT CAUGHT for a Rust test that
# does fail, RUY-540, RUY-546, RUY-573): step 2 then runs `cargo test -p <crate>` (with -Test as name filters)
# and reads cargo's "test <name> ... FAILED" lines; nothing needs rebuilding afterwards.
$crate = if ($Mode -eq "image-data") { $Crate } elseif ($rel -match '^services\\([^\\]+)\\') { $Matches[1] } else { $null }
# kit is not one of them: like the default mode it builds, so a build break is told from a failed test (RUY-1849).
$cmdMode = $Mode -ne "default" -and $Mode -ne "kit" -and $Mode -ne "image-data"
# The modes whose step 2 is one command run from the checkout root (RUY-1216: vmlint joins vmchecks here, so a
# mode is one table row and not a second copy of the exit-code plumbing).
# RUY-1968: the vmchecks row runs test-vm-checks.sh through lib-bash.ps1's Invoke-LinuxBash (the Fedora WSL distribution
# on Windows), never a `bash` from PATH; the header says so on a "runs with" line (Exe). A child that could not run in
# Linux (exit -1, one "FAIL Linux bash: ..." line naming the fix) tested nothing: exit 2, not CAUGHT.
. (Join-Path $PSScriptRoot "lib-bash.ps1")
$repoCommands = @{
    vmchecks = @{ Label = "bash scripts/test-vm-checks.sh"; Exe = "Invoke-LinuxBash ($LinuxBashDistro as $LinuxBashUser)"; Run = { Invoke-LinuxBash (Join-Path $Repo "scripts\test-vm-checks.sh") } }
    vmlint   = @{ Label = "scripts\lint-vm-checks.ps1 -Quick"; Exe = $null; Run = { & (Join-Path $PSScriptRoot "lint-vm-checks.ps1") -Quick } }
}
$rust = [bool]$crate -and -not $cmdMode
$appName = if ($rel -match '^apps\\([^\\]+)\\') { $Matches[1] } else { $null }
# RUY-1221: the lines of a repoCommands child that say WHY it failed, so a CAUGHT shows its reason. The two real
# children print their findings in two shapes (read from the scripts, not guessed): test-vm-checks.sh prints
# "    FAIL <what>" per failed assertion (lint-vm-checks.ps1 echoes them, indented further), and lint-vm-checks.ps1
# prints its findings indented, without "FAIL", as the lines right before "    VM check lint: N finding(s)". At most
# $Cap lines come back, in the child's order; an `ok` line that merely mentions FAIL is not a finding.
function Get-ChildFindings([string]$Out, [int]$Cap = 10) {
    $lines = @($Out -split "`r?`n")
    $at = New-Object 'System.Collections.Generic.SortedSet[int]'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*FAIL(ED)?\b') { [void]$at.Add($i) }
        if ($lines[$i] -match '^\s*VM check lint: (\d+) finding\(s\)\s*$') {
            for ($k = [Math]::Max(0, $i - [int]$Matches[1]); $k -lt $i; $k++) { [void]$at.Add($k) }
        }
    }
    $found = @($at | ForEach-Object { $lines[$_].TrimEnd() })
    if ($found.Count -gt $Cap) { $found = @($found | Select-Object -First $Cap) + "(and $($at.Count - $Cap) more finding lines)" }
    return $found
}
$mutated = [Text.Encoding]::UTF8.GetBytes($text.Substring(0, $at) + $New + $text.Substring($at + $Old.Length))
# RUY-2476: the checkout's file stays as it is. The mutated bytes and what to do with them go into a folder of this run,
# outside the checkout, and the container works on its own copy.
if ($Mode -eq "sdk") {
    $plan = Join-Path ([IO.Path]::GetTempPath()) ("ruya-revert-sdk-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $plan | Out-Null
    try {
        [IO.File]::WriteAllBytes((Join-Path $plan "mutated"), $mutated)
        $orders = @("dir $($sdk.Dir)") + @($sdk.Copy | ForEach-Object { "copy $_" }) + @("file $($rel -replace '\\', '/')")
        if (@($names | Where-Object { $sdk.Reads[$_] -and $rel -match $sdk.Reads[$_] }).Count -gt 0) { $orders += "reads" }
        $orders += "build " + (@($names | ForEach-Object { $sdkTests[$_].Targets } | Sort-Object -Unique) -join " ")
        $orders += @($names | ForEach-Object { "run $_ $($sdkTests[$_].Run)" })
        [IO.File]::WriteAllText((Join-Path $plan "plan"), (($orders -join "`n") + "`n"), (New-Object Text.UTF8Encoding($false)))
        Write-Host "== mutated a copy of ${File}; $($names -join ', ') in a container (revert-check-sdk.sh) =="
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Push-Location $Repo
        try {
            $out = Invoke-LinuxBash (Join-Path $PSScriptRoot "revert-check-sdk.sh") @{ RUYA_SDK_PLAN = (ConvertTo-WslPath $plan) } -User root *>&1 | Out-String -Width 4096
            $code = $LASTEXITCODE
        } finally { Pop-Location }
    } finally { Remove-Item -LiteralPath $plan -Recurse -Force -ErrorAction SilentlyContinue }
    @($out -split "`r?`n" | Where-Object { $_.Trim() }) | ForEach-Object { Write-Host "    $($_.Trim())" }
    Write-Host "    $([int]$clock.Elapsed.TotalSeconds) s"
    # revert-check-sdk.sh's exit codes.
    $failed = @([regex]::Matches($out, '(?m)^\s*RUYA-SDK failed: (.+?)\s*$') | ForEach-Object { $_.Groups[1].Value })
    switch ($code) {
        0 { Write-Host "NOT CAUGHT: $($names -join ', ') still passed with the change undone."; exit 1 }
        10 { Write-Host "CAUGHT: $($failed.Count) failing test(s):"; $failed | ForEach-Object { Write-Host "    $_" }; exit 0 }
        11 { Write-Host "the unchanged code did not build or pass (the lines above say why): nothing was proven"; exit 2 }
        12 { Write-Host "the mutated source did not build: that proves nothing about the tests. Choose a mutation that compiles."; exit 2 }
        13 { Write-Host "a test did not run to its end (the lines above say why): nothing was proven"; exit 2 }
        15 { Write-Host "the change reaches none of $($names -join ', '): the built programs are the same and no named test reads ${rel}. Nothing was proven: name a test that does, or change code (not a comment)."; exit 2 }
        -1 { Write-Host "revert-check-sdk.sh could not run in Linux (the FAIL or NOT RUN line above says why): nothing was tested"; exit 2 }
        default { Write-Host "the container run ended with exit $code (the lines above say why): nothing was proven"; exit 2 }
    }
}
# The record goes down before the first byte of the file changes.
$record = New-RevertRecord $recordDir $Path $bytes $mutated
if (-not $record) { Write-Host "another revert check has just started in this checkout: one at a time, run this again when it has ended"; exit 2 }
# What this run starts may use the checkout while the record is there (Get-RevertRefusal).
$outerCheck = $env:RUYA_REVERT_CHECK_PID; $env:RUYA_REVERT_CHECK_PID = "$PID"
try {
    [IO.File]::WriteAllBytes($Path, $mutated)
    $childExit = $null
    # Only the logs of the -Test names, and only ones this run wrote: the old ones are deleted first (a stale
    # failing log from an earlier run made a test that cannot fail look caught).
    if (-not $LogDir) { $LogDir = Join-Path $Repo "shell\build-win" }
    $qmlLogs = @($Test | ForEach-Object { Join-Path $LogDir ("ruya-qmltest-" + [IO.Path]::GetFileNameWithoutExtension($_) + ".txt") })
    if (-not $rust) { $qmlLogs | ForEach-Object { Remove-Item -LiteralPath $_ -ErrorAction SilentlyContinue } }
    # RUY-1203: a child that dies on a terminating error (a `throw`, or an error under `$ErrorActionPreference =
    # 'Stop'` in dev.ps1: the RUY-994 case, Start-Process on a missing exe) does not return; the error would climb
    # out of this script past the verdict below (exit 1, no CAUGHT line, which reads as "not caught"). It is caught
    # here and becomes a failed run, with the error text in $out and the reason in $aborted.
    $aborted = $null
    $logs = @()
    try {
        if ($Runner) {
            Write-Host "== mutated ${File}; running the stand-in runner =="
            # A stand-in reports its own exit code by setting $global:LASTEXITCODE (like a child dev.ps1 would).
            $global:LASTEXITCODE = 0
            $out = (& $Runner *>&1 | Out-String -Width 4096)
            $childExit = $global:LASTEXITCODE
            $logs = $qmlLogs
            # A stand-in for docs / vmchecks mode reports failure the way dev.ps1 does ("FAILED: ...").
            if ($cmdMode) { $childExit = if ($out -match '(?m)^\s*FAILED:') { 1 } else { 0 } }
        } elseif ($Mode -eq "docs") {
            Write-Host "== mutated ${File}; dev.ps1 docs =="
            $out = & (Join-Path $PSScriptRoot "dev.ps1") docs *>&1 | Out-String -Width 4096
            $childExit = $LASTEXITCODE
            $logs = @()
        } elseif ($Mode -eq "step") {
            Write-Host "== mutated ${File}; dev.ps1 step $($Test -join ' ') =="
            $out = & (Join-Path $PSScriptRoot "dev.ps1") step @Test *>&1 | Out-String -Width 4096
            $childExit = $LASTEXITCODE
            $logs = @()
        } elseif ($repoCommands.ContainsKey($Mode)) {
            Write-Host "== mutated ${File}; $($repoCommands[$Mode].Label) =="
            if ($repoCommands[$Mode].Exe) { Write-Host "    runs with $($repoCommands[$Mode].Exe)" }
            Push-Location $Repo
            try { $out = & $repoCommands[$Mode].Run *>&1 | Out-String -Width 4096; $childExit = $LASTEXITCODE } finally { Pop-Location }
            $logs = @()
        } elseif ($Mode -eq "kit") {
            Write-Host "== mutated ${File}; building the kit and running $(if ($Test.Count -gt 0) { $Test -join ', ' } else { 'all kit runners' }) (dev.ps1 kit) =="
            # The runners print no Totals line and no test log is read: only the child's exit code judges.
            $out = & (Join-Path $PSScriptRoot "dev.ps1") kit @Test *>&1 | Out-String -Width 4096
            $childExit = $LASTEXITCODE
            $logs = @()
        } elseif ($rust) {
            Write-Host "== mutated ${File}; cargo test -p $crate $($Test -join ' ') =="
            Push-Location (Join-Path $Repo "services")
            try {
                # libtest takes several name filters (a test runs when its name contains any of them).
                $out = (& cargo test --locked -q -p $crate --all-features -- @Test 2>&1 | Out-String -Width 4096)
            } finally { Pop-Location }
            $logs = @()
        } elseif ($Test.Count -gt 0) {
            Write-Host "== mutated ${File}; building and testing only $($Test -join ', ') (dev.ps1 qml$(if ($appName) { " -App $appName" })) =="
            # *>&1: dev.ps1 reports with Write-Host (the information stream), which 2>&1 does not capture.
            # RUY-1649: a file of apps\<app>\ names that app's test files (dev.ps1 qml -App); its logs are not the shell's,
            # so only the child's exit code (dev.ps1 deletes the log before each run) judges it.
            $appSplat = if ($appName) { @{ App = $appName } } else { @{} }
            $out = & (Join-Path $PSScriptRoot "dev.ps1") qml @Test @appSplat *>&1 | Out-String -Width 4096
            $childExit = $LASTEXITCODE
            $logs = $qmlLogs
        } else {
            Write-Host "== mutated ${File}; building and testing (dev.ps1 shell) =="
            $out = & (Join-Path $PSScriptRoot "dev.ps1") shell *>&1 | Out-String -Width 4096
            $childExit = $LASTEXITCODE
            $logs = @(Join-Path $Repo "shell\build-win\ruya-qmltest.txt")
        }
    } catch {
        $aborted = ($_.Exception.Message -split "`r?`n")[0]
        $out = "$($_ | Out-String -Width 4096)"
        $childExit = 1
        Write-Host "child aborted: $aborted"
    }
    $failed = @()
    foreach ($log in $logs) {
        if (Test-Path -LiteralPath $log) {
            $failed += @(Select-String -LiteralPath $log -Pattern '^FAIL!\s*:\s*(\S+)' | ForEach-Object { $_.Matches[0].Groups[1].Value })
        }
    }
    if ($Runner) {
        $failed += @([regex]::Matches($out, '(?m)^FAIL!\s*:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
    }
    if ($Mode -eq "kit" -and -not $Runner) {
        # The kit runners' failures come in the child's console text (dev.ps1 kit echoes each log's FAIL! lines, indented).
        $failed += @([regex]::Matches($out, '(?m)^\s*FAIL!\s*:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
    }
    if ($rust) {
        # `cargo test -q` prints "<name> --- FAILED"; without -q it is "test <name> ... FAILED". A name may hold
        # spaces (a doc test, a should_panic test).
        $failed += @([regex]::Matches($out, '(?m)^\s*(?:test )?(\S.*?) (?:---|\.\.\.) FAILED') | ForEach-Object { $_.Groups[1].Value })
        $ran = [regex]::Matches($out, '(?m)^test result: \S+\. (\d+) passed; (\d+) failed') | ForEach-Object { [int]$_.Groups[1].Value + [int]$_.Groups[2].Value }
        if (-not $aborted -and -not $failed -and (($ran | Measure-Object -Sum).Sum -eq 0) -and $out -notmatch 'error(\[E\d+\])?:') {
            Write-Host "no test matched -Test $($Test -join ', ') in ${crate}: nothing was tested"; $badName = $true
        }
    }
    $failed = @($failed | Sort-Object -Unique)
    if ($cmdMode -and $childExit -ne 0) { $failed = @("($Mode mode: exit code $childExit)") }
    # The child dev.ps1 exits non-zero when anything failed, also a Record-style self-check that leaves no
    # test log line (RUY-659): a failure whose log line was lost is still a failure. A build break or a bad
    # -Test name is judged below, before the failures.
    if (-not $cmdMode -and -not $rust -and $failed.Count -eq 0 -and $null -ne $childExit -and $childExit -ne 0) { $failed = @("(dev.ps1 exit code $childExit)") }
    # The invariant (RUY-1203): a child that did not finish is a failure, whatever mode and whatever it printed; NOT
    # CAUGHT is only a child that ran to the end with every test passing. Also the Rust mode, which reads no exit code.
    if ($aborted) { $failed = @("child aborted: $aborted (exit code $childExit)") }
    if ($repoCommands.ContainsKey($Mode)) {
        # The command modes (RUY-1221): the child's finding lines, or the statement that it printed none.
        $findings = @(Get-ChildFindings $out)
        if ($findings.Count -gt 0) { $findings | ForEach-Object { Write-Host "    $_" } }
        else { Write-Host "    (no finding lines: the child printed none)" }
        # what the child says it did not run (the quick lint's SKIPPED line), so a NOT CAUGHT is read with it
        @($out -split "`r?`n" | Where-Object { $_ -match '^\s*SKIPPED\b' }) | ForEach-Object { Write-Host "    $($_.Trim())" }
    } else {
        ($out -split "`n") | Where-Object { $_ -match 'FAIL|no such test file|no such self-check|PARTIAL|ok: cmake|could not compile' } | ForEach-Object { Write-Host "    $($_.TrimEnd())" }
    }
    # An aborted child is judged before these heuristics: its output is only the error text, which says nothing
    # about test names or builds.
    $buildBroke = (-not $cmdMode) -and -not $aborted -and (($out -match 'FAILED: cmake') -or ($rust -and $out -match 'could not compile'))
    if (-not $rust -and -not $cmdMode) { $badName = (-not $aborted) -and ($out -match 'no such test file') }
    $notRun = $Mode -eq "vmchecks" -and -not $Runner -and -not $aborted -and $childExit -eq -1
    # RUY-2337: dev.ps1 ends 3 (NOT RUN) when a check had no verdict: WSL did not answer, or `docs` left a Linux
    # self-check out. A red check beside it makes it 1.
    $noVerdict = ($Mode -eq "docs" -or $Mode -eq "step") -and -not $aborted -and $childExit -eq 3
    if ($Mode -eq "step" -and -not $aborted -and $childExit -eq 2) {
        Write-Host "dev.ps1 step could not run $($Test -join ', ') (the lines above say why): nothing was tested"; $badName = $true
    } elseif ($noVerdict) {
        Write-Host "dev.ps1 $Mode ended NOT RUN (the lines above say why): nothing was proven"; $badName = $true
    } elseif ($notRun) {
        Write-Host "test-vm-checks.sh could not run in Linux (the FAIL or NOT RUN line above says why): nothing was tested"; $badName = $true
    } elseif ($badName) {
        if (-not $rust) { Write-Host "a -Test name is not $(if ($Mode -eq 'kit') { 'a kit runner (the line above lists them)' } else { 'a file in ' + $(if ($appName) { "apps\$appName\tests" } else { 'shell\tests' }) }): nothing was tested" }
    } elseif ($buildBroke) {
        # Checked before the failures: `dev.ps1 shell` still runs the previous binary after a failed build.
        Write-Host "the mutated source did not build: that proves nothing about the tests. Choose a mutation that compiles."
    } elseif ($failed.Count -gt 0) {
        $caught = $true
        Write-Host "CAUGHT: $($failed.Count) failing test(s):"; $failed | ForEach-Object { Write-Host "    $_" }
    } else {
        $skipNote = if ($Mode -eq "vmlint") { " test-vm-checks.sh was SKIPPED (quick lint): a mutation only it sees is not tested here, use -Mode vmchecks." } else { "" }
        Write-Host "NOT CAUGHT: every test still passed with the change undone. The test cannot fail (or the file is not part of this build).$skipNote"
    }
} finally {
    $env:RUYA_REVERT_CHECK_PID = $outerCheck
    $back = Restore-RevertRecord $record
    if (-not $back.Done) {
        Write-Host "== NOT restored == $($back.Text)"
    } elseif ($Runner) {
        Write-Host "== restored ${File} =="
    } elseif ($cmdMode) {
        Write-Host "== restored ${File} =="
    } elseif ($rust) {
        Write-Host "== restored ${File} (cargo rebuilds it on the next run) =="
    } elseif ($Mode -eq "kit") {
        Write-Host "== restored ${File} (the kit's build takes it on the next run) =="
    } elseif ($appName) {
        Write-Host "== restored ${File} (the app's build takes it on the next run) =="
    } else {
        Write-Host "== restored ${File}; rebuilding =="
        & (Join-Path $PSScriptRoot "dev.ps1") build 2>&1 | Out-Null
    }
}
if ($badName -or $buildBroke -or -not $back.Done) { exit 2 }
if ($caught) { exit 0 } else { exit 1 }
