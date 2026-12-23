# RuyaOS — Saves: save games, save states and the Saves app

Status: **Draft v1 (RUY-135, 2026-12-23), nothing here is built** · Parent: [00-overview](00-overview.md) · Decisions: ADR-066, ADR-067, ADR-068 (*Proposed*), on top of ADR-020 (4), ADR-022, ADR-023, ADR-028, ADR-045, ADR-048 · Developer rules as built today: [saves-and-data](../developers/saves-and-data.md)

Two surfaces: a **Saves app** (`org.ruyaos.Saves`, first-party, on RuyaKit, in the Apps section) and a **developer SDK** (a file format, a small library, a kit slot picker). Each part names the ticket that builds it by its plan number (`SV-n`, §9).

**Decided by the owner (2026-12-23)**

| # | Decision |
|---|---|
| O1 | Everything it can cover, from the first version: an SDK game shows each save with picture and name; any other game is one block, "Game data", that can be kept, backed up and restored. Steam comes later (it syncs itself) |
| O2 | Save states are made and loaded **only in the game itself**. No row in Ruya Hub, no lifecycle event. The Saves app lists them |
| O3 | The same ROM in two emulators: the player is asked the first time, as for ROMs, and can change it in Settings. In-game saves only; states never carry over |
| O4 | The console keeps the last few older versions of each game by itself and clears the oldest |

Earlier and still binding: saves stay on the console and drives hold copies (ADR-020 (4)); profile homes are private and root stays out (ADR-023); no cloud (`00` §2).

## 1. Words

| Word (EN / TR) | For the player | For the developer |
|---|---|---|
| Save / Kayıt | Progress the game wrote | `kind: "save"`: your own format; you keep it readable across your versions |
| Save state / Anlık kayıt | A snapshot of one moment, made by a game or emulator that can do it | `kind: "state"`: a memory image. Valid only for the same core and `compat` id (§2.4) |
| In-game save / Oyun içi kayıt | What a ROM's own Save menu wrote | A `save` with a `format` such as `sram` (§2.5): the only thing two emulators may exchange |
| Slot / Yuva | A place that holds one save or state and is overwritten | A folder with a `slot.json` |
| Autosave / Otomatik kayıt | A save the game made by itself | A slot with `auto: true`. The console never makes one |
| Older version / Eski sürüm | An earlier copy the console kept | Nothing to do |
| Backup / Yedek | A copy on a USB drive | Nothing to do |
| Game data / Oyun verileri | All a game wrote, as one block, for a game without slots | Level 0 (§2.1) |

**What the OS cannot do.** It cannot turn a running game into a state: the graphics driver, open files and network connections do not go into a file and come back. The Hub's pause is not a save either; it ends with the power. A state's bytes always come from the game or emulator. **What the OS adds:** a write that a power cut cannot break, one way to name and picture a save, older versions, undo, copies on a drive, one place to see it all, and a refusal of a state that does not fit.

## 2. The developer SDK (SV-1, SV-9, SV-10, SV-11; surface: public-format and public-API)

**ADR-066 in one line:** a save is a file in the game's own folder; the SDK is a **format plus a library**, and no service stands between a game and its save.

### 2.1 Three levels

| Level | The game does | The player gets |
|---|---|---|
| 0 | Writes files under `$XDG_DATA_HOME`, atomically. No API, no declaration | One "Game data" block with older versions, restore, backup |
| 1 | Also ships `/app/share/ruya/saves.json` saying which paths are saves (§2.6) | The same, smaller and without caches |
| 2 | Uses the slot format through the library (or writes it itself) | Each save by name and picture, single delete with undo, refusal of a state that does not fit, exchange between emulators |

The smallest level 2 game (proposed API; C, errors left out):

```c
#include "ruya-saves.h"

ruya_saves *s;
ruya_saves_open(NULL, &s);                       /* NULL: this app has one game */
ruya_save_info i = { .slot = "slot1", .title = "Harbour gate",
                     .progress = "Chapter 3", .play_seconds = 4210,
                     .picture = png, .picture_len = png_len };
ruya_saves_write(s, &i, data, len);              /* whole or not at all */

ruya_saves_read(s, "slot1", &data, &len);        /* free() it */
ruya_saves_close(s);
```

### 2.2 The format, version 1 (tier C, experimental)

```
$XDG_DATA_HOME/saves/<game>/<slot>/slot.json      saves
$XDG_DATA_HOME/states/<game>/<slot>/slot.json     save states
                                   /data-<n>      the bytes, named by slot.json
                                   /picture-<n>.png
$XDG_DATA_HOME/.ruya/changes.json                 written by the console (§2.7)
$XDG_DATA_HOME/.ruya/inbox/<request>/             written by the console (§5)
```

`<game>` is `main` for an app that is one game, else the app's own id for it; for a ROM it is `rom-<sha1>`. `<game>` matches `[a-z0-9][a-z0-9._-]{0,63}`, `<slot>` `[a-z0-9][a-z0-9._-]{0,31}`. Files in `saves/` with no `slot.json` beside them stay level 0.

