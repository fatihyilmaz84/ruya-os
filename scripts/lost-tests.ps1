# Lists every test that exists at BASE but no longer at HEAD (a deleted or renamed test), so a
# review sees it without counting by hand (T-147 round 1 lost nine Home tests silently, lead-9).
# Qt Quick tests: `function test_*` in the tests\ folders of the shell, the kit (shell/kit) and the apps, keyed by
# file. C++ QtTest: the `void name()` of a `private slots:` block in the same folders' *.cpp (not init/cleanup). Rust:
# the name of each function after a #[test] or #[tokio::test] line in services/**/*.rs, keyed by file.
# A test whose name turns up as a new one elsewhere (another file or crate, or QML test_x as a C++ slot x) has
# moved: it is listed, one new test for one lost one, and is not lost (RUY-2337). A new test of the same name may be
# unrelated, so the last line then counts them: `lost-tests: none lost, N moved (check each)`.
# Replaces lost-tests.sh (RUY-592): that one started a `git show` per file per ref and could loop forever
# on `sig_send` in Git Bash. This one makes two `git grep` calls per ref (plus one merge-base), each under a
# timeout; a hang is reported and ends with exit 2.
# Usage: .\scripts\lost-tests.ps1 [BASE] [HEAD]   (default: the merge base with main, and HEAD)
# -SelfTest: proves the rules above on a repository of its own (dev.ps1's self-checks run it).
# Exit 0: nothing lost. Exit 1: the lost tests are printed; a rename or a deliberate removal must
# then be named in the task's Outcome (root CLAUDE.md: no test is deleted to get green).
# Exit 2: a git call failed or timed out.
param(
    [string]$Base = "",
    [string]$Head = "HEAD",
    [int]$TimeoutSec = 120,
    [string]$Repo = "",     # self-test only: another repository
    [switch]$SelfTest
)

if (-not $Repo) { $Repo = Split-Path -Parent $PSScriptRoot }

