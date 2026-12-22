# Shared by the QML/C++ text lints (dot-source it): lint-tokens.ps1, lint-kit-boundary.ps1, lint-glyph-actions.ps1,
# lint-setting-notes.ps1, lint-qml-members.ps1, lint-tests.ps1, lint-translations.ps1, lint-hint-resolver.ps1.
# Works on Windows PowerShell 5.1 and on pwsh (Linux). Brings lib-lint.ps1 (Assert-Read, Run-Native, Get-CSharpType) along.
. (Join-Path $PSScriptRoot "lib-lint.ps1")

# The text with every // and /* */ comment turned into spaces (same offsets, newlines kept), so a rule
# matches code only and a match's index still points at the right line. Strings are kept as they are
# (a "//" inside a string is not a comment).
function ConvertTo-CodeOnly([string]$raw) {
    $sb = New-Object System.Text.StringBuilder
    $i = 0; $n = $raw.Length
    while ($i -lt $n) {
        $c = $raw[$i]; $d = if ($i + 1 -lt $n) { $raw[$i + 1] } else { [char]0 }
        if ($c -eq '/' -and $d -eq '/') {
            while ($i -lt $n -and $raw[$i] -ne "`n" -and $raw[$i] -ne "`r") { [void]$sb.Append(' '); $i++ }
        } elseif ($c -eq '/' -and $d -eq '*') {
            while ($i -lt $n -and -not ($raw[$i] -eq '*' -and $i + 1 -lt $n -and $raw[$i + 1] -eq '/')) {
                [void]$sb.Append($(if ($raw[$i] -eq "`n" -or $raw[$i] -eq "`r") { $raw[$i] } else { ' ' })); $i++
            }
            if ($i -lt $n) { [void]$sb.Append('  '); $i += 2 }
        } elseif ($c -eq '"' -or $c -eq "'") {
            [void]$sb.Append($c); $i++
            while ($i -lt $n -and $raw[$i] -ne $c -and $raw[$i] -ne "`n") {
                if ($raw[$i] -eq '\' -and $i + 1 -lt $n) { [void]$sb.Append($raw[$i]); $i++ }
                [void]$sb.Append($raw[$i]); $i++
            }
            if ($i -lt $n) { [void]$sb.Append($raw[$i]); $i++ }
        } else { [void]$sb.Append($c); $i++ }
    }
    return $sb.ToString()
}

# The first-party apps' folders (RUY-1408): apps/<app>/<Sub> under $Root for every app that has one, in name
# order (apps/<app> itself without -Sub). The lints that read the console's QML and C++ add them to shell/ and
# shell/kit/, so an app is held to the same rules.
function Get-AppFolders([string]$Root, [string]$Sub = "") {
    $apps = Join-Path $Root "apps"
    if (-not (Test-Path -LiteralPath $apps)) { return @() }
    $out = @()
    foreach ($a in (Get-ChildItem -LiteralPath $apps -Directory | Sort-Object Name)) {
        $p = if ($Sub) { Join-Path $a.FullName $Sub } else { $a.FullName }
        if (Test-Path -LiteralPath $p -PathType Container) { $out += $p }
    }
    return $out
}

# The console's QML folders the QML lints read by default: shell/qml, RuyaKit's shell/kit/qml and every app's
# apps/<app>/qml under $Root (RUY-1408).
function Get-ConsoleQmlFolders([string]$Root) {
    return @((Join-Path (Join-Path $Root "shell") "qml"), (Join-Path (Join-Path (Join-Path $Root "shell") "kit") "qml")) + @(Get-AppFolders $Root "qml")
}