**A ROM is named by its primary SHA-1** (the record's `hashes.sha1`), not by its entry id: the entry id is random (`ruya-gamedata`), so a ROM that is deleted and imported again would lose its saves.

```json
{
  "format": 1,
  "kind": "state",
  "title": "Before the lighthouse",
  "progress": "World 2, 41 %",
  "play_seconds": 4210,
  "auto": false,
  "game": { "title": "Lanternfall", "system": "snes", "sha1": "<40 hex>" },
  "compat": "examplecore-4.1",
  "current": { "n": 7, "saved_at": 1766480400, "size": 131072, "sha256": "<64 hex>", "picture": true },
  "previous": { "n": 6, "saved_at": 1766476800, "size": 131072, "sha256": "<64 hex>", "picture": true }
}
```

`game` is absent for a game that is no ROM; `compat` is for a state, `format_id` (§2.5) for an in-game save. A reader ignores a key it does not know and refuses a `format` it does not know.

**Commit.** (1) Write `data-<n+1>` and its picture, `fsync` each. (2) Write the new `slot.json` to a temporary name with the old `current` as `previous`, `fsync`, rename over `slot.json`, `fsync` the folder. (3) Delete files that neither `current` nor `previous` names. The rename in (2) is the only commit point, so a crash or power cut at any step leaves the old or the new save, whole. **Read:** check size and SHA-256 of `current`; if they fail, use `previous` and say so. One writer per slot: the library holds an `flock` on the slot's folder.

A slot holds **one file**. A game whose save is many files packs them, or stays at level 0 or 1.

### 2.3 The library

| Call | Does | Fails with (negative errno, as `ruya_rom_*`) |
|---|---|---|
| `ruya_saves_open(game, &s)` | Uses `$XDG_DATA_HOME`; sweeps leftovers of a cut write | `-EINVAL`, `-ENOENT` (no data directory) |
| `ruya_saves_write(s, &info, data, len)` | §2.2's commit | `-ENOSPC` (the old save is whole), `-EFBIG`, `-EINVAL`, `-EBUSY` (another writer), `-EIO` |
| `ruya_saves_read(s, slot, &data, &len)` | `0`; `1` when `previous` was used | `-ENOENT`, `-EBADMSG` (both damaged), `-ENOTSUP` (`compat` does not fit) |
| `ruya_saves_list(s, kind, &list)` | Reads the `slot.json` files, newest first; no data | `-EIO` |
| `ruya_saves_remove(s, slot)` | The game's own delete; the console's older versions stay | `-ENOENT` |
| `ruya_saves_accept(s, ids, n)` | The `compat` ids this build can load | `-EINVAL` |
| `ruya_saves_changes(s, &list)` | What the console changed since the last call (§2.7) | |

- **Path-based, no fds** (reasons in ADR-066). It has no bus call and no dependency, and works the same off the console.
- **Delivery:** CC0 C files (`ruya-saves.c`, `.h`) that a game copies, as `ruya-rom-set.c` is today; later also in the `org.ruyaos.Platform` extension. The console's Rust reader is a second implementation, so both run the same case files, `api/saves/cases/` (whole, cut at every step, damaged, hostile).
- **Limits:** a save 256 MiB, a state 1 GiB; picture PNG, at most 1 MiB and 1280 x 720 (640 x 360 is enough); title 80 characters, progress 120; 100 slots per game and kind. The library refuses more; the console lists none beyond them and says that it left some out.
- **Never a quota:** the console never refuses a game its own save. Only the console's copies have a limit (§3.3).
- `fsync` can take tens of milliseconds: save from a worker thread. On `Stopping` or `SIGTERM` finish the write, then `SaveDone`. A game frozen in the middle of a write is safe: nothing is visible before the rename.

### 2.4 States

A state fits when its `compat` equals one of the ids the running build accepts; the default is equality with its own. An emulator uses `<core>-<version of its state format>` and raises it when the format changes; a libretro frontend has the core's name and version for it. The library refuses with `-ENOTSUP`; the game shows the slot dimmed with "Made by another version". A state is also tied to its ROM by the `rom-<sha1>` folder and `game.sha1`. The console never converts a state and never offers one to another app.

### 2.5 In-game save formats that can be exchanged

A closed list in the chapter, data and no code. First: `sram` (the cartridge's battery memory, raw bytes, nothing before or after), `eeprom`, `flash` (raw), `ps1-card` (a raw 128 KiB card). A save without a `format_id` is never offered to another app.

### 2.6 `saves.json` (level 1)

At `/app/share/ruya/saves.json`, beside ADR-035's `settings.json`: `{ "version": 1, "saves": ["data:profile", "config:game.ini"], "exclude": ["data:shadercache"] }`. Roots are `data:` and `config:`; at most 32 entries each, plain relative paths, no `..`, no wildcard. A bad file counts as none (logged). It replaces the planned AppStream keys `x-ruya-save-paths` and `x-ruya-cache-paths`: what an app does is not catalogue text (ADR-046). A `.play` package needs no such file: the console reads `data.saves` and `data.cache` of its installed `play.json` (`05` §10), which answers RUY-858.

### 2.7 When the player changes something from outside

The console changes a game's files only while the game is stopped (§4.3), so there is no signal and no race. It leaves `.ruya/changes.json` (slot, `deleted` or `restored`, time); `ruya_saves_changes()` returns the list and removes it. A level 0 game finds its files changed at its next start, like after a reinstall.

### 2.8 How each kind of project reaches it

| Project | Way |
|---|---|
| C, C++ | The two CC0 files |
| Rust | The same C files through `cc`, or the published format crate (`ruya-saves-format`, MIT OR Apache-2.0) |
| QML | `Saves` in RuyaPlatform (SV-9) on the same C files |
| Godot | `user://` is level 0 without work. Level 2: one CC0 GDScript file that writes the format (SV-17) |
| An emulator with its own files, RetroArch-like | Level 0: point `savefile_directory` and `savestate_directory` at `saves/` and `states/`. Level 2 is a patch in the emulator; the OS has no adapters (ADR-028) |
| Windows game in a `.play` | Level 0 in the prefix; the package declares `data.saves` |

**Kit component (SV-9):** `SlotPicker`, for the game's own Save and Load screens: a `RowGrid` of `ArtCard`s (400 x 225, `headlineCaption`: title, then progress and date), `mode` `save` or `load`, a "New save" first card in `save`, the unfit state dimmed with its reason. It emits `chosen(slot)`, `removeRequested(slot)` and draws no page around itself. The Saves app uses the same component.

### 2.9 `Platform1.Saves` (tier B, experimental, inside ADR-022's "Game data hub" line)

Only what a library cannot do. Statuses are Platform1's own.

| Member | Meaning | Ticket |
|---|---|---|
| `ShowSaves(game s) -> (status s)` | The shell opens the Saves app at this game, from the player's own press in the game's menu. Only the app in front | SV-10 |
| `RequestSharedSave(rom s, format s) -> (status s, request s)`, `CancelSharedSave(request s)`, signal `SharedSaveResponse(request s, status s)` | §5 | RUY-148 |

## 3. Older versions and undo (SV-3)

### 3.1 The unit

A **game** here is one app and one `<game>` folder, or one app's whole block. A level 0 block is `data/` and `config/` of the app (`03` §4.5a), or what `saves.json` or `play.json` names; never `cache/`. Until RUY-138, a Windows `.play` that declares nothing leaves out its prefix.

### 3.2 When a version is made

| When | Reason stored |
|---|---|
| The last instance of the app in that profile ended and something changed | `played` (`crashed` when it did not end by itself or by Stop) |
| At sign-in, for a game that changed after its newest version (power cut, a switch during the run) | `played` |
| Before the console restores, deletes, starts fresh or delivers a shared save | `before-…` |
| The player chooses "Keep a copy now" | `kept` |

A version holds the saves, and the states too while the whole is at most 256 MiB; above that the saves only, and its row says so. Files are copied (by reflink on the image's XFS, so an unchanged block costs no space), checked by size and SHA-256, and the manifest is written last: without a manifest there is no version. A file that changed while it was read is read once more, then the version is dropped. Files whose size, mtime, ctime and inode equal the last version's are not read again.

### 3.3 How many, how much (proposal for O4)

| Rule | Value |
|---|---|
| Automatic versions per game | **5**: the three newest, and the newest of each of the two earlier days that have one. Five short sessions tonight do not push out yesterday |
| Kept by the player | at most 10 per game, never cleared by the console |
| One version | at most 1 GiB; a bigger block gets none and says why |
| All versions and deleted saves of a profile | at most **10 GiB or 5 % of the disk**, the smaller |
| Free disk below 2 GiB | no automatic version; automatic ones are cleared first |
| Cleared in this order | deleted saves past 30 days; automatic versions, oldest first, from the games with the most |
| Never cleared by the console | a game's newest version from a normal end; a kept one. These may pass the limit; the app then says how much they use |

### 3.4 Restore and delete

**Restore:** safety version, copy into a staging folder beside the target, verify, then exchange the folders in one rename (`RENAME_EXCHANGE`). With more than one root a journal is written first; a start of the app finishes or undoes it before the game runs (`ExecStartPre=-`, as `steam-default-tool`: one `stat` when there is nothing to do). **Delete** moves a slot or block into the profile's store for 30 days; "Undo" moves it back, under a new slot name when that one is in use again.

### 3.5 Where

`/var/home/ruya-p<N>/.local/share/ruyaos/saves/<app-id>/` with `versions/`, `objects/<sha256>`, `deleted/`, `journal.json`: 0700, the profile's own, outside every sandbox (the sandbox floor withdraws home and `xdg-data`, `01` §3 item 15). One folder per app, so removing an app's data is one removal. A manifest names format, app id, commit and maker (ADR-064), app version, reason, time and each file's root, path, size and SHA-256. Code that runs unsandboxed as the profile could change it: the known limit of ADR-022.

## 4. The console's side

### 4.1 Who does what (ADR-067)

| Part | Runs as | Does |
|---|---|---|
| `ruya-saves` (`org.ruyaos.Saves1`, internal) | system user `ruya-saves`, no capability, no network, no home | Rules, the signed-in profile's catalogue in memory, jobs (`ruya-jobs`), vetted pictures in `/run/ruya-saves` |
| `ruya-saves-agent` | the profile's user, short-lived, no bus, no network (ADR-045's reader pattern) | Walks, copies, verifies, exchanges files through `ruya-fs` |
| `ruya-session` | root | Runs the agent in the profile's manager; keeps the app from starting while it writes. Parses nothing |
| `ruya-artvet` | its own user | Makes a small WebP of a slot's PNG (new role `save-picture`; its socket admits `ruya-saves` as a second peer, an amendment of ADR-063 point 1) |
| `ruya-platform` | its own user | `Platform1.Saves`, `Platform1.SavesManage` |
| shell | `ruya-shell` | Cards, PINs, closing a game, the game page's row |

**A run.** `ruya-saves` emits `RunWanted(run)` (a declared service signal to `Session1`, a hint). `ruya-session` calls the root-only `TakeRun(run) -> (status, profile, app, writes, request)`, checks that the profile is the signed-in one and, for `writes`, that no instance of the app exists (§5's delivery into the inbox is the one exception and has its own kind), runs the agent with the request on its standard input and gives the bounded output to `PutResult(run, data)`. `ruya-saves` checks every byte again. `ruya-session` reports ends with `AppEnded(profile, app, clean)`. While a writing run lasts, `Launch` of that app waits for it at most 10 s, then answers the new status `saves-busy`. A reading run (list, automatic version) gives way: the launch cancels it.

**Policy.** Shell and root call `Saves1`; `ruya-platform` through `method_callers`, only the members its two doors forward. `TakeRun`, `PutResult`, `AppEnded` are root only. No reply carries a path.

**Cost at 40 games:** opening the Saves app is 1 call and 1 agent run at most (0 when nothing ended since the last one); a game page of the app 2 calls and one picture call per 32 slots; the shell's game page 1 call, no run. The agent walks at most 20,000 files per app and 5,000 slots per profile, and says when it stopped.

### 4.2 The manager door, `Platform1.SavesManage` (first-party only, experimental; SV-5)

The admission of `RomsManage` (ADR-048 A12.2, A15.5) with one change: `manager-apps` names the door beside the id (`org.ruyaos.Saves saves.manage`), so the ROM Manager cannot open this one. Permission `saves.manage`, allowed while unset. It serves the **caller's own profile only**, so no member needs an admin; a temporary guest is not admitted (its data ends with it), a kept guest-role profile is.

| Member | Does |
|---|---|
| `ListGames(offset, limit)` | `id`, `app`, `app_name`, `title`, `block`, `saves`, `states`, `bytes`, `changed`, `versions`, `kept_bytes`, `running`, `installed`, `too_large` |
| `ListSlots(game, offset, limit)`, `ListVersions(game)`, `ListDeleted(offset, limit)` | Records from §2.2 and §3; ids are opaque |
| `OpenPictures(ids)` (SV-18) | As `OpenArt`: 1 to 32, `a(ssh)`, tokens |
| `Delete(ids)`, `Undelete(ids)`, `Restore(version)`, `Keep(game)`, `SetKept(version, b)` | Act at once; each can be undone |
| `Request(action, args) -> (status, request)`, `ManageResponse(request, status)` | The shell shows its card and acts: `close-game`, `empty-deleted`, `delete-version`, later `copy-to-drive`, `copy-from-drive`, `copy-to-profile` |
| `GamesChanged(ids)`, `JobChanged(job)` | To registered, admitted instances |

**Rule for the split:** what can be undone and stays in the profile acts at once; what ends a game, cannot be undone, or leaves the profile goes through the shell's card. Statuses beside the common ones: `running`, `busy`, `not-found`, `no-space`, `too-large`, `damaged`, `other-maker`.

**Pictures and the fd rule (SV-18).** An fd of a profile's own file may never leave (`fdrule::may_leave`), so a slot's PNG is never handed out: `ruya-saves` hands out only its own vetted WebP, through the same rule, which moves with its opener from `ruya-gamedata` into a shared crate. The cache is in memory-backed `/run`, at most 64 MiB, and is emptied at a profile switch.

### 4.3 Situations

| Situation | What happens |
|---|---|
| The game runs or is paused | Everything can be seen; `Keep`, `Delete` and `Restore` answer `running`. The app offers **Close game**; the shell closes it as the Hub does (it may save), then the app reads the list again before the player confirms |
| Disk full | A game's write fails with the old save whole; a version, restore or copy stops before it changes anything (`no-space`) |
| Uninstall | Data and versions stay (today's default). With "Also delete saved data" both go, for every profile, as the switch says today (O-5) |
| An app of another maker takes the id | RUY-2142 decides who gets the data. Restoring a version made under another maker answers `other-maker` and needs the shell's card |
| The app was removed, its data stays | Listed as "Not installed"; delete, keep and copy work; restore too |
| Profile deleted | Its home goes, versions included; `ruya-saves` forgets it (ADR-062) |
| Factory reset | Everything on the console goes; drives keep their copies |
| Profile switch or lock during a run | A reading run ends; a writing one finishes (bounded), then the switch goes on as today |
| Console update or rollback | `/var` stays. A manifest of a newer format is listed, not restored |
| Steam | Not listed. The app table (ADR-043) gets `saves = none` for it: its data is tens of gigabytes, Steam Cloud owns it, and a restore under it would make a conflict. Later at most read-only copies (§8) |

### 4.4 Settings and other shell surfaces

- **Settings > Privacy > App permissions:** an app that asked for a shared save gets the row **Saves from other emulators**: Always allowed / Ask each time / Not allowed.
- **Game page (`02` §1.8, SV-8):** the row **Saves** in Manage, value "3 saves · 21 Dec" or "Game data · 48 MB", absent when there is nothing; Accept opens the Saves app at the game. No second save UI in the shell.
- **Uninstall confirm:** unchanged words; the switch also removes the older versions.
- **Reset game data (RUY-1237):** becomes "Start fresh" on this machinery: a kept version, then the block is moved to deleted. No second set-aside.
- **The Saves app is not there:** it ships in the image's installation as the ROM Manager does and cannot be uninstalled. On an image without it the game page's row is absent and `ShowSaves` is `failed`; versions, the library and the kit picker do not need it.

## 5. One ROM, two emulators (ADR-068; RUY-148, SV-14)

**Two apps never use one file.** The console gives the asking app a **copy** in its own inbox; it commits that to its own slot. Whatever an app then writes, the other app's save is untouched.

1. **Ask.** When the player opens a ROM, the emulator calls `RequestSharedSave(<entry id>, "sram")`. It must be in front and hold a grant for that ROM.
2. **Candidate.** `ruya-platform` turns the entry id into its SHA-1 (`GameData1.ListEntries`). The candidate is the newest `sram` save of another installed app in this profile for the same SHA-1. None: the request ends as `cancelled`, the same word as a refusal, so an app learns nothing about others; no card is shown.
3. **Card** (unset permission), over the app like the ROM card: "Use your Lanternfall save from Snes Player?" / "Saved 21 Dec, 20:14. Retro Box gets its own copy; the save in Snes Player stays as it is." Buttons **Always**, **Only this time**, **Don't allow**; focus on Only this time. Stored per profile and receiving app as `saves.shared` (ADR-064 applies); Always covers every ROM of that app.
4. **Deliver.** A version of the receiver's saves is made first, then the copy appears whole in `.ruya/inbox/<request>/`. This is the one write into a running app's folder, and only a new folder there. `SharedSaveResponse(ok)`; the library reads, checks and commits it, then removes the folder.
5. **Next time.** The console remembers the SHA-256 both held at the last hand-over:

| Receiver's save | Other app's save | With Always |
|---|---|---|
| unchanged | unchanged | nothing to do (`cancelled`) |
| unchanged | newer | copied without a card |
| changed | unchanged | nothing to do |
| changed | changed | **always a card**: "Two saves for Lanternfall", one row per app with its date. The receiver's own save is kept as an older version when the other is chosen; the other app's save never changes |
| exists, never exchanged | exists | the same card |

Not covered: states, memory cards with many games unless `ps1-card`, emulators at level 0, a port that got its ROM as `${rom}`.

## 6. The Saves app (SV-6 design, SV-7 build)

`apps/saves`, `org.ruyaos.Saves`, built as `apps/rom-manager` is: RuyaKit, `RuyaAppHost`, RuyaPlatform's `SavesManage` with a mock, `Lifecycle`. It appears in the Apps section by itself. Existing components and tokens only, plus `SlotPicker`; **SV-6 draws every page before SV-7** and owns the numbers. The rows below fix content and copy.

**Frame:** `TabBar` **Games**, **Deleted**, later **USB drive**; `PageTitle`, `HintBar`, the state panel of the ROM Manager (moved to the kit when this app needs it).

| Page | Rows and focus |
|---|---|
| **Games** | `WholeRowsList` of two-line `SettingRow`s, newest first. Label: the game. Detail: "Snes Player · 2 saves · 3 save states", or "Game data · 48 MB". Value: "21 Dec"; "Running" while it runs; "Not installed". Last line, not focusable: "Older versions use 1.2 GB." Focus on the first row |
| **A game with slots** | `GlideColumn`: **Saves** (`SlotPicker`), **Save states** (the same; caption's second line the emulator), **Older versions** (rows). Accept on a slot opens a sheet: title, progress, play time, date, size; **Delete** |
| **A game as a block** | A row **Game data** (size, last change), **Keep a copy now**, then **Older versions**. Note: "This game does not tell Ruya about single saves." |
| **Older versions** | Row: "21 Dec, 21:40", detail "After playing · 2.1 MB" (or "Before a restore", "After a crash"), value "Kept" when kept. Accept: a sheet with **Restore** (focused), **Keep** / **Don't keep**, **Delete…** (the shell's card: it cannot be undone) |
| **Restore confirm** | `DialogCard`: "Go back to 21 Dec, 21:40?" / "Your saves of now are kept as an older version." A block adds "Its settings go back too." **Cancel** (focused), **Restore** |
| **Deleted** | Rows as on Games, detail "Deleted 20 Dec · 29 days left"; Accept: **Put back**; at the end **Empty** (the shell's card, `dangerFill`) |
| **Running** | Instead of a confirm: "Close Lanternfall first" / "It may save once more when it closes." **Close game**, **Cancel** |

Delete asks nothing, because it can be undone: it acts and the page shows "Deleted. Undo" for as long as it is open. Back leaves every sheet, then the page, then the app. Every string from a game is plain text, one line, control and direction characters removed, and stands beside the app's name, which comes from the console.

**States:** loading: title only. Empty: "No saves yet. They appear here when you play." Failed: "Saves can't be read right now." with **Try again** and the details line. Damaged slot: the card says "Damaged", Accept offers the older versions. Left out: "Some saves are not listed."

| English | Turkish |
|---|---|
| Saves (the app) / Games / Deleted | Kayıtlar / Oyunlar / Silinenler |
| Save states / Older versions / Game data | Anlık kayıtlar / Eski sürümler / Oyun verileri |
| Keep a copy now / Kept / Don't keep | Şimdi bir kopya sakla / Saklandı / Saklama |
| Go back to 21 Dec, 21:40? / Restore | 21 Ara 21:40 kaydına dönülsün mü? / Geri yükle |
| Your saves of now are kept as an older version. | Şimdiki kayıtlarınız eski sürüm olarak saklanır. |
| Deleted. Undo / Put back | Silindi. Geri al / Geri koy |
| Close Lanternfall first / It may save once more when it closes. | Önce Lanternfall'ı kapatın / Kapanırken bir kez daha kaydedebilir. |
| No saves yet. They appear here when you play. | Henüz kayıt yok. Oynadıkça burada görünür. |

The Turkish is a draft for the owner's glance.

## 7. Copies that leave the profile

### 7.1 USB drive (RUY-75, SV-13)

`RuyaOS/Saves/<profile name>/<game>/<UTC time>.tar.zst`, one plain archive per game, `manifest.json` first in it (the version's manifest plus profile name). ADR-020 (4) holds: a **copy**, never a move.

**Route**, because only `ruya-shell` may write to a mounted drive and no root service handles the bytes: the agent streams the archive to `ruya-saves` over a unix socket (peer uid checked, a one-time run token) into the spool `/var/lib/ruyaos/savespool` (`ruya-saves`, group `ruya-shell` reads); `ruya-devices` copies it to the drive, `fsync`s, reads it back and compares the SHA-256; the spool file goes. Bringing back is the reverse: the archive is copied whole into the spool, checked, and unpacked by the agent as a **restore** (§3.4), or as extra slots when the player chooses "Add beside my saves".

Reading a drive starts only from the player's act. The archive is hostile input: at most 20,000 files and the sizes of §2.3 and §3.3, only regular files and folders, no absolute path, no `..`, no link, unpacked by the agent alone. An unplugged drive ends the job; an archive without its final name does not count.

### 7.2 Another profile (SV-16)

A copy through the same spool: the sender's agent packs, the receiver's agent unpacks as extra slots, or as a restore for a block. The shell's card asks for the receiver's PIN (question O-2). "Move" is this copy and then the player's own Delete.

## 8. Windows games and Steam

- **`.play` with Wine or Proton (RUY-138, rewritten):** the block is `data.saves`; when the package declares none, `drive_c/users/<user>` of its prefix minus `Temp`, caches and shader folders. A link is never followed; one that stays inside the block is stored as a link, any other (`dosdevices`, folders pointing out) is left out. A rebuilt prefix (`05` §6.3 step 5) gets the last version back.
- **Registry-only saves:** not covered; the block misses them, and the chapter says so.
- **Steam:** after the goal RUY-956; read-only copies out of `compatdata` for games without Steam Cloud, never a write into Steam's folders.
- **Heroic, Lutris:** one block each, usually too large for versions; the app says so. Finding single games in them needs a list of known places (O-6).

## 9. Ticket plan

`SV-n` are plan numbers; the lead creates the tickets. All `phase:5`. Every ticket: `dev.ps1 test` ALL GREEN, the spec sections it changes, and for public parts the Definition of done of [api-surface](../developers/api-surface.md).

**Order.** Stage 0 gives developers the SDK and needs no service. Stage 1 gives players the app with older versions. Each later stage stands by itself.

| Plan | Ticket | Stage | Size | After | Labels |
|---|---|---|---|---|---|
| SV-1 | The slot format and `ruya-saves.c`, in both samples | 0 | M | none | `area:docs area:services surface:public-format owner:builder` |
| SV-2 | **RUY-136 rewritten:** spike, the agent's sandbox on the Dell | 1 | S | none | `area:services spike owner:lead` |
| SV-3 | `ruya-saves-agent`: list, versions, restore, delete | 1 | M | SV-1, SV-2 | `area:services complexity:complex surface:internal` |
| SV-4 | **RUY-146 rewritten:** `ruya-saves`, `Saves1`, the runs in ruya-session | 1 | M | SV-3 | `area:api area:services area:image complexity:complex surface:internal` |
| SV-5 | `Platform1.SavesManage`, admission per door, kit binding and mock | 1 | M | SV-4 | `area:api area:services area:shell complexity:complex surface:public-API` |
| SV-6 | Design: the Saves app, `SlotPicker`, the cards | 1 | S | none | `area:docs owner:lead` |
| SV-7 | **RUY-147 rewritten:** the Saves app | 1 | M | SV-5, SV-9, SV-18 | `area:shell surface:none` |
| SV-8 | Game page row; uninstall removes the versions | 1 | S | SV-4, SV-7 | `area:shell area:services surface:none` |
| SV-9 | `SlotPicker` and the QML `Saves` for games | 1 | M | SV-1, SV-6 | `area:shell surface:public-API` |
| SV-10 | `Platform1.Saves.ShowSaves` | 2 | S | SV-7 | `area:api area:services area:shell surface:public-API` |
| SV-11 | `saves.json` and `play.json` paths narrow the block | 2 | S | SV-3 | `area:services surface:public-format` |
| SV-12 | **RUY-75 rewritten:** the archive, the spool, the drive | 3 | M | SV-4 | `area:api area:services complexity:complex surface:internal` |
| SV-13 | USB drive in the Saves app and the shell's card | 3 | M | SV-12, SV-7 | `area:shell surface:none` |
| SV-14 | The shared-save card and its Privacy row | 4 | S | SV-15 | `area:shell surface:none` |
| SV-15 | **RUY-148 rewritten:** the shared-save door and hand-over | 4 | M | SV-4, SV-1 | `area:api area:services complexity:complex surface:public-API` |
| SV-16 | Copy to another profile | 5 | M | SV-12, O-2 | `area:services area:shell complexity:complex surface:internal` |
| SV-17 | A GDScript file for the format, with a sample | 5 | S | SV-1 | `area:docs surface:public-format` |
| SV-18 | Slot pictures: vetted, cached, handed to the Saves app | 1 | M | SV-5 | `area:services area:shell complexity:complex surface:public-API` |
| RUY-138 | **Rewritten:** the Windows `.play` block | 5 | M | SV-11 | `area:services complexity:complex surface:internal` |
| RUY-1237 | **Rewritten:** Start fresh | 5 | S | SV-7 | `area:services area:shell surface:internal` |

### 9.1 Scope and acceptance

| Plan | Goal and scope | Acceptance criteria | Files |
|---|---|---|---|
| SV-1 | A developer saves in ten lines and a power cut cannot break it. §2.2 to §2.4, 2.8's C row; `hello-game` and `chip8` move to it (`chip8` names by SHA-1); the chapter's first page is the ten lines | The case files pass; a kill after every system call of a write leaves the old or new save; `-ENOSPC` keeps the old one; a state with another `compat` is refused; damaged `current` reads `previous`; the schema is checked by a test | `samples/common/ruya-saves.c`, `.h`, both samples, `api/saves/`, `docs/developers/saves-and-data.md`, `api-surface.md` |
| SV-2 | Facts for ADR-067. A transient unit in a profile's manager that writes only two folders of the home; reflink and `RENAME_EXCHANGE` on the installed disk; time and size of a version for three real games; a launch held during a run; the ruya-shell write route to FAT, exFAT, NTFS, ext4 | Commands and numbers in the Outcome; ADR-067 confirmed or changed; SV-3, SV-4, SV-12 corrected | `scripts/spikes/saves-agent/`, `00`, this file |
| SV-3 | §3 as a pure core with a Linux half; crate `ruya-saves-format` for the format | Retention table tested by property; a cut at every step of restore and delete recovers; no link is followed, no path leaves the app's folder; the newest good version is never cleared; a block that changes while read gives no version; the shared case files pass | `services/ruya-saves*`, `services/PATTERNS.md` |
| SV-4 | §4.1 and §4.3: contract first, service, unit, policy, session half, mock; the app table's `saves = none` for Steam | Contract and policy lints; profile A cannot list B; a write is refused while the app runs or is frozen; `Launch` waits, then `saves-busy`; a hostile agent answer is dropped whole; a version exists after a run ends; VM: `vm-saves-check.sh versions restore`, exposure not above 1.6 | `api/dbus/org.ruyaos.Saves1.xml`, `Session1.xml`, `services/ruya-saves`, `services/ruya-session`, `image/rootfs`, `security-baseline.json`, `scripts/vm-saves-check.sh` |
| SV-5 | §4.2 without pictures. `manager-apps` gets a door per id | The ROM Manager gets `not-allowed` here and the Saves app there; a third-party app hears and learns nothing; a temporary guest is refused; a conformance case per member; the binding follows the XML by test | `Platform1.xml`, `services/ruya-platform`, `shell/kit/platform`, `docs/developers/saves-manager-door.md` |
| SV-6 | Boards for §6, `SlotPicker`, the cards of §5 and §7, EN and TR, 720p and 1080p, 100 to 200 % | Exported to `docs/design/saves/`; rows in `04` §5; the owner has seen it | `docs/design/saves/`, `04` |
| SV-7 | §6 without USB, on the mock and the door | `tst_saves*` for every page, state, refusal and focus step; opens with 1 call at 40 games; shots in two themes read; in the image's installation and in Apps | `apps/saves/`, `image/`, `scripts/` (app build) |
| SV-8 | §4.4's game page row; `ruya-store` and `ruya-play` remove `saves/<app-id>` with the data | One call per page; row absent for Steam and for nothing; uninstall with the switch leaves no version, without it leaves all; VM: `vm-saves-check.sh uninstall` | `AppDetailPage.qml`, `services/ruya-store`, `ruya-play`, `ruya-session` |
| SV-9 | §2.8's kit component and `Saves` in RuyaPlatform over the C files; no D-Bus | Works with a controller alone, focus asserted; an unfit state is dimmed with its reason; writes off the GUI thread; a small QML sample saves and loads; row in `04` §5 | `shell/kit`, `samples/`, `04` |
| SV-10 | §2.9's first row | Only the app in front; another app's game cannot be named; Back returns to the game | `Platform1.xml`, `services/ruya-platform`, shell |
| SV-11 | §2.6 | Hostile paths refused; a bad file counts as none; a declared `exclude` is not in a version; RUY-858 closes | `api/saves/`, `services/ruya-saves*`, docs |
| SV-12 | §7.1's route and format | Round trip byte for byte; hostile archives refused; a pulled drive leaves no counted archive; nothing stays in the spool; VM with a hot-plugged stick: `vm-saves-check.sh drive` | `Devices1.xml`, `Saves1.xml`, `services/ruya-devices`, `ruya-saves` |
| SV-13 | The USB tab, the shell's drive card, progress and results | Flow tests per status, drive removed at each step, focus asserted, shots | `apps/saves`, shell |
| SV-14 | §5's two cards, the Privacy row | Card per row of §5's table; three stored values; shots | shell |
| SV-15 | §5's door, candidate rule and hand-over; `chip8` plus a second build of it as the pair | The table of §5 as tests; "none" and "refused" look alike; the giver's file is never opened for writing; a version of the receiver exists first; VM: `vm-saves-check.sh shared` | `Platform1.xml`, `services/ruya-platform`, `ruya-saves`, `samples/chip8`, docs |
| SV-16 | §7.2 | Wrong PIN gives nothing; the receiver's saves are never overwritten; the sender learns nothing of them | shell, `ruya-saves` |
| SV-18 | `save-picture` in `ruya-artvet`, `OpenPictures`, the fd rule and its opener in a shared crate, the kit's image source (as `artUrl`) | Only the service's own WebP leaves; a hostile PNG shows the placeholder; 40 slots cost 2 calls; the cache is empty after a profile switch | `services/ruya-artvet*`, `ruya-gamedata`, `ruya-saves`, `ruya-platform`, `shell/kit/platform` |
| SV-17 | §2.8's Godot row | The case files pass in headless Godot, or the ticket says why that cannot run here | `samples/` |

### 9.2 The old tickets

| Ticket | What happens |
|---|---|
| RUY-136 (T-400) | Rewrite as SV-2: the agent questions remain, the Ludusavi part goes (O-6) |
| RUY-146 (T-309) | Rewrite as SV-4; the agent half is SV-3. "Move to a drive" goes |
| RUY-147 (T-310) | Rewrite as SV-7: an app, not a Settings page |
| RUY-148 (T-311) | Rewrite as SV-15. Declare becomes SV-11, open SV-10, notify §2.7, the guide SV-1; `RegisterSaves` goes (the slot says it) |
| RUY-75 (T-215) | Rewrite as SV-12. Keep on uninstall exists; per-app sizes stay with RUY-81 |
| RUY-138 (T-402) | Rewrite, `.play` only; the Steam part waits (§8) |
| RUY-858 | Close: `play.json` is the carrier (§2.6) |
| RUY-1237 | Rewrite on this machinery, after SV-7 |
| RUY-2142 | Stays, before SV-8: its answer decides `other-maker` |
| RUY-171 | Stays; its saves page now depends on SV-4, not on a screen |

## 10. Acceptance matrix

ADR-028's rules and the proposal's edge cases (its §26) that apply. "Test" is where it is proved.

| Case | Behaviour | Test |
|---|---|---|
| Power cut while a game saves | Old or new save, whole | SV-1 |
| Power cut during a restore, delete or version | Finished or undone before the next start of the game; a version without a manifest does not exist | SV-3 |
| Crash of the game during a save | Slot: old save. Block: version marked "After a crash"; the last good one stays | SV-3, SV-4 |
| A save changes while it is copied | Read again once, else no version | SV-3 |
| Restore | Safety version, staging, verify, exchange; never while the game runs or is paused | SV-3, SV-4 |
| Disk fills | The game's save, and versions already there, are untouched | SV-1, SV-3 |
| The only good copy | Never cleared by the console | SV-3 |
| A game writes a newer save format | Older versions stay; after an app rollback the player restores one | SV-3 |
| Damaged or encrypted save | Never opened or repaired; shown as damaged only by its checksum | SV-1, SV-7 |
| State of another core or version | Refused, never converted | SV-1 |
| Two apps want one ROM's save | Copies, §5's table | SV-15 |
| Duplicate from a drive | Same SHA-256: "Already here", nothing is added | SV-12 |
| Several save folders | One block, several roots, one journal | SV-3 |
| No known save place | The whole block | SV-3 |
| App removed | Data and versions stay unless the player says otherwise | SV-8 |
| Several players | Own home, own store; the door serves the caller's profile only | SV-4, SV-5 |
| Link in a save folder | Not followed | SV-3 |
| Names in upper and lower case | Kept; a name the drive cannot hold is inside the archive, not a file on it | SV-12 |
| Read-only, full or pulled drive | Said clearly; no half archive counts | SV-12, SV-13 |
| `ruya-saves` restarts | Memory only: a new run lists again; a journal is found by the agent | SV-4 |
| Prefix rebuilt | The last version is put back | RUY-138 |
| Steam Cloud | Never touched; Steam is not listed | SV-4 |
| Progress on a server | Nothing to list; the block says nothing false | SV-7 |

Rejected from the proposal: per-game "save profiles", access leases, save conversion, cloud conflicts, file watching (a run at the end of a game and at sign-in finds every change), registry backup.

## 11. Owner questions

| # | Question | Recommendation |
|---|---|---|
| O-1 | May any app but Ruya's own Saves app see all games' saves? | **No.** Only the app in the image, like the ROM Manager |
| O-2 | Copy a save to another profile: who agrees? | **The receiving person, with their PIN** (without one, a confirm). A copy, no admin shortcut |
| O-3 | Backups on a USB drive are plain files anyone with the drive can open. A "Game data" block can hold a game's sign-in | **Allow, with one sentence of warning for blocks.** Encryption means a password to lose |
| O-4 | Older versions: 5 per game, at most 10 GB or 5 % of the disk per profile? | **Yes** |
| O-5 | "Also delete saved data" at uninstall also removes the older versions, for every profile? | **Yes.** The switch must do what it says |
| O-6 | Use Ludusavi's list of save places? | **Not now.** Only Heroic and Lutris games would need it; its licence and data origin are unchecked |
