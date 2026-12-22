# ADR reference lint (RUY-1921): a reference to a decision that is not there sends its reader nowhere. It reads every
# tracked file (the frozen archive docs/tasks left out) and fails on:
#   - "ADR-<n>" with no "### ADR-<n>" heading in docs/specs/00-overview.md;
#   - "ADR-<n> A<a>[.<b>...]" (or another letter, and the ones chained to it: "A18 and A19", "A14/B10") that is neither
#     an amendment heading of that ADR ("**A<a>[.<b>] ..." at the start of a line) nor a numbered point of one
#     ("A15.2" is point 2 under "**A15 ..."). A reference may wrap to the next line of a comment.
# It also warns, without failing, on an ADR whose heading says "Accepted (architect" and names neither a ticket that
# builds it (the ones it "answers" do not count) nor "as built".
# -SelfTest proves each rule on a temporary tree.
#
#   .\scripts\lint-adr-refs.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
$Overview = "docs/specs/00-overview.md"

# Between an ADR's number and its label, and between chained labels: blanks, or one line break with a comment's mark.
$gap = '(?:[ \t]+|[ \t]*\r?\n[ \t]*(?:(?://[/!]?|#|\*)[ \t]*)?)'
$label = '[A-Z]\d+(?:\.\d+)*'
$refRx = [regex]"\bADR-(\d+)(?:$gap($label)\b(?:(?:,|/|$gap(?:and|or))(?:$gap)?($label)\b)*)?"

# The overview's ADRs: number -> @{ heading; labels = what an amendment reference may say }.
function Get-Adrs([string]$text) {
    $adrs = @{}
    $adr = $null
    $amendment = ""
    foreach ($line in ($text -split "\r?\n")) {
        if ($line -cmatch '^### ADR-(\d+)\b') {
            $adr = @{ heading = $line; labels = @{} }
            $adrs[$Matches[1]] = $adr
            $amendment = ""
        } elseif ($line -cmatch '^## ') {
            $adr = $null
        } elseif (-not $adr) {
            continue
        } else {
            # "**A16.2, second sentence:" (a quoted replacement) is no heading.
            if ($line -cmatch '^(?:- )?\*\*(A\d+(?:\.\d+)*)(?=[ (]|\.(?!\d))') {
                $amendment = $Matches[1]
                $adr.labels[$amendment] = $true
            }
            if (-not $amendment) { continue }
            # Its numbered points, a list's or a paragraph's own ("Decision: 1. The ... 2. The ...").
            foreach ($point in [regex]::Matches($line, '(?<=^|[.:] )(\d+)\. (?=\S)')) {
                $adr.labels["$amendment.$($point.Groups[1].Value)"] = $true
            }
        }
    }
    return $adrs
}

