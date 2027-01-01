# Lint of the rules for an app's sound (ADR-074 point 2, RUY-2535, RUY-2536), on the files the image ships.
# The console's PipeWire and each profile's sound server drop the same properties from an app's stream. The list is written
# twice, because the sections and their matches differ. Each update-props block is read and they must name the same keys,
# every one with the value null:
#   - node.rules in pipewire.conf.d/50-ruya-streams.conf (the console), for the streams with an app's mark
#     (pipewire.client.access = !null). A match by class would hit the console's own streams: without node.async they
#     hear an output one quantum late;
#   - stream.rules in ruya-profile-pulse.conf (the profile's sound server), for every stream but its lasting output's
#     (pipewire.ruya.lasting-output = null). A match by the mark would spare an app that takes it away in that process.
# Every address of the profile's sound server marks its clients (client.access = "ruya-profile"): without the mark an app
# has all rights over the console's sound. And WirePlumber does not run without the script that reads the mark (required).
# What is not found is a finding. -SelfTest proves each rule on a temporary tree.
#
#   .\scripts\lint-stream-rules.ps1 [-SelfTest] [-Dir <the folder with pipewire/ and wireplumber/>]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$Dir = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
if (-not $Dir) { $Dir = Join-Path $PSScriptRoot "../image/rootfs/usr/share" }

$Lists = @(
    @{ file = "pipewire/pipewire.conf.d/50-ruya-streams.conf"; section = "node.rules"; match = "{ pipewire.client.access = !null }"; whose = "an app's mark" },
    @{ file = "pipewire/ruya-profile-pulse.conf"; section = "stream.rules"; match = "{ pipewire.ruya.lasting-output = null }"; whose = "every stream but the server's own" })
$Script_ = @{ file = "wireplumber/wireplumber.conf.d/50-ruya-profile-sound.conf"; name = "ruya/profile-sound.lua"; feature = "hooks.ruya.profile-sound" }

# The file without its comments.
function Get-Config([string]$path) {
    return ([IO.File]::ReadAllText($path) -replace "`r", "") -replace '(?m)#.*$', ''
}

