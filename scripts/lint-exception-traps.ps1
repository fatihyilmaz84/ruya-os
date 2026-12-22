# Exception trap lint (RUY-2051): a check that dies must never read as a check that passed. PowerShell prints a
# statement-terminating error (an unknown type, a failed .NET call or cast, a missing command) and goes on with the
# next statement, so a lint skipped its own check and ended with its last line, `exit 0`; in Windows PowerShell 5.1
# and pwsh, with `-File` (CI) as well as with `&` (dev.ps1).
#
# The one way: the line in $TrapLine below, right after param(). A trap belongs to the script it stands in (one in a
# dot-sourced file covers that file only), so each script has its own copy, and this lint keeps the copies equal.
# It is asked of every scripts\lint-*.ps1 and of $Others: the other checks of CI, dev.ps1 and the two gates.
#   Reaches the trap: `throw`, -ErrorAction Stop, .NET, type and cast errors, an unknown command or parameter, in any
#   function, pipeline or `&` script below it.
#   Does not: a cmdlet's own error (Get-Content of a missing file), native stderr, an error in a Sort-Object or
#   Select-Object expression, `exit`.
# -SelfTest: scripts without the line, with a changed one or with one in a function only are found; a planted unknown
# type, throw and exit 1 end non-zero in this same PowerShell with -File.
#
#   .\scripts\lint-exception-traps.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }

$TrapLine = 'trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }'
$Others = @("api-changelog.ps1", "conformance.ps1", "scan-secrets.ps1", "dev.ps1", "merge-gate.ps1", "push-main.ps1")

# "" when the script has the trap at its top level, else what is wrong.
function Get-TrapProblem([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return "is missing" }
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
    if ($errors) { return "does not parse: $($errors[0].Message)" }
    $traps = @($ast.EndBlock.Traps | Where-Object { $_ })
    if ($traps.Count -eq 0) { return "has no trap at its top level" }
    if ($traps.Count -gt 1 -or $traps[0].Extent.Text -cne $TrapLine) { return "has another trap than the shared line" }
    return ""
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-traps-" + [guid]::NewGuid().ToString("N"))
    $problems = @()
    try {
        New-Item -ItemType Directory -Force $tmp | Out-Null
        $file = Join-Path $tmp "lint-planted.ps1"
        $body = 'function Check { switch ($Kind) { "type" { [Ruya.NoSuchType]::Check() } "throw" { throw "planted" } "exit" { exit 1 } } }' + "`nCheck`nexit 0`n"
        $cases = [ordered]@{
            "the shared line" = @("$TrapLine`n$body", "^$")
            "no trap" = @($body, "no trap")
            "a trap in a function" = @("function F {`n$TrapLine`n}`n$body", "no trap")
            "a trap that goes on" = @("trap { continue }`n$body", "another trap")
            "a syntax error" = @("$TrapLine`nif (", "does not parse")
        }
        foreach ($k in $cases.Keys) {
            [IO.File]::WriteAllText($file, "param([string]`$Kind)`n" + $cases[$k][0])
            $said = Get-TrapProblem $file
            if ($said -notmatch $cases[$k][1]) { $problems += "$k : '$said'" }
        }
        # Run, with the shared line and without: "without, type" shows the hole the line closes.
        $shell = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        foreach ($with in $true, $false) {
            [IO.File]::WriteAllText($file, "param([string]`$Kind)`n$(if ($with) { "$TrapLine`n" })$body")
            foreach ($kind in "none", "type", "throw", "exit") {
                $text = & $shell -NoProfile -File $file $kind 2>&1 | Out-String
                $green = ($LASTEXITCODE -eq 0)
                if ($green -ne ($kind -eq "none" -or (-not $with -and $kind -eq "type"))) { $problems += "$kind, with the line: $with : exit $LASTEXITCODE" }
                if ($with -and $kind -in "type", "throw" -and $text -notmatch "FAILED: lint-planted\.ps1 stopped by an exception: ") { $problems += "$kind : no FAILED line: $text" }
            }
        }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    if ($problems) { Write-Host "    lint-exception-traps self-test: $($problems -join "`n    ")" -ForegroundColor Yellow; exit 1 }
    Write-Host "    lint-exception-traps self-test: ok (PowerShell $($PSVersionTable.PSVersion): an unknown type, a throw and an exit 1 end non-zero)"
    exit 0
}

$names = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter "lint-*.ps1" | ForEach-Object { $_.Name }) + $Others
$bad = @(foreach ($n in $names) { $why = Get-TrapProblem (Join-Path $PSScriptRoot $n); if ($why) { "scripts/$n $why" } })
if ($bad) {
    $bad | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    Write-Host "    An exception must end these scripts with exit 1. Put this line right after param():" -ForegroundColor Yellow
    Write-Host "    $TrapLine" -ForegroundColor Yellow
    exit 1
}
Write-Host "    lint-exception-traps: ok ($($names.Count) scripts end with exit 1 on an uncaught exception)"
exit 0
