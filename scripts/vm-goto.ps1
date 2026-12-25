# Takes a running VM (smoke-test.ps1 -Work -Keep, monitor on 127.0.0.1:4444, SSH on 2222) past the
# first-boot wizard to a named page and saves a screenshot of it (T-141).
#   .\scripts\vm-goto.ps1 settings-network       # -> output\vm-shots\settings-network.png
# Targets: home, settings-myprofile, settings-profiles, settings-network, settings-audio, settings-system, store.
#
# Fixed wizard answers: English, profile "Player One" (admin), PIN 1234. With a profile already
# on the disk the wizard is skipped: the shell is locked and restarted (systemctl restart
# ruya-compositor@tty1), so it always starts at the profile picker, which is then signed in with
# the same PIN (the first profile listed).
#
# Why not "wait until the screen stops changing": the backdrop drifts all the time (about 7 %
# of the pixels change per second), so a screen is never still. Instead each key is followed by
# -SettleMs (the software-rendered shell lags the keys), and the steps that matter are checked
# in the guest over SSH: the Profiles service must list a profile after the wizard, and its
# ActiveProfile must be set after the sign-in. A step that does not show its evidence in time
# fails with its name.
#
# Every Accept is pressed only while the focus is on the item it is for (RUY-2308): the shell is restarted with Qt's focus
# log (scripts/vm_walk.py, through vm-inject-key.py in the guest), and a step that finds the focus elsewhere stops with
# "VM-GOTO NOT RUN" (exit 2) and the item's name. A page is opened with RB until the shell says it opened, a Settings
# category is walked to by its name. The log stays on until the shell's next restart. Sound and look are compared with
# the start (vm_console_state.py; the profile and the apps are what this script is for).
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Mandatory, Position = 0)][string]$Target,
    [int]$Port = 4444,
    [int]$SshPort = 2222,
    [int]$SettleMs = 2500,
    [int]$StepTimeoutSec = 90
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "vm-lib.ps1")

$Pin = "1234"
$AdminName = "Player One"
$Key = Join-Path $env:USERPROFILE ".ssh\ruyaos_dev"
$Svc = "org.ruyaos.Profiles1"
$Path = "/org/ruyaos/Profiles1"

# Target -> the steps from Home (vm_walk.py).
$targets = @{
    "home"              = @()
    "store"             = @("page=store")
    "settings-myprofile" = @("page=settings", "to=category_myprofile")
    "settings-profiles" = @("page=settings", "to=category_profiles")
    "settings-network"  = @("page=settings", "to=category_network")
    "settings-audio"    = @("page=settings", "to=category_audio")
    "settings-system"   = @("page=settings", "to=category_system")
}
if (-not $targets.ContainsKey($Target)) {
    throw "vm-goto: unknown target '$Target'. Known: $(($targets.Keys | Sort-Object) -join ', ')"
}

# Scratch known_hosts (see vm-reboot-check.ps1): each fresh disk has a new host key.
$SshOptions = @("-i", $Key, "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "StrictHostKeyChecking=no",
    "-o", "UserKnownHostsFile=$(Join-Path (Split-Path -Parent $PSScriptRoot) 'output\vm-known_hosts')", "-o", "LogLevel=ERROR")
function Invoke-Guest {
    param([Parameter(Mandatory)][string]$Command)
    $out = & ssh @SshOptions -p $SshPort root@127.0.0.1 $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw "vm-goto: SSH to the VM failed ($Command): $out" }
    return ($out | Out-String)
}

function Stop-NotRun([string]$Why) {
    Write-Host "VM-GOTO NOT RUN: $Why" -ForegroundColor Red
    exit 2
}

# Steps of vm_walk.py in the guest; NOT RUN when the focus is not where they expect it.
function Invoke-Walk {
    param([Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][string[]]$Walk)
    $quoted = ($Walk | ForEach-Object { "'$_'" }) -join " "
    $out = & ssh @SshOptions -p $SshPort root@127.0.0.1 "python3 /root/vm-inject-key.py $quoted" 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { Stop-NotRun "step '$Step': $($out -join ' ')" }
}

