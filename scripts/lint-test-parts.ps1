# Test parts lint (ADR-061 point 4, RUY-1997): scripts\test-parts.json stays true. The gates skip tests on that
# map's word (green-marker.ps1), so what this lint cannot decide is a finding, never a warning.
#   - Steps: every command in the `test` clause of dev.ps1 is a step in exactly one list (a part's `steps` or
#     `core.steps`) or named in $Plumbing; every listed step is called there; every Test-*/Do-* function of
#     dev.ps1 is reached from that clause ($OtherModes names the ones other modes own).
#   - Harness: dev.ps1, the map, this lint and everything they dot-source, transitively.
#   - Mapped: every file git knows matches harness, a part's inputs or core.only.
#   - Inputs: a part's inputs (or harness) cover every script its steps reach and every repository path read by
#       rust    services\: include!, include_str!, include_bytes!, the arguments of repo_file, load_schema and repo,
#               paths built on CARGO_MANIFEST_DIR, `../` paths;
#       qt      shell\ and apps\: `../` paths in QML, JavaScript, C++ and CMake;
#       vmlint  `../` paths in the shell scripts test-vm-checks.sh reaches;
#       all     the functions and scripts a step reaches: `../` paths, strings that start with a top-level entry
#               of the repository, Join-Path on the repository root.
#     A folder, or a path cut short by a placeholder, needs a glob for the whole folder.
#   - Declared: a read the lint sees but cannot follow (a path in a variable, an include of a build output) needs a
#     `declared` entry: file, part, `anchor` (text of that one line), reads, why. An entry that matches no such
#     line, or more than its `times` (left out: 1), is a finding, and so is a read outside the part's inputs.
# Whole-line comments are not code; a trailing comment that names a path counts (it only widens the inputs).
# Not seen: a path computed without any literal. CI runs every part on every push (ADR-061 point 5).
#
#   .\scripts\lint-test-parts.ps1 [-Root <repo>] [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([string]$Root = "", [switch]$SelfTest)
# An error inside the lint is a finding too (the catch at the end): the caller reads the exit code only.
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "green-marker.ps1")

$Git = Join-Path $env:ProgramFiles "Git\cmd\git.exe"
if (-not (Test-Path $Git)) { $Git = "git" }

# The tool fingerprints a part may name in `state` (RUY-1998 implements them).
$PartStates = @("rust", "qt", "python", "wsl")
# What the `test` clause calls besides steps: it tests nothing.
$Plumbing = @("Remove-Item", "ForEach-Object", "Write-Host", "Wait-LinuxBashBuilds", "Enter-HostLock", "Exit-HostLock", "Get-TreeState", "Write-GreenMarker")
# Test-*/Do-* functions that are no check of `test`: the modes `check` and `docs`.
$OtherModes = @("Do-Check", "Do-Docs")
# Rust helpers that take a path from the repository root: their callers are read, not their bodies.
$RustHelpers = "repo_file|load_schema|repo"

$Ast = "System.Management.Automation.Language"
function Find-Ast($Node, [string]$Type) {
    $t = "$Ast.$Type" -as [type]
    return @($Node.FindAll({ param($n) $n -is $t }.GetNewClosure(), $true))
}

