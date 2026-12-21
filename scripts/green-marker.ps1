# What a green marker (output\last-green-test.txt, written by `dev.ps1 test` only when it ended
# ALL GREEN on a clean tree whose HEAD did not move during the run) proves about a commit.
# The one place for the marker's text, its reading and the "same tree / docs only / full test" decision;
# dev.ps1 (writes), push-main.ps1 and merge-gate.ps1 (read) all use it. Dot-source it:
#   . (Join-Path $PSScriptRoot "green-marker.ps1")
#   $proof = Read-GreenMarker -Marker <file> -Head <sha> -Git <git.exe>
#   $proof = Select-GreenProof -Marker <file>, <file> -Head <sha> -Git <git.exe>   # a merge train
# The marker holds `commit`, `tree` (the tested commit's tree id, RUY-1981) and `time`. $proof.Mode:
# "same" (HEAD's tree equals the tested tree: the tested content, whatever commits carry it), "docs" (only
# docs\*.md differ and no file under services, shell, apps or scripts names one of them: `dev.ps1 docs` must
# still run) or $null (run the full `dev.ps1 test`); $proof.Why says
# why; $proof.Marker names the marker file that proves it. A marker older than 24 hours, or naming no tree or a tree
# this repository lacks, proves nothing.

# The marker file's text for one green run.
function Format-GreenMarker([string]$Commit, [string]$Tree, [string]$Stamp) {
    return "commit $Commit`ntree $Tree`ntime $Stamp`n"
}

function Read-GreenMarker([string]$Marker, [string]$Head, [string]$Git, [int]$MaxAgeHours = 24) {
    function Proof($Mode, [string]$Why, [string]$Commit = "") {
        return [pscustomobject]@{ Mode = $Mode; Why = $Why; Commit = $Commit; Marker = $Marker }
    }
    if (-not (Test-Path -LiteralPath $Marker)) { return (Proof $null "no green marker ($Marker)") }
    $fields = @{}
    foreach ($line in [IO.File]::ReadAllLines($Marker)) {
        if ($line -match '^(\w+) (\S+)$') { $fields[$Matches[1]] = $Matches[2] }
    }
    $sha = $fields["commit"]
    if (-not ($sha -match '^[0-9a-f]{40}$')) { return (Proof $null "the green marker names no commit") }
    $when = [DateTime]::MinValue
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
    # A doc some test or script reads (include_str!, repo_file, a path in a check) is code for this purpose
    # (RUY-1996): found by grep in HEAD's tree at run time, both slash forms; an error fails closed.
    if ($other.Count -eq 0) {
        foreach ($doc in $changed) {
            $hits = @(& $Git grep -l -F -e $doc -e ($doc -replace '/', '\') $headTree -- services shell apps scripts ':!*.md' 2>$null)
            if ($LASTEXITCODE -ge 2) { return (Proof $null "git grep for readers of $doc failed") }
            if ($LASTEXITCODE -eq 0 -and $hits.Count -gt 0) {
                $reader = "$($hits[0])" -replace '^[0-9a-f]{40,64}:', ''
                return (Proof $null "since the green tree $short, $doc changed and $reader reads it: a doc a test reads needs the full test")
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
