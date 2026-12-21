# Gives the disk space of an image session back (owner rule, 2026-11-03): run it after every
# image build, whether the build passed or failed, once the VM checks are done.
#   .\scripts\free-space.ps1 [-Distro FedoraLinux-44] [-KeepWork]
# In WSL it removes untagged images, drill/registry tags (localhost:5000/*) and stopped
# containers, keeps localhost/ruyaos:dev and the base images, and trims the file system. Then it
# shuts WSL down and compacts its disk file on C: (it never shrinks by itself: 7 -> 29 GB in one
# failed build, 2026-11-03). output\qcow2\work.qcow2 is deleted unless -KeepWork.
# Refuses while an image build or a disk build is still running in WSL, and (RUY-1968) while a full
# `dev.ps1 test` or a run of the VM-check fixtures is: the fixtures run in WSL (lib-bash.ps1's
# Invoke-LinuxBash) and the shutdown would kill them. It holds the full-test lock while it runs, so a
# full test waits for it, and Local\RuyaOS-wsl-compact, so any other fixture run fails at once with
# one line instead of starting a distribution the compaction breaks.
param(
    [string]$Distro = "FedoraLinux-44",
    [switch]$KeepWork,
    # dev.ps1's Test-LinuxBash only: the full-test lock's name, so it can prove the refusal on a lock of its own.
    [string]$FullTestLock = "Local\RuyaOS-fulltest"
)
$ErrorActionPreference = "Stop"
$Repo = Split-Path -Parent $PSScriptRoot

function Show-Free([string]$when) {
    $drives = Get-PSDrive C, D | ForEach-Object { "{0}: {1:N1} GB free" -f $_.Name, ($_.Free / 1GB) }
    Write-Host "$when $($drives -join ', ')"
}

. (Join-Path $PSScriptRoot "lib-host-lock.ps1")
. (Join-Path $PSScriptRoot "lib-bash.ps1")      # $LinuxBashCompactLock
$fullLock = Enter-HostLock $FullTestLock "fulltest.json" $Repo -TimeoutSec 0 -Resource "the full-test lock (a full dev.ps1 test runs; run free-space.ps1 when it has ended)"
if ($fullLock.State -ne "held") { exit 1 }
$compactLock = Enter-HostLock $LinuxBashCompactLock "wsl-compact.json" $Repo -TimeoutSec 0 -Resource "the WSL compaction lock (another free-space.ps1 runs)"
if ($compactLock.State -ne "held") { Exit-HostLock $fullLock; exit 1 }
try {
    Show-Free "Before:"

    # The WSL half is scripts/free-space-wsl.sh (exit 3 while a build runs).
    wsl -d $Distro -u root --cd $Repo -- bash scripts/free-space-wsl.sh
    if ($LASTEXITCODE -eq 3) { exit 1 }
    if ($LASTEXITCODE -ne 0) { Write-Host "WSL cleanup failed (exit $LASTEXITCODE)"; exit 1 }

    if (-not $KeepWork) {
        $workDisk = Join-Path $Repo "output\qcow2\work.qcow2"
        if (Test-Path $workDisk) { Remove-Item $workDisk -Force; Write-Host "  deleted output\qcow2\work.qcow2" }
    }

    # QEMU's -snapshot overlays (vl.XXXXXX in %TEMP%) leak when a VM check is killed or aborted: 25
    # files, 12 GiB by 2026-11-07. A running QEMU keeps its own locked, so only old unlocked ones go.
    $freed = 0
    foreach ($f in Get-ChildItem $env:TEMP -Filter "vl.*" -File -ErrorAction SilentlyContinue |
             Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-1) }) {
        $size = $f.Length
        try { Remove-Item $f.FullName -Force -ErrorAction Stop; $freed += $size } catch { }
    }
    if ($freed -gt 0) { Write-Host ("  deleted stale QEMU overlays in %TEMP%: {0:N1} GiB" -f ($freed / 1GB)) }

    # Dell oci-archives (image-chain.sh oci) pile up on F: at 2.4 GB each: 14 of them filled the drive
    # and stopped make-disk on 2026-11-13 (lead-16). Keep the newest two (the Dell's booted image and
    # its rollback); older ones are rebuilt from git when needed.
    $ociDir = "F:\RuyaOS-tmp"
    if (Test-Path $ociDir) {
        $ocis = Get-ChildItem $ociDir -Filter "ruyaos-*.oci" -File |
            Sort-Object { try { [version]($_.BaseName -replace '^ruyaos-', '' -replace '-.*$', '') } catch { [version]"0.0" } }, LastWriteTime -Descending
        foreach ($f in $ocis | Select-Object -Skip 2) {
            Remove-Item $f.FullName -Force
            Write-Host "  deleted old Dell archive F:\RuyaOS-tmp\$($f.Name)"
        }
    }

    wsl --shutdown
    Start-Sleep -Seconds 5
    wsl --manage $Distro --compact | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "wsl --manage --compact failed (exit $LASTEXITCODE)"; exit 1 }
    $vhdx = Join-Path $env:LOCALAPPDATA "wsl\$Distro\ext4.vhdx"
    if (Test-Path $vhdx) { Write-Host ("  WSL disk file: {0:N1} GB" -f ((Get-Item $vhdx).Length / 1GB)) }

    Show-Free "After:"
} finally { Exit-HostLock $compactLock; Exit-HostLock $fullLock }
