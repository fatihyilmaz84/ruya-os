# The public surface of RuyaOS

What an app may rely on, what it may not, how the console will open more, and how a change to the public surface is made safely. This chapter is the charter behind `docs/developers/`: a feature is **documented here or it is not public**.

*Status: **Accepted** (ADR-022 in `docs/specs/00-overview.md`, owner, 2026-11-08, approved as drafted: the tier-B list below, the never-public list, and stability promises only from the first release). The Platform service that opens tier B, `ruya-platform`, is built with its first capability, Lifecycle (RUY-1098), and in the image from 0.0.106 on (its unit and bus policy, RUY-157; the check on a booted console, `vm-platform-check.sh`, is pending). The apps reach the client bindings through the `org.ruyaos.Platform` runtime extension (ADR-015, Accepted the same day; spike T-250). Everything public is **experimental** until the first release: names, arguments and behaviour may change without notice.*

## Why a charter

Every D-Bus service of the console answers only the shell and root. That is deliberate: a game must not be able to read a PIN hash, install an app or change the update channel. But games and apps do need a few console features (achievements, notifications, save and pause hooks), and each feature that arrives on its own opens its own door. The charter decides once which doors exist, who may use them and how each is documented and tested.

## Three tiers

| Tier | What | Who can use it | Today |
|---|---|---|---|
| **A, shell-private** | Profiles (PIN, admin), Store, Update, Devices administration, Telemetry configuration, the compositor | the shell and root only; the bus policy stays "shell and root" | as built |
| **B, the Platform API** | a short list of capabilities (below) behind one service, `org.ruyaos.Platform1` | a sandboxed app, per app and per profile, only what the player allowed | **built; in the image from 0.0.106** (RUY-1098, RUY-157; VM check pending) |
| **C, data-only formats** | files with a documented layout; no code runs | anyone, no permission needed | partly built |

Rules that hold for every tier-B capability:

- **One door.** A sandbox gets one bus permission (`--system-talk-name=org.ruyaos.Platform1`). The service behind it identifies the caller (the Flatpak app id and the profile), looks up the per-app permission the player set in Settings > Privacy, rate-limits, sanitises every string and size, and forwards to the private services. The private services stay private.
- **Least privilege and per profile.** The caller's identity decides, never an argument. An app sees only its own data and the active profile's; nothing leaks between profiles.
- **Read-only unless the capability is about the app's own data.** An app never writes a setting of the console. One recorded exception: the manager door (`Platform1.RomsManage`, rule 5 below) lets the image's own manager apps change the ROM collection's metadata and its manager setting (`FixMatch`, `SetSetting`, admins only); no third-party app gets past its admission (ADR-048 A12.2 point 7, RUY-1390).
- **A malicious app is the test case.** Every capability has abuse tests: flood, oversized and malformed input, another app's id, a profile that is not active, a call while the app is not running.
- **Deprecation before removal**, see Versioning.

## The tier-B list (approved by the owner, 2026-11-08)

