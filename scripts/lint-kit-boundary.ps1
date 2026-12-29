# RuyaKit boundary lint (ADR-015 A1/A2, RUY-1404): shell/kit is the console's QML module for the shell AND
# for apps, so nothing in it may reach into the shell. Findings:
#   (a) a kit .qml/.js file that imports RuyaShell, or reads a member of a shell-only singleton
#       (`DeviceSettings.theme`, `Shell.u`, ...): a member access in code; the bare word in a comment or a
#       string stays legal, so prose may name them; or names a type of shell/qml in code (`p as ModalLayer`);
#   (b) a kit .h/.cpp that includes a shell header (a quoted include that is not a file under shell/kit, or
#       any include named like a header under shell/src or shell/compositor: a bare name by name, a name with
#       folders by path, so <linux/input.h> is not shell/src/input/Input.h); Qt and system headers are fine;
#   (c) a file name (.qml, .js, .h, .cpp) under both shell/{qml,src} and shell/kit (two copies, and for a
#       singleton two instances: Theme out of step), or a source listed in both CMake modules;
#   (d) a kit .h/.cpp outside shell/kit/platform that includes a QtNetwork or QtDBus header (`<QNetwork...>`,
#       `<QtNetwork/...>`, `<QDBus...>`, `<QtDBus>`; RUY-1480, ADR-015 A3.1/A3.4): Qt6::Qml carries Qt::Network
#       publicly, so such an include would compile; the kit gets bytes from the network through the host's art
#       fetchers, and only the platform module (shell/kit/platform, Kit-4) may speak D-Bus;
#   (e) an app under apps/ (RUY-1408) that reaches the shell instead of the kit: a .qml/.js file that imports
#       RuyaShell, a .h/.cpp that includes a shell header (named like a header under shell/src or
#       shell/compositor, or a path through shell/src), or a file (.qml, .js, .h, .cpp) named like one under
#       shell/qml, shell/src or shell/kit: a copy (main.cpp excepted, every program has its own);
#   (f) a kit file (.qml, .js, .h, .cpp) whose name is one of the shell-only singletons (DeviceSettings,
#       Input, Audio, Session, Store, ...): RUY-1421; (c) already refuses a name that exists in both trees;
#   (g) an include of an app-host header (a header under shell/kit/apphost, ADR-015 A4, RUY-1783) in a .h/.cpp
#       under shell/ outside shell/kit/apphost (shell/src, shell/compositor, shell/tests, and the rest of the
#       kit: src, platform, testsupport, tests): RuyaAppHost is the app's host, the shell never links it and
#       RuyaKit and RuyaPlatform never include it. Only an app (apps/) includes RuyaAppHost.h. Its other half
#       (RUY-1785, RUY-2200): a QtMultimedia header (`<QSoundEffect>`, `<QtMultimedia/...>`, `<QMediaPlayer>`, ...)
#       in a kit .h/.cpp, but for shell/kit/cues/SinkServer.cpp, the development host's sound, which Linux does not
#       compile (ADR-015 A4.3 second amendment, RUY-2220); and a header of
#       shell/kit/cues included in the kit outside cues, apphost and tests, or in an app or a sample: the player
#       is the shell's and the app host's own part, the kit stays player-free and an app plays through Sfx.
#   (h) a .qml/.js file under apps/ or samples/ that names an internal kit type (ArtRing, BlurredCopy, FadeMask, FillImage, GameHeaderButtons, LineBox, MovingBadge, PersonDisc, PictureFade, TextBed, TitleLogo; RUY-2180,
#       docs/developers/api-surface.md). The shell is built from the same module, so QML cannot hide them.
#       Collator, FocusedName, TailText and ImportWords are the console's own too (RUY-2182, RUY-1877, RUY-1914): apps/rom-manager/, the image's manager, may.
#   (i) sound through Qt's own output in the shell (shell/qml, shell/src, shell/compositor), the kit, an app or a
#       sample (ADR-015 A4.3, both amendments). QtMultimedia's SoundEffect, the QML type or <QSoundEffect>: it can
#       destroy a finished cue on the audio thread and hang the program (RUY-2198, QTBUG-151895). The QML types
#       AudioOutput, MediaDevices and Video (`Video {`; VideoOutput is legal) and the headers <QAudioSink>,
#       <QAudioOutput>, <QMediaDevices> and <QtMultimedia>, which has them all: Qt's output aborts the process when
#       it opens after a sound server restart (RUY-2201). SinkServer.cpp of (g) may have the headers. The shell plays a cue with SoundCue and a MediaPlayer's sound with
#       PlayerSound, an app plays a cue through Sfx; shell/kit/cues (CueOutput.h, SoundConnection.h) says why.
# The kit reads the host only through its adapters: ThemeSource, Sfx and InputSource (RUY-1469).
#
# Used by dev.ps1 (shell, test) and by the CI workflow. Works on Windows PowerShell 5.1 and on pwsh (Linux).
# Exit code 0 = clean, 1 = findings. -SelfTest plants each kind of finding in a temporary tree.
#
#   .\scripts\lint-kit-boundary.ps1 [-Root <repo>] [-SelfTest]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$SelfTest
)
trap { Write-Host "FAILED: $(Split-Path -Leaf $PSCommandPath) stopped by an exception: $_ $($_.InvocationInfo.PositionMessage)" -ForegroundColor Red; exit 1 }
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "lib-qml-text.ps1")

