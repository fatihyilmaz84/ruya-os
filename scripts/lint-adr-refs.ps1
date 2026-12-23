# ADR reference lint (RUY-1921): a reference to a decision that is not there sends its reader nowhere. It reads every
# tracked file (the frozen archive docs/tasks and docs/STATUS* left out) and fails on:
#   - "ADR-<n>" with no "### ADR-<n>" heading in docs/specs/00-overview.md;
#   - "ADR-<n> A<a>[.<b>...]" (or another letter, and the ones chained to it: "A18 and A19", "A14/B10") that is neither
#     an amendment heading of that ADR ("**A<a>[.<b>] ..." at the start of a line) nor a numbered point of one
#     ("A15.2" is point 2 under "**A15 ..."). A reference may wrap to the next line of a comment.
# A numbered point is also named in words: "ADR-<n> point 4", "points 1, 4 and 6", "points 2-3", "decision 4",
# "amendment 3", "amendment (b)", "A11 point 7", "A15 (l).7", and a label after other text ("ADR-048 point 4, A5").
# It also fails on an ADR whose heading says "Accepted (architect" and names neither a ticket that builds it (the ones
# it "answers" do not count) nor "as built".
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

# Between the words of a reference: blanks, or one line break with a comment's mark.
$gap = '(?:[ \t]+|[ \t]*\r?\n[ \t]*(?:(?://[/!]?|#|\*)[ \t]*)?)'
$label = '[A-Z]\d+(?:\.\d+)*'
$number = '[1-9]\d?(?![\d\w]|-\d\d)'       # a point's number: no year, no date, no spec "06"
$refRx = [regex]"\bADR-(\d+)"
# What may follow an ADR's number, one after the other (\G: right where the last one ended): a label ("A18", "A15.2"),
# "A15 (l).7" or "(k).6", "A15 amendment k", "point 4", "points 1, 4 and 6", "points 2-3", "(build) decision 4",
# "amendment 3", "amendments 3 and 6f", "amendment (b)". Between them: ",", "/", "and", "or", or blanks.
$join = "(?:'s)?(?:$gap)?(?:(?<sep>,|/|\band\b|\bor\b)(?:$gap)?)?"
$numbers = "$number(?:(?:,|$gap(?:and|or|to)\b|-|\u2013)(?:$gap)?$number)*"
$itemRx = [regex]("\G$join(?:" +
    "(?<label>$label)\b(?!$gap(?:paper|sheets?|pages?)\b)(?:$gap\((?<sub>[a-n])\)(?:\.(?<subpoint>$number))?)?" +
    "|\((?<sub>[a-n])\)(?:\.(?<subpoint>$number))?" +
    "|\(?(?:(?i:build|owner)$gap)?(?<kind>(?i:points?|decisions?))$gap(?<numbers>$numbers)" +
    "|\(?(?<amend>(?i:amendments?))\b(?:$gap(?:(?<an>[1-9]\d?[a-z]?(?![\w-])(?:(?:$gap(?:and|or)\b|,)$gap[1-9]\d?[a-z]?(?![\w-]))*)|(?:\((?<letter>[a-n])\)|(?<letter>[a-n])(?![\w']))(?:\.(?<subpoint>$number))?))?" +
    ")")

