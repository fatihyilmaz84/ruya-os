# RuyaOS — Saves: save games, save states and the Saves app

Status: **Draft v2 (RUY-135, 2026-12-23), nothing here is built** · Parent: [00-overview](00-overview.md) · Decisions: ADR-066, ADR-067, ADR-068 (*Proposed*), on top of ADR-020 (4), ADR-022, ADR-023, ADR-028, ADR-045, ADR-048 · Developer rules as built today: [saves-and-data](../developers/saves-and-data.md)

Two surfaces: a **Saves app** (`org.ruyaos.Saves`, first-party, on RuyaKit, in the Apps section) and a **developer SDK** (a file format, a small library, a kit slot picker). Each part names the ticket that builds it (`SV-…`, §9).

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
| Save / Kayıt | Progress the game wrote | A slot under `saves/`: your own format; you keep it readable across your versions |
| Save state / Anlık kayıt | A snapshot of one moment, made by a game or emulator that can do it | A slot under `states/`: a memory image, valid only where its `compat` id fits (§2.4) |
| In-game save / Oyun içi kayıt | What a ROM's own Save menu wrote | A save with `format_id` `sram` (§2.5): the only thing two emulators may exchange |
| Slot / Yuva | A place that holds one save or state and is overwritten | A folder with a `slot.json` |
| Autosave / Otomatik kayıt | A save the game made by itself | `auto: true`. The console never makes one |
| Older version / Eski sürüm | An earlier copy the console kept | Nothing to do |
| Backup / Yedek | A copy on a USB drive | Nothing to do |
| Game data / Oyun verileri | All a game wrote, as one block, for a game without slots | Level 0 (§2.1) |

**What the OS cannot do.** It cannot turn a running game into a state: the graphics driver, open files and network connections do not go into a file and come back. The Hub's pause is not a save either; it ends with the power. A state's bytes always come from the game or emulator. **What the OS adds:** a write that a power cut cannot break, one way to name and picture a save, older versions, undo, copies on a drive, one place to see it all, and a refusal of a state that does not fit.

## 2. The developer SDK (surface: public-format and public-API)

**ADR-066 in one line:** a save is a file in the game's own folder; the SDK is a **format plus a library**, and no service stands between a game and its save.

### 2.1 Three levels

| Level | The game does | The player gets |
|---|---|---|
| 0 | Writes files under `$XDG_DATA_HOME`, atomically. No API, no declaration | One "Game data" block with older versions, restore, backup |
| 1 (second round) | Also ships `/app/share/ruya/saves.json` saying which paths are saves (§2.6) | The same, smaller and without caches |
| 2 | Uses the slot format through the library (or writes it itself) | Each save by name and picture, single delete with undo, refusal of a state that does not fit |

An app with at least one slot is listed by its slots. Its other files are a block beside them only when `saves.json` names them, so put progress in slots.

The smallest level 2 game (proposed API, C):

```c
#include "ruya-saves.h"

ruya_saves *s = NULL;
void *data = NULL;
size_t len = 0;

if (ruya_saves_open(NULL, NULL, &s) < 0)         /* one game, no options */
    return;
ruya_save_info i = { .kind = RUYA_SAVE, .slot = "slot1", .title = "Harbour gate",
                     .progress = "Chapter 3", .play_seconds = 4210 };
/* a state: .kind = RUYA_STATE, .compat = "examplecore-4.1", and open with that id in .accepts */
int err = ruya_saves_write(s, &i, bytes, size);  /* whole or not at all; < 0: tell the player */

if (ruya_saves_read(s, RUYA_SAVE, "slot1", &data, &len) >= 0)
    free(data);                                  /* after loading it */
ruya_saves_close(s);
```

### 2.2 The format, version 1 (tier C, experimental; SV-1)

```
$XDG_DATA_HOME/saves/<game>/<slot>/slot.json      saves
$XDG_DATA_HOME/states/<game>/<slot>/slot.json     save states
                                   /data-<n>      the bytes of generation n
                                   /picture-<n>.png
$XDG_DATA_HOME/.ruya/inbox/<request>/             written by the console (§5, later)
```

`<game>` is `main` for an app that is one game, else the app's own id for it; for a ROM it is `rom-<sha1>`. `<game>` matches `[a-z0-9][a-z0-9._-]{0,63}`, `<slot>` `[a-z0-9][a-z0-9._-]{0,31}`. The folder says the kind and the game; the file does not repeat them.

```json
{
  "format": 1,
  "game": { "title": "Lanternfall", "system": "snes" },
  "current": {
    "n": 7, "saved_at": 1766480400, "size": 131072, "sha256": "<64 hex>", "picture": true,
    "title": "Before the lighthouse", "progress": "World 2, 41 %",
    "play_seconds": 4210, "auto": false, "compat": "examplecore-4.1"
  },
  "previous": {
    "n": 6, "saved_at": 1766476800, "size": 131072, "sha256": "<64 hex>", "picture": false,
    "title": "The harbour", "progress": "World 2, 38 %",
    "play_seconds": 3980, "auto": false, "compat": "examplecore-4.1"
  }
}
```

| Key | Rule |
|---|---|
| `format`, `current` with `n`, `saved_at`, `size`, `sha256` | required |
| `game` | absent when the app is one game; `title` as below, `system` a system id |
| `title`, `progress` | optional; at most 80 and 120 Unicode characters (320 and 480 bytes). Refused, not stripped: what `play.json`'s texts refuse (`05` §4, `text::check_plain`), line breaks included |
| `play_seconds`, `auto`, `picture` | optional; 0 and `false` when absent |
| `compat`, `format_id` | `[A-Za-z0-9._+-]{1,64}`; `compat` is required in a state and allowed in a save, `format_id` (§2.5) only in a save |
| `previous` | **optional**: the last generation that passed its check. The library keeps it for a save, and for a state of at most 16 MiB |
| the file | UTF-8 without BOM, at most **64 KiB**, no deeper than the example, integers from 0 to 2^53, **no key twice**; anything else is a damaged slot |

**Commit**, under an `flock` on the slot's folder:

1. A new folder is made and its parents are `fsync`ed, up to `$XDG_DATA_HOME`.
2. `n` is one above the highest `data-<n>` **present**, whatever `slot.json` says. Write `data-<n>` and the picture, `fsync` each.
3. The old `current` becomes `previous` only when its size and hash hold; else the old `previous` stays.
4. Write the new `slot.json` under a temporary name, `fsync` it, **`fsync` the folder**, rename it over `slot.json`, `fsync` the folder again.
5. Delete the `data-<n>`, `picture-<n>.png` and temporary files that nothing names. No other file is touched.

The rename is the only commit point: a crash or power cut at any step leaves the old or the new save, whole. **Read:** check `current`; when it fails, use `previous` and say so.

