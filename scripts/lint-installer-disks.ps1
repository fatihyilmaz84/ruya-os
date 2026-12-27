# Installer drive lint (RUY-2404): the installer erases only the one drive that is chosen while it
# runs (spec 01-platform section 5.1). A static check of the sources; what the script decides is
# tested by scripts/test-installer-disks.py and the installed result by scripts/vm-iso-check.ps1.
#   - no file in image/bib or a folder below it (nor bib-iso-config.py) wipes drives it does not
#     name: every `clearpart` needs --drives= on its line, `zerombr` and `autopart` are refused, and
#     --drives= and --only-use= need a value (an empty one means every drive) without a wildcard;
#   - the installer's kickstart holds no drive command of its own: it runs the script, ends the
#     installer when the script fails, and includes the file the script writes;
#   - the script hides every other drive from Anaconda (ignoredisk --only-use);
#   - make-disk.sh builds no installer without that kickstart (bootc-image-builder also takes the
#     type `iso`, and its own kickstart erases every drive).
#
# Used by dev.ps1 (test, docs) and by the CI workflow. Windows PowerShell 5.1 and pwsh. Exit code 0 = clean.
#   .\scripts\lint-installer-disks.ps1 [-Root <repository root>] [-SelfTest]
# -SelfTest also proves that each rule refuses a copy of the sources with that mistake in it.
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$SelfTest
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

$kickstartFile = "image/bib/iso-kickstart.toml"
$scriptFile = "image/bib/installer-disks.py"
$makeDisk = "scripts/make-disk.sh"
$configBuilder = "scripts/bib-iso-config.py"

$findings = New-Object System.Collections.Generic.List[string]
function Fail([string]$msg) { $findings.Add($msg) }
# The lines that are not comments, with their numbers.
function CodeLines([string]$rel) {
    $path = Join-Path $Root $rel
    if (-not (Test-Path -LiteralPath $path)) { Fail "missing: $rel"; return }
    $number = 0
    foreach ($line in [IO.File]::ReadAllLines($path)) {
        $number++
        if ($line -notmatch '^\s*#') { [pscustomobject]@{ Number = $number; Text = $line } }
    }
}

