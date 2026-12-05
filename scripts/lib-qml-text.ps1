# Shared by the QML/C++ text lints (dot-source it): lint-tokens.ps1, lint-kit-boundary.ps1.
# Works on Windows PowerShell 5.1 and on pwsh (Linux).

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
