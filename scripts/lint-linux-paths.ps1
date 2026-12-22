# Linux path lint (RUY-2186): CI runs our lints with pwsh on Linux, where .NET takes a backslash as part of a file name.
# [IO.File]::WriteAllText("$dir\a.txt", ...) then writes a file named `dir\a.txt` beside the folder: green on Windows, red
# on main. Join-Path and the cmdlets take both, so only the paths given to .NET are looked at.
#
# Read: the scripts that .github\workflows\ci.yml runs with pwsh, and those they dot-source or run with `&` (the call names
# the .ps1; the folder may be any variable). Not followed: a script named only by a variable, or handed to another
# PowerShell with -File (vm-queue.ps1 does so with `powershell`, which is Windows only).
# A finding: a string with a backslash in a path argument of a call on an [IO.*] type or of `New-Object IO.*`: written there,
# in a part of a joined or expanded string, or in the variable's value (the assignment, `foreach` or parameter default
# nearest above it in its function, then in the script; `+=` adds to the ones before).
# Not seen: a path that a function, a command, a property or a pipeline gives.
# -SelfTest: wrong and right calls, and which scripts are read.
#
#   .\scripts\lint-linux-paths.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

$IoType = '^(System\.)?IO\.'
# The IO types whose string is a text or a message, not a path.
$TextType = '(Exception|StringReader)$'
# How many of a method's first arguments are paths; every other method: one.
$PathArguments = @{ Copy = 2; Move = 2; Replace = 3; CreateFromDirectory = 2; ExtractToDirectory = 2; ExtractToFile = 2; Combine = 99; Join = 99; CreateEntryFromFile = 99 }

# The function a node stands in, $null at the script's own level.
function Get-Function($Node) {
    for ($p = $Node.Parent; $p; $p = $p.Parent) { if ($p -is [Management.Automation.Language.FunctionDefinitionAst]) { return $p } }
}

# A variable's name without its scope, and whether that scope is the script's (or the global one).
function Split-VariableName($Variable) {
    $path = $Variable.VariablePath.UserPath
    return ($path -replace '^(script|global|local|private):', ''), ($path -match '^(script|global):')
}

# The values given to variables in a script: { Name; At (offset); In (function); Adds (`+=`); Value (its tree, or $null) }.
function Get-Values($Ast) {
    foreach ($n in $Ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -or $n -is [Management.Automation.Language.ForEachStatementAst] -or $n -is [Management.Automation.Language.ParameterAst] }, $true)) {
        $to, $value = if ($n -is [Management.Automation.Language.AssignmentStatementAst]) { $n.Left, $n.Right }
            elseif ($n -is [Management.Automation.Language.ForEachStatementAst]) { $n.Variable, $n.Condition }
            else { $n.Name, $n.DefaultValue }
        if ($to -is [Management.Automation.Language.ConvertExpressionAst]) { $to = $to.Child }
        if ($to -is [Management.Automation.Language.VariableExpressionAst]) {
            $name, $wide = Split-VariableName $to
            [pscustomobject]@{ Name = $name; At = $n.Extent.StartOffset; In = $(if (-not $wide) { Get-Function $n }); Adds = "$($n.Operator)" -eq "PlusEquals"; Value = $value }
        }
    }
}

