# QML lint (RUY-1733, ADR-054): the hint bar's dimmed rule lives in one place, ControlState.resolveHints.
#
# A page, a row or a modal declares `hints` and `dimmed`; the frame's resolver drops the A verb (and Left/Right adjust)
# of a dimmed control. A component that filters its own hints by `dimmed` is a second copy of that rule that drifts
# (RUY-1734: RomSettingsPage and the app's HintBar each had one). This check fails on, outside ControlState.qml:
#   - a `.filter(` statement (all its lines) that tests a dimmed flag or drops `action !== "accept"`;
#   - a `hints` / `readyHints` / `modalHints` (any property ending in `hints`) binding (all its lines) whose expression names a dimmed flag in any spelling (dimmed, isDimmed, onDimmedRow).
# A statement that needs one carries `// hint-ok: <reason>` on any of its lines (the reason is required).
#
#   .\scripts\lint-hint-resolver.ps1 [-QmlDir <dir>[,<dir>]] [-Root <repo>] [-SelfTest]
#   (default: shell\qml, shell\kit\qml and every app's apps\<app>\qml of -Root, this repo)
# Exit code 0 = fine, 1 = findings. -SelfTest proves each form is caught, the escape and ControlState.qml pass.
param([string[]]$QmlDir, [string]$Root = (Split-Path -Parent $PSScriptRoot), [switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$Resolver = "ControlState.qml"
$filterRe = [regex]'\.filter\s*\('
# A filter of a hint list that tests a dimmed flag (any spelling: dimmed, isDimmed, onDimmedRow) or drops the accept verb.
$filterDimRe = [regex]'(?i)dimmed|\.action\s*!==?\s*["'']accept["'']'
$bindingRe = [regex]'^\s*(?:readonly\s+)?(?:property\s+[\w<>.]+\s+)?\w*[hH]ints\s*:'
$dimmedRe = [regex]'(?i)dimmed'
$escapeRe = [regex]'hint-ok:\s*\S'

# The findings of one file's text: "<line>: <message>" strings. A statement is the line that opens it and every line
# that continues it (more indented, or brackets still open); a rule reads the whole statement.
function Get-HintResolverFindings([string]$raw) {
    $found = New-Object System.Collections.Generic.List[string]
    $rawLines = $raw -split "`r?`n"
    $codeLines = (ConvertTo-CodeOnly $raw) -split "`r?`n"
    $skipTo = -1
    for ($i = 0; $i -lt $codeLines.Count; $i++) {
        if ($i -le $skipTo) { continue }
        $line = $codeLines[$i]
        $isFilter = $filterRe.IsMatch($line)
        $isBinding = $bindingRe.IsMatch($line)
        if (-not $isFilter -and -not $isBinding) { continue }
        $indent = $line.Length - $line.TrimStart().Length
        $last = $i
        $depth = 0
        for ($j = $i; $j -lt $codeLines.Count; $j++) {
            $t = $codeLines[$j]
            if ($j -gt $i -and $depth -le 0 -and $t.Trim() -ne '' -and ($t.Length - $t.TrimStart().Length) -le $indent) { break }
            $depth += ([regex]::Matches($t, '[\[\{\(]')).Count - ([regex]::Matches($t, '[\]\}\)]')).Count
            if ($t.Trim() -ne '') { $last = $j }
        }
        $statement = ($codeLines[$i..$last]) -join "`n"
        if ($escapeRe.IsMatch((($rawLines[$i..$last]) -join "`n"))) { continue }
        if ($isBinding -and $dimmedRe.IsMatch($statement)) {
            $found.Add("$($i + 1): a hints binding conditioned on dimmed; declare `hints` and `dimmed`, the frame's ControlState.resolveHints drops the A verb, ADR-054 (a real exception ends in // hint-ok: <reason>)")
            $skipTo = $last
        } elseif ($isFilter -and $filterDimRe.IsMatch($statement)) {
            $found.Add("$($i + 1): a hint list filtered by dimmed or by the accept verb; ControlState.resolveHints (the frame) is the one place of the rule, ADR-054 (a real exception ends in // hint-ok: <reason>)")
            $skipTo = $last
        }
    }
    return $found
}

function Get-HintResolverTreeFindings([string[]]$dirs) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($d in $dirs) {
        $base = (Resolve-Path $d).Path
        $files = @(Get-ChildItem $base -Recurse -Filter *.qml)
        Assert-Read $files.Count "QML files under $base"
        foreach ($f in $files) {
            if ($f.Name -eq $Resolver) { continue }
            $rel = $f.FullName.Substring($base.Length).TrimStart('\', '/')
            foreach ($m in (Get-HintResolverFindings ([IO.File]::ReadAllText($f.FullName, $Utf8)))) { $out.Add("${rel}:$m") }
        }
    }
    return $out
}

if ($SelfTest) {
    $cases = @(
        @{ Name = "a hint list filtered by dimmed"; Bad = $true; Qml = "    readonly property var hints: base.filter(h => !dimmed || h.action !== `"back`")`n" },
        @{ Name = "a hint list without its accept verb"; Bad = $true; Qml = "    function f(list) { return list.filter(h => h.action !== `"accept`") }`n" },
        @{ Name = "a readyHints binding conditioned on dimmed"; Bad = $true; Qml = "    readyHints: row.dimmed ? [] : [{ action: `"accept`", text: qsTr(`"Open`") }]`n" },
        @{ Name = "a multi-line hints binding conditioned on dimmed"; Bad = $true; Qml = "    readonly property var hints: {`n        if (row.dimmed)`n            return []`n        return [{ action: `"accept`", text: qsTr(`"Open`") }]`n    }`n" },
        @{ Name = "a multi-line ternary naming dimmed on a later line"; Bad = $true; Qml = "    property var modalHints: sheet.shown`n        ? sheet.hints`n        : (dimmed ? [] : other)`n" },
        @{ Name = "the pre-RUY-1719 PlayWithPicker pair (an onDimmedRow bool and a modalHints that reads it)"; Bad = $true; Qml = "    readonly property bool onDimmedRow: !toggleRow.activeFocus && ((list.currentItem as SettingRow)?.dimmed ?? false)`n    readonly property var modalHints: onDimmedRow ? [{ action: `"back`", text: qsTr(`"Close`") }]`n                                      : [{ action: `"accept`", text: qsTr(`"Select`") },`n                                         { action: `"back`", text: qsTr(`"Close`") }]`n" },
        @{ Name = "a multi-line filter with dimmed on a later line"; Bad = $true; Qml = "    function shown(list) {`n        return list.filter(function (h) {`n            return !row.dimmed || h.action !== `"back`"`n        })`n    }`n" },
        @{ Name = "a multi-line filter dropping the accept verb on a later line"; Bad = $true; Qml = "    function shown(list) {`n        return list.filter(function (h) {`n            return h.action !== `"accept`"`n        })`n    }`n" },
        @{ Name = "the accept verb in single quotes"; Bad = $true; Qml = "    readonly property var hints: base.filter(h => h.action !== 'accept')`n" },
        @{ Name = "a typed list property"; Bad = $true; Qml = "    readonly property list<var> hints: dimmed ? [] : base`n" },
        @{ Name = "a dimmed flag spelled isDimmed"; Bad = $true; Qml = "    hints: row.isDimmed ? [] : base`n" },
        @{ Name = "hint-ok without a reason"; Bad = $true; Qml = "    readyHints: dimmed ? [] : [] // hint-ok`n" },
        @{ Name = "hint-ok with a reason"; Bad = $false; Qml = "    readyHints: dimmed ? [] : [] // hint-ok: a test fixture`n" },
        @{ Name = "a filter that is not a hint list"; Bad = $false; Qml = "    property var n: list.filter(x => x.id !== `"a`")`n" },
        @{ Name = "dimmed in a comment and a plain hints binding"; Bad = $false; Qml = "    // not dimmed here`n    readonly property var hints: [{ action: `"accept`", text: qsTr(`"Open`") }]`n    property bool dimmed: false`n" },
        @{ Name = "a hints binding followed by a dimmed property"; Bad = $false; Qml = "    readonly property var hints: [{ action: `"back`", text: qsTr(`"Back`") }]`n    readonly property bool dimmed: busy`n" }
    )
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-hintres-" + [guid]::NewGuid().ToString("N"))
    $ok = $true
    $n = 0
    foreach ($c in $cases) {
        $n++
        $dir = Join-Path $tmp "case$n"
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir "Form.qml"), "import QtQuick`nItem {`n" + $c.Qml + "}`n", $Utf8)
        $f = @(Get-HintResolverTreeFindings @($dir))
        $pass = if ($c.Bad) { $f.Count -eq 1 } else { $f.Count -eq 0 }
        if (-not $pass) { $ok = $false; foreach ($line in $f) { Write-Host "      $line" } }
        Write-Host ("    self-test {0}: {1} ({2} finding(s))" -f $c.Name, $(if ($pass) { "ok" } else { "WRONG" }), $f.Count)
    }
    # The resolver itself is the one file that may filter.
    $dir = Join-Path $tmp "resolver"
    New-Item -ItemType Directory -Force $dir | Out-Null
    [IO.File]::WriteAllText((Join-Path $dir $Resolver), "import QtQuick`nQtObject {`n    function r(h) { return h.filter(x => x.action !== `"accept`") }`n}`n", $Utf8)
    $f = @(Get-HintResolverTreeFindings @($dir))
    if ($f.Count -ne 0) { $ok = $false }
    Write-Host ("    self-test the resolver file itself: {0}" -f $(if ($f.Count -eq 0) { "ok" } else { "WRONG" }))
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    if (-not $ok) { exit 1 }
    exit 0
}

if (-not $QmlDir) { $QmlDir = Get-ConsoleQmlFolders $Root }
foreach ($d in $QmlDir) { if (-not (Test-Path $d)) { Write-Host "    no such folder: $d" -ForegroundColor Yellow; exit 1 } }
$problems = @(Get-HintResolverTreeFindings $QmlDir)
foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
if ($problems.Count -gt 0) { exit 1 }
Write-Host "    ok: no hint list is filtered by dimmed outside ControlState.resolveHints"
exit 0
