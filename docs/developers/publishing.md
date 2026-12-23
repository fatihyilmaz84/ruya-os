# Publishing

How your game gets from your build to players' consoles. **Honest summary: there is no public publishing route yet.** The official `ruyaos` remote and its review process are planned for Phase 7 ("Ecosystem"); what exists today is the Flatpak machinery they will sit on, and Flathub, which the console can already use. This chapter says what is decided, what is not, and gives you a checklist you can run on your game now so that review will be a formality.

*Checked against the code and specs as of 2026-11-06. Items marked **planned** are not built yet.*

## The routes

| Route | What it is | Status |
|---|---|---|
| **Your own repository** (a Flatpak repo you sign and host) | Test builds for players and testers: an administrator adds it as a *developer remote*; its apps carry a red "Developer" badge | the Store service supports signed remotes (`AddRemote`); **no screen for it yet**, use `flatpak remote-add` over SSH |
| **Flathub** | The big community repository. The console has it as the *Community* source, on, with a controller filter: the Store hides apps without `<control>gamepad</control>` or an `x-ruya-controller` value of `full` or `partial`, unless the player turns on "Show all apps" | **built** (T-140, T-148) |
| **The `ruyaos` remote** (Official, our key) | Our apps and curated entries, including *metadata overrides for Flathub apps* (art, controller tags). Publishing is a pull request to its manifest repository, reviewed Flathub-style | **planned**, Phase 7. The remote does not exist yet |

Decided (spec 03 section 4.2, ADR-005): Flatpak is the only format; sources are Official (ours, signed), Community (Flathub) and Developer remotes (off by default, an admin enables, red badge); **unsigned remotes are refused**; every app page shows its source. A separate "bundle" format is deferred and, if it ever comes, will be a Flatpak plus art.

**Not decided yet:** who may submit to the official remote, the exact review criteria, signing and key custody, how updates are announced, revenue or payments (none exist), and a public developer programme (listed as "later" in the scope, spec 00). Do not build plans on any of these.

## What to do today

1. **Make your game follow this guide.** Everything the review is likely to ask is in the chapters; the checklist below pulls it together.
2. **Publish on Flathub if you want players today**, following Flathub's own submission rules (their documentation is authoritative; RuyaOS does not change them). Make sure the AppStream file carries `<control>gamepad</control>` and ideally `x-ruya-controller`, the content rating and the art ([AppStream metadata](appstream-metadata.md)), so the console's Store does not filter you out.
3. **For testers**, host a signed Flatpak repository (`flatpak build-sign` or `--gpg-sign` when you export; give testers the `.flatpakrepo` file with your key). On a dev machine over SSH: `flatpak remote-add --system <name> <your.flatpakrepo>`. The console's Store refuses a remote without a valid key.
4. **Tell us what is missing.** Open an issue on the repository: the review rules are not written because nobody has submitted a game yet.

## Self-review checklist

Run this before you ask anyone to look at your game. It reuses the checklists of the other chapters; tick each box in your own notes.

**Package**

- [ ] The Flatpak builds from source with `flatpak-builder` from a clean checkout ([Getting started](getting-started.md)).
- [ ] `appstreamcli validate` passes; the app id, desktop entry and metainfo agree; `Categories=Game;` in the desktop entry.
- [ ] Open-source licence or a clear redistribution licence for everything in the package; the licence is in the AppStream file.
- [ ] No private keys, tokens or personal data in the package.

**Metadata**

- [ ] Name, summary and description in English; `<content_rating>` present and honest.
- [ ] `<control>gamepad</control>` and `x-ruya-controller` say what is true.
- [ ] Hero (16:9, 1920 px or more), card picture and icon exist ([AppStream metadata](appstream-metadata.md)).

**Behaviour**

- [ ] Plays full screen at 720p, 1080p and 4K with a controller only; text is 24 px or more at 1080p; everything inside the safe area ([Full screen and lifecycle](fullscreen-and-lifecycle.md)).
- [ ] The Guide button is unused; Esc and B do not quit; hot-plug works ([Controller input](controller-input.md)).
- [ ] The game pauses when it loses focus, saves and exits within 5 s of `SIGTERM` (stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s), exits 0.
- [ ] Saves in `$XDG_DATA_HOME`, atomic with a `.bak`, rebuildable data in the cache; a killed game loses at most the last unsaved moment ([Saves and data](saves-and-data.md)).
- [ ] Starts and plays with no audio device and no network, unless the game is online-only and says so.

