# Pushes main to origin only when the tree is clean, `dev.ps1 test` is ALL GREEN for this content
# and the secret scan passes (lead sessions, docs/LEAD.md step 7). A push chained after a red test
# reached origin on 2026-11-04; this script makes the order impossible to get wrong. Never forces.
#   .\scripts\push-main.ps1           # check, then push
#   .\scripts\push-main.ps1 -DryRun   # say what would be skipped, run, pushed; push nothing
#
# Re-use of an earlier green run: `dev.ps1 test` writes output\last-green-test.txt (commit, tree, time)
# only when it ended ALL GREEN on a clean tree whose HEAD did not move during the run. The marker is
# accepted when it is younger than 24 hours, its tree exists, and `git diff` from that tree to
# HEAD's tree is empty (same content: the full test is skipped) or touches only docs\*.md that no part in scripts\test-parts.json reads (green-marker.ps1; only
# `dev.ps1 docs` runs, the group of every check that reads docs\). Anything else runs `dev.ps1 test`.
# A run made here counts only with exit code 0, the ALL GREEN line and (`test`) the green marker it wrote for this
# HEAD (Get-RunGaps in green-marker.ps1, RUY-2051); the NOT PUSHED line names what was missing.
#
# Linux CI job (RUY-549): when shell/**, .github/workflows/ci.yml or scripts/ci-shell-linux.sh differ from the
# commit in output\last-green-linux.txt (or there is no such marker), it runs ci-shell-linux.sh in WSL
# (a clean build, about 7-10 min with the cached image, 20-40 when it is rebuilt) and refuses the push when a CI step is red (exit 10).
# No WSL or podman, or a running image build: one warning line, then the push. -DryRun only says whether it would run.
param([switch]$DryRun)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }

# Continue: every step checks its exit code; under Stop, PowerShell 5.1 turns git's normal stderr
# progress lines into a terminating error.
$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
Set-Location $Repo
# Git for Windows: the `git` on PATH here can be devkitPro's MSYS2 build.
$git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $git)) { $git = "git" }
$dev = Join-Path $PSScriptRoot "dev.ps1"
$marker = Join-Path $Repo "output\last-green-test.txt"
$maxAgeHours = 24

function Stop-Push([string]$Why) {
    Write-Host "NOT PUSHED: $Why" -ForegroundColor Red
    exit 1
}
function Say([string]$Text) { Write-Host "push-main: $Text" }

$branch = "$(& $git rev-parse --abbrev-ref HEAD)".Trim()
if ($branch -ne "main") {
    if ($DryRun) { Say "(dry run) on '$branch', not main: a real run stops here" } else { Stop-Push "not on main" }
}
if (& $git status --porcelain) { Stop-Push "the working tree is not clean" }
$head = "$(& $git rev-parse HEAD)".Trim()

# What the marker proves, if anything (green-marker.ps1): Mode "same", "docs" or $null, and Why.
. (Join-Path $PSScriptRoot "green-marker.ps1")
. (Join-Path $PSScriptRoot "lib-host-lock.ps1")      # Invoke-DevTest, $HostLockNotRunExit (RUY-1989)
$proof = Read-GreenMarker -Marker $marker -Head $head -Git $git -MaxAgeHours $maxAgeHours
$mode = $proof.Mode
Say $proof.Why
if ($mode -eq "same") {
    Say "SKIPPED dev.ps1 test (all of it): this content already passed it"
} elseif ($mode -eq "docs") {
    Say "SKIPPED the Rust, build, shell lint and Qt Quick steps of dev.ps1 test; running dev.ps1 docs (every check that reads docs\)"
    $run = Invoke-DevTest $dev "docs"
    $gaps = @(Get-RunGaps -Run $run -Head $head -Git $git)
    if ($gaps) {
        ($run.Text -split "`n") | Select-String -Pattern "FAIL" | Select-Object -First 20 | ForEach-Object { Write-Host "    $_" }
        Stop-Push "dev.ps1 docs is not green, missing: $($gaps -join '; ')"
    }
    Say "dev.ps1 docs: ALL GREEN"
} elseif ($DryRun) {
    Say "(dry run) would run the full dev.ps1 test (not run in a dry run)"
} else {
    Say "running the full dev.ps1 test"
    $run = Invoke-DevTest $dev
    $test = $run.Text
    if ($run.NotRun) {
        Write-Host "NOT PUSHED: dev.ps1 test ran nothing (its NOT RUN line says why). Run push-main again." -ForegroundColor Yellow
        exit $HostLockNotRunExit
    }
    $gaps = @(Get-RunGaps -Run $run -Marker $marker -Head $head -Git $git)
    if ($gaps) {
        ($test -split "`n") | Select-String -Pattern "FAIL" | Select-Object -First 20 | ForEach-Object { Write-Host "    $_" }
        Stop-Push "dev.ps1 test is not green, missing: $($gaps -join '; ')"
    }
}

