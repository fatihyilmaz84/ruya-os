# The rules of scripts\vm-queue.ps1 that a host test can reach (RUY-860). Dot-source it:
#   . (Join-Path $PSScriptRoot "vm-queue-lib.ps1")
#
# Modes. Every scripts\vm-*.sh carries one machine-readable line, `# modes: check helper verify`
# (`# modes: none` when it takes no mode). The queue reads that line, nothing else. The lint
# (lint-vm-checks.ps1) compares it with what the script dispatches, so the line cannot drift.
#
# Needs. A script whose modes need a signed-in profile says so next to it, `# needs: profile check sample`
# (or `# needs: profile all`); vm-queue.ps1 runs vm-goto.ps1 home once when a queued check needs one.
# The lint checks every named mode is in `# modes:`. It does not guess a need from the script text.
#
# Signs-out. A script whose modes leave the console locked (a Lock, a deleted active profile) says so, `# signs-out:
# guests follow`. vm-queue.ps1 signs a profile in once, before its first check, so a `# needs: profile` check queued
# after such a mode would find nobody signed in: Get-QueueOrderWarnings names the pair (RUY-1318). The lint checks every
# named mode is in `# modes:`.
#
# Resets home. A script whose modes can leave a Hub open over Home says so, `# resets-home: check pad sound` (RUY-1835);
# vm-queue.ps1 runs vm-goto.ps1 home after exactly those modes. Same grammar and lint as `# signs-out:`.
#
# Needs no-profile. A script whose modes need an EMPTY profile store (they create and delete their own profiles) says so,
# `# needs: no-profile check` (RUY-1667). vm-queue.ps1 runs those checks first and signs the profile in afterwards:
# Get-QueueOrder puts them before every other check. A mode cannot need both a profile and none (the lint checks).
#
# The .play files. vm-play-check.sh and vm-library-check.sh play and romlink need the sample package and
# ruya-pack on the guest (scripts/play-vm-files.sh builds both into output\play-vm).

# ConvertTo-WslPath (a drive path as WSL sees it) lives in lib-bash.ps1, beside Invoke-LinuxBash (RUY-1968).
. (Join-Path $PSScriptRoot "lib-bash.ps1")

# The one command that builds the .play files (root: its podman and dnf steps need it), for the checkout $Repo: a queue
# run from a worktree reads output\play-vm of that worktree, so the command must build there (RUY-1667).
# docs/dev-setup.md quotes the command of the main checkout, and lint-vm-checks.ps1 checks that it does.
function Get-PlayCommand([string]$Repo) {
    return "wsl -d FedoraLinux-44 -u root bash $(ConvertTo-WslPath $Repo)/scripts/play-vm-files.sh"
}

# The C samples' binaries (RUY-1531): the image has no compiler, so scripts/sample-vm-files.sh builds samples/rom-reader
# (vm-platform-check.sh rom-reader), samples/chip8 (RUY-1534) and the SDK's libruya.so with samples/two-players (RUY-2299) into output\sample-vm of the checkout $Repo (RUY-1667:
# the queue copies from the checkout it runs in). The queue copies each that exists to /root/; the check itself says
# SKIPPED (exit 2) without its binary, so the queue never skips on their account.
# docs/dev-setup.md quotes the command of the main checkout, and lint-vm-checks.ps1 checks that it does.
function Get-SampleCommand([string]$Repo) {
    return "wsl -d FedoraLinux-44 -u root bash $(ConvertTo-WslPath $Repo)/scripts/sample-vm-files.sh"
}

# The modes a script lists in its `# modes:` line; $null when it has no such line.
function Get-VmModes([string]$Path) {
    foreach ($l in [IO.File]::ReadAllLines($Path)) {
        if ($l -match '^#\s*modes:\s*(.*?)\s*$') {
            $m = @($Matches[1] -split '\s+' | Where-Object { $_ })
            if ($m.Count -eq 1 -and $m[0] -eq "none") { return ,@() }
            return ,$m
        }
    }
    return $null
}

# The preconditions a script declares in its header, one `# needs: <keyword> <mode>... | all` line each
# (RUY-1163). Two keywords: `profile`: the queue signs a profile in (vm-goto.ps1 home) before it runs
# a check that lists its mode, or `all`; `no-profile` (RUY-1667): the mode needs an empty profile store, so the queue runs
# it before it signs the profile in (Get-QueueOrder); `stick` (RUY-1762): the mode needs a formatted exFAT USB stick that
# Devices1 lists mounted, so the queue hot-plugs one before the first such check (Start-QueueStick). A line that cannot be read is not guessed at: its entry carries
# `error`, and the lint fails on it. Returns an array of
# @{ keyword; modes = <listed modes>; all = <bool>; error = <text or $null> } (wrap the call in @()).
$script:VmNeedKeywords = @("profile", "no-profile", "stick")
function Get-VmNeeds([string]$Path) {
    $found = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($l in [IO.File]::ReadAllLines($Path)) {
        if ($l -notmatch '^#\s*needs:\s*(.*?)\s*$') { continue }
        $t = @($Matches[1] -split '\s+' | Where-Object { $_ })
        $n = @{ keyword = ""; modes = @(); all = $false; error = $null }
        if ($t.Count -eq 0) { $n.error = "no keyword (want '# needs: profile <mode> ...' or '# needs: profile all', or the same with no-profile)" }
        else {
            $n.keyword = $t[0]
            $rest = @($t | Select-Object -Skip 1)
            if ($n.keyword -notin $script:VmNeedKeywords) { $n.error = "unknown need '$($n.keyword)' (known: $($script:VmNeedKeywords -join ' '))" }
            elseif ($seen.ContainsKey($n.keyword)) { $n.error = "'$($n.keyword)' is declared twice" }
            elseif ($rest.Count -eq 0) { $n.error = "'$($n.keyword)' lists no mode (name the modes, or 'all')" }
            elseif ('all' -in $rest -and $rest.Count -gt 1) { $n.error = "'all' cannot be combined with modes" }
            elseif ($rest.Count -eq 1 -and $rest[0] -eq 'all') { $n.all = $true }
            else { $n.modes = $rest }
            $seen[$n.keyword] = $true
        }
        $found.Add($n)
    }
    return $found.ToArray()
}

