# RuyaOS — Saves: save games, save states and the Saves app

Status: **Draft v2 (RUY-135, 2026-12-23); built: SV-1, the slot format and the C library (§2.2 to §2.5, RUY-2205); SV-3a, the agent's list, versions and count (§3.1 to §3.3, §3.5, §4.1 "The agent's request and answer", RUY-2207); the service `ruya-saves` with `Saves1` (§4.1, RUY-2243) and the runs of the agent by `ruya-session` (§3.2's `played`, `crashed` and `found`, §4.1, RUY-146); the uninstall that deletes the versions too (§4.1 "Removing data", RUY-2244; all three host-tested, VM checks pending: `vm-saves-check.sh check`, `versions`, `uninstall`, `cut` and `after`); the saves door `Platform1.SavesManage`, reading and Keep (§4.2, RUY-2208; host-tested, VM check pending: `vm-saves-check.sh door`; the app it admits is not built). Nothing else is** · Parent: [00-overview](00-overview.md) · Decisions: ADR-066, ADR-067, ADR-068 (*Accepted*), on top of ADR-020 (4), ADR-022, ADR-023, ADR-028, ADR-045, ADR-048 · Developer rules as built today: [saves-and-data](../developers/saves-and-data.md)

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

The smallest level 2 game (C; `sdk/examples/saves.c`, which the chapter opens with):

```c
#include "ruya-saves.h"

ruya_saves *s = NULL;
void *data = NULL;
size_t len = 0;

int err = ruya_saves_open(NULL, NULL, &s);       /* one game, no options */
if (err < 0)
    return err;
int loaded = ruya_saves_read(s, RUYA_SAVE, "slot1", &data, &len); /* read before you write */
if (loaded >= 0)
    free(data);                                  /* after loading it */

/* later, when the player saves; after another error, ask the player before writing */
if (loaded >= 0 || loaded == -ENOENT) {
    ruya_save_info i = { .kind = RUYA_SAVE, .slot = "slot1", .title = "Harbour gate",
                         .progress = "Chapter 3", .play_seconds = 4210 };
    /* a state: .kind = RUYA_STATE, .compat = "examplecore-4.1", and open with that id in .accepts */
    err = ruya_saves_write(s, &i, bytes, size);  /* whole or not at all; < 0: tell the player */
} else {
    err = loaded;                                /* the save is there but could not be read */
}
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
| `title`, `progress` | optional; at most 80 and 120 Unicode characters (320 and 480 bytes). What `play.json`'s texts refuse (`05` §4, `text::check_plain`) is not allowed, line breaks included. **A writer refuses such a text; a reader takes it as absent**: a bad title never costs a save |
| `play_seconds`, `auto`, `picture` | optional; 0 and `false` when absent |
| `compat`, `format_id` | `[A-Za-z0-9._+-]{1,64}`; `compat` is required in a state and allowed in a save, `format_id` (§2.5) only in a save |
| `previous` | **optional**: the last generation that passed its check. The library keeps it for a save, and for a state of at most 16 MiB; a bigger state that has no `previous` is not read before it is replaced |
| the file | UTF-8 without BOM, at most **64 KiB**, objects and arrays at most one level below the outer object (as in the example), at most 64 keys in an object, each at most 64 bytes, numbers written in digits only, from 0 to 2^53, **no key twice** (compared after escapes are decoded); a known key has its type. Anything else is a damaged slot. These rules hold for every `format`, so that a reader can tell a newer one |

**Commit**, under an `flock` on the slot's folder:

1. A new folder is made and its parents are `fsync`ed, up to `$XDG_DATA_HOME`; so are the parents of a folder that has no `slot.json` yet, which a cut write may have left.
2. `n` is one above the highest `data-<n>` or `picture-<n>.png` **present**, whatever `slot.json` says. Write `data-<n>` and the picture, `fsync` each.
3. The old `current` becomes `previous` only when its size and hash hold; else the old `previous` stays, when its number is below the new `n`.
4. Write the new `slot.json` as `slot.json.tmp`, `fsync` it, **`fsync` the folder**, rename it over `slot.json`, `fsync` the folder again.
5. Delete the `data-<n>`, `picture-<n>.png` and temporary files that nothing names. No other file is touched.

The rename is the only commit point: a crash or power cut at any step leaves the old or the new save, whole. When the last `fsync` of step 4 fails, the write fails with `-EIO` and step 5 is left out: either save may be the one that is there, and both have their files. **Read:** check `current`; when it fails, use `previous` and say so. Whether `current` fits (§2.4) is looked at first, from `slot.json` alone: when it does not, the answer is `-ENOTSUP`, damaged bytes or not, and `previous` is not given in its place.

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

| Call | Does | Fails with (negative errno, as `ruya_roms_*`) |
|---|---|---|
| `ruya_saves_open(game, options, &s)` | Uses `$XDG_DATA_HOME`. `options` may be NULL; `.accepts` is the list of `compat` ids this build can load, `.game_title` the name of a game in an app that holds several | `-EINVAL`, `-ENOENT` (there is no data directory, and only then), `-EIO` (it cannot be opened: the saves may be there) |
| `ruya_saves_open_rom(sha1, system, title, options, &s)` | The same for `rom-<sha1>`. A title the rules refuse is left out, not an error: the player named the file | the same |
| `ruya_saves_write(s, &info, data, len)` | §2.2's commit. `0`; `1` when it was saved without its picture (no PNG, or too big) | `-EINVAL` (a state without `compat`, a refused text), `-EFBIG` (over a limit below), `-ENOSPC` (the old save is whole), `-EBUSY` (another writer), `-ENOTSUP` (a slot of a newer `format`), `-EIO` |
| `ruya_saves_read(s, kind, slot, &data, &len)` | `0`; `1` when `previous` was used | `-ENOENT`, `-EBADMSG` (nothing whole), `-ENOTSUP` (`compat` or `format` does not fit) |
| `ruya_saves_list(s, kind, &list, &count)`, `ruya_saves_list_free` | From the `slot.json` files, newest first: the info, `saved_at`, `size`, the picture's path, `fits` and `damaged` (its `slot.json` cannot be read). A slot of a newer `format` has both false and no `compat`. Reads no data | `-EIO`, also when one slot's folder cannot be opened: a list never just lacks a slot |
| `ruya_saves_remove(s, kind, slot)` | The game's own delete; the console's older versions stay | `-ENOENT`, `-EBUSY` |
| `ruya_saves_close(s)` | | |

- **On any error `*data`, `*list` and `*s` are NULL.** `ruya_saves_open` sweeps leftovers of a cut write; it takes each slot's lock first and skips a slot that is being written.
- **Any thread may use one `ruya_saves`.** Any call may say `-ENOMEM`: no memory or no file handle is left. That passes, and says nothing about the save. `ruya_saves_close` comes after the last call has returned. A read takes no lock: when a writer replaced the files under it, it starts again.
- **Texts.** The library checks the characters of a title or progress text (controls, direction marks, invisible and private ones, markup, `://`, nothing visible). The placement rules of `text::check_plain` for combining marks, joiners and selectors need Unicode tables that a small file does not carry. So a text that only they refuse is written and given back by the library, and is absent for the console's reader; the case files name such a title `console_title`.
- **A game does not save over what it could not load.** It starts a new game by itself only after `-ENOENT`. After any other error of an open or a read, or when it cannot parse the bytes, it tells the player and writes that slot only when they choose to: a write does replace a slot whose `compat` does not fit or that is damaged, and two writes replace `previous` as well. The question has its focus on keeping the save, and does not offer to replace a slot of a newer `format`, which a write refuses. Both samples do this.
- **Path-based, no fds** (ADR-066). It has no bus call and no dependency, and works the same off the console.
- **Delivery:** CC0 C files (`sdk/ruya-saves.c`, `.h`) that a game copies, or links as `libruya` (ADR-072); the schema is `api/saves/slot.schema.json`. The console's Rust reader is a second implementation, so both run the same case files, `api/saves/cases/` (whole, cut at every step, damaged, hostile).
- **Limits:** a save 256 MiB, a state 1 GiB; picture PNG, at most 1 MiB and 1280 x 720 (640 x 360 is enough; a bigger one is left out and the save is made); 100 slots per game and kind.
- **Never a quota:** the console never refuses a game its own save. Only the console's copies have a limit (§3.3).
- `fsync` can take tens of milliseconds: save from a worker thread. On `Stopping` or `SIGTERM` finish the write, then `SaveDone`. A game frozen in the middle of a write is safe: nothing is visible before the rename.

