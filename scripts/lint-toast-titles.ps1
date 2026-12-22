# Toast title lint (RUY-1712, 04 section 5 "Toast" and section 6): the rules of a toast title that a reader cannot see in a
# screenshot, held in a script instead of prose. It reads shell\qml and fails on:
#   A. a title built with `.arg(` in a `Notifications.show(` / `showSticky(` call: a toast that carries a name from
#      outside (a game, an app, a device, a person) goes through `Notifications.showNamed(NamedToasts.<format>, name, ...)`,
#      which caps and cuts the name and keeps the state word whole. A title that is built from something that is not
#      a name (a label and its value, a place, a fixed word) says so on the call with `// toast-ok: <reason>`.
#   B. a full stop in a title: a toast title is one sentence with no full stop, and the next step is the detail line
#      (the argument after the icon name), which keeps its own stops. Read in the first `qsTr("...")` of the title
#      expression (a ternary reads both branches); the translator's comment after it is not a title. The titles that
#      a helper builds are read in the functions of `$helpers` (the `title:` of the { title, detail } they return).
#   C. a `showNamed(` whose format is not a `NamedToasts.` property (or a choice between two): the formats are one list, which
#      `tst_toast_title.qml` measures in English and Turkish with a 30-character name.
# `// toast-ok: <reason>` on the lines of a call turns rules A and B off for that call.
# -SelfTest proves each rule on a temporary tree: a title that is fine, and one mutation of it per rule that must fail.
#
#   .\scripts\lint-toast-titles.ps1 [-SelfTest] [-QmlDir <dir>]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$QmlDir = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
if (-not $QmlDir) { $QmlDir = Join-Path $Repo "shell\qml" }

# The helpers that return a toast's { title, detail }: file name -> the functions to read.
$helpers = @{
    "BluetoothText.qml" = @("unavailableParts", "toast")
    "PlayCopy.qml"      = @("methodToast")
}

# One string literal, or a comment: a comment becomes spaces (newlines kept, so indexes and line numbers hold).
$tokenRx = [regex]'("(?:[^"\\\r\n]|\\.)*"|''(?:[^''\\\r\n]|\\.)*''|`(?:[^`\\]|\\.)*`)|//[^\r\n]*|/\*[\s\S]*?\*/'
function Remove-Comments([string]$text) {
    return $tokenRx.Replace($text, {
        param($m)
        if ($m.Groups[1].Success) { return $m.Value }
        return [regex]::Replace($m.Value, '[^\r\n]', ' ')
    })
}

function Get-LineOf([string]$text, [int]$index) {
    $n = 1
    for ($i = 0; $i -lt $index -and $i -lt $text.Length; $i++) { if ($text[$i] -eq "`n") { $n++ } }
    return $n
}