function Test-LostTestsRules {
    $git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
    if (-not (Test-Path $git)) { $git = "git" }
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-losttests-" + [guid]::NewGuid().ToString("N"))
    $write = {
        param([string]$File, [string]$Text)
        $path = Join-Path $fx $File
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
        [IO.File]::WriteAllText($path, $Text)
    }
    $commit = {
        & $git -C $fx -c core.autocrlf=false -c core.safecrlf=false add -A
        & $git -C $fx -c user.name=check -c user.email=check@example.org commit -q -m step
        "$(& $git -C $fx rev-parse HEAD)".Trim()
    }
    $slots = { param($Names) "class T : public QObject`n{`nprivate slots:`n" + (@($Names | ForEach-Object { "    void $_()`n    {`n    }`n" }) -join "") + "};`n" }
    $rust = { param($Names) @($Names | ForEach-Object { "#[test]`nfn $_() {}`n" }) -join "" }
    try {
        New-Item -ItemType Directory -Force -Path $fx | Out-Null
        & $git -C $fx init -q
        & $write "shell/tests/tst_a.qml" "function test_stays() {}`nfunction test_goes_to_cpp() {}`nfunction test_gone_qml() {}`n"
        & $write "shell/kit/tests/tst_k.cpp" ((& $slots @("initTestCase", "slot_stays", "slot_goes")) + "class Other`n{`npublic:`n    void not_a_test()`n};`n")
        & $write "shell/kit/platform/tests/tst_p.qml" "function test_gone_kit() {}`n"
        & $write "apps/x/tests/tst_x.qml" "function test_gone_app() {}`n"
        & $write "services/one/src/lib.rs" (& $rust @("moves_crate", "gone_rust", "twice"))
        & $write "services/two/src/lib.rs" (& $rust @("twice"))
        $base = & $commit
        & $write "shell/tests/tst_a.qml" "function test_stays() {}`n"
        & $write "shell/kit/tests/tst_k.cpp" (& $slots @("slot_stays", "goes_to_cpp"))
        Remove-Item -Recurse -Force (Join-Path $fx "shell/kit/platform"), (Join-Path $fx "apps"), (Join-Path $fx "services")
        # moves_crate goes to another crate; one `twice` of the two is left, in a new file: the other is lost.
        & $write "services/three/src/lib.rs" (& $rust @("moves_crate", "twice"))
        $head = & $commit
        $said = @(& powershell.exe -NoProfile -File $PSCommandPath $base $head -Repo $fx | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
        $at = @($said -match "test\(s\) at .* are gone")
        $lost = @(if ($at) { $said[([array]::IndexOf($said, $at[0]) + 1)..($said.Count - 1)] | ForEach-Object { $_.Trim() } })
        $want = @("apps/x/tests/tst_x.qml:test_gone_app", "services/two/src/lib.rs:twice", "shell/kit/platform/tests/tst_p.qml:test_gone_kit",
            "shell/kit/tests/tst_k.cpp:slot_goes", "shell/tests/tst_a.qml:test_gone_qml", "services/one/src/lib.rs:gone_rust")
        $moved = @($said -match '^\s+moved: ')
        $problems = @()
        if ($code -ne 1) { $problems += "exit $code, want 1" }
        if ((@($lost | Sort-Object) -join ",") -ne (@($want | Sort-Object) -join ",")) { $problems += "lost: $($lost -join ', ')" }
        if ($moved.Count -ne 3 -or -not ($moved -match 'tst_a\.qml:test_goes_to_cpp -> shell/kit/tests/tst_k\.cpp:goes_to_cpp') -or
            -not ($moved -match 'services/one/src/lib\.rs:moves_crate -> services/three/src/lib\.rs:moves_crate')) { $problems += "moved: $($moved -join ', ')" }
        $said = @(& powershell.exe -NoProfile -File $PSCommandPath $head $head -Repo $fx | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0 -or $said[-1] -notmatch '^lost-tests: none \(') { $problems += "nothing changed: $($said -join ' ')" }
        # Moves and nothing lost: the last line, the one that is read, says so too.
        & $write "services/four/src/lib.rs" (& $rust @("moves_crate", "twice"))
        Remove-Item -Recurse -Force (Join-Path $fx "services/three")
        $said = @(& powershell.exe -NoProfile -File $PSCommandPath $head (& $commit) -Repo $fx | ForEach-Object { "$_" })
        if ($LASTEXITCODE -ne 0 -or $said[-1] -notmatch '^lost-tests: none lost, 2 moved \(check each\) \(') { $problems += "only moves: $($said -join ' ')" }
        return $problems
    } finally { Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue }
}

if ($SelfTest) {
    $problems = @(Test-LostTestsRules)
    if ($problems) { $problems | ForEach-Object { Write-Host "    lost-tests self-test: $_" }; exit 1 }
    Write-Host "lost-tests self-test: ok"
    exit 0
}
$script:deadline = (Get-Date).AddSeconds($TimeoutSec)

# Runs git with the remaining time budget; returns @{ Code; Out }. Exit 2 on a timeout.
function Invoke-Git([string[]]$GitArgs) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = "git"
    $psi.WorkingDirectory = $Repo
    $psi.Arguments = (($GitArgs | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' ')
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $left = [int][Math]::Max(1000, ($script:deadline - (Get-Date)).TotalMilliseconds)
    if (-not $p.WaitForExit($left)) {
        try { $p.Kill() } catch {}
        Write-Host "lost-tests: git $($GitArgs -join ' ') did not finish within $TimeoutSec s (hang); no result"
        exit 2
    }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
}

function Get-Tests([string]$Ref) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    $prefix = "$Ref`:"
    # Qt Quick: one line per `function test_x`, "ref:file:line:text". `*` in a pathspec also matches `/`.
    $r = Invoke-Git @("grep", "-I", "--no-color", "-n", "-E", "function test_[A-Za-z0-9_]+", $Ref, "--", "shell/tests/*.qml", "shell/kit/*tests/*.qml", "apps/*tests/*.qml")
    if ($r.Code -gt 1) { Write-Host "lost-tests: git grep failed for ${Ref}: $($r.Err.Trim())"; exit 2 }
    foreach ($line in ($r.Out -split "`n")) {
        if (-not $line.StartsWith($prefix)) { continue }
        $rest = $line.Substring($prefix.Length)
        if ($rest -match '^(.+?\.qml):\d+:(.*)$') {
            $file = $Matches[1]
            foreach ($m in [regex]::Matches($Matches[2], 'function (test_[A-Za-z0-9_]+)')) { [void]$set.Add("${file}:$($m.Groups[1].Value)") }
        }
    }
    # C++ QtTest: the functions of a `private slots:` block, which another access line or the class's `};` ends.
    $r = Invoke-Git @("grep", "-I", "--no-color", "-n", "-E", "^[[:space:]]*(public|protected|private|signals|Q_SIGNALS)([[:space:]]+(slots|Q_SLOTS))?[[:space:]]*:|^};|^    void [A-Za-z0-9_]+\(\)",
        $Ref, "--", "shell/tests/*.cpp", "shell/kit/*tests/*.cpp", "apps/*tests/*.cpp")
    if ($r.Code -gt 1) { Write-Host "lost-tests: git grep failed for ${Ref}: $($r.Err.Trim())"; exit 2 }
    $inSlots = $false
    $curFile = ""
    foreach ($line in ($r.Out -split "`n")) {
        if (-not $line.StartsWith($prefix)) { continue }
        if ($line.TrimEnd("`r").Substring($prefix.Length) -notmatch '^(.+?\.cpp):\d+:(.*)$') { continue }
        $file = $Matches[1]; $text = $Matches[2]
        if ($file -ne $curFile) { $inSlots = $false; $curFile = $file }
        if ($text -cmatch '^    void ([A-Za-z0-9_]+)\(\)') {
            if ($inSlots -and $Matches[1] -cnotmatch '^(init|cleanup)(TestCase)?$') { [void]$set.Add("${file}:$($Matches[1])") }
        } else { $inSlots = $text -cmatch '^\s*private\s+(slots|Q_SLOTS)\s*:' }
    }
    # Rust: the first `fn name` in the three lines after a #[test] / #[tokio::test] line.
    $r = Invoke-Git @("grep", "-I", "--no-color", "-n", "-A3", "-E", "#\[(tokio::)?test", $Ref, "--", "services/*.rs")
    if ($r.Code -gt 1) { Write-Host "lost-tests: git grep failed for ${Ref}: $($r.Err.Trim())"; exit 2 }
    $want = $false
    $curFile = ""
    foreach ($line in ($r.Out -split "`n")) {
        if ($line.StartsWith('--')) { $want = $false; continue }
        if (-not $line.StartsWith($prefix)) { continue }
        $rest = $line.TrimEnd("`r").Substring($prefix.Length)
        if ($rest -notmatch '^(.+?\.rs)([:-])\d+[:-](.*)$') { continue }
        $file = $Matches[1]; $isMatch = ($Matches[2] -eq ':'); $text = $Matches[3]
        if ($file -ne $curFile) { $want = $false; $curFile = $file }
        if ($isMatch -and $text -match '#\[(tokio::)?test') { $want = $true; continue }
        if ($want -and $text -match '\bfn ([A-Za-z0-9_]+)') {
            [void]$set.Add("${file}:$($Matches[1])"); $want = $false
        }
    }
    return $set
}

