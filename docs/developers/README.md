# RuyaOS developer guide

For people who make games and apps for RuyaOS, a living-room console OS: controller first, full screen, one Unix user per profile, Flatpak only. This guide says what to do, what the console does for you, and what is not available yet.

**Status of each chapter** (`written` = in this folder and checked against the code as of its date; `planned` = tracked in the backlog, do not rely on it yet):

| Chapter | Status | Backlog |
|---|---|---|
| [Getting started](getting-started.md): your first game as a Flatpak, built, installed on a RuyaOS dev machine and seen in the Games row | **written** (2026-11-06) | the Play button and the game window: T-147, T-164 |
| [AppStream metadata](appstream-metadata.md): name, art, categories, content rating (age), controller support, the `x-ruya-*` keys | **written** (2026-11-06) | age limits: T-211; `x-ruya-launch-mode`, `x-ruya-save-paths`: not read yet |
| [Controller input](controller-input.md): what your game receives, the Guide button, hot-plug, Steam Input | **written** (2026-11-06) | pad access for profile games, InputPlumber: B-006 |
| [Full screen and lifecycle](fullscreen-and-lifecycle.md): how your game starts, is paused by Ruya Hub (frozen), stops; screens for the sofa | **written** (2026-11-06) | display for profile apps: T-164; quick menu: T-147; profile switch: T-165 |
| [Saves and data](saves-and-data.md): where to write saves, save states, settings and caches; atomic writes; what happens on SIGTERM; what the console backs up | **written** (2026-11-06) | backup and restore: T-215 |
| [Permissions and sandbox rules](permissions-and-sandbox.md): what the Store shows to players, what is high risk, what an admin can withdraw, portals | **written** (2026-11-06; withdrawals RUY-744) | portal backend for file dialogs: not started |
| [What the console records about your game](play-time.md): the per-profile play history (times and the exit reason only), what counts as play time | **written** (2026-11-07) | parental limits: T-211; Steam's own play time: later |
| [Audio and video](audio-and-video.md): PipeWire, the pulse route, codecs, hardware decode, HDR/VRR (not yet) | **written** (2026-11-06) | audio for profile games: B-007 |
| [Sound themes](sound-themes.md): make the console's interface sounds and ambient bed; the theme folder, the cue list, the limits, trying one from a USB drive, the generator that makes the shipped theme (not about game audio) | **written** (2026-11-07) | listening check on a console: pending |
| [Game settings](game-settings.md): describe your game's options in one data file so the player can change them from Ruya Hub; the format, the limits, the example | **experimental**, format **written** (2026-11-13); values and changes: planned (ADR-035, Platform1) | RUY-407 (the Hub panel), RUY-408 (Platform1) |
| [ROMs](roms.md): ask the player for ROMs through the console's ROM door, list and open them as read-only fds, multi-disc and multi-track sets, open a set by path with a copyable C helper | **experimental**, written (2026-12-05); the shell's request card and picker: planned | the card: spec 03 section 4.4; VM check pending: `scripts/vm-platform-check.sh rom-reader` |
| [A ROM sample](../../samples/rom-reader/README.md) (`samples/rom-reader/`, CC0): reads a ROM through the door, prints each member's name, size and SHA-1, and makes the folder an emulator core opens; `make test` runs it against the developer mock | **written** (2026-12-05) | VM check pending: `scripts/vm-platform-check.sh rom-reader` |
| [Testing and debugging](testing-and-debugging.md): the dev image (QEMU) and hardware, the dev SSH key, logs, how to break your game on purpose | **written** (2026-11-06) | |
| [Publishing](publishing.md): the routes today, the `ruyaos` remote and review (planned), a self-review checklist | **written** (2026-11-06); the remote and review: planned (Phase 7) | |
| [The public surface](api-surface.md): which parts of the console an app may rely on, the three tiers, how a public API is made, documented and versioned, the open-task audit | **written** (2026-11-08), ADR-022 **Accepted** by the owner the same day; nothing in tier B can be called yet | the Platform service: T-352; API level: T-351 |
| [Play packages (`.play`)](play-packages.md): package a game or app as one folder or zip with its art, runner, permissions and signature; the manifest field reference, the art and hero composition guide, choosing a Wine or Proton source, keys and rotation, the error catalogue; from an empty folder to a signed package with `ruya-pack` | **written** (2026-11-17); installing and running on a console: planned | `ruya-play` service: RUY-100; launcher: RUY-101 |
| [Two `.play` samples](../../samples/hello-play-native/README.md) (`samples/hello-play-native/` and `samples/hello-play-wine/`, CC0): a native Linux game and a Windows game on the OS's GE-Proton; no binaries in git, a script builds each | **written** (2026-11-17) | VM install check: RUY-100 |
| [Windows games](windows-games.md): use the console's GE-Proton (and Wine stable, planned) from your own Flatpak: the runner extension ids, reading `runner.json`, starting a game directly, the prefix per profile, what happens when a runner leaves the image; no D-Bus call | **experimental**, written (2026-11-21); the previous GE-Proton major and Wine stable: planned | RUY-915, RUY-37; VM check pending: `scripts/vm-runner-check.sh sample` |
| [A runner sample](../../samples/hello-runner/README.md) (`samples/hello-runner/`, CC0): a Flatpak manifest that declares the runner point and a script that reads `runner.json` and runs a Windows program | **written** (2026-11-21) | VM check pending: `scripts/vm-runner-check.sh sample` |
| [A sample game](../../samples/hello-game/README.md) (`samples/hello-game/`, CC0): follows every chapter, builds with `flatpak-builder` | **written** (2026-11-06) | VM check pending: `scripts/vm-sample-check.sh` |

**Read the status column first.** The console is in development: you can build, install, list, start (through the session service), stop and uninstall a game today, but **a game does not get a window, controllers or sound yet** when the console starts it for a profile (per-profile Wayland sockets T-164, InputPlumber B-006, audio B-007). Every chapter says what that means for you and how to test in the meantime. Each chapter ends with a "Sources" list of the code and specs it was checked against, with the date; `scripts\lint-dev-docs.ps1` (part of `dev.ps1 test`) checks the links, the code blocks and that footer, that every public D-Bus element (tagged `org.ruyaos.Stability`) is named in a chapter, and, in CI, that every sample builds and passes its tests.

Everything here is open source (docs: CC-BY-4.0). Found something wrong or missing? Open an issue or a pull request against `docs/developers/`.

## Quick facts

- **Format:** Flatpak only. The console installs apps system-wide; the **data is per profile** (each profile is a Unix user).
- **Run:** the shell starts your app as the profile's user in its own systemd unit, full screen (the window and Play are not built yet: see above). The Guide button is the player's way back; your app does not draw a home button.
- **Stop:** Stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s.
- **Pause:** when the player opens Ruya Hub (the Guide button) your game is **frozen**, not asked to pause, and can stay frozen behind Home for a long time. No event is promised: detect the gap from the clock, clamp your time step and re-check your network ([Full screen and lifecycle](fullscreen-and-lifecycle.md)).
- **Input:** controllers first; keyboard and mouse work too. Do not assume a keyboard.
- **Data:** `~/.var/app/<your-app-id>/` as seen by your app through the XDG variables (`$XDG_DATA_HOME`, `$XDG_CONFIG_HOME`, `$XDG_CACHE_HOME`). See [Saves and data](saves-and-data.md).
