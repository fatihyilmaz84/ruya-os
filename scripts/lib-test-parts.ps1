# Which parts of `dev.ps1 test` must run and which are proved by an earlier green run (ADR-061 points 2-3, RUY-1998).
# Dot-source it (it brings green-marker.ps1, which reads the map scripts\test-parts.json, and lib-host-lock.ps1);
# dev.ps1 plans and records with it, merge-gate.ps1 and push-main.ps1 say with it what a run would do.
#
# output\green-parts.json holds one verdict per part and tree: { part, tree, time (UTC), state, green }.
#   - Written only for a clean tree. A part that starts gets a red verdict at once; it turns green when its steps have
#     ended green and HEAD, the tree and the part's tools are still what they were when the run began. So a part that
#     goes red, or is killed or cut off, stays red whatever it said before, and what fails after a part takes nothing
#     from it (RUY-2176).
#   - A write that cannot put its file in place, because another program has the old one open, leaves the records in
#     green-parts.tmp beside it. While that file is there it is the newest state, so it is the one that is read.
#   - A reused part writes nothing: its record keeps the tree and the time of the run that tested it, so reuse never
#     makes a record younger.
#   - `state` is a hash of the part's tools (test-parts.json `state`; Get-PartState): what a tree id cannot see.
# Get-PartPlan reuses a part when the newest verdict on its present inputs is green, under 24 hours old and of the same
# state. Every doubt runs the part: a file that cannot be read whole, another version, a tree this repository lacks, a
# git call or a tool that fails, a map that cannot be read.
. (Join-Path $PSScriptRoot "green-marker.ps1")
. (Join-Path $PSScriptRoot "lib-host-lock.ps1")

$QtDir = if ($env:RUYA_QT_DIR) { $env:RUYA_QT_DIR } else { "D:\dev\Qt\6.10.3\msvc2022_64" }

# The real CMake, "" when there is none. devkitPro (MSYS2) puts its own cmake first on PATH, and that one can't drive the
# Visual Studio generator, so never trust PATH: %ProgramFiles%\CMake, then the copy Visual Studio
# ships, then whatever PATH has.
function Find-CMake {
    $candidates = @(Join-Path $env:ProgramFiles "CMake\bin\cmake.exe")
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root) { continue }
        $candidates += @(Get-ChildItem (Join-Path $root "Microsoft Visual Studio\*\*\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe") -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName })
    }
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    $onPath = Get-Command cmake -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    return ""
}

# ---- the tools' state --------------------------------------------------------------------------------------
# What a tool prints about itself; throws when it does not run, fails or says nothing.
function Get-ToolText([string]$Exe, [string[]]$Arguments) {
    $said = @(& $Exe @Arguments 2>$null | ForEach-Object { "$_" })
    if ($LASTEXITCODE -ne 0 -or -not ($said -join "").Trim()) { throw "$Exe $($Arguments -join ' ') did not say what it is" }
    return "$Exe $($Arguments -join ' '): $($said -join ' ')"
}
# The compiler and the Windows SDK that cargo's linker and CMake take: the names of the installed versions.
function Get-MsvcText {
    $found = @(Get-ChildItem "$env:ProgramFiles\Microsoft Visual Studio\*\*\VC\Tools\MSVC\*", "${env:ProgramFiles(x86)}\Windows Kits\10\Lib\*" -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    if (-not $found) { throw "no Visual C++ tools found" }
    return $found
}
# The text of one `state` name of test-parts.json ($PartStates in lint-test-parts.ps1 lists the names).
function Get-StateText([string]$Name, [string]$Root) {
    switch -CaseSensitive ($Name) {
        "rust" {
            Push-Location (Join-Path $Root "services")          # rust-toolchain.toml picks the toolchain by folder
            try {
                foreach ($tool in @("rustc", "-Vv"), @("cargo", "-Vv"), @("cargo", "clippy", "-V"), @("cargo", "fmt", "--version"), @("rustup", "target", "list", "--installed")) {
                    Get-ToolText $tool[0] $tool[1..9]
                }
            } finally { Pop-Location }
            "RUSTFLAGS $env:RUSTFLAGS"
            Get-MsvcText
        }
        "qt" {
            foreach ($file in "Qt6Core.dll", "Qt6Quick.dll", "qmllint.exe") {
                $f = Get-Item -LiteralPath (Join-Path $QtDir "bin\$file") -ErrorAction Stop
                "$($f.FullName) $($f.Length) $($f.LastWriteTimeUtc.Ticks)"
            }
            Get-ToolText (Find-CMake) @("--version")
            Get-MsvcText
        }
        "python" { Get-ToolText (Get-Command python -ErrorAction Stop).Source @("-I", "-VV") }
        "wsl" {
            . (Join-Path $PSScriptRoot "lib-bash.ps1")
            Get-LinuxBashState
        }
        default { throw "no such state: $Name" }
    }
}
# One hash for the states a part names; "" when one of them cannot be read.
function Get-PartState([string[]]$Names, [string]$Root) {
    try {
        $text = @(foreach ($n in $Names) { "[$n]"; Get-StateText $n $Root }) -join "`n"
        $sha = [Security.Cryptography.SHA256]::Create()
        return -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString("x2") })
    } catch {
        Write-Host "    the state of $($Names -join ', ') cannot be read: $_" -ForegroundColor Yellow
        return ""
    }
}

