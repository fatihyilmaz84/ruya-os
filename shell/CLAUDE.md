# shell/ — rules for the Qt Quick console UI

Specs: `docs/specs/02-shell.md` (behaviour) and `docs/specs/04-design-system.md` (look: tokens, components, focus, copy). This file covers how the code is built.

## Structure

- `qml/Main.qml`: the window only (fullscreen, or `--windowed`). It hosts `Shell`.
- `qml/Shell.qml`: the whole UI as one `FocusScope`, so tests can host it in their own window. It owns top-level flow: picker → home → overlay, and later pages. App items: `addApp`/`removeApp`, `src/input/KeyRouter`; on Linux `compositor/Compositor.qml` (`RUYA_COMPOSITOR`, image only) feeds them Wayland windows (`PATTERNS.md`).
- `qml/*.qml`: components. `SoundPlayer` (the UI sounds behind RuyaKit's `Sfx`) is a singleton.
- `kit/`: **RuyaKit** (ADR-015, RUY-1404), the QML module the shell and apps share: `Theme`, the glass family, `Icon`, `FocusGlide`, ... (04 §5 "Where a component lives"). Its own `CMakeLists.txt`: STATIC inside the shell (re-exported by `RuyaShell`, so a shell file that imports RuyaShell needs no `import RuyaKit`; one without that import adds it), SHARED when built alone (`tst_ruyakit`, `tst_ruyakit_hooks`). A kit file never reaches the shell; it reads the host through `ThemeSource`, `Sfx` and `InputSource` and gets remote pictures' bytes through the art fetchers (`RuyaKit::setArtFetcher`, no QtNetwork in the kit), all filled by `ShellKit::install()` (`src/kithost`; `scripts/lint-kit-boundary.ps1`). A new shared component goes there (`PATTERNS.md`, "Shared homes"). `kit/platform/` is **RuyaPlatform** (ADR-015 A3.1, RUY-1407): the apps' `Platform1` bindings (`Lifecycle`, `RomsManage`, one member table `Platform1Members.h` checked against the XML), built only with the kit alone; the shell uses neither. `kit/src/ServicesChoice.h` and `RequestSequence.h` are the backend pattern's shared headers (the shell includes them by name). `kit/testsupport/` is `RuyaKitTestSupport` (RUY-1568), the static library of the test runners' `windowGuard` (`tst_main.cpp`, `tst_ruyakit_hooks`, an app's), never part of the runtime kit. `kit/pads/` is `RuyaKitPads` (ADR-015 A3.3, RUY-1784), the kit-private pad library (`PadDevices`, `PadMapper`: plain C++, no QML type, not in RuyaKit's API): the shell's emergency reader links it, and the app host's `PadKeys` (its app mode reads `ruya-input/pad1`, RUY-1788); its system calls sit behind `PadIo`, so its test `kit/tests/tst_kitpads.cpp` plays `/dev/input` (`FakePadIo.h`). `kit/cues/` is `RuyaKitCues` (ADR-015 A4.3 amendments, RUY-2200, RUY-2201, RUY-2220), the console's own sound, kit-private, no QML type: `SoundConnection` is the process's one connection to the sound server, a `SoundStream` on it plays a `SoundSource`; `CueOutput` plays the UI cues (`CueFile` is the WAV reader). The shell's `SoundCue`, `PlayerSound` and theme checker and the app host's `MixedCuePlayer` link it, its test is `kit/tests/tst_kitcues.cpp`. No sound goes through Qt's output (`AudioOutput`, `QAudioSink`, `SoundEffect`, ...): it aborts the program after a sound server restart. A `MediaPlayer` in the shell gets a `PlayerSound`.
- `src/<area>/`: C++ for QML-exposed services. For each system service:
  - `XxxBackend.h`: an abstract `QObject` with virtual methods and result **signals**.
  - `MockXxxBackend`: in-memory, deterministic, asynchronous (`QTimer::singleShot(0, …)`), as over D-Bus.
  - `DBusXxxBackend`: a QtDBus client of `api/dbus/org.ruyaos.Xxx1.xml`.
  - **Late replies.** Every async refresh whose reply replaces a model goes through a `RequestSequence` (mock and D-Bus client by the same path; a failure counts as an outcome), with a late-reply test (`PATTERNS.md`, "Late replies").
  - `Xxx`: a `QML_ELEMENT QML_SINGLETON` facade. `create()` picks the backend from `RUYA_SERVICES` (`mock`/`dbus`; the default is D-Bus on Linux, the mock elsewhere). Expose `bool mock`.
  - Follow `src/profiles/` exactly as the reference implementation.
- `tests/`: Qt Quick Test. `tst_main.cpp` forces `RUYA_SERVICES=mock`; each `tst_*.qml` gets a fresh engine (and so fresh singletons).
- Everything except `main.cpp` and `kit/` is the static QML module `RuyaShell`. **Add every new `.qml`, `.h` and `.cpp` to `CMakeLists.txt`** (a kit file to `kit/CMakeLists.txt` only). Singletons need `QT_QML_SINGLETON_TYPE` set in CMake **and** `pragma Singleton` in the file. A build step (`cmake/InvalidateStaleQmlTypes.cmake`, T-116) keeps `QML_ELEMENT` registration fresh (on "X is not defined": `docs/dev-setup.md`, "Adding C++ QML types").

## QML rules

- Start files with `pragma ComponentBehavior: Bound` when they have delegates or inline components. Delegates use `required property`. qmllint runs with zero warnings allowed.
- **Sizes are design pixels at 1080p × `u`** (`u = height / 1080`), passed down as a `u` property. Respect the safe area (`Theme.safeArea`).
- **No literal colours, durations, easings, font sizes, spacing, radii or control sizes in components:** use the `Theme` tokens of `04` §3 (`lint-tokens.ps1` fails on most literals; a rare exception ends its line with `// token-ok: <reason>`). **Builders don't invent tokens or components:** take the closest existing one and add an Inbox line (`04` §8); the lead changes the system. A feedback animation (shake, pulse) does not start under `Theme.reducedMotion`.
- User-visible strings: `qsTr()`, with `%n` plurals where counts appear. After adding or changing one, refresh the `.ts` files, translate the new entries (Turkish for real) and run the lint (`PATTERNS.md`, "Translations").
- Effects: `MultiEffect` or precompiled `.qsb` shaders only. Never inline GLSL. Blur the shared backdrop; never stack more fullscreen blurs. Offscreen tests use the software renderer, where `MultiEffect` draws nothing: assert properties (`visible`, `blurMax`), never pixels; only `shots` renders on the GPU.
- **Glass and motion (`04` §3.8, `PATTERNS.md`):** `GlassLayers` + `GlassShadow`; duration tokens are already scaled for reduced motion; decorative animation is gated (`LiquidGate`) and never runs forever on a still screen.
- Never block the GUI thread: service calls are asynchronous (invoke, then react to a signal).

## Focus and input rules (the most common source of bugs)

- **Controller → key** (`ruya-inputd`): D-pad/left stick → arrows, A → `Key_Return`, B → `Key_Escape`, Start → `Key_Menu`, Guide → `Key_HomePage`, LB/RB → `Key_PageUp`/`Key_PageDown`. Keyboards also send `Key_Enter` (keypad), digits, `Key_Backspace`. Every flow must work with the controller keys alone.
- Each screen or modal is a `FocusScope`. Exactly one item has active focus, and the focused item always shows a visible focus ring or scale.
- `ListView`/`GridView` with `interactive: false` **also turns off key navigation**, so set `keyNavigationEnabled: true` explicitly.
- **Modals** (PIN pad, overlay, dialogs) accept *every* key in `Keys.onPressed` (`event.accepted = true`), so nothing leaks underneath; a modal list then handles Up/Down itself (`incrementCurrentIndex()`), as the Guide overlay does.
- **A held key repeats** (`event.isAutoRepeat`). Ignore repeats in handlers that toggle or close (a held Guide used to close the overlay it had just opened); time long presses with the kit's `HoldClock` (`AcceptHold` for A, `GuideHold.qml` for Guide). A new Accept or Back handler on a row or a button is `ControlState.once(event, action)` (the kit's press-once rule, RUY-1592) and never adds a private `isAutoRepeat` check (the existing ones move in RUY-1597); a test sends a real held key with `keySender.hold(window, key, repeats)`.
- **Focus restoration:** when a modal or page closes, return focus to where it was, guarded by a check that the target is still enabled (`ProfilePicker.onClosed`).
- `Sfx.navigate()` on focus moves, `Sfx.select()` on Accept, `Sfx.back()` on Back or errors.

