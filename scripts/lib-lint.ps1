# Shared by the lints (dot-source it right after the Stop line): a lint that read nothing must not pass (RUY-2054).
# Works on Windows PowerShell 5.1 and on pwsh (Linux).
#
# Every lint starts with $ErrorActionPreference = "Stop" (lint-exception-traps.ps1 asks for it), so a missing or
# unreadable file ends it red. Two things that line cannot do are here.

# A folder with nothing in it, or a filter that matches nothing any more, is no error to a cmdlet.
function Assert-Read([int]$Count, [string]$What) {
    if ($Count -le 0) { throw "found no ${What}: a lint that read nothing has checked nothing" }
}

# Runs a native tool whose stderr is wanted or may be redirected by a caller: Windows PowerShell 5.1 turns redirected
# stderr into error records, and under Stop the first one, a harmless warning too, ends the script. Only the exit code says
# whether the tool failed. Returns @{ code; out }, out = stdout and stderr as one text.
function Run-Native([string]$exe, [string[]]$arguments) {
    $old = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & $exe @arguments 2>&1 | ForEach-Object { "$_" }
        return @{ code = $LASTEXITCODE; out = ($out -join "`n") }
    } finally { $ErrorActionPreference = $old }
}