& (Join-Path $PSScriptRoot "scan-secrets.ps1")
if ($LASTEXITCODE -ne 0) { Stop-Push "scan-secrets.ps1 failed" }

# CI's Fedora `shell` job, once per push (RUY-549): when shell/**, ci.yml or ci-shell-linux.sh differ from the
# last commit that passed it (output\last-green-linux.txt, written by ci-shell-linux.sh), run it in WSL. Exit 10
# = a CI step is red: refuse. Any other exit (no WSL, no podman, an image build running) = warn and push.
$linuxPaths = @("shell", ".github/workflows/ci.yml", "scripts/ci-shell-linux.sh")
$linuxMarker = Join-Path $Repo "output\last-green-linux.txt"
$linuxRun = $true
$linuxWhy = "no Linux green marker (output\last-green-linux.txt)"
if (Test-Path -LiteralPath $linuxMarker) {
    $lf = @{}
    foreach ($line in [IO.File]::ReadAllLines($linuxMarker)) { if ($line -match '^(\w+) (\S+)$') { $lf[$Matches[1]] = $Matches[2] } }
    $lsha = $lf["commit"]
    $lok = $false
    if ($lsha -match '^[0-9a-f]{40}$') {
        & $git cat-file -e "$lsha^{commit}" 2>$null
        $lok = ($LASTEXITCODE -eq 0)
    }
    if ($lok) {
        $lchanged = @(& $git diff --name-only --no-renames $lsha $head -- $linuxPaths)
        if ($lchanged.Count -eq 0) {
            $linuxRun = $false
            $linuxWhy = "$($lsha.Substring(0, 10)) passed the Linux CI job and shell/**, ci.yml and ci-shell-linux.sh are unchanged since"
        } else {
            $linuxWhy = "$($lchanged.Count) of shell/**, ci.yml, ci-shell-linux.sh changed since the last Linux green $($lsha.Substring(0, 10)) (first: $($lchanged[0]))"
        }
    } else {
        $linuxWhy = "the Linux green marker names no commit this repository has"
    }
}
if (-not $linuxRun) {
    Say "SKIPPED the Linux CI job: $linuxWhy"
} elseif ($DryRun) {
    Say "(dry run) would run the Linux CI job (scripts/ci-shell-linux.sh in WSL; clean build, about 7-10 min, 20-40 with a rebuilt image; not run in a dry run): $linuxWhy"
} else {
    Say "running the Linux CI job in WSL: $linuxWhy"
    $drive = $Repo.Substring(0, 1).ToLower()
    $wslRepo = "/mnt/$drive" + ($Repo.Substring(2) -replace '\\', '/')
    $tree = "$(& $git rev-parse "$head^{tree}")".Trim()
    $linuxOut = & wsl -d FedoraLinux-44 -u root env "RUYA_CI_COMMIT=$head" "RUYA_CI_TREE=$tree" bash "$wslRepo/scripts/ci-shell-linux.sh" 2>&1 | Out-String
    $linuxCode = $LASTEXITCODE
    ($linuxOut -split "`n") | Where-Object { $_.Trim() -ne "" } | Select-Object -Last 15 | ForEach-Object { Write-Host "    $($_.TrimEnd())" }
    if ($linuxCode -eq 10) { Stop-Push "the Linux CI job (ci-shell-linux.sh) is red: fix it, CI would fail on GitHub" }
    if ($linuxCode -eq 0) { Say "Linux CI job: PASSED" }
    else { Write-Host "push-main: WARNING the Linux CI job could not run (exit ${linuxCode}: no WSL or podman, or an image build is running); pushing, CI on GitHub is the check" -ForegroundColor Yellow }
}

if ($DryRun) {
    Say "(dry run) would push $(& $git log --oneline -1 $head) as main to origin; pushed nothing"
    exit 0
}
# --quiet: git writes its "To <url>" progress line to stderr, which PowerShell 5.1 shows as a
# NativeCommandError when the output is redirected (lead-13); only real errors reach stderr now.
# Push the commit that was checked ($head), not whatever `main` points at by now: a merge made
# while the Linux CI job ran would otherwise go out untested (lead-29).
& $git push --quiet origin "${head}:refs/heads/main"
if ($LASTEXITCODE -ne 0) { Stop-Push "git push was rejected (someone else pushed, or history diverged): don't force; tell the owner" }
Write-Host "pushed: $(& $git log --oneline -1 origin/main)" -ForegroundColor Green
# What dev.ps1 test cannot see (red CI on 2026-11-07: clippy 1.92 casts, Fedora qmllint property-override).
Write-Host "CI is NOT verified here: it runs the pinned (rust-toolchain.toml) clippy on Linux and Fedora's Qt (qmllint --max-warnings 0, the .qsb shaders). Watch it: gh run list -L 3, then gh run watch <id> (gh is signed in on this host since 2026-11-10)." -ForegroundColor Yellow