**Versioning.** A new optional key does not raise `format`; a changed meaning does. A reader ignores an unknown key and refuses an unknown `format`. A writer never replaces a slot whose `format` it does not know. The console never rewrites a `slot.json`.

**Every reader treats the folder as hostile:** no link is followed, only regular files, size and hash are checked, and file names are built from `n`, never read from the file. The same holds for whatever the console writes below `.ruya/`: each folder is opened without following a link.

A slot holds **one file**. A game whose save is many files packs them, or stays at level 0 or 1.

**A ROM is named by its SHA-1**, the record's `hashes.sha1` from `ListRoms`, never by its entry id (random: a ROM deleted and imported again would lose its saves) and **never by hashing the fd**. What that means:

| ROM | Its saves |
|---|---|
| A cartridge dump, with or without a copier header | One name: the record's hash leaves the header out |
| A multi-disc set (`m3u`) | One name: its first disc's hash. A `cue` or `gdi` disc is known by its largest data track |
| The same game as `chd` and as `cue`/`bin`; another region or revision | Different names: each starts its own saves |
| A patched ROM | A ROM of its own: its own saves |

### 2.3 The library (SV-1)

| Call | Does | Fails with (negative errno, as `ruya_rom_*`) |
|---|---|---|
| `ruya_saves_open(game, options, &s)` | Uses `$XDG_DATA_HOME`. `options` may be NULL; `.accepts` is the list of `compat` ids this build can load | `-EINVAL`, `-ENOENT` (no data directory) |
| `ruya_saves_open_rom(sha1, system, title, options, &s)` | The same for `rom-<sha1>` | the same |
| `ruya_saves_write(s, &info, data, len)` | §2.2's commit | `-EINVAL` (a state without `compat`, a refused text), `-EFBIG`, `-ENOSPC` (the old save is whole), `-EBUSY` (another writer), `-ENOTSUP` (a slot of a newer `format`), `-EIO` |
| `ruya_saves_read(s, kind, slot, &data, &len)` | `0`; `1` when `previous` was used | `-ENOENT`, `-EBADMSG` (nothing whole), `-ENOTSUP` (`compat` or `format` does not fit) |
| `ruya_saves_list(s, kind, &list, &count)`, `ruya_saves_list_free` | From the `slot.json` files, newest first: the info, `saved_at`, `size`, the picture's path and `fits`. Reads no data | `-EIO` |
| `ruya_saves_remove(s, kind, slot)` | The game's own delete; the console's older versions stay | `-ENOENT`, `-EBUSY` |
| `ruya_saves_close(s)` | | |

- **On any error `*data`, `*list` and `*s` are NULL.** `ruya_saves_open` sweeps leftovers of a cut write; it takes each slot's lock first and skips a slot that is being written.
- **Path-based, no fds** (ADR-066). It has no bus call and no dependency, and works the same off the console.
- **Delivery:** CC0 C files (`ruya-saves.c`, `.h`) that a game copies, as `ruya-rom-set.c` is today. The console's Rust reader is a second implementation, so both run the same case files, `api/saves/cases/` (whole, cut at every step, damaged, hostile).
- **Limits:** a save 256 MiB, a state 1 GiB; picture PNG, at most 1 MiB and 1280 x 720 (640 x 360 is enough; a bigger one is left out and the save is made); 100 slots per game and kind.
- **Never a quota:** the console never refuses a game its own save. Only the console's copies have a limit (§3.3).
- `fsync` can take tens of milliseconds: save from a worker thread. On `Stopping` or `SIGTERM` finish the write, then `SaveDone`. A game frozen in the middle of a write is safe: nothing is visible before the rename.

### 2.4 States

A state fits when its `compat` is one of the ids in `options.accepts`; without that list no state fits. An emulator uses `<core>-<version of its state format>` and raises it when the format changes. `read` refuses an unfit state with `-ENOTSUP` and `list` says `fits` false, so the game shows the slot dimmed with "Made by another version". A save that carries a `compat` follows the same rule; a save without one always fits. The console never converts a state and never offers one to another app.

### 2.5 In-game saves that can be exchanged

`format_id` names raw content with one meaning. Version 1 has one: **`sram`**, the cartridge's battery memory, raw bytes, nothing before or after. A save without a `format_id` is never offered to another app. More ids are a later line here.

### 2.6 `saves.json` (level 1, second round, SV-11)

At `/app/share/ruya/saves.json`, beside ADR-035's `settings.json`: `{ "version": 1, "saves": ["data:profile", "config:game.ini"], "states": ["data:snapshots"], "exclude": ["data:shadercache"] }`. Roots are `data:` and `config:`; at most 32 entries each, plain relative paths, no `..`, no wildcard. `states` go into a version by §3.2's size rule. A bad file counts as none (logged). It replaces the planned AppStream keys `x-ruya-save-paths` and `x-ruya-cache-paths`: what an app does is not catalogue text (ADR-046). A `.play` package needs no such file: the console reads `data.saves` and `data.cache` of its installed `play.json` (`05` §10), which answers RUY-858.

**Until SV-11** an emulator whose `data/` is above 1 GiB gets no older versions. The chapter says so, and that slots do not have this limit.

### 2.7 When the player changes something from outside

The console changes a game's saves only while the game is stopped (§4.3). So there is no signal, no race and nothing to call: the game reads its slots at its next start and finds them as they are, like after a reinstall.

### 2.8 How each kind of project reaches it

| Project | Way |
|---|---|
| C, C++ | The two CC0 files |
| Rust | The same C files through `cc`. The console's own format crate is internal |
| QML | The C files behind the app's own C++. A `Saves` type in RuyaPlatform is the second round (SV-9b); **apps cannot use the runtime extension yet** |
| Godot | `user://` is level 0 without work. Level 2: a GDExtension over the C files, later |
| An emulator with its own files, RetroArch-like | Level 0: point `savefile_directory` and `savestate_directory` at `saves/` and `states/`. Level 2 is a patch in the emulator; the OS has no adapters (ADR-028) |
| Windows game in a `.play` | Level 0 in the prefix; the package declares `data.saves` (§8) |

**Kit component (SV-9a):** `SlotPicker`, for the Saves app and later a game's own Save and Load screens: a `RowGrid` of `ArtCard`s (400 x 225, `headlineCaption`: title, then progress and date). It takes a model and an image source, `mode` `browse`, `save` or `load`, a "New save" first card in `save`, and dims an unfit state with its reason. It emits `chosen(slot)` and `removeRequested(slot)` and draws no page around itself.

### 2.9 `Platform1.Saves` (tier B, experimental, inside ADR-022's "Game data hub" line; not in the first round)

Only what a library cannot do. Statuses are Platform1's own.