# ---- the records -------------------------------------------------------------------------------------------
function Get-PartRecordsPath([string]$Root) { return (Join-Path $Root "output\green-parts.json") }

# The verdicts of a records text. One bad entry spoils the text: it could have been the red one. Throws.
function ConvertFrom-PartRecords([string]$Json) {
    $raw = $Json | ConvertFrom-Json -ErrorAction Stop
    if ($raw -isnot [pscustomobject] -or $raw.version -isnot [int] -or $raw.version -ne 1 -or $raw.records -isnot [array]) { throw "it is no list of records of version 1" }
    foreach ($r in $raw.records) {
        if ($r.part -isnot [string] -or $r.part -notmatch '\A[\w-]+\z' -or $r.tree -isnot [string] -or $r.tree -cnotmatch '\A[0-9a-f]{40,64}\z' -or
            $r.green -isnot [bool] -or $r.state -isnot [string] -or $r.state -cnotmatch $(if ($r.green) { '\A[0-9a-f]{64}\z' } else { '\A([0-9a-f]{64})?\z' }) -or
            $r.time -isnot [string] -or $null -eq (Read-Stamp $r.time)) { throw "it holds a bad record" }
        [pscustomobject]@{ Part = $r.part; Tree = $r.tree; Time = Read-Stamp $r.time; State = $r.state; Green = $r.green }
    }
}

# Runs a body that throws while another program (a virus scanner, a reader) has its file open: again and again for
# $PartRecordsTrySec seconds, then the last error is the caller's.
$PartRecordsTrySec = 5
function Invoke-FileTries([scriptblock]$Body) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return (& $Body) } catch { if ($clock.Elapsed.TotalSeconds -ge $PartRecordsTrySec) { throw } }
        Start-Sleep -Milliseconds 200
    }
}

# { Records; Problem } of a records file. No file is no records; one that cannot be read whole is a Problem.
function Read-PartRecords([string]$Path) {
    $problem = ""; $records = @()
    $from = @(@((Get-JsonTemp $Path), $Path) | Where-Object { Test-Path -LiteralPath $_ })[0]
    if ($from) {
        try { $records = @(ConvertFrom-PartRecords (Invoke-FileTries { [IO.File]::ReadAllText($from) })) } catch { $problem = "$from cannot be read ($_)" }
    }
    return [pscustomobject]@{ Records = $records; Problem = $problem }
}

# The verdicts of several files as one: the newest per part and tree, red before green in the same second. A file with
# a Problem might have held a red verdict, so then the whole has the Problem and no records.
function Join-PartRecords($Reads) {
    foreach ($r in $Reads) { if ($r.Problem) { return [pscustomobject]@{ Records = @(); Problem = $r.Problem } } }
    $old = (Get-Date).ToUniversalTime().AddHours(-$GreenMaxAgeHours)
    $all = @($Reads | ForEach-Object { $_.Records } | Where-Object { $_.Time -ge $old })
    $records = @($all | Group-Object Part, Tree | ForEach-Object { $_.Group | Sort-Object @{ Expression = "Time"; Descending = $true }, Green | Select-Object -First 1 })
    return [pscustomobject]@{ Records = $records; Problem = "" }
}