function Get-ProfileCount {
    $o = Invoke-Guest "busctl --system call $Svc $Path $Svc ListProfiles"
    return ([regex]::Matches($o, '"p\d+"')).Count
}

function Get-ActiveProfile {
    $o = Invoke-Guest "busctl --system get-property $Svc $Path $Svc ActiveProfile"
    if ($o -match '"(p\d+)"') { return $Matches[1] }
    return ""
}

function Wait-Until {
    param([Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][scriptblock]$Done)
    $deadline = (Get-Date).AddSeconds($StepTimeoutSec)
    while (-not (& $Done)) {
        if ((Get-Date) -gt $deadline) { throw "vm-goto: step '$Step' did not show its result within $StepTimeoutSec s" }
        Start-Sleep -Seconds 2
    }
}

# Share of the screen that is not black: a shell that has drawn is well above zero.
function Get-Lit {
    $ppm = Join-Path $env:TEMP "ruya-vm-goto.ppm"
    Remove-Item $ppm -ErrorAction SilentlyContinue
    [void](Send-VmMonitor -Port $Port -Command ("screendump " + ($ppm -replace '\\', '/')))
    $deadline = (Get-Date).AddSeconds(10)
    while (-not (Test-Path $ppm) -or (Get-Item $ppm).Length -lt 100) {
        if ((Get-Date) -gt $deadline) { throw "vm-goto: QEMU did not write a screendump" }
        Start-Sleep -Milliseconds 200
    }
    Start-Sleep -Milliseconds 300
    $bytes = [System.IO.File]::ReadAllBytes($ppm)
    Remove-Item $ppm -ErrorAction SilentlyContinue
    $lit = 0; $n = 0
    for ($i = 20; $i -lt $bytes.Length; $i += 97) { $n++; if ($bytes[$i] -gt 24) { $lit++ } }
    return $lit / $n
}

# Waits until the shell has drawn. A VM left alone for 10 minutes shows the screen saver (a
# small clock on black) and after 30 the screen is off ("Display output is not active"): both
# read as dark here, and the first key then only wakes the shell (KeyRouter eats it, T-202), so a
# wizard walked from there would lose its first key (RUY-459). While the screen stays dark,
# Right Shift is pressed every few seconds: eaten while the screen is covered, used by no page.
function Wait-Lit {
    param([Parameter(Mandatory)][string]$Step)
    $deadline = (Get-Date).AddSeconds($StepTimeoutSec)
    $darkSince = Get-Date
    while ((Get-Lit) -le 0.02) {
        if ((Get-Date) -gt $deadline) { throw "vm-goto: step '$Step' did not show its result within $StepTimeoutSec s" }
        if (((Get-Date) - $darkSince).TotalSeconds -ge 6) {
            Write-Host "vm-goto: the screen is dark (saver, display off or still starting): pressing shift to wake it"
            & (Join-Path $PSScriptRoot "vm-keys.ps1") shift_r -Port $Port | Out-Null
            $darkSince = Get-Date
        }
        Start-Sleep -Seconds 2
    }
}

# One Accept (the keyboard's Enter; kp_enter on the PIN pad), after $Text if given: only with the focus on $On.
function Send-Accept {
    param([Parameter(Mandatory)][string]$Step, [Parameter(Mandatory)][string]$On, [string]$Text, [string]$Key = "ret")
    $keyScript = Join-Path $PSScriptRoot "vm-keys.ps1"
    Invoke-Walk $Step @("focus=$On")
    if ($Text) {
        & $keyScript -Text $Text -DelayMs 400 -Port $Port | Out-Null
        Start-Sleep -Milliseconds $SettleMs
        Invoke-Walk $Step @("focus=$On")
    }
    & $keyScript $Key -DelayMs 400 -Port $Port | Out-Null
    Start-Sleep -Milliseconds $SettleMs
}