# The strings with a backslash that may be in the path $Node stands for. $Seen: the values already followed.
function Get-BackslashText($Node, $Values, $Seen = @()) {
    if ($null -eq $Node) { return }
    $next = @()
    if ($Node -is [Management.Automation.Language.StringConstantExpressionAst]) {
        if ($Node.Value.Contains('\')) { $Node.Extent.Text }
    } elseif ($Node -is [Management.Automation.Language.ExpandableStringExpressionAst]) {
        $text = $Node.Extent.Text
        foreach ($e in $Node.NestedExpressions) { $text = $text.Replace($e.Extent.Text, "") }      # its own text only
        if ($text.Contains('\')) { $Node.Extent.Text } else { $next = $Node.NestedExpressions }
    } elseif ($Node -is [Management.Automation.Language.VariableExpressionAst]) {
        $name, $wide = Split-VariableName $Node
        $before = @($Values | Where-Object { $_.Name -eq $name -and $_.At -lt $Node.Extent.StartOffset } | Sort-Object At)
        $in = if (-not $wide) { Get-Function $Node }
        $seeing = @(@($before | Where-Object { $null -eq $_.In }) + @($before | Where-Object { $in -and $_.In -eq $in }))
        for ($i = $seeing.Count - 1; $i -ge 0; $i--) {
            $value = $seeing[$i]
            if ($value.At -notin $Seen) { Get-BackslashText $value.Value $Values ($Seen + $value.At) }
            if (-not $value.Adds) { break }
        }
    } elseif ($Node -is [Management.Automation.Language.InvokeMemberExpressionAst]) {
        if ($Node.Static -and "$($Node.Expression.TypeName)" -match $IoType) { $next = $Node.Arguments }    # [IO.Path]::Combine
    } elseif ($Node -is [Management.Automation.Language.BinaryExpressionAst]) {
        if ("$($Node.Operator)" -in "Plus", "Format") { $next = $Node.Left, $Node.Right }
    } elseif ($Node -is [Management.Automation.Language.CommandBaseAst]) {
        if ($Node -is [Management.Automation.Language.CommandExpressionAst]) { $next = @($Node.Expression) }
    } elseif ($Node -is [Management.Automation.Language.PipelineAst]) {
        if ($Node.PipelineElements.Count -eq 1) { $next = $Node.PipelineElements }
    } elseif ($Node -is [Management.Automation.Language.ParenExpressionAst]) { $next = @($Node.Pipeline)
    } elseif ($Node -is [Management.Automation.Language.ArrayLiteralAst]) { $next = $Node.Elements
    } elseif ($Node -is [Management.Automation.Language.ConvertExpressionAst]) { $next = @($Node.Child)
    } elseif ($Node -is [Management.Automation.Language.IndexExpressionAst]) { $next = @($Node.Target)
    } elseif ($Node -is [Management.Automation.Language.IfStatementAst]) { $next = @($Node.Clauses | ForEach-Object { $_.Item2 }) + $Node.ElseClause
    } elseif ($Node -is [Management.Automation.Language.StatementBlockAst]) { $next = $Node.Statements
    } elseif ($Node -is [Management.Automation.Language.ArrayExpressionAst] -or $Node -is [Management.Automation.Language.SubExpressionAst]) { $next = @($Node.SubExpression) }
    foreach ($n in $next) { Get-BackslashText $n $Values $Seen }
}

function Get-Tree([string]$Name, [string]$Text) {
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$errors)
    if ($errors) { throw "$Name does not parse: $($errors[0].Message)" }
    return $ast
}

# The findings of one script's text, each once: a call in a call's argument is looked at twice.
function Get-PathProblems([string]$Name, [string]$Text) {
    $ast = Get-Tree $Name $Text
    $values = @(Get-Values $ast)
    $found = foreach ($n in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -or $n -is [Management.Automation.Language.CommandAst] }, $true)) {
        $paths = @()
        if ($n -is [Management.Automation.Language.InvokeMemberExpressionAst]) {
            $type = "$($n.Expression.TypeName)"
            if (-not $n.Static -or $type -notmatch $IoType -or $type -match $TextType) { continue }
            $many = $PathArguments["$($n.Member)"]
            $paths = @($n.Arguments | Select-Object -First $(if ($many) { $many } else { 1 }))
        } elseif ($n.GetCommandName() -eq "New-Object") {
            $given = @($n.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [Management.Automation.Language.CommandParameterAst] })
            if ("$($given[0])" -notmatch $IoType -or "$($given[0])" -match $TextType) { continue }
            $paths = @($given | Select-Object -Skip 1)
        }
        foreach ($s in @($paths | ForEach-Object { Get-BackslashText $_ $values })) { "${Name}:$($n.Extent.StartLineNumber) gives .NET the path $s" }
    }
    return $found | Select-Object -Unique
}

