# Pushes main to origin only when the tree is clean, `dev.ps1 test` is ALL GREEN for this content
# and the secret scan passes (lead sessions, docs/LEAD.md step 7). A push chained after a red test
# reached origin on 2026-11-04; this script makes the order impossible to get wrong. Never forces.
#   .\scripts\push-main.ps1           # check, then push
#   .\scripts\push-main.ps1 -DryRun   # say what would be skipped, run, pushed; push nothing
#
# Re-use of an earlier green run: `dev.ps1 test` writes output\last-green-test.txt (commit, tree, time)
# only when it ended ALL GREEN on a clean tree whose HEAD did not move during the run. The marker is
# accepted when it and the parts it reused are younger than 24 hours, its tree exists, and `git diff` from that tree to
# HEAD's tree is empty (same content), and the records in output\green-parts.json still prove every part on it (no later red
# on the same inputs, the same tools): the test is skipped. Anything else runs `dev.ps1 test`, which leaves out each
# part that a green run under 24 hours old proves on the same inputs (ADR-061, lib-test-parts.ps1).
# A run made here counts only with exit code 0, the ALL GREEN line and (`test`) the green marker it wrote for this
# HEAD (Get-RunGaps in green-marker.ps1, RUY-2051); the NOT PUSHED line names what was missing.
#
# Linux CI jobs (RUY-549, RUY-2192): the shell jobs (ci-shell-linux.sh, one run) run when shell/**, ci.yml or that script
# differ from the commit in output\last-green-linux.txt; the `services` job's tests (ci-services-linux.sh) when what they
# read (test-parts.json's `rust` inputs, ci.yml, the script) differs from output\last-green-linux-services.txt. Without
# a marker, or when git cannot compare, the job runs. A red job (exit 10) refuses the push; a job that could not run (no
# WSL or podman, a missing image or crate, a running image build, the time limit) is a warning with the command that
# repairs it, repeated as the last line, and the push goes on. -DryRun only says whether they would run.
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

