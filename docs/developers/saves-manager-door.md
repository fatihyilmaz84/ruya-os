# The saves door (first-party only)

`org.ruyaos.Platform1.SavesManage` (*experimental*, Since 0; `api/dbus/org.ruyaos.Platform1.xml`) is the console's own door to the player's save games and their older versions (ADR-067 point 4). The console's Saves app reads them through it and keeps a version for good. **It is not for your app.** The bus lets every app call it, but the service admits only the app the console image lists for it, so every call from your app answers `not-allowed`, whatever you send. This chapter exists because the door is reachable from a sandbox: it says what the door does, who gets in, and what a refused caller learns.

Your app's saves are files in its own folder: no call is needed to save, and the console finds them, shows them and keeps versions of them by itself. How to write them is [Saves](saves-and-data.md).

## Why it is public, and why there is no sample

As for [the ROM manager door](rom-manager-door.md#why-it-is-public-and-why-there-is-no-sample): a first-party app may use only the public surface, so its door is tagged, documented and covered by conformance cases; and what it does (reading what every game of the player saved) is for no third-party app, so its admission lets in only the image's own app. A sample would be an app the door refuses.

## Who gets in

The rule is the ROM manager door's, [in the same order and before any argument is read](rom-manager-door.md#who-gets-in), with these differences:

- `/usr/share/ruyaos/platform/manager-apps` names a door beside each app id. This one admits the app listed with `saves.manage` (`org.ruyaos.Saves`; the app itself is *planned*, RUY-2214). The ROM Manager is not admitted here, nor the Saves app there.
- The permission is `saves.manage` ([Permissions and sandbox](permissions-and-sandbox.md#the-consoles-own-permissions-per-profile)): allowed while unset. A profile may change its own; it is not an admin's alone.
- A temporary guest is not admitted: its saves go with it. A kept profile with the guest role is.
- No member needs an admin.

Anything else is `not-allowed`, the same answer for every reason.

**One profile.** Every answer is about the profile the door identified the caller as. No member takes a profile and no record names one. When another profile signs in while a call waits, the answer is `not-allowed`; when the caller's profile is still the one signed in and the saves service does not know it yet, it is `failed` ([below](#statuses-limits-and-what-to-do-again)).

## The members

| Member | Answers |
|---|---|
| `org.ruyaos.Platform1.SavesManage.ListGames` (`offset`, `limit`) | `total`, a page of SavedGame records (the newest change first), and on every page all SavesApp records and the SavesSummary: one call opens the app, whatever the number of games |
| `org.ruyaos.Platform1.SavesManage.ListSlots` (`game`, `offset`, `limit`) | the saves and states a game has now, SaveSlot records |
| `org.ruyaos.Platform1.SavesManage.ListVersions` (`game`, `offset`, `limit`) | its older versions, SaveVersion records, the newest first |
| `org.ruyaos.Platform1.SavesManage.ListDamaged` (`app`, `offset`, `limit`) | the versions of an app whose record cannot be read: which game they are of is not known, so no game lists them |
| `org.ruyaos.Platform1.SavesManage.ListJobs` | the profile's jobs, SavesJob records |
| `org.ruyaos.Platform1.SavesManage.Keep` (`game`) | "Keep a copy now": a job that makes a version the console never clears; when nothing changed since the newest version, that one is kept |
| `org.ruyaos.Platform1.SavesManage.SetKept` (`version`, `kept`) | a job: the console keeps the version for good, or its rules decide again when it goes. It undoes `Keep` and itself. For a damaged version, and one a newer console made, the answer is `ok` too, but the job ends `failed` (`damaged`, `unsupported`) and the version stays as it is |

A `limit` above 500 is `invalid-argument`. The records' keys are in the XML. How to read them:

- **Ids are opaque.** A game's and a version's id is 32 lowercase hex digits; no record carries a path or a file name of the console.
- **Six texts are the words of other apps and their makers:** `title`, `progress`, `app_name`, `app_version`, `system` and `slot`. Show each with `Text.PlainText`, never as markup and never as part of a rich text of your own. The door checks each again and leaves out one that breaks its rule: `title` and `progress` are one plain line of at most 80 and 120 characters, `app_name` and `app_version` of at most 120, `system` and `slot` have the form of an id.
- **`saved_at`, `play_seconds` and a slot's `size` may be anything.** They are numbers the app that saved wrote: a save may claim to be from next year or to be a thousand years long. Do not sort versions by them, and format them so that no value breaks a layout. `ListSlots`' `size` is what the slot's record says; only in a version (`slots`) did the console measure it. The `bytes` of a game and a version are the console's, and so is the `time` of a version. A game's `changed` is the newest time of its files, which its app can set.
- **An absent key says something.** `app_name` is absent when the library does not know the app (it was removed) or did not answer; `deleted_until` while the time is not known; of a damaged slot or version nearly everything is.
- **A word you do not know is a general one.** A later console may send a `kind`, `reason`, `status` or `state` that the XML of today does not list. Show "a job", "a version" or "it failed" for it, and drop nothing.
- **An empty list with `known` false says nothing.** Never show it as "no saves". While `listing` is true the saves are being read: say so, and `GamesChanged` follows. With `listing` false too they could not be read, and nothing follows by itself: say that, offer to try again, and call `ListGames` for it. The console starts a new read at the earliest a minute after the last one failed; until then the answer stays the same.

Restoring, deleting, closing a game that runs, deleting a version and the pictures are *planned* (RUY-2211, RUY-2214); the members come into the contract with them. The rule for them is settled: what can be undone and stays in the profile the app does at once; what cannot goes through a card of the shell.

## Statuses, limits and what to do again

| Status | When |
|---|---|
| `ok` | The other values say something; with every other status they are empty |
| `not-an-app` | The caller is no sandboxed app of a profile |
| `rate-limited` | Too many calls, of any interface of Platform1: a burst of 10, then 2 a second. There is one count for each connection and one for each running app; it is asked first and the call did nothing |
| `not-allowed` | The gate above did not let the app in, also because another profile is signed in, or none |
| `invalid-argument` | An id is not of its form, or `limit` is above 500 |
| `not-found` | `ListSlots`, `ListVersions`, `ListDamaged`, `Keep`, `SetKept`: there is no such game, app or version, or not any more, or the saves are not read (`known` false). `Keep` of a deleted game, which `ListGames` still lists, is `not-found` too |
| `running`, `too-large`, `unreadable` | `Keep`: the app of the game runs, is paused or starts; the game is above the size of one version; a folder of it cannot be read |
| `interrupted` | `Keep`, `SetKept`: a restore or delete of the app was cut off and is not mended yet |
| `busy` | `Keep`, `SetKept`: 32 jobs wait already |
| `failed` | The saves service did not answer, or does not know yet who is signed in |

A call whose arguments are not of the member's types gets a D-Bus error and no status. That a job failed is no status of the call: the call was `ok`, and the job's record has `status` `failed` and a `reason`.

- **`failed` may pass.** For a moment after it starts, the saves service does not know who is signed in. **So may `not-allowed`,** across a switch of profile. Keep what is on the screen, and ask again when `GamesChanged` comes, on `org.ruyaos.Platform1.Lifecycle.Resume`, or after a few seconds. After `rate-limited` wait half a second for each call you want to make.
- **After `Resume` read everything again,** the jobs too. No signal is sent to an app whose profile is not the one signed in, and none is sent later for what it missed.
- **After `failed` from `Keep` or `SetKept` the job may have been made.** Call `ListJobs` first, and ask the player again only when it is not there.
- **A job's id holds until the profile signs out or the saves service starts again.** Then the jobs are gone, also one whose end you did not hear, and an id may name another job. A `GamesChanged` with no ids comes after such a start, and for other reasons too: call `ListJobs` after each and go by what it lists. It has the last 16 that finished.
- **`JobChanged` may come before the reply that names the job.** Keep the records of ids you do not know yet until your own call has answered.
- **Known limit (RUY-2262):** when Platform1 itself starts again, your registration is gone and nothing tells you: you hear no signal until you call `Register` again. For a moment every call may be `not-allowed`, until the console has told Platform1 again which apps run.

### Signals

`org.ruyaos.Platform1.SavesManage.GamesChanged` (`games`) names the games of which a list says something else now; with no id it means "read everything again, the jobs too" (more than 500 games, a change of an app or of the summary, or the console's saves service started again). `org.ruyaos.Platform1.SavesManage.JobChanged` (`job`) carries a SavesJob record, at most twice a second per job, the final state always while the profile is signed in.

Both are sent to each connection of its own, never as a broadcast: only to an instance that called [`Lifecycle.Register`](fullscreen-and-lifecycle.md#lifecycle-events-experimental), that passes the whole admission again at that moment, and whose profile the signal is about.

## What a refused call costs and tells

One message and its decoded arguments. An app that is not admitted gets `not-allowed` with empty values, the same for good, bad and oversized arguments, for a game that is there and one that is not; its calls never reach the saves service, and it hears neither signal. Three other answers can come in its place, and they say as little: `rate-limited` once it calls too often, `not-an-app` when the caller is no sandboxed app, and a D-Bus error for arguments that are not of the member's types.

## In QML (experimental)

RuyaPlatform's `SavesManage` binds the door one to one: each method returns a call number and answers with `<name>Finished(call, status, ...)`; a D-Bus error, also that of a console without the service, is `failed`. With `RUYA_SERVICES=mock` it answers from saves that have one of everything the app must show (a damaged slot and a damaged version, a deleted game, an app whose data is one block, an app that runs, one with no room left, one that was removed). `mockState(state, on)` shows what passes or is rare: `listing` (the saves are still being read), `unread` (they could not be read), `low-disk`, `interrupted`, `versions-unknown` and `slots-not-listed`. `mockFire`, `mockAdmit`, `mockFail`, `mockHold`, `mockClear` and `mockReset` script the rest.

## Residual risk

A compromised `ruya-platform` could read the titles, progress texts and times of the signed-in profile's saves and keep or release a version for it. It could not read a save's bytes, reach another profile's saves (the saves service holds the signed-in profile's alone and refuses any other), delete a version or overwrite a save: the bus policy gives it seven methods, and deleting is not one of them. Releasing versions lets the console's own rules clear them in time.

## Testing

The developer mock (`ruya-platform-mock`, [Testing and debugging](testing-and-debugging.md)) serves the door over the same saves and admits `org.ruyaos.Saves` in an instance its `Launch` started. `StopLibrary` leaves the names out, `RestartSaves` plays a new start of the saves service, and `SetSavesState` switches the states of `mockState` above and `starting`, in which every call is `failed`. The conformance runner has a case for every element, among them the refusals: a third-party app, the ROM Manager, a Saves app the console did not launch, a denied `saves.manage`, another active profile, and three kinds of app that must hear nothing.

## Sources

Written on 2026-12-24 for RUY-2208 against: `api/dbus/org.ruyaos.Platform1.xml` (the SavesManage interface) and `api/dbus/org.ruyaos.Saves1.xml`; `docs/specs/00-overview.md` ADR-067 and ADR-048 A12.2, A15.5; `docs/specs/08-saves.md` section 4.2; `services/ruya-platform/src/manager.rs`, `saves_manage.rs`, `saves_manage_dbus.rs`, `limits.rs`, `door.rs` and `mock/saves.rs`; `services/ruya-saves/src/service.rs` and `jobs.rs`; `image/rootfs/usr/share/dbus-1/system.d/org.ruyaos.Platform1.conf`, `org.ruyaos.Saves1.conf` and `image/security-baseline.json`; `services/ruya-platform/src/bin/ruya-platform-conformance/cases/saves.rs`; `shell/kit/platform/SavesManage.h`.