Anything not on this list needs a new line in ADR-022 first (the owner's approval). "Missing" means the doc, sample, mock or conformance piece no task owns yet.

| Capability | What an app can do | Task | Missing |
|---|---|---|---|
| Lifecycle | learn "going to background / frozen / closing", answer "save now" within 5 s (stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s) | RUY-1098 (the interface), RUY-1099 (the OS sends it), T-279, T-275 | the conformance run against a console's own service (planned: the runner's console target). Built by RUY-158: the developer mock `ruya-platform-mock`, the sample `samples/platform-demo` and the conformance runner against the mock (`scripts/conformance.sh`), [Testing the Platform API off the console](testing-and-debugging.md#testing-the-platform-api-off-the-console) |
| Achievements | unlock, set progress, list its own | T-246 | mock for off-device tests, conformance; re-seat on `Platform1` (T-246 designs its own portal) |
| Play statistics, presence, now-playing | report what is played (game, system, state), read its own history | T-247 (the ledger, built, private), T-306 | the app-facing call is only in T-306; a presence/report sample and chapter are missing |
| Notifications | post, update, withdraw; actions; kept in the notification centre | T-245 | chapter, sample, mock, conformance |
| Controller input extras | player slot of a pad, rumble, battery | T-217, T-264, T-266 | no D-Bus half is planned (slots reach apps only as ordered virtual pads); rumble/battery API, chapter update (`controller-input.md`), sample |
| Text input | ask for the on-screen keyboard and get the text | none | whole capability (an `org.freedesktop.portal`-style call or a text-input protocol): unplanned |
| Display information | read the resolution, refresh rate, safe area, HDR state | none | whole capability, read-only: unplanned |
| Theme accent | read the accent and the light/dark/glass state to match the shell | none | whole capability, read-only: unplanned |
| Age rating and parental respect | read "this profile's age limit" to hide content in the app | none (T-211 has the limits, private) | whole capability, read-only flag: unplanned |
| Storage picker | choose a file or folder on the console or a USB drive | none (portal backend gap, `03` §4.4) | whole capability: unplanned |
| Content provider (owner, 2026-11-10, ADR-031) | publish its own items (episodes, albums, slots) with progress for Home's "Continue watching" and the console search; open the app at an item | T-420 | whole capability: planned |
| Game data hub | where ROMs, saves, states, captures live; identify a file; read now-playing/captures with a permission | ROMs: RUY-1357, RUY-1308 (ADR-048); the rest T-302..T-308 (ADR-020) | ROMs: built as `Platform1.Roms` (experimental), chapter [ROMs](roms.md), samples `samples/rom-reader` and `samples/chip8` (an emulator); the collection's management as `Platform1.RomsManage` (experimental, first-party only: the image's manager apps alone, no sample; RUY-1390), chapter [The ROM manager door](rom-manager-door.md); saves, states and captures: planned |
| Game settings (owner, 2026-11-12, ADR-035) | declare its settings in a file; publish their values; get the player's changes from the Ruya Hub on Resume | RUY-406, RUY-407, RUY-408 | whole capability: planned (the file format and the Hub panel first, the `Platform1` half after T-352) |

The list is approved, so the lead may now plan the unplanned capabilities (text input, display information, theme accent, age rating, storage picker) as tasks inside the charter; each is `Developer surface: public-API` with the Definition of done below. Nothing outside the list is planned without a new ADR line.

## Never public

Profiles, PINs and admin actions (the one exception: the manager door's admin members, open only to the image's own manager apps, rule 5); running a program outside the caller's sandbox, **a Windows program included** (an app uses the console's runner by mounting it and starting it itself, [Windows games](windows-games.md); no call starts it for the app, ADR-025); update and rollback; installing, uninstalling and permission overrides; writing any system setting (display mode, network, audio routing, power); telemetry; the shell's own state. If an app needs one of these, the answer is a portal-style *request* that the shell shows to the player (the player decides in the shell), never a call that acts.

## Tier C: data-only formats

No code, so no bus permission, and the safest way to extend the console. The format is public once its chapter says so:

| Format | Where described | State |
|---|---|---|
| Save, state, config and cache layout under `~/.var/app/<id>/` | [Saves and data](saves-and-data.md), `03` §4.5a | public, written |
| AppStream keys (`x-ruya-*`, content rating, controller support) | [AppStream metadata](appstream-metadata.md) | public, written |
| Game settings schema (`/app/share/ruya/settings.json`, ADR-035) | [Game settings](game-settings.md), `api/settings/game-settings.schema.json` | experimental, written (format only; delivering values to the console is Platform1, planned) |
| Sound themes (cues, ambient bed) | [Sound themes](sound-themes.md) | public, written, checker built |
| Controller profiles (the player's controls in games, exported to a USB drive; schema v1, `docs/specs/schemas/input-profile-v1.json`, RUY-42) | [Controller input](controller-input.md#the-players-controls-what-your-game-sees-is-already-remapped), `samples/controller-profile-example` | experimental, written (the service applies buttons, sticks and triggers; keys, mouse, layers and macros are planned, T-372) |
| `.play` packages | `05-play-packages.md` (epic T-228) | parked by the owner |
| System runners: extension ids (`org.ruyaos.Play.Runner.<Family><major>`, branch `1`) and `runner.json` as an app reads them from `/app/runners` (ADR-037, ADR-038) | [Windows games](windows-games.md), `samples/hello-runner`, `api/play/runner.schema.json` | experimental, written (GE-Proton in the image; the previous major and Wine stable are planned, RUY-915, RUY-37; no D-Bus call, ADR-025) |
| `runner.json` of a runner (format 1, ADR-037) | [Play packages](play-packages.md), `api/play/runner.schema.json`, `05` §6.2.1 | experimental, written (the parser and `ruya-pack validate` are built; the launcher that starts a runner through it is planned, RUY-901) |
| Theme, wallpaper and icon packs | none | unplanned |

## How a public thing is made

1. **Planning.** Every task header carries `Developer surface: none | internal | public-API | public-format` (default `none`; `docs/tasks/PLANNING.md`). The lead (as planner) sets it when the task is written; a missing field means `none`, and done tasks and tasks in flight are not changed. The owner approves only the capability **list** above, once; the lead places tasks inside it, and anything outside needs a Proposed ADR. A builder never decides or widens the surface: when a change, whatever the header says, touches a contract an app could reach, the builder tags it `experimental` and writes `possibly public: <what>` in the HANDOFF, and the lead decides at merge and writes the follow-up task.
2. **Contract first.** The D-Bus XML of a public method, signal or property carries the stability tag and a documentation annotation:

   ```xml
   <method name="Unlock">
     <annotation name="org.ruyaos.Stability" value="experimental"/>
     <annotation name="org.ruyaos.Since" value="1"/>
     <arg name="id" type="s" direction="in"/>
   </method>
   ```

   `Stability` is `experimental`, `stable` or `deprecated`; `Since` is the API level that introduced it (an integer). An element without the tag is private; a tag on the interface is ignored. `scripts/lint-dev-docs.ps1` fails on a bad value, a missing `Since`, or a tagged element whose `<Interface>.<Member>` no other chapter names in a code span (RUY-155). Contracts stay drafts until the first release (root `CLAUDE.md`).
3. **Definition of done adds** (on top of the root list): a paragraph in the right chapter of this folder, a minimal sample that `scripts/lint-dev-docs.ps1` compiles or runs against the mock (T-350, T-353), mock support so a developer can test off the console, and a conformance test that calls every public element, including the abuse cases. The harness exists once (RUY-158): the mock is `ruya-platform-mock`, the service's own code with a scenario identity, so a capability's mock support is its interface registered in the service (`Registry::served`) and its object in `mock::Objects` (behind the `dev-mock` feature); its conformance cases go into `services/ruya-platform/src/bin/ruya-platform-conformance/cases.rs`, and `dev.ps1 test` (and CI) fails with `no conformance case for <Interface>.<Member>` until every tagged element of `org.ruyaos.Platform1.xml` has one.
4. **Who does it.** The builder who implements the task writes the code, the chapter paragraph and the sample in the same commit; that is the cheapest moment and the author knows the behaviour. The builder is **not the only check**: `ruya-api-reviewer` (read-only, Sonnet, `.claude/agents/`) reads every diff that touches a public XML or this folder (and, as a backstop, any diff that touches app-reachable XML, a bus policy or Flatpak permissions even when the header says `none`, flagging the mismatch), for least privilege, abuse cases, per-profile privacy, naming and consistency, back-compatibility and documentation coverage. Before each release `ruya-devdocs-auditor` follows this guide as a new developer would (build the sample, call each documented API on the mock or the VM) and reports gaps as Inbox lines. The lead decides on the findings.
5. **Dogfooding.** A first-party app (epic T-248) may use **only** the public surface. If it needs something that is not public, that is an Inbox line proposing the capability, not a private back door. A first-party app is the cheapest proof that the documentation is enough. The manager door (`org.ruyaos.Platform1.RomsManage`, *experimental*, open since RUY-1390) is public and first-party only (ADR-048 A12, A12.2 points 6 and 7, owner 2026-11-29): its elements are tagged, documented ([The ROM manager door](rom-manager-door.md)) and covered by conformance cases, and the bus lets every profile user call it, but it admits only the apps the image lists in `/usr/share/ruyaos/platform/manager-apps` and installs in its own read-only installation, a list no app can extend, in an instance the console launched; the ROM Manager is its dogfood. That makes it the tier-B exception to "read-only" and to "never public: admin actions": its `FixMatch` and `SetSetting` change the collection for an admin, which no third-party app can reach. It has no sample (a sample would only show `not-allowed`).

## Versioning

- **API level.** One integer, `RUYA_API_LEVEL`, in `/usr/lib/os-release` (and `/etc/os-release`). It rises when a public element is added or changed. An app reads it at run time (or asks `Platform1`) to use a newer feature when present.
- **Minimum level in metadata.** An app declares the lowest level it needs in its AppStream file (`x-ruya-min-api-level`, built in the Store: [AppStream metadata](appstream-metadata.md) has the other `x-ruya-*` keys). The Store hides an app whose minimum is above the console's level and says why on its page; an installed app that no longer fits is flagged, not removed. The console's level starts at `0` ("experimental, no promise"); `ruya-store` reads it from os-release.
- **Changelog from the XML.** `scripts/api-changelog.ps1 <old-ref> <new-ref>` diffs the public elements of two versions of `api/dbus/*.xml` and lists added, changed, deprecated and removed elements by level (from the `apis.json` that `lint-dev-docs.ps1` writes; a changed argument list is listed under Changed with the old and new signature); the release notes embed it (T-351).
- **Deprecation.** After the first release: additions are allowed within a level; a change or removal needs `deprecated` for at least two levels first, a line in the changelog and a developer-guide note. Before it, everything is *experimental* and changes freely, but a change is still written to the changelog.

## What is public today

| Tier | Element | Stability | Where it is described |
|---|---|---|---|
| B | `org.ruyaos.Platform1.Lifecycle`: `Register`, `SaveDone`, `Background`, `Resume`, `Stopping` (`api/dbus/org.ruyaos.Platform1.xml`) | experimental, since level 0; in the image from 0.0.106 (RUY-157) | [Full screen and lifecycle](fullscreen-and-lifecycle.md#lifecycle-events-experimental) |
| B | `org.ruyaos.Platform1.Roms`: `RequestRomAccess`, `CancelRomAccess`, `RomAccessResponse`, `ListRoms`, `OpenRom`, `HeldChanged` (RUY-1455), `OpenRomArt` (RUY-1798; up to 32 entries a call, `a(ssh)`, RUY-2140, ADR-048 A33) (`api/dbus/org.ruyaos.Platform1.xml`) | experimental, since level 0; built (RUY-1357; `OpenRomArt` RUY-1798, its VM check `vm-platform-check.sh roms` pending), not in an image yet; the shell's card and picker are planned | [ROMs](roms.md), samples `samples/rom-reader` and `samples/chip8` |
| B (first-party only) | `org.ruyaos.Platform1.RomsManage`: `ListEntries`, `ListSystems`, `Candidates`, `FixMatch`, `Delete`, `StartImport`, `ListLocations`, `GetSettings`, `SetSetting`, `ListJobs`, `CancelJob`, `ImportAvailable`, `Play`, `OpenArt`, `DeleteArtwork`, `ManageResponse`, `EntriesChanged`, `JobChanged`, `ImportAvailableChanged`; `Move`, `AddLocation`, `RemoveLocation` and `LocationsChanged` declared, planned (`api/dbus/org.ruyaos.Platform1.xml`) | experimental, since level 0; built (RUY-1365, RUY-1677; `Play` RUY-1416; `OpenArt` and `DeleteArtwork` RUY-1834, `OpenArt` for up to 32 entries RUY-2140, ADR-048 A33), opened by RUY-1390 and in the image (`Play` from the image after RUY-1416, its VM check `vm-platform-check.sh manage` pending; `OpenArt` and `DeleteArtwork` from the image after RUY-1834, `vm-platform-check.sh manage` art pending); admits only the image's manager apps | [The ROM manager door](rom-manager-door.md); no sample (first-party only) |

**Who an app is (the trust boundary).** `Platform1` takes the caller's identity (app id, instance, profile) from its connection, never from an argument: the bus's credentials of the app's `xdg-dbus-proxy`, its `.flatpak-info` and its cgroup scope, checked against each other and against the pidfd of the process. The service an app talks to holds no privilege: a small helper without a bus reads those two files for it, and a `.flatpak-info` that the profile's user does not own is never read (ADR-022 decision 4). That is unforgeable for a **sandboxed** caller only. Code that runs unsandboxed as the profile's user can make a matching scope and a fake `.flatpak-info` (the same limit the freedesktop portals have), so nothing third-party may run unsandboxed as a profile, and the Store treats the Flatpak permissions that escape the sandbox (`--socket=session-bus`, `--talk-name=org.freedesktop.Flatpak`, talking to systemd) as "trusted as the profile". The player's Platform permissions live root-only per profile (`/var/lib/ruyaos/platform/profiles/<profile>.json`), out of reach of an app with home access.

**RuyaKit (planned for apps, experimental).** The console's QML module (ADR-015 A1/A2) exists as a module built from the shell's own sources (RUY-1404): the design tokens (`Theme`), the glass components, `Icon`, `FocusGlide`, `Badge`, `ProgressBar`, the buttons, the settings rows, `SettingsPane`, the hint bar, `TextEntry` with its on-screen keyboard, the tab bar and the dialog card (`TabBar`, `DialogCard`; RUY-1405), the game header and the page title (`GameHeader`, `PageTitle`; RUY-1552), the Art card with its art and glow (`ArtCard`, `AppArt`, the `ArtPalette` singleton; RUY-1480), the 2:3 Cover card and the base both cards share (`CoverCard`, `CardBase`, and `CardFacts`, an item's title and states as one object; RUY-1954, experimental: the base gives each card the public properties `facts`, `artHeight`, `artRadius`, `artContent`, `monogramTop`, `cropKeep` and `decodeSize`), the cover grid and the rule of a card's picture ([Cover cards](cover-cards.md); `CoverGrid`, the `CoverArt` singleton, and `CoverCard`'s `art` and `game`; RUY-2082, experimental: `CoverCard` is the card of every game and app, `ArtCard` is for what is not an item), the system tile (`SystemTile`; RUY-1553), the filter bar with its pills and sheets (`FilterBar`, `FilterChip`, `FilterSheet`; RUY-1912, experimental: its groups are data), and what an app's host needs beside them (RUY-1568): the hint shade under a hint bar (`HintShade`), the size formatter (`Format.bytes`), the C++ `LanguageLoader` (the UI language: the default locale, the app's catalogue and the kit's, retranslated live, following `ThemeSource.language`) and, for an app's test runner only, the static library `RuyaKitTestSupport` (the `windowGuard` of its tests) (the list is in `docs/specs/04-design-system.md` §5). They follow the host through three read-only singletons (RUY-1469): `ThemeSource` (theme, quality tier, UI size, reduced motion, safe area, language), `Sfx` (the UI sound cues the controls play; silent without a host) and `InputSource` (the active controller family and its Confirm button, for the glyphs). A picture that is not a local file reaches `ArtPalette` only through a host's fetcher for its URL scheme (`RuyaKit::setArtFetcher`, experimental; RUY-1480): the shell serves http and https, an app's host none yet, so remote art stays a placeholder there. It is API level 0.x and **not available to apps yet**: it reaches an app only with the `org.ruyaos.Platform` runtime extension, which also brings the app-side providers of these singletons in its third artifact, the C++ library `RuyaAppHost` (ADR-015 A4; experimental, internal): an app's `main()` calls `RuyaAppHost::install()`, which today makes `ThemeSource` follow the console's `ui.json` (RUY-1783), makes `InputSource` follow it too and starts the app's pad reader, which reads seat 1's virtual pad `ruya-input/pad1` and sends its navigation keys to the focused window (RUY-1788; experimental, internal, VM check pending), and plays the controls' `Sfx` cues from the sound theme the extension bundles at `ui.json`'s `uiSoundGain`, through the runtime's QtMultimedia and the profile's sound server (RUY-1785; experimental, internal, VM check pending: an app that wants them adds `--socket=pulseaudio` (this grant is sound AND microphone on the profile's pulse server, ADR-010; it is the documented route for any app that plays sound), without it the cues are silent and one line is logged; no ambient bed, startup cue or ducking). `InputSource.acceptPosition(family, mode)` (experimental, since level 0; RUY-1788) answers which button confirms, `south` or `east`, on a pad of that family under a Confirm mode, by the console's one table; `ui.json`'s `pad1Confirm` (experimental draft schema `docs/specs/schemas/ui-v1.json`) is read only through the kit. Do not build against it yet. *Planned, experimental:* the image now ships that extension (`org.ruyaos.Platform//0`, RUY-1643) for its own first-party apps only, in its read-only `ruyaos` installation: its layout (`qml/RuyaKit`, `qml/RuyaPlatform`, `lib/`) and the extension point an app declares (`directory=ruyaos`, `version=0`, `add-ld-path=lib`, `no-autodownload=true`, `QML_IMPORT_PATH=/app/ruyaos/qml`) are internal until the app template (RUY-111) publishes them.

**RuyaPlatform (planned for apps, experimental; RUY-1407).** The extension's second QML module (ADR-015 A3.1), built from `shell/kit/platform` beside RuyaKit: the `Platform1` bindings, one singleton per interface, each one to one with `api/dbus/org.ruyaos.Platform1.xml` (one member table, checked against the XML by `tst_platform_contract`) and each with a mock backend that answers as the service does, so an app's QML tests run offscreen (`RUYA_SERVICES=mock`). `Lifecycle` binds the public interface ([Full screen and lifecycle](fullscreen-and-lifecycle.md#lifecycle-events-experimental)). `RomsManage` binds the manager door, public but first-party only ([The ROM manager door](rom-manager-door.md): the service admits the image's manager apps alone, so for any other app every call is `not-allowed`). Like RuyaKit it reaches an app only with the runtime extension (Kit-3): do not build against it yet.

Nothing else in tier B. In tier C: the layouts and keys in the table above. Everything else that this guide mentions (the Guide button, the `SIGTERM` contract (stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s), the freedesktop portals the Flatpak runtime ships) is behaviour of the platform, documented in its own chapter.

## Retrofit audit of the open tasks (2026-11-08)

One-time audit by the lead: T-245 to T-247, T-262 to T-268, T-217, T-248 to T-259, the hub, retro-achievement, saves, play-package and multitasking tasks, and the todo tasks that touch app-reachable behaviour. Each open task below now has a `Developer surface:` field in its header; where a doc, sample or mock piece is missing, its Hints say so.

| Task | Surface | Missing doc / sample / mock |
|---|---|---|
| T-245 notifications | public-API | chapter, sample, mock for developers, conformance |
| T-246 achievements | public-API | mock for off-device tests, conformance; reconcile its own portal with `Platform1` |
| T-247 play statistics (done) | internal | the app-facing half is T-306 |
| T-279, T-275 lifecycle | public-API / internal | chapter update, sample, mock, conformance |
| T-217 virtual gamepad | public-API (evdev) | chapter update, sample |
| T-262 wake by controller | internal | none |
| T-263 spec, T-264 registry, T-265 UI, T-267, T-268 | internal / none | none (not seen by apps) |
| T-266 virtual pads per slot | public-API (evdev) | `controller-input.md` update, sample reading pad order, conformance |
| T-248 epic and apps T-253..T-259 | none | the dogfooding rule is added to T-248; T-259 uses the hub, not private services |
| T-250 platform spike (ADR-015) | public-API | ADR-015 Accepted (the `org.ruyaos.Platform` runtime extension carries the client bindings); the spike answers the open questions |
| T-251 RuyaKit | public-API | chapter and sample if it is a runtime extension |
| T-252 app template | public-format | none (it is the sample) |
| T-302 hub epic, T-304 `GameData1`, T-306 now-playing | public-API | re-seat behind `Platform1`; T-308 owns chapter and sample |
| T-305 captures, T-311 saves for external emulators | public-API | chapter paragraph, conformance |
| T-309, T-310 saves manager | internal / none | none |
| T-316 RA hand-over | public-API | what an emulator is handed is a contract: chapter, sample |
| T-228 `.play` epic, T-230, T-233, T-243 | public-format | covered by T-243 once unparked |

## Sources

Checked on 2026-11-08 against: `docs/specs/00-overview.md` (ADR-015 and ADR-016 are Accepted since 2026-11-08; ADR-017, ADR-020 and ADR-022), `docs/specs/03-services-and-apps.md` §4.4 to §4.6, `docs/tasks/PLANNING.md`, `.claude/agents/ruya-api-reviewer.md` and `ruya-devdocs-auditor.md`, and the open tasks named in the audit. Nothing described as planned here exists yet. Updated on 2026-11-23 for RUY-158 (the harness: `services/ruya-platform/src/mock.rs`, the two developer binaries, `scripts/conformance.sh`, `samples/platform-demo`) and for RUY-1098: `api/dbus/org.ruyaos.Platform1.xml` and `services/ruya-platform` (identity, permissions, Lifecycle).