if (-not $Base) {
    $r = Invoke-Git @("merge-base", "main", $Head)
    if ($r.Code -ne 0) { Write-Host "lost-tests: no merge base of main and ${Head}: $($r.Err.Trim())"; exit 2 }
    $Base = $r.Out.Trim()
}

$before = Get-Tests $Base
$after = Get-Tests $Head
# The new tests by name, each there to take the place of one lost test of that name (`test_` or not).
$new = @{}
foreach ($key in ($after | Where-Object { -not $before.Contains($_) } | Sort-Object)) {
    $name = ($key -replace '^.*:', '') -creplace '^test_', ''
    if (-not $new.ContainsKey($name)) { $new[$name] = New-Object System.Collections.Queue }
    $new[$name].Enqueue($key)
}
$lost = @()
$movedCount = 0
foreach ($key in ($before | Where-Object { -not $after.Contains($_) } | Sort-Object)) {
    $name = ($key -replace '^.*:', '') -creplace '^test_', ''
    if ($new.ContainsKey($name) -and $new[$name].Count -gt 0) { Write-Host "  moved: $key -> $($new[$name].Dequeue())"; $movedCount++ }
    else { $lost += $key }
}
if ($lost.Count -eq 0) {
    $verdict = if ($movedCount) { "none lost, $movedCount moved (check each)" } else { "none" }
    Write-Host "lost-tests: $verdict ($Base..$Head)"
    exit 0
}
Write-Host "lost-tests: $($lost.Count) test(s) at $Base are gone at ${Head}:"
$lost | ForEach-Object { Write-Host "  $_" }
exit 1
