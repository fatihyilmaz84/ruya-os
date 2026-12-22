# QML type registration guard lint (T-116, RUY-1613): a QML module made of C++ types (a header among the
# SOURCES of its qt_add_qml_module) must call ruya_guard_stale_qmltypes(<target> ...) in the same CMakeLists.txt.
# Without it the Visual Studio generator skips qmltyperegistrar on the first build after a header changed:
# a new type is "not defined", a new member stays "not found" in qmllint (the apps' test member lint) until a
# second build. A QML-only module (no header) has nothing to register and needs no guard.
#
# Used by dev.ps1 (test, docs) and by the CI workflow. Works on Windows PowerShell 5.1 and on pwsh (Linux).
# Exit code 0 = clean, 1 = findings. -SelfTest plants a module without the guard, one with it and a QML-only one.
#
#   .\scripts\lint-qmltypes-guard.ps1 [-Root <repo>] [-SelfTest]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$SelfTest
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-lint.ps1")

# Findings for every CMakeLists.txt under shell/ and apps/ (build folders left out).
function Invoke-Lint([string]$repo) {
    $findings = New-Object System.Collections.Generic.List[string]
    $read = 0
    foreach ($top in "shell", "apps") {
        $dir = Join-Path $repo $top
        foreach ($file in Get-ChildItem $dir -Recurse -File -Filter CMakeLists.txt | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' }) {
            $read++
            $text = [IO.File]::ReadAllText($file.FullName) -replace '(?m)#.*$', ''   # CMake comments
            $rel = $file.FullName.Substring($repo.Length).TrimStart('\', '/') -replace '\\', '/'
            foreach ($m in [regex]::Matches($text, 'qt_add_qml_module\(\s*(\w+)([^)]*)\)')) {
                $target = $m.Groups[1].Value
                if ($m.Groups[2].Value -notmatch '\.h\b') { continue }   # QML only: no type to register
                if ($text -notmatch "ruya_guard_stale_qmltypes\(\s*$target\b") {
                    $findings.Add("${rel}: QML module '$target' has C++ headers but no ruya_guard_stale_qmltypes($target ...) (shell/cmake/GuardStaleQmlTypes.cmake)")
                }
            }
        }
    }
    Assert-Read $read "CMakeLists.txt under $repo"
    return $findings
}

if ($SelfTest) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("qmltypes-guard-" + [guid]::NewGuid().ToString("N"))
    try {
        function Write-Cmake([string]$sub, [string]$text) {
            $d = Join-Path $tmp $sub
            New-Item -ItemType Directory -Force $d | Out-Null
            [IO.File]::WriteAllText((Join-Path $d "CMakeLists.txt"), $text)
        }
        Write-Cmake "shell\guarded" "qt_add_qml_module(guarded URI A SOURCES a.h a.cpp)`nruya_guard_stale_qmltypes(guarded CMAKELISTS x OUTPUTS y z)"
        Write-Cmake "apps\guarded" "qt_add_qml_module(app URI E SOURCES e.h)`nruya_guard_stale_qmltypes(app CMAKELISTS x OUTPUTS y z)"
        Write-Cmake "shell\qmlonly" "qt_add_qml_module(qmlonly URI B QML_FILES b.qml)"
        Write-Cmake "shell\commented" "# ruya_guard_stale_qmltypes(commented ...)`nqt_add_qml_module(commented URI D SOURCES d.h)"
        $got = @(Invoke-Lint $tmp)
        $ok = ($got.Count -eq 1) -and ($got[0] -match 'shell/commented/CMakeLists.txt')
        if (-not $ok) { Write-Host "self-test: expected one finding for shell/commented, got:"; $got | ForEach-Object { Write-Host "  $_" }; exit 1 }
        Write-Host "lint-qmltypes-guard self-test: ok"
        exit 0
    } finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$findings = @(Invoke-Lint $Root)
if ($findings.Count) {
    Write-Host "qmltypes guard lint: $($findings.Count) finding(s)" -ForegroundColor Red
    $findings | ForEach-Object { Write-Host "  $_" }
    exit 1
}
Write-Host "qmltypes guard lint: clean"
exit 0
