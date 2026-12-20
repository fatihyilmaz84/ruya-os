# Finds processes that Claude tool calls started and left behind (owner, 2026-12-20: "clean up stale
# processes that are not used anymore ... they are from your sessions so take the lead").
# A tool call's shell is a Git Bash or PowerShell whose command line carries the harness's marks
# (shell-snapshots, __CLAUDE_MARK_PATH). Every process below such a shell that is older than -Hours is
# stale: no lead chain (image build about 2.5 h, merge gate about 1.5 h) runs that long. The shell
# itself is stale with them.
#   .\scripts\stale-procs.ps1            lists them (pid, name, age, CPU seconds, command)
#   .\scripts\stale-procs.ps1 -Stop      stops them, children first
# The lead runs it at the start and at the handoff of every session (LEAD.md, step 1 and 7).
param(
    [double]$Hours = 6,
    [switch]$Stop
)
$ErrorActionPreference = 'Stop'

$all = @{}
foreach ($p in Get-CimInstance Win32_Process) { $all[[int]$p.ProcessId] = $p }

function Test-ToolShell($p) {
    $n = $p.Name.ToLowerInvariant()
    if ($n -ne 'bash.exe' -and $n -ne 'powershell.exe' -and $n -ne 'pwsh.exe') { return $false }
    $c = [string]$p.CommandLine
    return $c -match 'shell-snapshots' -or $c -match '__CLAUDE_MARK_PATH'
}

# The tool shell a process runs under (itself included), or $null.
function Get-ToolShell($p) {
    $seen = @{}
    while ($p -and -not $seen.ContainsKey([int]$p.ProcessId)) {
        $seen[[int]$p.ProcessId] = $true
        if (Test-ToolShell $p) { return $p }
        $p = $all[[int]$p.ParentProcessId]
    }
    return $null
}

$now = Get-Date
$stale = @()
foreach ($p in $all.Values) {
    if ([int]$p.ProcessId -eq $PID) { continue }
    $shell = Get-ToolShell $p
    if (-not $shell) { continue }
    # Never this script's own chain.
    $mine = $false
    $q = $all[$PID]
    while ($q) { if ([int]$q.ProcessId -eq [int]$shell.ProcessId) { $mine = $true; break }; $q = $all[[int]$q.ParentProcessId]; if ($q -and [int]$q.ProcessId -eq [int]$q.ParentProcessId) { break } }
    if ($mine) { continue }
    $age = ($now - $p.CreationDate).TotalHours
    if ($age -lt $Hours) { continue }
    $proc = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
    $cpu = if ($proc) { [math]::Round($proc.CPU) } else { 0 }
    $cmd = [string]$p.CommandLine
    if ($cmd.Length -gt 110) { $cmd = $cmd.Substring(0, 110) + '...' }
    $stale += [pscustomobject]@{ Pid = [int]$p.ProcessId; Name = $p.Name; AgeH = [math]::Round($age, 1); CpuS = $cpu; Depth = 0; Cmd = $cmd; Parent = [int]$p.ParentProcessId }
}

if ($stale.Count -eq 0) { Write-Output "stale-procs: none older than $Hours h"; exit 0 }

# Children first: a process whose parent is also stale goes before it.
$ids = @{}; foreach ($s in $stale) { $ids[$s.Pid] = $s }
foreach ($s in $stale) { $d = 0; $x = $s; while ($x -and $ids.ContainsKey($x.Parent)) { $d++; $x = $ids[$x.Parent]; if ($d -gt 64) { break } }; $s.Depth = $d }
$stale = $stale | Sort-Object Depth -Descending

foreach ($s in $stale) { Write-Output ("stale-procs: {0} {1} {2} h, {3} CPU s: {4}" -f $s.Pid, $s.Name, $s.AgeH, $s.CpuS, $s.Cmd) }
if (-not $Stop) { Write-Output "stale-procs: $($stale.Count) found; -Stop stops them"; exit 0 }
$n = 0
foreach ($s in $stale) {
    try { Stop-Process -Id $s.Pid -Force -ErrorAction Stop; $n++ } catch { Write-Output "stale-procs: could not stop $($s.Pid): $($_.Exception.Message)" }
}
Write-Output "stale-procs: stopped $n of $($stale.Count)"