| Member | Meaning | Ticket |
|---|---|---|
| `ShowSaves(game s) -> (status s)` | The shell opens the Saves app at this game, from the player's own press in the game's menu. Only the app in front | SV-8 |
| `RequestSharedSave(rom s, format s) -> (status s, request s)`, `CancelSharedSave(request s)`, signal `SharedSaveResponse(request s, status s)` | §5 | RUY-148 |

## 3. Older versions and undo

### 3.1 The unit

A **game** here is one app and one `<game>` folder (its saves and states), or one app's whole block. A block is `data/` and `config/` of the app (`03` §4.5a), later what `saves.json` or `play.json` names; never `cache/`. Until RUY-138, a Windows `.play` leaves out its prefix.

### 3.2 When a version is made (SV-3a, SV-4a)

| When | Reason stored |
|---|---|
| The last instance of the app in that profile ended and something changed | `played` (`crashed` when it did not end by itself or by Stop) |
| At sign-in, for a game that changed after its newest version (power cut, a switch during the run) | `played` |
| Before the console restores or starts fresh | `before-restore`, `before-fresh` |
| Before the console deletes: this version **is** the deleted save (§3.4) | `deleted`, with the slots |
| The player chooses "Keep a copy now" | `kept` |

A version is a **plain folder**: the files, copied by reflink where the disk can (XFS), and a `manifest.json` written last after size and SHA-256 were checked. Without a manifest there is no version; there is no second store and no shared object folder. It holds the saves, and the states too while the whole is at most 256 MiB; above that the saves only, and its row says so. From a slot only the committed generation is taken. A block's file that changed while it was read is read once more, then the version is dropped. When nothing differs from the newest version in size, mtime, ctime and inode, no version is made.

### 3.3 How many, how much (O4; the numbers are a default, §11)

| Rule | Value |
|---|---|
| Automatic versions per game | **5**: the three newest, and the newest of each of the two earlier days that have one. Five short sessions tonight do not push out yesterday |
| Kept by the player | at most 10 per game, never cleared by the console |
| Deleted saves | 30 days, outside the 5 |
| One version | at most 1 GiB; a bigger block gets none and says why |
| All versions of a profile, counted at their full size | at most **10 GiB or 5 % of the disk**, the smaller |
| Limit reached, or less than 2 GiB of disk free | no automatic version until there is room; clear first in **the app that uses most**: its deleted saves past 30 days, then its automatic versions, oldest first |
| Never cleared by the console | a kept version; a game's newest version from a normal end. These may pass the limit; the app then says how much they use |
| Exception | the player deleted all of a game: its automatic versions go together with the deleted one after 30 days |

**Limits per app, never shared between apps**, so one app cannot push another out of the list: 200 games, 1,000 slots, 20,000 files walked. What is left out is said.

### 3.4 Restore and delete (SV-3b)

**Restore(version, slots)** puts back the named slots, or all of the version when none is named; slots the version does not have stay. A block goes back whole.

1. A version of the present data is made and checked.
2. The files are staged in `~/.var/app/<id>/.ruya-staging/<run>/` and checked. Staging lies there because the exchange needs one mount and a writable parent folder.
3. A journal is written in the store: what will be exchanged with what.
4. Each folder is exchanged with `RENAME_EXCHANGE` (a plain rename when there is nothing to exchange with). A block that leaves something out is exchanged below that, folder by folder, so what is left out stays.
5. The journal goes, then the staging folder.

**Delete** makes a version with the reason `deleted` first: **copied**, checked, its manifest written; only then the slot is removed from the app. It is never a move: the store and the app's folder are two mounts for the agent (`EXDEV`). "Put back" is Restore of that version and its slots.

**Recovery.** Before the app starts, its unit runs `ruya-saves-agent recover <app>` (`ExecStartPre=`, **no `-`**). No journal: one `stat`, done. A journal is finished or undone. One that can be neither **fails the launch** with a new code in `Session1`'s closed `LaunchFailed` list, `launch.saves_damaged` (today only `.play` launchers send one), never a game on half its saves; the shell says "Lanternfall's saves need attention" and opens the Saves app, where restoring any version replaces the journal's folders and ends it. Every writing run starts with the same recovery.

### 3.5 Where

`/var/home/ruya-p<N>/.local/share/ruyaos/saves/<app-id>/` with `versions/<id>/` and `journal.json`: 0700, the profile's own, outside every sandbox (the sandbox floor withdraws home and `xdg-data`, `01` §3 item 15). One folder per app, so removing an app's data is one removal. Who makes that folder is the spike's to settle (`StateDirectory=` of the user manager is the candidate; it would move the path to `~/.local/state`). A manifest names format, app id, commit and maker (ADR-064), app version, reason, time, slots, and each file's root, path, size and SHA-256. The agent does not trust its own store either: code that runs unsandboxed as the profile can change it (the known limit of ADR-022).

## 4. The console's side

### 4.1 Who does what (ADR-067)

| Part | Runs as | Does |
|---|---|---|
| `ruya-saves` (`org.ruyaos.Saves1`, internal) | system user `ruya-saves`, no capability, no network, no home | Admits and queues: the signed-in profile's catalogue in memory, jobs (`ruya-jobs`), vetted pictures in `/run/ruya-saves`. Exits when the active profile changes and no job runs; the bus starts it again |
| `ruya-saves-agent` | the profile's user, short-lived, no bus, no network | All file work through `ruya-fs`, **one verb per run**: list, pictures, version (with the count of §3.3), trim, restore, delete, set-kept, delete-version, recover |
| `ruya-session` | root | Runs the agent in the profile's manager; keeps the app from starting while it writes. Parses nothing |
| `ruya-artvet` | its own user | Makes a small WebP of a slot's PNG (role `save-picture`, SV-18) |
| `ruya-platform` | its own user | `Platform1.SavesManage`, later `Platform1.Saves` |
| shell | `ruya-shell` | Cards, closing a game, the game page's row |

**What a run may touch.** A listing run is read-only. A writing run may write to **one app only**: `~/.var/app/<id>` and that app's store folder. The agent checks its request as untrusted: closed verbs, ids by their grammar, never a path.

**A run.** `ruya-saves` emits `RunWanted(run)` (a declared service signal to `Session1`, a hint). `ruya-session` calls the root-only `TakeRun(run) -> (status, profile, app, writes, request)`, checks that the profile is the signed-in one and, for `writes`, that no instance of the app exists, runs the agent with the request on its standard input and gives the bounded output to `PutResult(run, data)`. `ruya-saves` checks every byte again. `ruya-session` reports ends with `AppEnded(profile, app, clean)`.

**The launch hold (SV-4b).** While a writing run lasts, `Launch` of that app waits at most 10 s, then answers the new status `saves-busy`. It blocks no other call of `Session1`, not even another app's launch. A run that only reads the app's folder (list, an automatic version) gives way: the launch cancels it.

