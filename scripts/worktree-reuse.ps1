# SPIKE (RUY-1604, lead-76): reuse a lane's worktree for its next ticket instead of removing it
# (worktree-done.ps1) and making a fresh one. A fresh worktree builds everything cold (the RUY-1586 audit
# measured a full `test` at 3139 s cold against 1607 s warm); a reused one keeps shell\build-win, the kit
# and app builds and services\target, which CMake and cargo update incrementally.
#   .\scripts\worktree-reuse.ps1 -Worktree D:\dev\RuyaOS-worktrees\lane-1 -Branch t/RUY-1410-rm2a-game-page
#   .\scripts\worktree-reuse.ps1 -SelfTest    # on a throwaway repository under output\ (dev.ps1 docs runs it)
# Same refusals as worktree-done.ps1: not under the worktrees folder (so never the main checkout), not a
# registered worktree, uncommitted changes, or a HEAD that is not in main. Then it starts -Branch from main in
# that worktree and deletes the merged branch. It never runs `git clean -x`: build folders outside output\ stay.
#
# output\ (RUY-2346: a builder started the last ticket's output\reverts.ps1, which changed a source file):
#   - When -Branch names the same ticket (RUY-<n>) as the branch before it, everything stays.
#   - Else everything in output\ moves to RuyaOS-cleared\<worktree>\<yyyyMMdd-HHmmss>-<old branch>\ beside the
#     main checkout: scripts, logs, patches, message files, shots and their review copies, the green markers.
#     Only what $KeepInOutput names stays, and any junction or link (never followed; output\ itself as a link
#     is left alone). Moved, not deleted: a later run of this script removes such a folder after $KeepDays days.
# Git runs as Git for Windows (devkitPro's git writes /d/... paths the other git cannot read, T-163).
param(
    [Parameter(Mandatory, ParameterSetName = "Reuse")][string]$Worktree,
    [Parameter(Mandatory, ParameterSetName = "Reuse")][string]$Branch,
    [Parameter(Mandatory, ParameterSetName = "SelfTest")][switch]$SelfTest
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }

$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
$Root = Join-Path (Split-Path -Parent $Repo) "RuyaOS-worktrees"
$Cleared = Join-Path (Split-Path -Parent $Repo) "RuyaOS-cleared"
$KeepDays = 7
# What stays in output\ for the next ticket: what an image build or a VM run reads and is slow to make again
# (VM disks, the ISO, the first-party Flatpak repository and its key, the VM sample builds), and the record of a
# killed revert check, which makes dev.ps1 and the commit hook refuse until it is restored.
$KeepInOutput = @("qcow2", "bootiso", "flatpak-repo", "flatpak-repo.key", "play-vm", "sample-vm",
    "revert-check-pending.json", "revert-check-pending.json.original")
$git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $git)) { $git = "git" }
. (Join-Path $PSScriptRoot "lib-links.ps1")

function Say([string]$Text) { Write-Host "worktree-reuse: $Text" }
function Test-Link($Item) { return [bool]($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) }
# "RUY-<n>" of a ticket branch t/RUY-<n>..., else "".
function Get-Ticket([string]$Name) { if ($Name -match '^t/(RUY-\d+)') { return $Matches[1] }; return "" }

# Removes the dated folders that are older than $KeepDays days, by the date in their name.
function Remove-OldCleared {
    foreach ($lane in @(Get-ChildItem -LiteralPath $Cleared -Directory -Force -ErrorAction SilentlyContinue | Where-Object { -not (Test-Link $_) })) {
        foreach ($d in @(Get-ChildItem -LiteralPath $lane.FullName -Directory -Force | Where-Object { -not (Test-Link $_) })) {
            $at = [datetime]::MinValue
            if ($d.Name -notmatch '^(\d{8}-\d{6})-' -or -not [datetime]::TryParseExact($Matches[1], "yyyyMMdd-HHmmss", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at)) { continue }
            if ($at -ge (Get-Date).AddDays(-$KeepDays)) { continue }
            $null = Remove-Links $d.FullName
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $d.FullName) { Say "could not remove all of $($d.FullName)" } else { Say "removed $($d.FullName) (older than $KeepDays days)" }
        }
        if (-not @(Get-ChildItem -LiteralPath $lane.FullName -Force)) { [IO.Directory]::Delete($lane.FullName, $false) }
    }
}

