# App table lint (RUY-1050, ADR-043): per-app launch behaviour lives in one table,
# image\rootfs\usr\share\ruyaos\apps\<flatpak-id>.conf (read by services\ruya-session\src\apps.rs).
# The two files it replaced, `app-args` and `x11-apps`, must not come back: nothing in the code,
# the image or the scripts may name them. A new per-app behaviour is a key in the table.
# Docs are not scanned (the ADR and the archive name them to say they are gone).
# -SelfTest proves a hit and a clean tree on a temporary tree.
#
#   .\scripts\lint-app-table.ps1 [-SelfTest]
# Exit code 0 = fine, 1 = findings.
param([switch]$SelfTest, [string]$Root = "")
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")
$Repo = Split-Path -Parent $PSScriptRoot
if (-not $Root) { $Root = $Repo }
$Pattern = '\b(app-args|x11-apps)\b'
$Skip = '[\\/](target|build|build-win|node_modules|\.git)[\\/]'

function Find-OldTableNames([string]$root) {
    $hits = New-Object System.Collections.Generic.List[string]
    $read = 0
    foreach ($dir in "services", "shell", "image", "scripts", ".github", "api") {
        $path = Join-Path $root $dir
        # A build may take a file away while the tree is listed (SilentlyContinue); the folder itself has to be there.
        # -Force: PowerShell on Linux calls .github hidden and does not find it without.
        foreach ($f in Get-ChildItem -LiteralPath (Get-Item -LiteralPath $path -Force).FullName -Recurse -File -Force -ErrorAction SilentlyContinue) {
            if ($f.FullName -match $Skip) { continue }
            $read++
            if ($f.Name -eq "lint-app-table.ps1") { continue }
            if ($f.Length -gt 2MB) { continue }
            $n = 0
            foreach ($line in [IO.File]::ReadLines($f.FullName)) {
                $n++
                if ($line -match $Pattern) {
                    $rel = $f.FullName.Substring($root.Length).TrimStart('\')
                    $hits.Add(("{0}:{1}: {2}" -f $rel, $n, $line.Trim()))
                }
            }
        }
    }
    Assert-Read $read "files under $root"
    return $hits
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-apps-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force (Join-Path $tmp "services\x\src"), (Join-Path $tmp "image\rootfs\usr\share\ruyaos\apps") | Out-Null
    foreach ($dir in "shell", "scripts", ".github", "api") { New-Item -ItemType Directory -Force (Join-Path $tmp $dir) | Out-Null }
    try {
        [IO.File]::WriteAllLines((Join-Path $tmp "services\x\src\lib.rs"), @('const A: &str = "/usr/share/ruyaos/app-args";', 'const B: &str = "x11-apps";', 'const C: &str = "app-argsX";'))
        [IO.File]::WriteAllLines((Join-Path $tmp "image\rootfs\usr\share\ruyaos\apps\a.conf"), @("[App]", "args=-a"))
        # .github is hidden on Linux; made hidden here too, so that Windows tests the same.
        $hidden = Join-Path $tmp ".github"
        [IO.File]::WriteAllLines((Join-Path $hidden "ci.yml"), @("run: cat app-args"))
        [IO.File]::SetAttributes($hidden, [IO.FileAttributes]"Directory, Hidden")
        $hits = @(Find-OldTableNames $tmp)
        $ok = ($hits.Count -eq 3)
        Write-Host ("    self-test hits (app-args, x11-apps, a hidden .github; not a longer word): {0} ({1} hits, want 3)" -f $(if ($ok) { "ok" } else { "WRONG" }), $hits.Count)
        if (-not $ok) { exit 1 }
        exit 0
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

$hits = @(Find-OldTableNames $Root)
if ($hits.Count -gt 0) {
    foreach ($h in $hits) { Write-Host "    $h" -ForegroundColor Yellow }
    Write-Host "    app-args and x11-apps are gone (ADR-043): a per-app behaviour is a key in image/rootfs/usr/share/ruyaos/apps/<flatpak-id>.conf (services/ruya-session/src/apps.rs)" -ForegroundColor Yellow
    exit 1
}
Write-Host "    app table lint: ok"
exit 0