**Policy.** Shell and root call `Saves1`; `ruya-platform` through `method_callers`, only the members its door forwards. `TakeRun`, `PutResult`, `AppEnded` are root only. No reply carries a path.

**Cost at 40 games:** opening the Saves app is 1 call and 1 agent run at most (0 when nothing ended since the last one); a game page of the app 2 calls and one picture call per 32 slots, an agent run per 16 pictures not yet vetted; the shell's game page 1 call.

### 4.2 The manager door, `Platform1.SavesManage` (first-party only, experimental; SV-5, SV-4b)

The admission of `RomsManage` (ADR-048 A12.2, A15.5) with one change: `manager-apps` names the door beside the id (`org.ruyaos.Saves saves.manage`), so the ROM Manager cannot open this one. Permission `saves.manage`, allowed while unset. It serves the **caller's own profile only**, so no member needs an admin; a temporary guest is not admitted (its data ends with it), a kept guest-role profile is.

| Member | Does | Ticket |
|---|---|---|
| `ListGames(offset, limit)` | `id`, `app`, `app_name`, `title`, `block`, `saves`, `states`, `bytes`, `changed`, `versions`, `versions_bytes`, `deleted_until`, `running`, `installed`, `too_large`, `left_out` | SV-5 |
| `ListSlots(game, offset, limit)`, `ListVersions(game)` | Records from §2.2 and §3; a version names its reason, `kept`, its slots with title and progress; ids are opaque | SV-5 |
| `Keep(game)`, `SetKept(version, b)` | A job; undone by each other | SV-5 |
| `Restore(version, slots)`, `Delete(slots)` | A job; its record names the version made before, so both can be undone | SV-4b |
| `Request(action, args) -> (status, request)`, `ManageResponse(request, status)` | The shell shows its card and acts: `close-game`, `delete-version`; later the drive and other-profile copies | SV-4b |
| `OpenPictures(ids)` | As `OpenArt`: 1 to 32, `a(ssh)`, tokens | SV-18 |
| `GamesChanged(ids)`, `JobChanged(job)` | To registered, admitted instances | SV-5 |

**Rule for the split:** what can be undone and stays in the profile acts at once; what ends a game, cannot be undone, or leaves the profile goes through the shell's card. Statuses beside the common ones: `running`, `busy`, `not-found`, `no-space`, `too-large`, `damaged`, `other-maker`.

**Pictures and the fd rule (SV-18a, SV-18).** An fd of a profile's own file may never leave (`fdrule::may_leave`), so a slot's PNG is never handed out: `ruya-saves` hands out only its own vetted WebP, through the same rule, which moves with its opener from `ruya-gamedata` into a shared crate. `ruya-artvet` keeps one socket, 0660 with a group for its two clients; the helper maps the peer's uid to the roles it may ask for. The cache is in memory-backed `/run`, at most 64 MiB, and goes at a profile switch.

### 4.3 Situations

| Situation | What happens |
|---|---|
| The game runs or is paused | Everything can be seen; `Keep`, `Delete` and `Restore` answer `running`. The app offers **Close game**; the shell closes it as the Hub does (it may save), then the app reads the list again before the player confirms |
| Disk full | A game's write fails with the old save whole; a version, restore or copy stops before it changes anything (`no-space`) |
| Uninstall | Data and versions stay (today's default). With "Also delete saved data" both go, for every profile, as the switch says today (SV-4a) |
| An app of another maker takes the id | RUY-2142 decides who gets the data, before SV-3b. Restoring a version made under another maker answers `other-maker` and needs the shell's card |
| The app was removed, its data stays | Listed as "Not installed"; delete, keep and restore work |
| Profile deleted | Its home goes, versions included; `ruya-saves` holds nothing of it on disk |
| Factory reset | Everything on the console goes; drives keep their copies |
| Profile switch or lock during a run | A reading run ends; a writing one finishes (bounded), then the switch goes on as today |
| Console update or rollback | `/var` stays. A version of a newer manifest format is listed, not restored |
| Steam | Not listed. The app table (ADR-043) gets `saves = none` for it: its data is tens of gigabytes, Steam Cloud owns it, and a restore under it would make a conflict |

### 4.4 Settings and other shell surfaces

- **Game page (`02` §1.8, SV-8, second round):** the row **Saves** in Manage, value "3 saves · 21 Dec" or "Game data · 48 MB", absent when there is nothing; Accept opens the Saves app at the game. No second save UI in the shell.
- **Uninstall confirm:** unchanged words; the switch also removes the older versions (SV-4a).
- **Reset game data (RUY-1237, second round):** becomes "Start fresh" on this machinery: a kept version, then the data is removed. No second set-aside.
- **Settings > Privacy > App permissions (RUY-148):** for an app that asked for a shared save, one row per app it asked about, **Saves from Snes Player**: Always allowed / Ask each time / Not allowed.
- **The Saves app is not there:** it ships in the image's installation as the ROM Manager does and cannot be uninstalled. On an image without it the game page's row is absent and `ShowSaves` is `failed`; versions and the library do not need it.

## 5. One ROM, two emulators (ADR-068; RUY-148, later)

**Two apps never use one file.** The console gives the asking app a **copy** in its own inbox; it commits that to its own slot. Whatever an app then writes, the other app's save is untouched.

1. **Ask.** When the player opens a ROM, the emulator calls `RequestSharedSave(<entry id>, "sram")`. It must be in front and hold a grant for that ROM.
2. **Candidate.** `ruya-platform` turns the entry id into its SHA-1 (`GameData1.ListEntries`). A giver counts only when it holds a grant for that ROM itself; a grant that came with a launch counts for the save written in that run, and the version made after the run records it. So an app that invents a `rom-<sha1>` folder gives nothing. Of several givers the one whose change **the console saw last** is taken (the time of its version), never the highest `saved_at`, which the app writes.
3. **Card** (unset permission), over the app like the ROM card: "Use your Lanternfall save from Snes Player?" / "Saved 21 Dec, 20:14. Retro Box gets its own copy; the save in Snes Player stays as it is." Buttons **Always**, **Only this time**, **Don't allow**; focus on Only this time. Stored as `saves.shared` per profile, **receiving app and giving app** (ADR-064 applies to both); Always covers every ROM of that pair. A new giver always gets a card. A time in the future is shown as "unknown date".
4. **Deliver.** A version of the receiver's saves is made first; it runs, so only its committed slots are taken. Then the copy appears whole in `.ruya/inbox/<request>/`, opened without following a link. This is the one write into a running app's folder, a run kind of its own, and only a new folder there. After `ok` the app calls `ruya_saves_accept_shared(s, request, slot)` (specified before the door is built): it checks and commits the copy, then removes the folder.
5. **Next time.** The console remembers the SHA-256 both held at the last hand-over. Which side changed is decided by hashes alone:

| Receiver's save | Giver's save | With Always |
|---|---|---|
| unchanged | unchanged | nothing to do (`cancelled`) |
| unchanged | changed | copied without a card |
| changed | unchanged | nothing to do (`cancelled`) |
| changed | changed | **always a card**: "Two saves for Lanternfall", one row per app with its date. The receiver's own save is kept as an older version when the other is chosen; the giver's save never changes |
| exists, never exchanged | exists | the same card |

**What an app can learn.** `cancelled` is every no: nothing there, no grant on the other side, refused, timed out, the profile left. As with ROMs, one thing shows: a request that ends at once had no card, so either there was nothing to offer or a stored no; one that took time had a card, so another app has a save for this ROM. The answer never names an app. The limits are those of `Roms`: one request per instance, the shared call budget, three refusals end the asking until the instance ends, 600 s, and the end of the request at a profile switch or lock.

Not covered: states, memory cards, emulators at level 0, a port that got its ROM as `${rom}`.

## 6. The Saves app (SV-6 design, SV-7a and SV-7b build)

`apps/saves`, `org.ruyaos.Saves`, built as `apps/rom-manager` is: RuyaKit, `RuyaAppHost`, RuyaPlatform's `SavesManage` with a mock, `Lifecycle`. Existing components and tokens only, plus `SlotPicker`; **SV-6 draws every page before SV-7a** and owns the numbers. The rows below fix content and copy.

**Frame:** one page stack that starts at **Games**, no tab bar (a USB page would be the second tab); `PageTitle`, `HintBar`, the state panel of the ROM Manager (moved to the kit when this app needs it).

| Page | Rows and focus |
|---|---|
| **Games** | `WholeRowsList` of two-line `SettingRow`s, newest first. Label: the game. Detail, **the app's name first**: "Snes Player · 2 saves · 3 save states", or "Star Hopper · Game data · 48 MB". Value: "21 Dec"; "Running" while it runs; "Not installed". A game with nothing but versions stays: detail "Snes Player · Deleted, 29 days left", or "Only older versions" when the game removed them itself. Last line, not focusable: "Older versions use 1.2 GB." Focus on the first row |
| **A game with slots** | Under the title the app's name. `GlideColumn`: **Saves** (`SlotPicker`), **Save states** (the same), **Older versions** (rows), **Keep a copy now**. Accept on a slot opens a sheet: title, progress, play time, date, size; **Delete** |
| **A game as a block** | A row **Game data** (size, last change), **Keep a copy now**, then **Older versions**. Note: "This game does not tell Ruya about single saves." |
| **Older versions** | Row: "21 Dec, 21:40", detail "After playing · 2.1 MB" (or "Before going back", "After a crash"), value "Kept" when kept. **A deleted save is a row of its own**: its title and picture, detail "Deleted 20 Dec · 29 days left". Accept: a sheet with **Go back to this** (for a deleted save **Put back**; focused), **Keep** / **Don't keep**, **Delete…** (the shell's card: it cannot be undone) |
| **Restore confirm** | `DialogCard`: "Go back to 21 Dec, 21:40?" / "Your current saves are kept as an older version." A block adds "Its settings go back too."; a block of an emulator (an app that names systems in `x-ruya-systems`) adds "This goes back for every game in Snes Player." **Cancel** (focused), **Go back** |
| **Running** | Instead of a confirm: "Close Lanternfall first" / "It may save once more when it closes." **Close game**, **Cancel** |