# Moves what the last ticket left in <worktree>\output (the header's rule). $false when something could not move.
function Move-Leftovers([string]$Wt, [string]$OldBranch) {
    $output = Get-Item -LiteralPath (Join-Path $Wt "output") -Force -ErrorAction SilentlyContinue
    if (-not $output) { return $true }
    if (Test-Link $output) { Say "output\ is a link: left alone"; return $true }
    $items = @(Get-ChildItem -LiteralPath $output.FullName -Force | Where-Object { $KeepInOutput -notcontains $_.Name -and -not (Test-Link $_) })
    if (-not $items) { return $true }
    $leaf = if ($OldBranch -eq "HEAD") { "detached" } else { $OldBranch -replace '^.*/', '' }
    $to = Join-Path (Join-Path $Cleared (Split-Path -Leaf $Wt)) ("{0}-{1}" -f (Get-Date -Format "yyyyMMdd-HHmmss"), $leaf)
    $null = New-Item -ItemType Directory -Force -Path $to
    $moved = @(); $stuck = @()
    foreach ($i in $items) {
        # A rename (same drive): a folder moves with whatever links it holds, none is followed.
        $target = Join-Path $to $i.Name
        try {
            if ($i.PSIsContainer) { [IO.Directory]::Move($i.FullName, $target) } else { [IO.File]::Move($i.FullName, $target) }
            $moved += "output\$($i.Name)$(if ($i.PSIsContainer) { '\' })"
        } catch { $stuck += "output\$($i.Name): $($_.Exception.InnerException.Message)" }
    }
    if ($moved) { Say "moved $($moved.Count) from output\ to ${to}: $($moved -join ', ')" }
    foreach ($s in $stuck) { Say "could not move $s" }
    return (-not $stuck)
}

