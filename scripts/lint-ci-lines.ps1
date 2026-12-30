# CI line drift lint (RUY-591): scripts/ci-shell-linux.sh reproduces CI's Fedora shell jobs, but its dnf
# package list and its cmake configure line are copied by hand from .github/workflows/ci.yml. This compares
# the package set (order-free), the cmake -D flags (order-free) and the generator (-G) of the two files and
# names every difference. It also holds scripts/ci-services-linux.sh to the `services` job (RUY-2192): every `run:`
# line of the job is the script's ci_test or one of its ci_not_here lines, and every one of those is a line of the job.
# And it holds the parts of the Qt Quick tests to GitHub's own count (RUY-2523): `--part` is made of strategy.job-index
# and strategy.job-total, because a number typed in the matrix can leave a part unrun with every job green.
# -SelfTest proves the comparisons refuse a drifted package, a drifted flag, a drifted services step and a typed part.
#
#   .\scripts\lint-ci-lines.ps1 [-SelfTest]
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot

function Get-CiLines([string]$text) {
    $dnf = $null; $cmake = $null
    foreach ($line in ($text -split "`n")) {
        if ($null -eq $dnf -and $line -match 'dnf -y install(?<rest>[^>|&]*)') { $dnf = $Matches['rest'] }
        if ($null -eq $cmake -and $line -match 'cmake -S (?<rest>[^>|&]*)') { $cmake = $Matches['rest'] }
    }
    $pkgs = @(); $flags = @(); $gen = ''
    if ($dnf) { $pkgs = @($dnf -split '\s+' | Where-Object { $_ -ne '' -and $_ -notlike '-*' }) }
    if ($cmake) {
        $flags = @($cmake -split '\s+' | Where-Object { $_ -like '-D*' })
        if ($cmake -match '-G\s+(\S+)') { $gen = $Matches[1] }
    }
    return [pscustomobject]@{ Found = ($null -ne $dnf -and $null -ne $cmake); Packages = $pkgs; Flags = $flags; Generator = $gen }
}

# Returns the list of differences between the two texts (empty = equal).
function Compare-CiLines([string]$ymlText, [string]$shText) {
    $y = Get-CiLines $ymlText; $s = Get-CiLines $shText
    $diff = New-Object System.Collections.Generic.List[string]
    if (-not $y.Found) { $diff.Add("ci.yml: no 'dnf -y install' line or no 'cmake -S' line found") }
    if (-not $s.Found) { $diff.Add("ci-shell-linux.sh: no 'dnf -y install' line or no 'cmake -S' line found") }
    if ($diff.Count -gt 0) { return $diff }
    foreach ($p in $y.Packages) { if ($s.Packages -notcontains $p) { $diff.Add("package '$p' is in ci.yml but not in ci-shell-linux.sh") } }
    foreach ($p in $s.Packages) { if ($y.Packages -notcontains $p) { $diff.Add("package '$p' is in ci-shell-linux.sh but not in ci.yml") } }
    foreach ($f in $y.Flags) { if ($s.Flags -notcontains $f) { $diff.Add("cmake flag '$f' is in ci.yml but not in ci-shell-linux.sh") } }
    foreach ($f in $s.Flags) { if ($y.Flags -notcontains $f) { $diff.Add("cmake flag '$f' is in ci-shell-linux.sh but not in ci.yml") } }
    if ($y.Generator -ne $s.Generator) { $diff.Add("cmake generator differs: ci.yml '$($y.Generator)', ci-shell-linux.sh '$($s.Generator)'") }
    return $diff
}

# The `run:` commands of ci.yml's services job, the lines of a block (`run: |`) one by one.
function Get-ServicesRuns([string]$text) {
    $in = $false; $block = -1
    foreach ($line in ($text -split "\r?\n")) {
        if ($line -match '^  (\S.*):\s*$') { $in = ($Matches[1] -ceq 'services'); $block = -1; continue }
        if (-not $in -or -not $line.Trim()) { continue }
        $indent = $line.Length - $line.TrimStart().Length
        if ($block -ge 0 -and $indent -gt $block) { $line.Trim(); continue }
        $block = -1
        if ($line -match '^(?<lead>\s*(?:- )?)run:\s*(?<cmd>\S.*?)\s*$') {
            $lead = $Matches['lead'].Length; $cmd = $Matches['cmd']
            if ($cmd -match '^[|>][+-]?$') { $block = $lead } else { $cmd }
        }
    }
}

# Returns the list of differences between the services job and the script's two lists (empty = equal).
function Compare-ServicesLines([string]$ymlText, [string]$shText) {
    $job = @(Get-ServicesRuns $ymlText)
    $here = @()
    if ($shText -match "(?m)^ci_test='([^']+)'") { $here += $Matches[1] }
    if ($shText -match '(?ms)^ci_not_here=\((.*?)^\)') { $here += @([regex]::Matches($Matches[1], "(?m)^\s*'([^']+)'") | ForEach-Object { $_.Groups[1].Value }) }
    if ($job.Count -eq 0) { return "ci.yml: no 'run:' line in the services job" }
    if ($here.Count -eq 0) { return "ci-services-linux.sh: no ci_test or ci_not_here line" }
    foreach ($c in $job) { if ($here -cnotcontains $c) { "the services job's '$c' is not in ci-services-linux.sh (ci_test or ci_not_here)" } }
    foreach ($c in $here) { if ($job -cnotcontains $c) { "ci-services-linux.sh has '$c', which the services job does not run" } }
}