Delete asks nothing, because it can be undone: it acts and the page shows "Deleted. Undo" for as long as it is open. Back leaves every sheet, then the page, then the app. Every string from a game is drawn as plain text on one line, and **wherever a title from a game stands, the app's name stands beside it**; that name comes from the console.

**States:** loading: title only. Empty: "No saves yet. They appear here when you play." Failed: "Saves can't be read right now." with **Try again** and the details line. Damaged slot: the card says "Damaged", Accept offers the older versions. Left out: "Some saves are not listed." Too large: "Too large to keep older versions."

| English | Turkish |
|---|---|
| Saves (the app) / Games | Kayıtlar / Oyunlar |
| Save states / Older versions / Game data | Anlık kayıtlar / Eski sürümler / Oyun verileri |
| Keep a copy now / Kept / Don't keep | Şimdi bir kopya sakla / Saklandı / Saklama |
| Go back to 21 Dec, 21:40? / Go back | 21 Ara 21:40 kaydına dönülsün mü? / Geri dön |
| Your current saves are kept as an older version. | Mevcut kayıtlarınız eski sürüm olarak saklanır. |
| Its settings go back too. / This goes back for every game in Snes Player. | Ayarları da geri döner. / Bu, Snes Player içindeki tüm oyunları geri döndürür. |
| Deleted. Undo / Put back / Deleted, 29 days left | Silindi. Geri al / Geri koy / Silindi, 29 gün kaldı |
| Close Lanternfall first / It may save once more when it closes. | Önce Lanternfall'ı kapatın / Kapanırken bir kez daha kaydedebilir. |
| No saves yet. They appear here when you play. | Henüz kayıt yok. Oynadıkça burada görünür. |

The Turkish is a draft for the owner's glance.

## 7. Copies that leave the profile (later)

### 7.1 USB drive (RUY-75)

