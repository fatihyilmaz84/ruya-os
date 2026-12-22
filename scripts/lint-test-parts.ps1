# Test parts lint (ADR-061 point 4, RUY-1997): scripts\test-parts.json stays true. The gates skip tests on that
# map's word (green-marker.ps1), so what this lint cannot decide is a finding, never a warning.
#   - Steps: every command in the `test` clause of dev.ps1 is a step in exactly one list (a part's `steps` or
#     `core.steps`) or named in $Plumbing; every listed step is called there; every Test-*/Do-* function of
#     dev.ps1 is reached from that clause ($OtherModes names the ones other modes own). A part's steps are all that
#     its one `Invoke-Part "<part>" { ... }` runs: that call leaves them out when the part is reused (RUY-1998).
#   - State: a part that runs something in WSL names the state `wsl`.
#   - Harness: dev.ps1, the map, this lint and everything they dot-source, transitively.
#   - Mapped: every file git knows matches harness, a part's inputs or core.only.
#   - Inputs: a part's inputs (or harness) cover every repository path named in the files it reaches: for rust the .rs
#       and .toml files of services\, for qt the QML, JavaScript, C++ and CMake files of shell\ and apps\, for every
#       part the dev.ps1 functions and scripts its steps run. One base rule for all of them (Add-TokenReads): a
#       tracked path after any prefix, a tracked file's name with or without some of its folders, a path in pieces.
#       It takes a mention for a read: a longer map costs a rerun, a missed read costs a skipped test.
#       A folder, or a path cut short by a placeholder, needs a glob for the whole folder.
#   - Core: a core step is run by `dev.ps1 docs` or stands on `core.no_docs` with a reason, and then it names no path
#       under docs\. `on_fixture` names a script it runs on files of its own and the text each `call` of it must hold
#       (without it the script is read as usual); `writes` names the files it writes itself (a name nothing names is stale).
#   - Declared: a read the lint sees but cannot follow (a path in a variable, an include of a build output) needs a
#     `declared` entry: file, part, `anchor` (text of that one line), reads, why. An entry that matches no such
#     line, or more than its `times` (left out: 1), is a finding, and so is a read outside the part's inputs.
# Comments are left out where the language makes them certain (Get-Code).
# Not seen: a path with no literal file name, tracked folder or root in it (a name read from a file, a glob over a
# variable), and what a program does with a folder it is given. CI runs every part on every push (ADR-061 point 5),
# and this lint too: a change that never met the local gates must not leave the map stale.
#
#   .\scripts\lint-test-parts.ps1 [-Root <repo>] [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([string]$Root = "", [switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "green-marker.ps1")

$Git = "$env:ProgramFiles\Git\cmd\git.exe"
if (-not (Test-Path -LiteralPath $Git)) { $Git = "git" }   # CI's Linux has no ProgramFiles

# The tool states a part may name in `state`: the cases of Get-StateText in lib-test-parts.ps1 (RUY-1998).
$PartStates = @("rust", "qt", "python", "wsl")
# What the `test` clause calls besides steps: it tests nothing.
$Plumbing = @("Remove-Item", "ForEach-Object", "Write-Host", "Wait-LinuxBashBuilds", "Enter-HostLock", "Exit-HostLock", "Get-TreeState", "Get-AskedTree", "Get-TreeMove", "Start-Parts", "Invoke-Part", "Complete-Parts", "Stop-Run")
# A command that runs something in the Linux distribution: a part that reaches one needs the state `wsl`.
$LinuxCommands = '^(?:Invoke-LinuxBash|wsl(?:\.exe)?)$'

# Test-*/Do-* functions that are no check of `test`: the modes `check` and `docs`.
$OtherModes = @("Do-Check", "Do-Docs")
# Rust helpers that take a path from the repository root: their callers are read, not their bodies.
$RustHelpers = "repo_file|load_schema|repo"

# The nodes of one type in a piece of PowerShell, itself included, in the order of the text. The tree of a file is
# walked once (a walk costs a script block call per node); a piece of it is the stretch of that walk inside its extent.
$AstTypes = @("CommandAst", "StringConstantExpressionAst", "VariableExpressionAst", "FunctionDefinitionAst", "SwitchStatementAst")
$AstNodes = New-Object 'System.Runtime.CompilerServices.ConditionalWeakTable[object,object]'
function Find-Ast($Node, [string]$Type) {
    $file = $Node
    while ($file.Parent) { $file = $file.Parent }
    $byType = $null
    if (-not $AstNodes.TryGetValue($file, [ref]$byType)) {
        $byType = @{}
        foreach ($t in $AstTypes) { $byType[$t] = New-Object System.Collections.Generic.List[object] }
        foreach ($n in $file.FindAll({ param($n) $byType.ContainsKey($n.GetType().Name) }, $true)) { $byType[$n.GetType().Name].Add($n) }
        foreach ($t in $AstTypes) {
            $nodes = $byType[$t].ToArray()
            [Array]::Sort([long[]]@($nodes | ForEach-Object { ([long]$_.Extent.StartOffset -shl 32) - $_.Extent.EndOffset }), $nodes)
            $byType[$t] = $nodes
        }
        $AstNodes.Add($file, $byType)
    }
    if (-not $byType.ContainsKey($Type)) { throw "Find-Ast does not collect $Type" }
    $all = $byType[$Type]
    if ($Node -eq $file) { return $all }
    $from = $Node.Extent.StartOffset; $to = $Node.Extent.EndOffset
    $low = 0; $high = $all.Count
    while ($low -lt $high) {
        $mid = [int][Math]::Floor(($low + $high) / 2)
        if ($all[$mid].Extent.StartOffset -lt $from) { $low = $mid + 1 } else { $high = $mid }
    }
    return @(for (; $low -lt $all.Count -and $all[$low].Extent.StartOffset -lt $to; $low++) { if ($all[$low].Extent.EndOffset -le $to) { $all[$low] } })
}

# The files git knows and the new ones it does not ignore.
function Get-RepoFiles([string]$Repo) {
    $files = @(& $Git -C $Repo -c core.quotepath=false ls-files --cached --others --exclude-standard)
    if ($LASTEXITCODE -ne 0 -or $files.Count -eq 0) { throw "git ls-files failed in $Repo" }
    $gone = @(& $Git -C $Repo -c core.quotepath=false ls-files --deleted)   # deleted, but not yet committed
    if ($gone.Count -gt 0) { $files = @($files | Where-Object { $_ -cnotin $gone }) }
    return $files
}

