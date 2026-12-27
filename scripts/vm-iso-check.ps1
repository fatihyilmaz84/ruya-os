# Lead-run VM check (T-178): install the installer ISO onto a blank scratch disk in QEMU, boot the
# installed disk and require that it reaches the shell and greenboot's success with no manual step.
#   .\scripts\vm-iso-check.ps1 [-Iso output\bootiso\install.iso] [-Disk output\iso-test.qcow2]
#                              [-InstallTimeoutSec 1800] [-BootTimeoutSec 900] [-KeepDisk] [-ThreeDisks]
# Steps: 1. blank 128G (sparse) qcow2  2. QEMU boots the ISO; the installer asks about the one disk (RUY-2404),
# the check answers Enter, which must ask again, then types YES through the QEMU monitor (picture:
# output\iso-disk-confirm.ppm), and the installer erases the disk (the serial log ends with "Install finished" and -no-reboot makes QEMU exit)  3. smoke-test.ps1
# -Disk ... -Persistent -Keep must print RUYA_BOOT_OK  4. over SSH: default.target, greenboot's
# health check, the version. The scratch disk is deleted at the end, also on failure (-KeepDisk keeps it).
# Takes about 10 minutes; not part of dev.ps1 test. Needs image/bib/config.toml's SSH key
# (%USERPROFILE%\.ssh\ruyaos_dev) in the ISO, as for every VM check. Exits 0 when everything holds.
#
# -ThreeDisks (RUY-2404): the computer has three drives and the installer is a USB stick. Two of the
# drives (output\iso-test-other1.qcow2 and -other2) hold a partition with a pattern. The check reads the
# installer's "RUYA_DISK" lines on the serial port and types through the QEMU monitor: it requires
# exactly these three drives in the list (not the stick), goes back once from the
# confirmation, then chooses the middle drive and types YES. The two other drive files must have the
# same SHA-256 before and after, and the chosen one must boot alone. The first and the middle drive
# have the same serial number, so udev gives both the same by-id name and the installer has to name
# the chosen one by its port. The drives pass discards on (discard=unmap), so a discard of a drive
# nobody chose changes its file too. Screenshots of the list and the
# confirmation: output\iso-disk-list.ppm and output\iso-disk-confirm.ppm.
param(
    [string]$Iso = "output\bootiso\install.iso",
    [string]$Disk = "output\iso-test.qcow2",
    [int]$InstallTimeoutSec = 1800,
    [int]$BootTimeoutSec = 900,
    # Larger than Anaconda's 70 GiB root cap on purpose: the check proves / uses the whole disk.
    [int]$DiskGiB = 128,
    [string]$QemuDir = "C:\Program Files\qemu",
    [string]$Key = (Join-Path $env:USERPROFILE ".ssh\ruyaos_dev"),
    [switch]$KeepDisk,
    [switch]$ThreeDisks
)
$ErrorActionPreference = "Continue"
$Repo = Split-Path -Parent $PSScriptRoot
Set-Location $Repo