# The shell's singletons the kit must never read (lead-58/64): its settings, services and routing.
$ShellOnly = 'DeviceSettings|Input|Audio|Session|Store|Shell|KeyRouter|Display|SoundThemes|SoundPlayer|IdleClock|Library'
$MemberRe = [regex]('(?<![\w.])(' + $ShellOnly + ')\s*\.\s*[A-Za-z_]')
# (f) A kit file named exactly like one of them (case-insensitive: a Windows checkout does not tell input.qml from Input.qml).
$ShellOnlyNameRe = [regex]::new('^(' + $ShellOnly + ')$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
$ImportRe = [regex]'(?m)^\s*import\s+RuyaShell\b'
# (h) The kit's types no app may name.
$InternalKitRe = [regex]'(?<!\w)(ArtRing|BlurredCopy|FadeMask|FillImage|GameHeaderButtons|LineBox|MovingBadge|PersonDisc|PictureFade|TextBed|TitleLogo)\b'
$ConsoleKitRe = [regex]'(?<!\w)(ArtRing|BlurredCopy|Collator|FadeMask|FillImage|FocusedName|GameHeaderButtons|ImportWords|LineBox|MovingBadge|PersonDisc|PictureFade|TailText|TextBed|TitleLogo)\b'      # outside apps/rom-manager/
$IncludeRe = [regex]'(?m)^\s*#\s*include\s*([<"])([^>"]+)[>"]'
# (d) A QtNetwork or QtDBus header, by module folder or by class header (case-insensitive: <qnetworkreply.h>).
$NetDBusRe = [regex]::new('^(QtNetwork|QtDBus)(/|$)|^Q(Network|DBus)', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
# (g) A QtMultimedia header, by module folder or by class header (<QSoundEffect>, <qmediaplayer.h>, <QAudioSink>, ...).
$MultimediaRe = [regex]::new('^QtMultimedia(/|$)|^Q(SoundEffect|Media|Audio|Video|Camera|ImageCapture|ScreenCapture|WindowCapture)', [Text.RegularExpressions.RegexOptions]::IgnoreCase)

# (i) QtMultimedia's sound effect and its other QML types with an output of Qt's, and the effect's header.
$SoundEffectRe = [regex]'(?<!\w)SoundEffect\b'
$QtOutputRe = [regex]'(?<![\w])(AudioOutput\b|MediaDevices\b|Video(?=\s*\{))'
$QtOutputHeaderRe = [regex]::new('(^|/)(Q(?:AudioSink|AudioOutput|MediaDevices)|QtMultimedia)(\.h)?$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
# (g), (i) The one file that plays through Qt.
$SinkServer = "shell/kit/cues/SinkServer.cpp"
$SoundEffectHeaderRe = [regex]::new('(^|/)QSoundEffect(\.h)?$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)

function Get-Rel([string]$path, [string]$base) { return $path.Substring($base.Length).TrimStart('\', '/') -replace '\\', '/' }

# The 1-based line of a character offset.
function Get-LineOf([string]$text, [int]$index) { return ($text.Substring(0, $index) -split "`n").Count }

# The files a CMakeLists.txt names (relative paths ending in a source or resource extension), resolved.
function Get-CMakeSources([string]$cmakeFile) {
    $dir = Split-Path -Parent $cmakeFile
    $text = [IO.File]::ReadAllText($cmakeFile) -replace '(?m)#.*$', ''   # CMake comments
    foreach ($m in [regex]::Matches($text, '(?<![\w/.$}])([\w./-]+\.(?:qml|js|h|cpp|png|jpg|ttf|frag|json|ts|wav|flac))\b')) {
        $p = $m.Groups[1].Value
        if ($p -match '^\.\./') { continue }   # a helper outside the module folder (../cmake/...)
        [IO.Path]::GetFullPath((Join-Path $dir $p))
    }
}

# Whether an include names a header of shell/src or shell/compositor ($headers: file name -> repo paths,
# lower case). A bare name is compared by name, in any case (MSVC opens "input.h" as Input.h). A name with
# folders is that file: it names a shell header only if a shell header's path ends with it, so a system
# header that shares a shell header's name (<linux/input.h>, shell/src/input/Input.h) is not one.
function Test-ShellHeader($headers, [string]$include) {
    $inc = $include -replace '\\', '/'
    $leaf = Split-Path -Leaf $inc
    if (-not $headers.ContainsKey($leaf)) { return $false }
    $tail = ($inc -replace '^(\.\.?/)+', '').ToLowerInvariant()
    if ($tail -notmatch '/') { return $true }
    foreach ($p in $headers[$leaf]) { if ($p.EndsWith('/' + $tail)) { return $true } }
    return $false
}

function Invoke-Lint([string]$repo) {
    $shell = Join-Path $repo "shell"
    $kit = Join-Path $shell "kit"
    $findings = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path $kit)) { $findings.Add("shell/kit: no such folder"); return $findings }
    $kitFiles = @(Get-ChildItem $kit -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' })

    # (a) QML: no RuyaShell import, no member access on a shell-only singleton, no shell QML type
    # (`p as ModalLayer`: RuyaShell's types do not exist where an app loads the kit).
    $shellTypes = @()
    $shellQml = Join-Path $shell "qml"
    if (Test-Path $shellQml) { $shellTypes = @(Get-ChildItem $shellQml -Recurse -File -Filter *.qml | ForEach-Object { $_.BaseName } | Sort-Object -Unique) }
    $typeRe = $null
    if ($shellTypes.Count -gt 0) { $typeRe = [regex]('(?<![\w.])(' + (($shellTypes | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?![\w])(?!\s*\.)') }
    foreach ($f in ($kitFiles | Where-Object { $_.Extension -eq ".qml" -or $_.Extension -eq ".js" })) {
        $code = ConvertTo-CodeOnly ([IO.File]::ReadAllText($f.FullName))
        # Strings out too: "Shell.qml" in a message is prose.
        $code = [regex]::Replace($code, '"[^"\n]*"|''[^''\n]*''', { param($m) ' ' * $m.Value.Length })
        $rel = Get-Rel $f.FullName $repo
        foreach ($m in $ImportRe.Matches($code)) { $findings.Add("${rel}:$(Get-LineOf $code $m.Index): imports RuyaShell; the kit sees the host only through its adapters (ThemeSource, Sfx, InputSource)") }
        foreach ($m in $MemberRe.Matches($code)) { $findings.Add("${rel}:$(Get-LineOf $code $m.Index): reads $($m.Groups[1].Value).*, a shell-only singleton; take it from the kit's adapters (ThemeSource, Sfx, InputSource)") }
        if ($typeRe) {
            foreach ($m in $typeRe.Matches($code)) { $findings.Add("${rel}:$(Get-LineOf $code $m.Index): uses $($m.Groups[1].Value), a type of shell/qml; move the type into the kit or leave it out") }
        }
    }

    # (b) C++: includes only kit files, Qt and the system.
    $kitNames = @{}
    foreach ($f in $kitFiles) { $kitNames[$f.Name] = $true }
    # The shell's headers: file name -> their repo paths (lower case), for Test-ShellHeader.
    $shellHeaders = @{}
    foreach ($d in @((Join-Path $shell "src"), (Join-Path $shell "compositor"))) {
        if (Test-Path $d) {
            foreach ($h in Get-ChildItem $d -Recurse -File -Filter *.h) {
                if (-not $shellHeaders.ContainsKey($h.Name)) { $shellHeaders[$h.Name] = @() }
                $shellHeaders[$h.Name] += (Get-Rel $h.FullName $repo).ToLowerInvariant()
            }
        }
    }
    foreach ($f in ($kitFiles | Where-Object { $_.Extension -eq ".h" -or $_.Extension -eq ".cpp" })) {
        $code = [IO.File]::ReadAllText($f.FullName)
        $rel = Get-Rel $f.FullName $repo
        $inPlatform = $rel -like "shell/kit/platform/*"
        foreach ($m in $IncludeRe.Matches($code)) {
            $name = Split-Path -Leaf $m.Groups[2].Value
            $quoted = ($m.Groups[1].Value -eq '"')
            if (-not $inPlatform -and ($NetDBusRe.IsMatch($m.Groups[2].Value) -or $NetDBusRe.IsMatch($name))) {
                $findings.Add("${rel}:$(Get-LineOf $code $m.Index): includes $($m.Groups[2].Value), a QtNetwork or QtDBus header; the kit gets network bytes through the host's art fetchers (RuyaKit::setArtFetcher), D-Bus only in shell/kit/platform")
                continue
            }
            if ((Test-ShellHeader $shellHeaders $m.Groups[2].Value) -and -not $kitNames.ContainsKey($name)) {
                $findings.Add("${rel}:$(Get-LineOf $code $m.Index): includes the shell header $($m.Groups[2].Value)")
            } elseif ($quoted -and -not $kitNames.ContainsKey($name) -and $name -notmatch '\.moc$|^moc_') {
                $findings.Add("${rel}:$(Get-LineOf $code $m.Index): includes `"$($m.Groups[2].Value)`", which is not a file of shell/kit")
            }
        }
    }

    # (c) one copy: no file name in both trees, no source in both CMake modules.
    $shellNames = @{}
    foreach ($d in @((Join-Path $shell "qml"), (Join-Path $shell "src"))) {
        if (Test-Path $d) {
            foreach ($f in Get-ChildItem $d -Recurse -File | Where-Object { $_.Extension -in @(".qml", ".js", ".h", ".cpp") }) {
                $shellNames[$f.Name] = Get-Rel $f.FullName $repo
            }
        }
    }
    foreach ($f in ($kitFiles | Where-Object { $_.Extension -in @(".qml", ".js", ".h", ".cpp") })) {
        if ($shellNames.ContainsKey($f.Name)) {
            $findings.Add("$(Get-Rel $f.FullName $repo): $($f.Name) is also $($shellNames[$f.Name]); one copy, in the kit")
        }
    }
    # (f) no kit file is named like a shell-only singleton (DeviceSettings, Input, Audio, Session, Store, ...):
    # the name would read as the host's own object where an app imports the kit (RUY-1421, lead-60).
    foreach ($f in ($kitFiles | Where-Object { $_.Extension -in @(".qml", ".js", ".h", ".cpp") })) {
        if ($ShellOnlyNameRe.IsMatch($f.BaseName)) {
            $findings.Add("$(Get-Rel $f.FullName $repo): $($f.Name) is named like the shell singleton $($f.BaseName); the kit's names say what the thing is (InputSource, not Input)")
        }
    }
    $shellCMake = Join-Path $shell "CMakeLists.txt"
    $kitCMake = Join-Path $kit "CMakeLists.txt"
    if ((Test-Path $shellCMake) -and (Test-Path $kitCMake)) {
        $inKit = @{}
        foreach ($p in (Get-CMakeSources $kitCMake)) { $inKit[$p.ToLowerInvariant()] = $true }
        foreach ($p in (Get-CMakeSources $shellCMake)) {
            if ($inKit.ContainsKey($p.ToLowerInvariant())) { $findings.Add("shell/CMakeLists.txt lists $(Get-Rel $p $repo), a source of the RuyaKit module (shell/kit/CMakeLists.txt)") }
        }
    }

    # (g) the app host is the app's: no include of one of its headers anywhere else under shell/, and the rest of
    # the kit includes no QtMultimedia header, but for the development host's sound.
    foreach ($f in ($kitFiles | Where-Object { ($_.Extension -eq ".h" -or $_.Extension -eq ".cpp") -and (Get-Rel $_.FullName $repo) -ne $SinkServer })) {
        $code = [IO.File]::ReadAllText($f.FullName)
        foreach ($m in $IncludeRe.Matches($code)) {
            $inc = $m.Groups[2].Value
            if ($MultimediaRe.IsMatch($inc) -or $MultimediaRe.IsMatch((Split-Path -Leaf $inc))) {
                $findings.Add("$(Get-Rel $f.FullName $repo):$(Get-LineOf $code $m.Index): includes $inc, a QtMultimedia header; the kit plays on its own connection to the sound server (shell/kit/cues), only $SinkServer plays through Qt")
            }
        }
    }
    # (g) the cue player's headers: the shell's, the app host's and the tests' only.
    $cues = Join-Path $kit "cues"
    $cueHeaders = @{}
    if (Test-Path $cues) { foreach ($h in Get-ChildItem $cues -Recurse -File -Filter *.h) { $cueHeaders[$h.Name] = $true } }
    $noCues = @($kitFiles | Where-Object { (Get-Rel $_.FullName $repo) -notmatch '^shell/kit/(cues|apphost|tests)/' })
    foreach ($d in "apps", "samples") {
        $dir = Join-Path $repo $d
        if (Test-Path $dir) { $noCues += @(Get-ChildItem $dir -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' }) }
    }
    foreach ($f in ($noCues | Where-Object { $_.Extension -eq ".h" -or $_.Extension -eq ".cpp" })) {
        $code = [IO.File]::ReadAllText($f.FullName)
        foreach ($m in $IncludeRe.Matches($code)) {
            if ($cueHeaders.ContainsKey((Split-Path -Leaf $m.Groups[2].Value))) {
                $findings.Add("$(Get-Rel $f.FullName $repo):$(Get-LineOf $code $m.Index): includes the cue player's header $($m.Groups[2].Value); only the shell, the app host (shell/kit/apphost) and the kit's tests do, a component and an app play through Sfx")
            }
        }
    }
    $appHost = Join-Path $kit "apphost"
    $appHostHeaders = @{}
    if (Test-Path $appHost) { foreach ($h in Get-ChildItem $appHost -Recurse -File -Filter *.h) { $appHostHeaders[$h.Name] = $true } }
    if ($appHostHeaders.Count -gt 0) {
        $outside = @($kitFiles | Where-Object { -not ((Get-Rel $_.FullName $repo) -like "shell/kit/apphost/*") })
        foreach ($d in @((Join-Path $shell "src"), (Join-Path $shell "compositor"), (Join-Path $shell "tests"))) {
            if (Test-Path $d) { $outside += @(Get-ChildItem $d -Recurse -File) }
        }
        foreach ($f in ($outside | Where-Object { $_.Extension -eq ".h" -or $_.Extension -eq ".cpp" })) {
            $code = [IO.File]::ReadAllText($f.FullName)
            foreach ($m in $IncludeRe.Matches($code)) {
                $name = Split-Path -Leaf $m.Groups[2].Value
                if ($appHostHeaders.ContainsKey($name)) {
                    $findings.Add("$(Get-Rel $f.FullName $repo):$(Get-LineOf $code $m.Index): includes the app-host header $($m.Groups[2].Value); RuyaAppHost is an app's (apps/), the shell, RuyaKit and RuyaPlatform never include it")
                }
            }
        }
    }

    # (e) the apps: the console's code through the kit's modules only, and no copy of a shell or kit file.
    $apps = Join-Path $repo "apps"
    if (Test-Path $apps) {
        $consoleNames = @{}
        foreach ($k in $shellNames.Keys) { $consoleNames[$k] = $shellNames[$k] }
        foreach ($f in ($kitFiles | Where-Object { $_.Extension -in @(".qml", ".js", ".h", ".cpp") })) { $consoleNames[$f.Name] = Get-Rel $f.FullName $repo }
        $appFiles = @(Get-ChildItem $apps -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' -and $_.Extension -in @(".qml", ".js", ".h", ".cpp") })
        foreach ($f in $appFiles) {
            $rel = Get-Rel $f.FullName $repo
            if ($consoleNames.ContainsKey($f.Name) -and $f.Name -ne "main.cpp") {
                $findings.Add("${rel}: $($f.Name) is also $($consoleNames[$f.Name]); an app uses the kit's component (or names its own file differently), never a copy")
            }
            if ($f.Extension -eq ".qml" -or $f.Extension -eq ".js") {
                $code = ConvertTo-CodeOnly ([IO.File]::ReadAllText($f.FullName))
                foreach ($m in $ImportRe.Matches($code)) { $findings.Add("${rel}:$(Get-LineOf $code $m.Index): imports RuyaShell; an app imports RuyaKit and RuyaPlatform, the shell's module is not where an app runs") }
            } else {
                $code = [IO.File]::ReadAllText($f.FullName)
                foreach ($m in $IncludeRe.Matches($code)) {
                    $name = Split-Path -Leaf $m.Groups[2].Value
                    if (((Test-ShellHeader $shellHeaders $m.Groups[2].Value) -and -not $kitNames.ContainsKey($name)) -or $m.Groups[2].Value -match '(^|[\\/])shell[\\/]src[\\/]') {
                        $findings.Add("${rel}:$(Get-LineOf $code $m.Index): includes the shell header $($m.Groups[2].Value); an app uses the kit's API (RuyaKit.h) only")
                    }
                }
            }
        }
    }
    # (h) the kit's internal types stay the console's: no app and no sample (an app author's template) names one.
    foreach ($d in "apps", "samples") {
        $dir = Join-Path $repo $d
        if (-not (Test-Path $dir)) { continue }
        foreach ($f in (Get-ChildItem $dir -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' -and $_.Extension -in @(".qml", ".js") })) {
            $code = [regex]::Replace((ConvertTo-CodeOnly ([IO.File]::ReadAllText($f.FullName))), '"[^"\n]*"|''[^''\n]*''', { param($m) ' ' * $m.Value.Length })
            $rel = Get-Rel $f.FullName $repo
            $internalRe = if ($rel -like "apps/rom-manager/*") { $InternalKitRe } else { $ConsoleKitRe }
            foreach ($m in $internalRe.Matches($code)) {
                $findings.Add("${rel}:$(Get-LineOf $code $m.Index): uses $($m.Groups[1].Value), an internal type of RuyaKit (docs/developers/api-surface.md); use a public component")
            }
        }
    }
    # (i) no sound goes through Qt's output. (A C++ file of the kit is (g)'s: it may include no QtMultimedia header at all.)
    foreach ($d in "shell/qml", "shell/src", "shell/compositor", "shell/kit", "apps", "samples") {
        $dir = Join-Path $repo $d
        if (-not (Test-Path $dir)) { continue }
        foreach ($f in (Get-ChildItem $dir -Recurse -File | Where-Object { $_.FullName -notmatch '[\\/](build[^\\/]*|\.rcc)[\\/]' -and $_.Extension -in @(".qml", ".js", ".h", ".cpp") })) {
            $rel = Get-Rel $f.FullName $repo
            if ($f.Extension -in @(".h", ".cpp") -and $rel -like "shell/kit/*" -and $rel -ne $SinkServer) { continue }
            $text = [IO.File]::ReadAllText($f.FullName)
            if ($f.Extension -in @(".qml", ".js")) {
                $code = [regex]::Replace((ConvertTo-CodeOnly $text), '"[^"\n]*"|''[^''\n]*''', { param($m) ' ' * $m.Value.Length })
                $hits = @($SoundEffectRe.Matches($code))
                foreach ($m in $QtOutputRe.Matches($code)) {
                    $findings.Add("${rel}:$(Get-LineOf $code $m.Index): uses QtMultimedia's $($m.Groups[1].Value), whose output aborts the program after a sound server restart (RUY-2201); in the shell a MediaPlayer gets a PlayerSound (shell/src/sound)")
                }
            } else {
                $code = $text
                $hits = @($IncludeRe.Matches($code) | Where-Object { $SoundEffectHeaderRe.IsMatch($_.Groups[2].Value) })
                foreach ($m in ($IncludeRe.Matches($code) | Where-Object { $rel -ne $SinkServer -and $QtOutputHeaderRe.IsMatch($_.Groups[2].Value) })) {
                    $findings.Add("${rel}:$(Get-LineOf $code $m.Index): includes $($m.Groups[2].Value), Qt's sound output, which aborts the program after a sound server restart (RUY-2201); the shell plays with SoundCue and PlayerSound (shell/src/sound), an app with SDL or its own sound library")
                }
            }
            foreach ($m in $hits) {
                $findings.Add("${rel}:$(Get-LineOf $code $m.Index): uses QtMultimedia's SoundEffect, which can hang the program (QTBUG-151895); play a cue with SoundCue in the shell (shell/src/sound) and through Sfx in an app")
            }
        }
    }
    return $findings
}

if ($SelfTest) {
    $failed = @()
    $fx = Join-Path ([IO.Path]::GetTempPath()) ("ruya-kit-boundary-" + [guid]::NewGuid().ToString("N"))
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    function Write-Fx([string]$rel, [string]$text) {
        $p = Join-Path $fx $rel
        New-Item -ItemType Directory -Force (Split-Path -Parent $p) | Out-Null
        [IO.File]::WriteAllText($p, $text, $utf8)
    }
    function Reset-Fx {
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
        # A clean tree: prose naming the shell is legal, Qt and kit includes are legal.
        Write-Fx "shell/kit/qml/Tok.qml" "import QtQuick`n// follows DeviceSettings.theme through ThemeSource (Shell.qml reads it)`nQtObject {`n    readonly property string t: ThemeSource.theme`n    readonly property string s: `"see Shell.u`"`n}`n"
        Write-Fx "shell/kit/src/Kit.h" "#pragma once`n#include `"KitGlobal.h`"`n#include <QObject>`n#include <functional>`n"
        Write-Fx "shell/kit/src/KitGlobal.h" "#pragma once`n"
        # (d) The platform module may speak D-Bus.
        Write-Fx "shell/kit/platform/Roms.cpp" "#include <QDBusConnection>`n#include <QtDBus/QDBusReply>`n"
        Write-Fx "shell/kit/CMakeLists.txt" "qt_add_qml_module(k URI RuyaKit SOURCES src/Kit.h QML_FILES qml/Tok.qml)`n"
        Write-Fx "shell/qml/Page.qml" "import QtQuick`nimport RuyaShell`nItem { opacity: DeviceSettings.reducedMotion ? 1 : 0 }`n"
        Write-Fx "shell/src/settings/DeviceSettings.h" "#pragma once`n"
        Write-Fx "shell/CMakeLists.txt" "qt_add_qml_module(s URI RuyaShell SOURCES src/settings/DeviceSettings.h QML_FILES qml/Page.qml)`nadd_subdirectory(kit)`n"
        Write-Fx "shell/src/main.cpp" "#include `"DeviceSettings.h`"`n"
        # (b) A system header named like a shell header is legal (RUY-1784: the kit's pad reader and Input.h).
        Write-Fx "shell/src/input/Input.h" "#pragma once`n"
        Write-Fx "shell/kit/pads/Pads.cpp" "#include <linux/input.h>`n#include <sys/ioctl.h>`n"
        # (e) A clean app: the kit's modules and its API header, a main.cpp of its own, prose naming RuyaShell.
        Write-Fx "apps/demo/qml/DemoPage.qml" "import QtQuick`nimport RuyaKit`n// not RuyaShell: the shell's module is not where an app runs`nItem { opacity: Theme.dimOpacity }`n"
        Write-Fx "apps/demo/src/main.cpp" "#include `"Kit.h`"`n#include `"RuyaAppHost.h`"`n#include <QGuiApplication>`n"
        # (g) The app host includes the kit; an app includes the app host.
        Write-Fx "shell/kit/apphost/RuyaAppHost.h" "#pragma once`n#include `"Kit.h`"`n"
        Write-Fx "shell/kit/apphost/RuyaAppHost.cpp" "#include `"RuyaAppHost.h`"`n"
        # (g) The development host's sound includes QtMultimedia; the cue player's header is for the app host, the shell
        # and the kit's tests. (i) The shell's decoder has no output.
        Write-Fx "shell/kit/cues/CueOutput.h" "#pragma once`n"
        Write-Fx "shell/kit/cues/SinkServer.cpp" "#include <QtMultimedia/QMediaDevices>`n#include <QAudioSink>`n"
        Write-Fx "shell/src/sound/PlayerSound.h" "#pragma once`n#include <QAudioBufferOutput>`n#include <QtMultimedia/QMediaPlayer>`n// not <QAudioSink>`n"
        Write-Fx "shell/kit/apphost/CuePlayer.cpp" "#include `"CueOutput.h`"`n"
        Write-Fx "shell/src/sound/SoundCue.cpp" "#include `"CueOutput.h`"`n"
        Write-Fx "shell/kit/tests/tst_kitcues.cpp" "#include `"CueOutput.h`"`n"
    }
    $cases = [ordered]@{
        "a member access on a shell singleton" = @({ Write-Fx "shell/kit/qml/Bad.qml" "import QtQuick`nQtObject { readonly property real s: Display.uiScaleFactor }`n" }, 'reads Display\.\*')
        "a shell QML type" = @({ Write-Fx "shell/kit/qml/Bad.qml" "import QtQuick`nItem { function layer(p) { return p as Page } }`n" }, 'uses Page, a type of shell/qml')
        "an import of RuyaShell" =@({ Write-Fx "shell/kit/qml/Bad.qml" "import QtQuick`nimport RuyaShell`nQtObject {}`n" }, 'imports RuyaShell')
        "a shell #include" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include `"DeviceSettings.h`"`n" }, 'includes the shell header DeviceSettings\.h')
        "a duplicate basename" = @({ Write-Fx "shell/qml/Tok.qml" "import QtQuick`nQtObject {}`n" }, 'Tok\.qml is also shell/qml/Tok\.qml')
        "a shell #include with its folder, in another case" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include <input/input.h>`n" }, 'includes the shell header input/input\.h')
        "a QtNetwork include in the kit" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include <QNetworkReply>`n" }, 'includes QNetworkReply, a QtNetwork or QtDBus header')
        "a QtDBus include in the kit" = @({ Write-Fx "shell/kit/src/Bad.h" "#include <QtDBus/qdbusconnection.h>`n" }, 'includes QtDBus/qdbusconnection\.h, a QtNetwork or QtDBus header')
        "a kit file named like a shell singleton" = @({ Write-Fx "shell/kit/qml/Input.qml" "import QtQuick`nQtObject {}`n" }, '^shell/kit/qml/Input\.qml: Input\.qml is named like the shell singleton Input')
        "a kit header named like a shell singleton, in another case" = @({ Write-Fx "shell/kit/src/session.h" "#pragma once`n" }, '^shell/kit/src/session\.h: session\.h is named like the shell singleton session')
        "a source in both CMake modules" = @({ Write-Fx "shell/CMakeLists.txt" "qt_add_qml_module(s URI RuyaShell QML_FILES qml/Page.qml kit/qml/Tok.qml)`n" }, 'lists shell/kit/qml/Tok\.qml, a source of the RuyaKit module')
        "an app that imports RuyaShell" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport RuyaShell`nItem {}`n" }, '^apps/demo/qml/Bad\.qml:2: imports RuyaShell')
        "an app that includes a shell header" = @({ Write-Fx "apps/demo/src/Bad.cpp" "#include `"DeviceSettings.h`"`n" }, '^apps/demo/src/Bad\.cpp:1: includes the shell header DeviceSettings\.h')
        "an app that includes through shell/src" = @({ Write-Fx "apps/demo/src/Bad.cpp" "#include `"../../shell/src/x/Thing.h`"`n" }, 'includes the shell header \.\./\.\./shell/src/x/Thing\.h')
        "an app file copied from shell/qml" = @({ Write-Fx "apps/demo/qml/Page.qml" "import QtQuick`nItem {}`n" }, '^apps/demo/qml/Page\.qml: Page\.qml is also shell/qml/Page\.qml')
        "an app-host include in the kit" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include `"RuyaAppHost.h`"`n" }, '^shell/kit/src/Bad\.cpp:1: includes the app-host header RuyaAppHost\.h')
        "an app-host include in the platform module" = @({ Write-Fx "shell/kit/platform/Bad.h" "#include <apphost/RuyaAppHost.h>`n" }, '^shell/kit/platform/Bad\.h:1: includes the app-host header apphost/RuyaAppHost\.h')
        "an app-host include in the shell" = @({ Write-Fx "shell/src/kithost/Bad.cpp" "#include `"RuyaAppHost.h`"`n" }, '^shell/src/kithost/Bad\.cpp:1: includes the app-host header RuyaAppHost\.h')
        "a QtMultimedia include in the kit" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include <QSoundEffect>`n" }, '^shell/kit/src/Bad\.cpp:1: includes QSoundEffect, a QtMultimedia header')
        "a QtMultimedia module include in the platform module" = @({ Write-Fx "shell/kit/platform/Bad.h" "#include <QtMultimedia/qaudiosink.h>`n" }, '^shell/kit/platform/Bad\.h:1: includes QtMultimedia/qaudiosink\.h, a QtMultimedia header')
        "an app that names an internal kit type" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport RuyaKit as Kit`n// FadeMask in prose is fine`nItem { Kit.ArtRing {} }`n" }, '^apps/demo/qml/Bad\.qml:4: uses ArtRing, an internal type')
        "a sample that names an internal kit type" = @({ Write-Fx "samples/demo/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { FadeMask {} }`n" }, '^samples/demo/Bad\.qml:3: uses FadeMask, an internal type')
        "a sample that names the kit's blurred copy" = @({ Write-Fx "samples/demo/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { BlurredCopy {} }`n" }, '^samples/demo/Bad\.qml:3: uses BlurredCopy, an internal type')
        "the kit's covering picture in an app" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { FillImage {} }`n" }, '^apps/demo/qml/Bad\.qml:3: uses FillImage, an internal type')
        "the kit's covering picture in the ROM Manager" = @({ Write-Fx "apps/rom-manager/qml/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { FillImage {} }`n" }, '^apps/rom-manager/qml/Bad\.qml:3: uses FillImage, an internal type')
        "the kit's picture fade in the ROM Manager" = @({ Write-Fx "apps/rom-manager/qml/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { PictureFade {} }`n" }, '^apps/rom-manager/qml/Bad\.qml:3: uses PictureFade, an internal type')
        "the game header's button row in the ROM Manager" = @({ Write-Fx "apps/rom-manager/qml/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { GameHeaderButtons {} }`n" }, '^apps/rom-manager/qml/Bad\.qml:3: uses GameHeaderButtons, an internal type')
        "an app that names the console's focused name line" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport RuyaKit as Kit`nItem { Kit.FocusedName {} }`n" }, '^apps/demo/qml/Bad\.qml:3: uses FocusedName, an internal type')
        "a sample that names TailText" = @({ Write-Fx "samples/demo/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { TailText {} }`n" }, '^samples/demo/Bad\.qml:3: uses TailText, an internal type')
        "a sample that names Collator" = @({ Write-Fx "samples/demo/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { property int n: Collator.compare('a', 'b') }`n" }, '^samples/demo/Bad\.qml:3: uses Collator, an internal type')
        "an internal kit type in the ROM Manager" = @({ Write-Fx "apps/rom-manager/qml/Bad.qml" "import QtQuick`nimport RuyaKit`nItem { FocusedName {} TailText {} property int n: Collator.compare('a', 'b'); ArtRing {} }`n" }, '^apps/rom-manager/qml/Bad\.qml:3: uses ArtRing, an internal type')
        "a SoundEffect in the shell's QML" = @({ Write-Fx "shell/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`n// a SoundEffect in prose is fine`nItem { SoundEffect {} }`n" }, '^shell/qml/Bad\.qml:4: uses QtMultimedia''s SoundEffect')
        "a QSoundEffect include in the shell" = @({ Write-Fx "shell/src/sound/Bad.cpp" "// QSoundEffect in prose is fine`n#include <QtMultimedia/QSoundEffect>`n" }, '^shell/src/sound/Bad\.cpp:2: uses QtMultimedia''s SoundEffect')
        "a QSoundEffect include in the app host" = @({ Write-Fx "shell/kit/apphost/Bad.cpp" "#include <QSoundEffect>`n" }, '^shell/kit/apphost/Bad\.cpp:1: includes QSoundEffect, a QtMultimedia header')
        "a QtMultimedia include in the cue player" = @({ Write-Fx "shell/kit/cues/Bad.cpp" "#include <QMediaDevices>`n" }, '^shell/kit/cues/Bad\.cpp:1: includes QMediaDevices, a QtMultimedia header')
        "a QSoundEffect include in the development host's sound" = @({ Write-Fx "shell/kit/cues/SinkServer.cpp" "#include <QSoundEffect>`n" }, '^shell/kit/cues/SinkServer\.cpp:1: uses QtMultimedia''s SoundEffect')
        "a QAudioSink include in the shell" = @({ Write-Fx "shell/src/sound/Bad.cpp" "#include <QAudioSink>`n" }, '^shell/src/sound/Bad\.cpp:1: includes QAudioSink, Qt''s sound output')
        "a QAudioOutput include in the compositor" = @({ Write-Fx "shell/compositor/Bad.cpp" "#include <qaudiooutput.h>`n" }, '^shell/compositor/Bad\.cpp:1: includes qaudiooutput\.h, Qt''s sound output')
        "a QMediaDevices include in an app" = @({ Write-Fx "apps/demo/src/Bad.cpp" "#include <QtMultimedia/QMediaDevices>`n" }, '^apps/demo/src/Bad\.cpp:1: includes QtMultimedia/QMediaDevices, Qt''s sound output')
        "the whole QtMultimedia module in a sample" = @({ Write-Fx "samples/demo/Bad.cpp" "#include <QtMultimedia>`n" }, '^samples/demo/Bad\.cpp:1: includes QtMultimedia, Qt''s sound output')
        "MediaDevices in the shell's QML" = @({ Write-Fx "shell/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`nItem { MediaDevices {} }`n" }, '^shell/qml/Bad\.qml:3: uses QtMultimedia''s MediaDevices')
        "a cue player include in the kit" = @({ Write-Fx "shell/kit/src/Bad.cpp" "#include `"CueOutput.h`"`n" }, '^shell/kit/src/Bad\.cpp:1: includes the cue player''s header CueOutput\.h')
        "a cue player include in the platform module" = @({ Write-Fx "shell/kit/platform/Bad.cpp" "#include `"../cues/CueOutput.h`"`n" }, '^shell/kit/platform/Bad\.cpp:1: includes the cue player''s header \.\./cues/CueOutput\.h')
        "a cue player include in an app" = @({ Write-Fx "apps/demo/src/Bad.cpp" "#include `"CueOutput.h`"`n" }, '^apps/demo/src/Bad\.cpp:1: includes the cue player''s header CueOutput\.h')
        "a cue player include in a sample" = @({ Write-Fx "samples/demo/Bad.cpp" "#include <CueOutput.h>`n" }, '^samples/demo/Bad\.cpp:1: includes the cue player''s header CueOutput\.h')
        "a SoundEffect in the kit's QML" = @({ Write-Fx "shell/kit/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`nItem { SoundEffect {} }`n" }, '^shell/kit/qml/Bad\.qml:3: uses QtMultimedia''s SoundEffect')
        "an AudioOutput in the shell's QML" = @({ Write-Fx "shell/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`n// an AudioOutput in prose is fine`nItem { VideoOutput {} MediaPlayer { audioOutput: AudioOutput {} } }`n" }, '^shell/qml/Bad\.qml:4: uses QtMultimedia''s AudioOutput')
        "a Video in the kit's QML" = @({ Write-Fx "shell/kit/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`nItem { VideoOutput {} Video {} }`n" }, '^shell/kit/qml/Bad\.qml:3: uses QtMultimedia''s Video,')
        "an AudioOutput in an app" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport QtMultimedia as M`nItem { M.AudioOutput {} }`n" }, '^apps/demo/qml/Bad\.qml:3: uses QtMultimedia''s AudioOutput')
        "a SoundEffect in an app" = @({ Write-Fx "apps/demo/qml/Bad.qml" "import QtQuick`nimport QtMultimedia`nItem { SoundEffect {} }`n" }, '^apps/demo/qml/Bad\.qml:3: uses QtMultimedia''s SoundEffect')
        "a SoundEffect in a sample" = @({ Write-Fx "samples/demo/Bad.qml" "import QtQuick`nimport QtMultimedia`nItem { SoundEffect {} }`n" }, '^samples/demo/Bad\.qml:3: uses QtMultimedia''s SoundEffect')
        "an app file copied from the kit" = @({ Write-Fx "apps/demo/qml/Tok.qml" "import QtQuick`nItem {}`n" }, '^apps/demo/qml/Tok\.qml: Tok\.qml is also shell/kit/qml/Tok\.qml')
    }
    try {
        Reset-Fx
        $clean = @(Invoke-Lint $fx)
        if ($clean.Count -ne 0) { $failed += "the clean tree has findings: $($clean -join '; ')" }
        foreach ($name in $cases.Keys) {
            Reset-Fx
            & $cases[$name][0]
            $out = @(Invoke-Lint $fx)
            if (-not ($out | Where-Object { $_ -match $cases[$name][1] })) { $failed += "$name was not caught ($($out -join '; '))" }
            elseif ($out.Count -ne 1) { $failed += "$name gave $($out.Count) findings, expected 1 ($($out -join '; '))" }
        }
    } finally {
        Remove-Item -Recurse -Force $fx -ErrorAction SilentlyContinue
    }
    foreach ($f in $failed) { Write-Host "    self-test: $f" -ForegroundColor Red }
    if ($failed.Count -gt 0) { exit 1 }
    Write-Host "    kit boundary self-test: ok (clean tree, $($cases.Count) planted findings caught)"
    exit 0
}

foreach ($d in "shell/qml", "shell/src", "shell/compositor", "shell/tests", "shell/kit", "shell/kit/apphost", "shell/kit/cues", "apps", "samples") { Assert-Read @(Get-ChildItem -LiteralPath (Join-Path $Root $d) -Recurse -File).Count "files in $d" }
foreach ($f in "shell/CMakeLists.txt", "shell/kit/CMakeLists.txt") { Get-Item -LiteralPath (Join-Path $Root $f) | Out-Null }
$found = @(Invoke-Lint ([IO.Path]::GetFullPath($Root)))
foreach ($f in $found) { Write-Host "    $f" -ForegroundColor Yellow }
if ($found.Count -gt 0) {
    Write-Host "    shell/kit is RuyaKit, shared with apps: it reads the host through its adapters only, and an app reaches the console through the kit only (scripts/lint-kit-boundary.ps1)."
    exit 1
}
Write-Host "    ok: shell/kit reaches no shell code and shares no file with it; the apps reach the shell only through the kit"
exit 0