**Permissions**

- [ ] Only `wayland`, `dri`, `input`, `pulseaudio` (and `network` if used); none of the high-risk ones ([Permissions](permissions-and-sandbox.md)).

**Tested** ([Testing and debugging](testing-and-debugging.md))

- [ ] Launched and stopped through `Session1` on a dev machine, for a profile, with reason `quit`.
- [ ] Killed during a save; damaged newest save; uninstall with data kept.

**Ports and recomps** (a `.play` package, [`.play` packages](play-packages.md))

Run the Behaviour and Tested items too. The Package, Metadata and Permissions items are about a Flatpak: for a `.play` package `ruya-pack validate` passes ([from an empty folder](play-packages.md#from-an-empty-folder-to-a-signed-package)) and you ask only for the permissions you need ([permissions](play-packages.md#permissions-and-what-each-costs-the-player)). What `validate` cannot see stays yours to check: no private keys, tokens or personal data in the package ([Signing and keys](play-packages.md#signing-and-keys)), the right to redistribute everything in it and an honest age rating ([Legal duties for what you bundle](play-packages.md#legal-duties-for-what-you-bundle)). For saves, only where they live differs (the `data.saves` item below): the atomic write with a `.bak` stays.

- [ ] No game data in the package. A port that needs the player's ROM says so in `requires.rom` ([Ports that need the player's ROM](play-packages.md#ports-that-need-the-players-rom)), with the hashes the console records ([Which hash to list](play-packages.md#which-hash-to-list)).
- [ ] With `${rom}`: the program opens the path as it is given, never canonicalised ([the same chapter](play-packages.md#ports-that-need-the-players-rom)).
- [ ] The build opens its window with what the console gives it ([How your game is started](fullscreen-and-lifecycle.md#how-your-game-is-started)): `SDL_VIDEODRIVER` and `XDG_SESSION_TYPE` are `wayland`, or `x11` in X11 mode, and `run.env` cannot set them ([field reference](play-packages.md#field-reference)). SDL 2 and SDL 3 both follow the `SDL_VIDEODRIVER` the console sets (SDL 3 reads `SDL_VIDEO_DRIVER` first, then this one), so the port does not override it: its launcher script and its code choose no video driver. The console sets no variable for full screen (it [does that itself](fullscreen-and-lifecycle.md#full-screen-is-not-optional)) and none that names the player's pad.
- [ ] `controller` in `play.json` says what is true ([field reference](play-packages.md#field-reference), [Controller input](controller-input.md#checklist)).
- [ ] The game ends within 5 s of `SIGTERM` with status 0 ([Stopping](fullscreen-and-lifecycle.md#stopping-quit-crashed-killed)). It needs no exit button of its own ([checklist](fullscreen-and-lifecycle.md#checklist)). If a normal end of yours has another exit code, declare it in `run.exit_codes` ([How your game ends](play-packages.md#how-your-game-ends)).
- [ ] Every save is listed in `data.saves` ([field reference](play-packages.md#field-reference)); a game that writes next to its program declares `run.writable` ([that chapter](windows-games.md#a-game-that-writes-next-to-its-program)).
- [ ] Installed and started on a console ([Testing on a console](play-packages.md#testing-on-a-console)).

## Sources

Checked on 2026-11-06 against: `docs/specs/03-services-and-apps.md` sections 4.1, 4.2, 4.3 (`AddRemote` as built), 4.6; `docs/specs/00-overview.md` (scope, "Later / stretch", ADR-005, the roadmap row for Phase 7); `services/ruya-store/src/` (a remote's `source` mapping; `AddRemote` never uses `--no-gpg-verify`); `docs/STATUS.md` (no remote UI in the shell, spec 03 4.3 "its D-Bus client does not call `ListRemotes` or `AddRemote` yet"). The self-review items are the checklists of the other chapters; nothing here has been exercised against a real review because none exists. The port items were added on 2026-12-23 (RUY-2026) against the chapters they link, `services/ruya-session/src/spawner.rs` (`console_env`) and `x11.rs`.
