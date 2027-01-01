# Runs the lead's VM queue in one go (docs/LEAD.md "Lead efficiency"): boots a fresh work disk with
# sound, waits for RUYA_BOOT_OK, runs each check, stops the VM and writes a short summary.
#   .\scripts\vm-queue.ps1 [-Checks "vm-session-check.sh check","vm-devices-check.sh bluetooth",...] [-NoFresh]
# A check is "<script> [mode]". *.sh scripts run in the guest over SSH (all vm-* helper files are
# copied to /root first); vm-reboot-check.ps1 and vm-storage-check.ps1 run on the host against the
# VM. A check whose script does not exist, or whose mode is not in the script's `# modes:` line, is
# SKIPPED (the reason is in the summary). The .play checks (vm-play-check.sh check|helper|verify|perms|remove|launch|running|rollback|exit-codes and the ROM modes,
# vm-library-check.sh play|romlink) need output\play-vm\hello-play-native.play.zip and ruya-pack, copied to /root
# when both exist (build them with `Get-PlayCommand $Repo` of vm-queue-lib.ps1: the command names the checkout the queue runs
# in, a worktree included, RUY-1667); otherwise they are SKIPPED with that command.
# vm-play-check.sh launch-windows, bundled, exit-codes-windows and registry-cut also need output\play-vm\hello-play-wine.play.zip (same command).
# vm-platform-check.sh rom-reader (and chip8, RUY-1534) need the C samples' binaries output\sample-vm\rom-reader and chip8,
# copied to /root/ when they exist (build them with `Get-SampleCommand $Repo` of vm-queue-lib.ps1, which the queue prints as a NOTE
# when one is missing); without one the check says SKIPPED itself. So does vm-input-check.sh seat without output\sample-vm\libruya.so or two-players
# (RUY-2299, the same command).
# Any of those files that was built from other sources than this checkout has now (its .sources list) stops the queue before
# the boot, whatever is queued, with the command that builds it again (RUY-2168).
# Output: output\vm-queue\<script>-<mode>.log (full), output\vm-queue\summary.txt (at most 16 lines: every FAIL or SKIPPED line, passes counted when there are many).
# A check's exit code: 0 PASS, 2 SKIPPED ("not run": a check that cannot run here says so, e.g. steam-pause without Steam), else FAIL.
# Exits 0 when nothing FAILED. Run it only when no other QEMU is running; never builds an image.
#
# ORDER MATTERS (RUY-1318). The queue signs a profile in ONCE, before its first check (vm-goto.ps1 home, only when a queued
# check declares `# needs: profile`). A check that needs an EMPTY profile store (`# needs: no-profile <mode>`, RUY-1667:
# vm-usage-check.sh check creates and deletes its own profiles) is moved to the front of the queue and runs before that
# sign-in, whatever its place in -Checks (Get-QueueOrder; the others keep their order). A check that signs out (vm-profiles-check.sh guests/follow, the Lock modes
# of vm-input-check.sh and vm-session-check.sh shutdown: each script's `# signs-out:` line) leaves the console locked, so
# every `# needs: profile` check queued after it finds nobody signed in. Queue the signing-out checks LAST; the queue prints
# a WARN line (and keeps it in the summary) for each check that comes after one that signs out.
# A check whose mode can leave a Hub open over Home (vm-kit-check.sh check|pad|sound: the seated pad ends while the app is in front,
# RUY-1828) declares `# resets-home: <modes>` (RUY-1835): the queue runs `vm-goto.ps1 home` (a guest check cannot) after exactly those
# modes, pass or fail, so the next check does not meet the Hub. The log is output\vm-queue\vm-goto-home-<check>.log.
# A USB STICK (RUY-1762). A check that declares `# needs: stick <mode>` (vm-roms-check.sh import and scan) finds a formatted exFAT
# stick that Devices1 lists mounted: before the first such check (after the sign-in) the queue hot-plugs a blank 128 MiB image
# through the QEMU monitor, has the guest format it (vm-storage-check.sh format), detaches it, attaches it again and waits
# for Devices1 to list it (vm-storage-check.sh mounted; a bounded wait, else a FAIL stick line and the checks that need it
# do not run). The log is output\vm-queue\stick.log. It comes off before a vm-storage-check.ps1 entry (that check attaches
# sticks of its own) and at the end of the queue, also after a failed check. A check that prints `SKIP: ...` inside a passing
# run (exit 0) adds a `SKIP-INSIDE` line to the summary: the exit code still says PASS, the summary says what did not run.
# `vm-session-check.sh display` leaves its app open for a screenshot, so the queue refuses a list that does not have
# `vm-session-check.sh display-clean` right after it (RUY-2308: the app took the focus and the pads of the checks that
# followed). -KeepDisplay lets it stand, for the checks that need its Wayland test app installed (vm-input-check.sh
# shell|close, and the -PadShutdown recipe below).
# Never queued, because they need a person or a machine the queue lacks (SKIPPED with the reason): `vm-session-check.sh
# steam-pause` (a signed-in profile with Steam and a running game: the Dell, by hand) and `vm-update-check.sh check|download|settings|reboot`
# (a VM that tracks the dev registry after a bootc switch and reboot, a newer image there, no profile: docs/dev-setup.md,
# "Update check"; RUY-1373). `vm-reboot-check.ps1 -PadShutdown`
# is a reboot, not a queue entry: run `vm-session-check.sh display` first (-KeepDisplay) and NOT display-clean (it removes the Wayland
# test app the pad half launches); the script checks the app is installed and says so before it reboots anything.
param(
    [string[]]$Checks = @(
        "vm-session-check.sh check", "vm-session-check.sh display", "vm-session-check.sh display-clean", "vm-session-check.sh restart", "vm-session-check.sh stop-save", "vm-session-check.sh frozen-kill", "vm-session-check.sh frozen-adopt",
        "vm-session-check.sh lasting-sound",
        "vm-session-check.sh services-lost",
        "vm-x11-check.sh",
        "vm-sounds-check.sh",
        "vm-security-check.sh", "vm-security-check.sh instance", "vm-swap-check.sh", "vm-gaming-check.sh",
        "vm-devices-check.sh bluetooth", "vm-devices-check.sh twopads", "vm-devices-check.sh inputd", "vm-devices-check.sh system",
        "vm-audio-check.sh", "vm-devices-check.sh sound",
        "vm-library-check.sh steam",
        "vm-library-check.sh firstparty",
        "vm-platform-check.sh",
        "vm-storage-check.ps1 scan",
        "vm-reboot-check.ps1 -SavedOutput"
    ),
    [switch]$NoFresh,
    [switch]$KeepDisplay,
    [int]$TimeoutSec = 600,
    [string]$Key = (Join-Path $env:USERPROFILE ".ssh\ruyaos_dev")
)
$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "vm-queue-lib.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
# ---- order: the checks that need an empty profile store first, the rest after the sign-in (see the header, RUY-1667)
$Checks = @(Get-QueueOrder $Checks $PSScriptRoot)
$displayProblem = Get-QueueDisplayProblem $Checks
if ($displayProblem -and -not $KeepDisplay) { Write-Host "REFUSED $displayProblem" -ForegroundColor Red; exit 1 }
Set-Location $Repo
$outDir = Join-Path $Repo "output\vm-queue"
# Refuse before touching anything: a second queue started while one runs must not delete its logs (lead-41).
if (Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue) { throw "a QEMU is already running" }
# Files built from older sources than this checkout's fail in the guest and look like a product fault (RUY-2168).
$stale = @(Get-StaleVmFiles $Repo)
if ($stale) { $stale | ForEach-Object { Write-Host "REFUSED $_" -ForegroundColor Red }; exit 1 }
New-Item -ItemType Directory -Force $outDir | Out-Null
Get-ChildItem $outDir -File -ErrorAction SilentlyContinue | Remove-Item -Force
$KnownHosts = Join-Path $Repo "output\vm-known_hosts"
Remove-Item $KnownHosts -ErrorAction SilentlyContinue   # every fresh disk has a new host key
$o = @("-i", $Key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=$KnownHosts", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=10")
$workDisk = "output\qcow2\work.qcow2"
$lines = New-Object System.Collections.Generic.List[string]
$failed = 0
$t0 = Get-Date