# Reads and writes the records of a checkout as one step for every process on this PC: a gate reads the file of a
# worktree whose test may be writing it.
function Use-PartRecords([scriptblock]$Body) {
    $mutex = New-Object System.Threading.Mutex($false, "Local\RuyaOS-green-parts")
    $got = $false
    try {
        try { $got = $mutex.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $got = $true }
        if (-not $got) { throw "another process holds the green parts records" }
        & $Body
    } finally {
        if ($got) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# Throws when the records are nowhere: neither in place nor whole in the file beside it.
function Write-PartRecords([string]$Path, $Records) {
    $list = @($Records | ForEach-Object { @{ part = $_.Part; tree = $_.Tree; time = (Format-Stamp $_.Time); state = $_.State; green = $_.Green } })
    $file = @{ version = 1; records = $list }
    try { Invoke-FileTries { if (-not (Write-JsonFile $Path $file)) { throw "cannot write $Path" } } } catch {
        $temp = Get-JsonTemp $Path
        $beside = try { [IO.File]::ReadAllText($temp) } catch { "" }
        if ($beside -cne ($file | ConvertTo-Json -Compress)) { throw }
        Write-Host "    cannot replace $Path (another program has it open): its new text is in $temp, which counts until a later write" -ForegroundColor Yellow
    }
}

# Writes this run's verdicts ({ Part; Tree; State; Green } each, timed now) over the older ones on the same tree. A file
# that cannot be read is replaced.
function Set-PartVerdicts([string]$Path, $Verdicts) {
    $now = (Get-Date).ToUniversalTime()
    Use-PartRecords {
        $kept = (Join-PartRecords @(Read-PartRecords $Path)).Records
        $new = foreach ($v in $Verdicts) {
            $kept = @($kept | Where-Object { $_.Part -cne $v.Part -or $_.Tree -cne $v.Tree })
            [pscustomobject]@{ Part = $v.Part; Tree = $v.Tree; Time = $now; State = $v.State; Green = $v.Green }
        }
        Write-PartRecords $Path (@($kept) + @($new))
    }
}

# The records of $Root and of the worktrees whose branches it merged, as one ({ Records; Problem }); -Write stores them
# in $Root. With a Problem that is an empty file: every part runs.
function Merge-PartRecords([string]$Root, [string[]]$Worktrees, [switch]$Write) {
    return Use-PartRecords {
        $joined = Join-PartRecords @(@($Root) + @($Worktrees) | Where-Object { $_ } | ForEach-Object { Read-PartRecords (Get-PartRecordsPath $_) })
        if ($Write) { Write-PartRecords (Get-PartRecordsPath $Root) $joined.Records }
        $joined
    }
}

# ---- the plan ----------------------------------------------------------------------------------------------
# What a test of $Tree (the tree of a clean HEAD in $Root) does with each part of its map: part -> { Part; Run; Why;
# State; Record }, Record being the green one it reuses. $null when the tree has no valid map: every part runs and none
# can be recorded. $StateOf is for the self-checks: the state of a list of names.
function Get-PartPlan([string]$Root, [string]$Git, [string]$Tree, $Reads, [switch]$Full, [scriptblock]$StateOf = { param($names) Get-PartState $names $Root }) {
    if ($Tree -cnotmatch '\A[0-9a-f]{40,64}\z') { return $null }
    Push-Location $Root
    try {
        $map = Read-TestParts -Git $Git -Tree $Tree
        if (-not $map) { return $null }
        $now = (Get-Date).ToUniversalTime()
        $diffs = @{}          # record tree -> { Known; Paths; Touched (part -> true) }
        $plan = [ordered]@{}
        foreach ($part in $map.Parts.Keys) {
            $p = [pscustomobject]@{ Part = $part; Run = $true; Why = "no green record under $GreenMaxAgeHours h"; State = "$(& $StateOf $map.Parts[$part].State)"; Record = $null }
            $plan[$part] = $p
            if ($Full) { $p.Why = "-Full"; continue }
            if ($Reads.Problem) { $p.Why = $Reads.Problem; continue }
            if (-not $p.State) { $p.Why = "the state of its tools cannot be read"; continue }
            $first = $true          # the reason to show is the newest green record's
            foreach ($r in @($Reads.Records | Where-Object { $_.Part -ceq $part } | Sort-Object @{ Expression = "Time"; Descending = $true }, Green)) {
                $age = ($now - $r.Time).TotalHours
                if ($age -gt $GreenMaxAgeHours) { break }
                if (-not $diffs.ContainsKey($r.Tree)) {
                    $d = Get-ChangedPaths -Git $Git -From $r.Tree -To $Tree
                    $touched = @{}
                    if ($d.Known) { foreach ($t in @(Get-TouchedParts $map $d.Paths)) { $touched[$t] = $true } }
                    $diffs[$r.Tree] = [pscustomobject]@{ Known = $d.Known; Paths = $d.Paths; Touched = $touched }
                }
                $diff = $diffs[$r.Tree]
                $same = $diff.Known -and -not $diff.Touched[$part]
                if (-not $r.Green) {
                    if ($diff.Known -and -not $same) { continue }          # a verdict on other inputs
                    $p.Why = "it did not end green on tree $($r.Tree.Substring(0, 10)), $(Format-Age $r.Time)"
                    break
                }
                $why = if (-not $diff.Known) { "git cannot compare HEAD with the green tree $($r.Tree.Substring(0, 10))" }
                    elseif (-not $same) {
                        $path = @($diff.Paths | Where-Object { $part -in @(Get-TouchedParts $map $_) })[0]
                        "$path changed since the green tree $($r.Tree.Substring(0, 10))"
                    } elseif ($r.State -cne $p.State) { "its tools ($($map.Parts[$part].State -join ', ')) changed since the green tree $($r.Tree.Substring(0, 10))" }
                    elseif ($age -lt 0) { "the green record is from the future" }
                if (-not $why) { $p.Run = $false; $p.Record = $r; $p.Why = ""; break }
                if ($first) { $p.Why = $why; $first = $false }
            }
        }
        return $plan
    } finally { Pop-Location }
}

function Format-Age([DateTime]$Time) {
    $age = (Get-Date).ToUniversalTime() - $Time
    if ($age.TotalMinutes -lt 90) { return "$([int]$age.TotalMinutes) min ago" }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.0} h ago", $age.TotalHours)
}

# One line per part of a plan: REUSED <part> from tree <short>, <age>, or why it runs.
function Format-PartPlan($Plan) {
    if (-not $Plan) { return "every part runs: HEAD has no valid $TestPartsFile" }
    foreach ($p in $Plan.Values) {
        if ($p.Run) { "RUN $($p.Part): $($p.Why)" } else { Format-Reuse $p.Record }
    }
}
function Format-Reuse($Record) { return "REUSED $($Record.Part) from tree $($Record.Tree.Substring(0, 10)), $(Format-Age $Record.Time)" }

# Whether a gate may skip `dev.ps1 test` for HEAD: the one decision of merge-gate.ps1 and push-main.ps1. A marker of HEAD's
# tree ("same") proves the core steps; it counts only when the plan reuses every part too, so not after a later red on the
# same inputs, on whatever tree, nor with other tools or records nobody can read.
# Returns { Mode ("same" or $null); Why; Marker; Reused (what the marker's own run reused); Plan (what a run would do) }.
function Get-TreeProof([string]$Root, [string]$Git, [string]$Head, [string[]]$Marker, $Reads) {
    $proof = Select-GreenProof -Marker $Marker -Head $Head -Git $Git
    $plan = Get-PartPlan -Root $Root -Git $Git -Tree "$(& $Git -C $Root rev-parse "$Head^{tree}")".Trim() -Reads $Reads
    $mode = $proof.Mode; $why = $proof.Why
    if ($mode) {
        $runs = @(Format-PartPlan $plan | Where-Object { $_ -notlike "REUSED *" })
        if ($runs) { $mode = $null; $why += ", but the records do not hold: $($runs -join '; ')" }
    }
    return [pscustomobject]@{ Mode = $mode; Why = $why; Marker = $proof.Marker; Reused = $proof.Reused; Plan = $plan }
}