# T-193: the script deletes the scratch disk first and at the end, so -Disk must be a file strictly
# inside <repo>\output\. A relative path is taken from the repository root, an absolute one as it is
# (Join-Path would glue it to the root); ".." parts are resolved before the comparison.
function Resolve-ScratchDisk([string]$Path, [string]$Root) {
    $full = if ([System.IO.Path]::IsPathRooted($Path)) { [System.IO.Path]::GetFullPath($Path) } else { [System.IO.Path]::GetFullPath((Join-Path $Root $Path)) }
    $outDir = [System.IO.Path]::GetFullPath((Join-Path $Root "output")).TrimEnd('\') + '\'
    if (-not $full.StartsWith($outDir, [System.StringComparison]::OrdinalIgnoreCase) -or $full.Length -le $outDir.Length) {
        throw "refusing -Disk '$Path' (resolves to $full): it is deleted before and after the check, so it must be a file inside $outDir"
    }
    # T-296: the development disks live inside output\ too, and the check wipes its target.
    foreach ($dev in "qcow2\disk.qcow2", "qcow2\work.qcow2") {
        if ($full -ieq (Join-Path $outDir $dev)) {
            throw "refusing -Disk '$Path' (resolves to $full): that is a development disk (output\$dev), and this check erases its disk; use a scratch file such as output\iso-test.qcow2"
        }
    }
    return $full
}
$diskFull = Resolve-ScratchDisk $Disk $Repo
$others = @()
if ($ThreeDisks) { $others = @("output\iso-test-other1.qcow2", "output\iso-test-other2.qcow2" | ForEach-Object { Resolve-ScratchDisk $_ $Repo }) }

$qemu = Join-Path $QemuDir "qemu-system-x86_64.exe"
$qemuImg = Join-Path $QemuDir "qemu-img.exe"
$ovmf = Join-Path $QemuDir "share\edk2-x86_64-code.fd"
foreach ($f in $qemu, $qemuImg, $ovmf, $Iso, $Key) { if (-not (Test-Path $f)) { throw "missing: $f" } }
$isoFull = (Resolve-Path $Iso).Path
$installLog = Join-Path $Repo "output\iso-install-serial.log"
$KnownHosts = Join-Path $Repo "output\vm-known_hosts"
$ssh = @("-i", $Key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=$KnownHosts", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=5", "-p", "2222")

function Stop-Qemu { Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Seconds 2 }

if (Get-Process qemu-system-x86_64 -ErrorAction SilentlyContinue) { throw "a QEMU is already running; stop it first (one VM at a time)" }

# A drive somebody would miss: an MBR with one partition of the given type, a pattern at its start.
function New-OtherDisk([string]$Path, [byte]$PartitionType) {
    $raw = "$Path.raw"
    $bytes = New-Object byte[] (64MB)
    $bytes[446 + 4] = $PartitionType
    [BitConverter]::GetBytes([uint32]2048).CopyTo($bytes, 446 + 8)
    [BitConverter]::GetBytes([uint32]100000).CopyTo($bytes, 446 + 12)
    $bytes[510] = 0x55; $bytes[511] = 0xAA
    for ($i = 1MB; $i -lt 1MB + 64KB; $i++) { $bytes[$i] = ($i % 251) }
    [IO.File]::WriteAllBytes($raw, $bytes)
    Remove-Item $Path -ErrorAction SilentlyContinue
    & $qemuImg convert -f raw -O qcow2 $raw $Path
    & $qemuImg resize -f qcow2 $Path 64G | Out-Null
    Remove-Item $raw
    if (-not (Test-Path $Path)) { throw "could not create $Path" }
}

function Get-DiskHashes { @($others | ForEach-Object { (Get-FileHash -Algorithm SHA256 $_).Hash }) }

function Send-Monitor([string[]]$Commands) {
    $client = New-Object System.Net.Sockets.TcpClient("127.0.0.1", 4445)
    try {
        $stream = $client.GetStream()
        foreach ($command in $Commands) {
            $line = [Text.Encoding]::ASCII.GetBytes("$command`n")
            $stream.Write($line, 0, $line.Length)
            Start-Sleep -Milliseconds 400
        }
    } finally { $client.Close() }
}

# Waits for the Nth "RUYA_DISK <word> ..." line and returns what follows the word. A stop ends the
# check at once.
function Wait-DiskLine($Vm, [string]$Word, [int]$Count) {
    $deadline = (Get-Date).AddSeconds(900)
    while ((Get-Date) -lt $deadline -and -not $Vm.HasExited) {
        $t = Get-Content $installLog -Raw -ErrorAction SilentlyContinue
        if ($t -match "RUYA_DISK stop[^\r\n]*") { throw "the installer stopped: $($Matches[0])" }
        $found = @([regex]::Matches("$t", "RUYA_DISK $Word ([^\r\n]*)[\r\n]"))
        if ($found.Count -ge $Count) { Start-Sleep -Seconds 1; return $found[$Count - 1].Groups[1].Value.Trim() }
        Start-Sleep -Seconds 2
    }
    throw "no line 'RUYA_DISK $Word' number $Count in $installLog"
}

function Send-Yes { Send-Monitor "sendkey shift-y", "sendkey shift-e", "sendkey shift-s", "sendkey ret" }
$pictures = (Join-Path $Repo "output").Replace('\', '/')

# The person at the screen of a computer with one drive: Enter, which asks again, then YES.
function Confirm-OnlyDisk($Vm) {
    $asked = Wait-DiskLine $Vm "confirm" 1
    if ($asked -ne "1 vda") { throw "the installer asked about '$asked', not about the one drive" }
    Send-Monitor "screendump $pictures/iso-disk-confirm.ppm", "sendkey ret"
    Wait-DiskLine $Vm "confirm" 2 | Out-Null
    Send-Yes
    $chosen = Wait-DiskLine $Vm "chosen" 1
    if ($chosen -ne "vda") { throw "the installer chose '$chosen', not vda" }
}

# The person at the screen: list, back from the confirmation once, then the middle drive and YES.
function Select-TargetDisk($Vm) {
    $list = Wait-DiskLine $Vm "ask" 1
    Write-Host "drives offered: $list"
    # Two drives share the serial number TWIN01, so the list is read by number.
    if ($list -ne "1=TWIN01 2=TWIN01 3=OTHER2") { throw "the list must hold the three drives and not the stick: $list" }
    $number = "2"
    Send-Monitor "screendump $pictures/iso-disk-list.ppm", "sendkey $number", "sendkey ret"
    Wait-DiskLine $Vm "confirm" 1 | Out-Null
    Send-Monitor "screendump $pictures/iso-disk-confirm.ppm", "sendkey ret"
    Wait-DiskLine $Vm "ask" 2 | Out-Null
    Send-Monitor "sendkey $number", "sendkey ret"
    Wait-DiskLine $Vm "confirm" 2 | Out-Null
    Send-Yes
    $chosen = Wait-DiskLine $Vm "chosen" 1
    if ($chosen -ne "TWIN01") { throw "the installer chose '$chosen', not TWIN01" }
}

$report = [ordered]@{}
$ok = $false
try {
    # 1. blank disk (sparse; the ISO's kickstart partitions it)
    Remove-Item $diskFull, $installLog -ErrorAction SilentlyContinue
    & $qemuImg create -f qcow2 $diskFull ${DiskGiB}G | Out-Null
    if (-not (Test-Path $diskFull)) { throw "could not create $diskFull" }
    if ($ThreeDisks) {
        New-OtherDisk $others[0] 0x07
        New-OtherDisk $others[1] 0x83
        $before = Get-DiskHashes
    }

    # 2. install. The disk is blank, so UEFI falls through to the ISO. No port forward: the install needs
    # no network. The monitor is for typing; QEMU has exited before smoke-test.ps1 takes its ports.
    if ($ThreeDisks) {
        # The stick first in the boot order; the chosen drive between the two others.
        $media = @("-device", "qemu-xhci",
            "-drive", "file=$isoFull,if=none,id=stick,format=raw,readonly=on",
            "-device", "usb-storage,drive=stick,removable=on,bootindex=0")
        $number = 0
        # The middle drive is the one that is chosen; the first has its serial number.
        foreach ($d in @($others[0], "RUYA-TWIN01"), @($diskFull, "RUYA-TWIN01"), @($others[1], "RUYA-OTHER2")) {
            $number++
            $media += "-drive", "file=$($d[0]),if=none,id=d$number,format=qcow2,discard=unmap", "-device", "virtio-blk-pci,drive=d$number,serial=$($d[1])"
        }
    } else {
        $media = @("-drive", "file=$diskFull,if=virtio,format=qcow2", "-drive", "file=$isoFull,media=cdrom,readonly=on", "-device", "qemu-xhci")
    }
    $media += "-monitor", "tcp:127.0.0.1:4445,server,nowait"
    $args1 = @(
        "-machine", "q35", "-accel", "whpx,kernel-irqchip=off", "-cpu", "max", "-smp", "4", "-m", "4096",
        "-drive", "if=pflash,format=raw,readonly=on,file=$ovmf") + $media + @(
        "-device", "virtio-vga", "-display", "none",
        "-device", "usb-kbd",
        "-nic", "user,model=virtio-net-pci",
        "-serial", "file:$installLog",
        "-no-reboot"
    ) | ForEach-Object { if ($_ -match ' ') { '"' + $_ + '"' } else { $_ } }
    $vm = Start-Process -FilePath $qemu -ArgumentList $args1 -PassThru -WindowStyle Hidden
    Write-Host "installing: QEMU pid $($vm.Id), up to $InstallTimeoutSec s ($installLog)"
    $start = Get-Date
    if ($ThreeDisks) { Select-TargetDisk $vm } else { Confirm-OnlyDisk $vm }
    $deadline = $start.AddSeconds($InstallTimeoutSec)
    $finished = $false
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $installLog) {
            $t = Get-Content $installLog -Raw -ErrorAction SilentlyContinue
            if ($t -match "Install finished") { $finished = $true }
        }
        if ($vm.HasExited) { break }
        if ($finished) { $vm.WaitForExit(60000) | Out-Null; break }
        Start-Sleep -Seconds 5
    }
    $report["install"] = if ($finished) { "Install finished after {0:N0} s" -f ((Get-Date) - $start).TotalSeconds } else { "NO 'Install finished' within $InstallTimeoutSec s (qemu exited: $($vm.HasExited))" }
    Stop-Qemu
    Write-Host $report["install"]
    if (-not $finished) { throw "install did not finish; see $installLog" }

    if ($ThreeDisks) {
        $same = ((Get-DiskHashes) -join " ") -eq ($before -join " ")
        $report["others"] = if ($same) { "both other drives unchanged (SHA-256)" } else { "A DRIVE NOBODY CHOSE WAS WRITTEN TO" }
        Write-Host $report["others"]
        if (-not $same) { throw $report["others"] }
    }

    # 3. first boot of the installed disk: persistent (the first boots write to it), VM kept for SSH.
    & (Join-Path $PSScriptRoot "smoke-test.ps1") -Disk $diskFull -Persistent -Keep -TimeoutSec $BootTimeoutSec
    $boot = $LASTEXITCODE
    $serial = Get-Content (Join-Path $Repo "output\serial.log") -Raw -ErrorAction SilentlyContinue
    $report["boot"] = if ($serial -match "RUYA_BOOT_(OK|FAIL)[^\r\n]*") { $Matches[0] } else { "no marker (exit $boot)" }
    if ($boot -ne 0) { throw "installed disk did not print RUYA_BOOT_OK: $($report['boot'])" }

    # 4. state of the installed system. Greenboot's verdict can lag the shell by a minute: poll.
    $probe = Join-Path $Repo "output\iso-probe.sh"
    $lines = @(
        'echo "default.target: $(systemctl get-default)"',
        'echo "etc default.target link: $(readlink /etc/systemd/system/default.target)"',
        'echo "version: $(cat /usr/lib/ruyaos/version)"',
        'for f in /boot/loader/entries/*.conf; do [ -e "$f" ] || { echo "boot entries: none in /boot/loader/entries"; break; }; echo "boot entry $(basename "$f"): $(sed -n "s/^title[[:space:]]*//p" "$f")"; done',
        '. /usr/lib/os-release; echo "pretty name: $PRETTY_NAME"',
        'echo "var size: $(df -B1G --output=size /var | tail -1 | tr -d " ") GiB, disk: $(lsblk -dn -o SIZE -b $(findmnt -n -o SOURCE /var | sed "s/[0-9]*$//") 2>/dev/null)"',
        'echo "greenboot-healthcheck: $(systemctl is-active greenboot-healthcheck.service)"',
        'echo "boot-complete.target: $(systemctl is-active boot-complete.target)"',
        'echo "greenboot-success.target: $(systemctl is-active greenboot-success.target)"',
        'echo "grubenv: $(grub2-editenv list 2>&1 | tr "\n" " ")"',
        'echo "bootc: $(bootc status --format humanreadable 2>&1 | head -4 | tr "\n" " ")"'
    )
    [System.IO.File]::WriteAllText($probe, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    scp -i $Key -o StrictHostKeyChecking=no -o "UserKnownHostsFile=$KnownHosts" -o LogLevel=ERROR -P 2222 $probe root@127.0.0.1:/root/iso-probe.sh 2>$null | Out-Null
    $state = ""
    $until = (Get-Date).AddSeconds(240)
    do {
        $state = (ssh @ssh root@127.0.0.1 "sh /root/iso-probe.sh" 2>$null) -join "`n"
        if ($state -match "greenboot-healthcheck: active" -and $state -match "greenboot-success.target: active") { break }
        Start-Sleep -Seconds 10
    } while ((Get-Date) -lt $until)
    Write-Host $state
    $report["state"] = $state
    $okGreenboot = ($state -match "greenboot-healthcheck: active") -and ($state -match "greenboot-success.target: active")
    $report["greenboot"] = if ($okGreenboot) { "success" } else { "NOT reported as success" }
    # The root partition must use (almost) the whole disk, not Anaconda's 70 GiB cap.
    $okSize = $false
    if ($state -match "var size: (\d+) GiB") { $okSize = ([int]$Matches[1] -ge [int]($DiskGiB * 0.85)) }
    $report["varsize"] = if ($okSize) { "uses the whole disk" } else { "TOO SMALL (expected at least 85% of $DiskGiB GiB)" }
    $ok = $okGreenboot -and $okSize
} catch {
    Write-Host "FAILED: $_"
} finally {
    Stop-Qemu
    if (-not $KeepDisk) { foreach ($d in @($diskFull) + $others) { Remove-Item $d -ErrorAction SilentlyContinue; Write-Host "deleted $d" } }
}

Write-Host ""
Write-Host "vm-iso-check: install=$($report['install']); boot=$($report['boot']); greenboot=$($report['greenboot']); root=$($report['varsize'])"
if ($ThreeDisks) { Write-Host "vm-iso-check: others=$($report['others'])" }
if ($ok) { Write-Host "ISO CHECK PASSED"; exit 0 }
Write-Host "ISO CHECK FAILED"
exit 1
