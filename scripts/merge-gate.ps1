# The lead's test gate after merging builder branches into main (docs/LEAD.md 4b step 6), without
# re-running a full `dev.ps1 test` that already passed on the same content. Run it on main, after the
# merge(s) and the `docs: ... done` commit, BEFORE removing the builder worktrees:
#   .\scripts\merge-gate.ps1 -Worktree D:\dev\RuyaOS-worktrees\RUY-n[,D:\dev\RuyaOS-worktrees\RUY-m]
# Several worktrees: `-Worktree a,b` from PowerShell (`powershell -File ... -Worktree "a,b"` arrives as one string).
# The builder's `dev.ps1 test` wrote <worktree>\output\last-green-test.txt (commit, tree, time). Main's HEAD
# tree equal to a tested tree (a branch merged with nothing new on main, or brought up to date before its
# last test) proves the code: no test runs. A tree that differs only in docs\*.md runs `dev.ps1 docs`, unless a changed doc is an input of a part in scripts\test-parts.json (green-marker.ps1). The
# marker is copied to main's output\ so push-main.ps1 can use it too. Otherwise (no marker, older than 24 h,
# code differs) the full `dev.ps1 test` runs. Several worktrees (a merge train): reuse only when the merged
# tree equals one tested tree. Without -Worktree it runs the full test. Exit 0 = green.
# A run made here counts only with exit code 0, the ALL GREEN line and the green marker it wrote for this HEAD
# (Get-RunGaps in green-marker.ps1, RUY-2051); a RED line names what was missing.
# -DryRun says which path it takes and why, and runs nothing.
# Not Mandatory: a mandatory parameter left out under `powershell -NonInteractive` printed nothing
# and exited 0 without testing anything (lead-23).
param([string[]]$Worktree = @(), [switch]$DryRun)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }

$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
Set-Location $Repo
$git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $git)) { $git = "git" }
$dev = Join-Path $PSScriptRoot "dev.ps1"
$marker = Join-Path $Repo "output\last-green-test.txt"
. (Join-Path $PSScriptRoot "green-marker.ps1")
. (Join-Path $PSScriptRoot "lib-host-lock.ps1")      # Invoke-DevTest, $HostLockNotRunExit (RUY-1989)

function Say([string]$Text) { Write-Host "merge-gate: $Text" }

if ("$(& $git rev-parse --abbrev-ref HEAD)".Trim() -ne "main") { Say "FAIL: not on main"; exit 1 }
if (& $git status --porcelain) { Say "FAIL: the working tree is not clean"; exit 1 }
$head = "$(& $git rev-parse HEAD)".Trim()

if ($Worktree) {
    $markers = @($Worktree | ForEach-Object { Join-Path $_ "output\last-green-test.txt" })
    $proof = Select-GreenProof -Marker $markers -Head $head -Git $git
    Say "builder's run: $($proof.Why)"
} else {
    $proof = $null
    Say "no -Worktree given: the full dev.ps1 test is needed"
}

if ($proof -and $proof.Mode) {
    if ($DryRun) {
        Say "(dry run) path: $(if ($proof.Mode -eq 'docs') { 'dev.ps1 docs only' } else { 'no test' }) - $($proof.Mode): the builder's run covers this tree"
        exit 0
    }
    if ($proof.Mode -eq "docs") {
        $run = Invoke-DevTest $dev "docs"
        $gaps = @(Get-RunGaps -Run $run -Head $head -Git $git)
        if ($gaps) {
            ($run.Text -split "`n") | Select-String -Pattern "FAIL" | Select-Object -First 15 | ForEach-Object { Write-Host "    $_" }
            Say "RED: dev.ps1 docs, missing: $($gaps -join '; ')"
            exit 1
        }
        Say "dev.ps1 docs ALL GREEN"
    }
    Copy-Item -LiteralPath $proof.Marker -Destination $marker -Force
    Say "GREEN: the full test was skipped (the builder's green run covers this code)"
    exit 0
}

if ($DryRun) { Say "(dry run) path: the full dev.ps1 test - $(if ($proof) { $proof.Why } else { 'no builder run to reuse' })"; exit 0 }
Say "running the full dev.ps1 test"
$run = Invoke-DevTest $dev
$test = $run.Text
# The whole run is kept: a red step that prints no FAIL line (a lint, a build error) was lost before
# (lead-40), and the fixture tests print many "ok ... FAIL" lines that are not failures.
$log = Join-Path $Repo "output\merge-gate-test.log"
Set-Content -LiteralPath $log -Value $test -Encoding utf8
$totals = ($test -split "`n") | Select-String -Pattern "Totals:" | Select-Object -Last 1
if ($totals) { Say "$($totals.Line.Trim())" }
if ($run.NotRun) {
    Say "NOT RUN: dev.ps1 test ran nothing (its NOT RUN line says why); keep the merge and run the gate again (full log: $log)"
    exit $HostLockNotRunExit
}
$gaps = @(Get-RunGaps -Run $run -Marker $marker -Head $head -Git $git)
$moved = Get-RunMove -Run $run
if ($gaps -and $moved) {
    Say "NOT PROVEN: dev.ps1 test was green, but $moved, so it proves nothing about HEAD $($head.Substring(0, 10)). Nothing is red: keep the merge, leave the tree alone and run the gate again (full log: $log)"
    exit 1
}
if ($gaps) {
    ($test -split "`n") | Select-String -Pattern "FAIL|RED|error" |
        Where-Object { $_.Line -notmatch "^\s+ok\b" } |
        Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
    Say "RED: dev.ps1 test, missing: $($gaps -join '; ') (full log: $log; revert the merge and the docs commit, reopen the task)"
    exit 1
}
Say "GREEN: dev.ps1 test ALL GREEN"
exit 0