# What stands in "section = [ ... ]", without comments; "" when there is no such section.
function Get-Section([string]$path, [string]$section) {
    return [regex]::Match((Get-Config $path), "(?ms)^$([regex]::Escape($section))\s*=\s*\[(.*?)^\]").Groups[1].Value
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
    foreach ($l in $Lists) {
        $rules = Get-Section (Join-Path $dir $l.file) $l.section
        $matches_ = [regex]::Matches($rules, '(?s)\bmatches\s*=\s*\[(.*?)\]')
        if ($rules -and ($matches_.Count -ne 1 -or ($matches_[0].Groups[1].Value -replace '\s+', ' ').Trim() -cne $l.match)) {
            $found.Add("$($l.file): the one match of $($l.section) is $($l.match), $($l.whose)")
        }
    }
    # One address is a string or an object; what is no object with the mark is an address without it.
    $addresses = [regex]::Match((Get-Config (Join-Path $dir $Lists[1].file)), '(?s)\bserver\.address\s*=\s*\[(.*?)\]').Groups[1].Value
    $marked = '(?s)\{[^{}]*\bclient\.access\s*=\s*"?ruya-profile"?[\s,}][^{}]*\}?'
    if (-not $addresses.Trim() -or [regex]::Replace($addresses, $marked, '').Trim(" `t`n,")) {
        $found.Add("$($Lists[1].file): every entry of server.address has client.access = `"ruya-profile`"")
    }
    $wire = Get-Config (Join-Path $dir $Script_.file)
    $name = [regex]::Escape($Script_.name); $feature = [regex]::Escape($Script_.feature)
    if ($wire -cnotmatch "(?s)\{[^{}]*\bname\s*=\s*`"?$name\b[^{}]*\bprovides\s*=\s*`"?$feature\b") { $found.Add("$($Script_.file): no component $($Script_.name) that provides $($Script_.feature)") }
    if ($wire -cnotmatch "(?m)^\s*`"?$feature`"?\s*=\s*`"?required`"?\s*$") { $found.Add("$($Script_.file): $($Script_.feature) = required is missing: WirePlumber would run without the script") }
    if (-not (Test-Path (Join-Path $dir "wireplumber/scripts/$($Script_.name)"))) { $found.Add("wireplumber/scripts/$($Script_.name) is missing") }
    return $found
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-streams-" + [guid]::NewGuid().ToString("N"))
    foreach ($folder in "pipewire/pipewire.conf.d", "wireplumber/wireplumber.conf.d", "wireplumber/scripts/ruya") { New-Item -ItemType Directory -Force (Join-Path $tmp $folder) | Out-Null }
    $lua = Join-Path $tmp "wireplumber/scripts/$($Script_.name)"
    [IO.File]::WriteAllText($lua, "-- the script`n")
    $script:ok = $true
    function New-Rules([string]$section, [string[]]$lines, [string]$match = "") {
        if (-not $match) { $match = @($Lists | Where-Object { $_.section -eq $section })[0].match }
        return "$section = [`n    {`n        matches = [ $match ]`n        actions = {`n            update-props = {`n" +
            (($lines | ForEach-Object { "                $_`n" }) -join "") + "            }`n        }`n    }`n]`n"
    }
    $mark = '{ address = "unix:native" client.access = "ruya-profile" }'
    $component = "wireplumber.components = [`n    {`n        name = ruya/profile-sound.lua, type = script/lua`n        provides = hooks.ruya.profile-sound`n    }`n]`n"
    $required = "wireplumber.profiles = {`n    main = {`n        hooks.ruya.profile-sound = required`n    }`n}`n"
    function Test-Case([string]$name, [string]$console, [string]$profile_, [int]$want, [string]$says, [string]$address = $mark, [string]$wire = $component + $required) {
        $profile_ += "pulse.properties = {`n    server.address = [`n        $address`n    ]`n}`n"
        [IO.File]::WriteAllText((Join-Path $tmp $Script_.file), $wire)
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
        Test-Case "no-section" $console ((New-Rules "stream.rules" $two) -replace "stream.rules", "pulse.rules") 1 "ruya-profile-pulse.conf: no list found"
        Test-Case "commented" (($console -split "`n" | ForEach-Object { "# $_" }) -join "`n") (New-Rules "stream.rules" $two) 1 "50-ruya-streams.conf: no list found"
        $says = "the one match of node.rules"
        $server = New-Rules "stream.rules" $two
        Test-Case "class-too" (New-Rules "node.rules" $two "`n{ pipewire.client.access = !null }`n{ media.class = `"Stream/Output/Audio`" }`n") $server 1 $says
        Test-Case "class-and" (New-Rules "node.rules" $two "{ pipewire.client.access = !null media.class = `"x`" }") $server 1 $says
        Test-Case "class-only" (New-Rules "node.rules" $two "{ media.class = `"x`" }") $server 1 $says
        Test-Case "no-mark" (New-Rules "node.rules" $two "{ pipewire.client.access = null }") $server 1 $says
        Test-Case "no-match" ($console -replace '(?m)^ *matches = .*\n', '') $server 1 $says
        Test-Case "second-rule" ($console -replace '(?m)^\]', "    { matches = [ { media.class = `"x`" } ] }`n]") $server 1 $says
        $says = "the one match of stream.rules"
        Test-Case "server-mark" $console (New-Rules "stream.rules" $two "{ pipewire.client.access = !null }") 1 $says
        Test-Case "server-two" $console (New-Rules "stream.rules" $two "{ pipewire.ruya.lasting-output = null }`n{ media.class = `"x`" }") 1 $says
        $says = "every entry of server.address"
        Test-Case "two-addresses" $console $server 0 "" "$mark`n        $($mark -replace 'native', 'other')"
        Test-Case "address-string" $console $server 1 $says '"unix:native"'
        Test-Case "address-no-mark" $console $server 1 $says '{ address = "unix:native" }'
        Test-Case "address-other-mark" $console $server 1 $says ($mark -replace 'ruya-profile', 'unrestricted')
        Test-Case "address-second" $console $server 1 $says "$mark `"unix:other`""
        Test-Case "address-commented" $console $server 1 $says "{ address = `"unix:native`" } # client.access = `"ruya-profile`""
        Test-Case "address-none" $console $server 1 $says ""
        Test-Case "script-optional" $console $server 1 "= required is missing" $mark ($component + ($required -replace 'required', 'optional'))
        Test-Case "script-commented" $console $server 1 "= required is missing" $mark ($component + ($required -replace 'hooks', '# hooks'))
        Test-Case "no-component" $console $server 1 "no component" $mark $required
        Remove-Item $lua
        Test-Case "no-script" $console $server 1 "profile-sound.lua is missing"
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    if (-not $script:ok) { exit 1 }
    Write-Host "    lint-stream-rules self-test: ok (a missing key, an extra one, a value that is not null, a list that is not found and a match but the two are caught, and so is a server address without the mark and a script that is not required)"
    exit 0
}

$findings = @(Find-StreamRuleFindings $Dir)
if ($findings.Count -gt 0) {
    foreach ($f in $findings) { Write-Host "    $f" -ForegroundColor Yellow }
    Write-Host "    ADR-074 point 2: an app's streams lose the same properties in both places, and no app is without its mark or the script that reads it" -ForegroundColor Yellow
    exit 1
}
Write-Host "    lint-stream-rules: ok"
exit 0