# The names of the scripts that a workflow's text runs with pwsh, and of those they dot-source or run from $Dir.
function Get-LinuxScripts([string]$Workflow, [string]$Dir) {
    $names = @([regex]::Matches($Workflow, '(?m)^[^#\n]*?\bpwsh\b[^\n]*? -File (?:\.\./)?scripts/([\w-]+\.ps1)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    for ($i = 0; $i -lt $names.Count; $i++) {
        $ast = Get-Tree $names[$i] ([IO.File]::ReadAllText((Join-Path $Dir $names[$i])))
        foreach ($n in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
            $called = Get-CalledScript $n
            if ($called -and $called -notin $names) { $names += $called }
        }
    }
    return $names
}

if ($SelfTest) {
    # A script -> the string it must name, "" = no finding.
    $cases = [ordered]@{
        '[IO.File]::WriteAllText("$sd\chip8.sources", "x")' = '"$sd\chip8.sources"'
        '[System.IO.File]::ReadAllText(''a\b'')' = "'a\b'"
        '$w = { foreach ($b in "$p/a", "$p\b") { [IO.File]::WriteAllText("$b.sources", "x") } }' = '"$p\b"'
        '$f = "$d\a"; [IO.File]::Delete($f)' = '"$d\a"'
        'function F($f = "a\b") { [IO.Directory]::CreateDirectory($f) }' = '"a\b"'
        '$f = if ($x) { "a/b" } else { "a\c" }; [IO.File]::Delete($f)' = '"a\c"'
        '[IO.File]::Copy("a", $d + "\b")' = '"\b"'
        '[IO.File]::ReadAllText([IO.Path]::Combine($d, "a\b"))' = '"a\b"'
        '[IO.Compression.ZipFile]::CreateFromDirectory($d, "$d\a.zip")' = '"$d\a.zip"'
        'New-Object System.IO.StreamReader("$d\a")' = '"$d\a"'
        '[IO.FileInfo]::new("$d\a")' = '"$d\a"'
        '[IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "a\b")' = '"a\b"'
        '$script:f = "a\b"; [IO.File]::Delete($f)' = '"a\b"'
        'function F { $script:f = "a\b" }; function G { $f = "a/b"; [IO.File]::Delete($script:f) }' = '"a\b"'
        '$f = "a\b"; $f += "c"; [IO.File]::Delete($f)' = '"a\b"'
        '[IO.StringReader]::new("a\b"); [IO.InvalidDataException]::new("a\b"); New-Object IO.IOException("a\b")' = ""
        '$f = "a\b"; $f = "a/b"; $f += "c"; [IO.File]::Delete($f)' = ""
        '[IO.File]::WriteAllText("$sd/chip8.sources", "a\b")' = ""
        '[IO.File]::WriteAllText((Join-Path $d "a\b"), "x"); $f = Join-Path $d "a\b"; [IO.File]::Delete($f)' = ""
        'Set-Content "$d\a" x; $n = "a\b"; [IO.File]::Delete((Join-Path $d $n))' = ""
        '$f = "a\b"; Get-Item $f; $f = "a/b"; [IO.File]::Delete($f)' = ""
        'function F { $f = "a\b"; Get-Item $f }; function G($f) { [IO.File]::Delete($f) }' = ""
        'function F { $f = "a\b"; Get-Item $f }; function G { [IO.File]::Delete($f) }' = ""
        '[IO.File]::Delete($f.Replace("\", "/")); [IO.File]::Delete(($f -replace "\\", "/")); [IO.File]::Delete("$($f.Replace("\", "/"))/a")' = ""
        '[regex]::Match("a\b", "\w"); $s.Write("a\b")' = ""
    }
    $problems = @(foreach ($k in $cases.Keys) {
        $said = @(Get-PathProblems "x.ps1" $k)
        $want = if ($cases[$k]) { "x.ps1:1 gives .NET the path $($cases[$k])" } else { "" }
        if (($said -join "; ") -cne $want) { "$k : '$($said -join '; ')', wanted '$want'" }
    })
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-linux-paths-" + [guid]::NewGuid().ToString("N"))
    try {
        New-Item -ItemType Directory -Force $tmp | Out-Null
        [IO.File]::WriteAllText((Join-Path $tmp "a.ps1"), "x`n    . (Join-Path `$PSScriptRoot `"lib-a.ps1`")`n'. (Join-Path `$PSScriptRoot `"lib-text.ps1`")'`n. (Join-Path `$Scripts `"lib-c.ps1`")`n`$said = & { Set-Content made.txt `"made.ps1`"; & (Join-Path `$qs `"run.ps1`") -In `"arg.ps1`" }`n& powershell -File (Join-Path `$PSScriptRoot `"win.ps1`")`n")
        [IO.File]::WriteAllText((Join-Path $tmp "lib-a.ps1"), ". (Join-Path `$PSScriptRoot `"lib-b.ps1`")")
        foreach ($n in "b.ps1", "lib-b.ps1", "lib-c.ps1", "run.ps1") { [IO.File]::WriteAllText((Join-Path $tmp $n), "") }
        $got = (Get-LinuxScripts "run: pwsh -NoProfile -File scripts/a.ps1 -SelfTest`n  pwsh -NoProfile -File ../scripts/b.ps1`n # pwsh -File scripts/c.ps1, as dev.ps1 does`n" $tmp) -join " "
        if ($got -ne "a.ps1 b.ps1 lib-a.ps1 lib-c.ps1 run.ps1 lib-b.ps1") { $problems += "the scripts of a workflow: $got" }
    } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    if ($problems) { Write-Host "    lint-linux-paths self-test: $($problems -join "`n    ")" -ForegroundColor Yellow; exit 1 }
    Write-Host "    lint-linux-paths self-test: ok ($($cases.Count) calls judged right; the workflow's scripts and what they dot-source or run)"
    exit 0
}

$scripts = @(Get-LinuxScripts ([IO.File]::ReadAllText((Join-Path $PSScriptRoot "../.github/workflows/ci.yml"))) $PSScriptRoot)
Assert-Read $scripts.Count "script that ci.yml runs"
$bad = @(foreach ($n in $scripts) { Get-PathProblems "scripts/$n" ([IO.File]::ReadAllText((Join-Path $PSScriptRoot $n))) })
if ($bad) {
    $bad | ForEach-Object { Write-Host "    $_" -ForegroundColor Yellow }
    Write-Host "    ci.yml runs these scripts on Linux, where .NET takes a backslash as part of the name: write / or use Join-Path." -ForegroundColor Yellow
    exit 1
}
Write-Host "    lint-linux-paths: ok ($($scripts.Count) scripts that ci.yml runs give .NET no path with a backslash)"
exit 0