# What is wrong with a script's `# needs:` lines (the lint's side): a line that cannot be read, a mode it
# names that the script's `# modes:` line does not list. Returns the messages (none: fine).
function Get-VmNeedsProblems([string]$Path) {
    $listed = Get-VmModes $Path
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($n in @(Get-VmNeeds $Path)) {
        if ($n.error) { $out.Add("'# needs:' line: $($n.error)"); continue }
        $unlisted = @($n.modes | Where-Object { $null -eq $listed -or $_ -notin $listed })
        if ($unlisted) { $out.Add("'# needs: $($n.keyword)' names a mode that '# modes:' does not list: $($unlisted -join ' ')") }
    }
    # a mode cannot need a signed-in profile and an empty store at once (RUY-1667)
    $with = @(Get-VmNeeds $Path | Where-Object { $_.keyword -eq "profile" -and -not $_.error }) | Select-Object -First 1
    $without = @(Get-VmNeeds $Path | Where-Object { $_.keyword -eq "no-profile" -and -not $_.error }) | Select-Object -First 1
    if ($with -and $without) {
        $both = @($listed | Where-Object { ($with.all -or $_ -in $with.modes) -and ($without.all -or $_ -in $without.modes) })
        if ($both) { $out.Add("'# needs: profile' and '# needs: no-profile' both name: $($both -join ' ')") }
    }
    return $out.ToArray()
}

# Does this check have the need $Keyword (`profile` or `no-profile`)? $Check is "<script> [mode ...]". A bare call runs the
# script's default mode. The one place the queue decides it: the script's own `# needs:` line.
function Get-CheckNeeds([string]$Check, [string]$ScriptsDir, [string]$Keyword) {
    $parts = @($Check -split "\s+" | Where-Object { $_ })
    $path = Join-Path $ScriptsDir $parts[0]
    if (-not $parts[0].EndsWith(".sh") -or -not (Test-Path $path)) { return $false }
    $need = @(Get-VmNeeds $path | Where-Object { $_.keyword -eq $Keyword -and -not $_.error }) | Select-Object -First 1
    if (-not $need) { return $false }
    if ($need.all) { return $true }
    $mode = if ($parts.Count -ge 2) { $parts[1] } else { (Get-VmDispatchedModes $path).default }
    return [bool]$mode -and ($mode -in $need.modes)
}

# Does this check need a formatted USB stick (`# needs: stick check import`, RUY-1762)?
function Get-CheckNeedsStick([string]$Check, [string]$ScriptsDir) { return Get-CheckNeeds $Check $ScriptsDir "stick" }

# Does this check need a signed-in profile? ($Check is "<script> [mode ...]".)
function Get-CheckNeedsProfile([string]$Check, [string]$ScriptsDir) { return Get-CheckNeeds $Check $ScriptsDir "profile" }

# Does this check need an empty profile store (`# needs: no-profile`, RUY-1667)?
function Get-CheckNeedsNoProfile([string]$Check, [string]$ScriptsDir) { return Get-CheckNeeds $Check $ScriptsDir "no-profile" }

# The order the queue runs the checks in (RUY-1667): the checks that need an empty profile store first, the rest after
# them, each group in the order given. vm-queue.ps1 signs the profile in between the two.
function Get-QueueOrder([string[]]$Checks, [string]$ScriptsDir) {
    $empty = @($Checks | Where-Object { Get-CheckNeedsNoProfile $_ $ScriptsDir })
    $rest = @($Checks | Where-Object { -not (Get-CheckNeedsNoProfile $_ $ScriptsDir) })
    return @($empty + $rest)
}

# The modes a script lists in its `# <keyword>:` lines, for the headers that only name modes: `signs-out` (RUY-1318) and
# `resets-home` (RUY-1835). The one parser of those headers; an empty array when the script has none.
function Get-VmHeaderModes([string]$Path, [string]$Keyword) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($l in [IO.File]::ReadAllLines($Path)) {
        if ($l -match ('^#\s*' + [regex]::Escape($Keyword) + ':\s*(.*?)\s*$')) { foreach ($m in @($Matches[1] -split '\s+' | Where-Object { $_ })) { $out.Add($m) } }
    }
    return $out.ToArray()
}

