# Play packages (`.play`)

How to package a game as a `.play`: one folder or one `.play.zip` that holds the game, what it runs on, its art, a permission request and a signature, so a player can copy it to a USB stick and install it with a controller. The short version: **run `ruya-pack init`, put your game in `payload/`, list your art and permissions in `play.json`, run `ruya-pack build`, then `keygen` and `sign`. `ruya-pack validate` tells you what the console will say, before the console does.**

*Checked against the code and specs as of 2026-11-18; what a console installs and starts as of 2026-12-23. Items marked **planned** are not built yet.*

**What exists today, and what does not.** All of it is [experimental until the first release](../specs/05-play-packages.md). The format, the verifier and the developer tool (`ruya-pack`) are built and tested. On a console, "Install from USB" shows a package and installs it (`ruya-play`, `org.ruyaos.Play1`): it inspects and unpacks it in an unprivileged sandbox without network, checks it again as root and installs it as the system Flatpak app `play.<your id>`. The launcher (`ruya-play-launch`, in the image) then starts it. So this chapter takes you from an empty folder to a game that runs on your console ([Testing on a console](#testing-on-a-console)). Update feeds and a store for packages are not built; where a step needs an unbuilt part it says **planned**.

**Your package gets exactly the permissions it asks for, under its trust tier's ceiling (RUY-851).** The console writes the sandbox from the closed vocabulary below and nothing else: every game gets IPC, the display (Wayland, or X11 for the `wine` and `proton` runners), sound (PulseAudio) and the GPU (`dri`), and each permission you ask for adds its own lines (for example `network: true` adds the network). Nothing in `run.env`, `reasons` or a field of your own can add a sandbox permission. *Checked on a console image in a virtual machine (`flatpak info --show-permissions`).*

## What a package is, and is not

A `.play` is a **container for a Flatpak app plus art and policy**. The console unpacks it into its own Flatpak sandbox under the id `play.<your id>`; the sandbox is the security boundary, not the package and not Wine.

| | Flatpak (the [Getting started](getting-started.md) route) | `.play` |
|---|---|---|
| What you ship | a Flatpak built with `flatpak-builder` against a runtime | a folder or zip with your files, no build step on the console |
| Windows games | you build and bundle Wine yourself | the manifest names a runner (`wine`, `proton`) and where it comes from |
| Distribution | Flathub, the `ruyaos` remote, your own repository | a file: USB stick, a download, later a store |
| Art, controller and age data | AppStream metadata | `play.json` (same ideas, one file) |
| Permissions | Flatpak permissions, shown as "High risk" when broad | a **closed list** (below); anything not in it cannot be asked for |
| Updates | the Store | by hand; a store and a signed feed you host are planned |

A `.play` is **not** an installer: installing runs nothing from the package. No script, hook or "setup.exe" runs when the player presses Install. The only code that ever runs from a package runs at launch, inside the sandbox, as the player's profile user. It is also not a new runtime or a new sandbox, and it cannot ask for the host filesystem, the session bus or a portal override. If your app needs those, it is a Flatpak ([Publishing](publishing.md)).

## From an empty folder to a signed package

Every command below is real `ruya-pack` output as of the date above. The tool is one program that needs nothing installed on an x86_64 Linux PC; a download is **planned**. Until then build it from the RuyaOS repository: `scripts/dev-tools.sh` makes that program ([how](testing-and-debugging.md#testing-the-platform-api-off-the-console)), `cargo build -p ruya-pack` in `services/` one for your own system (also Windows and macOS).

```sh
ruya-pack init mygame --id com.example.mygame --name "My Game"
```

`init` writes `play.json`, a `README.txt` that explains it (JSON has no comments), `art/icon.png` (a 64x64 **placeholder**), and `payload/run.sh`. Now:

1. Copy your game into `payload/` and change `run.command` in `play.json` to start it.
2. Replace `art/icon.png` with your own **512x512 or larger, square** image. Until you do, the tool says `art.too_small`.
3. Edit the rest of `play.json` (the [field reference](#field-reference) lists every field).

```sh
ruya-pack build mygame -o mygame.play.zip
```

`build` writes `play.files` (the sorted list of every file with its SHA-256), builds a deterministic zip (the same input gives the same bytes) and then validates it. Run it again after every edit; a package validated before `build` fails with `package.no_table` because the list does not exist yet.

```sh
ruya-pack keygen mykey
ruya-pack sign mygame.play.zip --key mykey.key
ruya-pack validate mygame.play.zip
ruya-pack inspect mygame.play.zip
```

`keygen` writes `mykey.key` (secret) and `mykey.pub` and prints the key id. `sign` writes `play.sig` into the zip and checks it with the console's own verifier before saving. `validate` is the full check; `inspect` prints what the console will show the player: the signer and tier, the permissions in plain words, the size and the runner. The last lines of a good run read:

```text
signed com.example.mygame build 1 with key f95fe7ef9e0e86e3b7dca9d0720c30f9
com.example.mygame 0.1.0 (build 1): 4 files, 1 MB installed
ok: the package passes every check that runs off the device
```

Every command takes `--json` for a machine-readable result (`{ "schema": 1, "ok": ..., "problems": [ { "code", "path", "message", "fix" } ], "warnings": [...] }`) and the exit code is `0` ok, `1` problems found, `2` usage, `3` I/O. Warnings never change the exit code. `ruya-pack` links the same crates the console verifies with, so **a package the tool accepts is a package the console's verifier accepts**.

## Layout

```text
Star Hopper.play/
  play.json       the manifest (required, at most 1 MiB)
  play.files      the file table: every file with its size and SHA-256 (written by ruya-pack build)
  play.sig        your signature (written by ruya-pack sign)
  art/            icon, hero and the other art
  payload/        the game, any layout
  components/     a bundled runner, such as components/wine/ (optional)
  licences/       licence texts and source offers for bundled third-party code
  README.txt      optional
```

- A package holds **only regular files and folders**. A symlink, hard link, device or FIFO makes it invalid (USB sticks formatted exFAT or FAT have none). If your game needs links, `ruya-pack build --links-as-data` records a relative link that stays inside the same top-level folder as data, and the console recreates it.
- The top-level names `.ref`, `launcher`, `runners` and `share` are the console's: a package may not have them at its top (the folder or anything below it; `table.reserved_top_level`). `payload/share/` is fine. A `wine` or `proton` package may also have nothing in `lib/i386-linux-gnu/`, where the console mounts the runtime's 32-bit libraries (`run.lib_i386_reserved`); a native package may use that folder. An update that switches a game from `native` to `wine` or `proton` must not carry `lib/i386-linux-gnu/` over.
- `/app/runners/` exists in every installed game, may be empty and is read-only. The console's system runners are mounted there (GE-Proton 11 and Wine 11 stable, built by RUY-34 and RUY-37; see "The OS's Windows runners" below), but its folder names and contents are not an API: the launcher picks the runner (05 section 6.2), and a package must not use a path into `/app/runners/`.
- Names are relative, use `/`, and must stay unique even when letter case is ignored (exFAT and Wine). `build` tells you which two files collide.
- A file of 4 GiB or more cannot be copied to a FAT32 stick. `build` warns (`size.fat32`); tell your players to use exFAT.
- The executable bit is recorded in `play.files`. On Windows, `build` marks a file that starts with `#!` or an ELF header, or one you name with `--exec payload/start`.

## An example

This is the manifest of the native sample ([`samples/hello-play-native/`](../../samples/hello-play-native/README.md)), which the checks below run on:

```json
{
  "format": 1,
  "id": "org.example.helloplaynative",
  "name": { "en": "Hello Play Native" },
  "version": "1.0.0",
  "build": 1,
  "summary": { "en": "A tiny native Linux game packaged as a .play." },
  "description": { "en": "Move a square, collect coins, keep the best score.\n\nThe sample for the .play developer guide: a native game with a controller, saves and no permissions beyond input." },
  "developer": { "name": "RuyaOS contributors" },
  "release_date": "2026-11-17",
  "genres": ["arcade"],
  "tags": ["sample"],
  "languages": ["en"],
  "players": { "min": 1, "max": 1, "modes": ["single"] },
  "controller": "full",
  "controller_pads": "match",
  "licence": { "package": "CC0-1.0" },
  "requirements": { "arch": "x86_64", "min_ram_mb": 512 },
  "art": { "icon": "art/icon.png", "hero": "art/hero.png" },
  "run": {
    "runner": "native",
    "command": ["${payload}/hello-game"],
    "cwd": "${payload}",
    "launch_mode": "fullscreen"
  },
  "permissions": {
    "network": false,
    "input": "controllers+keyboard-mouse"
  },
  "data": { "saves": ["data:saves"] }
}
```

Every JSON block in this chapter that is a whole manifest is checked against [`api/play/play.schema.json`](../../api/play/play.schema.json) by `scripts\lint-dev-docs.ps1`. The schema states shapes, vocabularies and numbers; `ruya-pack validate` applies the rules a schema cannot (the file table, path rules, that the files you name exist, reserved ids and names).

## Field reference

Required: `format`, `id`, `name`, `version`, `build`, `art` and `run` (with `art.icon`). Text is **plain text** ([the rules](#text)): no markup, no links in the text, no control or invisible characters (they are refused, not stripped). A "localized" field is a map of BCP-47 language tags to text and must have `"en"`. Unknown keys are ignored, **except** under `permissions`, `run` and `components`, where an unknown key is an error. A key named twice is an error (`json.duplicate_key`). The list of fields below is compared with the schema by a test (`services/ruya-pack/tests/guide.rs`), so it cannot drift.

| Field | Rule |
|---|---|
| `format` | The major version of the format: `1`. A console that does not know it says "needs a newer RuyaOS". |
| `id` | Reverse-DNS, at least three parts, letters, digits, `_` and `-`, no part starting with a digit, at most 120 bytes. `play.<id>` must be a valid Flatpak id, so `-` is allowed only in the **last** part. Not `org.ruyaos.` or `play.` (reserved). It is the identity of your app for ever; a changed id is a different app. |
| `name` | Localized, at most 60 characters. A name that looks like a system name (Settings, RuyaOS, Store, Home, Guide, Update) is refused. |
| `version` | Display text, at most 32 characters. |
| `build` | A positive integer that **only increases**. Update order uses it, not `version`. |
| `summary` | Localized, at most 140 characters. |
| `description` | Localized, at most 4000 characters; a blank line separates paragraphs. |
| `developer` | `name` (at most 80 characters) and an optional https `url`. Self-asserted: shown next to the signature, never as proof. |
| `developer.name` | The display name. |
| `developer.url` | An `https://` address. |
| `publisher` | Same shape as `developer`. |
| `publisher.name` | The display name. |
| `publisher.url` | An `https://` address. |
| `release_date` | `YYYY-MM-DD`. |
| `genres` | At most 4 from a closed list (action, adventure, arcade, platformer, puzzle, racing, role-playing, shooter, simulation, sports, strategy, fighting, music, party, family, sandbox, horror, visual-novel, retro, utility, other). The first sets the tile colour. |
| `tags` | At most 12 free tags of at most 24 characters. |
| `languages` | At most 30 language tags the game supports. |
| `players` | How many play: `min`, `max` (1 to 64) and `modes`. |
| `players.min` | The fewest players. Required when `players` is present. |
| `players.max` | The most players. Required when `players` is present. |
| `players.modes` | Any of `single`, `local`, `online`. |
| `controller` | `full`, `partial` or `none`: the same meaning as `x-ruya-controller` ([Controller input](controller-input.md)). The Store's gamepad filter reads it. |
| `controller_pads` | `match` or `xbox`: which controller your game is to see ([Which controller your game sees](controller-input.md#which-controller-your-game-sees-experimental)). Leave it out unless the console's own rule is wrong for your game. A console from before this key ignores it. Check the spelling: a misspelt key is ignored too, not refused. *Experimental, built RUY-2303: the console reads it at each start of your game, after the player's own choice; checks in the VM and on hardware pending.* |
| `age_rating` | OARS 1.1 content answers, as in AppStream ([AppStream metadata](appstream-metadata.md)). Missing means "Not rated", never "All ages". |
| `age_rating.scheme` | Always `oars-1.1`. Required when `age_rating` is present. |
| `age_rating.content` | A map of OARS attribute to level, for example `"violence-cartoon": "mild"`. |
| `licence` | The licence of the package contents. |
| `licence.package` | An SPDX id, or `LicenseRef-proprietary`. |
| `licence.terms_url` | An `https://` address of your terms. |
| `links` | At most 12. The console shows them as text and a QR code and never opens them. |
| `links[].kind` | One of `homepage`, `support`, `manual`, `source`, `community`, `store`, `privacy`, `changelog`, `donate`, `other`. |
| `links[].url` | `https://` only. |
| `requirements` | Facts for the "can this run here" check. The installed size is **computed** from `play.files`; do not declare it. |
| `requirements.arch` | `x86_64` (the only value in format 1). |
| `requirements.min_ram_mb` | Memory the game needs, in MB. |
| `requirements.gpu_api` | `vulkan` and/or `opengl`. |
| `art` | The art slots; see [Artwork](#artwork). |
| `art.icon` | Required. Path under `art/`, PNG or WebP. |
| `art.logo` | Optional title logo, for the Home hero and the game page: one path, or a map from language tag to path (a different logo per language, at most 30). |
| `art.hero` | The big 16:9 picture. Needed to be placed on Home. |
| `art.cover` | Optional 2:3 poster. |
| `art.screenshots` | Optional; when present, 1 to 20 screenshots (an empty list is `art.no_screenshots`). |
| `art.screenshots[].file` | A path under `art/`. |
| `art.screenshots[].caption` | Localized, at most 100 characters. |
| `art.trailer` | Optional video. |
| `art.trailer.file` | WebM or MP4 under `art/`. |
| `art.trailer.poster` | A 16:9 still for the trailer: its card on the game page, and what shows until it plays. Without one the console shows your hero art, else the cover. |
| `art.preview` | Optional muted loop for the Home hero, no audio track. |
| `components` | The runners your game needs (at most 16); see [Choosing a runner](#choosing-a-runner-source). |
| `components[].id` | Your name for it (lower case, at most 32 bytes); `run.component` refers to it. |
| `components[].type` | `wine`, `proton`, `emulator` or `engine`. |
| `components[].source` | Where the runner comes from: `bundled`, `system`, `prefer-system`, `prefer-bundled` or `newest`. |
| `components[].min` | The lowest version you accept (needed for `system`, `prefer-system`, `newest`). |
| `components[].tested` | The version you tested; shown to the player, not enforced. |
| `components[].max_major` | Optional: skip a system runner of a higher major version. Enforced. |
| `components[].bundled` | Describes the runner you ship in the package. |
| `components[].bundled.path` | Where it lives, under `components/`. |
| `components[].bundled.version` | Its version. |
| `components[].bundled.licence` | Its SPDX licence. |
| `components[].bundled.source_url` | Where its source can be downloaded (required for copyleft licences). |
| `run` | How to start. Exactly one per package. |
| `run.runner` | `native`, `wine`, `proton`, `emulator` or `engine`. |
| `run.component` | The `id` of the component that runs it (not for `native`). |
| `run.command` | An **argument list**, never a shell string. Placeholders: `${payload}`, `${component:<id>}`, `${data}`, `${config}`, `${prefix}`, `${disc}`, *experimental* `${game}` (only with `run.writable`) and *experimental* `${rom}` (only with `requires.rom`; [Ports that need the player's ROM](#ports-that-need-the-players-rom)). |
| `run.cwd` | Working directory, usually `${payload}`. Must start with a placeholder (`${payload}`, `${data}`, `${config}`, `${prefix}`, `${game}` or `${component:<id>}`), optionally followed by `/` and a path without `..`. |
| `run.writable` | *Experimental (ADR-040).* Folders of `payload/` the game writes into, such as `["System", "Save"]`; see [A game that writes next to its program](windows-games.md#a-game-that-writes-next-to-its-program). It adds the placeholder `${game}` and the save root `game:`. |
| `run.env` | Extra environment variables. A deny list applies: the variables the platform sets (`PATH`, `HOME`, `WINEPREFIX`, `LD_*`, `XDG_*`, `SDL_*`, ...) are refused with `env.reserved`; `WINEDLLOVERRIDES`, `DXVK_*` and `PROTON_*` pass (with the `wine` runner, `WINEDLLOVERRIDES` is joined with `mscoree,mshtml=`, see [Choosing a runner source](#choosing-a-runner-source); *experimental, RUY-2417*. With the `proton` runner, `PROTON_DISABLE_HIDRAW`, `PROTON_STEAMINPUT_FALLBACK` and `PROTON_STEAMINPUT_XINPUT_FALLBACK` have no effect: the console decides how a game reads its pad; *experimental, RUY-2338*). Names match `[A-Z][A-Z0-9_]*` (at most 64 characters), values are at most 1024 bytes without control characters, at most 64 variables. The full deny list is `PATH`, `HOME`, `DISPLAY`, `XAUTHORITY`, `WINEPREFIX`, `WINESERVER`, `WINELOADER`, `WINEDLLPATH`, `WINEARCH`, `TMPDIR`, `GCONV_PATH`, `LOCPATH`, `NLSPATH`, `PWD`, `UMU_ID` and every name starting `LD_`, `XDG_`, `FLATPAK_`, `DBUS_`, `WAYLAND_`, `PULSE_`, `PIPEWIRE_`, `SDL_`, `STEAM_COMPAT_`, `PRESSURE_VESSEL_`, `VK_`, `MESA_`, `LIBGL_`, `GST_`, `QT_`, `GTK_`, `GDK_`, `GIO_` or `RUYA_`. |
| `run.launch_mode` | `fullscreen` (default), `gamescope` or `default`. |
| `run.exit_codes` | *Experimental (ADR-060).* The exit codes that are a normal end of your game, such as `{ "42": "ok" }`: at most 16, each `"1"` to `"124"`; the only value is `"ok"`. See [How your game ends](#how-your-game-ends). |
| `run.prefix` | The Wine prefix settings (Windows runners). |
| `run.prefix.arch` | `win32` or `win64`. |
| `run.prefix.template` | A prefix you ship, copied on first run. Must not contain a folder named `dosdevices`. |
| `run.prefix.epoch` | An integer you raise when an update needs a fresh prefix; the console backs up `data.saves`, rebuilds the prefix and restores them. |
| `run.setup` | First-run steps, at most 16; see [Wine prefix and saves](#wine-prefix-and-saves). |
| `run.setup[].id` | A name for the step. |
| `run.setup[].command` | An argument list, like `run.command`. |
| `run.setup[].once` | `true`: run once per prefix (once per profile for a runner without a prefix). Without it the step runs at every launch, before the game. |
| `run.discs` | Ordered disc images, for emulated games; at most 16, no repeats, each starting with `payload/`; `${disc}` is the first. |
| `permissions` | What you ask for; see [Permissions](#permissions-and-what-each-costs-the-player). |
| `permissions.network` | `true` or `false` (default `false`). |
| `permissions.input` | `controllers`, `controllers+keyboard-mouse` (default) or `all-devices`. |
| `permissions.removable_media` | `none` (default), `read` or `write`. |
| `permissions.multiarch` | `true` for 32-bit Windows programs. |
| `permissions.gamemode` | `true` to ask the system to prioritise the game. |
| `permissions.realtime` | `true`, same effect as `gamemode`. |
| `permissions.devel` | `true` to allow ptrace (rare anti-tamper). High risk. |
| `permissions.platform` | *Experimental.* What your game asks of the console: a list of the words `lifecycle` ([below](#asking-to-be-told-when-you-are-paused-or-closed)) and `players` ([below](#asking-who-is-playing)). |
| `permissions.reasons` | A map of permission key to a short localized reason (at most 120 characters), shown next to it. |
| `requires` | *Experimental.* What your package needs from the player's console; see [Ports that need the player's ROM](#ports-that-need-the-players-rom). Strict: a key the console does not know is refused (`requires.unknown_key`). |
| `requires.rom` | A list of exactly one entry (`requires.rom_empty`, `requires.rom_too_many`): the game whose ROM you need. A disc set is one entry. |
| `requires.rom[].system` | A system id of the console's `systems.toml` (`nes`, `chip8`, ...): 1 to 32 of `a-z`, `0-9` and `_`, not `all` or `manage` (`requires.system_invalid`); one the console does not know is refused at install (`requires.system_unknown`). |
| `requires.rom[].name` | The game's name, a localized map (`en` required, at most 60 characters, plain text), for "Needs your copy of <name>". |
| `requires.rom[].dumps` | The good dumps you support, 1 to 16 (`requires.dumps_empty`, `requires.dumps_too_many`), the one you prefer first. Each is an object with the three keys below and no other. |
| `requires.rom[].dumps[].sha1` | The dump's SHA-1, 40 lowercase hex digits, no two alike (`requires.sha1_*`). [Which hash to list](#which-hash-to-list) says which file's it is. |
| `requires.rom[].dumps[].label` | Optional: what the catalogues call this dump, `USA` or `Europe, Rev 1`: 1 to 32 characters of plain text on one line. It is a name, not a sentence, so it is one text for every language, not a localized map. The console shows it on your game's own page, next to the copy the player has, and nowhere else. |
| `requires.rom[].dumps[].size` | Optional: that dump's file size in bytes (a set's: its primary file's), shown to the player. Never checked. |
| `data` | Where your saves are, for backup. |
| `data.saves` | Up to 32 paths with a root name: `data:` (your `$XDG_DATA_HOME`), `config:`, `prefix:` (inside the Wine prefix) or `game:` (inside the `run.writable` folder tree, *experimental*). Each is at most 1030 bytes and has no `..` or `.` part and no `\`. |
| `data.cache` | The same rules, for things that can be rebuilt (never backed up). |
| `update` | (planned) A self-hosted feed; see [Updates](#updates). |
| `update.feed` | The https address of your signed feed. |
| `update.channel` | A channel name, for example `stable`. |

### Text

One rule holds for every text of the package: names, summary, description, version, tags, captions, permission reasons, a dump's label. The console refuses a text that breaks it; it never changes one.

- **Something to see** (`text.empty`): at least one visible character. White space is none, nor are the characters that draw nothing of their own: U+2800 (the empty Braille cell), U+FFFC, U+13441, U+13442 and U+1D159. A character that Unicode 16 has not assigned does not count either; next to others it is accepted.
- **No control and direction characters** (`text.control`, `text.bidi`): a line break is fine in `description`.
- **No invisible characters** (`text.zero_width`): everything Unicode calls default-ignorable or a format character is refused, such as the zero-width space, the soft hyphen, the Hangul fillers, U+034F, the Mongolian selectors and the tag characters. Accepted are only the Arabic, Syriac and Kaithi number and verse signs, which are drawn, and, in their place, the joiners and the variation selectors below. The emoji flags of England, Scotland and Wales are made of tag characters, so they are refused.
- **Joiners join** (`text.zero_width`): U+200C and U+200D are allowed between two visible characters, as Persian, Hindi and emoji such as a family need them, also with marks in between; not at the start or end of a text, next to a space, or two in a row.
- **One variation selector** (`text.zero_width`): U+FE00 to U+FE0F and U+E0100 to U+E01EF are allowed directly after a visible character, one for each.
- **No private use characters and noncharacters** (`text.private_use`): U+E000 to U+F8FF, U+FDD0 to U+FDEF, U+F0000 and above, and the last two code points of each plane. They mean something in one font only.
- **Marks stand on a character, at most 6 in a row** (`text.marks`): a combining mark at the start of a text or after a space would be drawn over what stands beside the text, and a stack over the lines above and below. To show a mark alone, put it on the dotted circle U+25CC. Vietnamese, Thai, Arabic with vowel marks, Hindi, Hebrew and Burmese stay within 6. The marks are counted as you wrote them, without normalising; a variation selector counts, and a joiner does not start a new count.
- **No markup and no links** (`text.markup`, `text.link`): no `<b>`, no `://`.

Some real spellings use a character the rule refuses. Write them like this:

| Refused | Write instead |
|---|---|
| Malayalam: a chillu made with U+200D at the end of a word | Its own letter, U+0D7A to U+0D7F |
| Bengali: khanda ta made with U+200D at the end of a word | Its own letter, U+09CE |
| Arabic: heh with U+200D at the end, as in the sign of the Hijri year | Heh and a tatweel, U+0647 U+0640 |
| Mongolian script: the vowel separator U+180E and the selectors U+180B to U+180D and U+180F | No exact spelling: leave the character out, which changes the shape of the letter, or write Mongolian in Cyrillic |
| Hebrew, Arabic: the direction marks U+200E, U+200F and U+061C | Leave them out, and word the text so that a number, a bracket or a Latin name does not stand at its edge |
| Hebrew: U+034F between points or accents | Leave it out |
| Khmer: the inherent vowels U+17B4 and U+17B5 | Leave them out; they are never drawn |
| Any language: the soft hyphen U+00AD | Leave it out; lines break at spaces |

[`play.schema.json`](../../api/play/play.schema.json) cannot tell marks and unassigned characters from others and stops at U+FFFF. So it also takes a mark with nothing to stand on, a stack of marks, a joiner at the end with only marks after it, a variation selector after a mark, a text of unassigned characters alone, and the refused characters beyond U+FFFF, such as the tag characters; only `ruya-pack` and the console check those.

## Artwork

The art slots are the contract between you and the shell. The shell never shows a raw file: the importer decodes each image in a helper, checks size and shape, strips metadata, converts to sRGB and re-encodes it. A **broken** `icon` or `hero` refuses the package; a missing optional slot just uses the generated tile.

| Slot | Format and size | Used for |
|---|---|---|
| `icon` | PNG or WebP, **square**, 1024x1024 recommended, 512x512 at least, RGBA, at most 2 MB. Full bleed: the shell rounds the corners itself, so do not pre-round. | Library rows, Store, toasts. **Required.** |
| `logo` | PNG or WebP with transparency, at least 256 px high, at most 4:1 wide, light colours, at most 2 MB. Leave no transparent margin around the title: it shows as an inset. | The title on the Home hero and on the game page. Optional (your `name` is used as text). |
| `hero` | WebP, JPEG or PNG, **16:9** (within 1 %), 3840x2160 recommended, 1920x1080 at least, at most 8 MB. | Home hero, the 16:9 card, the launch splash, the page backdrop. |
| `cover` | WebP, JPEG or PNG, **2:3**, 1200x1800 recommended, 600x900 at least, at most 4 MB. | The Library grid; behind a game on Home when it has no hero and no screenshot. |
| `screenshots[]` | 16:9, at least 1280x720, at most 4 MB each, 1 to 20. | The detail page; the first one behind a game on Home when it has no hero. |
| `trailer` | WebM (VP9 or AV1, Opus) or MP4 (H.264, AAC), at most 120 s, 1080p60, 80 MB. An optional `poster`: PNG, WebP or JPEG, 16:9, at least 1280x720, at most 4 MB. | The detail page. |
| `preview` | WebM or MP4 **without audio**, at most 15 s, 720p30, 8 MB. | A muted loop on the Home hero. |

No animated images (GIF, APNG, animated WebP), no SVG, no EXIF (it is stripped). A colour profile is converted to sRGB and dropped; one that cannot be read, or is not RGB, is refused (`art.colour_profile`). A store-bound package carries no ads, price, rating or "buy now" in its art or text.

### Composing the hero

Home draws the first of these behind a game: `hero`, the first of `screenshots[]`, `cover`. Behind an app it draws `hero` only, never a screenshot or the cover.

The shell lays text and cards over the hero. Keep the subject where nothing covers it:

```text
+-----------------------------------------------------------+  top
| title block   |                                           |
| and a dark    |      KEEP THE IMPORTANT PICTURE HERE      |
| scrim cover   |      right two thirds,                    |
| the LEFT      |      upper three quarters                 |
| THIRD         |                                           |
|               |                                           |
+-----------------------------------------------------------+  3/4 down
| the row of cards covers the BOTTOM QUARTER                |
+-----------------------------------------------------------+  bottom
 0            1/3                                         1
```

- Put faces, logos and the focal object in the right two thirds and above the bottom quarter.
- Make the left third and the bottom quarter quiet: sky, ground, blur. Detail there is covered anyway.
- Draw for 3840x2160 but check at 1920x1080; the console writes both sizes and never upscales.
- Leave the title out of the hero if you give a `logo`: the shell puts the logo on top.

### The icon safe area

The icon is used from 128 px up to 512 px and masked to a rounded square. Keep the subject inside the **centre 80 %** (for 1024x1024, inside the square from 102 to 922) and let the background run to the edges.

The two samples carry art made by a script (`make-art.py` in each sample, Python standard library only, public domain), so you can copy a file that is known to pass.

## Choosing a runner source

`native` games need no component. A Windows game names a component of `type: wine` or `proton`, and `source` says where that runner comes from. It is a size against compatibility choice:

| `source` | The player gets | Size cost | Compatibility | Needs |
|---|---|---|---|---|
| `bundled` | only your copy, always | big (a Wine is typically hundreds of megabytes) | the one you tested, never changes | `bundled` block |
| `system` | only the OS's runner of that type, at least `min` | none | follows the OS: fixes arrive, so can regressions | `min` |
| `prefer-system` | the OS's runner if present and at least `min`, else your copy | big (the fallback is shipped) | OS fixes when safe | `min` and `bundled` |
| `prefer-bundled` | your copy, unless the player picks the system one in the game's Compatibility setting | big | yours by default | `bundled` |
| `newest` | whichever of yours and the OS's has the higher version (a tie goes to yours) | big | "my tested Wine, or the OS's if it is newer" | `min` and `bundled` |

- `tested` is the version you verified. It is shown ("Tested with Wine 9.20; running with 10.2") and **not enforced**. `max_major` is enforced: a system runner with a higher major version is skipped, which fences off a version you know breaks your game.
- Versions are compared only inside one family (`wine`, `proton`, `proton-ge`, one per emulator). A bundled Valve Proton is never replaced by the OS's GE-Proton. For `source: system`, a `type: proton` component means the OS's GE-Proton and a `type: wine` component the OS's Wine.
- **The OS's Windows runners** (experimental: what they contain may change with any OS update): **GE-Proton 11** (with DXVK and VKD3D-Proton) and **Wine 11 stable** (`wine-11.0`, plain Wine, not staging). The OS's Wine is a WoW64 build, so it runs 32-bit and 64-bit Windows programs; it has **no wine-mono and no wine-gecko** (a game that needs .NET/Mono or the HTML engine finds neither, and nothing is downloaded at run time) and **no DXVK**: Direct3D goes through Wine's own WineD3D (and vkd3d for Direct3D 12). A `wine` game that needs Mono, Gecko or DXVK must bundle what it needs (for example its own Wine build, `source: bundled`, with the licence texts under `licences/`), or ask for `type: proton`: the OS's GE-Proton carries DXVK and wine-mono. The image keeps one or two GE-Proton majors (the current and the one before), and only GE-Proton and Wine stable; any other Wine or Proton build is bundled. The VM check started a Windows command-line program on a console image through GE-Proton (image 0.0.98, then `GE-Proton11-12`) and through Wine 11 (image 0.0.99); no developer's own Flatpak that uses these runners has been checked there yet.
- **.NET and the HTML engine with `runner: wine`** (*experimental, RUY-2417*). This holds for the OS's Wine and for a Wine you bundle. The launcher switches off the two Windows libraries for .NET (`mscoree.dll`) and for HTML pages (`mshtml.dll`), with `WINEDLLOVERRIDES=mscoree,mshtml=`. Without this, a Wine that lacks Mono (its .NET) or Gecko (its HTML engine) opens a window that asks to install it, and nobody with a controller can answer. So a .NET game ends with an error whose journal lines name `mscoree.dll`, **also when your bundled Wine has its own Mono**. If your package has Mono, inside your Wine or installed by a setup step, add `"WINEDLLOVERRIDES": "mscoree=b"` to `run.env` (`b` means: use Wine's own copy of that library). For Gecko add `mshtml=b`; for both, `"mscoree=b;mshtml=b"`. Write the names without a `*` in front: `*mscoree=b` loses to the launcher's entry. Your entries apply to your setup steps and your game. Switch on only what your package really has, or the window comes back. One thing stays missing: the launcher makes the prefix (the game's Windows folder) with `mscoree.dll` off, so Wine does not install Mono's support package there and does not register the .NET COM classes. If your game needs them, run `regsvr32 mscoree.dll` in a setup step, after Mono is there. We have not yet run a game that brings its own Mono: test yours on a console.
- Wine regressions are real: a game tested on 9.20 may break on 10.x. The more you trust the OS, the smaller your package; the player can choose "Package default", "Bundled" (when your package has a copy) or "System" on the game page's Compatibility screen, which shows the runner the game starts with and the version you tested (`tested`); a choice your package cannot honour falls back to your default, and the screen says so.
- `ruya-pack validate --system-wine 10.2` (and `--system-proton-ge`, `--system-runner family=version`) dry-runs the choice against the runners you name, with the console's own resolution code. A component whose family you did not name is skipped, and a `resolve.not_checked` warning says so.

(An app that is not a `.play` and starts a Windows runner itself reads [Windows games](windows-games.md).)

The Windows sample runs on the OS's GE-Proton (`type: proton`, `source: system`, `min` the GE-Proton the image ships) so that no runner has to be committed to git. A manifest that bundles Wine and takes the OS's when it is newer looks like this (the files under `components/wine/` are yours to add, with a licence text under `licences/`):

```json
{
  "format": 1,
  "id": "com.example.starhopper",
  "name": { "en": "Star Hopper" },
  "version": "1.4.2",
  "build": 142,
  "art": { "icon": "art/icon.png", "hero": "art/hero.webp" },
  "components": [
    {
      "id": "wine",
      "type": "wine",
      "source": "newest",
      "min": "9.0",
      "tested": "9.20",
      "bundled": {
        "path": "components/wine",
        "version": "9.20",
        "licence": "LGPL-2.1-or-later",
        "source_url": "https://dl.winehq.org/wine/source/"
      }
    }
  ],
  "run": {
    "runner": "wine",
    "component": "wine",
    "command": ["${payload}/StarHopper.exe", "-fullscreen"],
    "cwd": "${payload}",
    "env": { "WINEDLLOVERRIDES": "dinput8=n,b" },
    "prefix": { "arch": "win64", "epoch": 1 }
  },
  "permissions": { "input": "controllers+keyboard-mouse", "multiarch": true },
  "data": { "saves": ["prefix:drive_c/users/steamuser/Documents/Star Hopper"] }
}
```

### The bundled runner's `runner.json`

*Experimental (ADR-037): the format may change before the first release.* A bundled runner may carry a `runner.json` at the root of its folder, here `components/wine/runner.json`. It tells the console the runner's family (versions are compared only inside one family), its version and the programs it is started through. It is checked against [`api/play/runner.schema.json`](../../api/play/runner.schema.json):

```json
{
  "format": 1,
  "family": "wine",
  "kind": "wine",
  "version": "9.20",
  "arch": "x86_64",
  "entry": { "wine": "bin/wine", "wineserver": "bin/wineserver" },
  "capabilities": ["multiarch", "dxvk"],
  "licence": "LGPL-2.1-or-later",
  "source_url": "https://dl.winehq.org/wine/source/"
}
```

- `format` is the integer `1`: write `1`, not `1.0`. `kind` must be the component's `type`. `entry` names files of the runner's folder, as regular files and not links: `wine` and `wineserver` for Wine, `proton` for Proton (`{"proton": "proton"}`), and nothing for an emulator or engine, whose `run.command` names `${component:<id>}` itself.
- `version` holds a number, compared like the versions in `components` (`GE-Proton10-9` is 10, 9). `capabilities` (`multiarch`, `dxvk`, `vkd3d`, `ntsync`) are informational for now.
- **Leave the file out** and the console uses the defaults of the type: family `wine` or `proton` (an emulator's or engine's family is its component id), entries `bin/wine` and `bin/wineserver`, or `proton`, and those files must be in the runner's folder (`runner.entry_missing` otherwise), because the console starts them. A bundled Proton without the file is Valve's `proton`, so the OS's GE-Proton never replaces it; declare `"family": "proton-ge"` if you bundle GE-Proton.
- **A file that is there must be valid.** `ruya-pack validate` and the console refuse the package with a `runner.*` code (listed in the catalogue below) instead of falling back to the defaults. Every key must be one of the nine above.

## Wine prefix and saves

A Windows game keeps its saves in a Wine **prefix**, a fake `C:` drive. The console creates one **per profile and per game** in the player's data directory (`~/.var/app/play.<id>/data/prefix`; for a Proton runner `~/.var/app/play.<id>/data/proton/pfx`), from `run.prefix.template` if you ship one, else fresh. **The console owns `WINEPREFIX`**: setting it in `run.env` is refused, because a prefix put in `/tmp` would vanish when the game exits, saves included.

- **Saves paths** in `data.saves` start with a root name. For a Windows game write `prefix:` and the path inside the prefix, for example `prefix:drive_c/users/steamuser/Documents/Hello Play`. The sample's program writes to `Documents\Hello Play` and the manifest lists that folder, so the console can back it up and keep it across a prefix rebuild. The user folder is `steamuser` for the Proton-style runners; check the folder your runner creates when you run the game on a console. A native game writes to `$XDG_DATA_HOME` and lists `data:saves` ([Saves and data](saves-and-data.md)).
- **`run.prefix.epoch`** is a whole number. When an update raises it, the first launch backs up the `prefix:` paths of `data.saves` in `.ruya-play/` in your data folder, recreates the prefix, and restores them; the backup stays until the next raise, which keeps only its own newer backup. A rebuild that is cut short (the player closes the game, the power goes) is ended at the next launch, with the saves, before any of your programs run. Raise it only when a new runner or a new redistributable needs a clean prefix. A build that changes `run.runner` between `wine` and `proton` starts with a new, empty prefix: the old one stays on the disk with the player's saves in it and is used again if the runner changes back, but nothing is copied from one to the other. Links inside your saves are copied as links, never followed.
- **A new prefix** is your `run.prefix.template` copied (links as links), then the launcher adds `dosdevices` (`c:` and `z:`); without a template the runner creates the prefix on the first run, with `run.prefix.arch` as `WINEARCH`. Before anything of yours runs in it, the launcher starts one short program of its own there, so that Wine or Proton can fill it, and records the prefix as complete *(experimental, RUY-2351; the run on a console is pending)*. If that does not finish (the player stops it, 10 minutes pass, the power goes), the next launch makes the prefix again from the start. Your template may hold files at a path of `data.saves` (a first configuration): a new prefix always gets them whole, and a rebuilt one gets the player's own over them.
- **First-run setup** (`run.setup[]`) runs commands such as a Visual C++ redistributable **once per prefix, at the first launch, inside the sandbox with the game's own permissions**; never at install time and never as root. While they run the player sees the launch splash, which does not say that a step is running (after 20 seconds it reads Still starting and offers Close). Each step times out after 10 minutes; a failed step is reported, not ignored: the game does not start, the journal names the step, and the next launch runs it again. The player sees "<name> could not start" with "Its setup did not finish. Try again." ([below](#when-your-game-does-not-start)). There is **no network** at setup (no `winetricks` downloads): ship the redistributable in the package. The sample's step, `setup.exe`, does nothing and exits `0`, to show the field.
- Under Wine the `Z:` drive is the sandbox's root, not the host's. The Flatpak sandbox limits files, not Wine's drive mapping.
- **32-bit Windows programs** need `"multiarch": true` (below); without it the sandbox kills them. `ruya-pack validate` and `build` warn (`run.needs_multiarch`) when `run.command` or a setup step starts a 32-bit `.exe` of the package and the permission is missing; many installers, also some of 64-bit redistributables, are 32-bit programs. The console mounts the runtime's 32-bit libraries (`org.freedesktop.Platform.Compat.i386` and `GL32`) for every `wine` and `proton` package; the permission is what lets 32-bit code run (the folder is reserved, see [Layout](#layout)). *The generated metadata is verified on the host; the mounts on a console are pending: `vm-play-check.sh launch-windows` runs a 32-bit command-line program of the sample on the console's GE-Proton, offline, and the lead's VM run has not happened yet.*
- Windows packages show through X11 on the console's compositor; you do not need to do anything for it.

## What the launcher guarantees

Every installed package starts through the console's launcher, `ruya-play-launch`, inside your game's sandbox and as the player's profile user. What you can rely on:

- **No shell.** The launcher starts a plain argument list: `run.command` after placeholder substitution, behind the runner's program for Windows games (Wine: `<wine> <your command>`; Proton: `<proton> waitforexitandrun <your command>`). Quotes, `*`, `;` and `$VAR` reach your program as written.
- **Working folder:** `run.cwd`, else `${payload}` (`/app/payload`).
- **Placeholders**, the only substitutions: `${payload}` (`/app/payload`), `${data}` (`$XDG_DATA_HOME`, your per-profile data folder), `${config}` (`$XDG_CONFIG_HOME`), `${prefix}` (the Wine or Proton prefix), `${disc}` (the first of `run.discs`), *experimental* `${game}` (the game tree of a package with `run.writable`, [A game that writes next to its program](windows-games.md#a-game-that-writes-next-to-its-program); `run.game_placeholder_without_writable` without it), `${component:<id>}` (the folder of the runner that component got) and, *experimental*, `${rom}` (the player's own copy of the game your `requires.rom` names, opened by the console for this run: [below](#ports-that-need-the-players-rom); `run.rom_placeholder_without_requires` without `requires.rom`, and never your working folder). Anything else, `${HOME}` or `$data` for example, stays literal. A named placeholder with no value for your runner (`${prefix}` in a native game) stops the launch with `launch.placeholder`. Values of `run.env` are not substituted: `${rom}` there stays those six characters.
- **Environment**, in this order: the sandbox's own variables, then your `run.env` (its deny list, see the [field reference](#field-reference)), then the launcher's. Wine gets `WINEPREFIX`, `WINESERVER` and `WINELOADER`, plus `WINEARCH` from `run.prefix.arch` only on the launch that creates the prefix. Proton gets `STEAM_COMPAT_DATA_PATH` (`${data}/proton`) and `STEAM_COMPAT_CLIENT_INSTALL_PATH` (`${data}/proton/client`), and no `WINEPREFIX`, because Proton derives its own (`${data}/proton/pfx`); it also gets `SteamAppId=0` and `SteamGameId=0`, because a game outside Steam has no Steam id and GE-Proton's `protonfixes` needs one (it applies only its defaults for `0`), and `PROTON_DISABLE_HIDRAW=1`, which your `run.env` cannot change *(experimental, RUY-2338; [why](controller-input.md#what-your-game-sees-a-virtual-pad-of-its-own))*. For plain Wine the launcher sets the same in the prefix's registry before your setup steps, once per prefix; a try that failed is repeated at the next launch. A Windows game (not its setup steps) also gets `WINEDEBUG=-all,err+all`, Wine's error lines alone, unless your `run.env` sets `WINEDEBUG` or `PROTON_LOG` ([why](#a-windows-game-that-dies-while-it-loads)). Every game gets `PWD`, the working folder it is started in.
- **Setup steps:** a step with `"once": true` runs once per prefix (once per profile for a runner without a prefix); a step without it runs at every launch, before the game. Each step gets 10 minutes, and for a Windows game that includes the programs the step started: the next step or the game starts only when they have ended.
- **A failure of the launcher** is exit status 125, which you cannot declare as your own ([below](#how-your-game-ends)), and one sentence in the journal, for example "The game's first-time setup step vcredist ended with code 3." The player never sees that sentence or anything else of your text; what the player is told is [below](#when-your-game-does-not-start). After a failed setup step the game does not start, and the next launch tries the step again.
- **A Windows game ends with its last process, and a Stop does not wait for Wine's helpers.** The launcher waits for your program, and for everything that your program started before it ended. Without a Stop it ends nothing itself, so a game that starts itself again goes on. After a Stop, once the program and Wine's server are gone, what is still there is ended after 1 second. If Wine's server crashes and leaves a process behind, the game counts as running until the player stops it. When nothing of the game is left, the launcher flushes the Windows registry to disk, so what your program wrote there survives a power cut right after the game *(experimental, RUY-2375; the run on a console is pending)*; files that your program writes are its own to flush. A native game, an emulator or an engine ends with its last process.
- **A Windows game has no time to save on a Stop.** Close app and power off send `SIGTERM` to every process of the game, Wine's server too, and Wine ends every Windows program with it at once: your program gets no message and no chance to save. The [30 seconds](fullscreen-and-lifecycle.md#stopping-quit-crashed-killed) that a native game can use to save are of no use to it. So save while the game is played: at every checkpoint, after every change of a setting, when a menu opens, and with a short autosave interval. If you package a game that saves only when it quits, tell the player in its description to quit from the game's own menu.
- **`${data}/.ruya-play/` belongs to the launcher**: its status file `state.json` and the epoch backups. Do not write there. If `state.json` is damaged, the launcher does not know the prefix any more: it is rebuilt with your `data.saves` kept, and setup runs again. This holds for `epoch` 0 too, and files in the prefix that `data.saves` does not list are lost, so list every place your game saves to.

## When your game does not start

*Experimental (ADR-060 and its amendment 2); built, the run on a console is pending.*
When the console's launcher fails for a reason the player can act on, the toast is "<name> could not start" with one fixed sentence, `Session1.LaunchFailed` carries the code and the run ends `launch-failed`:

| Code | What happened | The player reads |
|---|---|---|
| `launch.setup_failed` | A `run.setup` step, or the launcher's own first program in a new prefix, did not finish | Its setup did not finish. Try again. |
| `launch.no_runner` | The console has no runner your game can use (`resolve.*`, `launch.runner_missing`, `launch.runner_kind`) | This console has no runner for this game. |
| `launch.damaged` | The installed package cannot be read or does not hold together | This game's files are damaged. Reinstall it. |
| `launch.no_space` | The disk is full (best effort: with no room for the status file there is no code) | There is not enough free space for its files. |
| `launch.rom_*` | No ROM came ([below](#ports-that-need-the-players-rom)) | A sentence per code |

Every other failure of the launcher, and every failure of your game, is "<name> crashed".
Only a run that ended with 125 has a code, and a code outside this table is ignored.

### A Windows game that dies while it loads

*Built and checked on the host with the console's Wine 11; the run on a console is pending.* A Windows program that cannot load a DLL, or crashes before its first picture, shows the player only "<name> crashed". When it ends with an error within 60 seconds of its start, the journal has the last lines it wrote to stderr, at most 8 of 256 characters each. For a program that needs a DLL nobody has:

```
ruya-play-launch: the game ended with status 53 after 5 s; the last it said:
ruya-play-launch: | 00d8:err:module:import_dll Library NOSUCH.dll (which is needed by L"Hop.exe") not found
ruya-play-launch: | 00d8:err:module:loader_init Importing dlls for L"Hop.exe" failed, status c0000135
```

- A path in the player's home is cut to its last part. Paths under `/app` stay whole.
- Nothing is kept of a game that runs longer, ends normally (0 or a declared [exit code](#how-your-game-ends)) or is stopped: the stderr of a Windows game is not in the journal otherwise.
- For more, set `WINEDEBUG` in `run.env` of a test build, for example `"WINEDEBUG": "err+all,+loaddll"` to see every DLL as it loads. Take it out before you publish: each line costs time.
- A mod or an add-on may make a folder beside your program, such as `CrashDumps`, and fail when it cannot. List that folder in `run.writable` ([A game that writes next to its program](windows-games.md#a-game-that-writes-next-to-its-program)).

## How your game ends

*Experimental (ADR-060 amendment 1); built, the run on a console is pending.* A game that ends by itself with exit code 0 ended normally. Any other code is a crash to the console: the player sees "<name> crashed", and the play history says so. If your game quits with another code when nothing is wrong, and you cannot change it, declare that code:

```json
{
  "run": { "exit_codes": { "42": "ok" } }
}
```

- **The key** is the exit code, `"1"` to `"124"`, as plain digits: `"042"`, `"+42"` and `"42 "` are refused (`run.exit_code`), and so are `"0"` (always a normal end) and everything from 125. 125 is the console's launcher when it could not start your game; 126, 127 and 128 plus a signal's number are what a shell and the sandbox use. At most 16 codes.
- **The value** is `"ok"`, the only one there is. A sentence per code may come later; a console older than that would refuse the whole package that uses one.
- **What the console does.** It treats the end as if your game had ended with 0: no toast, `quit` in the play history. The real code is in the journal: `play.<id> ended with exit code 42, which its package declares a normal end`.
- **What it does not do.** A signal is never a normal end: a segfault inside the sandbox arrives as 139 (128 plus the signal's number) and is "<name> crashed". A failure of the console's launcher (125) or of the sandbox before your game started is never taken for a normal end either, whatever you declare. That promise stops there: when Proton or Wine itself fails, or a DLL of your game cannot load, the code looks like your game's own.
- **Do not declare a code that a crash also uses**: you would hide the crash from your players and yourself. So pick a code of your own, such as 42, and never declare these:

| Code | Who else ends with it |
|---|---|
| 1 | Python and Java after an uncaught exception, many crash handlers; expect it from a runner (Proton, Wine) that fails itself too, which is not measured |
| 3 | `abort()` and a failed `assert` in a Windows program built with Microsoft's C runtime; some crash handlers |
| 5, 9, 99, 116 | the lowest 8 bits of Windows crash codes: access violation (`0xC0000005`), stack buffer overrun or fail-fast (`0xC0000409`), uncaught C++ exception (`0xE06D7363`), heap corruption (`0xC0000374`) |
| 101 | a Rust program after a panic |

The rows for 3 and for 5, 9, 99 and 116 are Windows conventions, **not measured on the console**.

- **Windows games.** A Linux exit code has 8 bits, so of a Windows program's code only the lowest 8 can arrive (256 looks like 0). Through Proton, 4 and 42 were measured to arrive unchanged (console image 0.0.127, `scripts/vm-play-check.sh exit-codes-windows`); other codes were not tried, and through Wine it is not checked. Test yours on a console before you rely on it.

[`samples/hello-play-wine`](../../samples/hello-play-wine/README.md) declares a code for its command-line test program.

## Permissions and what each costs the player

The vocabulary is closed and static: you **request**, the shell shows each entry in plain words before install, and the effective set is your request **capped by how far the package is trusted**. An update that adds one is shown as "The update adds ..." and a high-risk one needs the admin's PIN.

| Key | Values | What the player reads | Risk | The cost to you |
|---|---|---|---|---|
| (always) | | "Plays sound, uses graphics" | low | none |
| `input` | `controllers`, `controllers+keyboard-mouse` (default), `all-devices` | "Uses controllers" / "Uses controllers, keyboard and mouse" / "Accesses all devices" | low, low, **high** | `all-devices` makes the install need the admin's PIN with a warning, and an unsigned package with it cannot be installed at all |
| `network` | `false` (default), `true` | "Uses the network" | medium | players see it; do not ask unless the game goes online |
| `removable_media` | `none` (default), `read`, `write` | "Reads files on USB drives" / "Changes files on USB drives" | medium | `network` together with `removable_media` counts as **high** |
| `multiarch` | bool | "Runs 32-bit programs" | medium | only for 32-bit Windows code |
| `gamemode`, `realtime` | bool | "Asks the system to prioritise it" | low | none |
| `devel` | bool | "Can inspect other programs" | **high** | only for rare anti-tamper code; expect the admin gate |
| `platform` (*experimental*) | a list: `lifecycle`, `players` | `lifecycle`: "Is told when it is paused or closed"; `players`: "Sees how many people play, and their colours" | low | none: it lets your game talk to the console's door, which still decides each call |
| `requires.rom` (*experimental*) | one entry, not a `permissions` key | "Asks for your own copy of a game" | low | none: it lets your game talk to the console's ROM door, which still asks the player for the game |

`microphone`, `camera` and `bluetooth` are **not in the vocabulary yet**: a package that asks is refused with `permissions.unknown_key`. There is no host filesystem access, no bus name and no `--talk-name` to ask for; the one bus line a package can have is the console's door, `org.ruyaos.Platform1`, and it comes from `permissions.platform` ([below](#asking-to-be-told-when-you-are-paused-or-closed)) or `requires.rom` ([below](#ports-that-need-the-players-rom)), not from a name you write.

By trust tier: a `developer` (signed) package gets low and medium freely, and high with the admin's PIN and a warning; an `unverified` (unsigned) package gets low and medium only, and a high request makes it uninstallable (`ceiling.refused`), not quietly reduced. `permissions.reasons` lets you put a short sentence next to a permission; the shell does not show it yet (RUY-803, RUY-805). Ask for the least you need: the page the player sees is the whole of your pitch.

**An admin can take some of it away after the install (RUY-854).** A `.play` game is in the same Settings > Privacy > App permissions list as every Flatpak app, under its title, and has the same Permissions row on its page: an admin can withdraw its **network**, **all devices** (the controllers and the GPU stay) and **USB drives** (the removable-media access is a file permission), for every profile. It takes effect the **next time the game starts**; a running game keeps what it started with. Withdrawing never grants anything the package did not ask for, and a start-up re-commit of the game's generated metadata does not undo it. A game that asked for the network must start and say so when it has none. (Planned: the withdrawal is not yet dropped when the game is removed; reinstalling it starts withdrawn.)

## Asking to be told when you are paused or closed

*Experimental (ADR-039 amendment 4, RUY-2365); built on the host, not yet checked on a booted console.* A native game that wants the console's [lifecycle events](fullscreen-and-lifecycle.md#lifecycle-events-experimental) (`Stopping`, `Resume`, `Background`) asks for them:

```json
{ "permissions": { "platform": ["lifecycle"] } }
```

The key alone tells your game nothing. The short way is the library `ruya-lifecycle`, one call per frame ([its quick start](fullscreen-and-lifecycle.md#quick-start-save-when-you-are-closed)); without it, call `org.ruyaos.Platform1.Lifecycle.Register` once after start (sample `samples/platform-demo`). You learn of a pause after it (`Resume`), not before; `Stopping` comes before the console closes you (Close app, power off).

The player reads it as "Is told when it is paused or closed", low risk: an unsigned package with it installs in developer mode, and an update that adds it is shown as "The update adds: ...".

- **The key opens the door; the door decides each call.** A list that is not empty (and, the same way, `requires.rom`) gives your generated app one sandbox line, `[System Bus Policy] org.ruyaos.Platform1=talk`. That line lets your game reach the whole door, as a Flatpak app's does; the word is what you tell the player, not a filter. Each call is still answered by the door's own rules and the player's choices (`Register` can answer `not-allowed`, a ROM still needs the card).
- **The words are a closed set**, `lifecycle` and `players`. Another word is refused (`value.unknown`), the same word twice too (`list.duplicate`). Nothing else is read: no bus name or policy of yours reaches the sandbox.
- **It is for native games.** A Windows game gains nothing from it (nothing under Wine talks to the door), yet the player still reads the line: leave it out. `ruya-pack validate` and `build` warn (`run.platform_unused`).
- **A console from before the key refuses it** (`permissions.unknown_key`); one that has the key but not your word says `value.unknown`. Neither installs it with less. After a system rollback to such a console, an installed game that asks does not start.

## Asking who is playing

*Experimental (RUY-2362); built on the host, not yet checked on a booted console.* A native game that shows its players asks for the word `players`, beside `lifecycle` or alone:

```json
{ "permissions": { "platform": ["lifecycle", "players"] } }
```

The short way is the library `ruya-players`, one call per frame ([its quick start](players.md#quick-start)); it calls `org.ruyaos.Platform1.Players.GetPlayers` for you. The answer: the seats, whether one has lost its controller, and each player's colour. The player reads it as "Sees how many people play, and their colours", low risk.

**The word opens the door and tells the player why; it is not what allows the call.** The console answers `GetPlayers` for every game that has the door, whichever word, or `requires.rom`, opened it, because the answer says nothing about a person. Write the word anyway when you use it: it is what the player reads. What says who somebody is (a player name, a picture, an ID) is planned, and needs that person's own yes, asked by the console, whatever your package says.

## Signing and keys

A signature proves that **the same key signed this**, not who you are. The console shows "Signed by Example Games, key 3f9a..." and never "verified publisher" (only the Official store's own countersignature earns more). Signing is Ed25519 in a small format of our own, made and checked by `ruya-pack`; you need no other tool.

- `ruya-pack keygen mykey` writes `mykey.key` (the secret) and `mykey.pub`. `sign` reads the key from `--key <file>` or from the environment variable `RUYA_PACK_KEY` (the base64 line from the file). **No option takes the key text itself**, so it never lands in your shell history, and the key appears in no output.
- **Never commit a key.** Not to the repository of your game, not to CI logs. Keep it on your machine and in a backup. In CI, put it in the CI's secret store and pass `RUYA_PACK_KEY`. The sample folders git-ignore `*.key`.
- One signature covers the **whole package**: `play.sig` signs the hash of `play.json` and `play.files`, and `play.files` lists every other file's hash. Change any file and the console says "This package was changed after it was signed" (`sig.*`, `package.hash_mismatch`): run `build` and `sign` again. A `play.sig` left in the folder is not built into the new zip (the warning `build.signature_dropped`), because `play.files` was just rewritten.
- **Continuity.** The console keeps, per id, the key that owns it (trust on first use). Every later install or update of that id must be signed by the **same key**, and an unsigned package for a signed id is refused. A different key gets "This isn't the same developer".
- **Rotation.** To move to a new key, sign the next build with the new key and the old one: `ruya-pack sign game.play.zip --key new.key --rotate-from old.key`. The package carries a statement signed by the old key that hands the id to the new one; the console follows the chain from the key it knows. Rotations are numbered, a replayed one is refused, and a retired key stays retired.
- **If you lose the key you cannot rotate.** The player or an admin has to use "Forget this game's data and key" and install the package signed with the new key. Back the key up.
- **If the key is stolen or leaked** (not only lost), act at once while you still hold it: sign a new build with the new key and `--rotate-from` the old one, so players follow the chain, and report the old key id so it can go on the revocation list, the `[packages]` blocklist (a console then refuses the key with `revoked.key`). Until you rotate, whoever has the key can sign packages the console accepts as yours.
- `--rotate-from` takes a key **file** only, never key text, like `--key`.
- **On Windows the key file gets no 0600 protection** (that is a Unix file mode). Keep it in a folder only you can read, not in a synced or shared folder.
- **Read the `build.signature_dropped` warning before you ship.** `build` leaves `play.sig` out, so a package you forget to sign again counts as `unverified` on the console (developer mode only, and high-risk permissions refused).
- The console records `signed_at` (the date `sign` ran, or `--signed-at` for reproducible builds) but never uses it to decide trust.

## Updates

Updates are ordered by `build`, signed, and run by the OS, never by the game.

What works today:

- **By hand:** the player installs a newer `.play` over the old one with "Install from USB". Its `build` must be higher (`build.not_newer`), the same key rule applies, the saves stay, and the confirm sheet says what the update adds.
- **Rollback:** the console keeps the build an update replaced, one per game, and an admin can roll back to it from the game's page. Not every kept build can come back, for example one with another runner or prefix epoch, or signed by another key than the game has now ([05 section 11](../specs/05-play-packages.md)).

A running game is neither updated nor rolled back (`app-running`).

**Planned** (not built), so these rules are the design:

1. **From a store** (recommended for public games): the store installs and updates it through the same importer; the `update` block is ignored. Store-installed packages never contact your server.
2. **A feed you host** (for packages that are sideloaded): `update.feed` is an https address of a signed JSON feed; the signature must come from the same key as the installed package (or a rotation), the feed must not be expired, and only a higher `build` is offered. The download is verified and imported exactly like an install. **Privacy:** checking your server tells it the console's IP and the game, so the console asks the player once ("This game can check example.com for updates. Allow?", default **No**) and checks only when idle and online.

## Ports that need the player's ROM

*Experimental (ADR-039 and its amendment, RUY-1937); everything here may change before the first release.* A recompiled port or remake of a console game ships its own code and **no game data**: it reads the player's own copy of the game, which the player imported into the console's ROM collection. Say which game in `requires.rom` ([field reference](#field-reference)):

```json
{
  "requires": {
    "rom": [{
      "system": "n64",
      "name": { "en": "The Game" },
      "dumps": [
        { "sha1": "0123456789abcdef0123456789abcdef01234567", "label": "USA", "size": 8388608 },
        { "sha1": "89abcdef0123456789abcdef0123456789abcdef", "label": "Europe, Rev 1" }
      ]
    }]
  }
}
```

(the part of `play.json` it adds; the SHA-1s stand for those of the dumps you support)

### Which hash to list

The console knows each game of the player's collection by one SHA-1, and a dump of yours matches only that one. List the hash the console records. `ruya-pack rom-hash` runs the console's own import over a file of yours and prints the system, that hash and the line to paste into `dumps`:

```text
$ ruya-pack rom-hash Game.smc
Game.smc: file
  system snes
  sha1   0123456789abcdef0123456789abcdef01234567
  the hash is of the bytes after the 512-byte copier header
  dumps  { "sha1": "0123456789abcdef0123456789abcdef01234567", "size": 524288 }
```

Name the dump, its zip or 7z, or for a disc in tracks its `.cue`, `.gdi` or `.m3u`, never one track. It reads that file and the files a set names next to it, nothing else, and sends nothing anywhere. A zip's or 7z's files are unpacked to temporary files, at most 8 GiB (a dual-layer DVD image fits); for a larger archive (`rom.scratch_full`) unpack it and name the file. When the file does not tell its system (`rom.no_system`), you write the system yourself.

With `--json` the result has `games`, a list with one object for each game found:

| Field | Meaning |
|---|---|
| `path` | The file you named; for a game in an archive the archive, `/` and the path in it |
| `kind` | `file`, `cue`, `gdi` or `m3u` |
| `system` | The system id for `requires.rom[].system`, or `null` when the file does not tell it (`rom.no_system`) |
| `sha1` | The dump's `sha1` |
| `size` | The dump's `size` in bytes, without a copier header; never 0 (an empty file is the problem `rom.empty`) |
| `header` | The bytes of the copier header before the dump, 0 for none |
| `primary` | The name of the file whose hash it is: a set's largest data track, else the file itself |

An archive can give several games, or none. The import judges each file on its own, so a result with problems (`ok` is `false`, exit code `1`) can still have games, whose hashes are right: check `ok` and `problems` before you use the list as complete. A game with the same hash and the same system as one in the list is left out with the warning `rom.duplicate`, whose `path` is the copy; `ok` stays `true`. A `rom.refused` problem has one more field, `reason`, the import's own name of the problem, such as `member-missing`, `member-not-file` or `bad-archive`; the message names the first four files a set names in vain and counts the rest. On exit codes `2` and `3` there is no `games`.

The rules it follows:

- **One file** (a cartridge, a plain disc image): the file's own SHA-1, as `sha1sum` prints it. A game imported from a zip or 7z has the hash of the unpacked file, never the archive's.
- **A SNES file with a copier header** (`.smc`, its size % 1024 is 512): the SHA-1 of the bytes **after** the 512-byte header, which is the headerless `.sfc`'s `sha1sum`. The player may have either file. The one you get is the file as it was imported: skip its `header` bytes ([ListRoms](roms.md#listing-and-opening)) if your code reads the dump.
- **A NES, Famicom Disk System, Atari 7800 or Lynx file with a header** is treated the same way, on the file's size: `.nes` with 16 bytes when its size % 1024 is 16, `.fds` with 16 when its size % 65500 is 16, `.a78` with 128 when its size % 1024 is 128, `.lnx` with 64 when its size % 1024 is 64. The hash is of the bytes after the header, so list the headerless dump's `sha1`, never the headered file's.
- **No other header or byte order is taken into account.** A Nintendo 64 dump has another hash in each byte order (`.z64`, `.v64`, `.n64`): list every one your game can read, each as its own dump.
- **A cue or gdi set** (a disc in tracks): the SHA-1 of the whole file of its **largest data track**, the first on a tie, as the disc databases list it; on a Dreamcast disc that is usually track 3. In a cue that keeps every track in one `.bin`, that file is the whole `.bin`. It is never the `.cue`'s or `.gdi`'s own hash: that is a text file that differs between copies.
- **An m3u set** (several discs): the first disc's hash, by the rules above.
- **A CHD**: the console records the SHA-1 of the `.chd` file itself, a compressed container whose bytes depend on the tool and settings that made it. So **never list a CHD's hash alone**: it matches no cue or bin copy, and few other CHDs. List the track's hash too; a player whose copy is another CHD then has no match. The same holds for the other compressed containers the console takes: `.cso` and `.pbp` (PSP, PlayStation), `.gcz` and `.rvz` (GameCube, Wii), `.wux` and `.wua` (Wii U), `.adz` and `.dms` (Amiga); and for `.wbfs`, which leaves out the unused parts of a Wii disc. The console records the hash of the container, never of the disc in it. `ruya-pack` warns for each of them (`rom.packed`).

- **What it grants.** Your generated app gets exactly one more sandbox line, `[System Bus Policy] org.ruyaos.Platform1=talk`: the console's ROM door, the same one every sandboxed ROM app talks to ([ROMs](roms.md)). Nothing else: no bus name, policy or value is read from your package, and a package without `requires.rom` or [`permissions.platform`](#asking-to-be-told-when-you-are-paused-or-closed) has no system bus at all. The player reads it as "Asks for your own copy of a game", low risk, so an unsigned package with it installs in developer mode; an update that adds it is shown as "The update adds: Asks for your own copy of a game".
- **What it does not grant.** It pre-authorises nothing. Your game asks the door like any app: `org.ruyaos.Platform1.Roms.RequestRomAccess` with the scope `hash`, the `system` and the `sha1`s of your dumps as `sha1s`, then `OpenRom` of the entry the answer names, which gives read-only file descriptors ([ROMs](roms.md) has the calls, statuses and the order to set them up in). The player answers on the console's card, and that card is the only gate: your hash list tells the player which dumps your game can use, but it does not limit what your game may ask the door for. When the player's collection has no matching dump, your game gets no file: the card says so and offers only Cancel.
- **Let the console open it: `${rom}`** (*experimental*, ADR-039 amendment 2). Name `${rom}` in `run.command` (or in a setup step) and your game needs no D-Bus code: the console's launcher, which starts your game inside its sandbox, asks the door for you before your program starts, with your game's own identity and the same card as above. It first uses a ROM your game already holds this time (one of your dumps); else it asks by hash and waits for the player's answer; started from the ROM's own tile, it gets that ROM with no card ([ROMs](roms.md#the-wait-for-the-launch-record) says why a card, or a stored Always, can take up to 8 s). When the player has several of your dumps and allowed them, the tile decides: from a game's tile `${rom}` is that copy, wherever it stands in your list; from your port's own tile it is the first in your list the player has and allowed. An Always for one copy is enough: the next start does not ask, whatever other dumps you list (ADR-048 A39). `${rom}` is then a path your program opens as it is, never canonicalised: `/proc/self/fd/<n>` for a single file, or, for a set (a cue, gdi or m3u with its files), the descriptor's link in `$XDG_RUNTIME_DIR/ruya-roms/<entry-id>/`, where every member sits under its own name, as [Opening a set by path](roms.md#opening-a-set-by-path) describes. The file at `${rom}` is the player's file as it was imported, while a dump's `sha1` in `requires.rom` leaves a header out: a SNES, NES, Famicom Disk System, Atari 7800 or Lynx file of the sizes in [Which hash to list](#which-hash-to-list) starts with a header your program skips. The file descriptors are your process's: keep the path's process (or a child it starts) the one that opens it. A setup step that names `${rom}` gets it too; a `once` step that is done asks for nothing, so a port that only unpacks the ROM once asks the player once. A port that calls the door itself leaves `${rom}` out: then the launcher asks nothing.

  ```json
  {
    "run": { "runner": "native", "command": ["${payload}/bin/port", "--rom", "${rom}"] }
  }
  ```

  When no ROM comes, your game does not start, and the launcher says why with one of these codes (fixed codes, some of the list in [When your game does not start](#when-your-game-does-not-start), which the console's own message for the player is keyed to: the run ends `launch-failed`, `Session1.LaunchFailed` carries the code and the player's toast says why, ADR-060):

  | Code | Meaning |
  |---|---|
  | `launch.rom_cancelled` | No ROM was given: the player said no or cancelled, nothing matched, or the time ran out |
  | `launch.rom_not_allowed` | The game's profile is not the one playing |
  | `launch.rom_unavailable` | The ROM was deleted, or its drive is not connected |
  | `launch.rom_failed` | The console's ROM door failed or was busy |
  | `launch.rom_bus` | The console's ROM door could not be reached |
  | `launch.rom_mismatch` | What the player gave is not one of your dumps |

  You also find the code in two places: at the end of the launcher's one sentence on stderr (so in the journal), in square brackets, and in `launch_failed` of `${data}/.ruya-play/state.json`, until the next launch.

  A code that is not on the list is ignored: the run ends as if no code had been given (a non-zero exit is `crashed`), and the player sees the generic toast without a reason.

  Verified for native packages on the host; under Wine and Proton `${rom}` is not verified yet.
- **Before the game runs.** The console checks the `system` against its `systems.toml` at install (`requires.system_unknown`); a port of a system the console has no ROMs of cannot be installed. The console links your port with the player's collection by the same rule the launcher picks a ROM by: an entry matches when its system is your `system` and its primary SHA-1 is the `sha1` of one of your dumps, and of several the one whose dump comes first in your list is tried first, then the one with the most discs (a player who has both a whole set and its first disc alone gives you the set), then the lowest entry id. So order `dumps` best first. This order decides when the player starts your port from its own tile; from a game's own tile your port gets that copy (ADR-048 A32). A `label` or `size` never decides anything. Until a matching dump is in the collection the game's page, and already the page the player installs your package from, says that it plays the player's own copy of <name>, with the system and your first dump's `size` (the install is never blocked by it, and Play opens the game's page while there is no copy; `ruya-pack inspect` lists the same need); once there is one, the page lists it under "Your copy", named by your `label` of that dump (without a label, by the region the console's own database gives it), and the entry's page lists the ports that use it. Your port is also offered in "Play with" for each of the player's games that is one of your dumps, never for the whole system: once the player has chosen it for a game, playing that game starts your port, and the launch names that copy. Ask for your dumps by hash and use what you are given; do not count on which of them it is when the player has more than one. The card on which the player allows your game a ROM never shows a label: it is your text, and the console vouches for that card.
- **Ship no game data.** RuyaOS ships, downloads and suggests no ROMs, BIOS or game data, and neither may your package: the hashes are only a description of what the player's own dump must be. The sample is [`samples/hello-recomp`](../../samples/hello-recomp/README.md): the CHIP-8 player packaged with `requires.rom` for its CC0 test program (made from text, never committed as a binary), `run.command` `["${payload}/chip8", "--rom", "${rom}"]`, and a how-to for a player who builds a port on their own PC (build, `ruya-pack build`, USB, Install from USB, import your own copy in the ROM Manager, play from Games); `services/ruya-pack/tests/samples.rs` builds and inspects it.

`ruya-pack inspect` prints the ROM your package needs, each dump with its label and size, and its line in the permissions.

## Legal duties for what you bundle

RuyaOS ships and hosts **no** emulators, Proton or Steam runtime, console firmware, BIOS files, discs or ROMs. **You are the distributor of everything you put in a package** and must have the right to distribute it. A game that needs a Windows runner can use the OS's Wine (`source: system`), which costs you nothing and needs no licence work.

If you bundle third-party code (Wine, Proton, an emulator), `ruya-pack validate` checks your duty:

- the component names an SPDX `licence`;
- a licence text is under `licences/`, with a path or file name that names the component or the licence (`licences/wine-LGPL-2.1.txt`; not a substring match: `licences/Wine/COPYING` works);
- for copyleft licences (GPL, LGPL, AGPL, MPL, EPL, CDDL and others) a `bundled.source_url` or the source itself under `sources/`.

The codes are `licence.text_missing` and `licence.source_missing`. Anti-cheat titles that block Linux remain unsupported. The age rating is your own answer to the OARS questions; an unreviewed package's rating is labelled "Developer's rating".

## Testing on a console

Installing and starting a package both work on the console image. Both were checked in a virtual machine (`scripts/vm-play-check.sh`): a signed install from a drive, and the native sample and the Windows sample starting, without a picture to look at (a dummy video driver, a command-line program). Parts that are *experimental* say so where they are described, some with their console run still pending.

1. **Off the console first.** `ruya-pack validate` and `inspect` run the console's verifier, and `validate --system-proton-ge <version>` or `--system-wine <version>` its runner choice. Most failures are found here.
2. **Install.** Put the package on a USB drive and open "Install from USB" (the Store's toolbar, or the drive in Settings, Storage). The page shows the trust badge, the signer, the permissions in plain words and the size, and for an update what it adds. A profile that is not an admin's needs an admin's PIN. Developer mode (Settings, System; admins only) lets an **unsigned** package install; a signed one does not need it.
3. **The first install needs the network** when the console does not have your game's Flatpak runtime yet (`org.freedesktop.Platform`, and for `wine` and `proton` its 32-bit parts): it is downloaded from Flathub. Without a network the install fails with `platform.offline`, and nothing is left behind.
4. **Start it** from Games. A Windows game has a "Compatibility" row in the game's options: the runner in use, the versions, and "Package default", "Bundled" or "System".
5. **When it does not start,** read the journal: the launcher's lines begin with `ruya-play-launch:`, and the output of a native game, an emulator or an engine is there too; of a Windows game only [why it died while it loaded](#a-windows-game-that-dies-while-it-loads) ([Testing and debugging](testing-and-debugging.md#where-things-are)).

Planned: a `ruya-pack run` that starts a package without installing it (there is no such subcommand), and a line on the launch splash that says a setup step is running.

## Troubleshooting

Every command prints problems as `error[<code>] at <path>: <message>` followed by `fix: <one line>`. `--json` gives the same as `{ code, path, message, fix }`. The catalogue below lists **every code the tool can print** and its fix line. It is generated from `ruya_pack::fixes::catalogue()`; a test fails if this table and the tool disagree. The same codes appear in the specification ([05-play-packages](../specs/05-play-packages.md), section 4.5 and 9.2).

Common ones first:

- `art.too_small`: the placeholder icon from `init` is still there; use an image of at least 512x512.
- `package.no_table` or `package.hash_mismatch`: run `ruya-pack build` again; `play.files` must match the folder. A package that has a `play.sig` but no `play.files` was built once and lost a file, so it is `package.missing_file`.
- `path.case_collision`: two files differ only by letter case; rename one.
- `resolve.no_system_runner`, `resolve.system_too_old`: the OS's Wine or Proton does not satisfy `min`; lower `min`, or bundle a copy and use `prefer-system` or `newest`.
- `licence.text_missing` and `licence.source_missing`: see "Legal duties".
- `sig.*`: the package was changed after signing; build and sign again.
- `trust.needs_developer_mode`: an unsigned package; sign it or turn on developer mode on the console.
- `ceiling.refused`: an unsigned package asked for a high-risk permission.
- `run.needs_multiarch` (a warning): the program is a 32-bit one; ask for `permissions.multiarch`, or the console's sandbox kills it. With `run.prefix.arch: "win32"` that is every .NET program too, also one built for any processor.

<!-- catalogue:start -->

| Code | What to do |
|---|---|
| `art.animated` | Use a still image; animation belongs in the preview video. |
| `art.aspect_ratio` | Crop the image to the slot's shape (icon 1:1, hero and screenshots 16:9, cover 2:3). |
| `art.colour_profile` | Export the image as sRGB (or with an RGB ICC profile). |
| `art.corrupt` | Export the image again from your editor; the file cannot be decoded. |
| `art.dimensions_too_large` | Scale the image below 16384 pixels each way and 100 megapixels. |
| `art.extension` | Use .png, .jpg, .jpeg or .webp for images and .webm or .mp4 for video. |
| `art.file_too_large` | Make the file smaller: icon and logo 2 MB, cover and screenshots 4 MB, hero 8 MB. |
| `art.format_unsupported` | Use PNG, JPEG or WebP. |
| `art.icc_too_large` | Fix the image as the message says. |
| `art.io` | Fix the image as the message says. |
| `art.magic_mismatch` | The file's contents do not match its extension; export it again in the format its name says. |
| `art.missing` | Add the file listed in play.json to the package, or remove the entry. |
| `art.no_screenshots` | Add a screenshot, or remove the empty screenshots list. |
| `art.not_a_file` | Fix the image as the message says. |
| `art.path` | Fix the image as the message says. |
| `art.svg` | Export the image as PNG, JPEG or WebP; SVG is not accepted. |
| `art.too_many_screenshots` | Keep at most 20 screenshots. |
| `art.too_small` | Replace the image with one at least as large as the slot needs (icon 512x512, hero 1920x1080, cover 600x900, screenshots 1280x720). |
| `blocklist.changed` | The console's blocklist is not the tool's business; update the console. |
| `blocklist.expired` | The console's blocklist is not the tool's business; update the console. |
| `blocklist.malformed` | The console's blocklist is not the tool's business; update the console. |
| `blocklist.not_newer` | The console's blocklist is not the tool's business; update the console. |
| `blocklist.not_store_key` | The console's blocklist is not the tool's business; update the console. |
| `blocklist.unavailable` | The console's blocklist is not the tool's business; update the console. |
| `build.output_inside` | Choose an output file outside the package folder with -o. |
| `build.signature_dropped` | Run ruya-pack sign on the new package: a signature covers play.files, which the build just wrote. |
| `build.symlink` | Remove the link, or build with --links-as-data to record a relative link inside the folder in play.files. |
| `build.symlink_unsupported` | Make the link relative and keep its target inside the same top-level folder, or replace it with a copy of the file. |
| `ceiling.refused` | Remove the high-risk permission, or sign the package with a developer key. |
| `component.bundled_missing` | Fix the components block of play.json (05 section 6.2). |
| `component.duplicate` | Fix the components block of play.json (05 section 6.2). |
| `component.missing_field` | Fix the components block of play.json (05 section 6.2). |
| `component.path` | Fix the components block of play.json (05 section 6.2). |
| `component.unknown_key` | Fix the components block of play.json (05 section 6.2). |
| `data.path` | Use a prefix:, data:, config: or game: path inside the package's own data. |
| `entry.device` | Remove the device file; a package holds only regular files and folders. |
| `entry.hardlink` | Replace the hard link with a separate copy of the file. |
| `entry.special` | Remove the special file (FIFO, socket); a package holds only regular files and folders. |
| `entry.symlink` | Remove the link, or build with --links-as-data to record it in play.files as a package link. |
| `env.bad_name` | Remove or rename the environment variable; the console sets its own. |
| `env.bad_value` | Remove or rename the environment variable; the console sets its own. |
| `env.reserved` | Remove or rename the environment variable; the console sets its own. |
| `folder.too_many_entries` | Check the folder: names must be UTF-8 and the folder must be readable and under the entry limit. |
| `folder.unreadable` | Check the folder: names must be UTF-8 and the folder must be readable and under the entry limit. |
| `format.invalid` | Fix play.json as described; the schema is in api/play/play.schema.json. |
| `format.too_new` | Install a newer ruya-pack; this package uses a newer format than the tool knows. |
| `id.flatpak_invalid` | Use - only in the last part of the id, and keep it under 255 bytes. |
| `id.invalid` | Use a reverse-DNS id such as com.example.mygame: three or more parts, letters, digits, _ and -, no part starting with a digit. |
| `id.reserved` | Choose an id of your own; org.ruyaos. and play. are for the Official tier. |
| `init.not_empty` | Choose an empty or new folder, or pass --force to add the skeleton files that are missing. |
| `io.error` | Check that the path exists, that you may read it, and that the disk is not full. |
| `json.duplicate_key` | Remove the repeated key from the JSON. |
| `key.exists` | Choose another name, or pass --force to replace the key (the old key is gone for good). |
| `key.invalid` | Use a key file made by ruya-pack keygen (header ruyaos-play-key-v1), or RUYA_PACK_KEY holding its base64 line. |
| `key.missing` | Pass --key &lt;file&gt; or set RUYA_PACK_KEY; make a key with ruya-pack keygen &lt;name&gt;. |
| `key.same` | Rotate from the previous key: --rotate-from takes the old key file, --key the new one. |
| `lang.invalid` | Use BCP-47 language tags such as en, tr or pt-BR, at most 30. |
| `lang.missing_en` | Add an "en" text next to the other languages. |
| `lang.too_many` | Use BCP-47 language tags such as en, tr or pt-BR, at most 30. |
| `licence.source_missing` | Set bundled.source_url to where the source of the bundled code can be downloaded, or ship the source as a file under sources/. |
| `licence.text_missing` | Add the licence text of the bundled component as a file under licences/ whose name or folder names the component or the licence (licences/wine-LGPL-2.1.txt). |
| `link.absolute` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.as_parent` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.at_root` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.chain_too_long` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.dangling` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.escapes_tree` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.leaves_top_dir` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.loop` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `link.target_invalid` | Fix the link: relative target, inside the same top-level folder, at most 8 hops, no loop. |
| `list.duplicate` | Shorten the list or remove the repeated entry. |
| `list.too_long` | Shorten the list or remove the repeated entry. |
| `manifest.invalid_json` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `manifest.missing` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `manifest.not_utf8` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `manifest.too_big` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `manifest.too_deep` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `manifest.type` | Fix play.json: it must be one UTF-8 JSON object of at most 1 MiB, nested at most 12 deep. |
| `name.reserved` | Choose another name; system-like names are for the Official tier. |
| `package.extra_dir` | Run ruya-pack build again: play.files must list every folder that is empty. |
| `package.extra_file` | Run ruya-pack build again: play.files must list every file. |
| `package.hash_mismatch` | The file changed after play.files was written; run ruya-pack build again. |
| `package.kind_mismatch` | A file and a folder swapped places; run ruya-pack build again. |
| `package.missing_dir` | Restore the folder or run ruya-pack build again to rewrite play.files. |
| `package.missing_file` | Restore the file or run ruya-pack build again to rewrite play.files. |
| `package.no_manifest` | Add play.json at the root of the package (ruya-pack init writes a skeleton). |
| `package.no_table` | Run ruya-pack build to write play.files. |
| `package.read_failed` | Check that you may read the file and that the disk is healthy. |
| `package.root_kind` | play.json, play.files, play.sig and store.sig must be regular files. |
| `package.size_mismatch` | The file changed after play.files was written; run ruya-pack build again. |
| `path.absolute` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.backslash` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.case_collision` | Rename one of the files: names must differ by more than letter case (exFAT and Wine ignore case). |
| `path.colon` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.component_too_long` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.control` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.dot` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.empty` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.empty_component` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.invalid_utf8` | Rename the file so its name is valid UTF-8. |
| `path.not_nfc` | Rename the file with its characters in Unicode normal form C (NFC). |
| `path.reserved_name` | Rename the file: names like CON, NUL or COM1 cannot exist on Windows drives. |
| `path.too_long` | Rename the file or folder so its path follows 05 section 4.2. |
| `path.trailing_dot_space` | Remove the trailing dot or space from the name. |
| `path.traversal` | Remove the .. part from the path; every path stays inside the package. |
| `permissions.reason_key` | Use only the permission keys of 05 section 8; remove the unknown one. |
| `permissions.unknown_key` | Use only the permission keys of 05 section 8; remove the unknown one. |
| `prefix.dosdevices` | Fix run.prefix; the launcher creates dosdevices itself. |
| `prefix.template_missing` | Fix run.prefix; the launcher creates dosdevices itself. |
| `problems.truncated` | Fix the problems listed first, then run the command again. |
| `requirements.arch` | Set requirements.arch to x86_64. |
| `requires.dumps_empty` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `requires.dumps_too_many` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `requires.rom_empty` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `requires.rom_too_many` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `requires.sha1_duplicate` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `requires.sha1_invalid` | Write each SHA-1 as its 40 hex digits in lower case, as sha1sum prints it. |
| `requires.system_invalid` | Use a system id of the console's systems.toml, such as nes or chip8. |
| `requires.unknown_key` | Fix requires in play.json (05 section 4.1): one rom entry with system, name and dumps, and nothing else; dumps is 1 to 16 objects with a distinct sha1 each and an optional label and size. |
| `resolve.no_bundled` | Add the bundled block (path, version, licence) and the files under components/, or choose source system. |
| `resolve.no_system_runner` | Give the component a bundled copy and source prefer-system or newest, or accept that the installer fetches the runner. |
| `resolve.not_checked` | Pass --system-wine &lt;version&gt; (or --system-proton-ge, --system-runner family=version) to check the dry run. |
| `resolve.system_too_new` | Raise max_major once you tested the newer runner, or bundle a copy so the fence has a fallback. |
| `resolve.system_too_old` | Lower min if the older runner works, or bundle a copy and use source prefer-system or newest. |
| `revoked.content` | This package, key or runner is on the revocation list; do not distribute it. |
| `revoked.id` | This package, key or runner is on the revocation list; do not distribute it. |
| `revoked.key` | This package, key or runner is on the revocation list; do not distribute it. |
| `revoked.runner` | This package, key or runner is on the revocation list; do not distribute it. |
| `rom.duplicate` | Nothing to do: dumps takes each hash once, and games has it. |
| `rom.empty` | Name a whole dump: an empty file is a failed copy or a placeholder. |
| `rom.no_system` | Write the game's system into requires.rom yourself, as a system id of the console's systems.toml. |
| `rom.not_a_game` | Name a dump of a system the console knows, with its usual file extension; for a disc in tracks, name its .cue, .gdi or .m3u. |
| `rom.packed` | Also list the hash of an unpacked copy, if there is one (cue, gdi, iso, adf): run rom-hash on that copy. |
| `rom.refused` | Give the import what the message names: a set needs every file it lists next to it, and an archive must be whole, unencrypted and hold no other archive. |
| `rom.scratch_full` | Unpack the archive yourself and run rom-hash on the file in it, or on its cue, gdi or m3u: that writes no temporary file. |
| `rotation.not_by_old_key` | Rotate with ruya-pack sign --rotate-from &lt;old key file&gt;, from the key the console last saw. |
| `rotation.replayed` | Rotate with ruya-pack sign --rotate-from &lt;old key file&gt;, from the key the console last saw. |
| `rotation.to_retired_key` | Rotate with ruya-pack sign --rotate-from &lt;old key file&gt;, from the key the console last saw. |
| `rotation.wrong_id` | Rotate with ruya-pack sign --rotate-from &lt;old key file&gt;, from the key the console last saw. |
| `run.argument_path` | Fix the run block of play.json (05 section 6.3). |
| `run.command_missing` | Fix the run block of play.json (05 section 6.3). |
| `run.component_missing` | Fix the run block of play.json (05 section 6.3). |
| `run.component_type` | Fix the run block of play.json (05 section 6.3). |
| `run.component_unexpected` | Fix the run block of play.json (05 section 6.3). |
| `run.component_unknown` | Fix the run block of play.json (05 section 6.3). |
| `run.cwd` | Fix the run block of play.json (05 section 6.3). |
| `run.disc_duplicate` | Fix the run block of play.json (05 section 6.3). |
| `run.disc_not_in_table` | Fix the run block of play.json (05 section 6.3). |
| `run.disc_path` | Fix the run block of play.json (05 section 6.3). |
| `run.disc_placeholder_without_discs` | Fix the run block of play.json (05 section 6.3). |
| `run.exit_code` | Declare exit codes 1 to 124 as plain digits ("42", not "042"): 0 is always a normal end, and 125 and above are the console's. |
| `run.game_placeholder_without_writable` | List the folders the game writes into in run.writable, or use ${payload} and prefix:, data: or config: instead of ${game} and game:. |
| `run.lib_i386_reserved` | Move the files out of lib/i386-linux-gnu/ (for example below payload/): a wine or proton package gets the runtime's 32-bit libraries mounted there. |
| `run.needs_multiarch` | Set permissions.multiarch to true in play.json, or ship the 64-bit program: the console's sandbox kills 32-bit code without that permission. |
| `run.placeholder_component` | Fix the run block of play.json (05 section 6.3). |
| `run.platform_unused` | Take permissions.platform out of play.json: nothing in a Windows game talks to the console's door, and the player is told it does. |
| `run.rom_placeholder_without_requires` | Name the game whose ROM ${rom} is in requires.rom, or take ${rom} out of the commands. |
| `run.unknown_key` | Fix the run block of play.json (05 section 6.3). |
| `run.writable_needs_game` | With run.writable, start run.command[0] with ${game}/ and set run.cwd to a path that starts with ${game}. |
| `run.writable_overlap` | List each writable folder once, and none inside another; the outer folder already covers the inner one. |
| `run.writable_path` | Write each run.writable folder as the payload/ folder the table lists (same letter case), not the root, with no link on the way or below it. |
| `run.writable_too_large` | Keep run.writable to the folders the game writes into: the files below them add up to at most 2 GiB. |
| `run.writable_too_many_files` | Keep run.writable to the folders the game writes into: the files below them number at most 16384. |
| `runner.arch_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.capability_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.entry_invalid` | Write each entry as a plain relative path inside the runner's folder, such as bin/wine: no .. and no leading /. |
| `runner.entry_missing` | Put the program the runner is started through into its folder (runner.json's entry; without runner.json bin/wine and bin/wineserver for Wine, proton for Proton), or correct the path in entry. |
| `runner.family_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.format_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.format_too_new` | Install a newer ruya-pack; the bundled runner's runner.json uses a newer format than the tool knows. |
| `runner.invalid_json` | Fix the JSON syntax of runner.json; check commas and quotes. |
| `runner.kind_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.kind_mismatch` | Set kind in runner.json to the component's type, or bundle the runner under a component of its own type. |
| `runner.licence_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.missing_field` | Add the key the message names; runner.json needs format, family, kind, version and arch, and entry for Wine and Proton. |
| `runner.not_a_file` | Make runner.json a regular file in the runner's folder; a link or a folder of that name is refused. |
| `runner.not_utf8` | Save runner.json as UTF-8. |
| `runner.too_big` | runner.json holds metadata only; keep it under 64 KiB. |
| `runner.type` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.unknown_key` | Remove the key; runner.json accepts only format, family, kind, version, arch, entry, capabilities, licence and source_url. |
| `runner.url_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `runner.version_invalid` | Fix the bundled runner's runner.json as the message says (05 section 6.2.1); the schema is in api/play/runner.schema.json. |
| `sig.bad_signature` | Run ruya-pack sign again with your key; do not edit play.sig by hand. |
| `sig.duplicate_key` | Run ruya-pack sign again. |
| `sig.format_too_new` | Run ruya-pack sign again. |
| `sig.malformed` | Run ruya-pack sign again. |
| `sig.play_files_changed` | play.files changed after signing; run ruya-pack sign again. |
| `sig.play_json_changed` | play.json changed after signing; run ruya-pack sign again. |
| `sig.rotations_changed` | Run ruya-pack sign again; do not edit play.sig by hand. |
| `sig.weak_key` | Run ruya-pack sign again. |
| `sig.wrong_build` | Run ruya-pack sign again after changing build. |
| `sig.wrong_id` | Sign this package, not a copy of another package's play.sig. |
| `sign.id_invalid` | Fix the id in play.json and sign again. Use a reverse-DNS id such as com.example.mygame: three or more parts, letters, digits, _ and -, no part starting with a digit, and - only in the last part. |
| `size.fat32` | Format the USB drive as exFAT: FAT32 cannot hold a file of 4 GiB or more. |
| `state.corrupt` | The console's trust state is damaged; this is not a package problem. |
| `state.io` | The console's trust state is damaged; this is not a package problem. |
| `store_sig.play_sig_changed` | Remove store.sig; only the store writes it. |
| `store_sig.without_play_sig` | Remove store.sig; only the store writes it. |
| `table.blank_line` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.duplicate` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.line_invalid` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.not_sorted` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.not_utf8` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.parent_not_dir` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.reserved_path` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.reserved_top_level` | Move the contents below another folder (for example payload/): .ref, launcher, runners and share at the top of a package belong to the console. |
| `table.too_big` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `table.too_many` | Run ruya-pack build to write play.files again; do not edit it by hand. |
| `text.bidi` | Write plain text: no markup, no links, no control or invisible characters. |
| `text.control` | Write plain text: no markup, no links, no control or invisible characters. |
| `text.empty` | Write at least one visible character, or leave the field out. |
| `text.link` | Write plain text: no markup, no links, no control or invisible characters. |
| `text.marks` | Put each combining mark on a character, at most 6 in a row; others are drawn over other text. The dotted circle U+25CC carries a mark shown alone. |
| `text.markup` | Write plain text: no markup, no links, no control or invisible characters. |
| `text.private_use` | Remove the character: private use characters and noncharacters mean something in one font only. |
| `text.too_long` | Write plain text: no markup, no links, no control or invisible characters. |
| `text.zero_width` | Remove the invisible character; a joiner (U+200C, U+200D) may only stand between two visible characters, a variation selector only directly after one. The guide's Text section lists other spellings. |
| `trust.different_developer` | Sign the package with your developer key. |
| `trust.needs_developer_mode` | Sign the package (ruya-pack sign), or turn on developer mode on the console. |
| `url.invalid` | Use a plain https:// address. |
| `url.not_https` | Use an https:// address. |
| `usage.error` | Run ruya-pack --help for the commands and options. |
| `value.range` | Use one of the values the message lists. |
| `value.unknown` | Use one of the values the message lists. |
| `video.audio_not_allowed` | Fix the video as the message says (05 section 5). |
| `video.bitrate_too_high` | Re-encode the video at a lower bitrate. |
| `video.codec_not_allowed` | Encode with VP9 or AV1 (WebM) or H.264 (MP4) and a supported audio codec. |
| `video.container_not_allowed` | Use a WebM or MP4 container. |
| `video.content_encoding` | Fix the video as the message says (05 section 5). |
| `video.file_too_large` | Fix the video as the message says (05 section 5). |
| `video.frame_rate_too_high` | Re-encode the video at 60 frames per second or less. |
| `video.header_invalid` | Fix the video as the message says (05 section 5). |
| `video.io` | Fix the video as the message says (05 section 5). |
| `video.no_duration` | Fix the video as the message says (05 section 5). |
| `video.no_video_track` | Fix the video as the message says (05 section 5). |
| `video.not_a_file` | Fix the video as the message says (05 section 5). |
| `video.resolution_too_large` | Scale the video down to 1080p. |
| `video.sample_entries` | Fix the video as the message says (05 section 5). |
| `video.too_long` | Shorten the video. |
| `video.track_not_allowed` | Fix the video as the message says (05 section 5). |
| `zip.crc_mismatch` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.declared_size_lies` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.duplicate_entry` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.encrypted` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.gap` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.leading_data` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.local_mismatch` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.malformed` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.method` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.multi_disk` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.not_a_zip` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.overlap` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.ratio` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.too_many_entries` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |
| `zip.trailing_data` | Build the zip with ruya-pack build; other zip tools may write what the console refuses. |

<!-- catalogue:end -->

## The samples

Both samples are public domain (CC0) and committed **without** any binary: the folder `package/` holds the manifest and the art (neither sample bundles third-party code, so neither has a `licences/` folder; bundled code would need one), and a script builds the program into `package/payload/` (git-ignored).

| Sample | What it shows | Build |
|---|---|---|
| [`samples/hello-play-native/`](../../samples/hello-play-native/README.md) | A native Linux game (the Hello Game sources) with a controller, saves in `data:saves` and only the input permission | `./build.sh` (a C compiler and SDL3 development files) |
| [`samples/hello-play-wine/`](../../samples/hello-play-wine/README.md) | A Windows program cross-compiled with `x86_64-w64-mingw32-gcc`, the OS's GE-Proton (`type: proton`, `source: system`), a saves path inside the prefix, a no-op first-run setup step, and `check.exe`, a 32-bit command-line program for the console's VM check | `./build.sh` (Fedora: `sudo dnf install mingw64-gcc mingw32-gcc`) |

Their tests (`services/ruya-pack/tests/samples.rs`) copy the folder to a scratch directory, write a stand-in file where the compiled program goes, and run `ruya-pack build`, `validate` and `inspect` on it; the tests need no compiler. CI's `samples` job compiles both (with `-Werror`), builds each zip with the real `ruya-pack` and inspects it. The art in both is made by `make-art.py` and checked by the same vetting the console uses.

## Sources

Checked on 2026-11-17 against: `docs/specs/05-play-packages.md` sections 1 to 15 (format, art, runners, permissions, signatures, updates, tooling, legal); `api/play/play.schema.json`; `services/ruya-pack` (`init`, `build`, `keygen`, `sign`, `validate`, `inspect` run from an empty folder to a signed zip on Windows, output quoted above; `src/fixes.rs` for the catalogue; `tests/guide.rs` and `tests/samples.rs`); `services/ruya-play-format`, `ruya-play-art` and `ruya-play-trust` through the tool; `shell/qml/InstallSourcesPage.qml` and `InstallPackagePage.qml` (mock backend only); `samples/hello-play-native/` and `samples/hello-play-wine/` (manifests and stand-in builds pass `build`, `validate` and `inspect`; CI compiles both C samples and builds and inspects their zips with `scripts/ci-samples-linux.sh`, RUY-822). `services/ruya-play` (the install service, RUY-829: Play1, the helper sandbox, the Flatpak commit with its fixed permission set). Feed updates are planned (T-241). What a console installs and starts ("Testing on a console" and "What exists today") was checked on 2026-12-23 against `services/ruya-play`, `ruya-pack`'s subcommands, the shell's install and compatibility pages, 05 section 7.3 and the console runs of RUY-100, RUY-902 and RUY-999.