function Stop-Vm {   # waits for the exit, so a queue started right after this one does not meet a dying QEMU
    $p = @(Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue)
    if ($p) { $p | Stop-Process -Force; $p | Wait-Process -Timeout 120 -ErrorAction SilentlyContinue }   # WHPX teardown can take a minute
}
function Write-Summary {
    $lines | Set-Content -Encoding UTF8 (Join-Path $outDir "summary.txt")
    $lines | ForEach-Object { Write-Host $_ }
}

# ---- boot
if (-not $NoFresh) { Remove-Item (Join-Path $Repo $workDisk) -ErrorAction SilentlyContinue }
$bootStart = Get-Date
$bootOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "smoke-test.ps1") -Work -Audio -Keep -TimeoutSec $TimeoutSec *>&1 | ForEach-Object { "$_" }
$bootCode = $LASTEXITCODE
$bootOut | Set-Content -Encoding UTF8 (Join-Path $outDir "boot.log")
$bootRes = @($bootOut | Where-Object { $_ -match "^result:" }) | Select-Object -Last 1
$secs = [int]((Get-Date) - $bootStart).TotalSeconds
if ($bootCode -ne 0) {
    $lines.Add("FAIL boot ($secs s): $bootRes")
    Write-Summary
    Stop-Vm
    exit 1
}
$lines.Add("PASS boot ($secs s): $bootRes")

