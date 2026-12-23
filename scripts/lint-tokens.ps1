# Token lint: components take durations and colours from Theme tokens (shell/CLAUDE.md).
# Flags, in shell/qml, shell/kit/qml and apps/*/qml outside Theme.qml and the theme sets (themes/): a literal
# "duration: <non-zero number>", a quoted hex colour, a quoted colour name ("white", "black", ... ;
# "transparent" is allowed), Qt.rgba(...), Qt.hsla(...), Qt.hsva(...), a literal "font.pixelSize: <digit>"
# (use Theme.type*), Font.AllUppercase / Font.AllLowercase (they ignore the UI language: Turkish I; use CapsText.upper, RUY-804) and .toUpperCase( (same reason; an id or address may carry token-ok). Colours must come from Theme so every colour theme (T-209) reaches every screen.
# Outside the kit also `ArtCard {` and `cardArtHeight(`: a game or an app is a 2:3 CoverCard everywhere (04 5.13, RUY-2083).
# A line opts out with a trailing "// token-ok: <reason>". It also checks that the token list of the
# themes (Themes.tokenNames) is exactly the `required property` list of ThemeSet.qml.
#
# Used by dev.ps1 (shell, test) and by the CI workflow. Works on Windows PowerShell 5.1 and
# on pwsh (Linux). Exit code 0 = clean, 1 = findings.
#
#   .\scripts\lint-tokens.ps1 [-QmlDir <dir>[,<dir>]] [-Root <repo>]
# default: shell/qml, shell/kit/qml (RuyaKit) and every app's apps/<app>/qml (RUY-1408) of -Root (this repo)
param(
    [string[]]$QmlDir,
    [string]$Root = (Split-Path -Parent $PSScriptRoot)
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"

$Repo = $Root
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")
if (-not $QmlDir) { $QmlDir = Get-ConsoleQmlFolders $Repo }
$Roots = @($QmlDir | ForEach-Object { (Resolve-Path $_).Path })

$colourNames = 'white|black|red|green|blue|yellow|orange|purple|violet|pink|brown|gray|grey|cyan|magenta|navy|teal|silver|gold|lime|maroon|olive|aqua|fuchsia|indigo|crimson|coral|salmon|tomato|khaki'
$patterns = 'duration\s*:\s*\d*[1-9]', '["'']#[0-9a-fA-F]{3,8}["'']', "[`"']($colourNames)[`"']", 'Qt\.(rgba|hsla|hsva)\(', 'font\.pixelSize\s*:\s*\(?\s*\d', 'Font\.All(Upper|Lower)case', '\.toUpperCase\('
# Theme.qml and the theme sets are where colours are defined.
# "themes" counts only as a directory directly under a scanned root, not anywhere in the path.
function Test-Skipped($f, [string]$root) { return ($f.Name -eq "Theme.qml") -or ($f.FullName.Substring($root.Length) -match '^[\\/]themes[\\/]') }
# Each scanned root's .qml files that the rules cover: @{ Root; File }.
$files = @(foreach ($r in $Roots) {
    $qml = @(Get-ChildItem $r -Recurse -Filter *.qml)
    Assert-Read $qml.Count "QML files under $r"
    $qml | Where-Object { -not (Test-Skipped $_ $r) }
})
$hits = @($files | Select-String -Pattern $patterns -CaseSensitive |
    Where-Object { $_.Line -notmatch 'token-ok:' })
$wideHits = @($files | Where-Object { $_.FullName -notmatch '[\\/]kit[\\/]qml[\\/]' } |
    Select-String -Pattern '\bArtCard\s*\{', '\bcardArtHeight\(' -CaseSensitive | Where-Object { $_.Line -notmatch 'token-ok:' })
