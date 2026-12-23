# Design export lint (RUY-1742, docs/LEAD.md section 5 "A canvas lives on the filesystem, always"): a design canvas on
# claude.ai is private to the owner, so every canvas a spec cites must also be a committed export under docs/design/.
# It fails when
#   A. a `claude.ai/artifact/<id>` URL in docs/specs/*.md has no row in the docs/design/README.md table (matched by id),
#   B. a README row's folder is missing, has no canvas.json or has no *.dc.html file,
#   C. a folder under docs/design/ (apart from ds/, the shared design-system export) has no README row.
# A row is a table line whose first cell is the folder in backticks (`rom-door/`); its URL is read from the same line.
# A folder that was drawn in the repo and is on no canvas has the cell `repo only` where the URL stands, and no URL.
# One line per finding, naming the file or the folder. -SelfTest proves each failure and a green tree on fixture trees.
#
#   .\scripts\lint-design-exports.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
$Repo = Split-Path -Parent $PSScriptRoot

# Returns the findings (empty = fine) for the repository tree at $root.
function Get-DesignExportFindings([string]$root) {
    $findings = New-Object System.Collections.Generic.List[string]
    $designDir = Join-Path $root "docs\design"
    $readmePath = Join-Path $designDir "README.md"
    if (-not (Test-Path -LiteralPath $readmePath)) { $findings.Add("docs/design/README.md: missing"); return $findings }

    $rows = @{}   # folder name -> artifact id ('' when the row has none, 'repo only' for a folder on no canvas)
    foreach ($line in ([IO.File]::ReadAllText($readmePath) -split "`n")) {
        if ($line -notmatch '^\s*\|\s*`(?<dir>[^`/]+)/`\s*\|') { continue }
        $dir = $Matches['dir']   # keep it: the next -match overwrites $Matches
        $id = if ($line -match 'claude\.ai/artifact/(?<id>[A-Za-z0-9]+)') { $Matches['id'] } else { '' }
        if ($line -match '\|\s*repo only\s*\|') {
            if ($id -ne '') { $findings.Add("docs/design/README.md: the row of '$dir/' says 'repo only' and has a claude.ai/artifact URL") }
            $id = 'repo only'
        }
        $rows[$dir] = $id
    }
    $rowIds = @{}
    foreach ($dir in $rows.Keys) {
        if ($rows[$dir] -eq '') { $findings.Add("docs/design/README.md: the row of '$dir/' has no claude.ai/artifact/<id> URL and does not say 'repo only'") }
        elseif ($rows[$dir] -ne 'repo only') { $rowIds[$rows[$dir]] = $dir }
    }

    # A. every cited artifact id has a row.
    $specDir = Join-Path $root "docs\specs"
    if (Test-Path -LiteralPath $specDir) {
        foreach ($spec in (Get-ChildItem -LiteralPath $specDir -Filter *.md -File | Sort-Object Name)) {
            $seen = @{}
            foreach ($m in [regex]::Matches([IO.File]::ReadAllText($spec.FullName), 'claude\.ai/artifact/([A-Za-z0-9]+)')) {
                $id = $m.Groups[1].Value
                if ($seen.ContainsKey($id)) { continue }
                $seen[$id] = $true
                if (-not $rowIds.ContainsKey($id)) {
                    $findings.Add("docs/specs/$($spec.Name): claude.ai/artifact/$id has no row in docs/design/README.md (export the canvas into docs/design/<name>/)")
                }
            }
        }
    }

    # B. every row's folder holds the export.
    foreach ($dir in ($rows.Keys | Sort-Object)) {
        $path = Join-Path $designDir $dir
        if (-not (Test-Path -LiteralPath $path -PathType Container)) { $findings.Add("docs/design/$dir/: listed in README.md but the folder is missing"); continue }
        if (-not (Test-Path -LiteralPath (Join-Path $path "canvas.json") -PathType Leaf)) { $findings.Add("docs/design/$dir/: no canvas.json") }
        if (@(Get-ChildItem -LiteralPath $path -Filter *.dc.html -File).Count -eq 0) { $findings.Add("docs/design/$dir/: no .dc.html file") }
    }

    # C. every folder has a row (ds/ is the shared design-system export and has none).
    foreach ($d in (Get-ChildItem -LiteralPath $designDir -Directory | Sort-Object Name)) {
        if ($d.Name -eq "ds") { continue }
        if (-not $rows.ContainsKey($d.Name)) { $findings.Add("docs/design/$($d.Name)/: has no row in docs/design/README.md") }
    }
    return $findings
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-design-" + [guid]::NewGuid().ToString("N"))
    # One fixture tree: canvases "one" (id AAA111) and "two" (id BBB222), both complete, plus ds/.
    # $mutate runs on the finished tree to break exactly one rule.
    function New-Fixture([string]$name, [scriptblock]$mutate) {
        $root = Join-Path $tmp $name
        $design = Join-Path $root "docs\design"
        New-Item -ItemType Directory -Force (Join-Path $root "docs\specs") | Out-Null
        foreach ($n in @("one", "two", "ds")) { New-Item -ItemType Directory -Force (Join-Path $design $n) | Out-Null }
        foreach ($n in @("one", "two")) {
            [IO.File]::WriteAllText((Join-Path $design "$n\canvas.json"), "{}`n")
            [IO.File]::WriteAllText((Join-Path $design "$n\Main.dc.html"), "<x>`n")
        }
        $readme = "| Folder | Canvas title | claude.ai URL |`n|---|---|---|`n" +
            "| ``one/`` | One | https://claude.ai/artifact/AAA111 |`n" +
            "| ``two/`` | Two | https://claude.ai/artifact/BBB222 |`n`nText below the table mentions ``three/`` and ``ds/``.`n"
        [IO.File]::WriteAllText((Join-Path $design "README.md"), $readme)
        [IO.File]::WriteAllText((Join-Path $root "docs\specs\04.md"), "A https://claude.ai/artifact/AAA111) and again https://claude.ai/artifact/AAA111, and https://claude.ai/artifact/BBB222.`n")
        if ($mutate) { & $mutate $root }
        return $root
    }
    function Edit-File([string]$path, [string]$old, [string]$new) { [IO.File]::WriteAllText($path, [IO.File]::ReadAllText($path).Replace($old, $new)) }
    function Edit-Readme([string]$r, [string]$old, [string]$new) { Edit-File (Join-Path $r "docs\design\README.md") $old $new }
    function Edit-Spec([string]$r) { Edit-File (Join-Path $r "docs\specs\04.md") "https://claude.ai/artifact/BBB222" "docs/design/two/" }
    $cases = @(
        @{ Name = "a complete tree (a repeated URL counts once)"; Expect = 0; Like = ""; Mutate = $null },
        @{ Name = "a spec URL with no README row"; Expect = 1; Like = "*CCC333 has no row*"; Mutate = { param($r) Add-Content -LiteralPath (Join-Path $r "docs\specs\04.md") -Value "See https://claude.ai/artifact/CCC333 too." } },
        @{ Name = "a README row whose folder is missing"; Expect = 1; Like = "*two/*folder is missing*"; Mutate = { param($r) Remove-Item -Recurse -Force (Join-Path $r "docs\design\two") } },
        @{ Name = "a row folder with no canvas.json"; Expect = 1; Like = "*two/*no canvas.json*"; Mutate = { param($r) Remove-Item -Force (Join-Path $r "docs\design\two\canvas.json") } },
        @{ Name = "a row folder with no .dc.html"; Expect = 1; Like = "*two/*no .dc.html*"; Mutate = { param($r) Remove-Item -Force (Join-Path $r "docs\design\two\Main.dc.html") } },
        @{ Name = "a repo only row"; Expect = 0; Like = ""; Mutate = { param($r) Edit-Readme $r "https://claude.ai/artifact/BBB222" "repo only"; Edit-Spec $r } },
        @{ Name = "a repo only row whose folder is not complete"; Expect = 1; Like = "*two/*no canvas.json*"; Mutate = { param($r) Edit-Readme $r "https://claude.ai/artifact/BBB222" "repo only"; Edit-Spec $r; Remove-Item -Force (Join-Path $r "docs\design\two\canvas.json") } },
        @{ Name = "a repo only row with a URL"; Expect = 1; Like = "*two/*says 'repo only' and has*"; Mutate = { param($r) Edit-Readme $r "| Two |" "| Two https://claude.ai/artifact/AAA111 |"; Edit-Readme $r "https://claude.ai/artifact/BBB222" "repo only"; Edit-Spec $r } },
        @{ Name = "a row with neither"; Expect = 1; Like = "*two/*has no claude.ai*"; Mutate = { param($r) Edit-Readme $r "https://claude.ai/artifact/BBB222" "to do"; Edit-Spec $r } },
        @{ Name = "a folder with no README row"; Expect = 1; Like = "*three/*has no row*"; Mutate = { param($r) New-Item -ItemType Directory -Force (Join-Path $r "docs\design\three") | Out-Null } }
    )
    $ok = $true
    $n = 0
    foreach ($c in $cases) {
        $n++
        $root = New-Fixture "case$n" $c.Mutate
        $f = @(Get-DesignExportFindings $root)
        $pass = ($f.Count -eq $c.Expect) -and ($c.Like -eq "" -or $f[0] -like $c.Like)
        if (-not $pass) { $ok = $false; foreach ($line in $f) { Write-Host "      $line" } }
        Write-Host ("    self-test {0}: {1} ({2} finding(s))" -f $c.Name, $(if ($pass) { "ok" } else { "WRONG" }), $f.Count)
    }
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    if (-not $ok) { exit 1 }
    exit 0
}

$findings = @(Get-DesignExportFindings $Repo)
if ($findings.Count -gt 0) {
    foreach ($f in $findings) { Write-Host "    $f" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    design exports: ok"
exit 0