# The script itself, copied into a throwaway repository with worktrees beside it, so that its folders
# (RuyaOS-worktrees, RuyaOS-cleared) are the fixture's too.
function Test-Self {
    $fx = Join-Path $Repo "output\worktree-reuse-check"
    if (Test-Path -LiteralPath $fx) { $null = Remove-Links $fx; Remove-Item -LiteralPath $fx -Recurse -Force }
    $main = Join-Path $fx "repo"; $wt = Join-Path $fx "RuyaOS-worktrees\lane"; $outside = Join-Path $fx "outside"
    $dated = Join-Path $fx "RuyaOS-cleared"
    $script:problems = @()
    function Set-File([string]$Path) {
        $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path)
        [IO.File]::WriteAllText($Path, "x")
    }
    function Set-Junction([string]$Path, [string]$To) { $null = New-Item -ItemType Junction -Path $Path -Target $To }
    function Invoke-Reuse([string]$Tree, [string]$New) {
        $said = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $main "scripts\worktree-reuse.ps1") -Worktree $Tree -Branch $New | Out-String -Width 4096
        return [pscustomobject]@{ Code = $LASTEXITCODE; Said = $said }
    }
    function Assert-Paths([string]$Case, [string]$Base, [string[]]$There, [string[]]$Gone = @()) {
        foreach ($p in $There) { if (-not (Test-Path -LiteralPath (Join-Path $Base $p))) { $script:problems += "${Case}: $p is gone" } }
        foreach ($p in $Gone) { if (Test-Path -LiteralPath (Join-Path $Base $p)) { $script:problems += "${Case}: $p is still there" } }
    }

    $null = New-Item -ItemType Directory -Force -Path (Join-Path $main "scripts")
    foreach ($s in "worktree-reuse.ps1", "lib-links.ps1") { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $s) -Destination (Join-Path $main "scripts") }
    [IO.File]::WriteAllText((Join-Path $main ".gitignore"), "output/`n")
    & $git -C $main init -q -b main
    & $git -C $main config core.autocrlf false
    & $git -C $main add -A
    & $git -C $main -c user.name=check -c user.email=check@example.org commit -q -m fixture
    & $git -C $main worktree add -q -b t/RUY-1-first $wt main

    $loose = @("output\reverts.ps1", "output\last-green-test.txt", "output\shell-shots\review\a.png", "output\r1\notes.txt")
    $kept = @("output\qcow2\disk.qcow2", "output\flatpak-repo.key", "output\revert-check-pending.json")
    foreach ($p in $loose + $kept) { Set-File (Join-Path $wt $p) }
    Set-File (Join-Path $outside "target.txt")
    Set-Junction (Join-Path $wt "output\linked") $outside
    Set-Junction (Join-Path $wt "output\r1\linked") $outside
    Set-File (Join-Path $main "output\lead.ps1")
    # A dated folder past its age (holding a link), and a folder that is not one of this script's.
    Set-File (Join-Path $dated "other\20000101-000000-RUY-0\x.ps1")
    Set-Junction (Join-Path $dated "other\20000101-000000-RUY-0\linked") $outside
    Set-File (Join-Path $dated "keep\by-hand\x.txt")

    $r = Invoke-Reuse $main "t/RUY-2-main"
    if ($r.Code -ne 1) { $script:problems += "the main checkout: exit $($r.Code): $($r.Said)" }
    Assert-Paths "the main checkout" $main @("output\lead.ps1")

    $r = Invoke-Reuse $wt "t/RUY-1-again"
    if ($r.Code -ne 0) { $script:problems += "same ticket: exit $($r.Code): $($r.Said)" }
    Assert-Paths "same ticket" $wt ($loose + $kept)

    # A file another program holds cannot move: the branch stays, so the same call can run again.
    $held = [IO.File]::Open((Join-Path $wt "output\reverts.ps1"), "Open", "Read", "None")
    try { $r = Invoke-Reuse $wt "t/RUY-2-next" } finally { $held.Dispose() }
    $on = "$(& $git -C $wt rev-parse --abbrev-ref HEAD)".Trim()
    if ($r.Code -ne 1 -or $on -ne "t/RUY-1-again" -or $r.Said -notmatch 'could not move output\\reverts\.ps1') { $script:problems += "a held file: exit $($r.Code) on ${on}: $($r.Said)" }

    $r = Invoke-Reuse $wt "t/RUY-2-next"
    if ($r.Code -ne 0) { $script:problems += "next ticket: exit $($r.Code): $($r.Said)" }
    Assert-Paths "next ticket" $wt ($kept + "output\linked") @("output\reverts.ps1", "output\last-green-test.txt", "output\shell-shots", "output\r1")
    if ($r.Said -notmatch 'moved \d+ from output\\ to ') { $script:problems += "next ticket: what it cleared is not printed: $($r.Said)" }
    $there = @(Get-ChildItem -LiteralPath (Join-Path $dated "lane") -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    foreach ($n in "reverts.ps1", "a.png", "notes.txt") { if ($there -notcontains $n) { $script:problems += "next ticket: $n is in no dated folder" } }
    Assert-Paths "old folders" $dated @("keep\by-hand\x.txt") @("other")
    Assert-Paths "links" $outside @("target.txt")

    $null = Remove-Links (Join-Path $wt "output")
    Remove-Item -LiteralPath (Join-Path $wt "output") -Recurse -Force
    Set-File (Join-Path $outside "output\other.ps1")
    Set-Junction (Join-Path $wt "output") (Join-Path $outside "output")
    $r = Invoke-Reuse $wt "t/RUY-3-linked"
    if ($r.Code -ne 0) { $script:problems += "output as a link: exit $($r.Code): $($r.Said)" }
    Assert-Paths "output as a link" $outside @("output\other.ps1")

    # Remove-Links itself: a read-only link and one in a folder below go, what they point to stays.
    $links = Join-Path $fx "links"
    Set-File (Join-Path $links "deep\own.txt")
    Set-Junction (Join-Path $links "read-only") $outside
    [IO.File]::SetAttributes((Join-Path $links "read-only"), [IO.FileAttributes]::ReadOnly)
    Set-Junction (Join-Path $links "deep\linked") $outside
    $gone = @(Remove-Links $links)
    if ($gone.Count -ne 2) { $script:problems += "Remove-Links: removed '$gone', want the two links" }
    Assert-Paths "Remove-Links" $links @("deep\own.txt") @("read-only", "deep\linked")
    Assert-Paths "Remove-Links" $outside @("target.txt", "output\other.ps1")

    if ($script:problems) {
        Say "self-test FAILED:"
        $script:problems | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
        return $false
    }
    $null = Remove-Links $fx
    Remove-Item -LiteralPath $fx -Recurse -Force
    Say "self-test OK"
    return $true
}

if ($SelfTest) { if (Test-Self) { exit 0 }; exit 1 }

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

Remove-OldCleared
$ticket = Get-Ticket $old
if ($ticket -and $ticket -eq (Get-Ticket $Branch)) { Say "same ticket ($ticket): output\ is kept" }
# Before the switch: when something cannot move, the branches are untouched and the same call can be run again.
elseif (-not (Move-Leftovers $wt $old)) { Say "FAIL: $wt stays on $old; close what holds the files and run this again"; exit 1 }

& $git -C $wt switch --create $Branch main
if ($LASTEXITCODE -ne 0) { Say "FAIL: git switch --create $Branch main"; exit 1 }
if ($old -and $old -ne "HEAD" -and $old -ne $Branch) { & $git -C $Repo branch -d $old | Out-Null; Say "deleted branch $old" }

Say "$wt is on $Branch at $((& $git -C $wt rev-parse --short HEAD).Trim()); build folders kept"
exit 0
