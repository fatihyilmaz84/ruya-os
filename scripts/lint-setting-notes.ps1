# Settings note lint (RUY-590): a note under a setting row in a Settings pane is a `SettingNote`
# (shell/kit/qml/controls/SettingNote.qml, RuyaKit, 04 section 5), never a raw `Text` that repeats its look.
# A raw `Text { ... }` block in qml\*Pane.qml that sets both `Theme.typeCaption` and `Text.Wrap` is
# that note written out again (one copy drifting to `textDim` broke the contrast rule once, 04 3.1).
# Notes with inline glyphs (a Row of Text without Text.Wrap) are not flagged.
#
#   .\scripts\lint-setting-notes.ps1 [-QmlDir <dir>] [-Root <repo>]
#   (default: shell\qml, shell\kit\qml and every app's apps\<app>\qml, RUY-1408, of -Root, this repo)
# Also flagged (RUY-591): a one-line `Text { ...; wrapMode: Text.Wrap }`, a `Text { id: n` opener (the
# properties start on the opener's line) and `Text.WordWrap`.
param([string[]]$QmlDir, [string]$Root = (Split-Path -Parent $PSScriptRoot))
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")
if (-not $QmlDir) { $QmlDir = Get-ConsoleQmlFolders $Root }
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$problems = New-Object System.Collections.Generic.List[string]
$files = @($QmlDir | ForEach-Object { Get-ChildItem $_ -Filter *Pane.qml })
Assert-Read $files.Count "*Pane.qml in $($QmlDir -join ', ')"
foreach ($f in $files) {
    $lines = [IO.File]::ReadAllLines($f.FullName, $Utf8)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -notmatch '^(\s*)Text \{(.*)$') { continue }
        $indent = $Matches[1]
        $rest = $Matches[2]
        $caption = ($rest -match 'Theme\.typeCaption'); $wrap = ($rest -match 'Text\.(Word)?Wrap')
        if ($rest -notmatch '\}\s*$') {
            for ($j = $i + 1; $j -lt $lines.Count -and $lines[$j] -ne "$indent}"; $j++) {
                if ($lines[$j] -match 'Theme\.typeCaption') { $caption = $true }
                if ($lines[$j] -match 'Text\.(Word)?Wrap') { $wrap = $true }
            }
        }
        if ($caption -and $wrap) {
            $problems.Add("$($f.Name):$($i + 1): a raw Text note under a row; use SettingNote (shell/kit/qml/controls/SettingNote.qml, 04 section 5)")
        }
    }
}
if ($problems.Count -gt 0) {
    foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    setting notes: ok"
exit 0