# The overview's ADRs: number -> @{ heading; labels = what a reference may name: "A15", "A15.2" (a point of an
# amendment), "A15 (k)" and "A15 (k).6" (a lettered part), "point 4" (a numbered point of the ADR itself),
# "amendment 3", "amendment (b)", "amendment" (it has one) }.
function Get-Adrs([string]$text) {
    $adrs = @{}
    $adr = $null
    $amendment = ""
    $letter = ""
    foreach ($line in ($text -split "\r?\n")) {
        if ($line -cmatch '^### ADR-(\d+)\b') {
            $adr = @{ heading = $line; labels = @{} }
            $adrs[$Matches[1]] = $adr
            $amendment = ""; $letter = ""
        } elseif ($line -cmatch '^## ') {
            $adr = $null
        } elseif (-not $adr) {
            continue
        } else {
            # "**A16.2, second sentence:" (a quoted replacement) is no heading.
            if ($line -cmatch '^(?:- )?\*\*(A\d+(?:\.\d+)*)(?=[ (]|\.(?!\d))') {
                $amendment = $Matches[1]; $letter = ""
                $adr.labels[$amendment] = $true
                $adr.labels["amendment"] = $true
            }
            # Its "**Amendment" and "**Amendment 2" headings. A mention in its text makes none.
            if ($line -match '^(?:- )?\*\*Amendment\b(?: (\d{1,2}[a-z]?)(?![\w-]))?') {
                $adr.labels["amendment"] = $true
                if ($Matches[1]) { $adr.labels["amendment $($Matches[1])"] = $true }
            }
            # A lettered part: "- **(a) Point 1", "   k. **The record", "**(m) ...".
            if ($line -cmatch '^\s*(?:- )?(?:\*\*\(([a-n])\)|([a-n])\. \*\*)') {
                $letter = "$($Matches[1])$($Matches[2])"
                $adr.labels["amendment ($letter)"] = $true
                $adr.labels["amendment"] = $true
                if ($amendment) { $adr.labels["$amendment ($letter)"] = $true }
            }
            # Numbered points, a list's or a paragraph's own ("Decision: 1. The ... 2. The ...", "(1) The ...").
            foreach ($point in [regex]::Matches($line, '(?<=^\s*|[.:] |\*\*)(\d{1,2})\. (?=\S)|(?<=^|[.:] |\) )\((\d{1,2})\) (?=\S)')) {
                $n = "$($point.Groups[1].Value)$($point.Groups[2].Value)"
                if (-not $amendment) { $adr.labels["point $n"] = $true; continue }
                $adr.labels["$amendment.$n"] = $true
                if ($letter) { $adr.labels["$amendment ($letter).$n"] = $true }
            }
        }
    }
    return $adrs
}