# 1. Nothing wipes a drive it does not name. Every file counts: a kickstart can sit in any of them.
$bibRoot = Join-Path $Root "image/bib"
$bib = @(Get-ChildItem -LiteralPath $bibRoot -File -Recurse | Where-Object { $_.FullName -notmatch '[\\/]__pycache__[\\/]' } |
    ForEach-Object { "image/bib/" + $_.FullName.Substring((Get-Item -LiteralPath $bibRoot).FullName.Length + 1).Replace('\', '/') })
Assert-Read $bib.Count "bootc-image-builder configs in image/bib"
foreach ($rel in $bib + $configBuilder) {
    # pykickstart reads an empty list as "every drive". Python may join the name on: --drives=" + path.
    $value = '[A-Za-z0-9/]|["''][A-Za-z0-9/]'
    if ($rel -like "*.py") { $value += '|" \+ \w' }
    foreach ($line in @(CodeLines $rel)) {
        $where = "${rel}:$($line.Number)"
        if ($line.Text -match '\bzerombr\b') { Fail "${where}: zerombr writes to every drive Anaconda sees" }
        if ($line.Text -match '\bautopart\b') { Fail "${where}: autopart takes every drive Anaconda sees" }
        if ($line.Text -match '\bclearpart\b' -and $line.Text -notmatch '--drives=') {
            Fail "${where}: clearpart without --drives= can erase every drive of the computer"
        }
        if ($line.Text -match "--(drives|only-use)(?![\w-])(?!=($value))") {
            Fail "${where}: --$($matches[1])= needs a drive; without one it means every drive"
        }
        if ($line.Text -match '--(drives|only-use)=\S*[*?\[]') {
            Fail "${where}: --$($matches[1])= with a wildcard can name more drives than one"
        }
    }
}

# 2. The kickstart decides nothing itself and includes what the script decided.
$kickstart = @(CodeLines $kickstartFile | ForEach-Object { $_.Text })
foreach ($line in $kickstart) {
    if ($line -match '^\s*(clearpart|ignoredisk|part|partition|reqpart|bootloader|logvol|volgroup|raid|btrfs|mount)\b') {
        Fail "${kickstartFile}: the drive command '$($matches[1])' belongs to $scriptFile, which names the chosen drive"
    }
}
foreach ($want in @("%pre --interpreter=/usr/bin/python3 --erroronfail", "# @DISK_SCRIPT@", "%include /tmp/ruya-disk.ks")) {
    # The marker is a comment line, so it is looked for in the whole file.
    if (-not (Test-Path -LiteralPath (Join-Path $Root $kickstartFile)) -or @([IO.File]::ReadAllLines((Join-Path $Root $kickstartFile)) | Where-Object { $_ -ceq $want }).Count -ne 1) {
        Fail "${kickstartFile}: must hold the line '$want' once"
    }
}

# 3. The script.
$script = @(CodeLines $scriptFile | ForEach-Object { $_.Text }) -join "`n"
if ($script -notmatch '"ignoredisk --only-use=" \+ path') { Fail "${scriptFile}: must hide every other drive (ignoredisk --only-use)" }
if ($script -notmatch '(?m)^OUTPUT = "/tmp/ruya-disk\.ks"$') { Fail "${scriptFile}: OUTPUT must be the file the kickstart includes, /tmp/ruya-disk.ks" }

# 4. No installer without the kickstart.
$make = @(CodeLines $makeDisk | ForEach-Object { $_.Text }) -join "`n"
if ($make -notmatch '(?m)^\s*qcow2 \| raw \| anaconda-iso\) ;;\s*$') { Fail "${makeDisk}: must refuse every other type: bootc-image-builder's installer aliases would get its own kickstart" }
if ($make -notmatch [regex]::Escape($kickstartFile)) { Fail "${makeDisk}: the installer must get $kickstartFile" }

if ($findings.Count) {
    $findings | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    Write-Host "installer drive lint: $($findings.Count) finding(s)" -ForegroundColor Red
    exit 1
}
Write-Host "installer drive lint: ok"

if ($SelfTest) {
    # Each mistake, made in a copy of the sources, must be reported.
    $cases = @(
        # A case with no From makes a new file, so that only the rule for every file of image/bib can see it.
        @{ Name = "clearpart --all without a drive"; File = "image/bib/extra.toml"; To = "clearpart --all --initlabel" },
        @{ Name = "clearpart --linux without a drive"; File = "image/bib/extra.cfg"; To = "clearpart --linux" },
        @{ Name = "--drives with no value"; File = "image/bib/extra.ks"; To = "clearpart --all --drives= --initlabel" },
        @{ Name = "--drives with an empty quoted value"; File = "image/bib/extra.ks"; To = "clearpart --all --drives=`"`"" },
        @{ Name = "--only-use with no value"; File = "image/bib/extra.ks"; To = "ignoredisk --only-use=" },
        @{ Name = "--drives with a wildcard"; File = "image/bib/extra.ks"; To = "clearpart --all --drives=sd*" },
        @{ Name = "--only-use with a wildcard"; File = "image/bib/extra.ks"; To = "ignoredisk --only-use=disk/by-id/ata-?" },
        @{ Name = "--drives with a bracket wildcard"; File = "image/bib/extra.ks"; To = "clearpart --all --drives=sda,sd[bc]" },
        @{ Name = "a kickstart in a subfolder"; File = "image/bib/more/deep/disk.ks"; To = "clearpart --all" },
        @{ Name = "a kickstart with another file type"; File = "image/bib/snippet.inc"; To = "zerombr" },
        @{ Name = "the script's clearpart without --drives"; File = $scriptFile; From = " --drives=`" + path"; To = "`"" },
        @{ Name = "zerombr"; File = $kickstartFile; From = "reboot --eject"; To = "zerombr`nreboot --eject" },
        @{ Name = "autopart"; File = $kickstartFile; From = "reboot --eject"; To = "autopart --nohome`nreboot --eject" },
        @{ Name = "a partition without a chosen drive"; File = $kickstartFile; From = "reboot --eject"; To = "part / --fstype=xfs --grow`nreboot --eject" },
        @{ Name = "no include"; File = $kickstartFile; From = "%include /tmp/ruya-disk.ks"; To = "" },
        @{ Name = "no script"; File = $kickstartFile; From = "# @DISK_SCRIPT@"; To = "" },
        @{ Name = "a failed script that does not end the installer"; File = $kickstartFile; From = " --erroronfail`n"; To = "`n" },
        @{ Name = "other drives left visible"; File = $scriptFile; From = "`"ignoredisk --only-use=`" + path,"; To = "" },
        @{ Name = "an installer type make-disk.sh lets through"; File = $makeDisk; From = "qcow2 | raw | anaconda-iso) ;;"; To = "qcow2 | raw | anaconda-iso | iso) ;;" }
    )
    $bad = 0
    foreach ($c in $cases) {
        $fixture = Join-Path ([IO.Path]::GetTempPath()) ("ruya-lint-installer-" + [guid]::NewGuid().ToString("N"))
        try {
            New-Item -ItemType Directory -Force (Join-Path $fixture "image/bib"), (Join-Path $fixture "scripts") | Out-Null
            foreach ($rel in @($kickstartFile, $scriptFile, $makeDisk, $configBuilder)) {
                Copy-Item -LiteralPath (Join-Path $Root $rel) -Destination (Join-Path $fixture $rel)
            }
            $target = Join-Path $fixture $c.File
            if ($c.From) {
                $text = [IO.File]::ReadAllText($target).Replace("`r`n", "`n")
                if (-not $text.Contains($c.From)) { Write-Host "  self-test: nothing to change for '$($c.Name)'" -ForegroundColor Red; $bad++; continue }
                [IO.File]::WriteAllText($target, $text.Replace($c.From, $c.To))
            } else {
                New-Item -ItemType Directory -Force (Split-Path -Parent $target) | Out-Null
                [IO.File]::WriteAllText($target, $c.To + "`n")
            }
            & $PSCommandPath -Root $fixture 6>&1 | Out-Null
            if ($LASTEXITCODE -ne 1) { Write-Host "  self-test: '$($c.Name)' is not reported (exit $LASTEXITCODE)" -ForegroundColor Red; $bad++ }
        } finally { Remove-Item -Recurse -Force -LiteralPath $fixture -ErrorAction SilentlyContinue }
    }
    if ($bad) { Write-Host "installer drive lint: $bad self-test failure(s)" -ForegroundColor Red; exit 1 }
    Write-Host "installer drive lint self-test: $($cases.Count) mistakes reported"
}
exit 0
