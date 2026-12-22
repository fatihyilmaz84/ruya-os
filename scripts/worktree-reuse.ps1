# SPIKE (RUY-1604, lead-76): reuse a lane's worktree for its next ticket instead of removing it
# (worktree-done.ps1) and making a fresh one. A fresh worktree builds everything cold (the RUY-1586 audit
# measured a full `test` at 3139 s cold against 1607 s warm); a reused one keeps shell\build-win, the kit
# and app builds and services\target, which CMake and cargo update incrementally.
#   .\scripts\worktree-reuse.ps1 -Worktree D:\dev\RuyaOS-worktrees\lane-1 -Branch t/RUY-1410-rm2a-game-page
# Same refusals as worktree-done.ps1: not under the worktrees folder, not a registered worktree, uncommitted
# changes, or a HEAD that is not in main. Then it starts -Branch from main in that worktree and deletes the
# merged branch. What it clears: the previous ticket's review artifacts (output\shell-shots\review, the green
# markers), which a reviewer would otherwise read as this ticket's. What it keeps: every git-ignored build
# folder. Never `git clean -x`.
# Git runs as Git for Windows (devkitPro's git writes /d/... paths the other git cannot read, T-163).
param([Parameter(Mandatory)][string]$Worktree, [Parameter(Mandatory)][string]$Branch)

$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
$Root = Join-Path (Split-Path -Parent $Repo) "RuyaOS-worktrees"
$git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $git)) { $git = "git" }

function Say([string]$Text) { Write-Host "worktree-reuse: $Text" }

$wt = [System.IO.Path]::GetFullPath($Worktree).TrimEnd('\')
if (-not $wt.StartsWith($Root + '\', [System.StringComparison]::OrdinalIgnoreCase)) { Say "FAIL: $wt is not under $Root"; exit 1 }
$registered = @(foreach ($line in (& $git -C $Repo worktree list --porcelain)) {
    if ($line -like "worktree *") { [System.IO.Path]::GetFullPath($line.Substring(9).Replace('/', '\')).TrimEnd('\') }
})
if ($registered -notcontains $wt) { Say "FAIL: $wt is not a registered worktree"; exit 1 }
if (& $git -C $wt status --porcelain) { Say "FAIL: $wt has uncommitted changes"; exit 1 }
$old = "$(& $git -C $wt rev-parse --abbrev-ref HEAD)".Trim()
$tip = "$(& $git -C $wt rev-parse HEAD)".Trim()
& $git -C $Repo merge-base --is-ancestor $tip main
if ($LASTEXITCODE -ne 0) { Say "FAIL: $old ($($tip.Substring(0, 8))) is not merged into main"; exit 1 }
& $git -C $Repo show-ref --verify --quiet "refs/heads/$Branch"
if ($LASTEXITCODE -eq 0) { Say "FAIL: branch $Branch already exists"; exit 1 }

& $git -C $wt switch --create $Branch main
if ($LASTEXITCODE -ne 0) { Say "FAIL: git switch --create $Branch main"; exit 1 }
if ($old -and $old -ne "HEAD" -and $old -ne $Branch) { & $git -C $Repo branch -d $old | Out-Null; Say "deleted branch $old" }

$review = Join-Path $wt "output\shell-shots\review"
if (Test-Path -LiteralPath $review) { Remove-Item -LiteralPath $review -Recurse -Force -ErrorAction SilentlyContinue; Say "cleared output\shell-shots\review" }
foreach ($m in "output\last-green-test.txt", "output\last-green-shots.txt", "output\green-parts.json", "output\green-parts.tmp") {
    $p = Join-Path $wt $m
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force; Say "removed $m" }
}
Say "$wt is on $Branch at $((& $git -C $wt rev-parse --short HEAD).Trim()); build folders kept"
exit 0