# Fails within seconds when the VM is not there.
try { $status = Send-VmMonitor -Port $Port -Command "info status" -TimeoutSec 5 }
catch { throw "vm-goto: no VM on the QEMU monitor 127.0.0.1:${Port}. Start it with .\scripts\smoke-test.ps1 -Work -Keep. ($_)" }
# A guest that suspended (a VM started without vm-no-suspend.cred) shows its last frame and takes
# no key and no SSH; WHPX cannot resume it (RUY-459).
if ("$status" -notmatch 'VM status: running') {
    throw "vm-goto: the VM is not running ($((("$status" -split "`n") | Where-Object { $_ -match 'VM status' }) -join ' ')). A suspended WHPX guest does not come back: boot a fresh one with smoke-test.ps1."
}
if (-not (Test-Path $Key)) { throw "vm-goto: SSH key $Key not found" }

$helpers = @((Join-Path $PSScriptRoot "vm-inject-key.py"), (Join-Path $PSScriptRoot "vm_walk.py"),
    (Join-Path $PSScriptRoot "vm_uinput_trust.py"), (Join-Path $PSScriptRoot "vm_console_state.py"))
& scp @SshOptions -P $SshPort @helpers "root@127.0.0.1:/root/" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "vm-goto: the key walker could not be copied to the VM" }
$Found = "/run/ruya-vm-goto.json"
[void](Invoke-Guest "python3 /root/vm_console_state.py save $Found")

$walked = $false
try {
    $count = Get-ProfileCount
    if ($count -gt 0) {
        Write-Host "vm-goto: $count profile(s) found, starting from the picker"
        [void](Invoke-Guest "busctl --system call $Svc $Path $Svc Lock")
    }
    # The restart (a console that was left anywhere starts at the wizard or the picker) with the focus log on.
    $out = & ssh @SshOptions -p $SshPort root@127.0.0.1 "python3 /root/vm-inject-key.py --focus-log on" 2>&1
    if ($LASTEXITCODE -ne 0) { Stop-NotRun "the shell's focus log: $out" }
    Wait-Lit "shell shown"
    Start-Sleep -Milliseconds $SettleMs

    if ($count -eq 0) {
        Write-Host "vm-goto: no profile yet, running the wizard"
        Send-Accept "welcome" "keySink"
        Send-Accept "language: English" "setupLanguageRow"
        Send-Accept "region" "setupZoneRegion_.*"                 # where are you (T-213)
        Send-Accept "city" "setupZoneCity_.*"
        Send-Accept "network" "keySink"
        Send-Accept "name row" "setupNameRow"                     # opens the keyboard
        Send-Accept "name" "setupNameEntry" -Text $AdminName
        Send-Accept "choose a PIN and finish" "setupCreateRow"
        Send-Accept "PIN" "keyCell" -Text $Pin -Key "kp_enter"
        Send-Accept "PIN again" "keyCell" -Text $Pin -Key "kp_enter"
        Wait-Until "create profile" { (Get-ProfileCount) -gt 0 }
        Start-Sleep -Milliseconds $SettleMs
        Send-Accept "all set" "keySink"                           # -> the picker
    }

    # Picker -> PIN pad -> home.
    Send-Accept "picker" "ProfileCard"
    Send-Accept "PIN pad" "keyCell" -Text $Pin -Key "kp_enter"
    Wait-Until "sign in" { (Get-ActiveProfile) -ne "" }
    Start-Sleep -Milliseconds $SettleMs

    if ($targets[$Target]) { Invoke-Walk $Target $targets[$Target] }
    & (Join-Path $PSScriptRoot "vm-screenshot.ps1") $Target -Port $Port
    $walked = $true
} finally {
    $back = & ssh @SshOptions -p $SshPort root@127.0.0.1 "python3 /root/vm_console_state.py restore $Found --ignore profile,apps" 2>&1
    $same = $LASTEXITCODE -eq 0
    if (-not $same -or -not $walked) { Write-Host ($back | Out-String).Trim() }
}
if (-not $same) { Write-Host "VM-GOTO FAIL: the console is not as it was found" -ForegroundColor Red; exit 1 }
