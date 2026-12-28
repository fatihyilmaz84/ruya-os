# Translation lint: every .ts file in shell/i18n and shell/kit/i18n (RuyaKit's own catalogue) is complete (no type="unfinished" entries), so a
# shipped language never falls back to English for a string it should have (shell/CLAUDE.md,
# "Translations"). Refresh the files with the update_translations target, translate the new
# entries, then re-run this.
#
# With -LUpdateProject (dev.ps1 passes the build's lupdate project), the .ts files are first
# refreshed from the current sources into temporary copies, so a new or changed qsTr string whose
# .ts files were never refreshed fails too, as do entries left "vanished"/"obsolete" (lead review
# after T-109). The tracked files are not touched. Without it (CI's lint job has no build) only
# the committed files are checked.
#
# Used by dev.ps1 (shell, test) and by the CI workflow. Works on Windows PowerShell 5.1 and on
# pwsh (Linux). Exit code 0 = clean, 1 = findings.
#
# RUY-1165: a pad button's name is the word printed on the pad, the same in every language
# (04 section 6). The names below must keep their source as the translation in the contexts that
# name a button; Nintendo's + and - are symbols read as words and stay translated.
#
# RUY-2303: Turkish has one word for a controller, the one of the Settings page (04 section 3.2); "kumanda" is rejected, but for a TV remote ("uzaktan kumanda").
#
# -SelfCheck plants a translated name and that word in a temporary file and expects the lint to reject both.
#
#   .\scripts\lint-translations.ps1 [-I18nDir <dir>[,<dir>]] [-LUpdateProject <lupdate_project.json>[,<json>]] [-SelfCheck]
param(
    [string[]]$I18nDir,
    [string[]]$LUpdateProject,
    [switch]$SelfCheck
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

# The printed pad names, once, and the contexts whose entries for them are button names.
$PrintedPadNames = @("Create", "Menu", "View", "Options")
$PadNameContexts = @("Glyphs", "ButtonTestPage", "GameControls", "PadDiagram")

# Findings (strings) for every translated printed pad name and every other Turkish word for a controller under $Dir.
function Get-WordFindings([string]$Dir) {
    $files = @(Get-ChildItem $Dir -Filter *.ts)
    Assert-Read $files.Count "translation files in $Dir"
    foreach ($f in $files) {
        $doc = New-Object System.Xml.XmlDocument
        $doc.Load($f.FullName)
        foreach ($ctx in $doc.TS.context) {
            if ($doc.TS.language -like "tr*") {
                foreach ($m in $ctx.message) {
                    if ($m.SelectSingleNode("translation").InnerText -match "(?<!uzaktan )kumanda") {
                        "$($f.Name) $($ctx.name): '$($m.source)' says 'kumanda', not the shell's word for a controller"
                    }
                }
            }
            if ($PadNameContexts -notcontains $ctx.name) { continue }
            foreach ($m in $ctx.message) {
                if ($PrintedPadNames -notcontains $m.source) { continue }
                $t = if ($m.translation -is [string]) { $m.translation } else { $m.translation.InnerText }
                if ($t -and $t -ne $m.source) {
                    "$($f.Name) $($ctx.name): pad button name '$($m.source)' is translated as '$t' (it stays as printed)"
                }
            }
        }
    }
}

if ($SelfCheck) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ruya-padnames-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    $ts = '<?xml version="1.0" encoding="utf-8"?><TS version="2.1" language="tr_TR"><context><name>PadDiagram</name><message><source>Options</source><translation>{0}</translation></message><message><source>Home</source><translation>Ana ekran</translation></message></context></TS>'
    Set-Content -Path (Join-Path $tmp "a.ts") -Value ($ts -f "Se&#231;enekler") -Encoding UTF8
    $planted = @(Get-WordFindings $tmp).Count
    Set-Content -Path (Join-Path $tmp "a.ts") -Value ($ts -f "Options") -Encoding UTF8
    $clean = @(Get-WordFindings $tmp).Count
    Set-Content -Path (Join-Path $tmp "a.ts") -Value (($ts -f "Options") -replace "Ana ekran", "Kumandam") -Encoding UTF8
    $word = @(Get-WordFindings $tmp).Count
    Set-Content -Path (Join-Path $tmp "a.ts") -Value (($ts -f "Options") -replace "Ana ekran", "Uzaktan kumanda") -Encoding UTF8
    $remote = @(Get-WordFindings $tmp).Count
    Remove-Item -Recurse -Force $tmp
    if ($planted -eq 1 -and $clean -eq 0 -and $word -eq 1 -and $remote -eq 0) { exit 0 }
    Write-Host "    word self-check failed (planted name $planted findings, clean $clean, the other word for a controller $word, a TV remote $remote)" -ForegroundColor Red
    exit 1
}

$Repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")
# The shell's catalogues, RuyaKit's (RUY-1404) and every app's apps/<app>/i18n (RUY-1408): each its own folder
# and, with -LUpdateProject, its own lupdate project (same order; dev.ps1 passes both lists).
if (-not $I18nDir) { $I18nDir = @((Join-Path (Join-Path $Repo "shell") "i18n"), (Join-Path (Join-Path (Join-Path $Repo "shell") "kit") "i18n")) + @(Get-AppFolders $Repo "i18n") }
if ($LUpdateProject -and $LUpdateProject.Count -ne $I18nDir.Count) {
    Write-Host "    -LUpdateProject needs one project per catalogue folder ($($I18nDir.Count))" -ForegroundColor Red
    exit 1
}
$Pattern = if ($LUpdateProject) { 'type="(unfinished|vanished|obsolete)"' } else { 'type="unfinished"' }
$hits = @()
$wordFindings = @()
for ($k = 0; $k -lt $I18nDir.Count; $k++) {
    $dir = (Resolve-Path $I18nDir[$k]).Path
    $CheckDir = $dir
    if ($LUpdateProject) {
        $project = $LUpdateProject[$k]
        if (-not (Test-Path $project)) {
            Write-Host "    lupdate project not found: $project (build the shell first)" -ForegroundColor Red
            exit 1
        }
        $CheckDir = Join-Path ([System.IO.Path]::GetTempPath()) ("ruya-i18n-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $CheckDir | Out-Null
        Copy-Item (Join-Path $dir "*.ts") $CheckDir
        $copies = @(Get-ChildItem $CheckDir -Filter *.ts | ForEach-Object { $_.FullName })
        # lupdate prints progress (and harmless parser noise) on stderr; only its exit code matters.
        $r = Run-Native "lupdate" (@("-project", $project, "-ts") + $copies + @("-locations", "none"))
        if ($r.code -ne 0) {
            $r.out -split "`n" | ForEach-Object { Write-Host "    $_" }
            Write-Host "    lupdate failed" -ForegroundColor Red
            Remove-Item -Recurse -Force $CheckDir
            exit 1
        }
    }
    $dirHits = @(Get-ChildItem $CheckDir -Filter *.ts | Select-String -Pattern $Pattern)
    foreach ($h in $dirHits) {
        $what = if ($h.Line -match 'unfinished') { "unfinished translation" } else { "vanished/obsolete entry (delete it)" }
        $source = ""
        if ($h.LineNumber -ge 2) {
            $prev = (Get-Content $h.Path)[$h.LineNumber - 2]
            if ($prev -match '<source>(.*)</source>') { $source = " `"$($Matches[1])`"" }
        }
        Write-Host "    $($h.Filename)$source : $what" -ForegroundColor Yellow
    }
    $hits += $dirHits
    $dirWords = @(Get-WordFindings $CheckDir)
    foreach ($p in $dirWords) { Write-Host "    $p" -ForegroundColor Yellow }
    $wordFindings += $dirWords
    if ($CheckDir -ne $dir) { Remove-Item -Recurse -Force $CheckDir }
}
if ($wordFindings.Count -gt 0) {
    Write-Host "    A printed pad button name keeps its source as the translation (04 section 6); a controller has one Turkish word."
    exit 1
}
if ($hits.Count -gt 0) {
    if ($LUpdateProject) {
        Write-Host "    Refresh the .ts files: cmake --build shell\build-win --config Release --target update_translations"
    }
    Write-Host "    Translate the entries above (a source string that stays English still needs its own copy as the translation)."
    exit 1
}
exit 0