`RuyaOS/Saves/<profile name>/<game>/<UTC time>.tar.zst`, one plain archive per game, `manifest.json` first in it (the version's manifest plus profile name). ADR-020 (4) holds: a **copy**, never a move.

**Route**, because only `ruya-shell` may write to a mounted drive and no root service handles the bytes: the agent streams the archive to `ruya-saves` over a unix socket (peer uid checked, a one-time run token) into the spool `/var/lib/ruyaos/savespool` (`ruya-saves`, group `ruya-shell` reads); `ruya-devices` copies it to the drive, `fsync`s, reads it back and compares the SHA-256; the spool file goes. Bringing back is the reverse: the archive is copied whole into the spool, checked, and becomes a **version** of the game, which the player then restores (§3.4).

Reading a drive starts only from the player's act. The archive is hostile input: at most 20,000 files and the sizes of §2.3 and §3.3, only regular files and folders, no absolute path, no `..`, no link, unpacked by the agent alone. An unplugged drive ends the job; an archive without its final name does not count.

### 7.2 Another profile

A copy through the same spool that becomes a version in the receiver's store. The shell's card asks for the receiver's PIN (§11, O-2). "Move" is this copy and then the player's own Delete.

## 8. Windows games, Steam and other launchers

- **`.play` with Wine or Proton (RUY-138, later):** the block is `data.saves`; when the package declares none, `drive_c/users/<user>` of its prefix minus `Temp`, caches and shader folders. A link is never followed; one that stays inside the block is stored as a link, any other (`dosdevices`, folders pointing out) is left out. A rebuilt prefix (`05` §6.3 step 5) gets the last version back.
- **Registry-only saves:** not covered; the block misses them, and the chapter says so.
- **Steam:** after the goal RUY-956; read-only copies out of `compatdata` for games without Steam Cloud, never a write into Steam's folders.
- **Heroic, Lutris:** one block each, usually too large for versions; the app says so.
- **Not built, though ADR-028 names them:** a list of known save places (O-6) and the player's own choice of a folder. Only what an app wrote in its own `data/` and `config/` is covered.

## 9. Ticket plan

The **first round** is the 13 tickets below, in this order (the lead creates them). The Saves app joins the image, and the owner sees it, with the last. All `phase:5`; every ticket ends with `dev.ps1 test` ALL GREEN and the spec sections it changes; a public part has the Definition of done of [api-surface](../developers/api-surface.md).

| # | Plan | Ticket | Size | After |
|---|---|---|---|---|
| 1 | SV-1 | The slot format, `ruya-saves.c`, the case files, both samples | M | none |
| 2 | SV-2 | Spike: the agent's sandbox (RUY-136 rewritten) | S | none |
| 3 | SV-6 | Design: the Saves app and `SlotPicker` | S | none |
| 4 | SV-3a | Format crate and agent: list, versions, retention | M | SV-1, SV-2 |
| 5 | SV-4a | `ruya-saves`, `Saves1`, versions after a game (RUY-146 rewritten) | M | SV-3a |
| 6 | SV-5 | `Platform1.SavesManage`: a door per id, reading and Keep | M | SV-4a |
| 7 | SV-9a | `SlotPicker` in RuyaKit | S | SV-6 |
| 8 | SV-7a | The Saves app: Games, a game, older versions (RUY-147 rewritten) | M | SV-5, SV-9a |
| 9 | SV-3b | Agent: restore, delete, journal, recovery | M | SV-3a, RUY-2142 |
| 10 | SV-4b | Writing runs, the launch hold, the door's writing members | M | SV-3b, SV-5 |
| 11 | SV-7b | Restore, delete and Close game in the app | S | SV-7a, SV-4b |
| 12 | SV-18a | The fd rule and its opener in a shared crate | S | none |
| 13 | SV-18 | Slot pictures; the app joins the image | M | SV-18a, SV-4a, SV-7b |

### 9.1 The 13 tickets, ready to file

#### SV-1 · Saves SDK: the slot format, `ruya-saves.c` and both samples
- **Goal:** a developer saves in ten lines and a power cut cannot break the save.
- **Scope:** §2.2 to §2.5 and §2.1's ten lines; the JSON schema; the case files; `hello-game` and `chip8` move to the library (`chip8` names by the record's SHA-1 and stores a state with a `compat`; with `--rom`, which has no record, by its own id). No bus call, no `saves.json`, no shared saves.
- **Criteria:** every case file passes (whole, cut, damaged, hostile: links, 64 KiB, a key twice, 2^53, unknown `format`); a kill after each system call of a write leaves the old or the new save; the folder is `fsync`ed before the rename (seen in the call log); `n` is above every `data-<n>` present; `-ENOSPC` keeps the old save; a damaged `current` reads `previous` and is never made `previous`; a state without `compat` is `-EINVAL`, an unfit one `-ENOTSUP`; on error `*data` is NULL; the sweep skips a locked slot; the chapter opens with the ten lines, and a test compiles them.
- **Files:** `samples/ruya-saves/` (the one copy of `ruya-saves.c` and `.h`, which both samples build), `samples/hello-game`, `samples/chip8`, `api/saves/`, `docs/developers/saves-and-data.md`, `api-surface.md`.
- **Size:** M · **After:** none · **Labels:** `area:docs area:services complexity:complex owner:builder surface:public-format`

#### SV-2 · Spike: the saves agent's sandbox, reflink and exchange on the Dell (rewrites RUY-136)
- **Goal:** the facts ADR-067 rests on, measured.
- **Scope:** a transient unit in a profile's manager that writes to one app's folder and one store folder only: `ProtectHome=read-only` with `ReadWritePaths` against `ProtectHome=tmpfs` with `BindPaths` (home properties of a user manager can do nothing without a word, RUY-1102); who makes the store folder; reflink between the two mounts; `RENAME_EXCHANGE` inside one mount; time and size of a version for a small game, SuperTuxKart and a block near 1 GiB; what a launch hold costs `Session1`. The drive route waits for RUY-75.
- **Criteria:** for each property set, what the unit could and could not write, shown by trying; commands and numbers in the Outcome; ADR-067 confirmed or changed; §3.5, SV-3a and SV-4a corrected.
- **Files:** `scripts/spikes/saves-agent/`, `docs/specs/00-overview.md`, `08-saves.md`.
- **Size:** S · **After:** none · **Labels:** `area:services dell owner:lead spike surface:internal`

#### SV-6 · Design: the Saves app and the slot picker
- **Goal:** every page, sheet and state of §6 drawn before it is built.
- **Scope:** Games, a game with slots, a block, older versions with a deleted save, the sheets, the confirms, the shell's two cards (`close-game`, `delete-version`), all states; `SlotPicker` in its three modes, with no picture, damaged and dimmed; EN and TR, 1080p and 720p, 100 to 200 %. Not the shared-save and drive cards.
- **Criteria:** exported to `docs/design/saves/` with a README row; numbers and component rows in `04` §5; no new token without its own line; focus order on every board; the owner has seen it.
- **Files:** `docs/design/saves/`, `docs/specs/04-design-system.md`, `08-saves.md` §6.
- **Size:** S · **After:** none · **Labels:** `area:docs owner:lead surface:none`

#### SV-3a · Saves agent, reading half: list, versions, retention
- **Goal:** a profile's saves can be listed and copied into versions, safely.
- **Scope:** an internal format crate; `ruya-saves-agent` with the verbs list, version, set-kept, delete-version and trim (§3.1 to §3.3, §3.5); the pure core with a fake file system and a Linux half. No service, no restore.
- **Criteria:** SV-1's case files pass in Rust; property tests of the retention table (5 by days, kept, deleted 30 days, the newest good one stays, the exception when all is deleted); a cut at every step leaves no version without a manifest; a file that changes twice gives no version; no link followed in the app's folder or the store; a hostile request (path, unknown verb, long id) refused; limits per app, and one app at its limit leaves the others listed.
- **Files:** `services/ruya-saves-format`, `services/ruya-saves-agent`, `services/PATTERNS.md`.
- **Size:** M · **After:** SV-1, SV-2 · **Labels:** `area:services complexity:complex owner:builder surface:internal`

