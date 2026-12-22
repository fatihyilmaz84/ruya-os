# What a green marker (output\last-green-test.txt, written by `dev.ps1 test` only when it ended
# ALL GREEN on a clean tree whose HEAD did not move during the run) proves about a commit.
# The one place for the marker's text, its reading and the "same tree / docs only / full test" decision;
# dev.ps1 (writes), push-main.ps1 and merge-gate.ps1 (read) all use it. Dot-source it:
#   . (Join-Path $PSScriptRoot "green-marker.ps1")
#   $proof = Read-GreenMarker -Marker <file> -Head <sha> -Git <git.exe>
#   $proof = Select-GreenProof -Marker <file>, <file> -Head <sha> -Git <git.exe>   # a merge train
#   $gaps = @(Get-RunGaps -Run <Invoke-DevTest's result> -Marker <file> -Head <sha> -Git <git.exe>)   # a run a gate made
# The marker holds `commit`, `tree` (the tested commit's tree id, RUY-1981) and `time`. $proof.Mode:
# "same" (HEAD's tree equals the tested tree: the tested content, whatever commits carry it), "docs" (only
# docs\*.md differ and none of them is an input of a part in scripts\test-parts.json: `dev.ps1 docs` must
# still run) or $null (run the full `dev.ps1 test`); $proof.Why says
# why; $proof.Marker names the marker file that proves it. A marker older than 24 hours, or naming no tree or a tree
# this repository lacks, proves nothing.

# The marker file's text for one green run.
function Format-GreenMarker([string]$Commit, [string]$Tree, [string]$Stamp) {
    return "commit $Commit`ntree $Tree`ntime $Stamp`n"
}

# The map of what the parts of `dev.ps1 test` read (ADR-061, RUY-1997). This is its one reader and its one
# matcher: Read-GreenMarker below and lint-test-parts.ps1 (which keeps the map true) both use them.
$TestPartsFile = "scripts/test-parts.json"

# One anchored, case-sensitive regex for a list of globs: `**` crosses `/`, `*` does not (unlike -like).
function ConvertTo-GlobRegex([string[]]$Globs) {
    $each = @($Globs | ForEach-Object { [regex]::Escape($_).Replace('\*\*', '.*').Replace('\*', '[^/]*') })
    return New-Object regex ('\A(?:' + ($each -join '|') + ')\z')
}

# The checked map of a test-parts.json text; throws with the reason when it is malformed.
#   Harness, Core: regexes; HarnessGlobs, CoreSteps, CoreOnly: lists; Declared: the exceptions;
#   Parts: name -> { Steps, State, Inputs (globs), Match (regex) }, in the file's order.
function ConvertFrom-TestParts([string]$Json) {
    function Strings($Value, [string]$What, [switch]$Globs, [switch]$MayBeEmpty) {
        if ($Value -isnot [array] -or ($Value.Count -eq 0 -and -not $MayBeEmpty)) { throw "$What is not a list with entries" }
        foreach ($v in $Value) {
            if ($v -isnot [string] -or -not $v) { throw "$What holds something that is no text" }
            if ($Globs -and ($v -notmatch '^[^/\\?\[\]{}][^\\?\[\]{}]*$' -or $v -match '\*\*\*|(^|/)\.\.?(/|$)')) { throw "$What holds the bad glob '$v'" }
        }
        return , [string[]]$Value
    }
    $raw = $Json | ConvertFrom-Json -ErrorAction Stop
    if ($raw.version -ne 1) { throw "version is not 1" }
    $harness = Strings $raw.harness "harness" -Globs
    $only = Strings $raw.core.only "core.only" -Globs
    $steps = Strings $raw.core.steps "core.steps"
    if ($raw.parts -isnot [pscustomobject]) { throw "parts is no object" }
    if ($raw.core.no_docs -isnot [array]) { throw "core.no_docs is not a list" }
    $noDocs = [ordered]@{}   # step -> { OnFixture: script -> the text each call of it must hold; Writes: names of files }
    foreach ($d in $raw.core.no_docs) {
        foreach ($key in "step", "why") { if ($d.$key -isnot [string] -or -not $d.$key) { throw "a core.no_docs entry has no $key" } }
        $what = "of core.no_docs for $($d.step)"
        if ($d.on_fixture -isnot [array]) { throw "on_fixture $what is not a list" }
        $onFixture = [ordered]@{}
        foreach ($o in $d.on_fixture) {
            foreach ($key in "script", "call") { if ($o.$key -isnot [string] -or -not $o.$key.Trim()) { throw "on_fixture $what has an entry without $key" } }
            $onFixture[$o.script] = $o.call
        }
        $writes = Strings $d.writes "writes $what" -MayBeEmpty
        foreach ($w in $writes) { if ($w -notmatch '^[\w-][\w.-]*$') { throw "writes $what holds '$w', which is no bare file name" } }
        $noDocs[$d.step] = [pscustomobject]@{ OnFixture = $onFixture; Writes = $writes }
    }
    $parts = [ordered]@{}
    foreach ($p in $raw.parts.PSObject.Properties) {
        $inputs = Strings $p.Value.inputs "parts.$($p.Name).inputs" -Globs
        $parts[$p.Name] = [pscustomobject]@{
            Steps = Strings $p.Value.steps "parts.$($p.Name).steps"
            State = Strings $p.Value.state "parts.$($p.Name).state"
            Inputs = $inputs; Match = ConvertTo-GlobRegex $inputs
        }
    }
    if ($parts.Count -eq 0) { throw "parts is empty" }
    if ($raw.declared -isnot [array]) { throw "declared is not a list" }
    foreach ($d in $raw.declared) {
        foreach ($key in "file", "part", "anchor", "why") {
            if ($d.$key -isnot [string] -or -not $d.$key) { throw "a declared entry has no $key" }
        }
        if ($d.part -ne "core" -and -not $parts.Contains($d.part)) { throw "the declared entry for $($d.file) names the unknown part '$($d.part)'" }
        $null = Strings $d.reads "the reads of the declared entry for $($d.file)" -Globs -MayBeEmpty
    }
    return [pscustomobject]@{
        HarnessGlobs = $harness; Harness = ConvertTo-GlobRegex $harness; CoreSteps = $steps
        CoreOnly = $only; NoDocs = $noDocs; Core = ConvertTo-GlobRegex $only; Parts = $parts; Declared = $raw.declared
    }
}