# The names (as in Get-Adrs' labels) that the text after "ADR-<n>" at $at refers to.
function Get-RefNames([string]$text, [int]$at) {
    $last = ""          # the label the next "point N", "(k)" or "amendment k" belongs to
    $first = $true
    while (($m = $itemRx.Match($text, $at)).Success) {
        # Right after the number a label follows blanks only: "ADR-n, F5 reloads" names none.
        if ($first -and $m.Groups["label"].Success -and $m.Groups["sep"].Success) { break }
        $first = $false
        $at = $m.Index + $m.Length
        $sub = "$($m.Groups["sub"].Value)$($m.Groups["letter"].Value)"
        $point = $m.Groups["subpoint"].Value
        if ($m.Groups["label"].Success) { $last = $m.Groups["label"].Value }
        $of = $last -replace '\..*$', ''          # a letter is a part of the amendment: "A15.2, (a)" names "A15 (a)"
        if ($m.Groups["label"].Success) {
            $last
            if ($sub) { "$of ($sub)"; if ($point) { "$of ($sub).$point" } }
        } elseif ($sub) {
            $part = if ($of) { "$of ($sub)" } else { "amendment ($sub)" }
            $part
            if ($point -and $of) { "$part.$point" }
        } elseif ($m.Groups["kind"].Success) {
            # "A11 point 7" is A11.7; "point 4" the ADR's own. A decision is always the ADR's own.
            $of = if ($m.Groups["kind"].Value -like "point*") { $last } else { "" }
            $list = @([regex]::Matches($m.Groups["numbers"].Value, '\d+') | ForEach-Object { $_.Value })
            if ($m.Groups["kind"].Value -notlike "*s") { $list = $list[0..0] }
            foreach ($n in $list) { if ($of) { "$of.$n" } else { "point $n" } }
        } else {
            if ($m.Groups["an"].Success) {
                foreach ($n in [regex]::Matches($m.Groups["an"].Value, '\d{1,2}[a-z]?')) { "amendment $($n.Value)" }
            } else { "amendment" }
        }
    }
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
        if ($rel -match '^docs/(tasks/|STATUS)' -or -not [IO.File]::Exists($path)) { continue }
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
                foreach ($name in @(Get-RefNames $text ($m.Index + $m.Length))) {
                    if (-not $adrs[$number].labels.ContainsKey($name)) { $wrong += "ADR-$number $name" }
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
                "**A5 five.** text", "k. **The record.** text", "   3. **A re-grant.** text", "- **(b) Where.** text",
                "**Amendment 2: the launcher.** text (amendment 7, RUY-707)", "**Amendment 3: more.** text",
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
        # ADR~001's own points are 1 to 3 here, A4's are 1 and 2; its amendments 2 and 7; its parts (b) and (k).
        Write-Fixture $Overview ([IO.File]::ReadAllText((Join-Path $tmp $Overview)).Replace("## 5. Decision log`n### ADR~001 x *Accepted (architect, 2026-01-01)*".Replace("~", "-"),
                "## 5. Decision log`n### ADR-001 x *Accepted (architect, 2026-01-01)*`n**Decision.**`n1. one. 2. two`n3. three"))
        Test-Case "spelled" "ADR~001 point 1, ADR~001 points 1, 2 and 3, ADR~001 points 1-3, ADR~001 decision 2, ADR~001 build decision 1, ADR~001 amendment 2, ADR~001 amendments 2 and 3, ADR~001 (point 1), ADR~001 Point 1, ADR~001 points 1 to 3, ADR~001 (amendment 2), ADR~001 amendment (b), ADR~001 amendment k, ADR~001 amendment, ADR~001 A4 point 2, ADR~001 A5 (k).3, ADR~001 A5 amendment k, ADR~001 A4 and point 1, ADR~001 point 3, A5" 0
        Test-Case "not-a-point" "ADR~001 point 1, 06 and 11 things, ADR~001 amendment 2026-01-01, ADR~001, point 1 of 2" 0
        Test-Case "no-paper" "ADR~002, A4 paper, ADR~001 / F5, ADR~002 A4 paper, ADR~001 point 1, A9 paper" 0
        Test-Case "mentioned-amendment" "ADR~001 amendment 7" 1
        Test-Case "capital-point" "ADR~001 Point 9" 1
        Test-Case "bracket-point" "ADR~001 (point 9)" 1
        Test-Case "range-in-words" "ADR~001 points 1 to 9" 1
        Test-Case "no-such-point" "ADR~001 point 9" 1
        Test-Case "no-such-in-list" "ADR~001 points 1, 9 and 3" 1
        Test-Case "no-such-range-end" "ADR~001 points 1-9" 1
        Test-Case "no-decision" "ADR~001 decision 9" 1
        Test-Case "no-numbered-amendment" "ADR~001 amendment 4" 1
        Test-Case "no-lettered-amendment" "ADR~001 amendment (c)" 1
        Test-Case "no-part" "ADR~001 A4 amendment k" 1
        Test-Case "no-part-point" "ADR~001 A5 (k).9" 1
        Test-Case "no-named-part-point" "ADR~001 A5 amendment (k).9" 1
        Test-Case "no-label-point" "ADR~001 A4 point 9" 1
        Test-Case "label-after-text" "ADR~001 point 1, A9" 1
        Test-Case "label-after-label-point" "ADR~001 A4 points 1-2, A9" 1
        Test-Case "no-amendment-at-all" "ADR~002 amendment" 1
        Test-Case "spelled-wrapped" "// ADR~001`n// point 9" 1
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
    Write-Host "    lint-adr-refs self-test: ok (a missing ADR, amendment, point or letter is found, also spelled out, chained and wrapped; an ADR without a build ticket is named; the archive is not read)"
    exit 0
}

$list = Run-Native "git" @("-C", $Repo, "-c", "core.quotepath=false", "ls-files")
if ($list.code -ne 0) { throw "git ls-files failed ($($list.code)): $($list.out)" }
$found = Find-AdrFindings $Repo ($list.out -split "`n")
if ($found.unbuilt.Count -gt 0) {
    Write-Host "    $($found.unbuilt.Count) ADRs Accepted by the architect name no build ticket and no `"as built`" in their heading: $($found.unbuilt -join ', ')" -ForegroundColor Yellow
}
if ($found.hits.Count -gt 0) {
    Write-Host "    ADR references that resolve to nothing:" -ForegroundColor Yellow
    foreach ($h in $found.hits) { Write-Host "    $h" -ForegroundColor Yellow }
}
if ($found.hits.Count -gt 0 -or $found.unbuilt.Count -gt 0) { exit 1 }
Write-Host "    lint-adr-refs: ok ($($found.references) references resolve)"
exit 0
