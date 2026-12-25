# Shared-homes lint: a rule that lives in one library crate (services\PATTERNS.md, "Shared homes") is never
# rebuilt by hand in another crate, where a copy drifts and lint-duplicates cannot see a five-line re-copy.
# One rule per row of $Rules; each names its home crate (exempt), the marker that allows one line, and how
# it looks:
#   ids (RUY-1021): the profile id <-> user name rule ("ruya-" + id) lives only in services\ruya-ids
#     (USER_PREFIX). A line hits with the string literal "ruya-" (strip_prefix, concatenation,
#     format!("{}{}", "ruya-", id), ...) or a format string that starts with ruya- and goes straight into a
#     placeholder ("ruya-{...). ruya-app-... is a longer literal and is not flagged. Marker: `// ids-ok: <reason>`.
#   flatpak-run (RUY-1453, ADR-048 A15 amendment c): every `flatpak run` is built by ruya_flatpak::run_command,
#     which names the installation and sets FLATPAK_USER_DIR. A hit is a string literal "run" that is the next
#     string literal after "flatpak" (["flatpak", "run", ...], also across lines, Command::new("flatpak").arg("run")),
#     or a string literal that starts with "flatpak run". Comments are not code here. Marker:
#     `// flatpak-run-ok: <reason>`.
#   fd-maker (RUY-1826, ADR-048 amended): no fd leaves a service but one the fd rule passed (ruya-fd-door:
#     open.rs, fdrule::may_leave; every service that hands out fds uses it), so no service code makes an fd of its own that could reach the bus: a pipe,
#     memfd or socket pair is a FIFO or socket, which dbus-broker may not pass under SELinux (a placeholder pipe
#     in OpenArt's reply cut the service off the bus, image 0.0.121). A hit is io::pipe, pipe2, libc::pipe,
#     rustix's pipe::pipe, memfd_create, socketpair or UnixStream::pair / UnixDatagram::pair in code (a //
#     comment is not code). No home crate and no line marker: the only exceptions are the files of $Rules'
#     Allow table, each with its reason (a child process's pipe that never leaves the service).
# Scanned: non-test Rust code under services\*\src. Allowed: a #[cfg(test)] module (from its `mod name {` line
# to the end of the file), any other #[cfg(test)] item (only that item is skipped, the scan goes on), tests.rs
# and *_tests.rs files, the rule's home crate, a line that carries the rule's marker, and a file in the rule's
# Allow table (crate/src/... relative to services\).
# -SelfTest proves each rule's hits, its marker, test items and modules and its home on a temporary tree.
#
#   .\scripts\lint-shared-homes.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$Services = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Root = Split-Path -Parent $PSScriptRoot
if (-not $Services) { $Services = Join-Path $Root "services" }