# ---- copy the helper files once (the checks expect them in /root)
$scp = @($o + @("-P", "2222"))
# vm_*.py: modules the vm-*.py helpers import (vm_uinput_trust.py, RUY-1063).
# scripts\lib\vm-*.sh (vm-flatpak-rt.sh, the test runtime of the Flatpak fixtures, RUY-1515; vm-wait.sh, the checks'
# wait_for, ADR-058) go to /root/lib/, where each check sources them as $here/lib/<name>: the same place as in the
# repository.
$vmLibs = @(Get-ChildItem (Join-Path $PSScriptRoot "lib") -Filter "vm-*.sh" | ForEach-Object { $_.FullName })
$files = Get-ChildItem $PSScriptRoot -Include "vm-*.sh", "vm-*.qml", "vm-*.py", "vm_*.py" -Recurse | Where-Object { $vmLibs -notcontains $_.FullName } | ForEach-Object { $_.FullName }
$files += (Join-Path $Repo "image\security-baseline.json")   # vm-security-check.sh and vm-platform-check.sh sandbox read it next to themselves
$files += (Join-Path $Repo "samples\hello-runner\run-windows.py")   # vm-runner-check.sh sample runs it (RUY-36)
$files += (Join-Path $PSScriptRoot "pad-sdl-probe.py")   # vm-input-check.sh seat runs it in a sandbox (RUY-2299)
# The .play checks find the sample package and ruya-pack in /root (scripts/play-vm-files.sh builds them);
# without both, those checks are SKIPPED below.
$files += @(Get-VmBuiltFiles $Repo | ForEach-Object { $_.File })
# The C samples' binaries (scripts/sample-vm-files.sh builds them, RUY-1531): each that exists goes to /root/. Without
# one, its check says SKIPPED itself (exit 2) and names the command. scp from Windows drops the exec bit, which the
# checks test for, so it is set below.
$sampleBins = @((Get-SampleVmFiles $Repo).files)
$files += @((Get-SampleVmFiles $Repo).data)   # the text of chip8's test ROM (RUY-1534): no program, so no chmod below
& scp @scp @files "root@127.0.0.1:/root/" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { $lines.Add("FAIL copy helper files to the guest (scp exit $LASTEXITCODE)"); $failed++ }
elseif ($sampleBins) {
    $names = ($sampleBins | ForEach-Object { "/root/" + (Split-Path $_ -Leaf) }) -join " "
    & ssh @o -p 2222 root@127.0.0.1 "chmod +x $names" 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { $lines.Add("FAIL chmod +x the sample binaries on the guest (ssh exit $LASTEXITCODE)"); $failed++ }
}
& ssh @o -p 2222 root@127.0.0.1 "mkdir -p /root/lib" 2>&1 | Out-Null
& scp @scp @vmLibs "root@127.0.0.1:/root/lib/" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { $lines.Add("FAIL copy lib/vm-*.sh to the guest (scp exit $LASTEXITCODE)"); $failed++ }

# ---- the C samples are built into the checkout the queue runs in: say which command builds them there (RUY-1667)
$sampleMissing = $SampleVmNames | Where-Object { $_ -notin @($sampleBins | ForEach-Object { Split-Path $_ -Leaf }) }
if ($sampleMissing) { Write-Host "NOTE no output\sample-vm\$($sampleMissing -join ', ') in this checkout (its checks SKIP): $(Get-SampleCommand $Repo)" -ForegroundColor Yellow }