# What the marker and the records prove, if anything (Get-TreeProof): Mode "same" or $null, and Why.
. (Join-Path $PSScriptRoot "lib-test-parts.ps1")      # with green-marker.ps1 and lib-host-lock.ps1 (Invoke-DevTest, RUY-1989)
$proof = Get-TreeProof -Root $Repo -Git $git -Head $head -Marker $marker -Reads (Merge-PartRecords -Root $Repo)
Say $proof.Why
if ($proof.Mode -eq "same") {
    $proof.Reused | ForEach-Object { Say "that run itself $(Format-Reuse $_)" }
    Say "SKIPPED dev.ps1 test (all of it): this content already passed it"
} elseif ($DryRun) {
    Say "(dry run) would run dev.ps1 test (not run in a dry run)"
    Format-PartPlan $proof.Plan | ForEach-Object { Say "(dry run) $_" }
} else {
    Say "running dev.ps1 test"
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

# CI's Linux jobs, once per push (RUY-549, RUY-2192): each runs in WSL when what it reads differs from the last
# commit that passed it (its marker in output\), and exit 10 (red) refuses the push. Any other exit but 0 (no WSL or
# podman, no image, a crate missing offline, an image build running) warns and pushes: CI on GitHub is the check.
function Invoke-LinuxJob([string]$Name, [string]$Script, [string]$MarkerName, [string[]]$Inputs, [string]$InputsText, [string]$Takes, [string[]]$Vars = @()) {
    $jobMarker = Join-Path $Repo "output\$MarkerName"
    $why = "no Linux green marker (output\$MarkerName)"
    if (Test-Path -LiteralPath $jobMarker) {
        $fields = @{}
        foreach ($line in [IO.File]::ReadAllLines($jobMarker)) { if ($line -match '^(\w+) (\S+)$') { $fields[$Matches[1]] = $Matches[2] } }
        $sha = $fields["commit"]
        $known = $false
        if ($sha -match '^[0-9a-f]{40}$') {
            & $git cat-file -e "$sha^{commit}" 2>$null
            $known = ($LASTEXITCODE -eq 0)
        }
        if ($known) {
            $match = ConvertTo-GlobRegex $Inputs
            # quotepath off: a non-ASCII path is otherwise quoted and escaped, which no glob matches.
            $diff = @(& $git -c core.quotepath=false diff --name-only --no-renames $sha $head 2>$null)
            $compared = ($LASTEXITCODE -eq 0)
            $changed = @($diff | Where-Object { $match.IsMatch($_) })
            if (-not $compared) {
                $why = "git cannot compare HEAD with the last Linux green $($sha.Substring(0, 10))"
            } elseif ($changed.Count -eq 0) {
                Say "SKIPPED the Linux $Name job: $($sha.Substring(0, 10)) passed it and $InputsText are unchanged since"
                return
            }
            if ($compared) { $why = "$($changed.Count) of $InputsText changed since the last Linux green $($sha.Substring(0, 10)) (first: $($changed[0]))" }
        } else {
            $why = "the Linux green marker output\$MarkerName names no commit this repository has"
        }
    }
    if ($DryRun) {
        Say "(dry run) would run the Linux $Name job (scripts/$Script in WSL, $Takes; not run in a dry run): $why"
        return
    }
    Say "running the Linux $Name job in WSL: $why"
    $drive = $Repo.Substring(0, 1).ToLower()
    $wslRepo = "/mnt/$drive" + ($Repo.Substring(2) -replace '\\', '/')
    $tree = "$(& $git rev-parse "$head^{tree}")".Trim()
    # A missing wsl.exe would end the script in the trap; it is one more "could not run".
    $code = -1
    if (Get-Command wsl -ErrorAction SilentlyContinue) {
        $out = & wsl -d FedoraLinux-44 -u root env "RUYA_CI_COMMIT=$head" "RUYA_CI_TREE=$tree" @Vars bash "$wslRepo/scripts/$Script" 2>&1 | Out-String
        $code = $LASTEXITCODE
        ($out -split "`n") | Where-Object { $_.Trim() -ne "" } | Select-Object -Last 15 | ForEach-Object { Write-Host "    $($_.TrimEnd())" }
    }
    if ($code -eq 10) { Stop-Push "the Linux $Name job ($Script) is red: fix it, CI would fail on GitHub" }
    if ($code -eq 0) { Say "Linux $Name job: PASSED"; return }
    $repair = switch ($code) {
        -1 { "install WSL (docs\dev-setup.md)" }
        3 { "wait for the image build to end" }
        5 { "wsl -d FedoraLinux-44 -u root dnf -y install podman" }
        6 { "wsl -d FedoraLinux-44 -u root --cd `"$wslRepo`" bash scripts/build.sh" }
        7 { "cd services; cargo fetch --locked" }
        default { "read the job's summary above" }
    }
    $again = "wsl -d FedoraLinux-44 -u root env $($Vars -join ' ') bash $wslRepo/scripts/$Script" -replace "env  bash", "bash"
    $script:notRun += "push-main: WARNING the Linux $Name job could not run (exit $code), CI on GitHub is the only check of it. Repair: $repair; then: $again"
    Write-Host $script:notRun[-1] -ForegroundColor Yellow
}
$script:notRun = @()

Invoke-LinuxJob "CI shell" "ci-shell-linux.sh" "last-green-linux.txt" @("shell/**", ".github/workflows/ci.yml", "scripts/ci-shell-linux.sh", "scripts/lib-podman-image.sh") `
    "shell/**, ci.yml, ci-shell-linux.sh, lib-podman-image.sh" "clean build, about 7-10 min, 20-40 with a rebuilt image"

# What the services' tests read is the `rust` part's inputs in test-parts.json, which lint-test-parts.ps1 keeps
# complete; without a readable map every change counts.
$map = Read-TestParts -Git $git -Tree $head
$inputs = if ($map -and $map.Parts.Contains("rust")) { @($map.Parts["rust"].Inputs) } else { @("**") }
$cargo = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE ".cargo" }
$cargo = "/mnt/" + $cargo.Substring(0, 1).ToLower() + ($cargo.Substring(2) -replace '\\', '/')
Invoke-LinuxJob "services" "ci-services-linux.sh" "last-green-linux-services.txt" `
    ($inputs + @(".github/workflows/ci.yml", "scripts/ci-services-linux.sh", "scripts/linux-bash.sh")) `
    "services/**, api/** and what else their tests read" "about 10 min" @("RUYA_CI_CARGO_HOME=$cargo")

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
# Last, so that it is not lost above the push: what did not run here.
$script:notRun | ForEach-Object { Write-Host $_ -ForegroundColor Yellow }