# The map as a tree (or commit) holds it; $null when it has none or a malformed one: then nothing can be reused.
function Read-TestParts([string]$Git, [string]$Tree) {
    $text = @(& $Git show "${Tree}:$TestPartsFile" 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0) { return $null }
    try { return ConvertFrom-TestParts $text } catch { return $null }
}

# The parts that must run again when these paths change. A harness path, and a path the map does not know, touch
# every part; a path that only core reads touches none (core always runs).
function Get-TouchedParts($Map, [string[]]$Paths) {
    $touched = @{}
    foreach ($path in $Paths) {
        $readers = @($Map.Parts.Keys | Where-Object { $Map.Parts[$_].Match.IsMatch($path) })
        if ($Map.Harness.IsMatch($path) -or ($readers.Count -eq 0 -and -not $Map.Core.IsMatch($path))) { return @($Map.Parts.Keys) }
        foreach ($r in $readers) { $touched[$r] = $true }
    }
    return @($Map.Parts.Keys | Where-Object { $touched[$_] })
}

function Read-GreenMarker([string]$Marker, [string]$Head, [string]$Git, [int]$MaxAgeHours = 24) {
    $when = [DateTime]::MinValue
    function Proof($Mode, [string]$Why, [string]$Commit = "") {
        return [pscustomobject]@{ Mode = $Mode; Why = $Why; Commit = $Commit; Marker = $Marker; Time = $when }
    }
    if (-not (Test-Path -LiteralPath $Marker)) { return (Proof $null "no green marker ($Marker)") }
    $fields = @{}
    foreach ($line in [IO.File]::ReadAllLines($Marker)) {
        if ($line -match '^(\w+) (\S+)$') { $fields[$Matches[1]] = $Matches[2] }
    }
    $sha = $fields["commit"]
    if (-not ($sha -match '^[0-9a-f]{40}$')) { return (Proof $null "the green marker names no commit") }
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal -bor [Globalization.DateTimeStyles]::AdjustToUniversal
    if (-not [DateTime]::TryParse($fields["time"], [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$when)) {
        return (Proof $null "the green marker has no valid time")
    }
    $age = ((Get-Date).ToUniversalTime() - $when).TotalHours
    if ($age -lt 0 -or $age -gt $MaxAgeHours) { return (Proof $null "the green marker is older than $MaxAgeHours hours ($($fields['time']))") }
    # The tree is the proof (RUY-1981): a merge or rebase makes new commits that carry the tested content.
    $tree = $fields["tree"]
    if ($tree -notmatch '^[0-9a-f]{40,64}$') { return (Proof $null "the green marker names no tree") }
    $basis = $tree
    & $Git cat-file -e "$basis^{tree}" 2>$null
    if ($LASTEXITCODE -ne 0) { return (Proof $null "the green marker's tree $basis is not in this repository") }
    $headTree = "$(& $Git rev-parse "$Head^{tree}" 2>$null)".Trim()
    if ($LASTEXITCODE -ne 0) { return (Proof $null "git could not read the tree of $Head") }
    $changed = @(& $Git diff --name-only --no-renames $basis $headTree)
    if ($LASTEXITCODE -ne 0) { return (Proof $null "git diff from the marker's tree failed") }
    $short = $basis.Substring(0, 10)
    if ($changed.Count -eq 0) { return (Proof "same" "tree $short passed dev.ps1 test at $($fields['time']) and HEAD has the same tree" $sha) }
    $other = @($changed | Where-Object { $_ -notmatch '^docs/.+\.md$' })
    # A doc that a part of the test reads is code for this purpose (RUY-1996): the map at HEAD says which (RUY-1997).
    if ($other.Count -eq 0) {
        $map = Read-TestParts -Git $Git -Tree $headTree
        if (-not $map) { return (Proof $null "only docs\*.md changed, but HEAD has no valid $TestPartsFile to say whether a test reads them") }
        foreach ($doc in $changed) {
            $parts = @(Get-TouchedParts $map $doc)
            if ($parts.Count -gt 0) {
                return (Proof $null "since the green tree $short, $doc changed and $TestPartsFile makes it an input of $($parts -join ', '): a doc a test reads needs the full test")
            }
        }
    }
    if ($other.Count -eq 0) {
        return (Proof "docs" "tree $short passed dev.ps1 test at $($fields['time']); since then only docs\*.md changed ($($changed.Count) files)" $sha)
    }
    return (Proof $null "since the green tree $short, $($other.Count) files outside docs\*.md changed (first: $($other[0]))")
}

# Several tested worktrees (a merge train, RUY-1981): the run is reused only when HEAD's tree equals one
# tested tree ("same"), or differs from one only in docs\*.md ("docs"); else the full test. Missing marker
# files are skipped. Returns one proof (Mode, Why, Marker) like Read-GreenMarker.
function Select-GreenProof([string[]]$Marker, [string]$Head, [string]$Git, [int]$MaxAgeHours = 24) {
    $proofs = @($Marker | ForEach-Object { Read-GreenMarker -Marker $_ -Head $Head -Git $Git -MaxAgeHours $MaxAgeHours })
    foreach ($mode in "same", "docs") {
        $hit = $proofs | Where-Object { $_.Mode -eq $mode } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    $why = if ($proofs.Count -eq 0) { "no marker given" } else { (@($proofs | ForEach-Object { $_.Why }) -join "; ") }
    return [pscustomobject]@{ Mode = $null; Why = $why; Commit = ""; Marker = "" }
}

# Why a run that went green left no marker, when somebody moved HEAD or the tree under it (RUY-2055); "" for every
# other run: a red one, or one whose marker is there.
function Get-RunMove($Run) {
    if ($Run.Code -eq 0 -and $Run.Text -match "(?m)^ALL GREEN \(test\)\s*$" -and $Run.Text -match "(?m)^\s*no green marker: ([^(]+?)\s*(?:\(|$)") { return $Matches[1] }
    return ""
}

# What a `dev.ps1 test` or `dev.ps1 docs` run that a gate has just made lacks to count as green; no output = accepted.
# The one decision for merge-gate.ps1 and push-main.ps1 (RUY-2051: a run that an exception had cut short printed
# ALL GREEN, and the gates read only that line). `docs` needs exit code 0 and its ALL GREEN line; `test` also the
# green marker, written by this run (its time is not before the run's start) for exactly this HEAD and its tree.
function Get-RunGaps($Run, [string]$Marker, [string]$Head, [string]$Git) {
    if ($Run.Code -ne 0) { "exit code 0 (it was $($Run.Code))" }
    if ($Run.Text -notmatch "(?m)^ALL GREEN \($($Run.Mode)\)\s*$") { "the line 'ALL GREEN ($($Run.Mode))'" }
    if ($Run.Mode -ne "test") { return }
    $proof = Read-GreenMarker -Marker $Marker -Head $Head -Git $Git
    if ($proof.Mode -ne "same" -or $proof.Commit -ne $Head) {
        $said = if ($Run.Text -match "(?m)^\s*(no green marker: .+?)\s*$") { $Matches[1] } else { $proof.Why }
        "a green marker for HEAD $($Head.Substring(0, 10)) and its tree ($said)"
    } elseif ($proof.Time -lt $Run.Started.AddTicks(-($Run.Started.Ticks % [TimeSpan]::TicksPerSecond))) {
        # The marker's time has whole seconds, so the start is compared without its fraction.
        "a green marker written by this run (the one there is from $($proof.Time.ToString('u')), the run started $($Run.Started.ToString('u')))"
    }
}
