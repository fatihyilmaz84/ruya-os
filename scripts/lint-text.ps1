# Text lint: every tracked text file is valid UTF-8 and has no stray control characters.
# Catches the two ways host tools have corrupted files before (root CLAUDE.md, pitfalls):
# Python writing cp1252 ("§" became a lone 0xA7 byte, T-107) and backslash escapes turned
# into control characters by heredocs or string literals ("\v", "\t", "\r", T-121).
# Flags: invalid UTF-8, any C0 control character other than LF and the CR of a CRLF, DEL,
# and tabs. Files git treats as binary are skipped.
#
# Used by dev.ps1 (test) and by the CI workflow. Works on Windows PowerShell 5.1 and on
# pwsh (Linux). Exit code 0 = clean, 1 = findings.
#
#   .\scripts\lint-text.ps1
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
$strict = New-Object System.Text.UTF8Encoding($false, $true)
$bad = '[\x00-\x09\x0B\x0C\x0E-\x1F\x7F]|\r(?!\n)'
$names = @{ 9 = 'tab'; 11 = '\v'; 12 = '\f'; 13 = 'lone \r'; 127 = 'DEL' }
# Patches against upstream sources (image/qt/*.patch, T-358) carry the upstream's tabs (diff
# headers, Makefile-style lines): tabs are allowed there, every other control character is not.
$badNoTab = '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]|\r(?!\n)'
$tabsAllowed = '^image/qt/[^/]+\.patch$'
# Upstream licence texts shipped with a runner (image/play/runners/<Name>/licences/, RUY-37) stay
# verbatim: the GNU texts carry tabs and page breaks (\f). Every other control character is refused.
$badNoTabFf = '[\x00-\x08\x0B\x0E-\x1F\x7F]|\r(?!\n)'
$tabsFfAllowed = '^image/play/runners/[^/]+/licences/'

# Binary = a NUL byte in the file. Not git's "-text": git also calls a file with a lone CR
# binary, which is exactly the corruption this lint exists to catch (d09da99).
$list = Run-Native "git" @("-C", $Repo, "ls-files")
if ($list.code -ne 0) { throw "git ls-files failed ($($list.code)): $($list.out)" }
$files = @($list.out -split "`n" | Where-Object { $_ })
Assert-Read $files.Count "tracked files in $Repo"
$findings = 0
foreach ($f in $files) {
    $path = Join-Path $Repo $f
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    if ([Array]::IndexOf($bytes, [byte]0) -ge 0) { continue }
    try { $text = $strict.GetString($bytes) }
    catch {
        Write-Host "    ${f}: not valid UTF-8 (a cp1252 write? pass encoding=`"utf-8`")" -ForegroundColor Yellow
        $findings++
        continue
    }
    $line = 1
    $last = 0
    $pattern = if ($f -match $tabsAllowed) { $badNoTab } elseif ($f -match $tabsFfAllowed) { $badNoTabFf } else { $bad }
    foreach ($m in [regex]::Matches($text, $pattern)) {
        $line += ([regex]::Matches($text.Substring($last, $m.Index - $last), "`n")).Count
        $last = $m.Index
        $code = [int][char]$m.Value
        $what = if ($names.ContainsKey($code)) { $names[$code] } else { '0x{0:X2}' -f $code }
        Write-Host "    ${f}:${line}: control character $what" -ForegroundColor Yellow
        $findings++
    }
    # A merge conflict sealed into a commit (lead-7: the T-360 merge, 03-services-and-apps.md).
    # The three markers at a line start, each followed by a space or the end of the line.
    foreach ($m in [regex]::Matches($text, '(?m)^(<{7}|={7}|>{7})( |\r?$)')) {
        $at = ([regex]::Matches($text.Substring(0, $m.Index), "`n")).Count + 1
        Write-Host "    ${f}:${at}: merge conflict marker '$($m.Groups[1].Value)'" -ForegroundColor Yellow
        $findings++
    }
}
if ($findings -gt 0) {
    Write-Host "    Fix these bytes. Write text with backslashes through the Write/Edit tools, not heredocs or sed."
    exit 1
}
exit 0