# What is wrong with a script's `# <keyword>:` lines (the lint's side): a mode that `# modes:` does not list.
function Get-VmHeaderModesProblems([string]$Path, [string]$Keyword) {
    $listed = Get-VmModes $Path
    return @(Get-VmHeaderModes $Path $Keyword | Where-Object { $null -eq $listed -or $_ -notin $listed } |
        ForEach-Object { "'# ${Keyword}:' names a mode that '# modes:' does not list: $_" })
}

# Does this check's mode appear in its script's `# <keyword>:` lines? $Check is "<script> [mode ...]"; a bare call runs the
# default mode.
function Test-CheckHeaderMode([string]$Check, [string]$ScriptsDir, [string]$Keyword) {
    $parts = @($Check -split "\s+" | Where-Object { $_ })
    $path = Join-Path $ScriptsDir $parts[0]
    if (-not $parts[0].EndsWith(".sh") -or -not (Test-Path $path)) { return $false }
    $named = @(Get-VmHeaderModes $path $Keyword)
    if (-not $named) { return $false }
    $mode = if ($parts.Count -ge 2) { $parts[1] } else { (Get-VmDispatchedModes $path).default }
    return [bool]$mode -and ($mode -in $named)
}

# The modes a script lists in its `# signs-out:` lines (RUY-1318).
function Get-VmSignsOut([string]$Path) { return @(Get-VmHeaderModes $Path "signs-out") }
function Get-VmSignsOutProblems([string]$Path) { return @(Get-VmHeaderModesProblems $Path "signs-out") }

# Does this check leave nobody signed in?
function Get-CheckSignsOut([string]$Check, [string]$ScriptsDir) { return Test-CheckHeaderMode $Check $ScriptsDir "signs-out" }

# `# resets-home: <modes>` (RUY-1835). vm-goto.ps1 is host-side, so a guest check cannot put the console back at Home: a mode
# that can leave a Hub open over Home (the kit's pad modes end the seated pad while the app is in front, Shell.qml player1Held)
# says so, and vm-queue.ps1 runs `vm-goto.ps1 home` after exactly those modes, so the next check does not meet the Hub.
function Get-VmResetsHome([string]$Path) { return @(Get-VmHeaderModes $Path "resets-home") }
function Get-VmResetsHomeProblems([string]$Path) { return @(Get-VmHeaderModesProblems $Path "resets-home") }

# Does the queue run vm-goto.ps1 home after this check?
function Get-CheckResetsHome([string]$Check, [string]$ScriptsDir) { return Test-CheckHeaderMode $Check $ScriptsDir "resets-home" }

# The warnings for a queue order that cannot work (RUY-1318): a check that needs a signed-in profile queued after one
# that signs out, because vm-queue.ps1 signs in once, before its first check. One message per such check.
function Get-QueueOrderWarnings([string[]]$Checks, [string]$ScriptsDir) {
    $warn = New-Object System.Collections.Generic.List[string]
    for ($i = 1; $i -lt $Checks.Count; $i++) {
        if (-not (Get-CheckNeedsProfile $Checks[$i] $ScriptsDir)) { continue }
        $before = @($Checks[0..($i - 1)] | Where-Object { Get-CheckSignsOut $_ $ScriptsDir })
        if ($before) {
            $warn.Add("'$($Checks[$i])' needs a signed-in profile but '$($before[-1])' runs before it and signs out; the queue signs in once, before its first check: queue the signing-out check after it")
        }
    }
    return $warn.ToArray()
}

# What is wrong with a queue that leaves the app of `vm-session-check.sh display` running (RUY-2308), or $null. The mode
# keeps its window open for a screenshot and `display-clean` ends it: any check in between meets an app that has the
# focus and the pads, and fails for it. $Checks in the order they run (Get-QueueOrder).
function Get-QueueDisplayProblem([string[]]$Checks) {
    $names = @($Checks | ForEach-Object { (@($_ -split "\s+" | Where-Object { $_ }) -join " ") })
    for ($i = 0; $i -lt $names.Count; $i++) {
        if ($names[$i] -ne "vm-session-check.sh display") { continue }
        if ($i + 1 -lt $names.Count -and $names[$i + 1] -eq "vm-session-check.sh display-clean") { continue }
        $next = if ($i + 1 -lt $names.Count) { "'$($names[$i + 1])' would run with its app in front" } else { "its app would stay" }
        return "'vm-session-check.sh display' without 'vm-session-check.sh display-clean' right after it: $next. Add it there, or give -KeepDisplay when the checks after it need that app installed"
    }
    return $null
}

