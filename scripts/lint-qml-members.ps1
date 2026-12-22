# QML lint: no `property <type> <name>` that redeclares a member of QQuickItem.
#
# Fedora's qmllint (CI, --max-warnings 0) reports `Property "state" already exists in base type
# "QQuickItem" [property-override]`; the Windows Qt 6.10 qmllint did not (BatteryChip.qml, 2026-11-07,
# red CI after T-223). This cheap text check catches the common names locally.
#
# A declaration in a file whose root is not an Item (a QtObject singleton) is legal in QML: add
# `// lint-ok: not an Item` on that line.
#
# Also (T-297): `anchors.verticalCenterOffset: (cond ? a : b) * u` (a ternary inside a product, in
# parentheses) did not update offscreen in T-260; write `cond ? a * u : b * u` (shell/PATTERNS.md).
#
#   .\scripts\lint-qml-members.ps1 [-QmlDir <dir>] [-Root <repo>]
# -QmlDir: one folder whose qml, tests, kit/qml and kit/tests are read; default: -Root's (this repo's) shell
# and every app's apps/<app> (its qml and tests, RUY-1408).
param([string]$QmlDir, [string]$Root = (Split-Path -Parent $PSScriptRoot))
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")
$bases = if ($QmlDir) { @($QmlDir) } else { @(Join-Path $Root "shell") + @(Get-AppFolders $Root) }
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$names = 'state|states|data|children|resources|parent|enabled|visible|focus|clip|opacity|scale|rotation|x|y|z|width|height|antialiasing|smooth|transform|transformOrigin|layer|baseline|implicitWidth|implicitHeight|activeFocus|containmentMask|anchors|transitions|childrenRect|visibleChildren|objectName|activeFocusOnTab'
$re = [regex]('^\s*(?:readonly\s+|required\s+|default\s+)*property\s+(?:alias\s+)?(?:[A-Za-z0-9_.<>]+\s+)?(' + $names + ')\b')
$offsetRe = [regex]'(?:vertical|horizontal)CenterOffset\s*:\s*\([^()]*\?[^()]*:[^()]*\)\s*[*/]'
$problems = New-Object System.Collections.Generic.List[string]
$files = @(foreach ($base in $bases) {
    foreach ($sub in 'qml', 'tests', 'kit/qml', 'kit/tests') {   # kit: RuyaKit (RUY-1404)
        $dir = Join-Path $base $sub
        if (Test-Path $dir) { Get-ChildItem $dir -Recurse -Filter *.qml | ForEach-Object { [pscustomobject]@{ FullName = $_.FullName; Base = $base } } }
    }
})
foreach ($base in $bases) { Assert-Read @($files | Where-Object { $_.Base -eq $base }).Count "QML files under $base" }
foreach ($f in $files) {
    $n = 0
    # file:line under the repo (shell/qml/X.qml, apps/rom-manager/qml/Y.qml), else under -QmlDir.
    $top = if ($f.FullName.StartsWith($Root)) { $Root } else { $f.Base }
    $rel = $f.FullName.Substring($top.Length).TrimStart('\', '/')
    foreach ($line in [IO.File]::ReadAllLines($f.FullName, $Utf8)) {
        $n++
        if ($line -match 'lint-ok') { continue }
        if ($offsetRe.IsMatch($line)) {
            $problems.Add("${rel}:${n}: a ternary inside a product in an anchor offset did not update offscreen (T-260); write 'cond ? a * u : b * u', see shell/PATTERNS.md")
        }
        $m = $re.Match($line)
        if ($m.Success) {
            $problems.Add("${rel}:${n}: property '$($m.Groups[1].Value)' already exists in QQuickItem (rename it, or '// lint-ok: not an Item')")
        }
    }
}
foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
if ($problems.Count -gt 0) { exit 1 }
Write-Host "    ok: no QML property shadows a QQuickItem member"
exit 0