#### SV-4a · `ruya-saves` and `Saves1`: the catalogue, and versions after a game (rewrites RUY-146)
- **Goal:** each game has older versions without anyone doing anything.
- **Scope:** §4.1 without the launch hold: contract first (`Saves1`; `RunWanted` in `service_signals`), service, unit, sysuser, policy, mock; `ruya-session` runs the agent and calls `AppEnded`; versions after a game and at sign-in; `saves = none` for Steam in the app table; "Also delete saved data" removes the app's store folder too (`ruya-store`, `ruya-play`).
- **Criteria:** contract, policy and record lints; profile A never gets B's saves; a hostile or oversized agent answer is dropped whole; a launch cancels a reading run at once; the service exits after a profile switch with no job and starts again on a call; uninstall with the switch leaves no version, without it leaves all; `systemd-analyze security` at most 1.6; VM: `vm-saves-check.sh versions uninstall`, with fixtures.
- **Files:** `api/dbus/org.ruyaos.Saves1.xml`, `services/ruya-saves`, `ruya-session`, `ruya-store`, `ruya-play`, `image/rootfs`, `image/security-baseline.json`, `scripts/vm-saves-check.sh`, `docs/specs/03-services-and-apps.md`.
- **Size:** M · **After:** SV-3a · **Labels:** `area:api area:image area:services complexity:complex owner:builder surface:internal`

#### SV-5 · `Platform1.SavesManage`: a door per manager app, reading and Keep
- **Goal:** the Saves app, and no other, can read the player's saves.
- **Scope:** `manager-apps` with a door per id; `ListGames`, `ListSlots`, `ListVersions`, `Keep`, `SetKept`, `GamesChanged`, `JobChanged` (§4.2); `saves.manage`; the kit binding and its mock; the chapter. The other members are declared and not built.
- **Criteria:** the ROM Manager is `not-allowed` here and the Saves app there; a third-party app gets the same answer whatever it sends and hears no signal; a temporary guest is refused; a conformance case per member; the binding equals the XML (`tst_platform_contract`); no reply carries a path; 40 games are one call.
- **Files:** `api/dbus/org.ruyaos.Platform1.xml`, `services/ruya-platform`, `image/rootfs/usr/share/ruyaos/platform/manager-apps`, `shell/kit/platform`, `docs/developers/saves-manager-door.md`, `api-surface.md`.
- **Size:** M · **After:** SV-4a · **Labels:** `area:api area:services area:shell complexity:complex owner:builder surface:public-API`

#### SV-9a · RuyaKit: `SlotPicker`
- **Goal:** one component shows save slots, in the Saves app now and in games later.
- **Scope:** §2.8's component on `RowGrid` and `ArtCard`, fed by a model; no file or bus access.
- **Criteria:** kit tests with a controller alone: focus on open, after a removal and at the ends; the three modes; an unfit state dimmed with its reason; a damaged slot; no picture; a hostile title stays one plain line; 100 slots scroll by whole rows; shots in two themes; its row in `04` §5 is "built".
- **Files:** `shell/kit/qml/SlotPicker.qml`, `shell/kit/tests`, `shell/kit/i18n`, `docs/specs/04-design-system.md`.
- **Size:** S · **After:** SV-6 · **Labels:** `area:shell owner:builder surface:public-API`

#### SV-7a · The Saves app: games, a game, older versions (rewrites RUY-147)
- **Goal:** the player sees every save and keeps a copy.
- **Scope:** `apps/saves` with the frame and all pages of §6 for reading, Keep and Don't keep; mock and door. Cards without pictures. No restore, no delete. **Not in the image yet.**
- **Criteria:** `tst_saves*` for every page and state, focus after each step, Back from everywhere; the app's name beside every title from a game; a deleted save is a row of its own, and a game with nothing but versions stays listed; opens with 1 call at 40 games and never reads twice; shots in two themes, EN and TR, read against `04` §8.
- **Files:** `apps/saves/`, the app build in `scripts/`, `docs/specs/08-saves.md` §6.
- **Size:** M · **After:** SV-5, SV-9a · **Labels:** `area:shell owner:builder surface:none`

#### SV-3b · Saves agent, writing half: restore, delete, journal, recovery
- **Goal:** going back and deleting never lose a save, whatever is interrupted.
- **Scope:** §3.4: restore, delete, recover. `other-maker` as RUY-2142 decided.
- **Criteria:** a cut at every step of restore and delete, then recover: all old or all new, with one and with several folders; delete copies and checks before it removes, and works across two mounts; a restore of some slots leaves the others; a block with something left out keeps that; a journal that can be neither finished nor undone gives its own exit code, and a restore of any version ends it; a link planted in the app's folder, the staging folder or the store is not followed; no space: nothing changed.
- **Files:** `services/ruya-saves-agent`, `services/ruya-fs`.
- **Size:** M · **After:** SV-3a, RUY-2142 · **Labels:** `area:services complexity:complex owner:builder surface:internal`

#### SV-4b · Saves: writing runs, the launch hold, the door's writing members
- **Goal:** the console changes saves only while the game is stopped.
- **Scope:** `writes` in `TakeRun`, the launch hold and `saves-busy`, `ExecStartPre=` recover and `launch.saves_damaged` in `ruya-session`; `Restore`, `Delete`, `Request` and `ManageResponse` in `Saves1` and `SavesManage`; the shell's two cards and the two launch messages.
- **Criteria:** a write is refused for a running and for a frozen app; a launch waits, then `saves-busy`, and meanwhile every other `Session1` call and another app's launch answer at once (a test); an unrecoverable journal fails the launch and the shell opens the Saves app; without a journal a launch costs one `stat`; Close game goes through the Hub's own close; conformance cases; VM: `vm-saves-check.sh restore delete recover`.
- **Files:** `api/dbus/org.ruyaos.Saves1.xml`, `Session1.xml`, `Platform1.xml`, `services/ruya-saves`, `ruya-session`, `ruya-platform`, `shell/kit/platform`, `shell/qml`, `scripts/vm-saves-check.sh`.
- **Size:** M · **After:** SV-3b, SV-5 · **Labels:** `area:api area:services area:shell complexity:complex owner:builder surface:public-API`

#### SV-7b · The Saves app: go back, delete, Close game
- **Goal:** the player undoes a bad evening.
- **Scope:** §6's restore confirm, delete with "Deleted. Undo", Put back, Delete… of a version, the Running dialog.
- **Criteria:** each flow and each refusal (`running`, `busy`, `no-space`, `damaged`, `other-maker`) on the mock; after Close game the list is read again before a confirm; Cancel focused in every confirm; the block and emulator sentences; late answers dropped; shots.
- **Files:** `apps/saves/`.
- **Size:** S · **After:** SV-7a, SV-4b · **Labels:** `area:shell owner:builder surface:none`