# What a script dispatches (the lint's side of the `# modes:` line; the queue never guesses):
# @{ modes = <sorted modes>; default = <the mode a bare call runs, or $null>; unreadable = <lines it could not read> }.
#
# One way to dispatch, enforced (RUY-890). A script whose `# modes:` is not `none` reads its mode
# with exactly one of
#   case "${1:-default}" in            (or ${1-default}; `[ "${1:-default}" = mode ]` is read too)
#   mode="${1:-default}"               at the top level, then `case "$mode" in` / `[ "$mode" = mode ]`
# and the lint reads the labels of that case (at the block's first indentation) and the tested modes.
# Outside function bodies (`name() {` ... `}` at the same indentation) ANY other reference to `$1`,
# `${1...}`, `$@`, `$*`, or to the selector variable in a test or branch, at any indent, is
# `unreadable`, and so is `set -- args`: the lint fails on it, never guessing a single mode. Inside a
# function `$1`, `$@` and `$*` are its own arguments; only the selector variable in a test or branch
# is still refused. The selector variable may be used inside a plain command line (`echo "mode $mode"`, `run "$mode"`).
# A `# modes: none` script has no canonical form: it may not use `$1`/`$@`/`$*` outside functions.
# Here-documents and multi-line single-quoted strings are text for another program: skipped.
function Get-VmDispatchedModes([string]$Path) {
    $lines = [IO.File]::ReadAllLines($Path)
    $found = New-Object System.Collections.Generic.HashSet[string]
    $unreadable = New-Object System.Collections.Generic.List[string]
    $listed = Get-VmModes $Path
    $none = ($null -ne $listed -and $listed.Count -eq 0)
    $first = '\$\{1:?-[^}]*\}'
    $assign = '^(\w+)="' + $first + '"\s*(#.*)?$'
    $names = New-Object System.Collections.Generic.List[string]
    if (-not $none) {
        foreach ($l in $lines) { if ($l -match $assign) { $names.Add([regex]::Escape($Matches[1])) } }
    }
    $selectors = @($(if ($none) { '(?!)' } else { $first })) + @($names | ForEach-Object { '\$' + $_ })
    $sel = '"(' + ($selectors -join '|') + ')"'
    $nameRef = '\$\{?(?:' + ((@('(?!)') + @($names)) -join '|') + ')\b'
    $argRef = '\$\{?[1@*]|\$[@*]'
    $label = '^"?([\w-]+)"?(\|"?[\w-]+"?)*\)'
    $add = {
        param($text)
        foreach ($p in (($text -replace '\).*$', '') -split '\|')) {
            $p = $p.Trim('"')
            if ($p -and $p -ne '*') { [void]$found.Add($p) }
        }
    }
    # the script's own functions that branch on their first argument (`case "$1"`, `[ "$1" ...`):
    # calling one with the selector is a dispatch, not a plain command
    $ownFuncs = @{}
    $fname = $null
    $branchOn1 = '\bcase\s+"?\$\{?1\b|\[\[?\s+"?\$\{?1\b'
    foreach ($fl in $lines) {
        if ($fl -match '^\s*(?:function\s+)?([\w-]+)\(\)\s*\{(.*)$') {
            $fname = $Matches[1]
            if ($Matches[2] -match $branchOn1) { $ownFuncs[$fname] = $true }
            if ($Matches[2] -match '\}\s*$') { $fname = $null }
            continue
        }
        if ($fname) {
            if ($fl -match $branchOn1) { $ownFuncs[$fname] = $true }
            if ($fl -match '^\}') { $fname = $null }
        }
    }
    $default = $null       # the mode a bare call runs ($null: none, or `# modes: none`)
    $heredoc = $null
    $inSingle = $false     # inside a single-quoted string that spans lines (a python snippet)
    $funcIndent = -1       # the indentation of the function whose body we are in; -1: top level
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        # a here-document is text for another program (a shim, a python script), not this script's dispatch
        if ($heredoc) { if ($l.Trim() -eq $heredoc) { $heredoc = $null }; continue }
        if ($l -match '(?<!<)<<-?\s*[''"]?([A-Za-z_]\w*)[''"]?') { $heredoc = $Matches[1] }
        if (-not $inSingle -and $l -match '^\s*#') { continue }
        # $left: the line without its single-quoted parts and its trailing comment. A quote left open
        # starts a string that spans lines; the line that closes it is the tail of that command.
        $tail = $inSingle
        $left = $l
        if ($inSingle) {
            $q = $left.IndexOf("'")
            if ($q -lt 0) { continue }
            $left = $left.Substring($q + 1)
            $inSingle = $false
        }
        $left = $left -replace "'[^']*'", ''
        $left = $left -replace '(^|\s)#.*$', ''
        $q = $left.IndexOf("'")
        # (an apostrophe inside a word, "don't", opens nothing; a string opens after a space, `=` or `(`)
        if ($q -ge 0 -and ($q -eq 0 -or $left[$q - 1] -match '[\s=(]')) { $inSingle = $true; $left = $left.Substring(0, $q) }
        # function bodies: from `name() {` to the `}` at the same indentation
        $inFunc = $funcIndent -ne -1
        if ($inFunc) {
            if (-not $tail) {
                if ($funcIndent -eq -2) { if ($l -match '\}\s*$') { $funcIndent = -1 } }
                elseif ($l -match '^(\s*)\}' -and $Matches[1].Length -eq $funcIndent) { $funcIndent = -1; continue }
            }
        } elseif (-not $tail -and $left -match '^(\s*)(function\s+)?[\w-]+\(\)\s*\{(.*)$') {
            $inFunc = $true
            # `name() {` closes at a `}` at its own indentation; `name() { cmd ...` at the first line ending in `}`
            if ($Matches[3] -notmatch '\}\s*$') { $funcIndent = $(if ($Matches[3].Trim()) { -2 } else { $Matches[1].Length }) }
        }
        $top = -not $inFunc
        $canon = $top -and -not $tail     # a string's tail is the end of a command, not a dispatch line
        # the mode a bare call runs: the first top-level `${1:-mode}` (never one in a function body or here-document)
        if ($canon -and -not $none) {
            foreach ($t in [regex]::Matches($l, '\$\{1:?-([A-Za-z][\w-]*)\}')) {
                [void]$found.Add($t.Groups[1].Value)
                if ($null -eq $default) { $default = $t.Groups[1].Value }
            }
        }
        if ($canon -and $l -match "^(\s*)case $sel in\s*(.*)$") {
            $left = $left -replace "^\s*case $sel in", ''
            $indent = $Matches[1].Length
            $rest = $Matches[3]
            if ($rest -match $label) { & $add $Matches[0]; continue }   # `case .. in a|b) ;; *) ..` on one line
            $labelIndent = -1
            for ($j = $i + 1; $j -lt $lines.Count; $j++) {
                $c = $lines[$j]
                if ($c -match '^\s*#' -or $c -match '^\s*$') { continue }
                $ci = $c.Length - $c.TrimStart().Length
                if ($c -match '^\s*esac\b' -and $ci -eq $indent) { break }
                if ($labelIndent -lt 0) { $labelIndent = $ci }
                if ($ci -eq $labelIndent -and $c.TrimStart() -match $label) { & $add $Matches[0] }
            }
        }
        if ($canon) {
            # the tests of the canonical forms
            $test = "\[ $sel ==? `"?(-{0,2}[A-Za-z][\w-]*)`"? \]"
            foreach ($t in [regex]::Matches($l, $test)) { [void]$found.Add($t.Groups[2].Value) }
            $left = [regex]::Replace($left, $test, '')
            if (-not $none -and $l -match $assign) { $left = '' }
            if ($left -match '^\s*set -- \S') { $unreadable.Add("line $($i + 1): $($l.Trim())"); continue }
        }
        # the selector variable inside a plain command line (`echo "mode $mode"`, `python3 x "$mode"`,
        # with optional `VAR=value` prefixes) is not a dispatch; a call of the script's own function or
        # eval/exec/source with it is one (it dispatches on the value), so it stays refused
        if ($left -match '^\s*(\w+=\S* +)*(\w[\w.-]*) ' -and -not $ownFuncs.ContainsKey($Matches[2]) -and
            $Matches[2] -notin @('eval', 'exec', 'source') -and
            $left -notmatch '\b(case|if|elif|while|until|test)\b|\[|&&|\|\|') {
            $left = $left -replace $nameRef, ''
        }
        if (($top -and $left -match $argRef) -or $left -match $nameRef) { $unreadable.Add("line $($i + 1): $($l.Trim())") }
    }
    return @{ modes = @($found | Sort-Object); default = $default; unreadable = @($unreadable) }
}

# What is wrong with a script's modes (the lint's side, RUY-1287): no `# modes:` line, a dispatch that cannot
# be read, a mode the script dispatches but the line does not list, a mode the line lists but the script does
# not dispatch. Both directions, for any script: adding a mode to the line and the case together needs no
# other edit (nothing pins the list). Returns the messages (none: fine).
function Get-VmModesProblems([string]$Path) {
    $out = New-Object System.Collections.Generic.List[string]
    $listed = Get-VmModes $Path
    if ($null -eq $listed) { $out.Add("no '# modes: <mode> ...' line ('# modes: none' when it takes no mode)"); return $out.ToArray() }
    $dispatch = Get-VmDispatchedModes $Path
    foreach ($u in $dispatch.unreadable) {
        $out.Add("cannot read the mode dispatch ($u); use mode=`"`${1:-...}`" + case `"`$mode`" (see Get-VmDispatchedModes), or '# modes: none' and no `$1`/`$@`/`$*` outside functions")
    }
    $dispatched = @($dispatch.modes)
    $missing = @($dispatched | Where-Object { $_ -notin $listed })
    $extra = @($listed | Where-Object { $_ -notin $dispatched })
    if ($missing) { $out.Add("dispatches but does not list in '# modes:': $($missing -join ' ')") }
    if ($extra) { $out.Add("lists in '# modes:' but does not dispatch: $($extra -join ' ')") }
    return $out.ToArray()
}

# The modes of vm-play-check.sh that install the Windows sample (RUY-902, RUY-1248, RUY-2022).
$WindowsSampleModes = @("launch-windows", "bundled", "exit-codes-windows", "registry-cut")

# The packages and ruya-pack the .play checks copy:
# @{ files = <paths that exist>; ready = <native sample and ruya-pack exist>; windows = <the Windows sample exists> }.
# The Windows sample ($WindowsSampleModes) needs the MinGW cross compilers in WSL; without them play-vm-files.sh still
# writes the other two, so only those modes are skipped.
function Get-PlayVmFiles([string]$Repo) {
    $dir = Join-Path $Repo "output\play-vm"
    $need = @("hello-play-native.play.zip", "ruya-pack") | ForEach-Object { Join-Path $dir $_ }
    $wine = Join-Path $dir "hello-play-wine.play.zip"
    $have = @(($need + $wine) | Where-Object { Test-Path $_ })
    return @{ files = $have; ready = (@($need | Where-Object { Test-Path $_ }).Count -eq $need.Count); windows = (Test-Path $wine) }
}

# The sample binaries the platform checks copy (RUY-1531): @{ files = <paths that exist, in /root/ under their own name>; data = <the files they read> }.
# Each is independent: sample-vm-files.sh writes them in this order, so a failed chip8 build leaves rom-reader usable.
$SampleVmNames = @("rom-reader", "chip8", "libruya.so", "two-players")
function Get-SampleVmFiles([string]$Repo) {
    $dir = Join-Path $Repo "output\sample-vm"
    $have = @($SampleVmNames | ForEach-Object { Join-Path $dir $_ } | Where-Object { Test-Path $_ })
    # data: a file the checks read that is no program (no chmod +x) and needs no build. chip8's test ROM is text in the
    # repository (RUY-1534): the guest has no compiler, so vm-platform-check.sh chip8 makes the 418 bytes from it with
    # python3, from /root/test.ch8.hex.
    $data = @(Join-Path $Repo "samples\chip8\rom\test.ch8.hex" | Where-Object { Test-Path $_ })
    # The ROM-door sample's package folder (play.json and art/), zipped: vm-play-check.sh rom-build, rom-door, rom-tile and vm-library-check.sh
    # romlink build their .play from it (RUY-1973), so the sample and the checks cannot drift.
    $pkgZip = New-RomPackageZip $Repo
    if ($pkgZip) { $data += $pkgZip }
    return @{ files = $have; data = $data }
}

# New-RomPackageZip <repo>: output\sample-vm\hello-recomp-package.zip holding samples\hello-recomp\package's files (no
# payload: the guest adds the binary it built), entry names with "/". Returns its path, or $null without that folder.
function New-RomPackageZip([string]$Repo) {
    $dir = Join-Path $Repo "samples\hello-recomp\package"
    if (-not (Test-Path (Join-Path $dir "play.json"))) { return $null }
    $zip = Join-Path $Repo "output\sample-vm\hello-recomp-package.zip"
    New-Item -ItemType Directory -Force (Split-Path $zip) | Out-Null
    Remove-Item -Force $zip -ErrorAction SilentlyContinue
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $z = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in (Get-ChildItem $dir -Recurse -File | Where-Object { $_.FullName -notlike (Join-Path $dir "payload\*") })) {
            $name = $f.FullName.Substring($dir.Length + 1).Replace("\", "/")
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($z, $f.FullName, $name)
        }
    } finally { $z.Dispose() }
    return $zip
}

# Why a built file must not go to the guest, "" when it may: its <file>.sources list (scripts/lib-samples.sh's
# samples_stamp) is missing, or names a source that has changed or gone since (RUY-2168). A new source file counts when an
# old one names it, as a Rust module or a C file of the Makefile must be.
function Get-VmFileProblem([string]$Repo, [string]$File) {
    $name = "output\$(Split-Path -Leaf (Split-Path -Parent $File))\$(Split-Path -Leaf $File)"
    if (-not (Test-Path -LiteralPath "$File.sources")) { return "$name has no .sources list, so nobody knows what it was built from" }
    $sources = @([IO.File]::ReadAllLines("$File.sources") | Where-Object { $_ })
    if ($sources.Count -eq 0) { return "$name has an empty .sources list" }
    foreach ($line in $sources) {
        if ($line -cnotmatch '^([0-9a-f]{64}) [ *](.+)$') { return "$name.sources has a line that is no hash and file: $line" }
        $want = $Matches[1]; $source = $Matches[2]
        $path = Join-Path $Repo $source
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return "$name was built from $source, which is not there any more" }
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $want) { return "$name is older than its sources: $source has changed" }
    }
    return ""
}