## Patterns (read `shell/PATTERNS.md` when your task touches one)

Pages, settings controls, modals from pages, text input (`TextEntry`, never a raw `TextInput`), translations, late replies, glass and motion, the gliding highlight, test motion scale, the test member lint.

## Tests (required for every behaviour you add)

- Every `init()` starts with `verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())` (T-127: re-activates the window or fails clearly). Copy it into new test files. A "Binding loop detected" warning fails the running test in every runner by itself (`BindingLoops.h`, RUY-2070): fix the loop.
- **Test motion scale:** tests run with duration tokens at a tenth (`windowGuard`); a test whose subject is a duration sets `Theme.motionFactor = 1.0` itself, with a comment. Wait on fades with `tryVerify`/`tryCompare` or `Theme.pageMs + n`, never a literal `wait(300)`; times that are not tokens are not scaled (`PATTERNS.md`, "Test motion scale").
- Drive the UI with `keyClick()` using only the keys listed above, unless a test is specifically about keyboard input.
- **Test member lint** (in `test`, `qml` and `kit`) fails on a member QML cannot see: expose it, never silence it (`PATTERNS.md`).
- Iterate with `dev.ps1 qml tst_x` (PARTIAL: that file, qmllint and the test member lint); `test` still gates.
- Find elements by `objectName` (`findChild(shell, "name")`); assert focus (`activeFocus`) after every navigation step that matters.
- Wait with `tryCompare`/`tryVerify(() => …)`, **never** `tryCompare` on a `QVariantList`'s `length` (it polls a frozen copy). `tryCompare(x, "opacity", 1)` is fuzzy: a property derived from the exact end gets its own `tryVerify` (T-421).
- State that would leak between tests (lockouts, created profiles) gets its own `tst_*.qml` file.
- UI tasks: extend `test_zz_screenshots` (or a similar test) so `shots` captures the new screens; `shots` runs only functions that save to `shotsDir`, so a screenshot never relies on an earlier test function.
- Product code that waits for a presented frame needs a path for no frame at all (`PATTERNS.md`).

## C++ rules

- C++17 (MSVC: no `[=, this]`). Qt 6.10.3 here, Fedora's Qt (6.8) in the image: APIs up to 6.8. Use `QStringLiteral` for literals. Use `qWarning("ruya-shell: …")` for failures.
- QtDBus code runs only on Linux: keep it a thin translation of the XML contract.