# The state of one run over one repository.
function New-LintState([string]$Repo, [string[]]$Files) {
    if (-not $Files) { $Files = Get-RepoFiles $Repo }
    $s = [pscustomobject]@{
        Repo = $Repo; Files = $files; Known = @{}; Folders = @{}; Tops = @{}; TopRegex = ""; Leaves = @{}; PathMatcher = $null; NameMatcher = $null; PieceMatcher = $null; OwnNames = @{}; Linux = @{}; Tokens = @{}
        Problems = New-Object System.Collections.Generic.List[string]
        Reads = @{}                                                  # "part|path|folder?" -> the first reader
        Sites = New-Object System.Collections.Generic.List[object]   # what the lint could not decide
        Parsed = @{}; Code = @{}; Functions = @{}; Variables = @{}
    }
    $ends = @{}
    foreach ($f in $files) {
        $s.Known[$f] = $f
        if ($f -match '\.[A-Za-z]\w*$') { $ends[$Matches[0].Substring(1)] = $true }
        $leaf = $f.Substring($f.LastIndexOf('/') + 1)
        if (-not $s.Leaves.ContainsKey($leaf)) { $s.Leaves[$leaf] = New-Object System.Collections.Generic.List[string] }
        $s.Leaves[$leaf].Add($f)
        $s.Tops[($f -split '/')[0]] = $true
        for ($d = $f; ($i = $d.LastIndexOf('/')) -gt 0;) {
            $d = $d.Substring(0, $i)
            if ($s.Folders.ContainsKey($d)) { break }
            $s.Folders[$d] = $d
        }
    }
    $s.TopRegex = "(?:" + ((@($s.Tops.Keys) | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|') + ")"
    $fast = [System.Text.RegularExpressions.RegexOptions]"IgnoreCase, CultureInvariant"
    if ($files.Count -gt 200) { $fast = $fast -bor [System.Text.RegularExpressions.RegexOptions]::Compiled }   # compiling costs more than reading a few files
    $s.PathMatcher = New-Object regex "(?<![\w.@+-])$($s.TopRegex)(?![\w@+-])(?=((?:/+[\w.@+-]+)*/?)([\s\S]?))", $fast
    $s.NameMatcher = New-Object regex ("\.(?<=([\w.@+/-]+)\.)(?:" + (@($ends.Keys | ForEach-Object { [regex]::Escape($_) }) -join '|') + ")(?![\w/])"), $fast
    $s.PieceMatcher = New-Object regex "[`"'](?=/?$($s.TopRegex))$BeforePiece/?($($s.TopRegex)(?:/[\w.@+-]+)*/?)[`"']", $fast
    return $s
}

function Add-Site($S, [string]$Part, [string]$File, [string]$Text, [string]$Why) {
    $S.Sites.Add([pscustomobject]@{ Part = $Part; File = $File; Text = ($Text -replace '\s+', ' ').Trim(); Why = $Why })
}

# Notes that $File reads the tracked file, or the folder, $Path.
function Add-Read($S, [string]$Part, [string]$File, [string]$Path, [bool]$Folder) {
    $key = "$Part|$Path|$Folder"
    if (-not $S.Reads.ContainsKey($key)) { $S.Reads[$key] = [pscustomobject]@{ Part = $Part; Path = $Path; Folder = $Folder; File = $File } }
}

# Whether the part's inputs (or harness) hold the path; for a folder, any file at any depth in it. A core step on
# core.no_docs may read all but docs\.
function Test-Covered($Map, [string]$Part, [string]$Path, [bool]$Folder) {
    if ($Part -eq "core") { return -not ($Path -match '^docs(?:/|$)') }   # see core.no_docs in Get-TestPartsProblems
    $names = if ($Folder) { @("$Path/~", "$Path/~/~/~") } else { @($Path) }
    foreach ($n in $names) { if (-not ($Map.Parts[$Part].Match.IsMatch($n) -or $Map.Harness.IsMatch($n))) { return $false } }
    return $true
}

function Get-LineAt([string]$Text, [int]$At) {
    $from = if ($At -gt 0) { $Text.LastIndexOf("`n", $At - 1) + 1 } else { 0 }
    $to = $Text.IndexOf("`n", $At)
    if ($to -lt 0) { $to = $Text.Length }
    return $Text.Substring($from, $to - $from)
}

# The code of a file: comments blanked (same length) where the language makes them certain, `\` as `/`. A `#` or
# `//` line in a string, a heredoc or a docstring stays, and in QML, shell and CMake a comment after code.
function Get-Code($S, [string]$File) {
    if ($S.Code.ContainsKey($File)) { return $S.Code[$File] }
    if ($File.EndsWith(".ps1")) {
        $ast_ = Get-ScriptAst $S $File
        $text = New-Object System.Text.StringBuilder $ast_.Extent.Text
        foreach ($t in $S.Tokens[$File]) {
            if ($t.Kind -ne "Comment") { continue }
            $from = $t.Extent.StartOffset; $n = $t.Extent.EndOffset - $from
            $null = $text.Remove($from, $n).Insert($from, " " * $n)
        }
        $code = $text.ToString()
    } else {
        $code = [IO.File]::ReadAllText((Join-Path $S.Repo $File)).Replace("`r`n", "`n")
        $q = "'"
        $string = '"(?:\\[\s\S]|[^"\\])*"'; $line = '"(?:\\.|[^"\\\n])*"|' + "$q(?:\\.|[^$q\\\n])*$q"
        $keep = switch -Regex ($File) {
            '\.rs$' { $mark = "//"; 'r(?<h>#*)"[\s\S]*?"\k<h>|' + $string + "|$q(?:\\.[^$q\n]*|[^$q\\\n])$q"; break }
            '\.(qml|js|mjs|cpp|h)$' { $mark = "//"; 'R"(?<h>\w*)\([\s\S]*?\)\k<h>"|`(?:\\[\s\S]|[^`\\])*`|' + $line; break }
            '\.py$' { $mark = "#"; '"""[\s\S]*?"""|' + "$q$q$q[\s\S]*?$q$q$q|" + $line; break }
            default { $mark = "#"; '<<-?[ \t]*\\?["'']?(?<h>\w+)["'']?[^\n]*\n(?:[\s\S]*?\n)?[ \t]*\k<h>(?=\n|\z)|' + $string + "|$q[^$q]*$q|\\." }
        }
        # After code the mark is certain only where no regex literal or word (${x#y}) can hold it.
        if ($File -match '\.(rs|cpp|h|py)$') { $start = "" } else { $start = "^[ \t]*"; $keep += "|(?<=\S[ \t]*)$mark[^\n]*" }
        $code = ([regex]"(?m)(?<keep>$keep)|$start$mark[^\n]*").Replace($code, '${keep}')
    }
    return ($S.Code[$File] = $code.Replace('\', '/'))
}

# The base rule: the repository paths a text names, whatever stands around them (RUY-1996's grep, for every part).
# Returns the scripts among them. In $Text `\` is `/`.
#   1. a tracked path, or a tracked folder with a rest that is a placeholder or a glob, after any prefix; the bare
#      name of a top-level folder only behind a prefix that can end at the root ($PathPrefix): "shell" is also a word;
#   2. a file name with or without some of its folders ("x.md", "specs/x.md"): every tracked file that ends so;
#   3. a path in pieces ("docs", "specs", "x.md") joined by /, +, join, push, Join-Path or Combine.
function Add-TokenReads($S, [string]$Part, [string]$File, [string]$Text) {
    $files_ = New-Object System.Collections.Generic.HashSet[string]
    $folders_ = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in $S.PathMatcher.Matches($Text)) {
        $p = (($m.Value + $m.Groups[1].Value) -replace '/+', '/')
        $next = $m.Groups[2].Value
        $bare = $p.TrimEnd('/', '.')
        if ($S.Known.ContainsKey($bare)) { $null = $files_.Add($S.Known[$bare]); continue }
        if (-not $p.Contains('/')) {
            $from = [Math]::Max(0, $m.Index - 200)
            if (-not $PathPrefix.IsMatch($Text.Substring($from, $m.Index - $from))) { continue }   # a word; rule 3 reads the pieces
            if ($FileExtension.IsMatch($Text, $m.Index + $m.Length)) { continue }                  # "$out/shell.log"
        } elseif ($next -and '$%{*?[<'.Contains($next)) { $bare = $p.Substring(0, $p.LastIndexOf('/')) }
        if ($S.Folders.ContainsKey($bare)) { $null = $folders_.Add($S.Folders[$bare]) }
    }
    $names = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in $S.NameMatcher.Matches($Text)) { $null = $names.Add($m.Groups[1].Value + $m.Value) }
    foreach ($n in $names) {
        if ($S.OwnNames.ContainsKey($n)) { $S.OwnNames[$n] = $true; continue }
        $same = $S.Leaves[$n.Substring($n.LastIndexOf('/') + 1)]
        if (-not $same) { continue }
        # The files whose path ends in the longest tail of $n that any has: "docs/specs/x.md", "specs/x.md", "x.md".
        while ($true) {
            $hits = @(foreach ($f in $same) { if ("/$f".EndsWith("/$n", "OrdinalIgnoreCase")) { $f } })
            if ($hits.Count -gt 0) { break }
            $n = $n.Substring($n.IndexOf('/') + 1)
        }
        foreach ($f in $hits) { $null = $files_.Add($f) }
    }
    foreach ($m in $S.PieceMatcher.Matches($Text)) {
        $p = $m.Groups[1].Value.TrimEnd('/')
        $at = $m.Index + $m.Length
        while ($S.Folders.ContainsKey($p)) {
            $more = $NextPiece.Match($Text, $at)
            if (-not $more.Success) { break }
            $p = "$p/$($more.Groups[1].Value.Trim('/'))"
            $at = $more.Index + $more.Length
        }
        if ($S.Known.ContainsKey($p)) { $null = $files_.Add($S.Known[$p]) }
        elseif ($S.Folders.ContainsKey($p)) { $null = $folders_.Add($S.Folders[$p]) }
    }
    foreach ($f in $files_) {
        Add-Read $S $Part $File $f $false
        if ($f -match '\.(?:sh|py|ps1)$') { $f }
    }
    foreach ($f in $folders_) { Add-Read $S $Part $File $f $true }
}
# What makes a bare top-level name a folder: "../docs", "$root/docs", "${root}/docs", "$(...)/docs", "{}/docs", "%1/docs", "$root"/docs;
# and a macro the C++ compiler joins to the string after it: SRC "/docs".
$PathPrefix = [regex]'(?:(?:\.|\}|\)|[$%]\w+(?::\w+)?)["'']?|\b[A-Z][A-Z0-9_]+\s*")/+\z'
$FileExtension = [regex]'\G\.\w'
# What stands between two pieces of a path, and the next piece ($BeforePiece's `join` is also Join-Path, os.path.join and .join).
$NextPiece = [regex]'\G[\s)]*(?:/|,|\+|\.join\(|\.push\(|(?<=[\s)]))\s*&?["'']/?([\w.@+-][\w.@+/-]*)["'']'
# A look back from behind the quote: PieceMatcher looks back only from a quote with a top-level name after it.
$BeforePiece = '(?<=(?:/=?|\+=?|\.(?:push|joinpath|filePath|cd)\(|\b(?:join|Combine)\b[^;\n]*[\s,(])\s*&?["''])'

# A path that starts at the repository root and goes on in a variable: nothing names what is read.
$RootSite = '(?i)\$(?:\{(?:repo|root|repo_root)\}|(?:repo|root|repo_root)\b)/+(?:\.\./)*[$%{*]' +   # "$Repo\$name"
    '|\$\(\s*Split-Path[^)\n]*PSScriptRoot\s*\)/+\$' +                                                  # "$(Split-Path $PSScriptRoot)\$name"
    '|\$\{?here\}?/\.\.(?:["''\s)]|/["''$\s)])|dirname "?\$\{?here\b' +                                  # "$here/.."
    '|\bCombine\(\s*\$(?:script:)?(?:repo|root)\s*,\s*\$'                                               # Combine($Repo, $name)
function Add-RootSites($S, [string]$Part, [string]$File, [string]$Text) {
    foreach ($m in [regex]::Matches($Text, $RootSite)) {
        Add-Site $S $Part $File (Get-LineAt $Text $m.Index) "a path on the repository root that goes on without a literal"
    }
}

# ---- rust -------------------------------------------------------------------------------------------------
function Add-RustReads($S) {
    foreach ($file in $S.Files) {
        if (-not $file.StartsWith("services/") -or $file -notmatch '\.(rs|toml)$') { continue }
        $code = Get-Code $S $file
        $null = @(Add-TokenReads $S "rust" $file $code)
        if (-not $file.EndsWith(".rs")) { continue }
        foreach ($m in [regex]::Matches($code, '\binclude(?:_str|_bytes)?!\s*[(\[{](?!\s*"[^"]+"\s*,?\s*[)\]}])')) {
            Add-Site $S "rust" $file (Get-LineAt $code $m.Index) "an include without a literal path"
        }
        # A helper that takes a path from the repository root: with a literal (or a folder before the placeholder) the base rule read it.
        foreach ($m in [regex]::Matches($code, "(?<!\bfn\s+)(?<![\w.])(?:$RustHelpers)\s*\((?!\s*&?\s*(?:format!\s*\(\s*)?`"[^`"{]*/|\s*&?`"[^`"{]+`"|\s*\)\s*\.join\(\s*`")")) {
            Add-Site $S "rust" $file (Get-LineAt $code $m.Index) "a repository path without a literal"
        }
        Add-ManifestSites $S $file $code
        foreach ($m in [regex]::Matches($code, 'current_dir\(\)|current_exe\(\)[^;]*\.(?:parent|ancestors|pop)\(|\bfile!\(\)|CARGO_WORKSPACE_DIR|CARGO_TARGET_DIR|--show-toplevel')) {
            Add-Site $S "rust" $file (Get-LineAt $code $m.Index) "a path from another root than the crate"
        }
    }
}

# Paths built on CARGO_MANIFEST_DIR, the crate's folder, that go on without a literal (the base rule reads the literals).
function Add-ManifestSites($S, [string]$File, [string]$Code) {
    $used = New-Object System.Collections.Generic.List[object]   # the stretches of code the chains below cover
    $anchors = [regex]::Matches($Code, '"CARGO_MANIFEST_DIR"')
    foreach ($m in $anchors) {
        $line = Get-LineAt $Code $m.Index
        $before = $Code.Substring([Math]::Max(0, $m.Index - 400), [Math]::Min(400, $m.Index))
        $at = $m.Index + $m.Length
        $path = $null; $cut = $false
        $format = [regex]::Match($before, 'format!\s*\(\s*"\{\}([^"{]*)(\{?)[^"]*"\s*,\s*env!\(\s*\z')
        if ($format.Success) { $path = $format.Groups[1].Value; $cut = $format.Groups[2].Length -gt 0 }
        elseif ($before -match 'concat!\s*\(\s*env!\(\s*\z') {
            $lit = ([regex]'\G\s*\)\s*,\s*"([^"]*)"\s*,?\s*\)').Match($Code, $at)
            if ($lit.Success) { $path = $lit.Groups[1].Value }
        } elseif ($before -match '(?:Path::new|PathBuf::from)\(\s*env!\(\s*\z') {
            $chain = ([regex]'\G\s*\)\s*\)(?:\s*\.join\(\s*"([^"]*)"\s*\)|\s*\.(parent)\(\)\s*\.(?:unwrap\(\)|expect\(\s*"[^"]*"\s*\)))*').Match($Code, $at)
            if ($chain.Success) {
                $steps = @($chain.Groups[1].Captures) + @($chain.Groups[2].Captures) | Sort-Object Index
                $path = "/" + (@($steps | ForEach-Object { if ($_.Value -eq "parent") { ".." } else { $_.Value } }) -join '/')
                $rest = $chain.Index + $chain.Length
                $cut = ([regex]'\G\s*\.(?:join|parent|ancestors|push|with_file_name)\(').IsMatch($Code, $rest)
                if ($cut) { $path += "/" }
                $used.Add(@($chain.Index, $rest))
            }
        }
        if ($null -eq $path) { Add-Site $S "rust" $File $line "a path on CARGO_MANIFEST_DIR the lint cannot follow"; continue }
        $depth = 0; $names = 0
        foreach ($seg in $path.Split('/')) { if ($seg -eq "..") { $depth-- } elseif ($seg) { $names++ } }
        if ($names -eq 0 -and ($cut -or $depth -le -2)) {
            # In the body of a helper the root itself is fine: the loop above reads its callers.
            $fn = @([regex]::Matches($Code.Substring(0, $m.Index), '\bfn\s+(\w+)'))[-1]
            if ($depth -eq -2 -and $fn -and $fn.Groups[1].Value -match "^(?:$RustHelpers)$") { continue }
            Add-Site $S "rust" $File $line "a path on CARGO_MANIFEST_DIR that goes on without a literal"
        }
    }
    foreach ($m in [regex]::Matches($Code, '"(?:\.\./)+\.\./?"|(?:Path::new|PathBuf::from|\.join|\.push)\(\s*"\.\./?"|\.parent\(\)[^;{}]{0,60}?\.parent\(\)')) {
        if (@($used | Where-Object { ($m.Index + $m.Length) -gt $_[0] -and $m.Index -lt $_[1] }).Count -gt 0) { continue }
        Add-Site $S "rust" $File (Get-LineAt $Code $m.Index) "a climb the lint cannot follow"
    }
}

# ---- qt ---------------------------------------------------------------------------------------------------
function Add-QtReads($S) {
    foreach ($file in $S.Files) {
        if ($file -notmatch '^(?:shell|apps)/' -or $file -notmatch '(?:\.(?:qml|js|mjs|cpp|h|cmake)|/CMakeLists\.txt)$') { continue }
        $code = Get-Code $S $file
        $null = @(Add-TokenReads $S "qt" $file $code)
        foreach ($m in [regex]::Matches($code, '(?<=["''/}])(?:\.\./)+(?:\.\.)?(?=["''$%])|/\.\.(?=["''$%])|\bcdUp\(\)|QFINDTESTDATA|CMAKE_SOURCE_DIR|PROJECT_SOURCE_DIR')) {
            Add-Site $S "qt" $file (Get-LineAt $code $m.Index) "a climb the lint cannot follow"
        }
    }
}

# ---- the scripts and dev.ps1 functions a step reaches ------------------------------------------------------
function Get-ScriptAst($S, [string]$File) {
    if (-not $S.Parsed.ContainsKey($File)) {
        $tokens = $null; $errors = $null
        $path = Join-Path $S.Repo $File
        $S.Parsed[$File] = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $S.Tokens[$File] = $tokens
        if ($errors.Count -gt 0) { $S.Problems.Add("${File}: does not parse: $($errors[0].Message)") }
    }
    return $S.Parsed[$File]
}

# The path of the script a string names ("lint-x.ps1", "scripts\lint-x.ps1"), "" when there is none.
function Get-NamedScript($S, [string]$Text) {
    if ($Text -match '^(?:\.[\\/])?(?:scripts[\\/])?((?:lib[\\/])?[\w.-]+)$') {
        $path = "scripts/" + $Matches[1].Replace('\', '/')
        if ($S.Known.ContainsKey($path)) { return $S.Known[$path] }
    }
    return ""
}

# The files a script dot-sources; one that is no literal name is a finding.
function Get-DotSources($S, [string]$File) {
    foreach ($c in (Find-Ast (Get-ScriptAst $S $File) "CommandAst")) {
        if ($c.InvocationOperator -ne "Dot") { continue }
        $named = @(Find-Ast $c "StringConstantExpressionAst" | ForEach-Object { Get-NamedScript $S $_.Value } | Where-Object { $_ })
        if ($named.Count -eq 1) { $named[0] } else { $S.Problems.Add("${File}: cannot tell what '$($c.Extent.Text)' dot-sources") }
    }
}

# The repository root as the scripts write it ($root in lower case is some folder of a loop).
$RootText = '^\(?\s*(?:\$(?:script:|global:)?(?:(?i:repo)|Root)|Split-Path -Parent \$PSScriptRoot)\s*\)?$'

# The commands whose bare argument is a path (elsewhere "docs" is also a word: dev.ps1 docs).
$PathCommands = @("Join-Path", "Set-Location", "Push-Location", "Get-ChildItem", "Get-Item", "Get-Content", "Select-String", "Copy-Item", "Resolve-Path", "Test-Path",
    "cd", "chdir", "sl", "pushd", "ls", "dir", "gci", "gi", "gc", "cat", "type", "sls", "copy", "cp", "cpi", "rvpa")

# Reads a piece of PowerShell; returns the scripts it names.
function Add-PowerShellReads($S, [string]$Part, [string]$File, $Node) {
    $code = (Get-Code $S $File).Substring($Node.Extent.StartOffset, $Node.Extent.EndOffset - $Node.Extent.StartOffset)
    Add-TokenReads $S $Part $File $code
    Add-RootSites $S $Part $File $code
    foreach ($c in (Find-Ast $Node "CommandAst")) {
        if ($c.GetCommandName() -match $LinuxCommands) { $S.Linux[$Part] = $File }
        # A top-level folder without quotes or a prefix: Join-Path $Repo docs, Set-Location docs.
        if ($c.GetCommandName() -in $PathCommands) {
            foreach ($a in ($c.CommandElements | Select-Object -Skip 1)) {
                if ($a -is [System.Management.Automation.Language.CommandParameterAst]) { $a = $a.Argument }   # -Path:docs
                foreach ($word in @(if ($a -is [System.Management.Automation.Language.ArrayLiteralAst]) { $a.Elements } else { $a })) {
                    if ($word -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { continue }
                    $folder = $S.Folders[($word.Value -replace '^\.[\\/]', '').TrimEnd('\', '/')]
                    if ($folder) { Add-Read $S $Part $File $folder $true }
                }
            }
        }
        if ($c.GetCommandName() -ne "Join-Path") { Add-RootArguments $S $Part $File $c; continue }
        $args_ = @($c.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [System.Management.Automation.Language.CommandParameterAst] })
        if ($args_.Count -ne 2) { Add-Site $S $Part $File $c.Extent.Text "a Join-Path the lint cannot read"; continue }
        if ($args_[0].Extent.Text -cnotmatch $RootText -and $args_[0].Extent.Text -ne '$PSScriptRoot') { continue }
        if ($args_[1].Extent.Text -match '^["'']?(?:\$|\(|\.\.[\\/]?["'']?$)') { Add-Site $S $Part $File $c.Extent.Text "a Join-Path without a literal" }
    }
}

# A command that is handed the repository root itself (Get-ChildItem $Repo, a tool run on it) reads who knows what,
# unless it also names paths below it (git -C $Repo ls-files -- "scripts/vm-*.sh").
function Add-RootArguments($S, [string]$Part, [string]$File, $Command) {
    $name = $Command.GetCommandName()
    if ($name -and $name -notin "Get-ChildItem", "git") { return }
    $elements = @($Command.CommandElements | Select-Object -Skip 1)
    if (@($elements | Where-Object { $_.Extent.Text -cmatch $RootText }).Count -eq 0) { return }
    if (@($elements | Where-Object { $_.Extent.Text -match "^[`"']?$($S.TopRegex)/" }).Count -gt 0) { return }
    Add-Site $S $Part $File $Command.Extent.Text "a command that gets the repository root"
}

# Reads a shell, Python or other text file; returns the scripts it names.
function Add-TextReads($S, [string]$Part, [string]$File) {
    $code = Get-Code $S $File
    Add-TokenReads $S $Part $File $code
    Add-RootSites $S $Part $File $code
}

function Get-Calls($Node) { return @(Find-Ast $Node "CommandAst" | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ }) }

# Every function reached from $From (names), without entering one of $Stop.
function Get-ReachedFunctions($S, [string[]]$From, [string[]]$Stop = @()) {
    $seen = [ordered]@{}
    $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($f in $From) { $queue.Enqueue($f) }
    while ($queue.Count -gt 0) {
        $f = $queue.Dequeue()
        if ($seen.Contains($f) -or -not $S.Functions.ContainsKey($f)) { continue }
        $seen[$f] = $true
        foreach ($c in (Get-Calls $S.Functions[$f].Ast.Body)) { if ($c -notin $Stop) { $queue.Enqueue($c) } }
    }
    return @($seen.Keys)
}

# Whether a piece of PowerShell names the script only as the command of calls whose arguments hold $Call.
function Test-OnFixture($S, [string]$File, $Node, [string]$Script, [string]$Call) {
    $name = [regex]::Escape((Split-Path -Leaf $Script))
    $code = (Get-Code $S $File).Substring($Node.Extent.StartOffset, $Node.Extent.EndOffset - $Node.Extent.StartOffset)
    $held = 0
    foreach ($c in (Find-Ast $Node "CommandAst")) {
        $command, $arguments = @($c.CommandElements | ForEach-Object { $_.Extent.Text })
        if (" $($arguments -join ' ') ".Contains(" $Call ")) { $held += [regex]::Matches($command, $name, "IgnoreCase").Count }
    }
    return ($held -gt 0 -and $held -eq [regex]::Matches($code, $name, "IgnoreCase").Count)
}

# The reads of a part's steps: the functions of dev.ps1 they reach, and the scripts those run. $OnFixture: script ->
# the text of a call that keeps it off the repository; only a script always called so is not read.
function Add-StepReads($S, [string]$Part, [string[]]$Steps, [string[]]$OtherSteps, $OnFixture = @{}) {
    $queue = New-Object System.Collections.Generic.Queue[string]
    $nodes = New-Object System.Collections.Generic.Queue[object]   # function bodies, and the script variables they use
    foreach ($f in (Get-ReachedFunctions $S $Steps $OtherSteps)) { $nodes.Enqueue(@($S.Functions[$f].File, $S.Functions[$f].Ast.Body)) }
    $used = @{}; $held = @{}
    while ($nodes.Count -gt 0) {
        $file, $node = $nodes.Dequeue()
        foreach ($n in @(Add-PowerShellReads $S $Part $file $node)) {
            if ($OnFixture.Contains($n) -and (Test-OnFixture $S $file $node $n $OnFixture[$n])) { $held[$n] = $true } else { $queue.Enqueue($n) }
        }
        foreach ($v in (Find-Ast $node "VariableExpressionAst")) {
            $name = $v.VariablePath.UserPath -replace '^(?:script|global):', ''
            if ($used[$name] -or -not $S.Variables.ContainsKey($name)) { continue }
            $used[$name] = $true
            foreach ($value in $S.Variables[$name]) { $nodes.Enqueue($value) }
        }
    }
    $seen = @{ "scripts/dev.ps1" = $true }   # its functions are read one by one, above
    foreach ($f in $OnFixture.Keys) { if (-not $held[$f]) { $S.Problems.Add("$Part`: $($Steps -join ', ') does not run $f with '$($OnFixture[$f])', as its entry on core.no_docs says") } }
    while ($queue.Count -gt 0) {
        $file = $queue.Dequeue()
        if ($seen[$file]) { continue }
        $seen[$file] = $true
        if ($file.EndsWith(".ps1")) {
            $null = @(Get-DotSources $S $file)
            foreach ($n in @(Add-PowerShellReads $S $Part $file (Get-ScriptAst $S $file))) { $queue.Enqueue($n) }
        } else {
            foreach ($n in @(Add-TextReads $S $Part $file)) {
                # The Linux fixtures read a .ps1 as text (nothing there can run it): an input, but not followed.
                if (-not $n.EndsWith(".ps1")) { $queue.Enqueue($n) }
            }
        }
    }
}

# ---- the rules ---------------------------------------------------------------------------------------------
# The body of the "test" clause of dev.ps1's `switch ($Command)`, $null (and a finding) when there is not exactly one.
function Get-TestClause($S) {
    $bodies = @(foreach ($sw in (Find-Ast (Get-ScriptAst $S "scripts/dev.ps1") "SwitchStatementAst")) {
        if ($sw.Condition.Extent.Text -ne '$Command') { continue }
        foreach ($c in $sw.Clauses) { if ($c.Item1.Extent.Text -match '^["'']?test["'']?$') { $c.Item2 } }
    })
    if ($bodies.Count -eq 1) { return $bodies[0] }
    $S.Problems.Add("scripts/dev.ps1: $($bodies.Count) clauses `"test`" in a switch on `$Command, wanted one")
    return $null
}

function Add-StepProblems($S, $Map, $Clause) {
    $listed = @($Map.CoreSteps) + @($Map.Parts.Values | ForEach-Object { $_.Steps })
    foreach ($g in ($listed | Group-Object | Where-Object { $_.Count -gt 1 })) { $S.Problems.Add("step $($g.Name) is listed $($g.Count) times: a step is in one part or in core") }
    $dots = @(Find-Ast $Clause "CommandAst" | Where-Object { $_.InvocationOperator -eq "Dot" } | ForEach-Object { $_; Find-Ast $_ "CommandAst" })
    $called = @()
    foreach ($c in (Find-Ast $Clause "CommandAst")) {
        if ($c -in $dots) { continue }   # the harness rule reads it
        $name = $c.GetCommandName()
        if (-not $name) { $S.Problems.Add("the test clause runs '$($c.Extent.Text)', which has no name the lint can follow: make it a function"); continue }
        $called += $name
        if ($name -notin $listed -and $name -notin $Plumbing) { $S.Problems.Add("step $name of the test clause is in no part and not in core.steps") }
    }
    $runs = @{}
    foreach ($c in (Find-Ast $Clause "CommandAst")) {
        if ($c.GetCommandName() -ne "Invoke-Part") { continue }
        $name, $block = @($c.CommandElements | Select-Object -Skip 1)
        if ($c.CommandElements.Count -ne 3 -or $name -isnot [System.Management.Automation.Language.StringConstantExpressionAst] -or $block -isnot [System.Management.Automation.Language.ScriptBlockExpressionAst]) {
            $S.Problems.Add("the lint cannot tell which part '$($c.Extent.Text)' runs"); continue
        }
        $part = $name.Value
        $runs[$part] = 1 + $runs[$part]
        if ($Map.Parts.Keys -cnotcontains $part) { $S.Problems.Add("Invoke-Part ${part}: no such part"); continue }
        # The steps and nothing else, not even a condition around one of them.
        $text = ($block.Extent.Text.Trim('{', '}', ' ', "`t", "`r", "`n") -split '\s*[;\n]\s*') -join '; '
        if ($text -cne ($Map.Parts[$part].Steps -join '; ')) { $S.Problems.Add("Invoke-Part $part runs '$text', and the part's steps are '$($Map.Parts[$part].Steps -join '; ')'") }
    }
    foreach ($part in $Map.Parts.Keys) {
        if ($runs[$part] -ne 1) { $S.Problems.Add("part $part has $([int]$runs[$part]) Invoke-Part calls in the test clause, wanted one") }
        foreach ($s_ in $Map.Parts[$part].Steps) { if (@($called -eq $s_).Count -gt 1) { $S.Problems.Add("step $s_ of part $part runs $(@($called -eq $s_).Count) times in the test clause, wanted once") } }
    }
    foreach ($s_ in ($listed | Select-Object -Unique)) { if ($s_ -notin $called) { $S.Problems.Add("step $s_ is listed, but the test clause does not call it") } }
    $reached = Get-ReachedFunctions $S $called
    foreach ($f in $S.Functions.Values) {
        if ($f.File -eq "scripts/dev.ps1" -and $f.Name -match '^(Test|Do)-' -and $f.Name -notin $reached -and $f.Name -notin $OtherModes) {
            $S.Problems.Add("function $($f.Name) of dev.ps1 is never called by ``dev.ps1 test``")
        }
    }
}

# dev.ps1, the map, the lint and what they dot-source are harness. Fills the tables of their functions and script variables on the way.
function Add-HarnessProblems($S, $Map) {
    $queue = New-Object System.Collections.Generic.Queue[string]
    foreach ($f in "scripts/dev.ps1", "scripts/lint-test-parts.ps1") { $queue.Enqueue($f) }
    $need = [ordered]@{ $TestPartsFile = $true }
    while ($queue.Count -gt 0) {
        $f = $queue.Dequeue()
        if ($need.Contains($f)) { continue }
        $need[$f] = $true
        if (-not $S.Known.ContainsKey($f)) { continue }
        foreach ($d in @(Get-DotSources $S $f)) { $queue.Enqueue($d) }
        foreach ($fn in (Find-Ast (Get-ScriptAst $S $f) "FunctionDefinitionAst")) {
            if ($fn.Parent.Parent.Parent) { continue }   # a helper inside another function
            if ($S.Functions.ContainsKey($fn.Name)) { $S.Problems.Add("function $($fn.Name) is defined in $($S.Functions[$fn.Name].File) and in $f"); continue }
            $S.Functions[$fn.Name] = [pscustomobject]@{ Name = $fn.Name; File = $f; Ast = $fn }
        }
        # What the script sets outside its functions ($Services = Join-Path $Repo "services").
        foreach ($set in (Get-ScriptAst $S $f).EndBlock.Statements) {
            if ($set -isnot [System.Management.Automation.Language.AssignmentStatementAst]) { continue }
            $name = $set.Left.Extent.Text -replace '^\$(?:script:|global:)?', ''
            if (-not $S.Variables.ContainsKey($name)) { $S.Variables[$name] = New-Object System.Collections.Generic.List[object] }
            $S.Variables[$name].Add(@($f, $set.Right))
        }
    }
    foreach ($f in $need.Keys) {
        if (-not $S.Known.ContainsKey($f)) { $S.Problems.Add("$f does not exist") }
        elseif (-not $Map.Harness.IsMatch($f)) { $S.Problems.Add("$f is not in harness: dev.ps1 or this lint runs it") }
    }
}

# Every undecided read has its declared entry, and every entry its read.
function Add-DeclaredProblems($S, $Map) {
    $hits = @{}
    foreach ($site in $S.Sites) {
        $mine = @(for ($i = 0; $i -lt $Map.Declared.Count; $i++) {
            $d = $Map.Declared[$i]
            if ($d.file -ceq $site.File -and $d.part -ceq $site.Part -and $site.Text.Contains($d.anchor)) { $i }
        })
        if ($mine.Count -eq 0) { $S.Problems.Add("$($site.Part): $($site.File): $($site.Why), and no declared entry names it: $($site.Text)") }
        foreach ($i in $mine) { $hits[$i] = 1 + $hits[$i] }
    }
    for ($i = 0; $i -lt $Map.Declared.Count; $i++) {
        $d = $Map.Declared[$i]
        $times = if ($d.times) { [int]$d.times } else { 1 }
        if (-not $hits[$i]) { $S.Problems.Add("declared entry for $($d.file) ($($d.part)) is stale: no undecided read there holds '$($d.anchor)'") }
        elseif ($hits[$i] -ne $times) { $S.Problems.Add("declared entry for $($d.file) ($($d.part)): '$($d.anchor)' fits $($hits[$i]) reads, wanted $times (``times``)") }
        foreach ($glob in $d.reads) {
            $match = ConvertTo-GlobRegex $glob
            if (@($S.Files | Where-Object { $match.IsMatch($_) }).Count -eq 0) { $S.Problems.Add("declared entry for $($d.file) ($($d.part)): no file matches its read $glob") }
            # `**` stands for any depth and `*` for any name, so both extremes must be inside the inputs.
            foreach ($path in $glob.Replace("**", "~").Replace("*", "~"), $glob.Replace("**", "~/~/~").Replace("*", "~")) {
                if (-not (Test-Covered $Map $d.part $path $false)) { $S.Problems.Add("$($d.part): the declared entry for $($d.file) reads $glob, which is not in its inputs"); break }
            }
        }
    }
}

# $Files: the repository's files, for the self-test, which knows them; left out, git says.
function Get-TestPartsProblems([string]$Repo, [string[]]$Files) {
    $S = New-LintState $Repo $Files
    $file = Join-Path $Repo $TestPartsFile
    if (-not (Test-Path -LiteralPath $file)) { return @("$TestPartsFile does not exist") }
    try { $Map = ConvertFrom-TestParts ([IO.File]::ReadAllText($file)) } catch { return @("${TestPartsFile}: $($_.Exception.Message)") }

    foreach ($p in $Map.Parts.Keys) {
        foreach ($t in $Map.Parts[$p].State) { if ($t -cnotin $PartStates) { $S.Problems.Add("part ${p}: unknown state '$t' (known: $($PartStates -join ', '))") } }
    }
    $all = ConvertTo-GlobRegex (@($Map.HarnessGlobs) + @($Map.CoreOnly) + @($Map.Parts.Values | ForEach-Object { $_.Inputs }))
    foreach ($f in $S.Files) {
        if (-not $all.IsMatch($f)) { $S.Problems.Add("$f is in no part, not in harness and not in core.only") }
    }
    Add-HarnessProblems $S $Map
    $clause = Get-TestClause $S
    if ($clause) { Add-StepProblems $S $Map $clause }

    if ($Map.Parts.Contains("rust")) { Add-RustReads $S }
    if ($Map.Parts.Contains("qt")) { Add-QtReads $S }
    $steps = @($Map.CoreSteps) + @($Map.Parts.Values | ForEach-Object { $_.Steps })
    foreach ($p in $Map.Parts.Keys) { Add-StepReads $S $p $Map.Parts[$p].Steps $steps }
    foreach ($p in $Map.Parts.Keys) { if ($S.Linux[$p] -and "wsl" -cnotin $Map.Parts[$p].State) { $S.Problems.Add("part ${p}: $($S.Linux[$p]) runs something in WSL, and its state does not name wsl") } }
    # `dev.ps1 docs` is every check that reads a doc (the round 2 of a docs-only change): a core step is in it, or on core.no_docs and reads no doc.
    $inDocs = Get-ReachedFunctions $S @("Do-Docs")
    foreach ($c in $Map.CoreSteps) {
        if ($c -notin $inDocs -and $c -notin $Map.NoDocs.Keys) { $S.Problems.Add("core step $c is not run by ``dev.ps1 docs`` and not on core.no_docs") }
    }
    foreach ($c in $Map.NoDocs.Keys) {
        if ($c -notin $Map.CoreSteps -or $c -in $inDocs) { $S.Problems.Add("core.no_docs names ${c}, which is no core step or runs in ``dev.ps1 docs``") }
        else {
            foreach ($w in $Map.NoDocs[$c].Writes) { $S.OwnNames[$w] = $false }   # the bare name only, a path with a folder still counts
            Add-StepReads $S "core" @($c) $steps $Map.NoDocs[$c].OnFixture
            foreach ($w in $Map.NoDocs[$c].Writes) { if (-not $S.OwnNames[$w]) { $S.Problems.Add("core.no_docs for $c writes ${w}, which nothing it runs names: a stale entry") } }
            $S.OwnNames = @{}
        }
    }
    $gaps = @($S.Reads.Values | Where-Object { -not (Test-Covered $Map $_.Part $_.Path $_.Folder) })
    foreach ($g in $gaps) {
        $what = if ($g.Part -eq "core") { "a doc, in a step on core.no_docs that ``dev.ps1 docs`` does not run" } else { "which is not in its inputs" }
        $S.Problems.Add("$($g.Part): $($g.File) reads $($g.Path)$(if ($g.Folder) { '/**' }), $what")
    }
    Add-DeclaredProblems $S $Map
    return @($S.Problems | Sort-Object -Unique)
}

# ---- self-test ---------------------------------------------------------------------------------------------
# A small repository that is clean, then one mistake per case that must be found, and by its own rule.
function Invoke-SelfTest {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ("ruya-test-parts-" + [guid]::NewGuid().ToString("N"))
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $write = { param($rel, $text)
        $path = Join-Path $dir $rel
        New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
        [IO.File]::WriteAllText($path, $text, $utf8)
    }
    $map = @'
{ "version": 1,
  "harness": ["scripts/dev.ps1", "scripts/lib-one.ps1", "scripts/lib-two.ps1", "scripts/test-parts.json", "scripts/lint-test-parts.ps1"],
  "parts": {
    "rust": { "steps": ["Do-Rust"], "state": ["rust"], "inputs": ["services/**", "docs/read.md", "image/units/**"] },
    "qt": { "steps": ["Do-Shell"], "state": ["qt"], "inputs": ["shell/**", "api/a.xml", "scripts/lint-qt.ps1"] },
    "vmlint": { "steps": ["Test-VmChecks"], "state": ["wsl"], "inputs": ["scripts/**", "image/**"] } },
  "core": { "steps": ["Test-Text", "Test-Selfs"], "no_docs": [{ "step": "Test-Selfs", "on_fixture": [{ "script": "scripts/lint-fixture.ps1", "call": "-Dir $fx" }], "writes": ["own.md"], "why": "reads none" }], "only": ["docs/**", "api/**"] },
  "declared": [{ "file": "services/a/src/lib.rs", "part": "rust", "anchor": "join(NAME)", "reads": ["image/units/**"], "why": "a constant" }] }
'@
    $dev = @'
param($Command)
. (Join-Path $PSScriptRoot "lib-one.ps1")
$Units = "image\units"
function Test-Text { "text" }
function Test-Selfs { Test-Inner }
function Test-Inner { & (Join-Path $PSScriptRoot "lint-fixture.ps1") -Dir $fx; "own.md" }
function Do-Rust { Use-One; $Units }
function Do-Shell { Test-Icons; Test-Selfs }
function Test-Icons { & (Join-Path $PSScriptRoot "lint-qt.ps1") }
function Test-VmChecks { & (Join-Path $PSScriptRoot "lint-vm-checks.ps1") }
function Do-Docs { Test-Text }
switch ($Command) {
    "docs" { Do-Docs }
    "test" { Test-Text; Start-Parts $x; Invoke-Part "vmlint" { Test-VmChecks }; Invoke-Part "rust" { Do-Rust }; Test-Selfs; Invoke-Part "qt" { Do-Shell }; Complete-Parts $x }
}
'@
    $rust = @'
/// include_str!("../../../docs/m/x.md") in a comment is no read.
const A: &str = include_str!("../../../docs/read.md");
fn repo_file(rel: &str) -> String { read(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..").join(rel)) }
fn unit(name: &str) -> String { repo_file(&format!("image/units/{name}")) }
fn constant() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../").join(NAME)
}
fn crate_file() -> PathBuf { Path::new(env!("CARGO_MANIFEST_DIR")).join("..").join("a") }
const TWO: &str = include_str!(
    "../../../docs/read.md"
);
const HOSTILE: &str = "../../etc/passwd";
'@
    $files = [ordered]@{
        "scripts/test-parts.json" = $map; "scripts/dev.ps1" = $dev; "services/a/src/lib.rs" = $rust
        "scripts/lib-one.ps1" = ". (Join-Path `$PSScriptRoot `"lib-two.ps1`")`nfunction Use-One { 1 }`n"
        "scripts/lib-two.ps1" = "function Use-Two { 2 }`n"; "scripts/lib-three.ps1" = "function Use-Three { 3 }`n"
        "scripts/lint-test-parts.ps1" = "1`n"; "scripts/lint-qt.ps1" = "Join-Path `$Repo `"shell`"`n"
        "scripts/lint-vm-checks.ps1" = "bash (Join-Path `$PSScriptRoot `"test-vm-checks.sh`")`npython (Join-Path `$PSScriptRoot `"run.py`")`n"
        "scripts/test-vm-checks.sh" = "here=`$(pwd)`ncat `"`$here/../image/units/u`"`nbash `"`$here/run.sh`"`nls /run/docs `"`$out/docs.log`"`n"
        "shell/tests/tst_a.qml" = "Item { property url u: Qt.resolvedUrl(`"../../api/a.xml`") }`n"
        "shell/CMakeLists.txt" = "set(X `${CMAKE_CURRENT_SOURCE_DIR}/../api/a.xml)`n"
        "api/a.xml" = "<a/>"; "api/b.xml" = "<b/>"; "image/units/u" = "u"
        "docs/read.md" = "r"; "docs/other.md" = "o"; "docs/m/x.md" = "x"; "docs/m/plain" = "p"; "docs/own.md" = "o"
        "scripts/lint-fixture.ps1" = "Get-Content docs\m\x.md`n"; "scripts/run.py" = "# docs/m/x.md`n1`n"; "scripts/run.sh" = "# docs/m/x.md`n:`n"
    }
    $q = [string][char]34
    $x = "reads docs/m/x\.md, "; $m = "reads docs/m/\*\*, "; $d = "reads docs/\*\*, "; $sh = "scripts/run.sh"; $py = "scripts/run.py"; $ps = "scripts/lint-qt.ps1"
    # Name, the file, what is replaced ("" = append), by what, and the finding it must give.
    $cases = @(
        @("an undeclared include_str!", "services/a/src/lib.rs", "", "const B: &str = include_str!(${q}../../../docs/other.md$q);`n", "^rust: services/a/src/lib\.rs reads docs/other\.md, "),
        @("an undeclared include_str! over several lines", "services/a/src/lib.rs", "", "const B: &str = include_str!(`n    ${q}../../../docs/other.md$q`n);`n", "^rust: services/a/src/lib\.rs reads docs/other\.md, "),
        @("an include from a path that is computed", "services/a/src/lib.rs", "", "include!(concat!(env!(${q}OUT_DIR$q), ${q}/x.rs$q));`n", "^rust: .*an include without a literal path"),
        @("an undeclared repo_file", "services/a/src/lib.rs", "", "fn b() { repo_file(${q}docs/other.md$q); }`n", "^rust: services/a/src/lib\.rs reads docs/other\.md, "),
        @("a repo_file whose folder is only partly an input", "services/a/src/lib.rs", "", "fn b() { repo_file(&format!(${q}docs/r{name}$q)); }`n", "^rust: services/a/src/lib\.rs reads docs/\*\*, "),
        @("a repo_file of a variable", "services/a/src/lib.rs", "", "fn b() { repo_file(name); }`n", "^rust: .*a repository path without a literal"),
        @("a path on CARGO_MANIFEST_DIR, joined piece by piece", "services/a/src/lib.rs", "", "fn b() { Path::new(env!(${q}CARGO_MANIFEST_DIR$q)).join(${q}..$q).join(${q}..$q).join(${q}docs$q).join(n); }`n", "^rust: services/a/src/lib\.rs reads docs/\*\*, "),
        @("a path on CARGO_MANIFEST_DIR that goes on in a variable", "services/a/src/lib.rs", "", "fn b() { Path::new(env!(${q}CARGO_MANIFEST_DIR$q)).join(${q}../..$q).join(other); }`n", "^rust: .*goes on without a literal"),
        @("an undeclared ../../ in QML", "shell/tests/tst_a.qml", "", "// x`nItem { property url v: ${q}../../docs/other.md$q }`n", "^qt: shell/tests/tst_a\.qml reads docs/other\.md, "),
        @("an undeclared ../ in a CMakeLists.txt", "shell/CMakeLists.txt", "", "set(Y `${CMAKE_CURRENT_SOURCE_DIR}/../docs/other.md)`n", "^qt: shell/CMakeLists\.txt reads docs/other\.md, "),
        @("an undeclared `$here/../ in test-vm-checks.sh", "scripts/test-vm-checks.sh", "", "cat ${q}`$here/../docs/other.md$q`n", "^vmlint: scripts/test-vm-checks\.sh reads docs/other\.md, "),
        @("a path with backslashes in a script a step runs", "scripts/lint-qt.ps1", "", "Get-Content docs\other.md`n", "^qt: scripts/lint-qt\.ps1 reads docs/other\.md, "),
        @("a Join-Path on the root in a script a step runs", "scripts/lint-vm-checks.ps1", "", "Get-Content (Join-Path `$Repo ${q}docs$q)`n", "^vmlint: scripts/lint-vm-checks\.ps1 reads docs/\*\*, "),
        # The base rule: a path after any prefix, a file name in the last piece, pieces that end in a variable.
        @("shell, after a cd to the root", $sh, "", "cd ${q}`$(dirname ${q}`$0$q)/..$q && cat docs/m/x.md`n", "^vmlint: scripts/run\.sh $x"),
        @("shell, `$root/", $sh, "", "cat ${q}`$root/docs/m/x.md$q`n", "^vmlint: scripts/run\.sh $x"),
        @("shell, `${here%/*}/", $sh, "", "cat ${q}`${here%/*}/docs/m/x.md$q`n", "^vmlint: scripts/run\.sh $x"),
        @("shell, a file without an extension", $sh, "", "cat docs/m/plain`n", "^vmlint: scripts/run\.sh reads docs/m/plain, "),
        @("shell, a folder and a variable", $sh, "", "cat docs/m/`$name`n", "^vmlint: scripts/run\.sh $m"),
        @("shell, a glob", $sh, "", "cat docs/m/*.md`n", "^vmlint: scripts/run\.sh $m"),
        @("shell, a `# line in a heredoc is text", $sh, "", "python3 - <<'PY'`n# docs/m/x.md`nPY`n", "^vmlint: scripts/run\.sh $x"),
        @("shell, the root and only a variable", $sh, "", "cat ${q}`$root/`$name$q`n", "^vmlint: scripts/run\.sh: a path on the repository root that goes on"),
        @("Python, pathlib in pieces", $py, "", "Path(root) / ${q}docs$q / ${q}m$q / ${q}x.md$q`n", "^vmlint: scripts/run\.py $x"),
        @("Python, pathlib in pieces, a file without an extension", $py, "", "Path(root) / ${q}docs$q / ${q}m$q / ${q}plain$q`n", "^vmlint: scripts/run\.py reads docs/m/plain, "),
        @("Python, pathlib in pieces that end in a variable", $py, "", "Path(root) / ${q}docs$q / name`n", "^vmlint: scripts/run\.py $d"),
        @("Python, os.path.join", $py, "", "os.path.join(root, ${q}docs$q, ${q}m$q, ${q}x.md$q)`n", "^vmlint: scripts/run\.py $x"),
        @("Python, os.path.join that ends in a variable", $py, "", "os.path.join(root, ${q}docs$q, ${q}m$q, name)`n", "^vmlint: scripts/run\.py $m"),
        @("Python, joinpath that ends in a variable", $py, "", "Path(root).joinpath(${q}docs$q, name)`n", "^vmlint: scripts/run\.py $d"),
        @("Python, a `# line in a docstring is text", $py, "", "t = $q$q$q`n# docs/m/x.md`n$q$q$q`n", "^vmlint: scripts/run\.py $x"),
        @("PowerShell, `$Repo + a string", $ps, "", "Get-Content (`$Repo + $q\docs\m\x.md$q)`n", "^qt: scripts/lint-qt\.ps1 $x"),
        @("PowerShell, `$Repo + a folder + a variable", $ps, "", "Get-Content (`$Repo + $q\docs$q + `$n)`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, `$(Split-Path `$PSScriptRoot) in a string", $ps, "", "Get-Content $q`$(Split-Path `$PSScriptRoot)\docs\m\x.md$q`n", "^qt: scripts/lint-qt\.ps1 $x"),
        @("PowerShell, a variable between the root and the name", $ps, "", "Get-Content $q`$Repo\`$d\m\x.md$q`n", "^qt: scripts/lint-qt\.ps1 $x"),
        @("PowerShell, the root and only variables", $ps, "", "Get-Content $q`$Repo\`$d\`$n$q`n", "^qt: scripts/lint-qt\.ps1: a path on the repository root that goes on"),
        @("PowerShell, Combine", $ps, "", "[IO.Path]::Combine(`$Repo, ${q}docs$q, ${q}m$q, ${q}x.md$q)`n", "^qt: scripts/lint-qt\.ps1 $x"),
        @("PowerShell, Combine that ends in a variable", $ps, "", "[IO.Path]::Combine(`$Repo, ${q}docs$q, `$n)`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, Combine of the root and a variable", $ps, "", "[IO.Path]::Combine(`$Repo, `$n)`n", "^qt: scripts/lint-qt\.ps1: a path on the repository root that goes on"),
        @("PowerShell, nested Join-Path on `$root", $ps, "", "Get-Content (Join-Path (Join-Path `$root ${q}docs$q) ${q}m\x.md$q)`n", "^qt: scripts/lint-qt\.ps1 $x"),
        @("PowerShell, nested Join-Path that ends in a variable", $ps, "", "Get-Content (Join-Path (Join-Path `$root ${q}docs$q) `$n)`n", "^qt: scripts/lint-qt\.ps1 $d"),
        # A whole top-level folder: a bare name, but behind a path prefix.
        @("Rust, ../../ and a top-level folder", "services/a/src/b.rs", "", "read_dir(${q}../../docs$q);`n", "^rust: services/a/src/b\.rs $d"),
        @("Rust, {}/../../ and a top-level folder", "services/a/src/b.rs", "", "read_dir(format!(${q}{}/../../docs$q, env!(${q}CARGO_MANIFEST_DIR$q)));`n", "^rust: services/a/src/b\.rs $d"),
        @("Rust, {r}/ and a top-level folder", "services/a/src/b.rs", "", "read_dir(format!(${q}{r}/docs$q));`n", "^rust: services/a/src/b\.rs $d"),
        @("PowerShell, `$Repo\ and a top-level folder", $ps, "", "Get-ChildItem $q`$Repo\docs$q -Recurse -Filter *.md`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, `$PSScriptRoot\..\ and a top-level folder", $ps, "", "Get-ChildItem $q`$PSScriptRoot\..\docs$q`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, `$(...)\ and a top-level folder", $ps, "", "Get-ChildItem $q`$(Get-Root)\docs$q`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("shell, `$root/ and a top-level folder", $sh, "", "find $q`$root/docs$q -name '*.md'`n", "^vmlint: scripts/run\.sh $d"),
        @("shell, a quoted root and a top-level folder", $sh, "", "find $q`$root$q/docs -name '*.md'`n", "^vmlint: scripts/run\.sh $d"),
        @("shell, `${here%/*}/ and a top-level folder", $sh, "", "ls $q`${here%/*}/docs$q`n", "^vmlint: scripts/run\.sh $d"),
        @("Python, {root}/ and a top-level folder", $py, "", "os.walk(f$q{root}/docs$q)`n", "^vmlint: scripts/run\.py $d"),
        @("Python, %s/ and a top-level folder", $py, "", "os.walk($q%s/docs$q % root)`n", "^vmlint: scripts/run\.py $d"),
        @("QML, ../../ and a top-level folder", "shell/tests/tst_a.qml", "", "Item { property url v: Qt.resolvedUrl(${q}../../docs$q) }`n", "^qt: shell/tests/tst_a\.qml $d"),
        @("C++, ../ and a top-level folder", "shell/a.cpp", "", "QDir(${q}../docs$q).entryList();`n", "^qt: shell/a\.cpp $d"),
        @("C++, a macro and a top-level folder", "shell/a.cpp", "", "QDir(RUYA_SRC $q/docs$q).entryList();`n", "^qt: shell/a\.cpp $d"),
        @("PowerShell, Join-Path and a folder without quotes", $ps, "", "Get-ChildItem (Join-Path `$Repo docs)`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, Set-Location and a folder without quotes", $ps, "", "Set-Location docs`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("PowerShell, a list of folders with a parameter", $ps, "", "gci -Path:docs, image -Recurse`n", "^qt: scripts/lint-qt\.ps1 $d"),
        @("CMake, `${R}/ and a top-level folder", "shell/CMakeLists.txt", "", "file(COPY `${R}/docs DESTINATION x)`n", "^qt: shell/CMakeLists\.txt $d"),
        @("C++, cdUp and a path", "shell/a.cpp", "", "d.cdUp(); d.filePath(${q}docs/m/x.md$q);`n", "^qt: shell/a\.cpp $x"),
        @("C++, cd to a folder", "shell/a.cpp", "", "d.cd(${q}docs$q); d.entryList();`n", "^qt: shell/a\.cpp $d"),
        @("C++, filePath of a folder", "shell/a.cpp", "", "QDir(d.filePath(${q}docs$q)).entryList();`n", "^qt: shell/a\.cpp $d"),
        @("C++, cdUp alone", "shell/a.cpp", "", "d.cdUp(); d.filePath(name);`n", "^qt: shell/a\.cpp: a climb the lint cannot follow"),
        @("CMake, a variable before the path", "shell/CMakeLists.txt", "", "file(READ `${R}/docs/m/x.md T)`n", "^qt: shell/CMakeLists\.txt $x"),
        @("Rust, format! with the root in a variable", "services/a/src/b.rs", "", "let r = ${q}../..$q; read(format!(${q}{r}/docs/m/x.md$q));`n", "^rust: services/a/src/b\.rs $x"),
        @("Rust, the root in a variable", "services/a/src/b.rs", "", "let r = ${q}../..$q; read(format!(${q}{r}/{x}$q));`n", "^rust: services/a/src/b\.rs: a climb the lint cannot follow"),
        @("Rust, joined pieces without CARGO_MANIFEST_DIR", "services/a/src/b.rs", "", "Path::new(BASE).join(${q}docs$q).join(${q}m$q).join(${q}x.md$q);`n", "^rust: services/a/src/b\.rs $x"),
        @("Rust, joined pieces that end in a variable", "services/a/src/b.rs", "", "Path::new(BASE).join(${q}docs$q).join(${q}m$q).join(n);`n", "^rust: services/a/src/b\.rs $m"),
        @("Rust, push of a folder", "services/a/src/b.rs", "", "p.push(${q}docs$q); p.push(n);`n", "^rust: services/a/src/b\.rs $d"),
        @("Rust, climbs without CARGO_MANIFEST_DIR", "services/a/src/b.rs", "", "Path::new(${q}..$q).join(${q}..$q).join(n);`n", "^rust: services/a/src/b\.rs: a climb the lint cannot follow"),
        @("Rust, parent() twice", "services/a/src/b.rs", "", "c.parent().unwrap().parent().unwrap().join(n);`n", "^rust: services/a/src/b\.rs: a climb the lint cannot follow"),
        @("Rust, parent() twice and pieces", "services/a/src/b.rs", "", "c.parent().unwrap().parent().unwrap().join(${q}docs$q).join(${q}x.md$q);`n", "^rust: services/a/src/b\.rs $x"),
        @("a doc read by a core step that docs does not run", "scripts/dev.ps1", "; ${q}own.md$q }", "; Get-Content docs\m\x.md }", "^core: scripts/dev\.ps1 reads docs/m/x\.md, a doc, in a step"),
        @("a core step that is neither in docs nor on no_docs", "scripts/dev.ps1", "function Do-Docs { Test-Text }", "function Do-Docs { 1 }", "^core step Test-Text is not run by"),
        @("a no_docs step that docs does run", "scripts/dev.ps1", "function Do-Docs { Test-Text }", "function Do-Docs { Test-Text; Test-Selfs }", "^core\.no_docs names Test-Selfs"),
        @("a no_docs script the step does not run", "scripts/dev.ps1", "lint-fixture.ps1", "lint-other.ps1", "does not run scripts/lint-fixture\.ps1 with"),
        @("a no_docs script called without its text", "scripts/dev.ps1", " -Dir `$fx;", ";", "^core: scripts/lint-fixture\.ps1 reads docs/m/x\.md, a doc, in a step"),
        @("a no_docs script called with other text", "scripts/dev.ps1", " -Dir `$fx;", " -Dir `$fx\..;", "^core: scripts/lint-fixture\.ps1 reads docs/m/x\.md, a doc, in a step"),
        @("a no_docs script called a second time without its text", "scripts/dev.ps1", "; ${q}own.md$q }", "; & (Join-Path `$PSScriptRoot ${q}lint-fixture.ps1$q) }", "^core: scripts/lint-fixture\.ps1 reads docs/m/x\.md, a doc, in a step"),
        @("a no_docs script called through a variable too", "scripts/dev.ps1", "; ${q}own.md$q }", "; `$l = ${q}lint-fixture.ps1$q; & `$l }", "^core: scripts/lint-fixture\.ps1 reads docs/m/x\.md, a doc, in a step"),
        @("a no_docs script without the text of its call", "scripts/test-parts.json", ", ${q}call$q`: $q-Dir `$fx$q", "", "on_fixture of core\.no_docs for Test-Selfs has an entry without call"),
        @("a no_docs name the step no longer writes", "scripts/dev.ps1", "; ${q}own.md$q }", " }", "^core\.no_docs for Test-Selfs writes own\.md, which nothing it runs names"),
        @("a script variable of dev.ps1 a step uses", "scripts/dev.ps1", "image\units", "api\b.xml", "^rust: scripts/dev\.ps1 reads api/b\.xml, "),
        @("a script a step runs that is no input", "scripts/test-parts.json", ", ${q}scripts/lint-qt.ps1$q", "", "^qt: scripts/dev\.ps1 reads scripts/lint-qt\.ps1, "),
        @("a script that a script names", "scripts/lint-qt.ps1", "", "Start-It ${q}lib-three.ps1$q`n", "^qt: scripts/lint-qt\.ps1 reads scripts/lib-three\.ps1, "),
        @("a new dot-source in dev.ps1", "scripts/dev.ps1", "`$Units =", ". (Join-Path `$PSScriptRoot ${q}lib-three.ps1$q)`n`$Units =", "^scripts/lib-three\.ps1 is not in harness"),
        @("a new dot-source in a library of dev.ps1", "scripts/lib-two.ps1", "", ". (Join-Path `$PSScriptRoot ${q}lib-three.ps1$q)`n", "^scripts/lib-three\.ps1 is not in harness"),
        @("a dot-source of a variable", "scripts/dev.ps1", "`$Units =", ". `$Lib`n`$Units =", "cannot tell what '\. \`$Lib' dot-sources"),
        @("a step in no list", "scripts/dev.ps1", "; Test-Selfs; I", "; Test-Selfs; Test-Icons; I", "^step Test-Icons of the test clause is in no part"),
        @("a test clause that runs a script itself", "scripts/dev.ps1", "; Test-Selfs; I", "; Test-Selfs; & (Join-Path `$PSScriptRoot ${q}lint-qt.ps1$q); I", "^the test clause runs '.*lint-qt\.ps1"),
        @("a step in two lists", "scripts/test-parts.json", "[${q}Test-Text$q,", "[${q}Do-Rust$q, ${q}Test-Text$q,", "^step Do-Rust is listed 2 times"),
        @("a listed step the test clause does not call", "scripts/dev.ps1", "{ Do-Rust }", "{ }", "^step Do-Rust is listed, but the test clause does not call it"),
        @("a part that runs another part's step", "scripts/dev.ps1", "${q}rust$q { Do-Rust }", "${q}rust$q { Do-Rust; Do-Shell }", "^Invoke-Part rust runs 'Do-Rust; Do-Shell', and the part's steps are 'Do-Rust'"),
        @("a part with a core step in it", "scripts/dev.ps1", "${q}rust$q { Do-Rust }; Test-Selfs", "${q}rust$q { Do-Rust; Test-Selfs }", "^Invoke-Part rust runs 'Do-Rust; Test-Selfs'"),
        @("a part whose step runs under a condition", "scripts/dev.ps1", "{ Do-Rust }", "{ if (`$x) { Do-Rust } }", "^Invoke-Part rust runs 'if "),
        @("a part under another part's name", "scripts/dev.ps1", "${q}rust$q { Do-Rust }", "${q}qt$q { Do-Rust }", "^part qt has 2 Invoke-Part calls"),
        @("a part's step outside Invoke-Part", "scripts/dev.ps1", "Invoke-Part ${q}rust$q { Do-Rust }", "Do-Rust", "^part rust has 0 Invoke-Part calls"),
        @("a part's step a second time, outside", "scripts/dev.ps1", "; Test-Selfs; I", "; Test-Selfs; Do-Rust; I", "^step Do-Rust of part rust runs 2 times"),
        @("a part named by a variable", "scripts/dev.ps1", "Invoke-Part ${q}rust$q", "Invoke-Part `$p", "^the lint cannot tell which part"),
        @("a part nobody listed", "scripts/dev.ps1", "; Test-Selfs; I", "; Test-Selfs; Invoke-Part ${q}more$q { Test-Selfs }; I", "^Invoke-Part more: no such part"),
        @("a part that runs in WSL without its state", $ps, "", "wsl -d X`n", "^part qt: scripts/lint-qt\.ps1 runs something in WSL"),
        @("an uncalled Test-* function", "scripts/dev.ps1", "function Do-Docs", "function Test-Lost { 1 }`nfunction Do-Docs", "^function Test-Lost of dev\.ps1 is never called"),
        @("an unmapped file", "new/file.txt", "", "x", "^new/file\.txt is in no part, not in harness and not in core\.only"),
        @("an unknown state", "scripts/test-parts.json", "[${q}wsl$q]", "[${q}wls$q]", "^part vmlint: unknown state 'wls'"),
        @("a stale declared entry", "services/a/src/lib.rs", ".join(NAME)", "", "^declared entry for services/a/src/lib\.rs \(rust\) is stale"),
        @("a declared entry that fits two reads", "services/a/src/lib.rs", "", "fn b() { Path::new(env!(${q}CARGO_MANIFEST_DIR$q)).join(${q}../..$q).join(NAME); }`n", "fits 2 reads, wanted 1"),
        @("a declared read outside the inputs", "scripts/test-parts.json", "${q}reads$q`: [${q}image/units/**$q]", "${q}reads$q`: [${q}image/**$q]", "^rust: the declared entry for services/a/src/lib\.rs reads image/\*\*, "),
        @("a glob the map may not hold", "scripts/test-parts.json", "${q}docs/read.md$q", "${q}docs/[r]ead.md$q", "holds the bad glob")
    )
    $failed = @()
    try {
        foreach ($f in $files.Keys) { & $write $f $files[$f] }
        & $Git -c init.defaultBranch=main -C $dir init -q
        $clean = @(Get-TestPartsProblems $dir)
        if ($clean.Count -gt 0) { $failed += "the clean repository has findings: $($clean -join ' | ')" }
        foreach ($c in $cases) {
            $name, $file, $old, $new, $want = $c
            $text = "$($files[$file])"
            if ($old -and -not $text.Contains($old)) { $failed += "${name}: the fixture $file does not hold '$old'"; continue }
            & $write $file $(if ($old) { $text.Replace($old, $new) } else { "$text`n$new" })
            $found = @(Get-TestPartsProblems $dir (@($files.Keys) + @($file) | Select-Object -Unique))
            if (@($found | Where-Object { $_ -cmatch $want }).Count -eq 0) { $failed += "$name was not found (findings: $($found -join ' | '))" }
            if ($files.Contains($file)) { & $write $file $text } else { Remove-Item -LiteralPath (Join-Path $dir $file) }
        }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

    # The parts a changed path touches, by the map of this repository.
    $real = ConvertFrom-TestParts ([IO.File]::ReadAllText((Join-Path $Root $TestPartsFile)))
    $touch = @(
        @("rust,vmlint", @("services/x.rs")), @("qt", @("shell/qml/x.qml", "shell/kit/qml/x.qml", "shell/cmake/x.cmake", "shell/qml/Shell.qml")), @("rust,qt", @("apps/x/x.qml")), @("qt,vmlint", @("shell/sounds/dreamglass/theme.json")), @("rust,qt", @("shell/art/pads/x.svg")),
        @("rust,qt,vmlint", @("scripts/dev.ps1")), @("rust,qt,vmlint", @("nobody/knows.txt")), @("rust,qt,vmlint", @("Shell/qml/x.qml")),
        @("", @("docs/LEAD.md", "AGENTS.md")), @("qt,vmlint", @("docs/dev-setup.md", "shell/x.cpp")), @("vmlint", @("scripts/lint-a/b.txt")), @("vmlint", @("docs/image-packages.md")), @("qt,vmlint", @("scripts/lint-a.txt"))
    )
    foreach ($t in $touch) {
        $got = @(Get-TouchedParts $real $t[1]) -join ','
        if ($got -cne $t[0]) { $failed += "$($t[1] -join ' + ') touches '$got', wanted '$($t[0])'" }
    }
    foreach ($f in $failed) { Write-Host "    $f" -ForegroundColor Yellow }
    if ($failed.Count -eq 0) { Write-Host "    ok: $($cases.Count) mistakes found, $($touch.Count) touched-part cases right" }
    return ($failed.Count -eq 0)
}

if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
if ($SelfTest) { if (Invoke-SelfTest) { exit 0 } else { exit 1 } }
$problems = @(Get-TestPartsProblems $Root)
foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
if ($problems.Count -gt 0) { exit 1 }
Write-Host "    ok: scripts\test-parts.json covers what the parts of dev.ps1 test read"
exit 0