# The built files the queue copies to the guest: { File; Command = what builds it again }. The .play files go only together.
function Get-VmBuiltFiles([string]$Repo) {
    $play = Get-PlayVmFiles $Repo
    if ($play.ready) { foreach ($f in $play.files) { @{ File = $f; Command = (Get-PlayCommand $Repo) } } }
    foreach ($f in (Get-SampleVmFiles $Repo).files) { @{ File = $f; Command = (Get-SampleCommand $Repo) } }
}

# What the queue refuses before it boots: one line per file it would copy that is not what the checkout builds now, with
# the command. Every copied file counts, whatever is queued: which check uses which file is written down nowhere, and a
# list of it here missed four users of chip8.
function Get-StaleVmFiles([string]$Repo) {
    foreach ($b in @(Get-VmBuiltFiles $Repo)) {
        $problem = Get-VmFileProblem $Repo $b.File
        if ($problem) { "$problem; build it again: $($b.Command)" }
    }
}

# Is this check one of the .play checks that need the package and ruya-pack on the guest?
# (vm-runner-check.sh needs only ruya-pack, RUY-34; the two are built together.)
function Test-PlayCheck([string]$Script, [string]$Mode) {
    if ($Script -eq "vm-play-check.sh") { return (-not $Mode) -or ($Mode -in @("check", "helper", "verify", "perms", "remove", "launch", "running", "rollback", "launch-windows", "bundled", "exit-codes", "exit-codes-windows", "registry-cut", "rom-build", "rom-door", "rom-tile", "lifecycle")) }
    if ($Script -eq "vm-library-check.sh") { return $Mode -in @("play", "romlink") }  # romlink builds a port with ruya-pack (RUY-1985)
    if ($Script -eq "vm-runner-check.sh") { return $true }
    return $false
}