### 2.4 States

A state fits when its `compat` is one of the ids in `options.accepts`; without that list no state fits. An emulator uses `<core>-<version of its state format>` and raises it when the format changes. `read` refuses an unfit state with `-ENOTSUP` and `list` says `fits` false, so the game shows the slot dimmed with "Made by another version". A save that carries a `compat` follows the same rule; a save without one always fits. The console never converts a state and never offers one to another app.

### 2.5 In-game saves that can be exchanged

`format_id` names raw content with one meaning. Version 1 has one: **`sram`**, the cartridge's battery memory, raw bytes, nothing before or after. A save without a `format_id` is never offered to another app. More ids are a later line here.

### 2.6 `saves.json` (level 1, second round, SV-11)

At `/app/share/ruya/saves.json`, beside ADR-035's `settings.json`: `{ "version": 1, "saves": ["data:profile", "config:game.ini"], "states": ["data:snapshots"], "exclude": ["data:shadercache"] }`. Roots are `data:` and `config:`; at most 32 entries each, plain relative paths, no `..`, no wildcard. `states` go into a version by §3.2's size rule. A bad file counts as none (logged). It replaces the planned AppStream keys `x-ruya-save-paths` and `x-ruya-cache-paths`: what an app does is not catalogue text (ADR-046). A `.play` package needs no such file: the console reads `data.saves` and `data.cache` of its installed `play.json` (`05` §10), which answers RUY-858.

**Until SV-11** an emulator whose `data/` is above 1 GiB gets no older versions. The chapter says so, and how slots are counted: each game by itself, its states left out first.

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

**Kit component (SV-9a):** `SlotPicker`, for the Saves app and later a game's own Save and Load screens: a `RowGrid` of `ArtCard`s (400 x 225, `headlineCaption`: title, then date and progress; the date first, RUY-2206). It takes a model and an image source, `mode` `browse`, `save` or `load`, a "New save" first card in `save`, and in `load` dims an unfit state with its reason. Whether a slot is `damaged` is a role its owner sets after a failed read, since `ruya_saves_list` reads no data. Numbers: `04` §5.17. It emits `chosen(slot)` and `removeRequested(slot)`, in `save` and `load` only after its own "Delete …?" question (in a game nothing brings a save back), and draws no page around itself.

### 2.9 `Platform1.Saves` (tier B, experimental, inside ADR-022's "Game data hub" line; not in the first round)

Only what a library cannot do. Statuses are Platform1's own.

| Member | Meaning | Ticket |
|---|---|---|
| `ShowSaves(game s) -> (status s)` | The shell opens the Saves app at this game, from the player's own press in the game's menu. Only the app in front | SV-8 |
| `RequestSharedSave(rom s, format s) -> (status s, request s)`, `CancelSharedSave(request s)`, signal `SharedSaveResponse(request s, status s)` | §5 | RUY-148 |

## 3. Older versions and undo

### 3.1 The unit

A **game** here is one app and one `<game>` folder (its saves and states), or one app's whole block. A block is `data/` and `config/` of the app (`03` §4.5a), later what `saves.json` or `play.json` names; never `cache/`. Until RUY-138, a `.play` (an id that starts with `play.`) leaves out `data/prefix`, `data/proton` and `data/.ruya-play`, the launcher's record of them.

An app with at least one slot folder that has a `slot.json` is its games; what else it has in `data` and `config` is then in no version. Any other app is one block. A block's links, FIFOs, sockets and empty folders are in no version. A folder of it that cannot be read, or that is a link in the place of `data` or `config`, makes the block "too large": it is never copied in part. A game with slots is not either: when its folder below `saves/` or `states/` cannot be read whole (or is a link), it gets no version (`unreadable`), as slots nobody saw would look removed. What can never be a slot keeps nothing from a version: a plain file in the place of one of these folders is "no slots", and a name that is not UTF-8 is passed over (a block has no name for it either and is "too large"). One slot whose `slot.json` or data cannot be read is a damaged slot (§3.2), and the rest of the game goes on; a block with a file that cannot be read gets no version (`unreadable`).

### 3.2 When a version is made (SV-3a, SV-4a)

| When | Reason stored |
|---|---|
| The last instance of the app in that profile ended and something changed | `played` (`crashed` when it did not end by itself or by Stop) |
| At sign-in, for a game that changed after its newest version (power cut, a switch or shutdown during the run) and whose app does not run | `found`: nobody saw how it ended, so it never counts as a version from a normal end |
| Before the console restores or starts fresh | `before-restore`, `before-fresh` |
| Before the console deletes: this version **is** the deleted save (§3.4) | `deleted`, with the slots |
| The player chooses "Keep a copy now" | `kept` |

A version is a **plain folder**: the files, copied by reflink where the disk can (XFS), and a `manifest.json` written last after size and SHA-256 were checked. Without a manifest there is no version; there is no second store and no shared object folder. It holds the saves, and the states too while the whole is at most 256 MiB; above that the saves only, and its row says so. From a slot only the committed generation is taken. A block's file that changed while it was read is read once more, then the version is dropped. When nothing differs from the newest version in size, mtime, ctime and inode, no version is made.

**As built (RUY-2207).** The order is: a folder below `versions/`, every file reflinked into it, the app's files looked at again (names, size, mtime, ctime, inode), then the **copies** checked and hashed, `syncfs`, and the manifest last. The second look comes after the last copy, so equal looks mean one moment. This holds for slots as for blocks.

- **A damaged slot.** When the copied last write does not have its size and SHA-256, the write before it (`previous`) is taken; the version's record of the slot then names that write, while the copied `slot.json` stays as the game wrote it. A slot with neither, or with a `slot.json` that cannot be read or is newer, is left out and named (`slots_left_out`). No whole slot at all: no version (`damaged`). A picture that cannot be read is left out alone.
- **A file that could not be read** is marked in the fingerprint of the version made without it, so the next run looks at it again although nothing changed; when it still cannot be read, no second version is made.
- **"Nothing differs"** is one fingerprint of all of that, kept in the manifest (`sources`) and compared with the newest version that is not a `deleted` one.
- **"Keep a copy now"** with nothing changed marks the newest version as kept instead of making a second one.
- **States above 256 MiB** are left out together; a game that has only such states is too large.
- **A cut run** leaves a folder without a manifest. Every writing run removes those first.

### 3.3 How many, how much (O4; the numbers are a default, §11)

| Rule | Value |
|---|---|
| Automatic versions per game | **5**: the three newest, and the newest of each of the two earlier days that have one; without two such days, the newest of the others in their place. Five short sessions tonight do not push out yesterday |
| Kept by the player | at most 10 per game, never cleared by the console |
| Deleted saves | 30 days by a clock known to be right, outside the 5 |
| One version | at most 1 GiB; a bigger block gets none and says why |
| All versions of a profile, counted at their full size | at most **10 GiB or 5 % of the disk**, the smaller |
| Room of one app | An equal part of that limit; what apps that use less leave is shared by the others. Never less than the limit divided by the apps that have versions |
| An app at its room | Its new version is made, then its own automatic versions go, oldest first, until it fits. If what is never cleared and the new one do not fit, none is made (`saves-full`) and the player is told once |
| All together above the limit | The apps above the equal part give way, the biggest first: automatic versions only, oldest first, down to that part (at most one version below it) |
| Less than 2 GiB of disk free | No automatic version (`no-space`), and none is cleared for the count or the room: a reflinked version may free nothing. Deleted saves still go after their 30 days, and the player can still delete |
| Never cleared by the console | a kept version; a deleted save within its 30 days; a game's newest version from a normal end, and its newest automatic one; for every slot a later version left out, or may have left out because its manifest cannot be read, the newest version that still holds it. These may pass the limit; the app then says how much they use |
| Exception | the player deleted all of a game: its automatic versions go together with the deleted one after 30 days |

