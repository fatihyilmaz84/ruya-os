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
# So a lint could pass on an input that was not there (RUY-2054). Every scripts\lint-*.ps1 has $StopLine right after the
# trap; for a tool's exit code and for "there was nothing to read" it uses lib-lint.ps1 (Run-Native, Assert-Read).
# Three more ways a check ends unseen (RUY-1998), found in every scripts\*.ps1 (Get-FlowProblems):
#   - a `break` or `continue` with no loop or switch around it in its own function or script block: it leaves the caller's
#     loop or switch, or ends the script with exit 0. Use `return`.
#   - an `exit` in a function of dev.ps1 or of a script another one dot-sources: it ends the caller. dev.ps1 has Stop-Run.
#   - a Verb-Noun command that is no cmdlet and no function of any script here (Windows PowerShell only: CI's pwsh on Linux
#     lacks Windows' cmdlets). It would be an exception, but only once the run gets there.
# -SelfTest: scripts without the line, with a changed one or with one in a function only are found; a planted unknown
# type, throw, missing file and exit 1 end non-zero in this same PowerShell with -File, a harmless line on a tool's stderr
# does not; and every lint is run in a checkout that has this one's folders but none of their files: each must end red.
#
#   .\scripts\lint-exception-traps.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

$TrapLine = 'trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }'
$StopLine = '$ErrorActionPreference = "Stop"'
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
    if ((Split-Path -Leaf $Path) -like "lint-*" -and "$(@($ast.EndBlock.Statements)[0])" -cne $StopLine) { return "does not start with the Stop line" }
    return ""
}

# The files' syntax trees: path -> tree. A file that does not parse is left out here (a lint or a run finds it).
function Get-Trees([string[]]$Paths) {
    $trees = [ordered]@{}
    foreach ($p in $Paths) {
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$errors)
        if (-not $errors) { $trees[$p] = $ast }
    }
    return $trees
}

# The name of the nearest parent of $Node that is one of $Types, and that parent; $null at the top of the script.
function Get-Around($Node, [string[]]$Types) {
    for ($p = $Node.Parent; $p; $p = $p.Parent) { foreach ($t in $Types) { if ($p -is "Management.Automation.Language.$t") { return $p } } }
}