# Returns what is wrong with the `--part` of ci.yml's run-qml-tests.sh calls (empty = nothing).
function Test-PartLines([string]$ymlText) {
    $calls = @($ymlText -split "\r?\n" | Where-Object { $_ -notmatch '^\s*#' -and $_ -match 'run-qml-tests\.sh\s' })
    if ($calls.Count -eq 0) { return "ci.yml: no run-qml-tests.sh call found" }
    foreach ($c in $calls) {
        if (-not $c.Contains('run-qml-tests.sh --part $((${{ strategy.job-index }} + 1))/${{ strategy.job-total }} ')) {
            "ci.yml: --part must be `$((`${{ strategy.job-index }} + 1))/`${{ strategy.job-total }}, or a part can stay unrun: $($c.Trim())"
        }
    }
}

if ($SelfTest) {
    $base = "run: dnf -y install --setopt=install_weak_deps=False cmake ninja-build gcc-c++ gawk`nrun: cmake -S shell -B shell/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DRUYA_COMPOSITOR=ON && cmake --build shell/build`n"
    $reordered = "dnf -y install --setopt=install_weak_deps=False gawk gcc-c++ ninja-build cmake >/logs/dnf.log 2>&1`ncmake -S shell -B shell/build -DRUYA_COMPOSITOR=ON -G Ninja -DCMAKE_BUILD_TYPE=Release >/logs/build.log 2>&1`n"
    $pkgDrift = $reordered.Replace(" gawk", " gawk findutils")
    $flagDrift = $reordered.Replace("-DRUYA_COMPOSITOR=ON", "-DRUYA_COMPOSITOR=OFF")
    $genDrift = $reordered.Replace("-G Ninja", "-G Unix")
    $ok = $true
    $cases = @(
        @{ Name = "equal (order-free)"; Text = $reordered; Expect = 0 },
        @{ Name = "one drifted package"; Text = $pkgDrift; Expect = 1 },
        @{ Name = "one drifted flag"; Text = $flagDrift; Expect = 2 },
        @{ Name = "drifted generator"; Text = $genDrift; Expect = 1 },
        @{ Name = "no lines at all"; Text = "echo nothing`n"; Expect = 1 }
    )
    foreach ($c in $cases) {
        $d = @(Compare-CiLines $base $c.Text)
        $pass = ($d.Count -eq $c.Expect)
        if (-not $pass) { $ok = $false }
        Write-Host ("    self-test {0}: {1} ({2} difference(s))" -f $c.Name, $(if ($pass) { "ok" } else { "WRONG" }), $d.Count)
    }
    $job = "jobs:`n  lint:`n    steps:`n      - run: cargo lint-only`n  services:`n    steps:`n      - run: rustup toolchain install`n      - name: x`n        run: |`n          one --a`n          two && three`n      - run: cargo test --x`n  shell:`n    steps:`n      - run: cargo shell-only`n"
    $script = "ci_test='cargo test --x'`nci_not_here=(`n    'rustup toolchain install'  # why`n    'one --a'  # why`n    'two && three'`n)`n"
    $cases = @(
        @{ Name = "services job, equal"; Yml = $job; Sh = $script; Expect = 0 },
        @{ Name = "services job, a drifted test flag"; Yml = $job.Replace("cargo test --x", "cargo test --x --y"); Sh = $script; Expect = 2 },
        @{ Name = "services job, a new step in a block"; Yml = $job.Replace("one --a", "one --a`n          new"); Sh = $script; Expect = 1 },
        @{ Name = "services job, a step that is gone"; Yml = $job.Replace("      - run: rustup toolchain install`n", ""); Sh = $script; Expect = 1 },
        @{ Name = "services job, no lines"; Yml = "jobs:`n"; Sh = $script; Expect = 1 }
    )
    foreach ($c in $cases) {
        $d = @(Compare-ServicesLines $c.Yml $c.Sh)
        $pass = ($d.Count -eq $c.Expect)
        if (-not $pass) { $ok = $false }
        Write-Host ("    self-test {0}: {1} ({2} difference(s))" -f $c.Name, $(if ($pass) { "ok" } else { "WRONG" }), $d.Count)
    }
    $call = '          bash scripts/run-qml-tests.sh --part $((${{ strategy.job-index }} + 1))/${{ strategy.job-total }} program 3 logs'
    $cases = @(
        @{ Name = "test parts, counted by GitHub"; Yml = "# run-qml-tests.sh does it`n$call`n"; Expect = 0 },
        @{ Name = "test parts, k from the matrix"; Yml = $call.Replace('$((${{ strategy.job-index }} + 1))', '${{ matrix.part }}'); Expect = 1 },
        @{ Name = "test parts, n typed"; Yml = $call.Replace('${{ strategy.job-total }}', '3'); Expect = 1 },
        @{ Name = "test parts, k from 0"; Yml = $call.Replace(' + 1', ''); Expect = 1 },
        @{ Name = "test parts, no call"; Yml = "jobs:`n"; Expect = 1 }
    )
    foreach ($c in $cases) {
        $d = @(Test-PartLines $c.Yml)
        $pass = ($d.Count -eq $c.Expect)
        if (-not $pass) { $ok = $false }
        Write-Host ("    self-test {0}: {1} ({2} difference(s))" -f $c.Name, $(if ($pass) { "ok" } else { "WRONG" }), $d.Count)
    }
    if (-not $ok) { exit 1 }
    exit 0
}

$yml = [IO.File]::ReadAllText((Join-Path $Root ".github\workflows\ci.yml"))
$sh = [IO.File]::ReadAllText((Join-Path $Root "scripts\ci-shell-linux.sh"))
$services = [IO.File]::ReadAllText((Join-Path $Root "scripts/ci-services-linux.sh"))
$diff = @(Compare-CiLines $yml $sh) + @(Compare-ServicesLines $yml $services) + @(Test-PartLines $yml)
if ($diff.Count -gt 0) {
    foreach ($d in $diff) { Write-Host "    $d" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    ci lines: ok"
exit 0
