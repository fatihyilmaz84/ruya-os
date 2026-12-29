# Flatpak global override lint (RUY-1456, RUY-1512, ADR-048 A15.2 and its amendment (a), (c), (f), (i)): the
# permissions that reach code outside the sandbox are withdrawn from every app by one image file, and
# this lint holds that file to the security baseline. Under image/:
#   1. security-baseline.json "flatpak_global_denies" lists the denies as Flatpak options, each with a
#      reason: --no-talk-name=<name>, --nosocket=<socket> or --nofilesystem=<filesystem>, no duplicate;
#   2. rootfs/usr/share/ruyaos/flatpak/global-override (Flatpak's keyfile, the file `flatpak override
#      --system` writes) holds exactly those denies: --no-talk-name=X is `X=none` in [Session Bus
#      Policy], --nosocket=S is `!S` in [Context] sockets, --nofilesystem=F is `!F` in [Context]
#      filesystems. Any other group, key or entry (a grant above all) is a finding, and so is a deny
#      of the list the file lacks;
#   1b. "flatpak_tokens_version" is a Flatpak version X.Y.Z, and "flatpak_tokens" (Flatpak's bare tokens as
#      that version answers them, amendment (i)) lists each token once, bare (no mode, ';', '!' or blank),
#      with "stored" the form Flatpak stores it in or null when Flatpak refuses it; a stored form is a
#      listed token stored as itself, and a refused token, or one stored as another spelling, has a
#      reason. ruya_flatpak::escape holds the same table (its test reads this file) and the projection
#      test holds the global to it;
#   3. "flatpak_run_keep" (what Steam and the first-party apps keep under the runtime folder and
#      /run, amendment (b)) names xdg-run/<x> or /run/<x> paths with a reason, none of them a denied
#      filesystem or under xdg-run/app (always kept); "flatpak_run_data_ro" (console data apps may
#      read under /run, amendment (g)) names /run/<x> paths with a reason. ruya_flatpak::escape
#      holds the same lists (its test reads this file);
#   4. a tmpfiles.d file makes `d /var/lib/flatpak/overrides` and links
#      `L+ /var/lib/flatpak/overrides/global` to the image file (bootc never updates /var);
#   6. "flatpak_shared_extension_points" (ADR-048 A15 amendment (m), RUY-1668: an extension point the
#      image's runtime declares but does not own, whose refs ruya-store deploys from the flathub remote
#      only; build-installation.sh writes it into the reserved refs as `flathub <id>.`) is a list of
#      extension ids (the app-id grammar), each once, none under org.ruyaos. or org.fedoraproject.
#      (those the image owns: reserved from every remote);
#   7. the image's own installation file (RUY-1855): Flatpak reads installations from /etc/flatpak/installations.d only
#      and bootc keeps a local deletion of an /etc file over the image's copy, so the image ships NO file under
#      rootfs/etc/flatpak: rootfs/usr/share/ruyaos/flatpak/ruyaos.conf holds `[Installation "ruyaos"]` with a
#      Path=, and the tmpfiles.d file makes `d /etc/flatpak/installations.d` and links
#      `L+ /etc/flatpak/installations.d/ruyaos.conf` to it at every boot (a deleted folder or link is back);
#   5. a rootfs/usr/lib/systemd/user.conf.d file sets DefaultEnvironment=FLATPAK_USER_DIR=<no-user> in
#      [Manager] (no user override can undo a deny, amendment (c)), the Containerfile makes that
#      folder with mkdir, and rootfs ships nothing in it (it stays empty);
#   8. the bus proxy that ignores SIGTERM (RUY-2491): user.conf.d sets FLATPAK_DBUSPROXY to
#      /usr/libexec/ruyaos/dbus-proxy, rootfs ships that file, the Containerfile makes it executable
#      (else no app with a bus starts), and it is `#!/usr/bin/sh` (the shell ruya-session's
#      stop_setup.rs knows as sandbox set-up), `trap '' TERM`, then the exec of the real proxy.
# -SelfTest proves each rule on a temporary tree, then lints the repository.
#
#   .\scripts\lint-flatpak-global.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$Root = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
$Repo = Split-Path -Parent $PSScriptRoot
if (-not $Root) { $Root = $Repo }

