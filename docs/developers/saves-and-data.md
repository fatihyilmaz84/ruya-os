# Saves and data

A save game or a save state in ten lines of C, with two files to copy into your game, [`ruya-saves.c` and `ruya-saves.h`](../../sdk/README.md) (CC0, no dependency, no bus call; **experimental**):

```c
/* sample: sdk/examples/saves.c */
#include "ruya-saves.h"
/* ... */
    ruya_saves *saves = NULL;
    void *data = NULL;
    size_t len = 0;

    int err = ruya_saves_open(NULL, NULL, &saves); /* one game, no options */
    if (err < 0)
        return err;
    int loaded = ruya_saves_read(saves, RUYA_SAVE, "slot1", &data, &len); /* read before you write */
    if (loaded >= 0)
        free(data); /* after loading it */

    /* Later, when the player saves. After any other error there may be a save you did not load:
     * ask the player before you write over it. */
    if (loaded >= 0 || loaded == -ENOENT) {
        ruya_save_info info = {.kind = RUYA_SAVE, .slot = "slot1", .title = "Harbour gate",
                               .progress = "Chapter 3", .play_seconds = 4210};
        err = ruya_saves_write(saves, &info, bytes, size); /* whole or not at all; < 0: tell the player */
    } else {
        err = loaded;
    }
    ruya_saves_close(saves);
```

