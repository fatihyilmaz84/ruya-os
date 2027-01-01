# Stream rules lint (ADR-074 point 2, RUY-2535): the console's PipeWire and each profile's sound server drop the same
# properties from an app's stream. The list is written twice, because the sections and their matches differ. Each
# update-props block is read and they must name the same keys, every one with the value null:
#   - node.rules in pipewire.conf.d/50-ruya-streams.conf (the console);
#   - stream.rules in ruya-profile-pulse.conf (the profile's sound server).
# The console's list has exactly one match, an app's mark (pipewire.client.access = !null). A match by class would hit
# the console's own streams: without node.async they hear an output one quantum late.
# A list that is not found is a finding. -SelfTest proves each rule on a temporary tree.
#
#   .\scripts\lint-stream-rules.ps1 [-SelfTest] [-Dir <the folder with those two>]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$Dir = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
if (-not $Dir) { $Dir = Join-Path $PSScriptRoot "lasting-sound/pipewire" }

$Lists = @(
    @{ file = "pipewire.conf.d/50-ruya-streams.conf"; section = "node.rules" },
    @{ file = "ruya-profile-pulse.conf"; section = "stream.rules" })

# What stands in "section = [ ... ]", without comments; "" when there is no such section.
function Get-Section([string]$path, [string]$section) {
    $text = ([IO.File]::ReadAllText($path) -replace "`r", "") -replace '(?m)#.*$', ''
    return [regex]::Match($text, "(?ms)^$([regex]::Escape($section))\s*=\s*\[(.*?)^\]").Groups[1].Value
}

# The "key = value" lines of the section's one update-props block, or $null when there is no such list.
function Get-DropList([string]$path, [string]$section) {
    $blocks = [regex]::Matches((Get-Section $path $section), '(?s)update-props\s*=\s*\{(.*?)\}')
    if ($blocks.Count -ne 1) { return $null }
    $list = @{}
    foreach ($line in ($blocks[0].Groups[1].Value -split "`n")) {
        if (-not $line.Trim()) { continue }
        $key, $value = $line.Trim() -split '\s*=\s*', 2
        $list[$key] = "$value"
    }
    if ($list.Count -eq 0) { return $null }
    return $list
}

function Find-StreamRuleFindings([string]$dir) {
    $found = New-Object System.Collections.Generic.List[string]
    $read = @()
    foreach ($l in $Lists) {
        $list = Get-DropList (Join-Path $dir $l.file) $l.section
        if ($null -eq $list) { $found.Add("$($l.file): no list found: one update-props block under '$($l.section) = ['"); continue }
        foreach ($key in ($list.Keys | Sort-Object)) {
            if ($list[$key] -cne "null") { $found.Add("$($l.file): $key = $($list[$key]): every value of the list is null") }
        }
        $read += @{ file = $l.file; list = $list }
    }
    if ($read.Count -eq 2) {
        foreach ($pair in @(@(0, 1), @(1, 0))) {
            $have = $read[$pair[0]]; $other = $read[$pair[1]]
            foreach ($key in ($have.list.Keys | Sort-Object)) {
                if (-not $other.list.ContainsKey($key)) { $found.Add("$($other.file): $key is missing, $($have.file) drops it") }
            }
        }
    }
    $rules = Get-Section (Join-Path $dir $Lists[0].file) $Lists[0].section
    $matches_ = [regex]::Matches($rules, '(?s)\bmatches\s*=\s*\[(.*?)\]')
    $mark = '^\s*\{\s*pipewire\.client\.access\s*=\s*!null\s*\}\s*$'
    if ($rules -and ($matches_.Count -ne 1 -or $matches_[0].Groups[1].Value -cnotmatch $mark)) {
        $found.Add("$($Lists[0].file): the one match of $($Lists[0].section) is { pipewire.client.access = !null }, an app's mark")
    }
    return $found
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-streams-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force (Join-Path $tmp "pipewire.conf.d") | Out-Null
    $script:ok = $true
    function New-Rules([string]$section, [string[]]$lines, [string]$match = "{ pipewire.client.access = !null }") {
        return "$section = [`n    {`n        matches = [ $match ]`n        actions = {`n            update-props = {`n" +
            (($lines | ForEach-Object { "                $_`n" }) -join "") + "            }`n        }`n    }`n]`n"
    }
    function Test-Case([string]$name, [string]$console, [string]$profile_, [int]$want, [string]$says) {
        [IO.File]::WriteAllText((Join-Path $tmp $Lists[0].file), $console)
        [IO.File]::WriteAllText((Join-Path $tmp $Lists[1].file), $profile_)
        $got = @(Find-StreamRuleFindings $tmp)
        if ($got.Count -ne $want -or ($says -and -not ($got -join "`n").Contains($says))) {
            Write-Host "    lint-stream-rules self-test: $name wanted $want finding(s) with '$says', got $($got.Count): $($got -join '; ')" -ForegroundColor Yellow
            $script:ok = $false
        }
    }
    try {
        $two = "node.driver = null", "node.async    = null   # a comment"
        $console = New-Rules "node.rules" $two
        Test-Case "equal" $console (New-Rules "stream.rules" $two) 0 ""
        Test-Case "missing" $console (New-Rules "stream.rules" $two[0]) 1 "ruya-profile-pulse.conf: node.async is missing"
        Test-Case "extra" $console (New-Rules "stream.rules" ($two + "node.sync = null")) 1 "50-ruya-streams.conf: node.sync is missing"
        Test-Case "value" $console (New-Rules "stream.rules" @($two[0], "node.async = false")) 1 "node.async = false"
        Test-Case "no-section" $console (New-Rules "pulse.rules" $two) 1 "ruya-profile-pulse.conf: no list found"
        Test-Case "commented" (($console -split "`n" | ForEach-Object { "# $_" }) -join "`n") (New-Rules "stream.rules" $two) 1 "50-ruya-streams.conf: no list found"
        $says = "the one match of node.rules"
        $server = New-Rules "stream.rules" $two "{ pipewire.ruya.lasting-output = null }"
        Test-Case "server-match" $console $server 0 ""
        Test-Case "class-too" (New-Rules "node.rules" $two "`n{ pipewire.client.access = !null }`n{ media.class = `"Stream/Output/Audio`" }`n") $server 1 $says
        Test-Case "class-and" (New-Rules "node.rules" $two "{ pipewire.client.access = !null media.class = `"x`" }") $server 1 $says
        Test-Case "class-only" (New-Rules "node.rules" $two "{ media.class = `"x`" }") $server 1 $says
        Test-Case "no-mark" (New-Rules "node.rules" $two "{ pipewire.client.access = null }") $server 1 $says
        Test-Case "no-match" ($console -replace '(?m)^ *matches = .*\n', '') $server 1 $says
        Test-Case "second-rule" ($console -replace '(?m)^\]', "    { matches = [ { media.class = `"x`" } ] }`n]") $server 1 $says
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    if (-not $script:ok) { exit 1 }
    Write-Host "    lint-stream-rules self-test: ok (a missing key, an extra one, a value that is not null, a list that is not found and a console match but the mark are caught)"
    exit 0
}

$findings = @(Find-StreamRuleFindings $Dir)
if ($findings.Count -gt 0) {
    foreach ($f in $findings) { Write-Host "    $f" -ForegroundColor Yellow }
    Write-Host "    ADR-074 point 2: the two lists drop the same properties, the console's from an app's streams only" -ForegroundColor Yellow
    exit 1
}
Write-Host "    lint-stream-rules: ok"
exit 0