$GlobalFile = "/usr/share/ruyaos/flatpak/global-override"
$GlobalLink = "/var/lib/flatpak/overrides/global"
$OverridesDir = "/var/lib/flatpak/overrides"
$NoUserDir = "/usr/share/ruyaos/flatpak/no-user"
$BusProxy = "/usr/libexec/ruyaos/dbus-proxy"
$BusProxyLines = @("#!/usr/bin/sh", "trap '' TERM", 'exec /usr/bin/xdg-dbus-proxy "$@"')
$InstallationsDir = "/etc/flatpak/installations.d"
$InstallationLink = "/etc/flatpak/installations.d/ruyaos.conf"
$InstallationFile = "/usr/share/ruyaos/flatpak/ruyaos.conf"

# A keyfile as a list of @{ Group; Key; Value; Line }; comments and blank lines skipped.
function Read-KeyFile([string]$path) {
    $entries = New-Object System.Collections.Generic.List[object]
    $group = ""; $n = 0
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        $n++
        $t = $line.Trim()
        if ($t -eq "" -or $t.StartsWith("#")) { continue }
        if ($t -match '^\[(.+)\]$') { $group = $Matches[1]; continue }
        $i = $t.IndexOf("=")
        if ($i -lt 1) { $entries.Add(@{ Group = $group; Key = $t; Value = $null; Line = $n }); continue }
        $entries.Add(@{ Group = $group; Key = $t.Substring(0, $i).Trim(); Value = $t.Substring($i + 1).Trim(); Line = $n })
    }
    return $entries
}

# The keyfile entry ("<group>|<key>|<item>") a deny token is written as, or $null for a token of no known form.
function Get-DenyEntry([string]$token) {
    if ($token -match '^--no-talk-name=([A-Za-z0-9_.*-]+)$') { return "Session Bus Policy|" + $Matches[1] + "|none" }
    if ($token -match '^--nosocket=([a-z0-9-]+)$') { return "Context|sockets|!" + $Matches[1] }
    if ($token -match '^--nofilesystem=([^\s;!]+)$') { return "Context|filesystems|!" + $Matches[1] }
    return $null
}

# The words of each line of the tmpfiles.d files in $folder that has at least $min of them.
function Get-TmpfilesRows([string]$folder, [int]$min) {
    foreach ($f in @(Get-ChildItem -LiteralPath $folder -Filter *.conf -File -ErrorAction SilentlyContinue)) {
        foreach ($line in [IO.File]::ReadAllLines($f.FullName)) {
            $w = @($line.Trim() -split '\s+')
            if ($w.Count -ge $min) { , $w }
        }
    }
}

# Does a tmpfiles.d file in $folder make the directory `d <path>`?
function Test-TmpfilesDir([string]$folder, [string]$path) {
    return @(Get-TmpfilesRows $folder 2 | Where-Object { $_[0] -eq "d" -and $_[1] -eq $path }).Count -gt 0
}

# Does a tmpfiles.d file in $folder link `L+ <path> - - - - <target>`?
function Test-TmpfilesLink([string]$folder, [string]$path, [string]$target) {
    return @(Get-TmpfilesRows $folder 7 | Where-Object { $_[0] -eq "L+" -and $_[1] -eq $path -and $_[6] -eq $target }).Count -gt 0
}

