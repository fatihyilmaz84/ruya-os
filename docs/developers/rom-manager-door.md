# The ROM manager door (first-party only)

`org.ruyaos.Platform1.RomsManage` (*experimental*, Since 0; `api/dbus/org.ruyaos.Platform1.xml`) is the console's own door for managing its one ROM collection (ADR-048 A12, A12.1, A12.2, A15.5). The console's ROM Manager app uses it to list the collection, fix what the identification got wrong, delete entries and start imports from a USB drive. **It is not for your app.** The bus lets every app call it, but the service admits only the apps the console image lists, so every call from your app answers `not-allowed`, whatever you send. This chapter exists because the door is reachable from a sandbox: it says what the door does, who gets in, and what it costs a caller that is refused.

If your game or emulator needs ROMs, use the ROM door, [ROMs](roms.md): the player decides there what you may read.

## Why it is public, and why there is no sample

Two rules meet here (ADR-022, [The public surface](api-surface.md)). A first-party app may use only the public surface (rule 5, dogfooding), so the ROM Manager's door must be public. And admin actions are never public. The door keeps both: it is public in the sense that its elements are tagged, documented and covered by conformance cases, and its policy allows every profile user to call it; but its admission lets in only the image's manager apps, installed with the image itself into its read-only installation and listed in a file no app can extend. That is the tier-B exception recorded in [The public surface](api-surface.md) (rule 5 and the tier-B list).

There is no sample (ADR-048 A12.2 point 7): a sample would be an app the door refuses, so it could show nothing but `not-allowed`.

## Who gets in

On every member, in this order, before any argument is read:

1. The caller is a sandboxed app (else `not-an-app`) of the signed-in profile, within its call rate (a burst, then `rate-limited`, as for the other interfaces).
2. Its app id is listed in the image's `/usr/share/ruyaos/platform/manager-apps` with this door, `roms.manage` (one app id and its door per line; for this door today `org.ruyaos.RomManager`). An app cannot add itself, and an app listed for another door ([The saves door](saves-manager-door.md)) is not admitted here.
3. The console launched this instance: at the time of the call there is a live launch record of that app id for its profile and instance. That record is the binding; a run the console did not start is refused whatever its files say. After a restart of the service a manager is refused until the session service grants its runs again.
4. Defence in depth: the instance's `.flatpak-info` says it was started from the image's read-only installation with the options the console passes, and nothing else (no extra filesystem, no development build, no extension the image did not ship, neither of the runtime nor of the app's own extension points such as `org.ruyaos.Platform`).
5. The profile is no guest.
6. The `roms.manage` permission is allowed for that profile and app ([Permissions and sandbox](permissions-and-sandbox.md#the-consoles-own-permissions-per-profile)): allowed while unset, and an admin may deny it.
7. For the changing members (`org.ruyaos.Platform1.RomsManage.FixMatch`, `org.ruyaos.Platform1.RomsManage.SetSystem`, `org.ruyaos.Platform1.RomsManage.SetSetting`, `org.ruyaos.Platform1.RomsManage.Delete`, `org.ruyaos.Platform1.RomsManage.DeleteArtwork`, `org.ruyaos.Platform1.RomsManage.Move`, `org.ruyaos.Platform1.RomsManage.AddLocation` and `org.ruyaos.Platform1.RomsManage.RemoveLocation`) the profile is an admin.

Anything else is `not-allowed`, the same answer for every reason, so a refused app learns nothing about the collection or the admission.

## What a refused call costs

Before admission a call costs the service its one message and that message's decoded arguments, nothing more: the system bus refuses a message larger than 128 MiB (dbus-broker's `MESSAGE_SIZE_MAX`; the service's D-Bus library refuses the same), and the door reads nothing of an argument into its own types until the caller is admitted. After admission a dictionary or value argument is checked first and copied only then: at most 4 keys of at most 16 bytes, texts of at most 256 bytes, arrays of at most 500 elements; a larger one is `invalid-argument`, and so is a `Delete` of more than 500 ids.

## The members

Reads, for every admitted manager:

- `org.ruyaos.Platform1.RomsManage.ListEntries`: a page of the collection (ManageEntry records), ordered by system, then title, filtered by system, ids, location or state. With `ids`, `failed` does not say that an entry is gone (experimental): the console could not tell, for one because its collection file is not there (a console that never had a game answers so too) or holds a record the console cannot use. Without `ids` such a console answers `ok` and empty. Each record carries `art`, the version token of the entry's box art (`""` for none; experimental; the picture itself comes from `OpenArt`).
- `org.ruyaos.Platform1.RomsManage.OpenArt` `(ids as) -> (status s, art a(ssh))` (experimental): the box art of 1 to 32 entries. `ok` carries one record per cover, the entry's id, its art token and one read-only fd of a WebP image; any other status carries an empty array. A manager sees the whole collection, an entry that needs a system included. The records follow the order of the ids and an id named twice comes once, but match them by id: an entry that is gone, one without art (its `art` is `""`: no need to ask) and one whose file did not open are left out, and with nothing left the answer is `ok` and empty. No id, more than 32 or a malformed one is `invalid-argument` for the whole call.
  - **Tokens.** The token in the answer names exactly the picture that came with it and may be newer than the one in your record: cache the picture under it. An fd stays readable after the cover is replaced or removed. A new cover has a new `art` token, announced in `EntriesChanged` (`changed`). Ask again for an id that was left out only when its record has another token, when `EntriesChanged` names it, or when the player opens the page that shows it anew.
  - **Limits.** A call takes one token of the call bucket every member counts against (each connection and each instance: a burst of 10 calls, then 2 per second), however many ids it has: a screen of 40 covers is two calls. Ask for the covers on screen only, one call after the other: a second art call of your instance while one is in flight is `busy`. All art calls together, every app's, hold at most 128 of the service's 512 fds in flight, and one that does not fit whole is `rate-limited`. Both mean ask again after a pause, never that there is no cover.
  - In QML, do not call it: use [`RomsManage.artUrl`](#box-art-in-a-qml-manager-experimental).
- `org.ruyaos.Platform1.RomsManage.ListSystems`: every system of the image with its entry count and bytes, as `a(ssut)` (id, name, entries, bytes). A catalogue record of the system's own facts is planned (RUY-1635); the struct stays as it is.
- `org.ruyaos.Platform1.RomsManage.Candidates`: what an entry could be, from its system's identification table.
- `org.ruyaos.Platform1.RomsManage.ListLocations`: where the collection lives: `internal` first, then each location on a drive that the console's admin added (`kind` `drive`), also while its drive is away. No screen of the console adds one yet, so today you see `internal` only; write for more, and add up what you count over all of them. Locations have opaque ids, never a path. `present` says whether a location can be read now, `read_only` (experimental) that nothing can be written there: its games can still be played. A record counts `entries` (the games: entries that have a system) and `needs_system` (the entries that still need one) apart; `bytes` holds both.
- `org.ruyaos.Platform1.RomsManage.GetSettings`: the console-wide manager settings (`artwork`). With `artwork` on, the console looks up the box art of each identified entry online by the game's name in the identification data (never by a title the player set, and never sending a file): the libretro name of its system, the kind of picture and that name go to a public server (`raw.githubusercontent.com`) with the console's IP address, nothing about the player's files ([ROMs](roms.md#box-art-and-privacy), ADR-048 A14 point 3). By the same name it then looks up a picture of the running game, or of its title screen when there is none, which the console alone uses: no record of this door names it, `OpenArt` gives box art only, and `EntriesChanged` does not tell of its arrival. An entry's `art` token changes when its cover arrives, so watch `EntriesChanged` (`changed`). A cover may never arrive (the console is offline, the game is not found, artwork is off, the cover store is full): its `art` then stays `""`. With it off nothing is looked up and the art already stored is still served.
- `org.ruyaos.Platform1.RomsManage.ListJobs`: the collection's jobs, imports (`kind` `rom-import`), moves of games between the console and a drive (`rom-move`) and checks of the games that are on a drive already (`rom-check`), the last two started by the console's own screens, each with `mine` (the caller's profile started it) and what the import did (experimental): `added` (games it added, a set counts once, the ones that still need a system too), `bytes_added` (the bytes of those games' files), `duplicates` (games that were there already, or a second time on the drive), `not_games` (files that are not games; 0 when the drive was not read to its end) and `problems` (everything else it refused). They are 0 while the job runs and final once its `state` is `finished`, also when it failed or was cancelled; then they cover only what the job reached and are a lower bound, so call `ListEntries` again instead of trusting `added`. An "ok" job whose index write could not be confirmed counts those games in `problems`, not in `added` or `bytes_added`; they may appear after the next restart. `bytes_total` is every game the job reads from the drive, those already in the collection included, and `bytes_done` how much of that is behind it (copied or refused); `bytes_added` is only what ended up in the collection, so it can be much smaller, and it is 0 until the job is finished. A move counts `moved` and `bytes_moved` instead (experimental; both 0 for an import, as the import's counts are for a move): the games that are at their new location and the bytes of their files. `problems` are then the games that stayed where they were, and a move that failed or was stopped keeps what it moved. Its `phase` is always `copy`. A check counts as an import does, copies nothing, keeps what it added when it failed or was stopped, and its `phase` is always `scan`. Leave out a `kind` you do not know. `location` (experimental) says where the games of a job go: `internal` (always for an import) or an id of `ListLocations`; for a check it is where they are. The `title` is only a label to show, the drive an import reads or the location a move goes to or a check is of: it is `""` for `internal` and for a drive without a label fit to show, and two drives can have the same one, so never tell the target by it. Treat a `status` you do not know as `failed`, and a `reason` you do not know as a plain failure. Treat a `phase` you do not know as a running job: show neutral progress, and let `CancelJob` decide whether it can still stop it. Which files they are is not told: file names from the player's drive stay with the shell.
- `org.ruyaos.Platform1.RomsManage.ImportAvailable`: whether a removable drive is mounted; no drive is read.
- `org.ruyaos.Platform1.RomsManage.HasApp` `(id s) -> (status s, has_app b)` (experimental): whether an installed app plays the entry, an app of its system or a port made for this very game. Read `has_app` only on `ok`: any other status (`not-found`: the console's Games do not list the entry (yet), so also one that still needs a system; `failed`: the library did not answer) does not mean no, so dim your Play only on `ok` with `false`. It is one call per game: ask it when the game's page opens, when the page is shown again and after a Play answered `no-app`, never for each record of a list. It says nothing about drives (that is the record's `available`), nor which app it is.
- `org.ruyaos.Platform1.RomsManage.DefaultApp` `(system s) -> (status s, name s, chosen b, installed b)` (experimental): the app that plays the games of a system for the player who runs you. Read `name`, `chosen` and `installed` only on `ok`: an id that is no system of the console is `invalid-argument`, and `failed` (the library did not answer) does not mean no. `name` is its title, `""` when there is none (no app, or several and none chosen yet); `chosen` is `false` when it is only the one app there is; `installed` is `false` when no installed app plays the system. A port of one game counts for none of them: ask `HasApp` for a game. There is no change signal: read it again after the `ManageResponse` to `ChooseDefaultApp` and when your app is shown again.

Changes, an admin's: `org.ruyaos.Platform1.RomsManage.FixMatch` (a match or a title, one at a time; `busy` while an import, a move or another change runs), `org.ruyaos.Platform1.RomsManage.SetSystem` (below), `org.ruyaos.Platform1.RomsManage.SetSetting` and `org.ruyaos.Platform1.RomsManage.DeleteArtwork` (experimental: it removes every box art file of the collection and the console's own pictures of the games, nothing else; the entries whose `art` changed come in `EntriesChanged` (`changed`) with `art` `""`, and with `artwork` on the console fetches them again; no card, the call itself is the act, so ask the player first in your own UI). DeleteArtwork is console-wide: the collection is shared by every profile, so the art goes for all of them. After `failed` the entries whose box art was removed are still announced (what was removed stays removed). A repeat call is `ok` and, when no entry had box art, sends no `EntriesChanged`. An fd `OpenArt` already gave you stays readable until you close it. The call counts against the same call bucket as every member; `rate-limited` changes nothing.

`org.ruyaos.Platform1.RomsManage.SetSystem` `(ids as, system s) -> (status s, kept aa{sv})` (experimental) files 1 to 500 distinct entries under one system of the console, each set whole, and counts as one call, so never call it once per game:

- **`ok` means the console did what it could, not that every entry was filed.** Read `kept`: one record per entry that was not, in the order of your `ids`, with its `id` and a `reason`: `duplicate` (that system has an entry with exactly the same member sha1s already, whatever the file names; `twin` is its id and `twin_title` its title), `not-found` (it left the collection meanwhile), `unavailable` (it is on a drive that is not there) or `failed` (its files could not be moved; the player may try again). An entry that was under the system already is not in `kept`. `kept` is empty unless the status is `ok`; only then does it say what was not filed.
- Of two entries with the same member sha1s in one call the first is filed and the second is its `duplicate`, or takes its reason when the first fails.
- The console does not check that the system takes such a file: the player decides.
- The `header` and `hashes` of a single file may change when it is filed: a copier header counts only under a system that has a rule for it (SNES, NES, Famicom Disk System, Atari 7800, Lynx), and the hashes are of the bytes after it. `duplicate` compares the hashes the file has under the new system. The entry's id stays. An app that was allowed a ROM by its old sha1 asks again.
- A filed entry has no match and no box art at first; the console looks for both under the new system by itself. One `EntriesChanged` names every entry that was filed: update your list from it.
- `invalid-argument` (no id, more than 500, one twice, an unknown system) and `busy` (an import, a move or another change runs, which may be the console's own work after an import or an earlier call: try again a moment later) change nothing. `failed` means that nothing was filed or that the console cannot tell: list the entries again. A `failed` can also mean that the console is still working: an `EntriesChanged` may follow, and a repeat call is safe (what is filed is not filed again).

A QML manager files any number of entries in calls of 500, one after another, and stops at the first refusal, so what it has not asked for yet stays the player's choice (the ROM Manager's own code):

```qml
// sample: apps/rom-manager/qml/RomFiling.qml
QtObject {
    id: filing
...
    signal finished(string status)

    function begin(ids, systemId) {
...
    }

    function next() {
        asked = waiting.slice(0, 500)
        call = RomsManage.setSystem(asked, system)
    }

    property Connections door: Connections {
        target: RomsManage

        function onSetSystemFinished(call, status, kept) {
            if (call !== filing.call)
                return
            filing.call = 0
            if (status === "ok") {
                filing.kept = filing.kept.concat(kept)
                filing.filed += filing.asked.length - kept.length
                filing.waiting = filing.waiting.slice(filing.asked.length)
            }
            if (status === "ok" && filing.waiting.length > 0)
                filing.next()
            else
                filing.finished(status)
        }
    }
}
```

On the mock `RomsManage.mockKeep([id])` makes `SetSystem` answer those entries in `kept` with the reason `failed`, until `mockKeep([])`.

Requests, which return `ok` and a request id at once; the shell shows its own card or sheet over your app, acts itself and answers with `org.ruyaos.Platform1.RomsManage.ManageResponse`, sent to the calling instance alone. Its `job` is the id of the job the action started, else `""`; treat a `status` you do not know as `failed`. Your app is **not frozen** while the card is up: it keeps running, but it gets no keys and its controllers stay idle until the card closes, so do not wait on input meanwhile. The card shows only while your app is the one in front; while it is not (the Hub is open, a game or another app is in front) the request waits, and it shows when your app is in front again (the Delete card, the import sheet, the default app's picker and the cards for games on drives are built). Word the outcome yourself from the response. The shell shows some refusals itself, on the drive cards and the import sheet, so do not claim that the player declined when you hear `cancelled` or `failed`.

- `org.ruyaos.Platform1.RomsManage.Delete` (an admin's): the player confirms; the entries leave the collection. `unavailable` means that one of them is on a drive that is not there, and nothing was deleted.
- `org.ruyaos.Platform1.RomsManage.StartImport` (anyone admitted but a guest): the shell's import sheet; the player picks the drive (when more than one is plugged in) and the systems. The response is `ok` with the import job's id when one started (follow it with `JobChanged` and `ListJobs`; the shell's toast tells the player to follow it in ROM Manager); `cancelled` when the player closed the sheet without importing; `busy` (an import or a move runs: one job at a time), `not-found` (the drive was unplugged) or `failed` (anything else, also a drive that is still plugged in and can't be used) when the import itself was refused and the player closed the sheet on that message; `not-allowed` at once for a guest; `not-found` at once for a `location` other than `internal` (the only one in v1). The sheet reads the drive only once it is shown over your app.
- `org.ruyaos.Platform1.RomsManage.Play` (anyone admitted but a guest; experimental): **no card**. The shell starts the entry as the Library's game `rom:<id>` with the app its player chose for it, the same way its own game page's Play does; with no app chosen yet, the shell comes to the front and its Play-with picker opens, the game starting on the player's choice (Back there returns to your app). **Only the app in front may start a game:** ask from the player's own press of Play, while your window is the one in front. Your app keeps running behind the game.

  There are two answers, do not mix them up. **The call's own answer** comes at once: `ok` with a request id (the request is open, nothing has started yet), or `not-an-app`, `invalid-argument`, `not-allowed`, `busy`, `rate-limited` or `failed` with no request. **The `ManageResponse`** of that id comes later and tells what became of it:

  | `ManageResponse` status | What it means | What your app does |
  |---|---|---|
  | `ok` | the shell took the act: the game is starting, or the picker is shown. Whether the game then runs is the shell's to show | nothing |
  | `not-found` | the console's Games do not list the entry (yet) | say the game is not ready, and list your entries again |
  | `no-app` | no installed app plays the entry, neither one of its system nor a port made for it | show your own sentence (the shell shows nothing); ask `HasApp` again after this answer, and when the page is shown again |
  | `unavailable` | a file of the entry is not on a connected drive (the drive is away, or no longer has it) | say the game is not on a connected drive |
  | `failed` | nothing started: your app was not the one in front (behind a game or Home, under the shell's menu, the screen covered), another game is starting or a play is being decided, or an error | say it did not start; the player may press Play again |
  | `cancelled` | the request ended without an answer of the shell: after 600 s, when your profile is no longer the active one, or when `roms.manage` is denied | do not show it as a refusal by the player |

- `org.ruyaos.Platform1.RomsManage.ChooseDefaultApp` `(system s)` (anyone admitted but a guest; experimental): the player chooses the default app of the system in the shell's own Play-with picker, shown over your app: it waits until your app is the one shown and never pulls the player out of a game or Home. You never name or receive an app. The response is `ok` when the choice is stored, `cancelled` when the player went back or left for the Store without a choice on its way, and also after 600 s, a profile switch or a lock, `failed` when it could not be stored or the library did not answer. Whatever the response, read `DefaultApp` again: a choice may have been stored before a `cancelled` or a `failed`. A system no installed app plays is no refusal: the picker says so. The call itself is `invalid-argument` for an id that is no system of the console and `failed` when the library did not answer (nothing was opened).

One request per instance at a time (`busy`); a request ends with the shell's answer, after 600 s, with its instance, when its profile is no longer the active one (a switch or a lock) or is removed, or when `roms.manage` is denied (`cancelled`). A request only an admin may make (`Delete`, and the three on drives) ends `not-allowed` when the profile stops being an admin before the console has answered.

Neither a `cancelled` that comes because your profile left the active seat (a switch or a lock) or because the 600 s were over (setting up a drive takes minutes) nor such a `not-allowed` proves that nothing ran: the player may have confirmed by then. A delete or a move may have run, a location may have been added or removed, and an import that was started may go on. List entries, jobs and locations again (`ListEntries`, `ListJobs`, `ListLocations`) before you tell the player nothing happened. A door that knows the action is running is planned (RUY-1756).

`org.ruyaos.Platform1.RomsManage.CancelJob` cancels a job: an admin any job, anyone else only the jobs their own profile started (`not-allowed` otherwise). It stops an import while the drive is looked at or copied from (`phase` `scan` or `copy`), which then adds nothing; once the files are put into the collection (`add`, mostly under a second) it answers `ok` and changes nothing. A move can be stopped until it ends and keeps what it moved: those games stay at their new location, the others where they were.

A running job's `bytes_done`, `bytes_total`, `percent`, `rate_bps` and `eta_s` move about once a second in `copy`, inside one large file too. `bytes_total` is 0 while the console does not know it; `rate_bps` and `eta_s` are 0 when unknown: leave those parts out. `percent` is 100 only for a job that ended `ok`.

Signals reach only a manager instance that called `Register` (the lifecycle interface) and passes the admission again when the signal is sent; a third-party app never hears them:

- `org.ruyaos.Platform1.RomsManage.EntriesChanged`: entry ids added, removed or changed (all three empty: list again).
- `org.ruyaos.Platform1.RomsManage.JobChanged`: a job's record, at most twice a second, its final state always, with the counts of what an import did.
- `org.ruyaos.Platform1.RomsManage.ImportAvailableChanged`: a drive came or the last one went.
- `org.ruyaos.Platform1.RomsManage.LocationsChanged` (experimental): call `ListLocations` again, because the `present` or `read_only` of a location changed, a location was added or removed, or the console's collection service started again. The games whose `available` changed come in `EntriesChanged`.

The three requests for games on drives (experimental). The console asks the player on a card of its own over your app. All three are for an admin, take `args a{sv}` (no key exists yet: send it empty, any key is `invalid-argument`), answer `(status s, request s)` and end with one `ManageResponse`:

- `org.ruyaos.Platform1.RomsManage.Move` `(filter a{sv}, location s, args a{sv})`: asks to move the games `filter` selects (as `ListEntries` takes it) to `location`, an id of `ListLocations` or `internal`. Which games those are is decided when the player confirms. The console's card counts them itself, and counts again when the collection changes under it: a game you file under a system meanwhile is on the card, and the player is asked about the new number. `ManageResponse` tells:

  | Status | It means |
  |---|---|
  | `ok` with a job | the move started; follow it with `JobChanged` and `ListJobs` |
  | `ok` without a job | nothing had to move: every game is there already, or `filter` takes no game any more |
  | `unavailable` | the drive of `location` is not connected, or none of the games can be moved now (each is on a drive that is not connected or cannot be written to); the player saw no card |
  | `read-only` | the drive of `location` cannot be written to |
  | `not-found` | there is no such location |
  | `busy` | a job runs |
  | `cancelled` | the player said no, or was told that a game of the selection is open or that there is no room for all of it |
  | `not-allowed`, `failed` | as for every request |

  A game that could not be moved stays where it was and is counted in the job's `problems`. The job ends `failed` with `drive-gone` or `drive-read-only` when the target is lost, or every drive it moves from; games already moved stay moved (`moved`, `problems`). After the job list the games again and compare their `location`.
- `org.ruyaos.Platform1.RomsManage.AddLocation` `(args a{sv})`: asks the player to choose a drive for games. You never learn which drives there are; the response is `ok` with the job that looks for games already on it, or `ok` without one when there is nothing to check. Why a drive was refused stays on the console's card: you hear `failed`.
- `org.ruyaos.Platform1.RomsManage.RemoveLocation` `(location s, args a{sv})`: asks to stop using a drive for games, also while the drive is away. Its games leave the collection, and the titles and matches that were chosen for them are lost for good: when the drive is added again its games come back without them. Every file stays on the drive. `internal` is `invalid-argument`. The response is `ok` (never with a job), `not-found` (no such location), `busy` (a job runs, or a change of one of its games is not finished), `cancelled`, `not-allowed` or `failed`.

No record of the door carries a path, a mount or a volume; every record is rebuilt from its key table. The records that are dictionaries (`a{sv}`) may gain keys while the door is experimental: ignore a key you do not know.

## A manager in QML (experimental)

`RomsManage` of the QML module `RuyaPlatform` has a method for each member above but `OpenArt` (use `artUrl`, [below](#box-art-in-a-qml-manager-experimental)). A method returns a call number, and `<name>Finished(call, status, ...)` answers it.

- **Wait for the `*Finished` of a member before you call it again.** Every call, of every member, spends the same budget: a burst of 10, then 2 a second. A call over it answers `rate-limited` and changes nothing. So do not call in a loop or once for each key repeat, and after `rate-limited` wait before you try again.
- **Show the strings of a record as plain text** (`textFormat: Text.PlainText`): titles, regions, names and file names come from files and databases, and a QML `Text` reads markup by default. `CoverCard` already does this for its texts.
- **Try a failing door on the mock** (`RUYA_SERVICES=mock`): `RomsManage.mockFail("ListEntries", "failed")` makes that member answer `failed` until `mockFail("ListEntries", "")`. The name is the D-Bus member (`"Delete"` for `deleteEntries`). The mock does not count your calls: script `"rate-limited"` the same way. `mockAdmit(false)` shuts your app out (`not-allowed`).

## Box art in a QML manager (experimental)

`RomsManage.artUrl(id, token)` of the QML module `RuyaPlatform` gives an entry's box art as an `Image` source, from the `id` and `art` of its record:

```qml
import RuyaKit
import RuyaPlatform

CoverCard {
    title: entry.title
    picture: RomsManage.artUrl(entry.id, entry.art)
}
```

- It is `""` for an empty or malformed id or token, so an entry without art needs no case of its own: `CoverCard` then shows its colour and the title's initial.
- The URL is **opaque and good for this run of your app only**. Never store it, take it apart or build one yourself.
- The picture may be newer than the token, when the cover changed since you read the record. `EntriesChanged` then names the entry; read its record again.
- The kit does the rest: it asks for the cards that are there, up to 16 in one call and one call at a time, asks again after `busy` and `rate-limited` (five calls at most for each card), keeps half of your call budget free for your own calls, reads and decodes off the GUI thread at the size you draw, and keeps the pictures in memory (64 MiB at most, never on disk).
- An image error (`Image.Error`) means **show the placeholder**, which `CoverCard` does. An `Image` that failed does not load again while its URL stays the same. **Ask `artUrl` again each time you have read the records**, as you do for a title: after you called `listEntries`, or `EntriesChanged` named the entry, the URL of a cover that could not be had is another one, so the same card asks again; the URL of a cover that is there stays the same, and nothing is loaded twice. A URL you keep in a property of your own never asks again.
- Show the cards in a `GridView` or a `ListView`, not a `Repeater`: the kit asks for every card that exists, on screen or not.
- A plain `Image` needs a `sourceSize`, or each cover is decoded at its full size (up to 1024 pixels a side). `CoverCard` sets it.
- After "Delete artwork" the kit drops every picture. Your cards follow as soon as you read the records again: their `art` is `""`.

With `RUYA_SERVICES=mock` an entry with an `art` token has a small picture in a colour of its own. `RomsManage.mockArt(id, kind)` plays `"left-out"`, `"broken"`, `"huge"`, `"newer"` and a cover of another shape (`"300x200"`), and `mockArtState()` tells the calls made, the files still open and the pictures that wait for a call.

## Residual risk

The door is an admin's tool held by a service that every app can reach. The admission above is what keeps third-party apps out. What remains (accepted, ADR-048 A12): the service may ask the game data service to fix a match, file entries under another system, change a setting or cancel a job with the admitted caller's admin flag, and to remove the box art (that call carries no caller at all: the admin check is the door's alone), so a compromised `ruya-platform` could change the collection's metadata and the systems its games are filed under, remove its box art and cancel its jobs as an admin would. SetSystem is not fully reversible: it drops a filed entry's match, an entry cannot be returned to needing a system, and one call files up to 500 entries. It deletes no ROM file. The service can never import or delete a ROM file or move one out of the collection: only the shell asks for those.

## Testing

The developer mock (`ruya-platform-mock`, [Testing and debugging](testing-and-debugging.md)) serves the door with the image's manager-apps list, a scenario collection and controls to play the shell's part. The conformance runner (`ruya-platform-conformance`) has a case for every element above, among them the refusals: an app that is no manager, a manager the console did not launch, a standard profile's changes (`DeleteArtwork` among them), another profile's job, a denied `roms.manage`, oversized arguments, and a third-party app that must hear nothing. In the mock every system has one app, `Mock Emulator`, that nobody chose, and no game has a port; its `SetPlayApps` gives a system or a single game other apps and `StopLibrary` lets the library not answer, so `HasApp` true with `installed` false and every `failed` can be tried.

## Sources

Written on 2026-12-12 for RUY-1390 (`SetSystem` on 2026-12-23 for RUY-1872, ADR-048 A36; `HasApp`, `DefaultApp` and `ChooseDefaultApp` on 2026-12-23 for RUY-1817, ADR-048 A17 and A31, `services/ruya-platform/src/library1.rs`) against: `api/dbus/org.ruyaos.Platform1.xml` (the RomsManage interface, its admission, bounds and residual risk); `docs/specs/00-overview.md` ADR-048 A12, A12.1, A12.2 (points 6 and 7), A15.5 with amendments (k).6, (l) and (m).5; `image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.Platform1.conf` and `image/security-baseline.json` (`public_bus_doors`); `services/ruya-platform/src/roms_manage.rs`, `roms_manage_dbus.rs` and `limits.rs` (`MANAGE_ARGS`, `BUS_MESSAGE_MAX`); `services/ruya-platform/src/bin/ruya-platform-conformance/cases.rs`; dbus-broker `src/dbus/message.h` (`MESSAGE_SIZE_MAX`, tag v37 and main).