# The index of the bracket that closes the one at $open (string aware); -1 when it never closes.
function Find-Close([string]$code, [int]$open) {
    $depth = 0
    for ($i = $open; $i -lt $code.Length; $i++) {
        $c = $code[$i]
        if ($c -eq '"' -or $c -eq "'" -or $c -eq '`') {
            $q = $c
            for ($i = $i + 1; $i -lt $code.Length -and $code[$i] -ne $q; $i++) { if ($code[$i] -eq '\') { $i++ } }
        } elseif ($c -eq '(' -or $c -eq '[' -or $c -eq '{') { $depth++ }
        elseif ($c -eq ')' -or $c -eq ']' -or $c -eq '}') { $depth--; if ($depth -eq 0) { return $i } }
    }
    return -1
}

# The text of the expression that starts at $from and ends at the first top-level comma or closing bracket.
function Get-Expression([string]$code, [int]$from, [int]$end) {
    $depth = 0
    for ($i = $from; $i -lt $end; $i++) {
        $c = $code[$i]
        if ($c -eq '"' -or $c -eq "'" -or $c -eq '`') {
            $q = $c
            for ($i = $i + 1; $i -lt $end -and $code[$i] -ne $q; $i++) { if ($code[$i] -eq '\') { $i++ } }
        } elseif ($c -eq '(' -or $c -eq '[' -or $c -eq '{') { $depth++ }
        elseif ($c -eq ')' -or $c -eq ']' -or $c -eq '}') { if ($depth -eq 0) { break }; $depth-- }
        elseif ($c -eq ',' -and $depth -eq 0) { break }
    }
    return $code.Substring($from, $i - $from)
}

# The full stops of the titles in an expression: the first string of each qsTr( ... ), a full stop followed by a space or the end.
$titleRx = [regex]'qsTr\(\s*(?:"((?:[^"\\]|\\.)*)"|''((?:[^''\\]|\\.)*)'')'
function Find-FullStops([string]$expression) {
    foreach ($m in $titleRx.Matches($expression)) {
        $t = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
        if ($t -match '(?<!\.)\.(?=\s|$)') { $t }
    }
}

function Find-ToastFindings([string]$dir) {
    $hits = New-Object System.Collections.Generic.List[string]
    $callRx = [regex]'\bNotifications\.(show|showSticky|showNamed)\('
    $files = @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter "*.qml")
    Assert-Read $files.Count "QML files under $dir"
    foreach ($f in $files) {
        $text = [IO.File]::ReadAllText($f.FullName)
        $isHelper = $helpers.ContainsKey($f.Name)
        if (-not $isHelper -and $text.IndexOf("Notifications.show") -lt 0) { continue }
        $code = Remove-Comments $text
        $rel = $f.FullName.Substring($dir.TrimEnd('\', '/').Length).TrimStart('\', '/') -replace '\\', '/'
        if ($f.Name -eq "Notifications.qml") { continue }
        foreach ($m in $callRx.Matches($code)) {
            $open = $m.Index + $m.Length - 1
            $close = Find-Close $code $open
            if ($close -lt 0) { continue }
            $from = $open + 1
            while ($from -lt $close -and [char]::IsWhiteSpace($code[$from])) { $from++ }
            $first = Get-Expression $code $from $close
            if ($m.Groups[1].Value -eq "showSticky") {          # showSticky(key, title, ...): the title is the second argument
                $from = $from + $first.Length + 1
                while ($from -lt $close -and [char]::IsWhiteSpace($code[$from])) { $from++ }
                $first = Get-Expression $code $from $close
            }
            $line = Get-LineOf $text $m.Index
            $startLine = $text.LastIndexOf("`n", $m.Index) + 1
            $endLine = $text.IndexOf("`n", $close); if ($endLine -lt 0) { $endLine = $text.Length }
            $marked = $text.Substring($startLine, $endLine - $startLine) -match 'toast-ok:\s*\S'
            $kind = $m.Groups[1].Value
            if ($kind -eq "showNamed") {
                if ($first -notmatch 'NamedToasts\.\w+' -or $first -match 'qsTr|\.arg\(') {
                    $hits.Add(("{0}:{1}: showNamed takes a format from NamedToasts.qml, not '{2}' (the one list the title test measures)" -f $rel, $line, $first.Trim()))
                }
                continue
            }
            if ($marked) { continue }
            $bare = [regex]::Replace($first, '"(?:[^"\\]|\\.)*"|''(?:[^''\\]|\\.)*''', '""')
            if ($bare -match '\.arg\(') {
                $hits.Add(("{0}:{1}: a title built with .arg( in {2}(): a toast about a name goes through Notifications.showNamed(NamedToasts.<format>, name); a value that is no name is marked // toast-ok: <reason>" -f $rel, $line, $kind))
            }
            foreach ($t in @(Find-FullStops $first)) {
                $hits.Add(("{0}:{1}: a full stop in the title '{2}': a title is one sentence with no full stop, the next step is the detail line (04 section 6)" -f $rel, $line, $t))
            }
        }
        if ($isHelper) {
            foreach ($fn in $helpers[$f.Name]) {
                $head = [regex]::Match($code, 'function\s+' + [regex]::Escape($fn) + '\s*\(')
                if (-not $head.Success) { $hits.Add(("{0}: the helper {1}() is not there: update `$helpers in scripts/lint-toast-titles.ps1" -f $rel, $fn)); continue }
                $paren = $head.Index + $head.Length - 1
                $afterParams = Find-Close $code $paren
                $bodyOpen = $code.IndexOf('{', $afterParams)
                $bodyClose = Find-Close $code $bodyOpen
                $body = $code.Substring($bodyOpen, $bodyClose - $bodyOpen)
                foreach ($t in [regex]::Matches($body, '\btitle\s*:\s*')) {
                    $expr = Get-Expression $body ($t.Index + $t.Length) $body.Length
                    foreach ($stop in @(Find-FullStops $expr)) {
                        $hits.Add(("{0}:{1}: a full stop in the title '{2}' of {3}(): the next step is the detail (04 section 6)" -f $rel, (Get-LineOf $text ($bodyOpen + $t.Index)), $stop, $fn))
                    }
                }
            }
        }
    }
    return $hits
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-toasts-" + [guid]::NewGuid().ToString("N"))
    $ok = $true
    function Test-Fixture([string]$name, [string]$text, [int]$want) {
        $dir = Join-Path $tmp ([guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Force $dir | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir $name), $text)
        $got = @(Find-ToastFindings $dir).Count
        if ($got -ne $want) {
            Write-Host "    lint-toast-titles self-test: $name wanted $want finding(s), got $got" -ForegroundColor Yellow
            $script:ok = $false
        }
    }
    try {
        $frame = { param($body) "import QtQuick`nItem {`n    function f() {`n$body`n    }`n}`n" }
        # What is fine: plain titles with the next step as the detail, a named toast through showNamed, a value marked
        # toast-ok (on the call's line or inside a multi-line call), a stop in the translator's comment, in a code
        # comment and in the detail, a decimal, an ellipsis.
        $good = @'
        Notifications.show(qsTr("Update ready"), "info", "", "", qsTr("Restart to finish."))
        Notifications.show(qsTr("Could not close the game", "A refused close. Try again."), "warning")
        Notifications.show(ok ? qsTr("Saved") : qsTr("Not saved"), "info")
        Notifications.showNamed(NamedToasts.busy, name, "info")
        Notifications.show(qsTr("%1: %2").arg(label).arg(value), "info") // toast-ok: a label and its value
        Notifications.show(qsTr("Time zone set to %1").arg(zone), "success",
                           "", "") // toast-ok: a place from the fixed list, not a thing of the player
        // Notifications.show(qsTr("Commented out. Not a title.").arg(x), "info")
        Notifications.show(qsTr("Version 1.5 is ready"), "info")
        Notifications.show(qsTr("Loading..."), "info")
'@
        Test-Fixture "Good.qml" (& $frame $good) 0
        # Each mutation breaks one rule once.
        Test-Fixture "ArgInShow.qml" (& $frame '        Notifications.show(qsTr("%1 is busy").arg(Notifications.named(name)), "info")') 1
        Test-Fixture "ArgInSticky.qml" (& $frame '        Notifications.showSticky("k", qsTr("%1 is busy").arg(name), "info")') 1
        Test-Fixture "ArgMultiLine.qml" (& $frame "        Notifications.show(qsTr(`"Sound moved to %1`")`n                           .arg(sink), `"info`")") 1
        Test-Fixture "FullStop.qml" (& $frame '        Notifications.show(qsTr("The game could not be closed. Try again."), "error")') 1
        Test-Fixture "TrailingStop.qml" (& $frame '        Notifications.show(qsTr("Could not rename the controller."), "warning")') 1
        Test-Fixture "TernaryStop.qml" (& $frame '        Notifications.show(admin ? qsTr("Saved") : qsTr("Only an admin can do this."), "error")') 1
        Test-Fixture "OwnFormat.qml" (& $frame '        Notifications.showNamed(qsTr("%1 is busy"), name, "info")') 1
        Test-Fixture "MarkerOnOtherCall.qml" (& $frame "        Notifications.show(qsTr(`"%1: %2`").arg(a).arg(b), `"info`") // toast-ok: a label and its value`n        Notifications.show(qsTr(`"%1 is busy`").arg(name), `"info`")") 1
        # The helper: a stop in a title is found, in the detail it is not, and a helper that moved is reported.
        $helperGood = "import QtQuick`nQtObject {`n    function toast(op) {`n        return { title: qsTr(`"Pairing failed`"), detail: qsTr(`"Try again.`") }`n    }`n    function unavailableParts() {`n        return { title: qsTr(`"Bluetooth is off`"), detail: `"`" }`n    }`n}`n"
        Test-Fixture "BluetoothText.qml" $helperGood 0
        Test-Fixture "BluetoothText.qml" ($helperGood.Replace('Pairing failed"', 'Pairing failed."')) 1
        Test-Fixture "BluetoothText.qml" ($helperGood.Replace('function unavailableParts', 'function renamed')) 1
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    if ($ok) { Write-Host "    lint-toast-titles self-test: ok (a title built with .arg, a full stop, a showNamed format of its own and a helper title with a stop are each found; the marked calls, the details and comments are not)"; exit 0 }
    exit 1
}

foreach ($h in $helpers.Keys) { Assert-Read @(Get-ChildItem -LiteralPath $QmlDir -Recurse -File -Filter $h).Count "$h under $QmlDir (a helper of this lint)" }
$hits = @(Find-ToastFindings $QmlDir)
if ($hits.Count -gt 0) {
    Write-Host "    toast titles (04 sections 5 and 6):" -ForegroundColor Yellow
    foreach ($h in $hits) { Write-Host "    $h" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    lint-toast-titles: ok (every toast that names a thing goes through showNamed; no title carries a full stop)"
exit 0
