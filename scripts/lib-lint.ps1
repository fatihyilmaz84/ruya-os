# Shared by the lints (dot-source it right after the Stop line): a lint that read nothing must not pass (RUY-2054).
# Works on Windows PowerShell 5.1 and on pwsh (Linux).
#
# Every lint starts with $ErrorActionPreference = "Stop" (lint-exception-traps.ps1 asks for it), so a missing or
# unreadable file ends it red. Two things that line cannot do are here, and the lints' C#.

# A folder with nothing in it, or a filter that matches nothing any more, is no error to a cmdlet.
function Assert-Read([int]$Count, [string]$What) {
    if ($Count -le 0) { throw "found no ${What}: a lint that read nothing has checked nothing" }
}

# The name of the .ps1 that a command (CommandAst) runs: written in the call (`. (Join-Path $Folder "x.ps1")`, `& .\x.ps1`),
# whatever the folder. $null: the command runs no script, or a variable names it.
function Get-CalledScript($Command) {
    $what = $Command.CommandElements[0]
    if ($what -isnot [Management.Automation.Language.ScriptBlockExpressionAst] -and $what.Extent.Text -match '([\w-]+\.ps1)') { return $Matches[1] }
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

# The class $Name out of C# source (C# 5 only: Windows PowerShell 5.1 compiles with the .NET Framework compiler). A loaded
# type stays for the life of the PowerShell process, so its name carries a hash of the source: a changed lint runs its new
# code also in a session that ran the old one, as revert-check.ps1's do (RUY-2080).
function Get-CSharpType([string]$Name, [string]$Source) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Source)) } finally { $sha.Dispose() }
    $space = "Lint_" + ([BitConverter]::ToString($hash, 0, 8) -replace '-', '')
    if (-not ("$space.$Name" -as [type])) { Add-Type -TypeDefinition "namespace $space {`n$Source`n}" }
    return ("$space.$Name" -as [type])
}
