# ROMs: the ROM door

The console keeps one ROM collection for every profile (ADR-048): the player imports games from a USB drive once, and every emulator or recomp they allow reads them from there. Your app never sees the collection's folders. It asks the player through `org.ruyaos.Platform1.Roms` (*experimental*, Since 0; `api/dbus/org.ruyaos.Platform1.xml`), and gets each ROM it was given as read-only file descriptors. Everything here may still change before the first release ([The public surface](api-surface.md)).

## Quick start

`ruya-roms` (C, CC0, *experimental*) does what an emulator or a port needs of this page: it asks for a ROM, lists them, opens one and gives it a path. Box art is not in it. Copy `ruya-roms.c`, `ruya-roms.h`, `ruya-bus.c` and `ruya-bus.h` from [`sdk/`](../../sdk/README.md) into your program and compile them with it (`-pthread`; there is nothing to link, it loads libsystemd by itself), or link `libruya` (a plugin that carries it stays in memory after it is unloaded, because of the library's thread). Your app carries the library; the console does not provide it (ADR-072). In your Flatpak manifest: `--system-talk-name=org.ruyaos.Platform1`. For an emulator also this entry inside `<custom>` of its metainfo, with the systems it plays, so that the console offers it in "Play with" and starts it with a ROM ([AppStream metadata](appstream-metadata.md)): `<value key="x-ruya-systems">snes</value>`.

This is a whole program ([`sdk/examples/roms.c`](../../sdk/examples/roms.c)); compile it as C, also when the rest of your program is C++. For a program of your own keep `play()` and call it as `play(argc > 1 ? argv[1] : NULL)`. A program with a window does not wait in a loop: it calls `ruya_roms_poll(ask)` from its frame loop, and `ruya_roms_ask_free(ask)` when it quits.

```c
/* sample: sdk/examples/roms.c (whole) */
#include <stdio.h>
#include <string.h>

#include "ruya-roms.h"

static int play(const char *file)
{
    ruya_roms_ask *ask = NULL;
    ruya_rom *rom = NULL;
    const char *path = NULL;

    int r = file ? ruya_roms_from_path(file, &ask) : ruya_roms_started_or_pick("snes", &ask);
    while (r == 0)
        r = ruya_roms_wait(ask, 16); /* a game with a window: draw "Loading" and call ruya_roms_poll(ask) */
    if (r > 0)
        r = ruya_roms_take(ask, &rom);
    ruya_roms_ask_free(ask);

    if (r == 0)
        r = ruya_roms_path(rom, &path);
    if (r == 0)
        printf("example: play %s\n", path); /* core_load(path), and core_unload() before the close */
    else
        printf("example: no ROM (%s)\n", strerror(-r)); /* your start page; ask again only when a button is pressed */
    ruya_roms_close(rom);
    return r;
}

int main(int argc, char **argv)
{
    return play(argc > 1 ? argv[1] : NULL) < 0;
}
```

It is an emulator: the ROM the player started it with, or else the console's picker; and a file named on the command line for a PC or a `.play` port's `${rom}`. On a PC without a file it ends with `-ENOSYS`, as there is no console to ask: to see the picker's side there, run it with the [developer mock](testing-and-debugging.md#testing-the-platform-api-off-the-console). For C#, in Unity or Godot, see [Engines](engines.md). The [header](../../sdk/ruya-roms.h) describes every call.

| You are writing | Call |
|---|---|
| an emulator without a list of its own | `ruya_roms_started_or_pick("snes", &ask)` at the start, `ruya_roms_pick("snes", &ask)` for a button "Choose a game" |
| an emulator with a start page | show the page at once and poll `ruya_roms_started(NULL, &ask)` beside it; it can take 8 seconds to know that there was none |
| an emulator that shows the player's games | `ruya_roms_list("snes", 0, &ask)`; after `-EACCES` the same with `1`, only when the player presses a button; then `ruya_roms_take_list(ask, &list, &count)`, `ruya_roms_open(&list[i], &ask2)` for the one the player chooses, and `ruya_roms_list_free(list, count)`. Free every ask too: `ask` after `ruya_roms_take_list`, `ask2` after `ruya_roms_take` |
| a port or a recomp of one game | `ruya_roms_hash("n64", sha1s, count, &ask)` with every dump you can use, each hash without a copier header ([Which hash to list](play-packages.md#which-hash-to-list)); of several copies, one whose drive is connected goes first |

- **Never stop your frame loop for the console.** An ask only starts here; poll it once per frame. A question to the player can take 10 minutes. Show "Loading", never "answer the question": there may be none on the screen. Freeing the ask closes the console's card.
- **Close the ROM as soon as you are done.** An emulator that has read a cartridge into memory closes it at once: an open ROM blocks the player's Eject. After the close its path is gone.
- **Give your core the path as it is**, never `realpath` it, and write no save beside it. Name a save by `info->sha1` (`ruya_saves_open_rom`), never by `info->id`. A ROM from a path has no `sha1`: a port of one game uses `ruya_saves_open(NULL, ...)`, an emulator an id of its own made from the content, as [`samples/chip8`](../../samples/chip8/README.md) does.
- `RUYA_DEBUG=1` prints each call to the console and its answer to stderr.

| Error | What it means for the player | The door's word |
|---|---|---|
| `-ENOSYS` | not on RuyaOS, or on one without the ROM door, or the manifest lacks the permission: offer your own way to open a file, and do not ask again by yourself | no service, or it does not know the call |
| `-ECANCELED` | no ROM was given; not always the player's no, so never store it and never ask again by yourself | `cancelled` |
| `-ENOENT` | the app was started without a ROM, or this ROM is gone | `not-found` |
| `-ENODEV` | its drive is not connected, or no longer has it: offer a button "Try again". Keep the ask until then: when the player presses it, call `ruya_roms_open(ruya_roms_ask_info(ask), &again)`, then `ruya_roms_ask_free(ask)`; never retry by yourself. The info's `title` is for your sentence and can be NULL ("this game") ([Games on a drive](#games-on-a-drive)) | `unavailable` |
| `-EACCES` | no permission for this now, or another player is signed in | `not-allowed` |
| `-EPERM` | the console does not see a sandboxed app of a signed-in player | `not-an-app` |
| `-EBUSY` | one of your questions is open already, or the console stayed busy (the library asks again for 15 seconds first) | `busy`, `rate-limited` |
| `-EMFILE` | your program has too many files open | |
| `-EINVAL` | an argument the call does not take | `invalid-argument` |
| `-EIO` | the console or the disk failed | `failed`, any other |

The rest of this page is the door itself: what the library does for you, and what you need for another language or D-Bus library.

## What your app needs

- The one bus permission every console app uses: `--system-talk-name=org.ruyaos.Platform1` in your manifest's `finish-args`. No `--filesystem` entry: a ROM never comes to you as a path in the collection. A `.play` package has no `finish-args`: it gets this one line from `requires.rom` in its `play.json` (*experimental*, [Ports that need the player's ROM](play-packages.md#ports-that-need-the-players-rom)). A `.play` port can also leave the door to the console: with `${rom}` in its command, the launcher asks the door for it (with the port's own identity, this page's calls and card) and hands it the ROM as a path.
- Your profile must be the signed-in one. Your app is identified from its connection (its sandbox's app id and instance), never from an argument.
- The player's answer. What they allow is stored per profile as the `rom.<sha1>`, `roms.<system>` and `roms.all` permissions ([Permissions and sandbox](permissions-and-sandbox.md#the-consoles-own-permissions-per-profile)); "Only this time" lasts until your app's instance ends. A stored answer holds for updates by the same maker; an unsigned app is asked about again after every new build ([An answer is for your app](permissions-and-sandbox.md#the-consoles-own-permissions-per-profile)), so handle `not-allowed` from a call that worked before by asking again.

The sample [`samples/rom-reader`](../../samples/rom-reader/README.md) (C, CC0) asks for one ROM with `ruya-roms`, reads every file through its fd, prints each file's name, size and SHA-1, shows the folder an emulator core opens, and gets the cover with sd-bus code of its own. The sample [`samples/chip8`](../../samples/chip8/README.md) (C, SDL3, CC0) is an emulator that plays what it gets: a tiny CHIP-8 machine whose ROM is one file, so it reads it whole and closes it, plays it with a controller, keeps a save state per ROM, named by the record's SHA-1 ([Saves and data](saves-and-data.md#save-slots-with-ruya-saves-experimental)), and saves when the console closes it (`ruya-lifecycle`); it has no bus code of its own. CHIP-8 is the system `chip8` (`.ch8`) of the console's `systems.toml`; the sample's test ROM is text in its folder and is never in the console's image.

## Asking for ROMs

- `org.ruyaos.Platform1.Roms.RequestRomAccess` `(scope s, args a{sv}) -> (status s, request s)` asks the player. `scope` and its `args`:

  | `scope` | `args` | The player is asked for |
  |---|---|---|
  | `pick` | `system` s (required), `several` b (default false) | one ROM of that system from the shell's picker, or up to 256 with `several`; no picker when the request waited for the launch record and got a ROM of that system ([below](#the-wait-for-the-launch-record)) |
  | `hash` | `system` s, `sha1s` as (1 to 16 distinct SHA-1s, 40 lowercase hex digits each) | the entries whose record hash (`hashes.sha1`, see below) is one of yours; only the ROM the player started your app with when that one fits, and then nobody is asked ([below](#the-wait-for-the-launch-record)) |
  | `system` | `system` s | every ROM of that system, now and later |
  | `all` | none | the whole collection |

  `system` is an id of the console's system list (`/usr/share/ruyaos/systems.toml`, such as `nes`, `snes`, `psx`). Any other key, a missing one or another type is `invalid-argument`, and so is an `args` dict of more than 2 keys, a key of more than 16 bytes, a string (or an array element) of more than 64 bytes or an array of more than 16 elements. The answer only says whether the request was opened: `ok` and a request id (32 lowercase hex digits, opaque). One request per instance at a time.
- `org.ruyaos.Platform1.Roms.RomAccessResponse` `(request s, status s, roms as)` is the outcome, sent to your instance's connections alone and always after `RequestRomAccess` answered the id. Set up the signal match **before** you call. `ok`: access is granted; for `pick` and `hash`, `roms` holds the ids this request answers with; for `system` and `all` it is empty and `ListRoms` lists them. Anything else leaves `roms` empty.
- `org.ruyaos.Platform1.Roms.CancelRomAccess` `(request s) -> (status s)` ends your own open request; it ends as `cancelled`, and the shell closes its card. Once your profile left the active seat there is nothing left to tidy up: the console has closed your request already, so `CancelRomAccess` of it answers `not-allowed`.

For `hash`, `system` and `all` the player's stored choices are read first: a stored Don't allow ends the request as `cancelled` at once (for a `hash`, see the rules below), a stored Always grants it without asking, and an unset choice asks. `pick` reads no stored choice and opens the picker, with the one exception below.

For a `hash` (ADR-048 A39):

- An Always for at least one of them, for the system or for the whole collection is enough. The request ends as `ok` with the matching entries an Always covers, or only the one the player started your app with ([below](#the-wait-for-the-launch-record)). So name every dump you can use: the player who allowed their copy is not asked again.
- A match that no stored Always covers is not in the answer, and nothing tells you it exists. If your app needs two different games, ask for each in a request of its own, with all the dumps of that game and none of the other's.
- A Don't allow stops that ROM only, also when the system or the whole collection is allowed: another one you name still comes if an Always covers it.
- When none of the allowed ones is in the collection, a Don't allow for any of your `sha1s` ends the request as `cancelled`, without asking. Without one the player is asked as for an unset choice.
- A Don't allow on the card stands for all the `sha1s` that request named and that had no choice of their own, until the player changes it in Settings > Privacy > App permissions: asking for each one alone ends as `cancelled` too, and so does a dump the player imports later.

### The wait for the launch record

**The answer to a `hash` or `pick`, and its card, can come up to 8 seconds after your request.** When the player starts your app from a ROM's tile, your app may ask before the console has told the door which ROM that was. So every `hash` request, also one a stored Always allows, unless the player refused every one of its `sha1s`, and every `pick` first waits for that word, at most 8 s from your instance's first call, and then for that ROM's lookup, normally at once (ADR-048 A24 and A32, RUY-1994, RUY-2110, RUY-2122). The 8 s are for the console's word, not for the lookup: a console whose collection answers slowly makes you wait longer, never hands you other copies. Nothing is granted while it waits. If the player started your app with a ROM that fits the request (its system and one of your `sha1s`; for `pick` its system), the request ends as `ok` with **that one id** and no card or picker, also for a `pick` with `several`, and also when a stored Always would allow more of your `sha1s`: the copy the player chose is the only one this request gives. (If the player chose Don't allow for that very ROM, a `hash` ends as `cancelled`; a Don't allow for another of your `sha1s` changes nothing here.) Otherwise the request goes on as soon as the record is there, by the player's stored choices. An app the console did not start gets no record: it waits the full 8 s from its first call, for a stored Always too. Off the console the mock does the same, and `$mock launch` is the console's start ([Testing and debugging](testing-and-debugging.md#testing-the-platform-api-off-the-console)).

A `hash` made **after** the record came is answered the same way, without the wait. A `pick` made after it opens the picker as usual. So:

- Call `ListRoms("held")` first, and ask only when it holds nothing that fits.
- If your app names several `sha1s`, check which ids came back: a request for two different ROMs can end as `ok` with one id, the started one or the only one the player allowed. Ask again for the other, naming only that game's `sha1`s.
- If your app wants another copy than the one the player started, or a second, different ROM, name only the `sha1`s of that copy or that game in a `hash`: the started ROM does not fit them, so the player's choices decide. Or call `pick` once `ListRoms("held")` has the first ROM: the record is there then, so the picker opens.

While it waits the request is open: another one answers `busy`, `CancelRomAccess` ends it, and its 600 s run. `RequestRomAccess` itself replies at once; the answer comes within 600 s, so give your own timeout for it a little more (`ruya-roms` waits 660 s). `system` and `all` never wait: a ROM the player started is no answer for a library.

Keep drawing a loading screen meanwhile. Do not tell the player to answer a card: none may come.

### How a request ends

A request ends as `cancelled` after 600 s, when your instance ends, or when your profile is no longer the active one (another player signs in or the console locks: your app is frozen and its request is not kept for later; ask again when the player is back). After three requests of your instance were cancelled or denied by the player (or by root answering for the console, which counts the same for now), every further request of it ends as `cancelled` at once until the instance ends (`RequestRomAccess` itself still answers `ok` with a request id: the `cancelled` comes as its `RomAccessResponse`): ask when the player wants a game, not in a loop. The ends the console gives itself (the 600 s, a profile switch, a lock) and your own `CancelRomAccess` never count toward those three. A `cancelled` that arrives as your app resumes after a switch or a lock is not the player's refusal: do not store it as one, and ask again when the player wants a game.

## What your app can and cannot learn (the probe rule)

The door tells your app nothing about the player's collection that the player did not give it (ADR-048 A11 point 1), but for one thing a refusal shows (the second point):

- `RequestRomAccess` answers at once only for reasons that do not depend on the collection. Whether a ROM of that system or hash exists never changes its answer.
- `RomAccessResponse` has three statuses only. `cancelled` covers every no: the player cancelled or chose Don't allow, a stored no, nothing matched and the player imported nothing, your instance's earlier refusals, your own `CancelRomAccess`, the instance ended, the time ran out, or your profile left the active seat (a profile switch or a lock). The door does not say which, and it never says which of several `sha1s` the collection has. One thing can be told from a later request that ends at once without a card: the player chose Don't allow, and the console offers that only when the collection had at least one of the ROMs the refused request named. Treat it as "no ROM". You may ask again when the player asks for it, but after a Don't allow no card comes: tell the player they can change the choice in Settings > Privacy > App permissions. If your profile left, asking again answers `not-allowed` until it is back.
- `ListRoms` and `OpenRom` outside a grant answer `not-allowed`, whether or not the system has entries or the id exists; so does `OpenRomArt` when your instance has no ROM grant at all, and otherwise it leaves out what you may not see exactly as it leaves out an id that does not exist or has no cover. `not-found` is only for an id your instance holds whose entry the player has since deleted. An entry the console keeps but that no app can list (one the player has not given a system yet) answers like an id that does not exist, also with `roms.all`.

## Listing and opening

- `org.ruyaos.Platform1.Roms.ListRoms` `(scope s, offset u, limit u) -> (status s, roms aa{sv})` lists what you may open, ordered by system, then title, then id: `held` (what your instance holds this time: a pick, a hash match, the ROM it was started with), a system id (with `roms.<system>` or `roms.all` allowed) or `all` (with `roms.all` allowed). `offset` skips that many; at most `limit` come back, capped at 500; a page past the end is `ok` and empty. Each record (a{sv}) has these keys:

  | Key | Type | What it is |
  |---|---|---|
  | `id` | s | the entry id (32 lowercase hex); what `OpenRom` takes |
  | `title` | s | the display title |
  | `system` | s | its system id |
  | `region` | s | the region, as the identification database names it; absent when unknown |
  | `hashes` | a{ss} | the **primary** member's hashes: `sha1` always, `crc32` and `md5` when known, lowercase hex, of the dump: for a system with a copier header (a SNES `.smc` of 512 B over a multiple of 1024; also NES, Famicom Disk System, Atari 7800 and Lynx headers, [sizes](play-packages.md)) the bytes after the header, as No-Intro lists them. The primary is the file itself; for a cue or gdi set the whole file of its largest data track (in a cue that keeps every track in one `.bin`, that whole `.bin`; the first on a tie; for a gdi usually track 3; its first track's file when it has no data track), the one track libretro's Redump list gives; for an m3u set its first disc's primary. This is the hash `hash` requests and the `rom.<sha1>` permission match. |
  | `header` | u | the bytes before the dump in the primary file (a copier header), 0 when none and always 0 for a set. OpenRom's fd starts at the file's first byte: skip this many to read the dump (experimental, like the rest of `Roms`) |
  | `members` | a(sta{ss}) | every member file, in `OpenRom`'s order: (name, size in bytes, its hashes). `size` is always the whole file's. A single file's hashes are the record's, of its dump; a set member's are of its whole file |
  | `discs` | u | how many discs the entry is: an m3u set's discs, 1 for anything else (see [Sets](#sets-multi-disc-and-multi-track-games)) |
  | `available` | b | the entry can be opened now; always true for the console's own collection, false for a game on a drive that is not connected or no longer has it ([Games on a drive](#games-on-a-drive)) |
  | `identified` | b | the entry matched a row of its system's identification table; `false`: the title is the file's stem and `region` is absent (experimental, like the rest of `Roms`) |
  | `art` | s | the version token of the entry's box art (1 to 16 characters of `[0-9a-z]`), `""` when it has none. A new token means new art: drop a cover you cached under the old one. The art itself comes from `OpenRomArt` (experimental, like the rest of `Roms`) |

  The record is experimental and may gain keys: ignore a key you do not know.

- `org.ruyaos.Platform1.Roms.OpenRom` `(id s, max_fds u) -> (status s, members a(sh))` gives one read-only fd per member, each with its file name, in the record's `members` order. A multi-disc or multi-track set is one entry and always comes whole, in one reply: at most **128 members** (a 99-track disc and its cue fit). `max_fds` is the most fds your connection takes in one message ([below](#how-many-fds-your-connection-takes)); a set with more members is `too-many-fds` and no fd, never a part of the set. The console keeps no fd after its reply. **Your fds stay valid until you close them**, also when the player takes the permission back while you play; the next `OpenRom` of that entry is then `not-allowed`. One `OpenRom` per instance at a time (`busy`), and the console holds at most 512 fds in flight for every app together (`rate-limited`: try again shortly).
- `org.ruyaos.Platform1.Roms.OpenRomArt` `(ids as) -> (status s, art a(ssh))` gives the box art of 1 to 32 entries (*experimental*). `ok` carries one record per cover: the entry's id, its art token and one read-only fd of a WebP image; any other status carries an empty array. The records follow the order of your ids and an id you name twice comes once, but **match them by id**: an entry you may not see (`OpenRom`'s grant rules), one that is gone, one without a cover and one whose file did not open are left out, and you are not told which it was. With nothing left the answer is `ok` and empty.
  - **Tokens.** The token in the answer names exactly the picture you got. It is newer than the one in your record when the cover changed since you read it, so cache the picture under the token that came with it. Ask only for entries whose `art` is not `""` and whose token you have not cached. Ask again for an id that was left out only when its record has another token, when your grants changed (`HeldChanged`, an `ok` `RomAccessResponse`), or when the player opens the page that shows it anew: a cover that failed once may be there the next time. **`Roms` sends no signal when a cover arrives or changes**: read `ListRoms` again when you show the collection anew (a page of 500 is one call).
  - **Limits.** A call takes one token of your instance's call budget (a burst of 10, then 2 a second, shared with `OpenRom` and every other call) however many ids it has: ask for the covers on screen in one call, and leave some of the budget, or the next `OpenRom` is `rate-limited`. One art call per instance at a time (`busy`); your `OpenRom` is counted apart, so neither waits for the other. Covers hold at most 128 of the console's 512 fds in flight, for every app together, and a call that does not fit whole is `rate-limited`, never answered in part. After `busy` or `rate-limited` ask again after a pause: neither means that there is no cover.
  - **At most 16 covers a call with libdbus or QtDBus**, unless your app raised the limit of its connection ([below](#how-many-fds-your-connection-takes)). This call has no `max_fds`: a reply with more fds than your connection takes cuts it off the bus.
  - Your fds stay valid until you close them, also when the cover is replaced later. Close each one as soon as you have read it: open fds count against your own process's limit.

### Games on a drive

A game can live on a drive that the player unplugs (*experimental*). It stays in the list, with `available` `false`, and `OpenRom` of it answers `unavailable` with no fd, whichever grant you have for it.

- **What `unavailable` means:** the drive is not connected, or it no longer has the game. The console does not say which, nor which drive it is, so do not promise the player that plugging a drive in helps. Say for example: "This game is on a drive that is not connected, or the drive no longer has it." Without a grant the answer is `not-allowed`, as for any id. A file whose size changed or that breaks the file rule (a link, say) is `failed`.
- **What `ok` promises:** each file has the size the record says and passes the file rule. For a game on a drive the record's hashes are from when it was filed and are not checked again: hash the bytes yourself when it matters.
- **A `pick` or `hash` answer `ok` does not promise that the game can be opened now,** and neither does `available` `true`: that is what the console knew at its last look at the drive. Handle `unavailable` from every `OpenRom`.
- **No signal tells you that `available` changed.** Read `ListRoms` again when you show your list, on `Resume` ([Lifecycle events](fullscreen-and-lifecycle.md#lifecycle-events-experimental)), after an `unavailable` and on the player's own Retry: offer one, because no `Resume` comes when the drive returns. Do not poll, and do not wait for `HeldChanged`: what you hold did not change.
- **After a pull** reads of your fds may fail, and data already cached may still read. Do not `mmap` a ROM on a drive, or expect `SIGBUS`. Close the fds as soon as you are done: an open fd blocks Eject. Old fds never work again, also when the drive is back: call `OpenRom` again.
- **What the player sees at a pull** (*experimental*, RUY-2297): with a game of the drive open in your app the console shows a card, "SANDISK was unplugged", over it, or over Home when your app is behind it. Your app runs on, neither frozen nor closed, and its pads are held in neutral while the card is up, so keep it able to save without the drive. The card offers "Close game", a normal stop; for its first second it takes no press, as that may have been meant for your app. When the player ejects the drive in Settings instead, the console asks to close your app first.
- Keep the game in your list and show that it cannot be opened now: the grant and the entry id stay.
- **Off the console** the mock's [`SetDriveLocation`](testing-and-debugging.md#testing-the-platform-api-off-the-console) puts an entry on a drive and takes it away. The mock does not end fds that are open, so it cannot show what a pull does to them.

An fd that arrives in a message belongs to the message: duplicate it, with close-on-exec (`F_DUPFD_CLOEXEC`), before you let the message go. Check what arrives before you use it as a file name or open it: `read_rom()` in [`sdk/ruya-roms.c`](../../sdk/ruya-roms.c) refuses a name that is not a plain one and an fd that is not a regular file.

Read a member from its fd with `pread` or `read`. The record's hashes are of the bytes from its `header` on (0 for a set and for most files).

The covers come in one call for up to 32 entries. `ruya-roms` has no covers, so the sample does it by hand, and reads each fd before it lets the message go (duplicate the ones you keep, as above):

```c
/* sample: samples/rom-reader/src/rom-reader.c */
        r = sd_bus_message_open_container(call, 'a', "s");
        r = sd_bus_message_append(call, "s", ids[i]);
    /* ... */
        r = sd_bus_message_enter_container(reply, 'a', "(ssh)");
    while (r >= 0 && (r = sd_bus_message_read(reply, "(ssh)", &id, &token, &fd)) > 0) {
```

### How many fds your connection takes

*Experimental.* The D-Bus library of your app decides how many fds it takes in one message, and the console cannot see which one you use. So you say it, as `max_fds` of `OpenRom` (0 is `invalid-argument`, a number above 128 is as good as 128). It is an unsigned 32-bit number (`u`): in QtDBus pass a `quint32` or `16u`, never a plain `int`, which gives a D-Bus error and no status. **If you do not know your library, pass 16**: dbus-python and other bindings are built on libdbus.

| Your library | `max_fds` |
|---|---|
| sd-bus, GDBus, zbus | 128: they have no limit of their own. `ruya-roms` uses sd-bus and passes 128 |
| libdbus, QtDBus, as they come | 16. A set of more than 16 files (a disc image with many tracks) is then `too-many-fds`. The record's `members` in `ListRoms` has the count beforehand |
| libdbus, QtDBus, after your app raised the limit (one line, below) | 128 |

With libdbus, on the connection that calls `OpenRom`, before the call:

```c
/* sample: samples/rom-reader/tests/bus-libdbus.c */
    dbus_connection_set_max_message_unix_fds(connection, 128);
```

QtDBus reads its messages with libdbus, so it is the same line on the connection inside, for `const QDBusConnection &bus` (include `dbus/dbus.h` and link with libdbus, `dbus-1`). This one is from `samples/rom-reader/tests/bus-qtdbus.cpp`:

```cpp
dbus_connection_set_max_message_unix_fds(static_cast<DBusConnection *>(bus.internalPointer()), 128);
```

**`too-many-fds` is your app's limit, and yours to fix**, not the player's: raise the limit, pass 128, and the status cannot happen, because no set has more than 128 files. An app that does not raise it tells the player, for example: "This game has more files than this app can open."

**Never pass 128 on libdbus or QtDBus without that line.** The reply to a larger set then disconnects your app from the bus: with libdbus this call and every later one fails, and a blocking QtDBus call never returns, whatever its timeout. The sample's `make test-libraries` runs both libraries against a cue with 20 tracks.

When you test on a private bus of `dbus-daemon`, that bus has a limit of its own, 16 fds in one message: give it the console's with `<limit name="max_message_unix_fds">` (`samples/rom-reader/tests/bus.conf`).

### Box art and privacy

The console looks covers up online, and a picture of the running game (or of its title screen) for its own pages (planned), by game name, only for games it identified, and only while artwork is on (the ROM Manager's artwork setting; ADR-048 A14). What leaves the console for one picture is the libretro name of the game's system, the kind of picture (box art, in-game picture or title screen) and the game's title as the identification database spells it, in the address it asks `raw.githubusercontent.com` for, with the console's IP address: never a file name, a hash or anything else about the player's files. Your app gets the covers only. A cover may never come (the console is offline, the game is not found, artwork is off, the cover store is full): its `art` then stays `""`. A cover can also go: an admin may delete all downloaded artwork (the manager door's [`DeleteArtwork`](rom-manager-door.md#the-members); the ROM Manager's button for it is planned), and every `art` is `""` until the console fetches the covers again (with artwork on). A picture you cached under a token is then stale: drop it when ListRoms no longer names that token. Your app never fetches art itself and needs no network permission for it.

## Statuses

Every status is a stable string ([`org.ruyaos.Platform1.xml`](../../api/dbus/org.ruyaos.Platform1.xml) lists them all). By call:

| Call | Statuses |
|---|---|
| `RequestRomAccess` | `ok`, `not-an-app` (not a sandboxed app of a signed-up profile), `invalid-argument`, `not-allowed` (your profile is not the signed-in one), `busy` (your instance has a request open), `rate-limited`, `failed` |
| `RomAccessResponse` | `ok`, `cancelled`, `failed` (an internal error, or your instance holds as many ROMs as it may this time: 256) |
| `CancelRomAccess` | `ok`, `not-an-app`, `invalid-argument`, `not-allowed` (not your instance's open request, unknown or another's alike), `rate-limited`, `failed` |
| `ListRoms` | `ok`, `not-an-app`, `invalid-argument`, `not-allowed`, `rate-limited`, `failed` |
| `OpenRom` | `ok`, `not-an-app`, `invalid-argument`, `not-allowed`, `not-found`, `too-many-fds` (the set has more members than your `max_fds`; no fd came; [your app's limit, yours to fix](#how-many-fds-your-connection-takes)), `unavailable` (you may open it, but its drive is not connected or no longer has it; [Games on a drive](#games-on-a-drive)), `busy`, `rate-limited`, `failed`; the caller is identified (and its rate bucket counted) before the id is checked, so a non-app is `not-an-app` whatever the id |
| `OpenRomArt` | `ok` (the covers there are, perhaps none), `not-an-app`, `invalid-argument` (no id, more than 32, or one that is no entry id), `not-allowed` (your instance has no ROM grant), `busy` (it has an art call in flight), `rate-limited`, `failed`; none but `ok` carries an fd; identified before the ids are checked, as `OpenRom` |
| `HeldChanged` (signal) | none: no arguments, sent to your instance's connections only when a ROM it was started with is granted after its first call, or taken back when that launch ends |

Each connection and each instance has a budget of calls (a burst of 10, then 2 a second); beyond it a call is `rate-limited` and changes nothing. The Roms calls and Lifecycle's `Register` and `SaveDone` draw on the same per-instance budget, so an app that starts, reads and stops quickly spends it on all of them. An entry id is not promised to stay the same when the player deletes an entry and imports it again; a save keyed on it would then not be found, so name saves by the SHA-1 as [`samples/chip8`](../../samples/chip8/README.md) does.

## Sets: multi-disc and multi-track games

A game on several discs (an m3u playlist), or a disc image of several tracks (a cue or a gdi with its bin, raw or iso files), is **one** entry: it is granted, listed, opened, moved and deleted whole. Its members come in one order, in `ListRoms` and `OpenRom` alike (ADR-048 A11 point 7):

1. the set's descriptor first (the `.m3u`, `.cue` or `.gdi`),
2. then the files it names, in its order; for an m3u, each disc followed by its own tracks.

A single file is its only member. **The first member is the one to open**: give your core the descriptor, never the primary. The primary (whose hashes are the record's, the one a `hash` request matches) is a data track or a disc, and is never first in a set.

The record's `discs` says how many discs the entry is, so you can show "2 discs" without reading a file: the count the console's import made of the m3u's discs, at least 1 and at most one per member after the playlist. A single file, a cue set and a gdi set are 1 disc, however many tracks they hold; only an entry whose first member is a `.m3u` is more. Take the number from the record; do not count it from the member names (a disc's cue and its tracks are several members of one disc).

How a game changes discs is your app's job (owner, 2026-11-29): the console hands over every member of the set, and your emulator or recomp decides when it needs disc 2 and switches to it, by the m3u's list or by its own menu.

## Opening a set by path

An emulator core usually wants a path, and a cue or an m3u names its other files by name, next to itself. The members do not sit side by side anywhere your app can see, and their fds have no names you could pass along. `ruya_roms_path()` builds a folder where they do: one symbolic link per member, named as the member, to `/proc/self/fd/<fd>`, in `$XDG_RUNTIME_DIR/ruya-roms/<entry-id>.<pid>.<n>/` (0700), and gives you the path of the first member's link. It never reads or parses a descriptor, so it works the same for every format, and a single file is there under its real name too. A `Roms` type for QML apps is *planned* (ADR-048 A11 point 7).

Each open ROM has a folder of its own, also when the same one is open twice. `ruya_roms_close()` closes its fds and removes its links and the folder. Call it when nothing opens the ROM any more: your core has closed the game, and a child process that got the fds has ended.

The library removes only its own links (links to `/proc/self/fd/<n>`) and never follows a link. A file your app or a core wrote into the folder stays, and the folder with it, so do not keep saves there. When your instance ends without a close (a crash, a kill), a Flatpak sandbox's runtime folder goes with the sandbox (Flatpak's behaviour, not checked on a console here); run outside a sandbox, the folder of dead links stays until the session ends.

`ruya_roms_path()` fails with `-EIO` when the folder cannot be made (no `XDG_RUNTIME_DIR`, or a `ruya-roms` in it that is not your user's alone). For a ROM from `ruya_roms_from_path()` the path is the one you gave.

The rules your app keeps:

- **Open the path you are given, as it is. Never canonicalise it** (`realpath`, `readlink -f`, a framework's "absolute path"): the links point into `/proc/self/fd`, and next to the real file the other members are not there, so a cue's `FILE` lines would not resolve. The sample's test shows it with members in different folders and deleted after they were opened.
- **`/proc/self` is the opener's.** The links work for the process that holds the fds. A core in a child process must inherit them: clear close-on-exec on each fd (`ruya_roms_fd()`) and keep the same numbers.
- **Keep the fds open while the set is in use.** After you close them the links point nowhere: close the ROM only when you are done with it.
- **Members are plain names.** A descriptor that names a file in a sub-folder (`sub/track.bin`) or by an absolute path cannot resolve in the folder; the console's importer refuses such sets.
- **Opening a link opens the member's file again**, read-only (a new open, not your fd). That works because the collection keeps its files readable (mode 0644); write nothing to them.

## Started to play a ROM

*Experimental*; built in the service (RUY-1414) and in the shell's Play (RUY-1416). When the player plays a ROM game with your emulator (an app whose metainfo lists the game's system in `x-ruya-systems`, see [AppStream metadata](appstream-metadata.md), and that the player chose for that system or game; the choice holds for updates by the same maker, and a new build of an unsigned app is chosen again), the console starts your app and grants that one ROM to the instance it started, and to no other (ADR-048 A15.4, RUY-1455): the console sends its launch record once it has identified your instance's scope, which can be after your first call. Only an instance the console started holds it; a second instance of your app, or one started outside the console, holds nothing. You get no launch argument: call `org.ruyaos.Platform1.Lifecycle.Register`, then `ListRoms("held")`, and open the one entry it lists with `OpenRom` (`ruya_roms_started()` does all of this but the `Register`). The record can bind after your first call, so an empty `ListRoms("held")` is not the end: the console then sends the unicast signal `org.ruyaos.Platform1.Roms.HeldChanged` (experimental, no arguments: it tells your instance that what it holds changed). Call `ListRoms("held")` again when it comes; do not poll. The ROM is yours for that run only: when the console's run of your app ends (its run unit or your instance's scope ends first, RUY-1630), the launch ROM is taken back, even while a process of your instance is still there, and your instance gets `HeldChanged` again with `ListRoms("held")` no longer listing it (`OpenRom` of it then answers `not-allowed`); a ROM you were given otherwise (a pick, or the same ROM picked again) stays until your instance ends. Files you already opened stay readable. Set up your handler for it **before** your first `ListRoms`, so a record that binds between the two is not missed (the signal is addressed to your connection, so it reaches you with or without a bus match rule of yours; your client library still needs a handler for it). `HeldChanged` may never come: your app was started some other way than by the console, or the launch was of your app without a ROM. The console's record has no time limit: it waits for your first call however late it comes. If the console's platform service restarts while your app runs, it holds nothing of your instance until the console sends the record again, which it does at once (RUY-1640): so after an owner change of `org.ruyaos.Platform1` call `ListRoms("held")` again: it can still read empty for a moment, and then `HeldChanged` comes when the record is back (only if your instance has called already: otherwise your next call binds it and no signal comes). So wait for the signal 8 seconds at most, or ask the player at once with a `pick` or a `hash`, which waits those seconds [in the console](#the-wait-for-the-launch-record) and answers with the started ROM when it comes: that is what `ruya_roms_started()` and `ruya_roms_started_or_pick()` do. A held read that fails (another status, or no answer) does not say that nothing is held: do not ask the player because of it. In the developer mock, `org.ruyaos.Platform1Mock.Launch(app, rom_id)` is the console's launch of a scenario app with that ROM: the app holds it, and gets `HeldChanged` when it had called already; `org.ruyaos.Platform1Mock.EndLaunch(app)` is the end of that run (the launch ROM goes, `HeldChanged` again). Being the only installed emulator for a system is not enough: the player is asked first and the choice is stored. When your app already runs for the profile, the console does not start a second instance, and the running one is not granted the new ROM.

## The player's side, and testing

The player's side is *experimental* for every scope: the card for `hash`, `system` and `all` (RUY-1738) and the shell's picker for `pick` and for a `hash` that several of the player's games match (RUY-1766). A request that needs the player's answer is asked with a card over your app, and only while your app is in front: while the player is at Home, in the Hub or in another app the request waits, still open, and the card shows when your app is in front again, within the request's 600 s (a request that is still waiting then ends as `cancelled`). Your app is **not frozen** while the card is up: it keeps running and drawing behind it, but it gets no controller input until the card closes (the card takes the keys; the Guide button still opens the Hub). One card is up at a time: while your app is in front its own oldest request shows first, so a request of an app that is not in front never holds yours; two of your own requests (a ROM request and a ROM Manager request too) show oldest first. The card offers Don't allow, Only this time and Always allow (a guest has no Always allow); Back is a cancel. For a `hash` the card names the one game that matches and nothing else; when nothing matches it says so and offers only Cancel. A `pick` shows the player's games of that system in a list (with a search above 12 games); the game picked is the answer, with no second question, and it counts only this time; with `several` the player chooses up to 256 and shares them together. A `hash` that several of the player's games match shows those games only, and the one picked counts only this time: your app is asked again the next time. Back, and the Guide button, end the picker as `cancelled`. With no game of the system the picker says so and offers only Cancel. A request also ends when your profile leaves the active seat; a stored Don't allow ends at once; a stored Always shows no card, but a `hash` first waits for the launch record ([above](#the-wait-for-the-launch-record)).

Off the console, the developer mock serves the door over the collection your scenario file lists, and you answer as the player would with `ruya-platform-mock answer` ([Testing and debugging](testing-and-debugging.md#testing-the-platform-api-off-the-console)). The sample's `make test` does exactly that: the reader with no service (it says so and exits 0), a pick answered "only this time" and read whole with its cover, the same instance reading what it holds (a new process of it), a new cover (`ruya-platform-mock deliver-cover <id>`: the token changes, `OpenRomArt` serves the cover), and another app the player says no to. A scenario entry's `art` (`{"file": ...}` or `{"text": ...}`) is its cover from the start; without one its `art` is `""` until `deliver-cover`; `deliver-cover <id> <text>` gives the new cover those bytes instead, so a test can tell the new cover from the old. `bash scripts/conformance.sh` runs the console's conformance cases for the door, a set of 128 members included.

## Sources

Written on 2026-12-05 for RUY-1308 against: `api/dbus/org.ruyaos.Platform1.xml` (the Roms interface, its statuses and the member order) and `api/dbus/org.ruyaos.GameData1.xml` (the Entry record); `docs/specs/00-overview.md` ADR-048 A10, A11 (point 1, the probe rule; point 7 and its amendment, the member order and the helper) and A15; `services/ruya-platform/src/roms.rs`, `src/roms_dbus.rs` and `src/mock.rs` (the scenario's set order); `services/ruya-romimport/src/sets.rs` (the order the importer gives a set); `samples/rom-reader` (its `make test`, the Fedora samples job). The ROM door section of [Permissions and sandbox](permissions-and-sandbox.md) moved here (it was written on 2026-11-29 for RUY-1357, and the launch paragraph for RUY-1414). Box art (`OpenRomArt`, the privacy section, the mock's covers) was added on 2026-12-17 for RUY-1798 against `api/dbus/org.ruyaos.Platform1.xml` and `org.ruyaos.Platform1Mock.xml`, `services/ruya-platform/src/roms.rs` (`open_rom_art`), `src/mock.rs`, ADR-048 A14 point 3 as built (what a cover fetch sends) and `samples/rom-reader`; built and unit-tested on Windows. `OpenRomArt` for up to 32 entries was written on 2026-12-22 for RUY-2140 against the same files and ADR-048 A33. `max_fds` and the libraries' limits were written on 2026-12-22 for RUY-2164 against ADR-048 A34 and measurements on Fedora 44 (libdbus 1.16.2, QtDBus 6.11.3, sd-bus 259, GLib 2.88.4, zbus 5.19). The `samples/chip8` paragraph was added on 2026-12-06 for RUY-1315 against `samples/chip8` (`make test` run in the Fedora 44 WSL distribution, headless against the developer mock; the player's window, the controller and the sound were not run) and `image/rootfs/usr/share/ruyaos/systems.toml` (the `chip8` system). The release of a set, the no-argument start of rom-reader and what a failed held read does were written on 2026-12-23 for RUY-1529 and RUY-1647 against `samples/rom-reader` (its `make test-libraries` run in the Fedora 44 WSL distribution), `samples/chip8` (`make test`, the same) and `services/ruya-platform/src/roms.rs` (the refusal rule). *Games on a drive* was written on 2026-12-25 for RUY-2239 against ADR-048 A42.1, `services/ruya-platform/src/roms.rs` (its tests) and the conformance case `a-game-on-an-absent-drive-is-unavailable`; the run with a real drive (`vm-roms-check.sh drive-door`) is pending. The quick start, the error table and what `ruya-roms` does in the other sections were written on 2026-12-28 for RUY-2458 against `sdk/ruya-roms.c`, `sdk/ruya-bus.c` and their tests (`make -C sdk test` on Fedora 44 and Ubuntu 24.04, the path test on Windows too) and both samples' `make test` against the developer mock; on a console it has not run yet (`vm-platform-check.sh rom-reader` and `chip8` pending).