**Limits per app, never shared between apps**, so one app cannot push another out of the list: 200 games, 1,000 slots, 20,000 files walked. What is left out is said. A game that does not fit in what the app has left is left out whole, never told by half.

**How the rules are read (RUY-2207).**

- **The number.** Versions are ordered by their number `n`, one above the highest there; no clock and no time an app wrote decides. The number is in the name of the version's folder (§3.5) as well as in its manifest, so the order holds also for a version whose manifest cannot be read. A manifest with another number than its folder is damaged.
- **The clock.** It is wrong until it is synchronised (a flat battery, no network yet), so each writing request says `clock_trusted`. Without it nothing is cleared by its age or its day: of each game the **50** newest automatic versions stay, by `n`, beside the ones that are never cleared, so that a console that is never online does not fill up; the room is still kept; and a delete records no time. A run with it first gives every delete of an unknown time the present, and its 30 days start then; when that cannot be written (a full disk) the delete stays undated and the run goes on. Unknown is also a time that is still to come, or one before the time of a version with a lower `n` (unless that one is still to come itself).
- The day of any other version may come from a wrong clock. It then groups the versions wrongly, but never leaves fewer than five, and never clears one of the three newest or one that is never cleared.
- "Automatic" is every version that is neither kept nor `deleted`: `before-restore` and `before-fresh` count too, and so does one the player no longer keeps, from the next version on.
- The two earlier days are the first two that have a version and are not a day of the three newest.
- The newest version from a normal end (`played`) stays beside the five when it is not one of them. `found` is no normal end: after a power cut a block may be torn, and the last good one must not go for it.
- The game's newest automatic version stays as well, whatever its reason: it alone may hold a slot that was damaged since, which no version says yet, and it alone may say that an older version holds the only whole copy. So a game whose newest version is not `played` has at most one more that is never cleared. One case the agent cannot know from its versions: a slot that was removed, comes back (a restore) and is damaged before the next version is made; RUY-2210 settles it for a restore.
- A slot is left out when it is damaged, of a newer format, over the limit of 1,000, or a state left out for its size; a slot the game or the player removed is not. Of a slot whose last write was damaged a version may hold the write before it (`previous`): the newest version with the last write then stays as well. A `deleted` version stands in for no other, as it goes after 30 days.
- **A manifest that cannot be read** does not say what its version left out, nor of which game it is. A damaged version therefore counts as if it had left out every slot that a version with a lower number holds, in every game; one of a newer format, whose game is known, does so in its game. A delete of all with a damaged version above it may have been played after: past its 30 days it waits, with the versions that go with it, until that one can be read or the player deletes it.
- **Room.** With the limit T and each app's use (all its versions at full size, shared blocks or not; a damaged one counts 0, as its size is not known), the level is the L for which the sum of min(use, L) is T. An app's room is the level with that app taken as wanting everything. `ruya-saves` computes it, as a run sees one app, and gives the agent `room`. Room and the 2 GiB stop **automatic** versions only; what the player asks for is made while the disk has room, and counts afterwards. On a low disk each `trim` and each `version` run, refused or not, still clears the deleted saves past their 30 days and what goes with them, by a trusted clock only.
- **What is never cleared, for `saves-full`,** is counted as if the new version were there already: the new version takes the place of the game's newest automatic one, and a new `played` one also that of the newest `played` one before it, which may then go. The agent knows it for sure only when the copies are checked (a damaged slot keeps an older version), so it decides then, before the manifest; when kept versions, deleted saves and those of a newer format alone are above the room, before the first copy. A run never clears what it made itself, so with several games the first ones count for the later ones.
- **One writing run at a time in a profile.** `ruya-saves` takes the app's versions from each answer. Without a good answer it lists again before it computes the next room.
- **At sign-in** each app with a delete past its 30 days, or one of an unknown time once the clock is trusted, gets a `trim`, so that it goes although nobody plays the app. While the clock is not right and there are deletes, it is asked again every 10 minutes.
- **Above the limit** (RUY-2243). After a run made a version the app furthest above its room gets a `trim`, then the next one, each app at most once, until all together are within the limit or nobody is left who can give way.
- **At sign-in, `found`, once** (RUY-2243). A game that changed gets its version from the first list of a sign-in only, never from a later one: a game whose files look changed for ever would otherwise be copied for ever. An app that is `full` is left out while by the numbers its changed games still have no room: the agent would copy and hash them only to refuse them.
- **Told once.** The first refusal for `saves-full` leaves an empty file `full` in the app's store; the next automatic run that makes a version and refuses none (`saves-full` or `no-space`) removes it. A run that makes none (`unchanged`, `changed`, `unreadable`, `damaged`, `too-large`, `failed`) says nothing of the room and leaves it. When the file cannot be written the player is not told, as it would be said after every game. `Saves1.FullChanged(profile, app, full)` follows both, and the shell posts or withdraws the notice.
- **After the player made room** (RUY-2243). `full` means "at the last automatic run there was no room", so it would still ask for a delete just after one. When a delete of a version, or "Don't keep", succeeded, and at the first list of a sign-in, `ruya-saves` therefore compares by itself: what stays, less what a new version takes the place of, plus the size of the games that changed (of all the app's games when none did), against the room. When that fits, the app is not shown as full any more and `FullChanged` says so. No run is asked for: the next game end or sign-in makes the version. When that one is refused after all (the numbers cannot see a damaged slot), the player is told again, as it is news. A list alone never calls an app full.
- When the disk gives an error while the versions are listed, or there are more than 5,000, not all of them are known: nothing is made, marked or cleared, as a number could be given twice. The player can still delete one.
- A damaged version and one of a newer format are never cleared by the console: the player can delete them.

### 3.4 Restore and delete (SV-3b)

**Restore(version, slots)** puts back the named slots, or all of the version when none is named; slots the version does not have stay. A block goes back whole.

1. A version of the present data is made and checked.
2. The files are staged in `~/.var/app/<id>/.ruya-staging/<run>/` and checked. Staging lies there because the exchange needs one mount and a writable parent folder.
3. A journal is written in the store: what will be exchanged with what.
4. Each folder is exchanged with `RENAME_EXCHANGE` (a plain rename when there is nothing to exchange with). A block that leaves something out is exchanged below that, folder by folder, so what is left out stays.
5. The journal goes, then the staging folder.

**Delete** makes a version with the reason `deleted` first: **copied**, checked, its manifest written; only then the slot is removed from the app. It is never a move: the store and the app's folder are two mounts for the agent (`EXDEV`). "Put back" is Restore of that version and its slots.

**Recovery.** A journal means that a restore or delete was cut off. It is written only when all files are staged and checked, so recovery copies and hashes nothing: it exchanges the folders that are left, or changes them back, then removes the journal and the staging folder.

- **At sign-in** the listing run reports journals and `ruya-saves` queues `recover` for each.
- **At a launch** `ruya-session app-run` does one `stat` of `journal.json`, before it starts an X server or the app. Not there: the launch goes on. Anything else, a link or an error included: it runs the agent (ADR-067 point 7).
- **Every writing run** starts with the same recovery.

| The agent says | Code | The player sees |
|---|---|---|
| done | none | the game starts |
| neither finished nor undone | `launch.saves_damaged` | "Lanternfall's saves need attention", and the Saves app opens at the game. Restoring any version replaces the journal's folders and ends it |
| nothing in time, killed, or it did not start | `launch.saves_not_ready` | "Lanternfall's saves aren't ready yet. Try again in a moment." |

**Who can write the journal.** Only the agent, and code that runs unsandboxed as the profile. No sandboxed app has write access to the store. The agent treats it as untrusted: known names inside this app's folder and its staging folder, no links. A forged journal can at worst disturb the app it lies under, because the sandbox shows the agent no other.

### 3.5 Where

`/var/home/ruya-p<N>/.local/state/ruyaos/saves/<app-id>/` with `versions/<version>/`, `journal.json` and `full` (§3.3, only while the app has no room): 0700, the profile's own. `<version>` is `<number>-<id>`: `n` in plain decimal without a leading zero, then 32 random hex digits. That whole name is the version's id everywhere. A folder with any other name is not the agent's. One folder per app, so removing an app's data is one removal.

**systemd makes it** (measured by RUY-136, [`RESULTS.md`](../../scripts/spikes/saves-agent/RESULTS.md) §3): `StateDirectory=ruyaos/saves/<app-id>` with `StateDirectoryMode=0700` on the agent's unit makes the folder, sets its mode again on every run, and is the only part of the store that unit can write. That is why the path is under `~/.local/state`. A reading run of all apps names the folder of the stores with `-`, as a new profile has none.

**Who else reaches it.** No sandboxed app can write it: the sandbox floor withdraws home and every writable home path (`01` §3 item 15). No app can read it either: the floor withdraws `~/.local/state`, `~/.var/app` and every other spelling of them read-only too (ADR-048 A15 amendment (n), RUY-2219; the check on an image is pending).

**The manifest (format 1).** At most 16 MiB of JSON: `format`, `n`, `app`, `game` (absent for a block), `title`, `system`, `time` (seconds since 1970; absent for a delete of an unknown time), `reason`, `kept`, `all` (everything the game had was deleted), `app_version`, `commit`, `maker`, `bytes`, `states_left_out`, `slots_left_out` (kind and slot of each), `sources`, `slots` (kind, slot, what its write says, and `previous` when it is the one before the last) and `files` (`root` data or config, `path`, `size`, `sha256`, `mode`, `modified`). An unknown key is ignored. `format`, `n`, `game`, `time`, `kept` and `bytes` keep their name and meaning in every later format, so that an older console can still list the version, count it and delete it. A manifest that breaks a rule makes the version `damaged`: listed, never restored. `services/ruya-saves-format` is the only reader and writer.

A manifest names format, app id, commit and maker (ADR-064), app version, reason, time, slots, and each file's root, path, size and SHA-256. The agent does not trust its own store either: code that runs unsandboxed as the profile can change it (the known limit of ADR-022).

## 4. The console's side

### 4.1 Who does what (ADR-067)

| Part | Runs as | Does |
|---|---|---|
| `ruya-saves` (`org.ruyaos.Saves1`, internal) | system user `ruya-saves`, no capability, no network, no home | Admits and queues: the signed-in profile's catalogue in memory, jobs (`ruya-jobs`), later the vetted pictures in `/run/ruya-saves` (SV-18). Exits when the profile signs out or another one signs in; the bus starts it again |
| `ruya-saves-agent` | the profile's user, short-lived, no bus, no network | All file work through `ruya-fs`, **one verb per run**: list, pictures, version (with the count of §3.3), trim, restore, delete, set-kept, delete-version, recover |
| `ruya-session` | root | Runs the agent in the profile's manager; keeps the app from starting while it writes. Parses nothing |
| `ruya-artvet` | its own user | Makes a small WebP of a slot's PNG (role `save-picture`, SV-18) |
| `ruya-platform` | its own user | `Platform1.SavesManage`, later `Platform1.Saves` |
| shell | `ruya-shell` | Cards, closing a game, the game page's row |

**What a run may touch.** A listing run is read-only. A writing run may write to **one app only**: `~/.var/app/<id>` and that app's store folder. An automatic version writes the store folder only. The unit's properties, beside those of the Steam reader (`PROFILE_SCAN_PROPERTIES`) without its `ProtectHome=` (each shown by trying, RUY-136):

| Run | Properties |
|---|---|
| all | `ProtectHome=tmpfs` (the home is empty but for the binds, and read-only), `PrivatePIDs=yes`, `ProtectControlGroups=yes`, `TemporaryFileSystem=/dev/shm`, `InaccessiblePaths=/var/lib/ruyaos`, `KillSignal=SIGKILL` (with `PrivatePIDs=` the agent is the first process of its namespace, and such a one gets no SIGTERM it does not handle: a cancel would take 90 s) |
| list | `BindReadOnlyPaths=-~/.var/app`, `BindReadOnlyPaths=-~/.local/state/ruyaos/saves` |
| version | `BindReadOnlyPaths=~/.var/app/<id>`, `StateDirectory=ruyaos/saves/<id>` |
| set-kept, delete-version, trim | `StateDirectory=ruyaos/saves/<id>` |
| pictures | `BindReadOnlyPaths=~/.var/app/<id>`, no store |
| restore, delete, recover | `BindPaths=~/.var/app/<id>`, `StateDirectory=ruyaos/saves/<id>` |

(`~` stands for the full path.) A bound folder that does not exist and has no `-` ends the run with exit 226 before the agent starts. `ReadOnlyPaths=` of the home does nothing in a user manager, without a word. The agent checks its request as untrusted: closed verbs, ids by their grammar, never a path.

**The agent's request and answer (RUY-2207).** `/usr/libexec/ruya-saves-agent` reads one JSON object of at most 4096 bytes on standard input; an unknown verb, key or id is `bad-request`. The store is `STATE_DIRECTORY`, whose last component must be the app of the request; the agent never makes it and writes nothing without it (`no-store`). `HOME` names the profile's home; without it, or when it is not there, there are no apps.

| Request (`verb`) | Members |
|---|---|
| `list` | `skip` (app ids that are not looked at, neither their folder nor their store; absent: none) |
| `version` | `app`, `reason` (`played`, `crashed`, `found`, `kept`), `room`, `clock_trusted`, `game` or `block` (neither: every game of the app; `kept` names one), `app_version`, `commit`, `maker` |
| `set-kept` | `app`, `version`, `kept`, `clock_trusted` |
| `delete-version` | `app`, `version`, `clock_trusted` |
| `trim` | `app`, `room`, `clock_trusted` |

`list` prints one line for each app that has something: `app`, `journal`, `games` (`bytes`, `changed`, `too_large`, `unreadable`, and their slots: each with what its last write says in `save`, absent when that cannot be read), `versions` (newest first) and `left_out`; then `{"end":true,...}`, so that a cut output shows. It works without a store and without `~/.var/app`. Any other verb prints one line: `status`, `made` (each game with its own status and version), `cleared`, the app's `versions` as they are now (also when the run failed), and `left_out`: a game over the limits got no version. Each app's line and each answer of a writing verb has `bytes`, `stays` (the bytes the console never clears; in a list, which knows no trusted clock, with every deleted save) and `full`; an answer also has `full_new`, true in the run that found it first. A list has at most 32 MiB: when the lines of all apps together are longer, the longest is told in short, then the next one, until they fit. A short line has the app, `journal`, `bytes`, `stays` and `full`, no game and no version, and says so in `left_out`; `ruya-saves` then has no version made for that app, and every other app's line stays whole (RUY-2243). The last line of `list` has `limit`, absent when the profile has neither apps' folders nor stores. The slots of an app's versions are told up to 1,000, newest first; an older version then says `slots_not_listed`. Names and texts come from the app and are checked again by `ruya-saves`. `services/ruya-saves-format` has the one type of the request and of the answer, which the agent writes and `ruya-saves` reads (RUY-2243).

Statuses: `ok`, `unchanged`, `empty`, `too-large`, `unreadable` (of a game: §3.1; of the run: the versions could not all be listed, so nothing is written, but `delete-version` works), `changed`, `damaged`, `no-space` (the disk; of a `trim`: only deleted saves past their 30 days, and what goes with them, were cleared), `saves-full` (the app's room, §3.3), `kept-full`, `not-found`, `unsupported` (a newer format), `too-many` (more than 5,000 versions, so not all were read: nothing is written, but `delete-version` works), `interrupted`, `no-store`, `bad-request`, `failed`. While a `journal.json` is there every writing verb answers `interrupted` and changes nothing, until SV-3b puts the recovery in its place. Exit 0 whenever there is an answer.

`clock_trusted` is required: `ruya-saves` passes whether systemd calls the clock synchronised.

**`Saves1` as built (RUY-2243).** `api/dbus/org.ruyaos.Saves1.xml` is the contract. Everything it serves is in memory: opening a page never waits for a run.

- **Reading.** `ListGames` (a page of games, and with every page all apps and the summary), `ListSlots`, `ListVersions`, `ListDamaged`, `ListJobs`. A caller names the profile it means (`no-profile` otherwise), so a page never shows the next player's saves. Ids are opaque: no folder name of an app and no version's name leaves the service.
- **Changing.** `Keep`, `SetKept` and `DeleteVersion` (the shell's, behind its card) answer a job at once. `JobChanged` and `ListJobs` tell its end, with the agent's word when it failed.
- **Damaged versions** say of no game what they are. They are listed per app (`damaged` in the App record, `ListDamaged`), can be deleted, and count no bytes. When the disk cannot even look at one, `DeleteVersion`'s job ends `failed` and the version stays in the list (§6).
- **Telling.** `GamesChanged` with the ids that are another now, or none for "read again", which also ends the wait for a list; `FullChanged`.

**The agent's answer is hostile input:** it is printed by a process of the player's own user. `ruya-saves` takes it whole or not at all: its size first, then every key, name, text, number and order as the agent would have written them. A refused answer counts as a lost one.

**The queue.** One run at a time, lists included. The order: a list, when the last answer is missing; the player's jobs; versions; overdue deletes; trims above the limit; then a list somebody asked for. An answer that is lost, refused or `failed` makes a list due before anything else is worked out. After two failed lists what waits is given up, and a page gets no new one for a minute. `busy` is tried once more after 5 seconds. A run nobody takes is offered three times, 30 seconds apart.

**A run.** `ruya-session` calls `SignedIn(profile, running, skip)` when a profile's manager is up, again when `Saves1` gets a new owner, and with "" when nobody is signed in; `skip` is the app table's `saves = none`. This starts the service, which lists first. When the service still held another profile it answers `again` and ends, whatever runs: nothing of one profile outlives it, a run that writes ends by itself in its time, and what it left is read at that profile's next sign-in. It gives its bus name back before it answers, so the caller's next call starts a new process; a call made in between waits for that one, and one that came before the name went is still answered. systemd stops a unit of `Type=dbus` as soon as its name is gone, so the service takes SIGTERM itself: it answers what it has, then exits. `ruya-saves` emits `RunWanted(run)` (a declared service signal to `Session1`, a hint), and `RunUnwanted(run)` for a run that shall end (`Forget`): `ruya-session` stops its unit and answers `cancelled`. `ruya-session` calls `TakeRun(run) -> (status, profile, app, kind, request)`. `kind` names the row of the property table: `list`, `version`, `store` (set-kept, delete-version, trim), later `pictures` and `change` (restore, delete, recover). It checks that the profile is the signed-in one and, for `version` and `change`, that no instance of the app exists or is starting. Then it runs the agent with the request on its standard input and calls `PutResult(run, outcome, data)`: `done`, `no-data` (exit 226), `running`, `cancelled`, `busy` (the unit name is taken) or `failed`; `data` is empty unless `done`. `ruya-saves` checks every byte again. `AppStarted(profile, app)` and `AppEnded(profile, app, clean)` report the first start and the last end; `clean` is an end by itself or by Stop.

**As built in `ruya-session` (RUY-146; `saves_runs.rs` decides, `saves_feed.rs` has the bus and the processes).**

- **Units.** A list is `ruya-saves-list-<pid>-<n>.service`; whatever writes an app's store is `ruya-saves-app-<app>.service`, one name, so that systemd refuses a second one (`busy`, told by the `ActiveState` of that name: `systemd-run` ends the same way when the agent failed). A run ends by its unit, never by its `systemd-run`, which would leave the agent at work. The client's exit code after a stop says nothing and is not read.
- **To which process.** Everything about a run goes to the bus address of the process of `ruya-saves` that offered it, never to the service's name: an answer about one profile cannot reach the process of the next, nor start one.
- **A launch and a version.** From before an app's instance exists until it does, no version of it begins (`running`), and one that is being made is stopped at once and waited for, at most 5 s (the agent's second look at the files covers what is left). This does not go through `ruya-saves`. It is told `AppStarted` before the cancelled result, so it knows why. When that launch comes to nothing, `AppEnded` is sent again with how the app ended last, so the version is made after all.
- **Paused and starting apps run.** They are in `running`, and no version of them is made.
- **A switch** stops the list of the profile that left; a run that writes a store ends by itself. Back at the first profile, its launches still stop such a run, and a new one of the same app is `busy` until it is gone.
- **Sign-in** is told once every app that outlived a restart of `ruya-session` is known, and once the profile's manager answers; runs that an earlier `ruya-session` left are stopped first. A run is taken only from a process that this `ruya-session` has signed in to: `SignedIn` counts taken runs as lost and offers a waiting one again, so a version on offer survives a restart of `ruya-session`. When it cannot be told it is tried again after 1, 2, 4, 8 and 16 s, and with the next thing that happens.
- **Known edge:** an app that ended while `ruya-session` itself was down is not reported; its version is made as `found` at the next sign-in.

**Bounds.** `list` 60 s and 32 MiB, `version` 120 s and `store` 30 s with 8 MiB. Versions finished before a stop stay, and the next run goes on from them. A launch cancels the version run of its own app only.

**Removing data (as built, RUY-2244).** Only `ruya-store`'s uninstall with "Also delete saved data" removes an app's data (`saved_data.rs`); `ruya-play`'s `Remove` keeps it. Without the switch nothing is asked and nothing goes. With it, after Flatpak removed the app:

1. `ruya-store` calls the root-only `Forget(app)`: queued runs go, a running one is stopped by its unit (SIGKILL) and waited for (at most 10 s), the app leaves the catalogue. Until the app starts again it gets no version, however late its end is told, and what a list finds of it is not taken in.
2. In every home, the signed-in profile's or not, `~/.var/app/<id>` goes and then the store `~/.local/state/ruyaos/saves/<id>`, also where there is no folder of the app; each as the home's owner.

The data goes also when `Forget` fails or does not answer within 15 s. A run that `Forget` could not end, or does not know (of a profile that signed out while it worked), keeps no version: its second look finds the app's folder gone, and it cannot write in a store that is gone. What it wrote while the store was being emptied is removed by a second pass.

**The launch hold (SV-4b).** While a writing run lasts, `Launch` of that app waits at most 10 s, then answers the new status `saves-busy`. Measured on the Dell's SATA SSD: a restore takes 0.2 s for a small game, 4.9 s for one file of 1000 MiB and 9.4 to 10.4 s for 1000 MiB in 2,000 files, so only the biggest blocks reach the bound. It blocks no other call of `Session1`, not even another app's launch. A run that only reads the app's folder (list, an automatic version) gives way: the launch cancels it by stopping its **unit** (68 ms), which therefore has a name: killing the `systemd-run` client leaves the unit running.

**Policy.** `ruya-saves` itself calls `Library1.InstalledApps` (the build and maker a version records, and which apps are gone; `method_callers`) and asks systemd's `timedate1` whether the clock is synchronised: before each writing run and after each list; no answer means no. Shell and root call `Saves1`; `ruya-platform` through `method_callers`, only the members its door forwards. `TakeRun`, `PutResult`, `SignedIn`, `AppStarted`, `AppEnded` and `Forget` are root only. No reply carries a path.

**Cost at 40 games:** opening the Saves app is 1 call and 1 agent run at most (0 when nothing ended since the last one), and the call does not wait for the run; a game page of the app 2 calls and one picture call per 32 slots, an agent run per 16 pictures not yet vetted; the shell's game page 1 call.

### 4.2 The manager door, `Platform1.SavesManage` (first-party only, experimental; SV-5, SV-4b)

**Built by SV-5 (RUY-2208): reading and Keep.** The admission is the one gate of the manager doors (`services/ruya-platform/src/manager.rs`; ADR-048 A12.2, A15.5): `manager-apps` names the door beside the id (`org.ruyaos.Saves saves.manage`; an unknown or missing door, or an id named twice, fails the whole file), so the ROM Manager cannot open this one, nor the Saves app the ROM door. Permission `saves.manage`, allowed while unset. It serves the **caller's own profile only**: the profile passed to Saves1 is the one the door identified the caller as, and no member takes one. Saves1's `no-profile` is `not-allowed` when the caller's profile is no longer the door's active one (a switch in between), and `failed` when it still is: ruya-saves has just started and was not told yet who is signed in, so the app tries again. So no member needs an admin; a temporary guest is not admitted (its data ends with it), a kept guest-role profile is. A caller that is not admitted gets `not-allowed` before any argument is looked at, and Saves1 is not asked.

| Member | Does | Ticket |
|---|---|---|
| `ListGames(offset, limit)` | `total`, a page of SavedGame records, and on every page every SavesApp record and the SavesSummary: one call of Saves1 and one of Library1 (the apps' names) for any number of games | SV-5, built |
| `ListSlots(game, offset, limit)`, `ListVersions(game, offset, limit)` | Records from §2.2 and §3; a version names its reason, `kept`, its slots with title and progress; ids are opaque | SV-5, built |
| `ListDamaged(app, offset, limit)` | The versions whose record cannot be read: no game lists them | SV-5, built |
| `ListJobs()` | The profile's jobs | SV-5, built |
| `Keep(game)`, `SetKept(version, kept)` | A job; undone by each other | SV-5, built |
| `GamesChanged(games)`, `JobChanged(job)` | To registered, admitted instances of the profile they are about, asked when they are sent; a job at most twice a second | SV-5, built |
| `Restore(version s, slots a(ss)) -> (status, job)`, `Delete(game s, slots a(ss)) -> (status, job)` | Each pair is (kind, slot). A job; its record names the version made before, so both can be undone | SV-4b (RUY-2211) |
| `Request(action, args) -> (status, request)`, `ManageResponse(request, status)` | The shell shows its card and acts: `close-game`, `delete-version`; later the drive and other-profile copies | SV-4b (RUY-2211) |
| `OpenPictures(ids)` | As `OpenArt`: 1 to 32, `a(ssh)`, tokens; SV-18 adds a `picture_token` to the records | SV-18 |

Only what is built is in the contract; each of the others comes into the XML with its ticket. The records are Saves1's (`api/dbus/org.ruyaos.Platform1.xml` has their keys), each rebuilt from a table of keys and types: a key the table does not name is dropped. An app's `title` and `progress` pass the rule of §2.2 again; every other string must be an id or a word, so no path can pass. `app_name` is on the app's record, once, and Library1 says it (`AppNames`, a read of what ruya-library holds in memory, for the ids asked for only); when Library1 does not answer it is left out and the list still comes.

**On the bus.** `ruya-platform` may call exactly the seven methods of Saves1 it forwards; not `DeleteVersion`, which cannot be undone and is the shell's, after its card. It hears `GamesChanged` and `JobChanged`; `FullChanged` it does not need, as Saves1 sends a `GamesChanged` with it. ruya-saves leaves the bus at every switch of profile: a new owner of its name makes the door send `GamesChanged` with no ids ("read everything again"), and the door calls nothing by itself, so it never starts ruya-saves. The journal hears a member and a status, never whose saves or which.

**Rule for the split:** what can be undone and stays in the profile acts at once; what ends a game, cannot be undone, or leaves the profile goes through the shell's card. Statuses beside the common ones: `running`, `busy`, `not-found`, `too-large`, `unreadable`, `interrupted`; why a job failed (`no-space`, `damaged`, `kept-full` and the others) is its record's `reason`. `SetKept` of a damaged version, or of one a newer console made, is such a job (`damaged`, `unsupported`), not a refusal. What an app does after each status is in [the chapter](../developers/saves-manager-door.md#statuses-limits-and-what-to-do-again).

**Pictures and the fd rule (SV-18a, SV-18).** An fd of a profile's own file may never leave (`fdrule::may_leave`), so a slot's PNG is never handed out: `ruya-saves` hands out only its own vetted WebP, through the same rule and opener, the shared crate `ruya-fd-door` (SV-18a, built by RUY-2213; `ruya-gamedata` uses it). `ruya-artvet` keeps one socket, 0660 with a group for its two clients; the helper maps the peer's uid to the roles it may ask for. The cache is in memory-backed `/run`, at most 64 MiB, and goes at a profile switch.

### 4.3 Situations

| Situation | What happens |
|---|---|
| The game runs or is paused | Everything can be seen; `Keep`, `Delete` and `Restore` answer `running`. The app offers **Close app**; the shell closes it as the Hub does (it may save), then the app reads the list again before the player confirms |
| Disk full | A game's write fails with the old save whole; a version, restore or copy stops before it changes anything (`no-space`) |
| Uninstall | Data and versions stay (today's default). With "Also delete saved data" both go, for every profile (§4.1 "Removing data") |
| An app of another maker takes the id | RUY-2142 decides who gets the data, before SV-3b. Restoring a version made under another maker answers `other-maker` and needs the shell's card |
| The app was removed, its data stays | Listed as "Not installed"; delete, keep and restore work. A restore needs the app's data folder: without `~/.var/app/<id>` the agent does not start (exit 226) |
| Profile deleted | Its home goes, versions included; `ruya-saves` holds nothing of it on disk |
| Factory reset | Everything on the console goes; drives keep their copies |
| Profile switch or lock during a run | A reading run ends; a writing one finishes (bounded), then the switch goes on as today |
| Console update or rollback | `/var` stays. A version of a newer manifest format is listed, not restored |
| Steam | Not listed, its folder not opened. The app table (ADR-043) says `saves=none` for it: its data is tens of gigabytes, Steam Cloud owns it, and a restore under it would make a conflict |

### 4.4 Settings and other shell surfaces

- **Game page (`02` §1.8, SV-8, second round):** the row **Saves** in Manage, value "3 saves · 21 Dec" or "Game data · 48 MB", absent when there is nothing; Accept opens the Saves app at the game. No second save UI in the shell.
- **Uninstall confirm:** unchanged words; the switch also removes the older versions (SV-4a).
- **Reset game data (RUY-1237, second round):** becomes "Start fresh" on this machinery: a kept version, then the data is removed. No second set-aside.
- **Settings > Privacy > App permissions (RUY-148):** for an app that asked for a shared save, one row per app it asked about, **Saves from Snes Player**: Always allowed / Ask each time / Not allowed.
- **The Saves app is not there:** it ships in the image's installation as the ROM Manager does and cannot be uninstalled. On an image without it the game page's row is absent and `ShowSaves` is `failed`; versions and the library do not need it.

## 5. One ROM, two emulators (ADR-068; RUY-148, later)

**Two apps never use one file.** The console gives the asking app a **copy** in its own inbox; it commits that to its own slot. Whatever an app then writes, the other app's save is untouched.

1. **Ask.** When the player opens a ROM, the emulator calls `RequestSharedSave(<entry id>, "sram")`. It must be in front and hold a grant for that ROM.
2. **Candidate.** `ruya-platform` turns the entry id into its SHA-1 (`GameData1.ListEntries`). A giver counts only when it holds a grant for that ROM itself; a grant that came with a launch counts only for the `rom-<sha1>` folder of the ROM launched, and only while the newest change of that folder is from such a run (the version made after the run records it); a later Don't allow for the giver ends it. A `pick` grant and Only this time make no giver; the chapter says so. So an app that invents a `rom-<sha1>` folder gives nothing. Of several givers the one whose change **the console saw last** is taken (the time of its version), never the highest `saved_at`, which the app writes.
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

`apps/saves`, `org.ruyaos.Saves`, built as `apps/rom-manager` is: RuyaKit, `RuyaAppHost`, RuyaPlatform's `SavesManage` with a mock, `Lifecycle`. Existing tokens and components plus the parts listed in `04` §5.17, which owns the numbers. **Drawn by RUY-2206** (boards in `docs/design/saves/`, repo only). The points marked **(P1)** to **(P12)** changed the spec of the morning of 2026-12-23 and are **accepted by the lead for the owner, 2026-12-23**; the old way, the reason and three boards to compare are in that folder's README.

**Frame:** one page stack that starts at **Games**, no tab bar (a USB page would be the second tab; its band stays free at 100 %); `PageTitle` with the app's name beside a game's, `HintBar`, the state panel of the ROM Manager (moved to the kit when this app needs it).

| Page | Rows and focus |
|---|---|
| **Games** | Title "Saves" (P1). `WholeRowsList` of two-line `SettingRow`s, newest first. Label: the game. Detail, **the app's name first**: "Snes Player · 3 saves · 5 save states"; a block of its own: "Game data · 48 MB", an emulator's: "Game data of all its games · 212 MB". When the title is the app's own name it is not repeated (P10). Value: the last change, "21 Dec". While the app runs the detail says "Snes Player (running)"; an app that is gone: "Not installed · 4 saves" (P3). A game with nothing but versions stays: "Snes Player · Deleted, 29 days left", or "Snes Player · Only older versions" when the game removed them itself. At the top right "Older versions: 1.2 GB" (P2). Focus on the first row |
| **A game with slots** | Two buttons at the top, **Older versions** and **Keep a copy now** (P4); then `GlideColumn`: **Saves** (`SlotPicker`), **Save states** (the same). Focus on the newest save; at 200 % on Older versions, so the title is seen. Accept on a card opens its sheet: title, progress, play time, date, size; **Older versions of this save** (focused), **Delete** |
| **A game as a block** | A line "Game data · 48 MB · last changed 21 Dec, 21:52" and the note "This game keeps all its saves in one piece. They are kept and restored together." (P10), **Keep a copy now** (focused), then the older versions on the same page |
| **A game with nothing but versions** | The line "Its saves were deleted. They stay here for 29 more days." and the older versions |
| **Older versions** | Row: "21 Dec, 21:40", detail the reason and the newest save in it: "After playing · Before the lighthouse" (or "Before restoring", "After a crash", "Your copy"; a block: its size), value "Kept" when kept. **A deleted save is a row of its own, and these stand first**: its title and picture, detail "Deleted 20 Dec · 29 days left". Accept: a sheet with what is in it and **Restore this version** (for a deleted save **Restore**; focused) (P6), **Keep** / **Don't keep**, **Delete…** (the shell's card: it cannot be undone) |
| **Older versions of one save** | From the save's sheet (P5): the versions that have this save, with its progress then. The sheet is the same; Restore puts back **this save only** |
| **Restore confirm** | `DialogCard`: "Restore the version of 21 Dec, 21:40?" and **how much goes back**: "The saves and save states of Lanternfall from that day come back. Ones you added later stay. What you have now is kept as an older version." A game's block: "All game data of Star Hopper goes back to that day, its settings too. What you have now is kept as an older version." An emulator's block (an app that names systems in `x-ruya-systems`): "The saves of every game in Retro Box go back to that day, its settings too. What you have now is kept as an older version." One save: "Only this save changes. The one you have now is kept as an older version." **Cancel** (focused), **Restore**; Back and Cancel return to the sheet. A deleted save is restored without this question, unless the game has made a new save in that slot: then the one-save question comes |
| **Running** | On Restore, Delete and Keep the shell's `close-game` card comes at once, no question of the app before it (P7): "Close Snes Player first?" / "Saves can't change while it is running. It may save once more when it closes. Anything it has not saved is lost." **Cancel** (focused), **Close app**; below: "Asked by Saves." Then the app reads the list again and asks the restore question |
| **`delete-version`** (shell) | "Delete the version of 20 Dec, 22:35?" or "Delete “The old mill” for good?" / "This can't be undone. Your current saves stay." **Cancel** (focused), **Delete** |

**Undo (P8).** Delete asks nothing, because it can be undone: it acts, and a line above the hint bar says "“Harbour gate” was deleted." with **Undo** on the Menu button, until the next act, until the page or the app is left (Guide too), or until the list changes under it. The same line reports a restore, with Undo, and "A copy was kept.", "Keeping a copy…" and "Not enough free space. Nothing was changed." without. Undo is the options button's one named act on this page (`02` §1.7). The focus never moves to the line.

**Back** leaves every sheet, then the page; on Games it does nothing, as in every app (`04` §5.6) (P11). Every string from a game is drawn as plain text on one line, and **wherever a title from a game stands, the app's name stands beside it**; that name comes from the console.

**States:** loading: "Loading…" (P12). Empty: "No saves yet. They appear here when you play." Failed: "Saves can't be read right now." with **Try again** and the details line. No versions: "No older versions yet. The console keeps one each time you finish playing." Versions that cannot be read (RUY-2243, for SV-7a to draw): under the games one row per app that has some, "Snes Player · 2 older versions can't be read"; Accept lists them by nothing but "Can't be read", each with **Delete…** alone. A delete that failed (the disk cannot look at it): "The version could not be deleted. It is still there." on the line above the hint bar; the row stays. Damaged slot: the card says "Damaged", its sheet "This save is damaged. An older version may still work." Left out: "Some saves are not listed." Too large: "Too large to keep older versions. The limit for one game is 1 GB.", Keep a copy now dimmed.

| English | Turkish |
|---|---|
| Saves / Save states / Older versions / Game data | Kayıtlar / Anlık kayıtlar / Eski sürümler / Oyun verileri |
| (running) / Not installed / Only older versions | (çalışıyor) / Yüklü değil / Yalnızca eski sürümler |
| Older versions: 1.2 GB | Eski sürümler: 1,2 GB |
| Keep a copy now / Keep / Kept / Don't keep | Şimdi bir kopya sakla / Koru / Korunuyor / Korumayı bırak |
| Older versions of this save | Bu kaydın eski sürümleri |
| After playing / Before restoring / After a crash / Your copy | Oyundan sonra / Geri yüklemeden önce / Çökmeden sonra / Sizin kopyanız |
| Restore / Restore this version | Geri yükle / Bu sürümü geri yükle |
| Restore the version of 21 Dec, 21:40? | 21 Ara 21:40 sürümü geri yüklensin mi? |
| The saves and save states of Lanternfall from that day come back. Ones you added later stay. What you have now is kept as an older version. | Lanternfall oyununun o günkü kayıtları ve anlık kayıtları geri gelir. Sonradan eklenenler kalır. Şimdiki durum eski sürüm olarak saklanır. |
| All game data of Star Hopper goes back to that day, its settings too. What you have now is kept as an older version. | Star Hopper oyununun tüm verileri, ayarlarıyla birlikte, o güne döner. Şimdikiler eski sürüm olarak saklanır. |
| Only this save changes. The one you have now is kept as an older version. | Yalnızca bu kayıt değişir. Şimdiki hâli eski sürüm olarak saklanır. |
| The saves of every game in Retro Box go back to that day, its settings too. What you have now is kept as an older version. | Retro Box içindeki tüm oyunların kayıtları, ayarlarla birlikte, o güne döner. Şimdikiler eski sürüm olarak saklanır. |
| “Harbour gate” was deleted. / Undo / A copy was kept. | “Liman kapısı” silindi. / Geri al / Bir kopya saklandı. |
| Deleted, 29 days left / Deleted 20 Dec · 29 days left | Silindi, 29 gün kaldı / Silindi: 20 Ara · 29 gün kaldı |
| Its saves were deleted. They stay here for 29 more days. | Kayıtları silindi. 29 gün daha burada kalır. |
| Close Snes Player first? / Close app / Asked by Saves. | Önce Snes Player kapatılsın mı? / Uygulamayı kapat / İsteyen: Kayıtlar. |
| Saves can't change while it is running. It may save once more when it closes. Anything it has not saved is lost. | Çalışırken kayıtlar değiştirilemez. Kapanırken bir kez daha kaydedebilir. Kaydetmediği her şey kaybolur. |
| Delete the version of 20 Dec, 22:35? / Delete “The old mill” for good? | 20 Ara 22:35 sürümü silinsin mi? / “Eski değirmen” kalıcı olarak silinsin mi? |
| This can't be undone. Your current saves stay. | Bu geri alınamaz. Şimdiki kayıtlarınız kalır. |
| This game keeps all its saves in one piece. They are kept and restored together. | Bu oyun tüm kayıtlarını tek parça tutar. Hepsi birlikte saklanır ve geri yüklenir. |
| Not enough free space. Nothing was changed. | Yeterli boş yer yok. Hiçbir şey değişmedi. |
| Too large to keep older versions. The limit for one game is 1 GB. | Eski sürüm saklamak için çok büyük. Bir oyunun sınırı 1 GB. |
| No saves yet. They appear here when you play. | Henüz kayıt yok. Oynadıkça burada görünür. |
| No older versions yet. The console keeps one each time you finish playing. | Henüz eski sürüm yok. Oyunu her bitirdiğinizde konsol bir sürüm saklar. |
| Saves can't be read right now. / Some saves are not listed. | Kayıtlar şu an okunamıyor. / Bazı kayıtlar listelenmiyor. |
| This save is damaged. An older version may still work. | Bu kayıt bozuk. Eski bir sürümü hâlâ çalışabilir. |
| 2 older versions can't be read / Can't be read | 2 eski sürüm okunamıyor / Okunamıyor |
| The version could not be deleted. It is still there. | Sürüm silinemedi. Hâlâ duruyor. |
| New save / Autosave / Damaged / Made by another version | Yeni kayıt / Otomatik kayıt / Bozuk / Başka bir sürümle yapılmış |

"Korunuyor" is the owner's word (2026-12-23); the rest of the Turkish is a draft for the owner's glance.

## 7. Copies that leave the profile (later)

### 7.1 USB drive (RUY-75)

`RuyaOS/Saves/<profile name>/<game>/<UTC time>.tar.zst`, one plain archive per game, `manifest.json` first in it (the version's manifest plus profile name). ADR-020 (4) holds: a **copy**, never a move.

**Route**, because only `ruya-shell` may write to a mounted drive and no root service handles the bytes: the agent streams the archive to `ruya-saves` over a unix socket (peer uid checked, a one-time run token) into the spool `/var/lib/ruyaos/savespool` (`ruya-saves`, group `ruya-shell` reads); `ruya-devices` copies it to the drive, `fsync`s, reads it back and compares the SHA-256; the spool file goes. Bringing back is the reverse: the archive is copied whole into the spool, checked, and becomes a **version** of the game, which the player then restores (§3.4).

Reading a drive starts only from the player's act. The archive is hostile input: at most 20,000 files and the sizes of §2.3 and §3.3, only regular files and folders, no absolute path, no `..`, no link, unpacked by the agent alone. An unplugged drive ends the job; an archive without its final name does not count.

### 7.2 Another profile

A copy through the same spool that becomes a version in the receiver's store. The shell's card asks for the receiver's PIN (§11, O-2). "Move" is this copy and then the player's own Delete.

## 8. Windows games, Steam and other launchers

- **`.play` with Wine or Proton (RUY-138, later):** the block is `data.saves`; when the package declares none, `drive_c/users/<user>` of its prefix minus `Temp`, caches and shader folders. A link is never followed; one that stays inside the block is stored as a link, any other (`dosdevices`, folders pointing out) is left out. A rebuilt prefix (`05` §6.3 step 5) gets the last version back, but never while the launcher's status file has a pending `backup_of` or `making`: until that prefix is recorded as complete the prefix is no version of anything, neither to keep nor to restore into, because the next launch removes it, makes it again and copies the pending backup back when there is one.
- **Registry-only saves:** not covered; the block misses them, and the chapter says so.
- **Steam:** after the goal RUY-956; read-only copies out of `compatdata` for games without Steam Cloud, never a write into Steam's folders.
- **Heroic, Lutris:** one block each, usually too large for versions; the app says so.
- **Not built, though ADR-028 names them:** a list of known save places (O-6) and the player's own choice of a folder. Only what an app wrote in its own `data/` and `config/` is covered.

## 9. Ticket plan

The **first round** is the 13 tickets below, in this order. The Saves app joins the image, and the owner sees it, with the last. All `phase:5`; every ticket ends with `dev.ps1 test` ALL GREEN and the spec sections it changes; a public part has the Definition of done of [api-surface](../developers/api-surface.md).

| # | Plan | Ticket | Size | After |
|---|---|---|---|---|
| 1 | SV-1 (RUY-2205) | The slot format, `ruya-saves.c`, the case files, both samples | M | none |
| 2 | SV-2 (RUY-136) | Spike: the agent's sandbox (measured: [`RESULTS.md`](../../scripts/spikes/saves-agent/RESULTS.md)) | S | none |
| 3 | SV-6 (RUY-2206) | Design: the Saves app and `SlotPicker` | S | none |
| 4 | SV-3a (RUY-2207) | Format crate and agent: list, versions, retention | M | SV-1, SV-2 |
| 5 | SV-4a (RUY-2243, RUY-146, RUY-2244) | `ruya-saves` and `Saves1` (RUY-2243, built); `ruya-session` runs the agent: versions after a game (RUY-146, built); an uninstall with "Also delete saved data" removes them (RUY-2244, built) | M | SV-3a |
| 6 | SV-5 (RUY-2208) | `Platform1.SavesManage`: a door per id, reading and Keep | M | SV-4a |
| 7 | SV-9a (RUY-2209) | `SlotPicker` in RuyaKit | S | SV-6 |
| 8 | SV-7a (RUY-147) | The Saves app: Games, a game, older versions (RUY-147 rewritten) | M | SV-5, SV-9a |
| 9 | SV-3b (RUY-2210) | Agent: restore, delete, journal, recovery | M | SV-3a, RUY-2142 |
| 10 | SV-4b (RUY-2211) | Writing runs, the launch hold, the door's writing members | M | SV-3b, SV-5 |
| 11 | SV-7b (RUY-2212) | Restore, delete and Close app in the app | S | SV-7a, SV-4b |
| 12 | SV-18a (RUY-2213) | The fd rule and its opener in a shared crate | S | none |
| 13 | SV-18 (RUY-2214) | Slot pictures; the app joins the image | M | SV-18a, SV-4a, SV-7b |

### 9.1 The 13 tickets

Scope and acceptance criteria are in the tickets.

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
| O-4 | How many older versions | **5 per game, at most 10 GiB or 5 % of the disk per profile**, shared equally between its apps; copies the player keeps may pass it |
| O-5 | "Also delete saved data" at uninstall | **Removes the older versions too, for every profile.** The switch must do what it says |
| O-6 | Ludusavi's list of save places | **Not used.** Only Heroic and Lutris games would need it; its licence and data origin are unchecked |