# The string literals of one code line, in order, as @{ N = line; Value = text }. $state carries an open string
# (Rust strings may span lines) and an open block comment from line to line: InString, Raw (the closing
# quote's hashes, $null for an escaping string), Buf, InComment. A // comment ends the line's code.
function Get-Literals([string]$line, [int]$n, $state, $out) {
    $i = 0
    $len = $line.Length
    while ($i -lt $len) {
        $c = $line[$i]
        if ($state.InComment) {
            if ($c -eq '*' -and $i + 1 -lt $len -and $line[$i + 1] -eq '/') { $state.InComment = $false; $i += 2; continue }
            $i++; continue
        }
        if ($state.InString) {
            if ($null -eq $state.Raw) {
                if ($c -eq '\') { if ($i + 1 -lt $len) { $state.Buf += $line[$i + 1] }; $i += 2; continue }
                if ($c -eq '"') { $out.Add(@{ N = $state.Start; Value = $state.Buf }); $state.InString = $false; $i++; continue }
            } else {
                $close = '"' + $state.Raw
                if ($line.Substring($i).StartsWith($close)) {
                    $out.Add(@{ N = $state.Start; Value = $state.Buf }); $state.InString = $false; $i += $close.Length; continue
                }
            }
            $state.Buf += $c; $i++; continue
        }
        if ($c -eq '/' -and $i + 1 -lt $len -and $line[$i + 1] -eq '/') { break }
        if ($c -eq '/' -and $i + 1 -lt $len -and $line[$i + 1] -eq '*') { $state.InComment = $true; $i += 2; continue }
        if ($c -eq "'") {
            # A char literal ('"', '\'', '\n'); a lifetime ('a) has no closing quote right after.
            if ($i + 2 -lt $len -and $line[$i + 1] -ne '\' -and $line[$i + 2] -eq "'") { $i += 3; continue }
            if ($i + 3 -lt $len -and $line[$i + 1] -eq '\' -and $line[$i + 3] -eq "'") { $i += 4; continue }
            $i++; continue
        }
        $prevIdent = ($i -gt 0) -and ($line[$i - 1] -match '[A-Za-z0-9_]')
        if (($c -eq 'r' -or $c -eq 'b') -and -not $prevIdent) {
            $m = [regex]::Match($line.Substring($i), '^b?r(#*)"')
            if ($m.Success) {
                $state.InString = $true; $state.Raw = $m.Groups[1].Value; $state.Buf = ""; $state.Start = $n
                $i += $m.Length; continue
            }
        }
        if ($c -eq '"') { $state.InString = $true; $state.Raw = $null; $state.Buf = ""; $state.Start = $n; $i++; continue }
        $i++
    }
    if ($state.InString) { $state.Buf += "`n" }
}

# The rules. Lines: the scanned lines of one file (@{ N; Text }); returns the line numbers that hit.
$Rules = @(
    @{
        Name = "ids"; Home = "ruya-ids"; Marker = "ids-ok"
        Fix = "profile user names are built and parsed only by services/ruya-ids (user_of, profile_of_user); use it, or mark a name that is not a profile user with '// ids-ok: <reason>'"
        Find = {
            param($lines)
            foreach ($l in $lines) { if ($l.Text -match '"ruya-"' -or $l.Text -match '"ruya-\{') { $l.N } }
        }
    },
    @{
        Name = "flatpak-run"; Home = "ruya-flatpak"; Marker = "flatpak-run-ok"
        Fix = "every flatpak run is built by ruya_flatpak::run_command (the installation, FLATPAK_USER_DIR, no NOTIFY_SOCKET; ADR-048 A15); use it, or mark a line that is no app run with '// flatpak-run-ok: <reason>'"
        Find = {
            param($lines)
            # Only a file that names flatpak can hit: the others skip the (slow) literal scan.
            if (-not ($lines | Where-Object { $_.Text.Contains("flatpak") } | Select-Object -First 1)) { return }
            $state = @{ InString = $false; Raw = $null; Buf = ""; Start = 0; InComment = $false }
            $lits = New-Object System.Collections.Generic.List[object]
            $last = -1
            foreach ($l in $lines) {
                # A skipped test item between two scanned lines closes what was open.
                if ($l.N -ne $last + 1) { $state.InString = $false; $state.InComment = $false }
                $last = $l.N
                Get-Literals $l.Text $l.N $state $lits
            }
            for ($k = 0; $k -lt $lits.Count; $k++) {
                $v = $lits[$k].Value
                if ($v -eq "run" -and $k -gt 0 -and $lits[$k - 1].Value -eq "flatpak") { $lits[$k].N }
                elseif ($v -match '^flatpak\s+run(\s|$)') { $lits[$k].N }
            }
        }
    },
    @{
        Name = "fd-maker"; Home = $null; Marker = $null
        Allow = @{
            "ruya-play-launch/src/supervise.rs" = "a Windows game's stderr (RUY-2272): the game's processes write it, the launcher reads it; it never reaches the bus"
            "ruya-session/src/x11.rs" = "app-run's instance-id pipe (a child process writes it, app-run reads it) and its barrier pipe (ADR-060: its write end goes only to the user manager's notify socket, whose close answers BARRIER=1); neither reaches the bus"
            "ruya-update/src/bootc.rs" = "bootc's progress pipe (fd 3 of the child): the service reads it; it never reaches the bus"
        }
        Fix = 'no fd leaves a service but one ruya-fd-door''s opener passed (fdrule::may_leave): a pipe, memfd or socket pair is a FIFO or socket the bus broker refuses under SELinux (ADR-048, RUY-1826). Answer no fd (an empty ah or a(sh)) instead; a child process''s own pipe goes into the fd-maker rule''s Allow table with its reason'
        Find = {
            param($lines)
            foreach ($l in $lines) {
                $code = ($l.Text -split '//', 2)[0]
                if ($code -match '\bio::pipe\b|\bpipe2\b|\blibc::pipe\b|\bpipe::pipe\b|\bmemfd_create\b|\bsocketpair\b|\b(UnixStream|UnixDatagram)::pair\b') { $l.N }
            }
        }
    }
)

# The non-test lines of a Rust file as @{ N = line number; Text }: a #[cfg(test)] `mod name {` ends the scan
# (the test module is the last item by convention), any other #[cfg(test)] item is skipped up to its closing
# brace or `;`.
function Get-ScannedLines([string]$path) {
    $lines = [IO.File]::ReadAllLines($path)
    $kept = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        if ($line -match '^\s*#\[cfg\(test\)\]') {
            $j = $i + 1
            while ($j -lt $lines.Count -and $lines[$j] -match '^\s*(#\[.*\])?\s*$') { $j++ }
            if ($j -ge $lines.Count) { break }
            if ($lines[$j] -match '^\s*(pub(\([^)]*\))?\s+)?mod\s+\w+\s*\{') { break }
            $depth = 0
            while ($j -lt $lines.Count) {
                $depth += ([regex]::Matches($lines[$j], '\{')).Count - ([regex]::Matches($lines[$j], '\}')).Count
                if ($depth -le 0 -and ($lines[$j] -match '[;}]\s*$' -or $lines[$j] -match '\{.*\}')) { break }
                $j++
            }
            $i = $j + 1
            continue
        }
        $kept.Add(@{ N = $i + 1; Text = $line })
        $i++
    }
    return , $kept
}

# Returns "services/<file>:<line>: <text> [<rule>]" findings for every rule over <services>\<crate>\src.
function Find-SharedHomeCopies([string]$services) {
    $hits = New-Object System.Collections.Generic.List[string]
    $read = 0
    foreach ($crate in Get-ChildItem $services -Directory) {
        $src = Join-Path $crate.FullName "src"
        if (-not (Test-Path $src)) { continue }
        foreach ($f in Get-ChildItem $src -Recurse -Filter "*.rs") {
            if ($f.Name -eq "tests.rs" -or $f.Name -like "*_tests.rs") { continue }
            $read++
            $scanned = Get-ScannedLines $f.FullName
            $text = @{}
            foreach ($l in $scanned) { $text[$l.N] = $l.Text }
            $rel = $f.FullName.Substring($services.Length).TrimStart('\', '/') -replace '\\', '/'
            foreach ($rule in $Rules) {
                if ($rule.Home -and $crate.Name -eq $rule.Home) { continue }
                if ($rule.Allow -and $rule.Allow.ContainsKey($rel)) { continue }
                $marker = $null
                if ($rule.Marker) { $marker = '//\s*' + [regex]::Escape($rule.Marker) + ':\s*\S' }
                foreach ($n in @(& $rule.Find $scanned | Sort-Object -Unique)) {
                    if ($marker -and $text[$n] -match $marker) { continue }
                    $hits.Add(("services/{0}:{1}: {2} [{3}]" -f $rel, $n, $text[$n].Trim(), $rule.Name))
                }
            }
        }
    }
    Assert-Read $read "Rust files in $services\<crate>\src"
    return $hits
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-homes-" + [guid]::NewGuid().ToString("N"))
    $src = Join-Path $tmp "ruya-x\src"
    $idsSrc = Join-Path $tmp "ruya-ids\src"
    $flatpakSrc = Join-Path $tmp "ruya-flatpak\src"
    New-Item -ItemType Directory -Force $src, $idsSrc, $flatpakSrc | Out-Null
    $failed = $false
    try {
        $ids = @(
            '#[cfg(test)]',                                                                    # 1
            'use x;',                                                                          # 2
            'fn a(id: &str) -> String { format!("ruya-{id}") }',                               # 3 hit
            'fn b(u: &str) -> Option<&str> { u.strip_prefix("ruya-") }',                       # 4 hit
            'fn c(id: &str) -> String { format!("ruya-{id}") } // ids-ok: a unit name, not a profile user',
            'fn d(u: &str) -> Option<&str> { u.strip_prefix("ruya-app-") }',
            'fn e(id: &str) -> String { "ruya-".to_string() + id }',                           # 7 hit
            'fn f(id: &str) -> String { format!("{}{}", "ruya-", id) }',                       # 8 hit
            '#[cfg(test)]',
            'fn t1() {',
            '    let _ = format!("ruya-{}", 1);',
            '}',
            'fn g(id: &str) -> String { format!("ruya-{id}") }',                               # 13 hit
            '#[cfg(test)]',
            '#[allow(dead_code)]',
            'fn t2() { let _ = "ruya-"; }',
            'fn h(id: &str) -> String { format!("ruya-{id}") }',                               # 17 hit
            '#[cfg(test)]',
            'mod t { fn i(id: &str) -> String { format!("ruya-{id}") } }',
            'fn after_module() -> String { format!("ruya-{}", 1) }'
        )
        $run = @(
            'fn a() -> Vec<&''static str> { vec!["flatpak", "run", "x"] }',                    # 1 hit
            'fn b() { let _ = ["flatpak",',                                                    # 2
            '    "run"]; }',                                                                   # 3 hit
            'fn c() { Command::new("flatpak").arg("run"); }',                                  # 4 hit
            'fn d() -> String { format!("flatpak run {}", 1) }',                               # 5 hit
            'fn e() { let _ = ["flatpak", "list", "run"]; }',                                  # 6 (run follows list)
            '// "flatpak", "run" in a comment',                                                # 7
            'fn f() { let _ = ["flatpak", "run"]; } // flatpak-run-ok: a fixture',             # 8 marked
            'fn g() { let _ = ("x\"flatpak", "run"); }',                                       # 9 (escaped quote)
            'fn h() { let _ = [r#"flatpak"#, "run"]; }',                                       # 10 hit (raw string)
            'fn i() { let _ = ''"''; let _ = ["flatpak", /* x */ "run"]; }',                   # 11 hit (char literal, block comment)
            'fn j<''a>(x: &''a str) { let _ = ["flatpak", x, "running"]; }',                   # 12 (lifetime; not "run")
            '#[cfg(test)]',
            'fn t() { let _ = ["flatpak", "run"]; }',
            'fn k() { let _ = ["flatpak", "build-finish"]; }',                                 # 15
            '#[cfg(test)]',
            'mod tests { fn t() { let _ = ["flatpak", "run"]; } }'
        )
        $fd = @(
            '    let (reader, _writer) = std::io::pipe().map_err(|e| {',                          # 1 hit (OpenArt's old placeholder)
            'fn b() { unsafe { libc::pipe2(fds.as_mut_ptr(), 0) }; }',                         # 2 hit
            'fn c() { let _ = rustix::fs::memfd_create("x", flags); }',                         # 3 hit
            'fn d() { let _ = rustix::net::socketpair(a, b, c, None); }',                       # 4 hit
            'fn e() { let _ = UnixStream::pair(); }',                                          # 5 hit
            '/// a pipe2(O_CLOEXEC) in a doc comment',                                         # 6
            'fn f() { let _ = Command::new("x").stdout(Stdio::piped()); }',                    # 7 (a child's stdio)
            'fn g() { let _ = pipeline(); let _ = repair(); }',                                # 8
            '#[cfg(test)]',
            'fn t() { let _ = std::io::pipe(); }',
            'fn h() { let _ = UnixDatagram::pair(); }',                                        # 11 hit
            'fn i() { let _ = libc::pipe(p); } // fd-maker-ok: no marker allows it',           # 12 hit
            '#[cfg(test)]',
            'mod tests { fn t() { let _ = rustix::pipe::pipe(); } }'
        )
        # A second service that hands out fds is held like the first.
        $savesSrc = Join-Path $tmp "ruya-saves\src"
        New-Item -ItemType Directory -Force $savesSrc | Out-Null
        [IO.File]::WriteAllLines((Join-Path $savesSrc "dbus.rs"), @('fn p() { let _ = rustix::fs::memfd_create("picture", flags); }'))
        $sessionSrc = Join-Path $tmp "ruya-session\src"
        New-Item -ItemType Directory -Force $sessionSrc | Out-Null
        [IO.File]::WriteAllLines((Join-Path $src "lib.rs"), $ids)
        [IO.File]::WriteAllLines((Join-Path $src "run.rs"), $run)
        [IO.File]::WriteAllLines((Join-Path $src "fd.rs"), $fd)
        # The Allow table: its file is exempt, the same crate's other files are not.
        [IO.File]::WriteAllLines((Join-Path $sessionSrc "x11.rs"), @('fn p() { unsafe { libc::pipe2(fds.as_mut_ptr(), 0) }; }'))
        [IO.File]::WriteAllLines((Join-Path $sessionSrc "other.rs"), @('fn p() { unsafe { libc::pipe2(fds.as_mut_ptr(), 0) }; }'))
        [IO.File]::WriteAllLines((Join-Path $src "tests.rs"), @('fn f(id: &str) -> String { format!("ruya-{id}") }', 'fn r() { let _ = ["flatpak", "run"]; }'))
        [IO.File]::WriteAllLines((Join-Path $idsSrc "lib.rs"), @('fn g(u: &str) -> Option<&str> { u.strip_prefix("ruya-") }'))
        [IO.File]::WriteAllLines((Join-Path $flatpakSrc "lib.rs"), @('fn run() -> Vec<&''static str> { vec!["flatpak", "run"] }'))
        $hits = @(Find-SharedHomeCopies $tmp)
        $cases = @(
            @{ What = "ids: hits, marker, ruya-app-, cfg(test) use/fn/mod, tests.rs, ruya-ids"; File = "lib.rs"; Rule = "ids"; Want = @(3, 4, 7, 8, 13, 17) },
            @{ What = "flatpak-run: arrays across lines, Command, format, marker, comments, escapes, raw strings, char literals, cfg(test), tests.rs, ruya-flatpak"; File = "run.rs"; Rule = "flatpak-run"; Want = @(1, 3, 4, 5, 10, 11) },
            @{ What = "fd-maker: pipe (the old OpenArt placeholder), pipe2, memfd, socket pairs, comments, a child's stdio, no marker, cfg(test)"; File = "ruya-x/src/fd.rs"; Rule = "fd-maker"; Want = @(1, 2, 3, 4, 5, 11, 12) },
            @{ What = "fd-maker: the Allow table exempts its file (x11.rs) only, not its crate"; File = "ruya-session/src/other.rs"; Rule = "fd-maker"; Want = @(1) },
            @{ What = "fd-maker: a second service that hands out fds (ruya-saves)"; File = "ruya-saves/src/dbus.rs"; Rule = "fd-maker"; Want = @(1) }
        )
        foreach ($case in $cases) {
            $pattern = [regex]::Escape($case.File) + ':(\d+):.*\[' + [regex]::Escape($case.Rule) + '\]$'
            $got = @($hits | ForEach-Object { if ($_ -match $pattern) { [int]$Matches[1] } })
            $ok = (($got -join ",") -eq ($case.Want -join ","))
            Write-Host ("    self-test {0}: {1} (lines {2}, want {3})" -f $case.What, $(if ($ok) { "ok" } else { "WRONG" }), ($got -join ","), ($case.Want -join ","))
            if (-not $ok) { $failed = $true }
        }
        $stray = @($hits | Where-Object { $_ -notmatch '(ruya-x/src/lib\.rs:\d+:.*\[ids\]|ruya-x/src/run\.rs:\d+:.*\[flatpak-run\]|ruya-x/src/fd\.rs:\d+:.*\[fd-maker\]|ruya-session/src/other\.rs:1:.*\[fd-maker\]|ruya-saves/src/dbus\.rs:1:.*\[fd-maker\])$' })
        if ($stray.Count -gt 0) { Write-Host "    self-test: findings outside the fixtures' rules: WRONG"; $failed = $true }
        if ($failed) { $hits | ForEach-Object { Write-Host "      $_" }; exit 1 }
        exit 0
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

$hits = @(Find-SharedHomeCopies $Services)
if ($hits.Count -gt 0) {
    foreach ($h in $hits) { Write-Host "    $h" -ForegroundColor Yellow }
    foreach ($rule in $Rules) {
        if (@($hits | Where-Object { $_.EndsWith("[" + $rule.Name + "]") }).Count -gt 0) {
            Write-Host ("    [{0}] {1}" -f $rule.Name, $rule.Fix) -ForegroundColor Yellow
        }
    }
    exit 1
}
Write-Host ("    shared-homes lint: ok ({0})" -f (($Rules | ForEach-Object { $_.Name }) -join ", "))
exit 0
