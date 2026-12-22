# The lead's test gate after merging builder branches into main (docs/LEAD.md 4b step 6), without
# testing again what already passed on the same content. Run it on main, after the
# merge(s) and the `docs: ... done` commit, BEFORE removing the builder worktrees:
#   .\scripts\merge-gate.ps1 -Worktree D:\dev\RuyaOS-worktrees\RUY-n[,D:\dev\RuyaOS-worktrees\RUY-m]
# Several worktrees (a merge train): `-Worktree a,b` from PowerShell (`powershell -File ... -Worktree "a,b"` arrives as one string).
# The builder's `dev.ps1 test` wrote <worktree>\output\last-green-test.txt (commit, tree, time). Main's HEAD
# tree equal to a tested tree (a branch merged with nothing new on main, or brought up to date before its
# last test) proves the code: no test runs, and the marker is copied to main's output\ so push-main.ps1 can use it too.
# Otherwise `dev.ps1 test` runs. It leaves out each part (rust, qt, vmlint) that a green run under 24 hours old proves
# on the same inputs (ADR-061, lib-test-parts.ps1): the worktrees' records of green parts are merged into main's
# output\green-parts.json first. A record that cannot be read, in any of them, makes every part run.
# Exit 0 = green.
# A run made here counts only with exit code 0, the ALL GREEN line and the green marker it wrote for this HEAD
# (Get-RunGaps in green-marker.ps1, RUY-2051); a RED line names what was missing.
# -DryRun says which path it takes, which parts it would reuse and why the others run; it tests and writes nothing.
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
. (Join-Path $PSScriptRoot "lib-test-parts.ps1")      # with green-marker.ps1 and lib-host-lock.ps1 (Invoke-DevTest, RUY-1989)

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
    Say "no -Worktree given: dev.ps1 test is needed"
}
$records = Merge-PartRecords -Root $Repo -Worktrees $Worktree -Write:(-not $DryRun)
if ($records.Problem) { Say "no part can be reused: $($records.Problem)" }
$tree = "$(& $git rev-parse "$head^{tree}")".Trim()
if ($proof -and $proof.Mode) {
    # A later run (here, or in another worktree) may have ended red on this very tree.
    $red = @($records.Records | Where-Object { -not $_.Green -and $_.Tree -ceq $tree -and $_.Time -ge $proof.Time })
    if ($records.Problem) { $proof = [pscustomobject]@{ Mode = $null; Why = "nobody can tell whether a part ended red on this tree after the builder's run" }; Say $proof.Why }
    elseif ($red) { $proof = [pscustomobject]@{ Mode = $null; Why = "$($red[0].Part) did not end green on this tree $(Format-Age $red[0].Time), after the builder's run" }; Say $proof.Why }
}

if ($proof -and $proof.Mode) {
    if ($DryRun) {
        Say "(dry run) path: no test - $($proof.Mode): the builder's run covers this tree"
        exit 0
    }
    Copy-Item -LiteralPath $proof.Marker -Destination $marker -Force
    Say "GREEN: the test was skipped (the builder's green run covers this code)"
    exit 0
}

if ($DryRun) {
    Say "(dry run) path: dev.ps1 test - $(if ($proof) { $proof.Why } else { 'no builder run to reuse' })"
    $plan = Get-PartPlan -Root $Repo -Git $git -Tree $tree -Reads $records
    Format-PartPlan $plan | ForEach-Object { Say "(dry run) $_" }
    exit 0
}
Say "running dev.ps1 test"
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
($test -split "`n") | Where-Object { $_ -cmatch '^REUSED ' } | ForEach-Object { Say $_.Trim() }
Say "GREEN: dev.ps1 test ALL GREEN"
exit 0