# $files: paths relative to $root, with "/".
function Find-AdrFindings([string]$root, [string[]]$files) {
    $adrs = Get-Adrs ([IO.File]::ReadAllText((Join-Path $root $Overview)))
    Assert-Read $adrs.Count "ADR headings in $Overview"
    $hits = New-Object System.Collections.Generic.List[string]
    $read = 0
    $references = 0
    foreach ($rel in $files) {
        $path = Join-Path $root $rel
        if ($rel.StartsWith("docs/tasks/") -or -not [IO.File]::Exists($path)) { continue }
        $read++
        $text = [IO.File]::ReadAllText($path)
        if ($text.IndexOf("ADR-") -lt 0) { continue }
        foreach ($m in $refRx.Matches($text)) {
            $references++
            $number = $m.Groups[1].Value
            $wrong = @()
            if (-not $adrs.ContainsKey($number)) {
                $wrong += "ADR-$number"
            } else {
                foreach ($c in (@($m.Groups[2].Captures) + @($m.Groups[3].Captures))) {
                    if ($c -and -not $adrs[$number].labels.ContainsKey($c.Value)) { $wrong += "ADR-$number $($c.Value)" }
                }
            }
            if ($wrong.Count -eq 0) { continue }
            $line = ($text.Substring(0, $m.Index) -split "`n").Count
            foreach ($w in $wrong) { $hits.Add("${rel}:${line}: $w is no heading and no numbered point in $Overview") }
        }
    }
    Assert-Read $read "tracked files under $root"
    Assert-Read $references "ADR references"
    $unbuilt = @(foreach ($number in ($adrs.Keys | Sort-Object)) {
            $heading = $adrs[$number].heading
            if ($heading -cnotmatch 'Accepted \(architect') { continue }
            $named = $heading -replace '\banswers\b[^;*]*', ''
            if ($named -cnotmatch '\b(RUY|T)-\d+' -and $named -notmatch '\b(as built|built \()') { "ADR-$number" }
        })
    return @{ hits = $hits; unbuilt = $unbuilt; references = $references }
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-adr-" + [guid]::NewGuid().ToString("N"))
    $script:ok = $true
    # "ADR~" stands for "ADR-": this file is read by the lint too.
    function Write-Fixture([string]$rel, [string]$text) {
        $path = Join-Path $tmp $rel
        New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
        [IO.File]::WriteAllText($path, $text.Replace("ADR~", "ADR-"))
    }
    function Test-Case([string]$name, [string]$text, [int]$want) {
        Write-Fixture "code/$name.rs" $text
        $got = (Find-AdrFindings $tmp @("code/$name.rs")).hits.Count
        if ($got -ne $want) {
            Write-Host "    lint-adr-refs self-test: $name wanted $want finding(s), got $got" -ForegroundColor Yellow
            $script:ok = $false
        }
    }
    try {
        Write-Fixture $Overview (@(
                "## 5. Decision log", "### ADR~001 x *Accepted (architect, 2026-01-01)*",
                "- **A1 (point 2, shape).** text", "**A2 amendment** text", "1. one", "**A2.3 amendment** text",
                "**A3 x.** Decision: 1. The one. 2. The other, on Qt 6.",
                "**A4. Four** text", "1. one", "2. two", "**A4.9, second sentence:** quoted",
                "### ADR~002 x *Accepted (architect, 2026-01-01, RUY-5)*",
                "### ADR~003 x *Accepted (architect, 2026-01-01), answers RUY-6; amends ADR~001*",
                "### ADR~004 x *Accepted (architect, 2026-01-01), answers RUY-7; built (RUY-8)*",
                "## 6. Roadmap", "**A7 outside every ADR** text") -join "`n")
        Test-Case "good" "ADR~001, ADR~001 A1, ADR~001 A2.1, ADR~001 A2.3, ADR~001 A4.2, A3.2, A4 and ADR~001's text`n// ADR~001 A1/A2 and A4`n/// ADR~001`n/// A4.1 wrapped" 0
        Test-Case "no-adr" "ADR~009" 1
        Test-Case "no-letter" "ADR~001 B10" 1
        Test-Case "no-amendment" "ADR~001 A9" 1
        Test-Case "no-point" "ADR~001 A4.3" 1
        Test-Case "quoted" "ADR~001 A4.9" 1
        Test-Case "no-inline-point" "ADR~001 A3.6" 1
        Test-Case "other-adr" "ADR~002 A1" 1
        Test-Case "outside" "ADR~001 A7" 1
        Test-Case "chained" "ADR~001 A1 and B10" 1
        Test-Case "wrapped" "    // ADR~001`n    // B10)" 1
        Test-Case "wrapped-chain" "ADR~001 A1 and`n# A9" 1
        $unbuilt = @((Find-AdrFindings $tmp @("code/good.rs")).unbuilt) -join " "
        if ($unbuilt -ne "ADR~001 ADR~003".Replace("~", "-")) {
            Write-Host "    lint-adr-refs self-test: the unbuilt warning named '$unbuilt'" -ForegroundColor Yellow
            $script:ok = $false
        }
        Write-Fixture "docs/tasks/T-1.md" "ADR~009"
        if ((Find-AdrFindings $tmp @("code/good.rs", "docs/tasks/T-1.md")).hits.Count -ne 0) {
            Write-Host "    lint-adr-refs self-test: the archive docs/tasks was read" -ForegroundColor Yellow
            $script:ok = $false
        }
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    if (-not $script:ok) { exit 1 }
    Write-Host "    lint-adr-refs self-test: ok (a missing ADR, amendment, point or letter is found, also chained and wrapped; the archive is not read)"
    exit 0
}

$list = Run-Native "git" @("-C", $Repo, "-c", "core.quotepath=false", "ls-files")
if ($list.code -ne 0) { throw "git ls-files failed ($($list.code)): $($list.out)" }
$found = Find-AdrFindings $Repo ($list.out -split "`n")
if ($found.unbuilt.Count -gt 0) {
    Write-Host "    warning: $($found.unbuilt.Count) ADRs Accepted by the architect name no build ticket and no `"as built`" in their heading: $($found.unbuilt -join ', ')" -ForegroundColor Yellow
}
if ($found.hits.Count -gt 0) {
    Write-Host "    ADR references that resolve to nothing:" -ForegroundColor Yellow
    foreach ($h in $found.hits) { Write-Host "    $h" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    lint-adr-refs: ok ($($found.references) references resolve)"
exit 0