function Find-FlatpakGlobalProblems([string]$root) {
    $problems = New-Object System.Collections.Generic.List[string]
    $image = Join-Path $root "image"
    $baselinePath = Join-Path $image "security-baseline.json"
    try { $baseline = Get-Content -Raw -Encoding UTF8 $baselinePath | ConvertFrom-Json }
    catch { $problems.Add("security-baseline.json: cannot read it ($($_.Exception.Message))"); return $problems }

    # Rule 1: the deny list.
    $want = @{}
    $denied = @{}
    if ($null -eq $baseline.flatpak_global_denies -or @($baseline.flatpak_global_denies).Count -eq 0) {
        $problems.Add("security-baseline.json: no flatpak_global_denies")
    }
    foreach ($d in @($baseline.flatpak_global_denies)) {
        if ($null -eq $d) { continue }
        $token = [string]$d.token
        if (-not $d.reason) { $problems.Add("security-baseline.json flatpak_global_denies: $token has no reason") }
        $entry = Get-DenyEntry $token
        if (-not $entry) { $problems.Add("security-baseline.json flatpak_global_denies: '$token' is not --no-talk-name=, --nosocket= or --nofilesystem="); continue }
        if ($want.ContainsKey($entry)) { $problems.Add("security-baseline.json flatpak_global_denies: $token is listed twice"); continue }
        $want[$entry] = $token
        if ($token -like "--nofilesystem=*") { $denied[$token.Substring("--nofilesystem=".Length)] = $true }
    }

    # Rule 1b: the measurement table and the Flatpak version it was measured on.
    if ([string]$baseline.flatpak_tokens_version -notmatch '^\d+\.\d+\.\d+$') {
        $problems.Add("security-baseline.json flatpak_tokens_version: '$($baseline.flatpak_tokens_version)' is not a Flatpak version X.Y.Z")
    }
    $stored = @{}
    if ($null -eq $baseline.flatpak_tokens -or @($baseline.flatpak_tokens).Count -eq 0) {
        $problems.Add("security-baseline.json: no flatpak_tokens")
    }
    foreach ($t in @($baseline.flatpak_tokens)) {
        if ($null -eq $t) { continue }
        $token = [string]$t.token
        if ($token -notmatch '^[^\s:;!]+$') { $problems.Add("security-baseline.json flatpak_tokens: '$token' is not a bare token (no mode, ';', '!' or blank)"); continue }
        if ($stored.ContainsKey($token)) { $problems.Add("security-baseline.json flatpak_tokens: $token is listed twice"); continue }
        if ($null -ne $t.stored -and $t.stored -isnot [string]) { $problems.Add("security-baseline.json flatpak_tokens: $token has a stored form that is neither a string nor null"); continue }
        $stored[$token] = $t.stored
        if (($null -eq $t.stored -or $t.stored -ne $token) -and -not $t.reason) {
            $problems.Add("security-baseline.json flatpak_tokens: $token is $(if ($null -eq $t.stored) { 'refused' } else { "stored as $($t.stored)" }) without a reason")
        }
    }
    foreach ($token in $stored.Keys) {
        $s = $stored[$token]
        if ($null -ne $s -and -not ($stored.ContainsKey($s) -and $stored[$s] -eq $s)) {
            $problems.Add("security-baseline.json flatpak_tokens: $token is stored as $s, which is no listed token stored as itself")
        }
    }

    # Rule 2: the shipped keyfile holds exactly those denies.
    $file = Join-Path $image ("rootfs" + $GlobalFile)
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        $problems.Add("image/rootfs${GlobalFile}: missing")
    } else {
        $have = @{}
        foreach ($e in Read-KeyFile $file) {
            $where = "global-override:$($e.Line)"
            if ($null -eq $e.Value) { $problems.Add("${where}: '$($e.Key)' is not key=value"); continue }
            $items = @()
            if ($e.Group -eq "Context" -and ($e.Key -eq "sockets" -or $e.Key -eq "filesystems")) {
                $items = @($e.Value -split ';' | Where-Object { $_ -ne "" })
            } elseif ($e.Group -eq "Session Bus Policy") {
                $items = @($e.Value)
            } else {
                $problems.Add("${where}: [$($e.Group)] $($e.Key) is no deny of flatpak_global_denies (only [Context] sockets and filesystems, and [Session Bus Policy])")
                continue
            }
            foreach ($item in $items) {
                $key = "$($e.Group)|$($e.Key)|$item"
                if ($have.ContainsKey($key)) { $problems.Add("${where}: $($e.Key) $item is written twice"); continue }
                $have[$key] = $true
                if (-not $want.ContainsKey($key)) {
                    $problems.Add("${where}: [$($e.Group)] $($e.Key)=$item is not in flatpak_global_denies (a grant, or a deny the baseline does not list)")
                }
            }
        }
        foreach ($k in $want.Keys) {
            if (-not $have.ContainsKey($k)) { $problems.Add("image/rootfs${GlobalFile}: lacks $($want[$k]) ($($k -replace '\|', ' '))") }
        }
    }

    # Rule 3: what stays under xdg-run and /run.
    foreach ($s in @($baseline.flatpak_run_keep)) {
        if ($null -eq $s) { continue }
        $p = [string]$s.path
        if (-not $s.reason) { $problems.Add("security-baseline.json flatpak_run_keep: $p has no reason") }
        if ($p -notmatch '^(xdg-run|/run)/[^\s:;!]+$') { $problems.Add("security-baseline.json flatpak_run_keep: '$p' is not an xdg-run/<x> or /run/<x> path (no mode)"); continue }
        if ($p -match '^xdg-run/app(/|$)') { $problems.Add("security-baseline.json flatpak_run_keep: $p is under xdg-run/app, which every app keeps anyway") }
        if ($denied.ContainsKey($p)) { $problems.Add("security-baseline.json flatpak_run_keep: $p is a denied filesystem of flatpak_global_denies") }
    }
    foreach ($s in @($baseline.flatpak_run_data_ro)) {
        if ($null -eq $s) { continue }
        $p = [string]$s.path
        if (-not $s.reason) { $problems.Add("security-baseline.json flatpak_run_data_ro: $p has no reason") }
        if ($p -notmatch '^/run/[^\s:;!/]+(/[^\s:;!/]+)*$' -or $p -match '/\.\.?(/|$)') { $problems.Add("security-baseline.json flatpak_run_data_ro: '$p' is not a clean /run/<x> path (no mode)") }
    }

    # Rule 6: the extension points the image shares with Flathub's runtimes.
    if ($null -eq $baseline.flatpak_shared_extension_points) {
        $problems.Add("security-baseline.json has no flatpak_shared_extension_points list (build-installation.sh reads it)")
    } else {
        $seenPoints = @{}
        foreach ($p in @($baseline.flatpak_shared_extension_points)) {
            $p = [string]$p
            if ($p -cnotmatch '^[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*){2,}$') { $problems.Add("security-baseline.json flatpak_shared_extension_points: '$p' is not an extension id"); continue }
            if ($p -clike "org.ruyaos.*" -or $p -clike "org.fedoraproject.*") { $problems.Add("security-baseline.json flatpak_shared_extension_points: $p is in a namespace the image owns (reserved from every remote)") }
            if ($seenPoints.ContainsKey($p)) { $problems.Add("security-baseline.json flatpak_shared_extension_points: $p is listed twice") }
            $seenPoints[$p] = $true
        }
    }

    # Rule 4: tmpfiles makes the folder and the link at every boot.
    $tmpfiles = Join-Path $image "rootfs/usr/lib/tmpfiles.d"
    $hasDir = Test-TmpfilesDir $tmpfiles $OverridesDir
    $hasLink = Test-TmpfilesLink $tmpfiles $GlobalLink $GlobalFile
    if (-not $hasDir) { $problems.Add("tmpfiles.d: no 'd $OverridesDir' line") }
    if (-not $hasLink) { $problems.Add("tmpfiles.d: no 'L+ $GlobalLink - - - - $GlobalFile' line") }

    # Rule 7: the installation file lives under /usr and tmpfiles links it into /etc at every boot.
    $hasInstDir = Test-TmpfilesDir $tmpfiles $InstallationsDir
    $hasInstLink = Test-TmpfilesLink $tmpfiles $InstallationLink $InstallationFile
    if (-not $hasInstDir) { $problems.Add("tmpfiles.d: no 'd $InstallationsDir' line") }
    if (-not $hasInstLink) { $problems.Add("tmpfiles.d: no 'L+ $InstallationLink - - - - $InstallationFile' line") }
    $instFile = Join-Path $image ("rootfs" + $InstallationFile)
    if (-not (Test-Path -LiteralPath $instFile)) {
        $problems.Add("image/rootfs${InstallationFile}: missing (the installation's configuration file)")
    } else {
        $inst = @(Read-KeyFile $instFile)
        if (-not ($inst | Where-Object { $_.Group -eq 'Installation "ruyaos"' -and $_.Key -eq "Path" -and $_.Value })) {
            $problems.Add("image/rootfs${InstallationFile}: no [Installation `"ruyaos`"] group with a Path=")
        }
    }
    $etcCopy = Join-Path $image "rootfs/etc/flatpak"
    if (Test-Path -LiteralPath $etcCopy) {
        $problems.Add("image/rootfs/etc/flatpak: the image ships no file under /etc/flatpak (a local deletion there outlives an update; the file is under /usr and tmpfiles links it)")
    }

    # Rule 5: no user override is read: the user managers' environment, the empty folder.
    $hasEnv = $false; $hasProxyEnv = $false
    $userConf = Join-Path $image "rootfs/usr/lib/systemd/user.conf.d"
    foreach ($f in @(Get-ChildItem -LiteralPath $userConf -Filter *.conf -File -ErrorAction SilentlyContinue)) {
        foreach ($e in Read-KeyFile $f.FullName) {
            if ($e.Group -eq "Manager" -and $e.Key -eq "DefaultEnvironment" -and $null -ne $e.Value) {
                if (@($e.Value -split '\s+') -contains "FLATPAK_USER_DIR=$NoUserDir") { $hasEnv = $true }
                if (@($e.Value -split '\s+') -contains "FLATPAK_DBUSPROXY=$BusProxy") { $hasProxyEnv = $true }
            }
        }
    }
    if (-not $hasEnv) { $problems.Add("user.conf.d: no [Manager] DefaultEnvironment=FLATPAK_USER_DIR=$NoUserDir") }
    $containerfile = Join-Path $image "Containerfile"
    $made = (Test-Path -LiteralPath $containerfile) -and (@([IO.File]::ReadAllLines($containerfile) | Where-Object { $_ -match ('\bmkdir\s+-p\s[^&|;]*(?<=\s)' + [regex]::Escape($NoUserDir) + '(\s|$)') }).Count -gt 0)
    if (-not $made) { $problems.Add("image/Containerfile: no 'mkdir -p ... $NoUserDir' (git keeps no empty folder)") }
    $shipped = Join-Path $image ("rootfs" + $NoUserDir)
    if ((Test-Path -LiteralPath $shipped) -and @(Get-ChildItem -LiteralPath $shipped -Recurse -Force).Count -gt 0) {
        $problems.Add("image/rootfs${NoUserDir}: holds files; the profiles' Flatpak user folder stays empty")
    }

    # Rule 8: the bus proxy that ignores SIGTERM: the variable, the file, its mode.
    if (-not $hasProxyEnv) { $problems.Add("user.conf.d: no [Manager] DefaultEnvironment=... FLATPAK_DBUSPROXY=$BusProxy") }
    $proxyFile = Join-Path $image ("rootfs" + $BusProxy)
    if (-not (Test-Path -LiteralPath $proxyFile)) {
        $problems.Add("image/rootfs${BusProxy}: missing (no app with a bus starts)")
    } else {
        $all = @([IO.File]::ReadAllLines($proxyFile))
        $code = @($all | Select-Object -First 1) + @($all | Select-Object -Skip 1 | Where-Object { $_.Trim() -ne "" -and -not $_.StartsWith("#") })
        if (($code -join "`n") -cne ($BusProxyLines -join "`n")) { $problems.Add("image/rootfs${BusProxy}: is not these lines and comments: " + ($BusProxyLines -join " / ")) }
    }
    $modeSet = (Test-Path -LiteralPath $containerfile) -and (@([IO.File]::ReadAllLines($containerfile) | Where-Object { $_ -match ('\bchmod\s+0755\s[^&|;]*(?<=\s)' + [regex]::Escape($BusProxy) + '(\s|$)') }).Count -gt 0)
    if (-not $modeSet) { $problems.Add("image/Containerfile: no 'chmod 0755 ... $BusProxy' (rootfs files are installed 0644)") }
    return $problems
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-flatpak-" + [guid]::NewGuid().ToString("N"))
    $failed = $false
    $goodBaseline = @{
        flatpak_global_denies = @(
            @{ token = "--no-talk-name=org.freedesktop.Flatpak"; reason = "r" },
            @{ token = "--nosocket=session-bus"; reason = "r" },
            @{ token = "--nofilesystem=host"; reason = "r" },
            @{ token = "--nofilesystem=xdg-run/bus"; reason = "r" })
        flatpak_run_keep = @(@{ path = "xdg-run/pipewire-0"; reason = "r" }, @{ path = "/run/udev"; reason = "r" })
        flatpak_run_data_ro = @(@{ path = "/run/ruya-ui"; reason = "r" })
        flatpak_shared_extension_points = @("org.freedesktop.Platform.GL")
        flatpak_tokens_version = "1.18.6"
        flatpak_tokens = @(
            @{ token = "home"; stored = "home" },
            @{ token = "~"; stored = "home"; reason = "r" },
            @{ token = "/"; stored = $null; reason = "r" })
    }
    $goodGlobal = @("# a comment", "[Context]", "sockets=!session-bus;", "filesystems=!host;!xdg-run/bus;", "", "[Session Bus Policy]", "org.freedesktop.Flatpak=none")
    $goodTmp = @("d /var/lib/flatpak/overrides 0755 root root -", "L+ /var/lib/flatpak/overrides/global - - - - /usr/share/ruyaos/flatpak/global-override", "d /etc/flatpak/installations.d 0755 root root -", "L+ /etc/flatpak/installations.d/ruyaos.conf - - - - /usr/share/ruyaos/flatpak/ruyaos.conf")
    $goodInst = @('[Installation "ruyaos"]', "Path=/usr/lib/ruyaos/flatpak", "Priority=10")
    $goodUser = @("[Manager]", "DefaultEnvironment=A=b FLATPAK_USER_DIR=/usr/share/ruyaos/flatpak/no-user FLATPAK_DBUSPROXY=/usr/libexec/ruyaos/dbus-proxy")
    $goodProxy = @("#!/usr/bin/sh", "# a comment", "trap '' TERM", 'exec /usr/bin/xdg-dbus-proxy "$@"')
    $goodCf = @("RUN cp -r /ctx/rootfs/. / \", "    && mkdir -p /usr/lib/ruyaos /usr/share/ruyaos/flatpak/no-user \", "    && chmod 0755 /usr/libexec/ruyaos/other /usr/libexec/ruyaos/dbus-proxy \", "    && true")
    # Each case: a name, a change to the good tree, and how many findings it must give (each rule, both ways).
    $cases = @(
        @{ Name = "the good tree"; Want = 0; Do = {} },
        @{ Name = "a deny the file lacks"; Want = 1; Do = { $g[3] = "filesystems=!host;" } },
        @{ Name = "a deny the baseline lacks"; Want = 1; Do = { $g[3] = "filesystems=!host;!xdg-run/bus;!home;" } },
        @{ Name = "a grant in [Context]"; Want = 1; Do = { $g[2] = "sockets=!session-bus;system-bus;" } },
        @{ Name = "a talk instead of none"; Want = 2; Do = { $g[6] = "org.freedesktop.Flatpak=talk" } },
        @{ Name = "another group"; Want = 1; Do = { $g += @("[System Bus Policy]", "org.freedesktop.systemd1=none") } },
        @{ Name = "another [Context] key"; Want = 1; Do = { $g += @("[Context]", "shared=!network;") } },
        @{ Name = "a deny written twice"; Want = 1; Do = { $g[3] = "filesystems=!host;!xdg-run/bus;!host;" } },
        @{ Name = "a token of no known form"; Want = 1; Do = { $b.flatpak_global_denies += @{ token = "--filesystem=home"; reason = "r" } } },
        @{ Name = "a token without a reason"; Want = 1; Do = { $b.flatpak_global_denies[0].reason = "" } },
        @{ Name = "a version that is not X.Y.Z"; Want = 1; Do = { $b.flatpak_tokens_version = "Flatpak 1.18" } },
        @{ Name = "no table of tokens"; Want = 1; Do = { $b.flatpak_tokens = @() } },
        @{ Name = "a token with a mode, one listed twice"; Want = 2; Do = { $b.flatpak_tokens += @(@{ token = "home:ro"; stored = "home" }, @{ token = "home"; stored = "home" }) } },
        @{ Name = "a refused token and another spelling without a reason"; Want = 2; Do = { $b.flatpak_tokens[1].reason = ""; $b.flatpak_tokens[2].reason = "" } },
        @{ Name = "a stored form that is no token stored as itself"; Want = 1; Do = { $b.flatpak_tokens[1].stored = "host" } },
        @{ Name = "a run keep that is denied, one under xdg-run/app, one with a mode"; Want = 3; Do = { $b.flatpak_run_keep += @(@{ path = "xdg-run/bus"; reason = "r" }, @{ path = "xdg-run/app/x"; reason = "r" }, @{ path = "/run/udev:ro"; reason = "r" }) } },
        @{ Name = "run data outside /run, one with a mode, one not clean, one without a reason"; Want = 4; Do = { $b.flatpak_run_data_ro += @(@{ path = "xdg-run/x"; reason = "r" }, @{ path = "/run/x:ro"; reason = "r" }, @{ path = "/run/x/../y"; reason = "r" }, @{ path = "/run/y"; reason = "" }) } },
        @{ Name = "no shared extension points list"; Want = 1; Do = { $b.PSObject.Properties.Remove("flatpak_shared_extension_points") } },
        @{ Name = "a shared point that is no id, one the image owns, one listed twice"; Want = 3; Do = { $b.flatpak_shared_extension_points += @("org.freedesktop", "org.fedoraproject.Platform.GL", "org.freedesktop.Platform.GL") } },
        @{ Name = "no tmpfiles link"; Want = 1; Do = { $t = @($t[0], $t[2], $t[3]) } },
        @{ Name = "a link to another file"; Want = 1; Do = { $t[1] = "L+ /var/lib/flatpak/overrides/global - - - - /etc/flatpak/global" } },
        @{ Name = "no tmpfiles folder"; Want = 1; Do = { $t = @($t[1], $t[2], $t[3]) } },
        @{ Name = "no installation folder in tmpfiles"; Want = 1; Do = { $t = @($t[0], $t[1], $t[3]) } },
        @{ Name = "no installation link in tmpfiles"; Want = 1; Do = { $t = @($t[0], $t[1], $t[2]) } },
        @{ Name = "an installation link to a copy under /etc"; Want = 1; Do = { $t[3] = "L+ /etc/flatpak/installations.d/ruyaos.conf - - - - /etc/flatpak/ruyaos.conf" } },
        @{ Name = "no installation file under /usr"; Want = 1; Do = { $script:noInst = $true } },
        @{ Name = "an installation file without its group"; Want = 1; Do = { $i = @("[Installation `"other`"]", "Path=/x") } },
        @{ Name = "a copy of the installation file under /etc"; Want = 1; Do = { $script:etcCopy = $true } },
        @{ Name = "no user.conf.d value"; Want = 1; Do = { $u[1] = "DefaultEnvironment=FLATPAK_USER_DIR=/var/empty FLATPAK_DBUSPROXY=/usr/libexec/ruyaos/dbus-proxy" } },
        @{ Name = "the value outside [Manager]"; Want = 2; Do = { $u[0] = "[Unit]" } },
        @{ Name = "no mkdir of the folder"; Want = 1; Do = { $c[1] = "    && mkdir -p /usr/lib/ruyaos \" } },
        @{ Name = "a file in the empty folder"; Want = 1; Do = { $script:extra = $true } },
        @{ Name = "no bus proxy in user.conf.d"; Want = 1; Do = { $u[1] = "DefaultEnvironment=FLATPAK_USER_DIR=/usr/share/ruyaos/flatpak/no-user" } },
        @{ Name = "no bus proxy file"; Want = 1; Do = { $p = @() } },
        @{ Name = "a bus proxy that SIGTERM ends"; Want = 1; Do = { $p = @($p[0], $p[3]) } },
        @{ Name = "a bus proxy under another shell"; Want = 1; Do = { $p[0] = "#!/bin/dash" } },
        @{ Name = "a bus proxy that is not made executable"; Want = 1; Do = { $c[2] = "    && chmod 0755 /usr/libexec/ruyaos/other \" } }
    )
    foreach ($case in $cases) {
        $b = $goodBaseline | ConvertTo-Json -Depth 5 | ConvertFrom-Json
        $b.flatpak_global_denies = @($b.flatpak_global_denies); $b.flatpak_run_keep = @($b.flatpak_run_keep); $b.flatpak_run_data_ro = @($b.flatpak_run_data_ro); $b.flatpak_tokens = @($b.flatpak_tokens); $b.flatpak_shared_extension_points = @($b.flatpak_shared_extension_points)
        $g = @($goodGlobal); $t = @($goodTmp); $u = @($goodUser); $c = @($goodCf); $i = @($goodInst); $p = @($goodProxy); $script:extra = $false; $script:noInst = $false; $script:etcCopy = $false
        . $case.Do
        try {
            foreach ($d in "image/rootfs/usr/share/ruyaos/flatpak", "image/rootfs/usr/lib/tmpfiles.d", "image/rootfs/usr/lib/systemd/user.conf.d", "image/rootfs/usr/libexec/ruyaos") { New-Item -ItemType Directory -Force (Join-Path $tmp $d) | Out-Null }
            [IO.File]::WriteAllText((Join-Path $tmp "image/security-baseline.json"), ($b | ConvertTo-Json -Depth 5))
            [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs/usr/share/ruyaos/flatpak/global-override"), [string[]]$g)
            [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs/usr/lib/tmpfiles.d/x.conf"), [string[]]$t)
            [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs/usr/lib/systemd/user.conf.d/50-x.conf"), [string[]]$u)
            [IO.File]::WriteAllLines((Join-Path $tmp "image/Containerfile"), [string[]]$c)
            if ($p.Count -gt 0) { [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs$BusProxy"), [string[]]$p) }
            if (-not $script:noInst) { [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf"), [string[]]$i) }
            if ($script:etcCopy) {
                New-Item -ItemType Directory -Force (Join-Path $tmp "image/rootfs/etc/flatpak/installations.d") | Out-Null
                [IO.File]::WriteAllLines((Join-Path $tmp "image/rootfs/etc/flatpak/installations.d/ruyaos.conf"), [string[]]$i)
            }
            if ($script:extra) {
                New-Item -ItemType Directory -Force (Join-Path $tmp "image/rootfs/usr/share/ruyaos/flatpak/no-user") | Out-Null
                [IO.File]::WriteAllText((Join-Path $tmp "image/rootfs/usr/share/ruyaos/flatpak/no-user/.keep"), "")
            }
            $hits = @(Find-FlatpakGlobalProblems $tmp)
        } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
        $ok = ($hits.Count -eq $case.Want)
        Write-Host ("    self-test {0}: {1}" -f $case.Name, $(if ($ok) { "ok" } else { "WRONG: $($hits.Count) findings, want $($case.Want): " + ($hits -join ' | ') }))
        if (-not $ok) { $failed = $true }
    }
    if ($failed) { exit 1 }
}

$problems = @(Find-FlatpakGlobalProblems $Root)
if ($problems.Count -gt 0) {
    foreach ($p in $problems) { Write-Host "    $p" -ForegroundColor Yellow }
    exit 1
}
Write-Host "    flatpak global override lint: ok"
exit 0