# ---- order: a check that needs a profile after one that signs out (see the header)
foreach ($w in @(Get-QueueOrderWarnings $Checks $PSScriptRoot)) {
    Write-Host "WARN $w" -ForegroundColor Yellow
    $lines.Add("WARN $w")
}

# ---- run
# A signed-in profile for the checks that need one (RUY-473): on a fresh disk nothing has made one. A check says so
# itself, in its script's `# needs: profile <mode> ...` line (vm-queue-lib.ps1, RUY-1163). It is made once, before the
# first check that does not need an empty profile store (`# needs: no-profile`, RUY-1667): those come first in $Checks.
$needsProfile = @($Checks | Where-Object { Get-CheckNeedsProfile $_ $PSScriptRoot }).Count -gt 0
$signedIn = $false
# The USB stick for the checks that declare `# needs: stick <mode>` (RUY-1762, vm-queue-lib.ps1): Start-QueueStick runs
# the guest steps over ssh and the monitor commands against the VM's monitor, once, before the first such check (after the
# sign-in above). $stickImage is a file in output\ (git-ignored). It comes off again before vm-storage-check.ps1 (which
# attaches sticks of its own) and at the end of the queue, whatever the checks said.
$stickImage = Join-Path $Repo "output\vm-queue-stick.img"
$stickUp = $false
$stickFailed = $false
# Runs vm-goto.ps1 home (the console signed in at Home) and adds its PASS or FAIL line: the sign-in before the first check
# that needs a profile, and the reset after a check whose `# resets-home:` line names its mode (RUY-1835).
function Invoke-GotoHome([string]$Why, [string]$LogFile) {
    Write-Host "== vm-goto.ps1 home ($Why)"
    $gotoOut = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "vm-goto.ps1") home *>&1 | ForEach-Object { "$_" }
    $gotoCode = $LASTEXITCODE
    $gotoOut | Set-Content -Encoding UTF8 (Join-Path $outDir $LogFile)
    if ($gotoCode -ne 0) { $lines.Add("FAIL vm-goto.ps1 home (exit $gotoCode): $(Keyline $gotoOut)"); $script:failed++ }
    else { $lines.Add("PASS vm-goto.ps1 home ($Why)") }
}
$monitor = { param($commands) Send-StickMonitor $commands }
$guestStep = {
    param($step)
    $res = & ssh @o -p 2222 root@127.0.0.1 "bash /root/vm-storage-check.sh $step" 2>&1 | ForEach-Object { "$_" }
    return @{ code = [int]$LASTEXITCODE; out = @($res) }
}
foreach ($c in $Checks) {
    if (-not $signedIn -and -not (Get-CheckNeedsNoProfile $c $PSScriptRoot)) {
        $signedIn = $true
        if ($needsProfile) { Invoke-GotoHome "a signed-in profile for the checks that declare '# needs: profile'" "vm-goto-home.log" }
    }
    $parts = @($c -split "\s+" | Where-Object { $_ })
    $script = $parts[0]
    $rest = @($parts | Select-Object -Skip 1)
    $name = ($script -replace "^vm-", "" -replace "\.(sh|ps1)$", "") + $(if ($rest) { " " + ($rest -join " ") } else { "" })
    $logName = (($script -replace "\.(sh|ps1)$", "") + $(if ($rest) { "-" + ($rest -join "-") } else { "" })) -replace "[^\w.-]", ""
    $log = Join-Path $outDir "$logName.log"
    $path = Join-Path $PSScriptRoot $script
    $isSh = $script.EndsWith(".sh")
    # A mode must be in the script's `# modes:` line; the .play checks need the sample and ruya-pack
    # (vm-queue-lib.ps1, RUY-860).
    $skip = Get-CheckSkip $c $PSScriptRoot $Repo
    if ($skip) { $lines.Add("SKIPPED $name : $skip"); continue }
    # The stick (RUY-1762, Get-QueueStickAction): attached once, before the first check that declares `# needs: stick`;
    # taken off before vm-storage-check.ps1, which attaches sticks of its own and expects none.
    $stickAction = Get-QueueStickAction $c $PSScriptRoot $stickUp $stickFailed
    if ($stickAction -eq "detach") {
        try { Stop-QueueStick $monitor; [void](& $guestStep "gone") } catch { Write-Host "NOTE the stick could not be detached: $_" -ForegroundColor Yellow }
        $stickUp = $false
    }
    if ($stickAction -eq "attach") {
        Write-Host "== a formatted USB stick (the checks that declare '# needs: stick')"
        $stickLog = New-Object System.Collections.Generic.List[string]
        try { $stickFail = Start-QueueStick $stickImage $guestStep $monitor $stickLog }
        catch {
            $stickFail = "exception: $_"
            try { Stop-QueueStick $monitor } catch { }
        }
        $stickLog | Set-Content -Encoding UTF8 (Join-Path $outDir "stick.log")
        if ($stickFail) { $stickFailed = $true; $stickAction = "refuse"; $lines.Add("FAIL stick: $stickFail"); $failed++ }
        else { $stickUp = $true; $lines.Add("PASS stick (a formatted exFAT stick, Devices1 lists it mounted)") }
    }
    if ($stickAction -eq "refuse") {
        # one attempt: a check that needs the stick is not run without it (it would only SKIP), and says why
        $lines.Add("FAIL $name : not run, it needs the USB stick (see the FAIL stick line)")
        $failed++
        continue
    }
    $ts = Get-Date
    Write-Host "== $name"
    if ($isSh) {
        $out = & ssh @o -p 2222 root@127.0.0.1 "bash /root/$script $($rest -join ' ')" 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } elseif ($script -eq "vm-reboot-check.ps1") {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $path -Disk $workDisk @rest *>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } else {
        # vm-storage-check.ps1 has no mode: it runs all its steps (scan is one of them).
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $path *>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    }
    $out | Set-Content -Encoding UTF8 $log
    $dt = [int]((Get-Date) - $ts).TotalSeconds
    $res = Get-CheckResult $code
    if ($res -eq "FAIL") { $failed++ }
    if ($res -eq "SKIPPED") { $lines.Add("SKIPPED $name (${dt}s, exit ${code}: not run): $(Keyline $out)") }
    else { $lines.Add("$res $name (${dt}s, exit $code): $(Keyline $out)") }
    # A step the check skipped itself inside a PASS (`SKIP: ...`, exit stays 0) is a line of its own: the summary keeps
    # every line that does not start with PASS, so it survives the 15-line cut (RUY-1762).
    if ($res -eq "PASS") {
        $inner = @(Get-InnerSkips $out)
        if ($inner) {
            $first = $inner[0]
            if ($first.Length -gt 110) { $first = $first.Substring(0, 110) }
            $lines.Add("SKIP-INSIDE $name : $($inner.Count) step(s) did not run, the check still passed: $first")
        }
    }
    # A check whose mode can leave a Hub open over Home (`# resets-home:`, RUY-1835): the console is reset whatever the
    # check said (a failed one is the likelier to have left it), so the next check does not meet the Hub.
    if (Get-CheckResetsHome $c $PSScriptRoot) { Invoke-GotoHome "the console back at Home after $name, which declares '# resets-home'" "vm-goto-home-$logName.log" }
}

# ---- finish
if ($stickUp) { try { Stop-QueueStick $monitor } catch { Write-Host "NOTE the stick could not be detached: $_" -ForegroundColor Yellow } }
Stop-Vm
Remove-Item $stickImage -ErrorAction SilentlyContinue
$tot = [int]((Get-Date) - $t0).TotalMinutes
$all = $lines.Count
if ($all -gt 14) {
    # Too many for 15 lines: keep every FAIL and SKIPPED line and count the passes, so a long queue
    # never hides a result (lead-22: a 30-check queue showed only its first 13).
    $notPass = @($lines | Where-Object { $_ -notmatch '^PASS ' })
    $passCount = $all - $notPass.Count
    $kept = @($notPass | Select-Object -First 13)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("PASS $passCount of $all (each in its log)")
    foreach ($l in $kept) { $lines.Add($l) }
    if ($notPass.Count -gt 13) { $lines.Add("... and $($notPass.Count - 13) more FAIL/SKIPPED lines: see the logs") }
}
$lines.Add("QUEUE $(if ($failed) { 'FAILED' } else { 'OK' }) in $tot min; logs: output\vm-queue")
Write-Summary
exit $(if ($failed) { 1 } else { 0 })
