# The ROM manager door (first-party only)

`org.ruyaos.Platform1.RomsManage` (*experimental*, Since 0; `api/dbus/org.ruyaos.Platform1.xml`) is the console's own door for managing its one ROM collection (ADR-048 A12, A12.1, A12.2, A15.5). The console's ROM Manager app uses it to list the collection, fix what the identification got wrong, delete entries and start imports from a USB drive. **It is not for your app.** The bus lets every app call it, but the service admits only the apps the console image lists, so every call from your app answers `not-allowed`, whatever you send. This chapter exists because the door is reachable from a sandbox: it says what the door does, who gets in, and what it costs a caller that is refused.

If your game or emulator needs ROMs, use the ROM door, [ROMs](roms.md): the player decides there what you may read.

## Why it is public, and why there is no sample

Two rules meet here (ADR-022, [The public surface](api-surface.md)). A first-party app may use only the public surface (rule 5, dogfooding), so the ROM Manager's door must be public. And admin actions are never public. The door keeps both: it is public in the sense that its elements are tagged, documented and covered by conformance cases, and its policy allows every profile user to call it; but its admission lets in only the image's manager apps, installed with the image itself into its read-only installation and listed in a file no app can extend. That is the tier-B exception recorded in [The public surface](api-surface.md) (rule 5 and the tier-B list).

There is no sample (ADR-048 A12.2 point 7): a sample would be an app the door refuses, so it could show nothing but `not-allowed`.

## Who gets in

On every member, in this order, before any argument is read:

1. The caller is a sandboxed app (else `not-an-app`) of the signed-in profile, within its call rate (a burst, then `rate-limited`, as for the other interfaces).
2. Its app id is listed in the image's `/usr/share/ruyaos/platform/manager-apps` (one id per line; today `org.ruyaos.RomManager`). An app cannot add itself.
3. The console launched this instance: at the time of the call there is a live launch record of that app id for its profile and instance. That record is the binding; a run the console did not start is refused whatever its files say. After a restart of the service a manager is refused until the session service grants its runs again.
4. Defence in depth: the instance's `.flatpak-info` says it was started from the image's read-only installation with the options the console passes, and nothing else (no extra filesystem, no development build, no extension the image did not ship, neither of the runtime nor of the app's own extension points such as `org.ruyaos.Platform`).
5. The profile is no guest.
6. The `roms.manage` permission is allowed for that profile and app ([Permissions and sandbox](permissions-and-sandbox.md#the-consoles-own-permissions-per-profile)): allowed while unset, and an admin may deny it.
7. For the changing members (`org.ruyaos.Platform1.RomsManage.FixMatch`, `org.ruyaos.Platform1.RomsManage.SetSetting`, `org.ruyaos.Platform1.RomsManage.Delete`, `org.ruyaos.Platform1.RomsManage.DeleteArtwork`, and the planned `Move`, `AddLocation` and `RemoveLocation`) the profile is an admin.

Anything else is `not-allowed`, the same answer for every reason, so a refused app learns nothing about the collection or the admission.

## What a refused call costs

Before admission a call costs the service its one message and that message's decoded arguments, nothing more: the system bus refuses a message larger than 128 MiB (dbus-broker's `MESSAGE_SIZE_MAX`; the service's D-Bus library refuses the same), and the door reads nothing of an argument into its own types until the caller is admitted. After admission a dictionary or value argument is checked first and copied only then: at most 4 keys of at most 16 bytes, texts of at most 256 bytes, arrays of at most 500 elements; a larger one is `invalid-argument`, and so is a `Delete` of more than 500 ids.

## The members

Reads, for every admitted manager:

- `org.ruyaos.Platform1.RomsManage.ListEntries`: a page of the collection (ManageEntry records), ordered by system, then title, filtered by system, ids, location or state. Each record carries `art`, the version token of the entry's box art (`""` for none; experimental; the picture itself comes from `OpenArt`).
- `org.ruyaos.Platform1.RomsManage.OpenArt` `(id s) -> (status s, art ah)` (experimental): the entry's box art as one read-only fd on `ok`, an empty array on any other status. A manager sees the whole collection, an entry that needs a system included, so the answer is `not-found` for an id no entry has (or one deleted since), `no-art` when the entry has no art now (its `art` is `""`: no need to ask), `invalid-argument` for an id that is none. The fd stays readable after the cover is replaced or removed; a new cover has a new `art` token, announced in `EntriesChanged` (`changed`), so cache a picture by its token and ask again when it changes. Each call holds one of the service's 512 fds in flight until its reply was sent (`rate-limited` past them). The limit a cover grid meets first is the call bucket every member counts against (each connection and each instance: a burst of 10 calls, then 2 per second): 40 covers asked at once are 10 `ok`, then `rate-limited`, about 15 s for the rest. So ask for the covers on screen only, cache each picture by its `art` token, and ask again after a pause on `rate-limited`, which changes nothing.
- `org.ruyaos.Platform1.RomsManage.ListSystems`: every system of the image with its entry count and bytes, as `a(ssut)` (id, name, entries, bytes). A catalogue record of the system's own facts is planned (RUY-1635); the struct stays as it is.
- `org.ruyaos.Platform1.RomsManage.Candidates`: what an entry could be, from its system's identification table.
- `org.ruyaos.Platform1.RomsManage.ListLocations`: where the collection lives; today `internal` only. Locations have opaque ids, never a path. A record counts `entries` (the games: entries that have a system) and `needs_system` (the entries that still need one) apart; `bytes` holds both.
- `org.ruyaos.Platform1.RomsManage.GetSettings`: the console-wide manager settings (`artwork`). With `artwork` on, the console looks up the box art of each identified entry online by the game's name in the identification data (never by a title the player set, and never sending a file): the libretro name of its system, the kind of picture and that name go to a public server (`raw.githubusercontent.com`) with the console's IP address, nothing about the player's files ([ROMs](roms.md#box-art-and-privacy), ADR-048 A14 point 3). An entry's `art` token changes when its cover arrives, so watch `EntriesChanged` (`changed`). A cover may never arrive (the console is offline, the game is not found, artwork is off, the cover store is full): its `art` then stays `""`. With it off nothing is looked up and the art already stored is still served.
- `org.ruyaos.Platform1.RomsManage.ListJobs`: the collection's import jobs, each with `mine` (the caller's profile started it).
- `org.ruyaos.Platform1.RomsManage.ImportAvailable`: whether a removable drive is mounted; no drive is read.

Changes, an admin's: `org.ruyaos.Platform1.RomsManage.FixMatch` (a match, a system or a title, one at a time; `busy` while an import runs), `org.ruyaos.Platform1.RomsManage.SetSetting` and `org.ruyaos.Platform1.RomsManage.DeleteArtwork` (experimental: every box art file goes, nothing else; the entries that had art come in `EntriesChanged` (`changed`) with `art` `""`, and with `artwork` on the console fetches them again; no card, the call itself is the act, so ask the player first in your own UI). DeleteArtwork is console-wide: the collection is shared by every profile, so the art goes for all of them. After `failed` the entries whose art was removed are still announced (what was removed stays removed). A repeat call is `ok` and, when no entry had art, sends no `EntriesChanged`. An fd `OpenArt` already gave you stays readable until you close it. The call counts against the same call bucket as every member; `rate-limited` changes nothing.

Requests, which return `ok` and a request id at once; the shell shows its own card or sheet over your app, acts itself and answers with `org.ruyaos.Platform1.RomsManage.ManageResponse`, sent to the calling instance alone. Your app is **not frozen** while the card is up: it keeps running, but it gets no keys and its controllers stay idle until the card closes, so do not wait on input meanwhile. The card shows only while your app is the one in front; while it is not (the Hub is open, a game or another app is in front) the request waits, and it shows when your app is in front again (the Delete card and the import sheet are built). A refusal is not shown by the shell: word the outcome yourself from the response.

- `org.ruyaos.Platform1.RomsManage.Delete` (an admin's): the player confirms; the entries leave the collection.
- `org.ruyaos.Platform1.RomsManage.StartImport` (anyone admitted but a guest): the shell's import sheet; the player picks the drive (when more than one is plugged in) and the systems. The response is `ok` with the import job's id when one started (follow it with `JobChanged` and `ListJobs`; the shell's toast tells the player to follow it in ROM Manager); `cancelled` when the player closed the sheet without importing; `busy`, `not-found` (the drive was unplugged) or `failed` when the import itself was refused and the player closed the sheet on that message; `not-allowed` at once for a guest; `not-found` at once for a `location` other than `internal` (the only one in v1). The sheet reads the drive only once it is shown over your app.
- `org.ruyaos.Platform1.RomsManage.Play` (anyone admitted but a guest; experimental): **no card**. The shell starts the entry as the Library's game `rom:<id>` with the app its player chose for it, the same way its own game page's Play does; with no app chosen yet, the shell comes to the front and its Play-with picker opens, the game starting on the player's choice (Back there returns to your app). The response is `ok` once the shell has taken the act (the game is starting, or the picker is shown: whether the game then runs is the shell's to show, not yours), `not-found` when the console's Games do not list the entry (yet), `no-app` when no installed app plays the entry's system (the console's candidate set for it is empty: show your own sentence, the shell shows nothing), `unavailable` when a file of the entry is on a drive that is absent, `failed` only when no game may start now (another game starting or a play being decided) or on an error. **Only the app in front may start a game:** ask from the player's own press of Play, while your window is the one in front; a call from an app behind a game or Home, under the shell's menu, or while the screen is covered is answered `failed` and nothing starts. A request of a profile that left the active seat is not answered by the shell; the door ends it `cancelled`. Your app keeps running behind the game.

One request per instance at a time (`busy`); a request ends with the shell's answer, after 600 s, with its instance, when its profile is no longer the active one (a switch or a lock) or is removed, or when `roms.manage` is denied (`cancelled`). A `cancelled` that comes because your profile left the active seat (a switch or a lock) does **not** prove the action did not run: if the player had already confirmed a delete it may finish, and an import the shell had started may go on. The collection tells the truth: after such a `cancelled`, list your entries again (`EntriesChanged` follows a delete) and check your jobs (`JobChanged`, `ListJobs`) before you tell the player nothing happened. A door that knows the action is running is planned (RUY-1756).

`org.ruyaos.Platform1.RomsManage.CancelJob` cancels a job: an admin any job, anyone else only the jobs their own profile started (`not-allowed` otherwise).

Signals reach only a manager instance that called `Register` (the lifecycle interface) and passes the admission again when the signal is sent; a third-party app never hears them:

- `org.ruyaos.Platform1.RomsManage.EntriesChanged`: entry ids added, removed or changed (all three empty: list again).
- `org.ruyaos.Platform1.RomsManage.JobChanged`: a job's record, at most twice a second, its final state always.
- `org.ruyaos.Platform1.RomsManage.ImportAvailableChanged`: a drive came or the last one went.

Declared and planned, not served yet (a call is the D-Bus error `UnknownMethod`; the signal is never sent): `org.ruyaos.Platform1.RomsManage.Move`, `org.ruyaos.Platform1.RomsManage.AddLocation` and `org.ruyaos.Platform1.RomsManage.RemoveLocation` (in-place locations, RUY-1420) and `org.ruyaos.Platform1.RomsManage.LocationsChanged`.

No record of the door carries a path, a mount or a volume; every record is rebuilt from its key table.

## Residual risk

The door is an admin's tool held by a service that every app can reach. The admission above is what keeps third-party apps out. What remains (accepted, ADR-048 A12): the service may ask the game data service to fix a match, change a setting or cancel a job with the admitted caller's admin flag, and to remove the box art (that call carries no caller at all: the admin check is the door's alone), so a compromised `ruya-platform` could change the collection's metadata, remove its box art and cancel its jobs as an admin would. It can never import, delete or move a ROM file: only the shell asks for those.

## Testing

The developer mock (`ruya-platform-mock`, [Testing and debugging](testing-and-debugging.md)) serves the door with the image's manager-apps list, a scenario collection and controls to play the shell's part. The conformance runner (`ruya-platform-conformance`) has a case for every element above, among them the refusals: an app that is no manager, a manager the console did not launch, a standard profile's changes (`DeleteArtwork` among them), another profile's job, a denied `roms.manage`, oversized arguments, and a third-party app that must hear nothing.

## Sources

Written on 2026-12-12 for RUY-1390 against: `api/dbus/org.ruyaos.Platform1.xml` (the RomsManage interface, its admission, bounds and residual risk); `docs/specs/00-overview.md` ADR-048 A12, A12.1, A12.2 (points 6 and 7), A15.5 with amendments (k).6, (l) and (m).5; `image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.Platform1.conf` and `image/security-baseline.json` (`public_bus_doors`); `services/ruya-platform/src/roms_manage.rs`, `roms_manage_dbus.rs` and `limits.rs` (`MANAGE_ARGS`, `BUS_MESSAGE_MAX`); `services/ruya-platform/src/bin/ruya-platform-conformance/cases.rs`; dbus-broker `src/dbus/message.h` (`MESSAGE_SIZE_MAX`, tag v37 and main).