# What the queue calls a check's exit code (RUY-1318): 0 PASS, 2 SKIPPED (a check that could not run says so with exit 2,
# `vm-session-check.sh steam-pause` on a machine without Steam), anything else FAIL.
function Get-CheckResult([int]$Code) {
    if ($Code -eq 0) { return "PASS" }
    if ($Code -eq 2) { return "SKIPPED" }
    return "FAIL"
}

# The one line of a check's output the summary shows: the last verdict-looking line, else the last line; with the number
# of FAIL lines in front. The words are matched case-sensitively: `PASS: the helper reads the passed descriptor` is not
# a verdict (RUY-1318).
function Keyline([string[]]$Text) {
    $t = @($Text | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    if (-not $t) { return "(no output)" }
    $k = $t | Where-Object { $_ -cmatch "ALL CHECKS PASSED|SOME CHECKS FAILED|ALL PASS|PASSED|FAILED|_OK" } | Select-Object -Last 1
    if (-not $k) { $k = $t[-1] }
    $nfail = @($t | Where-Object { $_ -cmatch "^FAIL\b" }).Count
    $s = if ($nfail) { "$nfail FAIL line(s); $k" } else { $k }
    if ($s.Length -gt 110) { $s = $s.Substring(0, 110) }
    return $s
}

# The SKIP lines a check printed itself (RUY-1762): a check that cannot run one of its steps says `SKIP: <why>` (or
# `SKIPPED: <why>`) at the start of a line and goes on, so it can end ALL CHECKS PASSED with exit 0. The queue keeps that
# exit code (0 is PASS) and shows these lines in the summary next to the PASS, so a skipped step is never read as a pass.
function Get-InnerSkips([string[]]$Text) {
    return @($Text | ForEach-Object { "$_".Trim() } | Where-Object { $_ -cmatch '^SKIP(PED)?:' })
}

# Checks the queue never runs, with the reason (RUY-1318): they need a person or a machine the queue does not have.
$script:VmUpdatePrep = "needs the VM tracking <wsl-ip>:5000/ruyaos:stable (bootc switch, reboot) with a newer image in the registry and no profile signed in: prepare it and run it by hand (docs/dev-setup.md, 'Update check'; the script's header)"
$script:VmManualChecks = @{
    "vm-session-check.sh steam-pause" = "needs Steam running with a game on a signed-in profile (the Dell, by hand: see the script's header); the VM has no Steam"
    "vm-update-check.sh check" = $script:VmUpdatePrep
    "vm-update-check.sh download" = $script:VmUpdatePrep
    "vm-update-check.sh settings" = $script:VmUpdatePrep
    "vm-update-check.sh reboot" = $script:VmUpdatePrep
}

# Why a check cannot run, or $null when it can. $Check is "<script> [mode ...]".
function Get-CheckSkip([string]$Check, [string]$ScriptsDir, [string]$Repo) {
    $parts = @($Check -split "\s+" | Where-Object { $_ })
    $name = $parts[0]
    $mode = if ($parts.Count -ge 2) { $parts[1] } else { "" }
    $path = Join-Path $ScriptsDir $name
    if (-not (Test-Path $path)) { return "$name does not exist" }
    # a bare call runs the script's default mode
    $runs = if ($mode -or -not $name.EndsWith(".sh")) { $mode } else { "$((Get-VmDispatchedModes $path).default)" }
    if ($script:VmManualChecks.ContainsKey("$name $runs")) { return $script:VmManualChecks["$name $runs"] }
    if ($name.EndsWith(".sh") -and $mode) {
        $modes = Get-VmModes $path
        if ($null -eq $modes) { return "$name has no '# modes:' line" }
        if ($mode -notin $modes) { return "mode '$mode' not in $name (modes: $($modes -join ' '))" }
    }
    $play = Get-PlayVmFiles $Repo
    if ((Test-PlayCheck $name $mode) -and -not $play.ready) {
        return "build the sample first (output\play-vm\hello-play-native.play.zip and ruya-pack): $(Get-PlayCommand $Repo)"
    }
    if ($name -eq "vm-play-check.sh" -and $mode -in $WindowsSampleModes -and -not $play.windows) {
        return "build the Windows sample first (output\play-vm\hello-play-wine.play.zip, needs mingw64-gcc and mingw32-gcc in WSL): $(Get-PlayCommand $Repo)"
    }
    return $null
}

# ---- the USB stick (RUY-1762) --------------------------------------------------------------------------------------
# A check that declares `# needs: stick <modes>` (vm-roms-check.sh import and scan) finds a formatted exFAT stick that
# Devices1 lists mounted at /run/media/ruya-shell. Hot-plugging one is QEMU monitor work (drive_add + device_add
# usb-storage); vm-storage-check.ps1 does the same for its own sticks, with these functions, the one way to do it.
. (Join-Path $PSScriptRoot "vm-lib.ps1")

$script:QueueStickId = "qstick"
$script:QueueStickDrive = "qstick0"
$script:QueueStickSize = 128MB

# The monitor commands that attach / detach a stick. device_del takes the legacy drive with it, so every attach
# defines the drive again (the image keeps what was formatted on it).
function Get-StickAttachCommands([string]$Image, [string]$Id = "stick", [string]$Drive = "stick0") {
    $file = $Image -replace "\\", "/"
    return @("drive_add 0 if=none,id=$Drive,format=raw,file=$file", "device_add usb-storage,id=$Id,drive=$Drive,removable=on")
}
function Get-StickDetachCommands([string]$Id = "stick") { return @("device_del $Id") }

# A blank file of $Size bytes (the stick's medium); an older one is replaced.
function New-StickImage([string]$Path, [long]$Size) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null
    Remove-Item $Path -ErrorAction SilentlyContinue
    $fs = [System.IO.File]::Create($Path)
    try { $fs.SetLength($Size) } finally { $fs.Close() }
}