foreach ($h in ($hits + $wideHits)) {
    $rel = $h.Path
    if ($rel.StartsWith($Repo)) { $rel = $rel.Substring($Repo.Length).TrimStart('\', '/') }
    Write-Host "    ${rel}:$($h.LineNumber): $($h.Line.Trim())" -ForegroundColor Yellow
}
# Weight rule (04 section 3.2): the innermost { } block that sizes text with Theme.typeHero,
# typeDisplay, typeTitle, typeHeadline or typeMicro needs a font.weight.
$weightHits = @()
foreach ($f in $files) {
    $raw = [IO.File]::ReadAllText($f.FullName)
    # Comments become spaces (same offsets, newlines kept), so a commented-out font.weight can't count.
    $text = ConvertTo-CodeOnly $raw
    # The value may continue on the next line (Theme.type* on line two is still checked).
    foreach ($m in [regex]::Matches($text, 'font\.pixelSize\s*:[^\r\n;}]*(?:\r?\n[^\r\n;}]*)?Theme\.type(Hero|Display|Title|Headline|Micro)\b')) {
        $a = 0; $depth = 0
        for ($k = $m.Index - 1; $k -ge 0; $k--) {
            $c = $text[$k]
            if ($c -eq '}') { $depth++ } elseif ($c -eq '{') { if ($depth -eq 0) { $a = $k; break }; $depth-- }
        }
        $b = $text.Length; $depth = 0
        for ($k = $m.Index; $k -lt $text.Length; $k++) {
            $c = $text[$k]
            if ($c -eq '{') { $depth++ } elseif ($c -eq '}') { if ($depth -eq 0) { $b = $k; break }; $depth-- }
        }
        # Only this item's own properties count: drop nested { } child blocks, innermost first.
        $block = $text.Substring($a, $b - $a).Substring(1)
        do { $prev = $block; $block = [regex]::Replace($block, '\{[^{}]*\}', ' ') } while ($block -ne $prev)
        # token-ok is a comment, so look for it in the raw line (same offsets as $text).
        $lineStart = $raw.LastIndexOf("`n", $m.Index) + 1
        $lineEnd = $raw.IndexOf("`n", $m.Index); if ($lineEnd -lt 0) { $lineEnd = $raw.Length }
        if ($block -notmatch 'font\.weight\s*:' -and $raw.Substring($lineStart, $lineEnd - $lineStart) -notmatch 'token-ok:') {
            $ln = ($text.Substring(0, $m.Index) -split "`n").Count
            $rel = $f.FullName
            if ($rel.StartsWith($Repo)) { $rel = $rel.Substring($Repo.Length).TrimStart('\', '/') }
            $weightHits += "${rel}:${ln}: Theme.type* step without font.weight"
        }
    }
}
foreach ($w in $weightHits) { Write-Host "    $w" -ForegroundColor Yellow }
if ($weightHits.Count -gt 0) { Write-Host "    Add font.weight: Theme.weightLight (Hero, Display) or Theme.weightDemiBold (Title, Headline, Micro)." }
if ($hits.Count -gt 0) {
    Write-Host "    Move these into Theme.qml tokens (and the theme sets), or add '// token-ok: <reason>'. Capitals: CapsText.upper(text), not Font.AllUppercase or .toUpperCase()."
}
if ($wideHits.Count -gt 0) {
    Write-Host "    A game or an app is a CoverCard (2:3, 04 5.13). For a picture that is not an item's card add '// token-ok: <what it is>'."
}
# Theme sets: ThemeSet.qml (required properties) and Themes.tokenNames must list the same tokens.
$setHits = @()
$sets = 0
foreach ($r in $Roots) {
    $setFile = Join-Path (Join-Path $r "themes") "ThemeSet.qml"
    $setsFile = Join-Path (Join-Path $r "themes") "Themes.qml"
    if (-not ((Test-Path $setFile) -and (Test-Path $setsFile))) { continue }
    $sets++
    $declared = @([regex]::Matches([IO.File]::ReadAllText($setFile), 'required\s+property\s+(?:color|real|bool|int)\s+(\w+)') | ForEach-Object { $_.Groups[1].Value })
    $listText = [regex]::Match([IO.File]::ReadAllText($setsFile), 'tokenNames:\s*\[(.*?)\]', 'Singleline').Groups[1].Value
    $listed = @([regex]::Matches($listText, '"(\w+)"') | ForEach-Object { $_.Groups[1].Value })
    foreach ($n in $declared) { if ($n -ne "key" -and $n -ne "label" -and $listed -notcontains $n) { $setHits += "ThemeSet.qml declares '$n' but Themes.tokenNames does not list it" } }
    foreach ($n in $listed) { if ($declared -notcontains $n) { $setHits += "Themes.tokenNames lists '$n' which ThemeSet.qml does not declare" } }
    foreach ($g in ($listed | Group-Object | Where-Object { $_.Count -gt 1 })) { $setHits += "Themes.tokenNames lists '$($g.Name)' twice" }
}
if (-not $PSBoundParameters.ContainsKey("QmlDir")) { Assert-Read $sets "themes/ThemeSet.qml with Themes.qml under $($Roots -join ', ')" }
foreach ($w in $setHits) { Write-Host "    $w" -ForegroundColor Yellow }
if ($hits.Count -gt 0 -or $wideHits.Count -gt 0 -or $weightHits.Count -gt 0 -or $setHits.Count -gt 0) {
    exit 1
}
exit 0