Before your game saves by itself, see [Do not save over what you could not load](#do-not-save-over-what-you-could-not-load).

For C#, in Unity or Godot, see [Engines](engines.md). A power cut in the middle of a write leaves the old save. [Save slots](#save-slots-with-ruya-saves-experimental) has the rest: states, pictures, the list for your load screen, the errors.

This page is where your game writes things, and what the console does with them. The short version: **use the XDG directories, save atomically, save and exit within 5 s of `SIGTERM` (Stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on, a console choice that may change), keep rebuildable stuff out of the saves.** Games that do this get safe updates and a clean uninstall, and later older versions and backup. Games that do not are still handled safely (see "If your app does not follow this").

*Checked against the console as of 2026-12-23. Items marked **planned** are not built yet.*

## The rule: everything is per profile

RuyaOS profiles are real Unix users. Your Flatpak is installed once for the whole console, but every profile that plays it gets its **own** data directory:

```
/var/home/ruya-p<N>/.var/app/<your-app-id>/     (the profile's home is private: mode 0700)
  data/      your $XDG_DATA_HOME   saves, save states, player profile, downloaded content
  config/    your $XDG_CONFIG_HOME settings
  cache/     your $XDG_CACHE_HOME  anything you can rebuild
```

Inside your sandbox you never need these paths: read the environment variables.

```sh
echo $XDG_DATA_HOME     # e.g. /home/ruya-p3/.var/app/org.example.Game/data
```

Use your toolkit's "user data directory" call (`QStandardPaths::AppDataLocation`, SDL's `SDL_GetPrefPath`, Godot's `user://`, Rust's `dirs::data_dir()`, Python's `platformdirs`): inside Flatpak they resolve to a folder **under** the directories above (`SDL_GetPrefPath(org, app)` returns `$XDG_DATA_HOME/<org>/<app>/`, which is inside `data/` and fine). Check where your engine's call really points; the test at the end of this page shows what your game wrote. Nobody else can read a profile's directory, not other profiles and not an administrator; only the console's own services can, to back it up or delete it.

## What goes where

| Kind | Put it in | Notes |
|---|---|---|
| Save games, battery saves | `$XDG_DATA_HOME/saves/` | One folder per slot, `saves/<game>/<slot>/`, when you use `ruya-saves` |
| Save states (emulators, snapshots) | `$XDG_DATA_HOME/states/` | The same: `states/<game>/<slot>/` |
| Screenshots you take | `$XDG_DATA_HOME/screenshots/` | |
| Player profile, stats, unlocks, downloaded content you cannot easily re-fetch | `$XDG_DATA_HOME/profile/` or your own subfolder | Counts as saves for backup |
| Settings (graphics, audio, controls) | `$XDG_CONFIG_HOME/` | Backed up with the saves |
| Shader caches, thumbnails, downloaded files you can fetch again, logs | `$XDG_CACHE_HOME/` | **Never backed up.** The console may delete it when space runs short |

The subfolder names `saves/`, `states/`, `screenshots/` and `profile/` are a convention, not a rule: following them lets the console list your saves and your states separately later. Emulators: point "saves" and "states" at those folders by default.

**Do not** write saves to `cache/`, to `/tmp`, next to the executable (`/app` is read-only), or to a host path. Do not ask for `--filesystem=home` or `--filesystem=host` to store saves: those permissions are shown to players as "High risk" and are not needed.

## Save slots with ruya-saves (experimental)

A **slot** is a place that holds one save and is written over: "Slot 1", "Autosave". The library keeps it as a folder with your bytes, whatever they are, and a small `slot.json` with what a player sees of it. Later the console's Saves app (**planned**) reads the same files, so your saves show there by name and picture with nothing more to do.

**Build it.** Copy the two files into your source tree and compile `ruya-saves.c` with your own files. It is C11 for Linux; the header works from C++. From Rust, compile it with the `cc` crate. [`samples/hello-game`](../../samples/hello-game/README.md) is a whole game with it.

**What a save says.** Only `slot` is required, in the form `[a-z0-9][a-z0-9._-]{0,31}`.

| Field | Rule |
|---|---|
| `title`, `progress` | One plain line, at most 80 and 120 characters: "Harbour gate", "Chapter 3". A line break, a control or invisible character, markup (`<b`) or a web address is refused with `-EINVAL`. When the player typed the title and the write says `-EINVAL`, write again without it: a name must not cost the save |
| `play_seconds` | Time played so far |
| `autosave` | 1 when the game saved by itself |
| `picture`, `picture_len` | A PNG of the moment, at most 1 MiB and 1280 x 720; 640 x 360 is enough. One that is no PNG or is too big is left out: the save is made and the call returns 1 |
| `compat` | The id of the layout of your bytes, `[A-Za-z0-9._+-]{1,64}`; required in a state, see below |
| `format_id` | A save only: `sram` when the bytes are a cartridge's raw battery memory and nothing else |

**When to write.** Call `ruya_saves_write` once when the player's save is complete, not for every block your engine writes: each call waits for the disk and replaces the previous save. A write is whole for one slot, not across slots. Keep what must change together in one slot; if you split one file into several slots, your loader must accept any mix of old and new ones.

**Taking over an existing save file.** When the slot does not exist (`-ENOENT`) and your old file does, read the old file once and write its bytes into the slot. Delete the old file only after `ruya_saves_write` returned 0 or 1.

**Several games in one app.** The first argument of `ruya_saves_open` is NULL for an app that is one game, else your own id for the game (`[a-z0-9][a-z0-9._-]{0,63}`), with its name in `options.game_title`. **An emulator** uses `ruya_saves_open_rom` with the SHA-1 of the ROM's record (`hashes.sha1`, see [ROMs](roms.md)): not the entry id, which changes when the player imports the ROM again, and not a hash you make yourself, which counts a copier header.

**Your load screen.** `ruya_saves_list` gives the slots, newest first, without reading their data. Show one with `fits` 0 dimmed, "Made by another version", and one with `damaged` 1 as damaged. `picture_path` is good until that slot is written again.

**Deleting.** `ruya_saves_remove` is final for a save made since your game started: the console keeps older versions only from after a run (the Saves app that shows them is **planned**). So ask the player first, with Cancel focused.

**Errors.** Every call returns a negative errno and then leaves the pointer it was to fill NULL.

| Answer | What happened | What to do |
|---|---|---|
| write `0`, `1` | The save is on the disk (`1`: without its picture) | Go on |
| write `-ENOSPC` | The disk is full; the old save is whole | Tell the player, offer to try again |
| write `-EBUSY` | Another thread or program is writing this slot | Try again |
| write `-EFBIG` | A save above 256 MiB, a state above 1 GiB, or a 101st slot of that kind | Fewer or smaller saves |
| read `-ENOTSUP` | Another version made it: a `compat` this build does not list, or a newer version of the format | Show it, do not load it. A write **would** replace it when only the `compat` does not fit; of a newer format the list gives no `compat` (`fits` 0, `damaged` 0) |
| write `-ENOTSUP` | The slot is of a newer version of the format; it is not written over | Use another slot |
| write `-EINVAL` | A text or a name the rules refuse, or a state without `compat`; nothing was written | Without the player's title, try again; else a mistake in your code |
| read `1` | The last save was damaged; this is the one before it | Load it and say so |
| read `-ENOENT` | No such slot | A new game |
| open `-EIO`, `-ENOMEM` | The data folder cannot be opened now; saves may be in it | As after a read that failed: ask before you write |
| open `-ENOENT` | No data folder: `$XDG_DATA_HOME` does not exist. On the console it always does | Tell the player that nothing can be saved |
| read `-EBADMSG` | Nothing whole is in the slot | Say so, and ask before you write there |
| `-ENOMEM` | No memory or no file handle is left; the save is as it was | Free some, try again |
| `-EIO` | The disk failed. After a write the new save may be there or the old one, whole either way | Tell the player |

**Threads.** A write waits for the disk, often tens of milliseconds, so make it from a worker thread. A `ruya_saves` never changes after it is opened: any thread may use it; call `ruya_saves_close` only after the last call in every thread has returned. On `SIGTERM` or `Stopping`, finish the write before you exit or answer `SaveDone` (with [`ruya-lifecycle`](fullscreen-and-lifecycle.md#quick-start-save-when-you-are-closed): before `ruya_lifecycle_saved`). A game that is frozen in the middle of a write is safe: nothing is visible before the last step.

**Testing off the console.** Set `XDG_DATA_HOME` to an empty folder that exists, and look at what is in it: `mkdir -p /tmp/my-saves && XDG_DATA_HOME=/tmp/my-saves ./my-game`. Outside Flatpak set `XDG_DATA_HOME` to your game's own folder, or two games share `saves/main`.

### Do not save over what you could not load

Start a new game by itself only after `-ENOENT`. After any other error from `ruya_saves_read`, or when your own game cannot parse the bytes it got, tell the player and write that slot only when they choose to: two writes replace both the save and the one before it. The same holds when `ruya_saves_open` fails with `-EIO` or `-ENOMEM`: the saves may be there, you did not see them. `game_load` and `game_save` in [`samples/hello-game/src/game.c`](../../samples/hello-game/src/game.c) do it, and [`ask-replace.c`](../../samples/common/ask-replace.c) shows such a question; draw your own. Put the focus on keeping the save, so that a press by reflex loses nothing, and do not offer to replace a slot of a newer format: the write would refuse. The question must not take a press from before it for an answer: a controller that has just been opened may report a button that is still held as a press.

### Save states

A **save** is progress in your own format, and every later version of your game reads it. A **state** is a memory image of one moment: only a build with the same layout can load it. So a state names its layout in `compat`, and a build says which ones it loads:

```c
/* sample: samples/chip8/src/main.c */
#define COMPAT "chip8-1"
/* ... */
    static const char *const accepts[] = {COMPAT, NULL};
    const ruya_saves_options options = {.accepts = accepts};
```

Use `<core>-<version of its state format>`, and raise it when that format changes. Another one is refused with `-ENOTSUP`, never handed to you; without `accepts` no state fits. The console cannot make a state of a running game, and it never loads or converts one: that is always your game's own work. Keep a real save beside your states, because a state ends with the build that made it.

### The slot format (experimental)

You may write the format without the library, from any language. The schema is [`api/saves/slot.schema.json`](../../api/saves/slot.schema.json), the exact rules and the order of the steps are in [the saves spec](../specs/08-saves.md), 2.2, and [`api/saves/cases/`](../../api/saves/cases/README.md) are the cases a reader must pass.

```
$XDG_DATA_HOME/saves/<game>/<slot>/      states/ for save states; <game> is main for an app that is one game
  slot.json                              names the last write and, when it was kept, the one before it
  data-<n>                               the bytes of write n
  picture-<n>.png                        its picture
```

```json
{
  "format": 1,
  "current": {
    "n": 2, "saved_at": 1766480400, "size": 14, "picture": false,
    "sha256": "58c0c0aff10559f98d8f4008e99c69cb3651fb13c7fbef707df3d79b1acb9ff8",
    "title": "Harbour gate", "progress": "Chapter 3", "play_seconds": 4210, "auto": false
  }
}
```

Two things to know. New bytes always go into a new `data-<n>`, and renaming `slot.json` over the old one is the only moment a save becomes the current one. And nothing else belongs in the folder: do not add files of your own to a slot.

**How much this is worth.** The library's test ends the process at every system call of a write, and checks against a model of a disk that keeps only what was `fsync`ed. It is not a test with a real plug: a drive that lies about its cache can still lose a file.

## Write saves atomically (without the library)

Engines with a save system of their own, and languages the library does not suit, can keep one file per save. A console loses power at any moment: a plug pulled, a power strip switched off. The filesystem is journaled, so it stays consistent, but your file can still be half written. Do this:

1. Write the new save to a temporary file **in the same directory**.
2. `fsync` it (flush file data to disk).
3. Keep the previous save as a `.bak` (rename it).
4. Rename the temporary file to the final name (a rename is atomic).
5. (Optional but good) `fsync` the directory.

Python:

```python
import os, tempfile

def save_atomic(path: str, data: bytes) -> None:
    folder = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".save-")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if os.path.exists(path):
            os.replace(path, path + ".bak")
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise
    dfd = os.open(folder, os.O_DIRECTORY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)
```

On load: if the save is missing or fails its checksum, fall back to the `.bak`. A checksum or version field at the start of your save makes that easy.

## Stopping: count on five seconds

When the player chooses Close app in Ruya Hub, or the console has to stop it (time limits: planned, T-211), the console asks your app to stop:

1. It sends `SIGTERM` to every process of your app (the unit and the sandbox's scope).
2. It waits up to **30 seconds** (RUY-736; it was 5 seconds). After **5 seconds** the closing screen offers the player **Force quit**, which sends `SIGKILL` at once.
3. It sends `SIGKILL` (no chance to save).

**The short way is `ruya-lifecycle`** ([quick start](fullscreen-and-lifecycle.md#quick-start-save-when-you-are-closed)): one call per frame tells you that you must stop, before the `SIGTERM` when your game may be told, and one call says that you have saved. By hand: handle `SIGTERM` like "quit now": write the pending save (atomically, as above), then exit. SDL turns it into a normal quit event (`SDL_EVENT_QUIT`); Qt and Godot do not (Godot 4.8 ends at once, see [Engines](engines.md#the-calls)). Check what yours does. After a stop the console reports the app as having quit, whatever its exit status; only an app that is still running after the 30 seconds, or that the player force quits, is reported as killed (and may lose an unfinished save). Exit status `0` is still the right thing to return. A Windows game in a `.play` package gets no such time: Wine ends it at the signal, so it must save while it is played ([What the launcher guarantees](play-packages.md#what-the-launcher-guarantees)).

Python:

```python
import signal, sys

def on_term(signum, frame):
    save_game_state()     # your function, atomic
    sys.exit(0)

signal.signal(signal.SIGTERM, on_term)
```

Do not wait for the player to confirm a dialog on shutdown: nobody is there to press it.

Known about the Flatpak sandbox: `SIGTERM` sent to all processes of a running sandbox at once (what stopping the scope does) was tried three times in a Fedora 44 WSL distribution with the sample game, and it saved each time. `flatpak kill <app-id>` is a hard kill with no signal for your handler: use it to test a power cut, not a stop. [Full screen and lifecycle](fullscreen-and-lifecycle.md) has the details, and `scripts/vm-sample-check.sh` runs the real stop through the console's session service.

## Suspend and resume

Apps survive suspend (the console does not stop them): they are frozen right before the sleep and stay frozen after the wake until the player resumes them from Ruya Hub *(experimental, ADR-051; see [Full screen and lifecycle](fullscreen-and-lifecycle.md#suspend-profile-switch-and-sleep))*. Nothing special is needed; do not rely on wall-clock time continuing smoothly across a resume.

## What the console does with your data

- **Updates** never touch it. The OS can be updated or rolled back without losing a save.
- **Uninstall** keeps it by default: the Store's uninstall has an "Also delete my data" switch that starts off, so reinstalling finds the player's progress again. Deleting the data is an explicit choice, and removes only your app's directory and the older versions the console kept of it (of every profile; the "Keep saves?" wording and a per-profile choice are **planned**, T-215).
- **Deleting a profile** removes that profile's whole home, including your data in it.
- **Older versions** ([the saves spec](../specs/08-saves.md)): after your app has ended, the console keeps a version of its changed saves by itself, and the last few of them. Of an app with slots only the slots count, each game by itself: its saves and states together up to 256 MiB, above that its saves alone; a game that has nothing but states, and more than 256 MiB of them, gets no version. When the player uninstalls your app with "Also delete saved data", the versions go too. Of any other app everything in `data/` and `config/` counts. Above 1 GiB no version is made, nor while space is short.
- **A Saves app** (**planned**): it will show your slots by name and picture, and the older versions.
- **Backup and restore to a USB drive** (**planned**, RUY-75): the console will copy `data/` and `config/` of your app (never `cache/`) for a profile into a `.tar.zst` archive with a `manifest.json` (app id, app version, profile name, time, sizes, SHA-256) on the player's drive, and restore it later; it restores only into an installed app and keeps the previous data aside first.
- **Cloud saves:** not provided by the console. If your game has its own cloud sync, it works over the normal network permission.

## If your app does not follow this

Many games and emulators write wherever they like inside their own data directory. That is fine: the console treats **all of `data/` and `config/`** as your saves for backup, and `cache/` as disposable. What goes wrong is writing saves into `cache/` (they can be cleared when space is short and are never backed up) or outside your data directory (they are not backed up and are not kept per profile). Check where your game really writes: play for a minute, save, then look at what changed in the last five minutes:

```sh
flatpak run --command=sh org.example.Game
# inside the sandbox:
find $XDG_DATA_HOME $XDG_CONFIG_HOME $XDG_CACHE_HOME -type f -mmin -5
```

**Planned:** a file in your app, `/app/share/ruya/saves.json`, to name your saves when your layout is unusual ([the saves spec](../specs/08-saves.md), 2.6). Until it exists, the whole of `data/` and `config/` is used.

## Checklist before you publish

- [ ] Saves are under `$XDG_DATA_HOME` (not cache, not `/tmp`, not a host path).
- [ ] Saves are written with `ruya-saves`, or atomically with the previous one kept as `.bak`.
- [ ] A save that cannot be written tells the player; a damaged one falls back to the one before it; one that cannot be loaded is not written over unless the player says so.
- [ ] `SIGTERM` writes any pending save and exits (status `0`) well within 5 seconds (the player can Force quit from 5 s on; the service's `SIGKILL` comes after up to 30 s).
- [ ] Rebuildable data is in `$XDG_CACHE_HOME`.
- [ ] No `--filesystem=home` or `--filesystem=host` in the Flatpak manifest.
- [ ] You tested pulling the plug: kill the app with `SIGKILL` during a save (`flatpak kill <your-app-id>`, a hard kill) and check the next start loads the previous good save.

## Sources

Checked on 2026-12-23 against: `sdk/` (`make test`), `samples/hello-game/` and `samples/chip8/` (their tests), `api/saves/slot.schema.json`, [`08-saves.md`](../specs/08-saves.md) sections 1 and 2 and ADR-066. On 2026-11-06 against: `docs/specs/03-services-and-apps.md` sections 4.1, 4.4, 4.5a, 5 (Saves); `services/ruya-session/src/session.rs` (`STOP_GRACE`, `exit_reason`) and `systemd.rs` (stop and kill); `services/ruya-store` (`Uninstall` with `delete_data`); `shell/qml/AppDetailPage.qml` ("Also delete my data", off on open); `services/ruya-profiles` (homes in `/var/home`, mode 0700); SIGTERM and `flatpak kill` tried on the built sample Flatpak in WSL (Flatpak 1.18.4); `docs/tasks/T-215-save-backup-and-keep-data.md` (planned backup, restore, "Keep saves?").