# Sends monitor commands. The monitor echoes every typed character with cursor codes; only its answers (errors) matter:
# they are printed and returned (an empty array: the monitor took every command).
function Send-StickMonitor([string[]]$Commands, [int]$Port = 4444) {
    $errors = New-Object System.Collections.Generic.List[string]
    foreach ($line in (Send-VmMonitor -Command $Commands -Port $Port)) {
        $plain = ($line -replace "\x1b\[[0-9;]*[A-Za-z]", "").Trim()
        if ($plain -match "(?i)error|could not|failed") {
            $msg = "monitor: $($plain.Substring([Math]::Max(0, $plain.IndexOf('Error'))))"
            Write-Host $msg
            $errors.Add($msg)
        }
    }
    return $errors.ToArray()
}

# The queue's stick: attach a blank image, format it in the guest (vm-storage-check.sh format, its own mkfs.exfat step),
# detach it, wait until the guest and the service have let go (gone), attach it again and wait until Devices1 lists it
# mounted under /run/media/ruya-shell (mounted). $Guest is { param($step) @{ code = <exit code>; out = <lines> } } (runs
# `vm-storage-check.sh <step>` in the guest); $Monitor is { param($commands) <the monitor's error lines> }; the steps and
# their output go to $Log. Returns $null when the stick is up, else the one line that says which step failed (the stick
# is detached again then).
function Start-QueueStick([string]$Image, [scriptblock]$Guest, [scriptblock]$Monitor, [System.Collections.Generic.List[string]]$Log, [long]$Size = $script:QueueStickSize) {
    $attach = Get-StickAttachCommands $Image $script:QueueStickId $script:QueueStickDrive
    $detach = Get-StickDetachCommands $script:QueueStickId
    $onGuest = {
        param([string]$Step)
        $Log.Add("== guest: vm-storage-check.sh $Step")
        $r = & $Guest $Step
        foreach ($l in @($r.out)) { $Log.Add("$l") }
        return $r
    }
    $Log.Add("== host: a blank $([int]($Size / 1MB)) MiB image at $Image")
    New-StickImage $Image $Size
    $Log.Add("== host: attach it")
    $err = @(& $Monitor $attach)
    if ($err) { foreach ($e in $err) { $Log.Add("$e") }; return "the QEMU monitor refused the stick: $($err -join ' | ')" }
    $r = & $onGuest "format"
    if ($r.code -ne 0) { $Log.Add("== host: detach it"); $null = & $Monitor $detach; return "vm-storage-check.sh format failed (exit $($r.code)): $(Keyline $r.out)" }
    $Log.Add("== host: detach it, attach it again")
    $null = & $Monitor $detach
    $r = & $onGuest "gone"
    if ($r.code -ne 0) { return "vm-storage-check.sh gone failed (exit $($r.code)): $(Keyline $r.out)" }
    $err = @(& $Monitor $attach)
    if ($err) { foreach ($e in $err) { $Log.Add("$e") }; return "the QEMU monitor refused the formatted stick: $($err -join ' | ')" }
    $r = & $onGuest "mounted"
    if ($r.code -ne 0) { $Log.Add("== host: detach it"); $null = & $Monitor $detach; return "Devices1 never listed the stick mounted (vm-storage-check.sh mounted, exit $($r.code)): $(Keyline $r.out)" }
    return $null
}

# What the queue does about the stick before it runs $Check (the stick's state: $Up it is attached, $Failed its set-up
# failed once and is not tried again): "attach" (the first check that needs it), "detach" (vm-storage-check.ps1 attaches
# sticks of its own and expects none), "refuse" (it needs the stick and there is none: not run, it would only SKIP),
# "none".
function Get-QueueStickAction([string]$Check, [string]$ScriptsDir, [bool]$Up, [bool]$Failed) {
    $name = @($Check -split "\s+" | Where-Object { $_ })[0]
    if ($Up -and $name -eq "vm-storage-check.ps1") { return "detach" }
    if ($Up -or -not (Get-CheckNeedsStick $Check $ScriptsDir)) { return "none" }
    if ($Failed) { return "refuse" }
    return "attach"
}

# Takes the queue's stick off again (nothing to say when it is not attached).
function Stop-QueueStick([scriptblock]$Monitor) { $null = & $Monitor (Get-StickDetachCommands $script:QueueStickId) }
