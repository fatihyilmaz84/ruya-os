# Drives scripts/vm-storage-check.sh (T-174, Devices1.Storage over udisks2) in a running VM and
# hot-plugs a USB stick through the QEMU monitor (device_add usb-storage). Start the VM first:
#   .\scripts\smoke-test.ps1 -Keep            (monitor on 127.0.0.1:4444, SSH on 2222, a qemu-xhci controller)
#   .\scripts\vm-storage-check.ps1
# Steps: baseline (no stick), attach a blank 64 MiB image, format it exFAT in the guest, detach it,
# start recording signals, attach it again (the hot-plug under test), then plugged, busy and eject
# checks; then (T-184) a second 96 MiB stick with three partitions, two exFAT and one ext2: every
# partition is listed with the same "drive", the ext2 one stays unmounted, one VolumeAdded per
# partition, and Eject of one partition takes the whole drive off. Finally systemd-analyze security.
# -Format (RUY-56): before that, the service formats that stick, refuses what it must, and formats a blank one. Not in the
# VM queue: the console cannot erase a drive before it has ruya-drive-format (ADR-070), so these steps fail until then.
# Exits 0 when every step passed.
[CmdletBinding(PositionalBinding = $false)]
param(
    [int]$Port = 4444,
    [int]$SshPort = 2222,
    [switch]$Format,
    [string]$Key = (Join-Path $env:USERPROFILE ".ssh\ruyaos_dev")
)
$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "vm-queue-lib.ps1")   # also vm-lib.ps1
$Repo = Split-Path -Parent $PSScriptRoot
# A scratch known_hosts (see vm-reboot-check.ps1): UserKnownHostsFile=NUL makes MSYS2's ssh write a file named NUL.
$KnownHosts = Join-Path $Repo "output\vm-known_hosts"
$ssh = @("-i", $Key, "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=$KnownHosts", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=10")

function Invoke-Guest([string]$Step) {
    Write-Host "== guest: $Step"
    & ssh @ssh -p $SshPort root@127.0.0.1 "bash /root/vm-storage-check.sh $Step" 2>&1 | ForEach-Object { Write-Host "$_" }
    return [int]$LASTEXITCODE
}

# The monitor, the image and the attach commands are the queue's (vm-queue-lib.ps1, RUY-1762): one way to hot-plug a stick.
function Send-Monitor([string[]]$Commands) { [void](Send-StickMonitor $Commands -Port $Port) }

$outDir = Join-Path $Repo "output"
New-Item -ItemType Directory -Force $outDir | Out-Null
$image = Join-Path $outDir "stick.img"
New-StickImage $image 64MB
$image2 = Join-Path $outDir "stick2.img"

& ssh @ssh -p $SshPort root@127.0.0.1 "mkdir -p /root/lib" | Out-Null
& scp @ssh -P $SshPort (Join-Path $PSScriptRoot "lib\vm-wait.sh") "root@127.0.0.1:/root/lib/" | Out-Null
& scp @ssh -P $SshPort (Join-Path $PSScriptRoot "vm-storage-check.sh") "root@127.0.0.1:/root/" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "scp failed: is the VM running (smoke-test.ps1 -Keep)?" }

$failed = @()
function Step([string]$Name) { if ((Invoke-Guest $Name) -ne 0) { $script:failed += $Name } }

Step "baseline"

Write-Host "== host: attach the blank stick"
Send-Monitor (Get-StickAttachCommands $image "stick" "stick0")
Step "format"

Write-Host "== host: detach it again"
Send-Monitor (Get-StickDetachCommands "stick")
Step "gone"

Step "watch"
Write-Host "== host: hot-plug the formatted stick"
# device_del takes the legacy drive with it: define it again (the image keeps what was formatted).
Send-Monitor (Get-StickAttachCommands $image "stick" "stick0")
Step "plugged"
Step "scan"
Step "busy"
Step "eject"

# T-184: a stick with three partitions (two exFAT, one ext2 the service does not mount). The first
# stick is detached first (QEMU keeps the device after the guest powered it off).
Write-Host "== host: detach the first stick, attach a blank second one"
Send-Monitor (Get-StickDetachCommands "stick")
Step "gone"
New-StickImage $image2 96MB
Send-Monitor (Get-StickAttachCommands $image2 "stick2" "stick1")
Step "mformat"

Write-Host "== host: detach it again"
Send-Monitor (Get-StickDetachCommands "stick2")
Step "gone"
Step "watch"
Write-Host "== host: hot-plug the partitioned stick"
Send-Monitor (Get-StickAttachCommands $image2 "stick2" "stick1")
Step "mplugged"
Step "meject"

# RUY-56: the service formats the stick with three partitions, refuses what it must, and formats a blank one.
if ($Format) {
    Write-Host "== host: detach the partitioned stick and hot-plug it again"
    Send-Monitor (Get-StickDetachCommands "stick2")
    Step "gone"
    Send-Monitor (Get-StickAttachCommands $image2 "stick2" "stick1")
    Step "fmtservice"
    Step "fmtrefuse"
    Write-Host "== host: detach it, attach a blank one"
    Send-Monitor (Get-StickDetachCommands "stick2")
    Step "gone"
    New-StickImage $image 64MB
    Send-Monitor (Get-StickAttachCommands $image "stick" "stick0")
    Step "fmtservice"
}

Step "security"

Write-Host "== host: clean up"
try { Send-Monitor (Get-StickDetachCommands "stick") } catch { }
try { Send-Monitor (Get-StickDetachCommands "stick2") } catch { }
Remove-Item $image -ErrorAction SilentlyContinue
Remove-Item $image2 -ErrorAction SilentlyContinue

if ($failed.Count -eq 0) { Write-Host "STORAGE CHECKS PASSED"; exit 0 }
Write-Host "STORAGE CHECKS FAILED: $($failed -join ', ')"
exit 1