#### SV-18a · The fd rule and its opener move into a shared crate
- **Goal:** a second service may hand out fds under the same one rule.
- **Scope:** `fdrule`, the confined walk and `ViewFd` out of `ruya-gamedata`, unchanged; the lint and `services/PATTERNS.md` follow.
- **Criteria:** no behaviour change: `ruya-gamedata`'s tests pass as they are, moved ones included (`lost-tests: none`); only the crate can make a `ViewFd`; the `fd-maker` lint covers both services.
- **Files:** `services/ruya-gamedata`, the shared crate, `services/CLAUDE.md`, `PATTERNS.md`, `scripts/lint-shared-homes.ps1`.
- **Size:** S · **After:** none · **Labels:** `area:services owner:builder surface:internal`

#### SV-18 · Slot pictures, and the Saves app joins the image
- **Goal:** each save shows its picture, and the player has the app.
- **Scope:** role `save-picture` and the second peer of `ruya-artvet`; the agent's pictures verb; the cache; `OpenPictures`; the kit's image source for it (as `RomsManage.artUrl`); pictures in the app; `org.ruyaos.Saves` in the image's installation and in `manager-apps`.
- **Criteria:** only the service's own WebP leaves; each peer of the helper gets its own roles only; a hostile PNG shows the placeholder; 40 slots cost 2 calls; the cache is empty after a profile switch; pictures of deleted saves show; the app is in Apps on a booted image; VM: `vm-saves-check.sh pictures app`.
- **Files:** `services/ruya-artvet*`, `ruya-play-art`, `ruya-saves*`, `ruya-platform`, `shell/kit/platform`, `apps/saves`, `image/`.
- **Size:** M · **After:** SV-18a, SV-4a, SV-7b · **Labels:** `area:image area:services area:shell complexity:complex owner:builder surface:public-API`

### 9.2 Second round and later

| Round | Line | Note |
|---|---|---|
| 2 | SV-8: the game page's Saves row and `ShowSaves` | One ticket |
| 2 | SV-9b: `Saves` for games in RuyaPlatform | Its members are written out here first; useful only once apps can use the runtime extension |
| 2 | SV-11: `saves.json` and `play.json` paths | §2.6; closes RUY-858 |
| 2 | RUY-1237: Start fresh | Rewritten on this machinery |
| later | RUY-75: USB drive | §7.1; starts with measuring the drive route |
| later | RUY-148: one ROM, two emulators | §5; `ruya_saves_accept_shared` is specified first |
| later | RUY-138: Windows `.play` | §8 |
| later | Copy to another profile; a GDExtension; Steam copies | §7.2, §2.8, §8 |

### 9.3 The old tickets

| Ticket | What happens |
|---|---|
| RUY-136 (T-400) | Rewritten as SV-2; the Ludusavi part goes (O-6) |
| RUY-146 (T-309) | Rewritten as SV-4a. "Move to a drive" goes |
| RUY-147 (T-310) | Rewritten as SV-7a: an app, not a Settings page |
| RUY-75 (T-215), RUY-138 (T-402), RUY-148 (T-311) | Stay in the backlog and point to §7.1, §8 and §5. `RegisterSaves` goes (the slot says it) |
| RUY-858 | Closed by SV-11: `play.json` is the carrier |
| RUY-1237 | Second round |
| RUY-2142 | Answered before SV-3b |
| RUY-171 | Its saves page depends on SV-4b, not on a screen |

## 10. Acceptance matrix

ADR-028's rules and the proposal's edge cases (its §26) that apply. "Test" is where it is proved.

| Case | Behaviour | Test |
|---|---|---|
| Power cut while a game saves | Old or new save, whole | SV-1 |
| Power cut during a restore, delete or version | Finished or undone before the next start of the game, or the game does not start and says why; a version without a manifest does not exist | SV-3a, SV-3b, SV-4b |
| Crash of the game during a save | Slot: old save. Block: version marked "After a crash"; the last good one stays | SV-3a, SV-4a |
| A save changes while it is copied | Read again once, else no version | SV-3a |
| Restore | Safety version, staging, check, exchange; never while the game runs or is paused | SV-3b, SV-4b |
| Disk fills | The game's save, and versions already there, are untouched | SV-1, SV-3a |
| The only good copy | Never cleared by the console, unless the player deleted the game's saves 30 days ago | SV-3a |
| A game writes a newer save format | Older versions stay; after an app rollback the player goes back to one | SV-3b |
| Damaged or encrypted save | Never opened or repaired; shown as damaged only by its checksum | SV-1, SV-7a |
| State of another core or version | Refused, never converted | SV-1 |
| One app with thousands of slots | Its own list is cut and says so; the others are whole | SV-3a |
| A slot that lies (time, title, hash, links) | Harms its own app only; never gives another app a save | SV-3a, RUY-148 |
| Two apps want one ROM's save | Copies, §5's table | RUY-148 |
| Several save folders | One block, several folders, one journal | SV-3b |
| App removed | Data and versions stay unless the player says otherwise | SV-4a |
| Several players | Own home, own store; the door serves the caller's profile only | SV-4a, SV-5 |
| Read-only, full or pulled drive; names a drive cannot hold | Said clearly; no half archive counts; names live inside the archive | RUY-75 |
| `ruya-saves` restarts | Memory only: a new run lists again; a journal is found by the agent | SV-4a, SV-4b |
| Prefix rebuilt | The last version is put back | RUY-138 |
| Steam Cloud | Never touched; Steam is not listed | SV-4a |
| Progress on a server | Nothing to list; the block says nothing false | SV-7a |

Rejected from the proposal: per-game "save profiles", access leases, save conversion, cloud conflicts, file watching (a run at the end of a game and at sign-in finds every change), registry backup.

## 11. Defaults the owner may change

Set by the lead and told to the owner on 2026-12-23. No ticket waits for them.

| # | Question | Default |
|---|---|---|
| O-1 | May any app but Ruya's own Saves app see all games' saves? | **No.** Only the app in the image, like the ROM Manager |
| O-2 | Copy a save to another profile: who agrees? | **The receiving person, with their PIN** (without one, a confirm). A copy, no admin shortcut |
| O-3 | Backups on a USB drive are plain files anyone with the drive can open; a "Game data" block can hold a game's sign-in | **Allowed, with one sentence of warning for blocks.** Encryption means a password to lose |
| O-4 | How many older versions | **5 per game, at most 10 GiB or 5 % of the disk per profile** |
| O-5 | "Also delete saved data" at uninstall | **Removes the older versions too, for every profile.** The switch must do what it says |
| O-6 | Ludusavi's list of save places | **Not used.** Only Heroic and Lutris games would need it; its licence and data origin are unchecked |