function Get-FlowProblems($Trees) {
    $functions = @{}; $sourced = @{ "dev.ps1" = $true }; $commands = @()
    foreach ($path in $Trees.Keys) {
        foreach ($n in $Trees[$path].FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -or $n -is [Management.Automation.Language.CommandAst] }, $true)) {
            if ($n -is [Management.Automation.Language.FunctionDefinitionAst]) { $functions[$n.Name] = $true; continue }
            if ($n.InvocationOperator -eq "Dot" -and $n.Extent.Text -match '([\w-]+\.ps1)') { $sourced[$Matches[1]] = $true }
            if ($n.GetCommandName() -match '^[a-z]+-\w+$') { $commands += , @($path, $n) }
        }
    }
    foreach ($path in $Trees.Keys) {
        $file = Split-Path -Leaf $path
        foreach ($n in $Trees[$path].FindAll({ param($n) $n -is [Management.Automation.Language.BreakStatementAst] -or $n -is [Management.Automation.Language.ContinueStatementAst] -or $n -is [Management.Automation.Language.ExitStatementAst] }, $true)) {
            $at = "scripts/${file}:$($n.Extent.StartLineNumber)"
            if ($n -is [Management.Automation.Language.ExitStatementAst]) {
                $in = Get-Around $n "FunctionDefinitionAst"
                if ($sourced[$file] -and $in -and $in.Name -ne "Stop-Run") { "$at an exit in $($in.Name) ends the script that called it" }
            } elseif ((Get-Around $n "LoopStatementAst", "SwitchStatementAst", "TrapStatementAst", "ScriptBlockAst") -is [Management.Automation.Language.ScriptBlockAst]) {
                "$at '$($n.Extent.Text)' has no loop or switch around it in its own function or script block"
            }
        }
    }
    if ($PSVersionTable.PSEdition -ne "Desktop") { return }
    foreach ($c in $commands) {
        $name = $c[1].GetCommandName()
        if (-not $functions[$name] -and -not (Get-Command $name -ErrorAction SilentlyContinue)) { "scripts/$(Split-Path -Leaf $c[0]):$($c[1].Extent.StartLineNumber) no function or cmdlet is named $name" }
    }
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-traps-" + [guid]::NewGuid().ToString("N"))
    $problems = @()
    try {
        New-Item -ItemType Directory -Force $tmp | Out-Null
        $file = Join-Path $tmp "lint-planted.ps1"
        $body = 'function Check { switch ($Kind) { "type" { [Ruya.NoSuchType]::Check() } "throw" { throw "planted" } "file" { Get-Content -LiteralPath "no-such-file" } "exit" { exit 1 } } }' + "`nCheck`nexit 0`n"
        $cases = [ordered]@{
            "the shared lines" = @("$TrapLine`n$StopLine`n$body", "^$")
            "no Stop line" = @("$TrapLine`n$body", "Stop line")
            "the Stop line later" = @("$TrapLine`nGet-Content x`n$StopLine`n$body", "Stop line")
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
        # The flow rules: a library's text -> the finding, "" = none. check.ps1 dot-sources the library, inside a loop.
        $lib = Join-Path $tmp "lib-x.ps1"; $check = Join-Path $tmp "check.ps1"
        [IO.File]::WriteAllText($check, 'foreach ($i in 1, 2) { . (Join-Path $PSScriptRoot "lib-x.ps1"); Step-One }' + "`nfunction Get-Own { exit 1 }")
        $noLoop = "has no loop or switch around it"
        $flows = [ordered]@{
            'function Step-One { foreach ($i in 1) { if ($i) { break } }; do { continue } while ($false); switch (1) { 1 { break } } }' = ""
            'function Step-One { if ($true) { break } }' = "lib-x.ps1:1 'break' $noLoop"
            'function Step-One { if ($true) { continue } }' = "lib-x.ps1:1 'continue' $noLoop"
            'function Step-One { foreach ($i in 1) { 1 | ForEach-Object { break } } }' = "'break' $noLoop"
            'function Step-One { trap { continue }; Get-Own }' = ""
            'function Step-One { if ($true) { exit 0 } }' = "an exit in Step-One ends"
            'function Stop-Run { exit 2 }; function Step-One { return }' = ""
            'function Step-One { Get-Date; Step-Two }' = $(if ($PSVersionTable.PSEdition -eq "Desktop") { "no function or cmdlet is named Step-Two" } else { "" })
        }
        foreach ($k in $flows.Keys) {
            [IO.File]::WriteAllText($lib, $k)
            $said = @(Get-FlowProblems (Get-Trees $lib, $check)) -join "; "
            if ($(if ($flows[$k]) { -not $said.Contains($flows[$k]) } else { [bool]$said })) { $problems += "$k : '$said', wanted '$($flows[$k])'" }
        }
        # Run, with the shared line and without: "without, type" shows the hole the line closes.
        $shell = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        foreach ($with in $true, $false) {
            [IO.File]::WriteAllText($file, "param([string]`$Kind)`n$(if ($with) { "$TrapLine`n$StopLine`n" })$body")
            foreach ($kind in "none", "type", "throw", "file", "exit") {
                $r = Run-Native $shell @("-NoProfile", "-File", $file, $kind); $text = $r.out
                if (($r.code -eq 0) -ne ($kind -eq "none" -or (-not $with -and $kind -in "type", "file"))) { $problems += "$kind, with the lines: $with : exit $($r.code)" }
                if ($with -and $kind -in "type", "throw", "file" -and $text -notmatch "FAILED: lint-planted\.ps1 stopped by an exception: ") { $problems += "$kind : no FAILED line: $text" }
            }
        }
        # A tool that writes to stderr and ends with 0, in a lint whose output the caller redirects.
        $noise = Join-Path $tmp "noise.ps1"
        [IO.File]::WriteAllText($noise, '[Console]::Error.WriteLine("warning: harmless"); exit 0')
        [IO.File]::Copy((Join-Path $PSScriptRoot "lib-lint.ps1"), (Join-Path $tmp "lib-lint.ps1"))
        [IO.File]::WriteAllText($file, "param([string]`$Shell, [string]`$Noise)`n$TrapLine`n$StopLine`n" + '. (Join-Path $PSScriptRoot "lib-lint.ps1")' + "`n" +
            '$r = Run-Native $Shell @("-NoProfile", "-File", $Noise); if ($r.code -ne 0 -or $r.out -notmatch "harmless") { exit 1 }' + "`nexit 0`n")
        $text = & $file $shell $noise *>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { $problems += "a harmless line on stderr ended a lint: $text" }
        # Every lint, where its folders are there and its files are not. Left out: the lints whose files are scripts\ itself.
        $Repo = Split-Path -Parent $PSScriptRoot
        $tracked = Run-Native "git" @("-C", $Repo, "ls-files")
        if ($tracked.code -ne 0) { throw "git ls-files failed ($($tracked.code)): $($tracked.out)" }
        $hollow = Join-Path $tmp "hollow"
        foreach ($d in @($tracked.out -split "`n" | Where-Object { $_ -match "/" } | ForEach-Object { $_ -replace '/[^/]*$', '' } | Sort-Object -Unique)) { [void][IO.Directory]::CreateDirectory((Join-Path $hollow $d)) }
        Copy-Item (Join-Path $PSScriptRoot "*.ps1"), (Join-Path $PSScriptRoot "*.txt"), (Join-Path $PSScriptRoot "*.json") (Join-Path $hollow "scripts")
        $given = @{ "lint-test-members.ps1" = @{ RspFile = (Join-Path $hollow "none.rsp") } }
        $lints = @(Get-ChildItem -LiteralPath (Join-Path $hollow "scripts") -Filter "lint-*.ps1" | Where-Object { $_.Name -notin "lint-exception-traps.ps1", "lint-quick-callers.ps1", "lint-app-table.ps1" })
        foreach ($l in $lints) {
            $more = if ($given[$l.Name]) { $given[$l.Name] } else { @{} }
            $text = & $l.FullName @more 6>&1 | Out-String
            if ($LASTEXITCODE -eq 0) { $problems += "$($l.Name) passes in a checkout without files: $text" }
        }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    if ($problems) { Write-Host "    lint-exception-traps self-test: $($problems -join "`n    ")" -ForegroundColor Yellow; exit 1 }
    Write-Host "    lint-exception-traps self-test: ok (PowerShell $($PSVersionTable.PSVersion): an unknown type, a throw, a missing file and an exit 1 end non-zero, harmless stderr does not; $($lints.Count) lints end red without files; stray break and continue, exit in a function, unknown commands)"
    exit 0
}

$names = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter "lint-*.ps1" | ForEach-Object { $_.Name }) + $Others
$bad = @(foreach ($n in $names) { $why = Get-TrapProblem (Join-Path $PSScriptRoot $n); if ($why) { "scripts/$n $why" } })
if ($bad) {
    $bad | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    Write-Host "    An exception must end these scripts with exit 1, a cmdlet's error a lint too. Right after param() (the second line: lints):" -ForegroundColor Yellow
    Write-Host "    $TrapLine`n    $StopLine" -ForegroundColor Yellow
    exit 1
}
$trees = Get-Trees @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter "*.ps1" | ForEach-Object { $_.FullName })
$flow = @(Get-FlowProblems $trees)
if ($flow) { $flow | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }; exit 1 }
Write-Host "    lint-exception-traps: ok ($($names.Count) scripts end with exit 1 on an uncaught exception; no stray break, exit or unknown command in $($trees.Count))"
exit 0