# The state of one run over one repository.
function New-LintState([string]$Repo) {
    $files = @(& $Git -C $Repo -c core.quotepath=false ls-files --cached --others --exclude-standard)
    if ($LASTEXITCODE -ne 0 -or $files.Count -eq 0) { throw "git ls-files failed in $Repo" }
    $gone = @(& $Git -C $Repo -c core.quotepath=false ls-files --deleted)   # deleted, but not yet committed
    if ($gone.Count -gt 0) { $files = @($files | Where-Object { $_ -cnotin $gone }) }
    $s = [pscustomobject]@{
        Repo = $Repo; Files = $files; Known = @{}; Folders = @{}; Tops = @{}; TopRegex = ""
        Problems = New-Object System.Collections.Generic.List[string]
        Reads = @{}                                                  # "part|path|folder?" -> the first reader
        Sites = New-Object System.Collections.Generic.List[object]   # what the lint could not decide
        Parsed = @{}; Functions = @{}; Variables = @{}
    }
    foreach ($f in $files) {
        $s.Known[$f] = $f
        $s.Tops[($f -split '/')[0]] = $true
        for ($d = $f; ($i = $d.LastIndexOf('/')) -gt 0;) {
            $d = $d.Substring(0, $i)
            if ($s.Folders.ContainsKey($d)) { break }
            $s.Folders[$d] = $d
        }
    }
    $s.TopRegex = "(?:" + ((@($s.Tops.Keys) | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|') + ")"
    return $s
}

function Add-Site($S, [string]$Part, [string]$File, [string]$Text, [string]$Why) {
    $S.Sites.Add([pscustomobject]@{ Part = $Part; File = $File; Text = ($Text -replace '\s+', ' ').Trim(); Why = $Why })
}

# Notes that $File reads the repository path $Path. $Cut: a placeholder follows, so only its folder is known.
function Add-Read($S, [string]$Part, [string]$File, [string]$Path, [bool]$Cut, [string]$Text) {
    $p = $Path.Replace('\', '/')
    $star = $p.IndexOfAny([char[]]'*?')
    if ($star -ge 0) { $p = $p.Substring(0, $star); $Cut = $true }
    if ($Cut) { $p = $p.Substring(0, $p.LastIndexOf('/') + 1) }
    $folder = $p.EndsWith('/')
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($seg in $p.Split('/')) {
        if ($seg -eq "" -or $seg -eq ".") { continue }
        if ($seg -ne "..") { $out.Add($seg) }
        elseif ($out.Count -gt 0) { $out.RemoveAt($out.Count - 1) }
        else { Add-Site $S $Part $File $Text "it leaves the repository"; return }
    }
    $p = $out -join '/'
    if (-not $p) { Add-Site $S $Part $File $Text "it reads from the repository root"; return }
    # Windows ignores case, the map does not: the name git has is the one that counts.
    if ($S.Known.ContainsKey($p)) { $p = $S.Known[$p] } elseif ($S.Folders.ContainsKey($p)) { $p = $S.Folders[$p]; $folder = $true }
    $key = "$Part|$p|$folder"
    if (-not $S.Reads.ContainsKey($key)) { $S.Reads[$key] = [pscustomobject]@{ Part = $Part; Path = $p; Folder = $folder; File = $File } }
}

# Whether the part's inputs (or harness) hold the path; for a folder, any file at any depth in it.
function Test-Covered($Map, [string]$Part, [string]$Path, [bool]$Folder) {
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

# `../` paths whose first name after the climb is a top-level entry: `../../api/x`, "$here/../image/$name".
function Add-ClimbReads($S, [string]$Part, [string]$File, [string]$Text) {
    if (-not $Text.Contains("..")) { return }
    $end = "\s`"'``()\[\]{};,:$%<>|*?\\"
    foreach ($m in [regex]::Matches($Text, "(?<![.\w])\.\./($($S.TopRegex)(?![\w.-])(?:/[^$end]*)?)([$%{*?]?)")) {
        Add-Read $S $Part $File $m.Groups[1].Value ($m.Groups[2].Length -gt 0) (Get-LineAt $Text $m.Index)
    }
}

# Strings that name a path from the repository root: "docs/specs/x.md", "api/dbus/$file". With a slash only: "shell" is also a word.
function Add-RootedReads($S, [string]$Part, [string]$File, [string]$Text) {
    foreach ($m in [regex]::Matches($Text, "[`"'](?:\./)?($($S.TopRegex)/[^\s`"'$%{}\\]*)([$%{\s]?)")) {
        if ($m.Groups[2].Value -match '\s') { continue }   # a sentence
        Add-Read $S $Part $File $m.Groups[1].Value ($m.Groups[2].Length -gt 0) (Get-LineAt $Text $m.Index)
    }
}

function Read-Code($S, [string]$File, [string]$Comment) {
    $text = [IO.File]::ReadAllText((Join-Path $S.Repo $File)).Replace("`r`n", "`n")
    return [regex]::Replace($text, "(?m)^[ \t]*$Comment.*$", "")
}

# ---- rust -------------------------------------------------------------------------------------------------
function Add-RustReads($S) {
    foreach ($file in $S.Files) {
        if (-not $file.StartsWith("services/") -or $file -notmatch '\.(rs|toml)$') { continue }
        $code = Read-Code $S $file $(if ($file.EndsWith(".rs")) { "//" } else { "#" })
        Add-ClimbReads $S "rust" $file $code
        if (-not $file.EndsWith(".rs")) { continue }
        Add-RootedReads $S "rust" $file $code
        $dir = $file.Substring(0, $file.LastIndexOf('/'))
        foreach ($m in [regex]::Matches($code, '\binclude(?:_str|_bytes)?!\s*[(\[{]')) {
            $line = Get-LineAt $code $m.Index
            $lit = ([regex]'\G\s*"([^"]+)"\s*,?\s*[)\]}]').Match($code, $m.Index + $m.Length)
            if ($lit.Success) { Add-Read $S "rust" $file "$dir/$($lit.Groups[1].Value)" $false $line }
            else { Add-Site $S "rust" $file $line "an include without a literal path" }
        }
        foreach ($m in [regex]::Matches($code, "(?<!\bfn\s+)(?<![\w.])(?:$RustHelpers)\s*\(")) {
            $line = Get-LineAt $code $m.Index
            $at = $m.Index + $m.Length
            $lit = ([regex]'\G\s*&?\s*(?:format!\s*\(\s*)?"([^"{]*)([{"])').Match($code, $at)
            $chain = ([regex]'\G\s*\)\s*\.join\(\s*"([^"]+)"\s*\)').Match($code, $at)
            if ($lit.Success) { Add-Read $S "rust" $file $lit.Groups[1].Value ($lit.Groups[2].Value -eq "{") $line }
            elseif ($chain.Success) { Add-Read $S "rust" $file $chain.Groups[1].Value $false $line }
            else { Add-Site $S "rust" $file $line "a repository path without a literal" }
        }
        Add-ManifestReads $S $file $code
        foreach ($m in [regex]::Matches($code, 'current_dir\(\)|current_exe\(\)[^;]*\.(?:parent|ancestors|pop)\(|\bfile!\(\)|CARGO_WORKSPACE_DIR|CARGO_TARGET_DIR|--show-toplevel')) {
            Add-Site $S "rust" $file (Get-LineAt $code $m.Index) "a path from another root than the crate"
        }
    }
}

# Paths built on CARGO_MANIFEST_DIR, the crate's folder.
function Add-ManifestReads($S, [string]$File, [string]$Code) {
    $crate = ($File -split '/')[0..1] -join '/'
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
            continue
        }
        Add-Read $S "rust" $File "$crate/$path" $cut $line
    }
    if ($anchors.Count -eq 0) { return }
    foreach ($m in [regex]::Matches($Code, '(?<!_with\()"(?:\.\./)*\.\./?"')) {
        if (@($used | Where-Object { $m.Index -ge $_[0] -and $m.Index -lt $_[1] }).Count -gt 0) { continue }
        Add-Site $S "rust" $File (Get-LineAt $Code $m.Index) "a climb the lint cannot follow"
    }
}

# ---- qt ---------------------------------------------------------------------------------------------------
function Add-QtReads($S) {
    foreach ($file in $S.Files) {
        if ($file -notmatch '^(?:shell|apps)/' -or $file -notmatch '(?:\.(?:qml|js|mjs|cpp|h|cmake)|/CMakeLists\.txt)$') { continue }
        $code = Read-Code $S $file $(if ($file -match '\.(?:cmake|txt)$') { "#" } else { "//" })
        Add-ClimbReads $S "qt" $file $code
        foreach ($m in [regex]::Matches($code, '(?<=["''/}])(?:\.\./)+(?:\.\.)?(?=["''$%])|/\.\.(?=["''$%])|QFINDTESTDATA|CMAKE_SOURCE_DIR|PROJECT_SOURCE_DIR')) {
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

# Reads the strings and Join-Path calls of a piece of PowerShell; returns the scripts it names.
function Add-PowerShellReads($S, [string]$Part, [string]$File, $Node) {
    foreach ($str in @(Find-Ast $Node "StringConstantExpressionAst") + @(Find-Ast $Node "ExpandableStringExpressionAst")) {
        $v = $str.Value.Replace('\', '/')
        $name = Get-NamedScript $S $v
        if ($name) { $name }
        Add-ClimbReads $S $Part $File "`"$v`""
        if ($str -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { $v = $v -replace '^\$(?:Repo|Root)/', '' }
        Add-RootedReads $S $Part $File "`"$v`""
    }
    foreach ($c in (Find-Ast $Node "CommandAst")) {
        if ($c.GetCommandName() -ne "Join-Path") { Add-RootArguments $S $Part $File $c; continue }
        $args_ = @($c.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -isnot [System.Management.Automation.Language.CommandParameterAst] })
        if ($args_.Count -ne 2) { Add-Site $S $Part $File $c.Extent.Text "a Join-Path the lint cannot read"; continue }
        $base = $args_[0].Extent.Text; $child = $args_[1]
        $prefix = if ($base -cmatch $RootText) { "" } elseif ($base -eq '$PSScriptRoot') { "scripts/" } else { continue }
        if ($child -is [System.Management.Automation.Language.StringConstantExpressionAst]) { Add-Read $S $Part $File ($prefix + $child.Value) $false $c.Extent.Text }
        elseif ($child -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
            Add-Read $S $Part $File ($prefix + ($child.Value -replace '\$.*$', '')) $true $c.Extent.Text
        } else { Add-Site $S $Part $File $c.Extent.Text "a Join-Path without a literal" }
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

# The scripts a shell or Python script names, with its own reads noted.
function Add-TextScriptReads($S, [string]$Part, [string]$File) {
    $code = Read-Code $S $File "#"
    Add-ClimbReads $S $Part $File $code
    if ($File.EndsWith(".py")) { Add-RootedReads $S $Part $File $code }
    foreach ($m in [regex]::Matches($code, '\$\{?(?:here|HERE)\}?/\.\.(?:["''\s)]|/["''$\s)])|dirname "?\$\{?(?:here|HERE)\b')) {
        Add-Site $S $Part $File (Get-LineAt $code $m.Index) "a climb the lint cannot follow"
    }
    foreach ($n in @([regex]::Matches($code, '(?<![\w.-])(?:lib/)?\w[\w.-]*\.(?:sh|py|ps1|txt|qml|cred)(?![\w-])') | ForEach-Object { $_.Value } | Select-Object -Unique)) {
        $name = Get-NamedScript $S $n
        if ($name) { $name }
    }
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

# The reads of a part's steps: the functions of dev.ps1 they reach, and the scripts those run.
function Add-StepReads($S, [string]$Part, [string[]]$Steps, [string[]]$OtherSteps) {
    $queue = New-Object System.Collections.Generic.Queue[object]   # (the reader, the script it names)
    $nodes = New-Object System.Collections.Generic.Queue[object]   # function bodies, and the script variables they use
    foreach ($f in (Get-ReachedFunctions $S $Steps $OtherSteps)) { $nodes.Enqueue(@($S.Functions[$f].File, $S.Functions[$f].Ast.Body)) }
    $used = @{}
    while ($nodes.Count -gt 0) {
        $file, $node = $nodes.Dequeue()
        foreach ($n in @(Add-PowerShellReads $S $Part $file $node)) { $queue.Enqueue(@($file, $n)) }
        foreach ($v in (Find-Ast $node "VariableExpressionAst")) {
            $name = $v.VariablePath.UserPath -replace '^(?:script|global):', ''
            if ($used[$name] -or -not $S.Variables.ContainsKey($name)) { continue }
            $used[$name] = $true
            foreach ($value in $S.Variables[$name]) { $nodes.Enqueue($value) }
        }
    }
    $seen = @{ "scripts/dev.ps1" = $true }   # its functions are read one by one, above
    while ($queue.Count -gt 0) {
        $by, $file = $queue.Dequeue()
        Add-Read $S $Part $by $file $false $file
        if ($seen[$file]) { continue }
        $seen[$file] = $true
        if ($file.EndsWith(".ps1")) {
            $null = @(Get-DotSources $S $file)
            foreach ($n in @(Add-PowerShellReads $S $Part $file (Get-ScriptAst $S $file))) { $queue.Enqueue(@($file, $n)) }
        } elseif ($file -match '\.(sh|py)$') {
            foreach ($n in @(Add-TextScriptReads $S $Part $file)) {
                # The Linux fixtures read a .ps1 as text (nothing there can run it): an input, but not followed.
                if ($n.EndsWith(".ps1")) { Add-Read $S $Part $file $n $false $n } else { $queue.Enqueue(@($file, $n)) }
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

function Get-TestPartsProblems([string]$Repo) {
    $S = New-LintState $Repo
    $file = Join-Path $Repo $TestPartsFile
    if (-not (Test-Path -LiteralPath $file)) { return @("$TestPartsFile does not exist") }
    try { $Map = ConvertFrom-TestParts ([IO.File]::ReadAllText($file)) } catch { return @("${TestPartsFile}: $($_.Exception.Message)") }

    foreach ($p in $Map.Parts.Keys) {
        foreach ($t in $Map.Parts[$p].State) { if ($t -cnotin $PartStates) { $S.Problems.Add("part ${p}: unknown state '$t' (known: $($PartStates -join ', '))") } }
    }
    $all = @($Map.Harness, $Map.Core) + @($Map.Parts.Values | ForEach-Object { $_.Match })
    foreach ($f in $S.Files) {
        $known = $false
        foreach ($m in $all) { if ($m.IsMatch($f)) { $known = $true; break } }
        if (-not $known) { $S.Problems.Add("$f is in no part, not in harness and not in core.only") }
    }
    Add-HarnessProblems $S $Map
    $clause = Get-TestClause $S
    if ($clause) { Add-StepProblems $S $Map $clause }

    if ($Map.Parts.Contains("rust")) { Add-RustReads $S }
    if ($Map.Parts.Contains("qt")) { Add-QtReads $S }
    $steps = @($Map.CoreSteps) + @($Map.Parts.Values | ForEach-Object { $_.Steps })
    foreach ($p in $Map.Parts.Keys) { Add-StepReads $S $p $Map.Parts[$p].Steps $steps }
    $gaps = @($S.Reads.Values | Where-Object { -not (Test-Covered $Map $_.Part $_.Path $_.Folder) })
    # What git ignores (build output) is in no commit, so no change of it can be missed.
    $ignored = @(if ($gaps) { & $Git -C $Repo check-ignore --no-index -- @($gaps | ForEach-Object { "$($_.Path)/" } | Select-Object -Unique) })
    foreach ($g in $gaps) {
        if ("$($g.Path)/" -cin $ignored -and -not $S.Known.ContainsKey($g.Path)) { continue }
        $S.Problems.Add("$($g.Part): $($g.File) reads $($g.Path)$(if ($g.Folder) { '/**' }), which is not in its inputs")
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
  "core": { "steps": ["Test-Text", "Test-Selfs"], "only": ["docs/**", "api/**"] },
  "declared": [{ "file": "services/a/src/lib.rs", "part": "rust", "anchor": "join(NAME)", "reads": ["image/units/**"], "why": "a constant" }] }
'@
    $dev = @'
param($Command)
. (Join-Path $PSScriptRoot "lib-one.ps1")
$Units = "image\units"
function Test-Text { "text" }
function Test-Selfs { Test-Inner }
function Test-Inner { "in core: docs\other.md" }
function Do-Rust { Use-One; $Units }
function Do-Shell { Test-Icons; Test-Selfs }
function Test-Icons { & (Join-Path $PSScriptRoot "lint-qt.ps1") }
function Test-VmChecks { & (Join-Path $PSScriptRoot "lint-vm-checks.ps1") }
function Do-Docs { Test-Text }
switch ($Command) {
    "docs" { Do-Docs }
    "test" { Test-Text; Test-VmChecks; Do-Rust; Test-Selfs; Do-Shell; Write-GreenMarker $x }
}
'@
    $rust = @'
/// include_str!("../../../docs/comment.md") in a comment is no read.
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
        "scripts/lint-vm-checks.ps1" = "bash (Join-Path `$PSScriptRoot `"test-vm-checks.sh`")`n"
        "scripts/test-vm-checks.sh" = "here=`$(pwd)`ncat `"`$here/../image/units/u`"`n"
        "shell/tests/tst_a.qml" = "Item { property url u: Qt.resolvedUrl(`"../../api/a.xml`") }`n"
        "shell/CMakeLists.txt" = "set(X `${CMAKE_CURRENT_SOURCE_DIR}/../api/a.xml)`n"
        "api/a.xml" = "<a/>"; "api/b.xml" = "<b/>"; "image/units/u" = "u"
        "docs/read.md" = "r"; "docs/other.md" = "o"; "docs/comment.md" = "c"
    }
    $q = [string][char]34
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
        @("a script variable of dev.ps1 a step uses", "scripts/dev.ps1", "image\units", "api\b.xml", "^rust: scripts/dev\.ps1 reads api/b\.xml, "),
        @("a script a step runs that is no input", "scripts/test-parts.json", ", ${q}scripts/lint-qt.ps1$q", "", "^qt: scripts/dev\.ps1 reads scripts/lint-qt\.ps1, "),
        @("a script that a script names", "scripts/lint-qt.ps1", "", "Start-It ${q}lib-three.ps1$q`n", "^qt: scripts/lint-qt\.ps1 reads scripts/lib-three\.ps1, "),
        @("a new dot-source in dev.ps1", "scripts/dev.ps1", "`$Units =", ". (Join-Path `$PSScriptRoot ${q}lib-three.ps1$q)`n`$Units =", "^scripts/lib-three\.ps1 is not in harness"),
        @("a new dot-source in a library of dev.ps1", "scripts/lib-two.ps1", "", ". (Join-Path `$PSScriptRoot ${q}lib-three.ps1$q)`n", "^scripts/lib-three\.ps1 is not in harness"),
        @("a dot-source of a variable", "scripts/dev.ps1", "`$Units =", ". `$Lib`n`$Units =", "cannot tell what '\. \`$Lib' dot-sources"),
        @("a step in no list", "scripts/dev.ps1", "; Do-Rust;", "; Do-Rust; Test-Icons;", "^step Test-Icons of the test clause is in no part"),
        @("a test clause that runs a script itself", "scripts/dev.ps1", "; Do-Rust;", "; Do-Rust; & (Join-Path `$PSScriptRoot ${q}lint-qt.ps1$q);", "^the test clause runs '.*lint-qt\.ps1"),
        @("a step in two lists", "scripts/test-parts.json", "[${q}Test-Text$q,", "[${q}Do-Rust$q, ${q}Test-Text$q,", "^step Do-Rust is listed 2 times"),
        @("a listed step the test clause does not call", "scripts/dev.ps1", "; Do-Rust;", ";", "^step Do-Rust is listed, but the test clause does not call it"),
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
            $found = @(Get-TestPartsProblems $dir)
            if (@($found | Where-Object { $_ -cmatch $want }).Count -eq 0) { $failed += "$name was not found (findings: $($found -join ' | '))" }
            if ($files.Contains($file)) { & $write $file $text } else { Remove-Item -LiteralPath (Join-Path $dir $file) }
        }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

    # The parts a changed path touches, by the map of this repository.
    $real = ConvertFrom-TestParts ([IO.File]::ReadAllText((Join-Path $Root $TestPartsFile)))
    $touch = @(
        @("rust,vmlint", @("services/x.rs")), @("qt", @("shell/qml/x.qml")), @("rust,qt", @("shell/art/pads/x.svg")),
        @("rust,qt,vmlint", @("scripts/dev.ps1")), @("rust,qt,vmlint", @("nobody/knows.txt")), @("rust,qt,vmlint", @("Shell/qml/x.qml")),
        @("", @("docs/LEAD.md", "README.md")), @("qt,vmlint", @("docs/dev-setup.md", "shell/x.cpp")), @("qt", @("apps/a/b/c.json")), @("rust,qt,vmlint", @("apps/a/c.json"))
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
try {
    if ($SelfTest) { if (Invoke-SelfTest) { exit 0 } else { exit 1 } }
    $problems = @(Get-TestPartsProblems $Root)
} catch {
    Write-Host "    the lint itself failed: $($_.Exception.Message) $($_.ScriptStackTrace)" -ForegroundColor Yellow
    exit 1
}
foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
if ($problems.Count -gt 0) { exit 1 }
Write-Host "    ok: scripts\test-parts.json covers what the parts of dev.ps1 test read"
exit 0
