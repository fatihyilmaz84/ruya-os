# Testing and debugging

How to run your game on a RuyaOS machine, watch what it does, break it on purpose, and fix the usual problems. Most of this is plain Flatpak and systemd; the RuyaOS parts are where things live and how the console starts and stops your game.

*Checked against the code as of 2026-11-06; "Testing the Platform API off the console" as of 2026-11-23 (RUY-158); the controller and sound rows of "Common problems" as of 2026-12-27. Items marked **planned** are not built yet.*

## Get a dev machine

There is no downloadable image yet. You build one, or borrow one from a RuyaOS developer:

- **In QEMU on your PC:** build the image and a disk, then `smoke-test.ps1 -Work -Keep` (Windows host) or `scripts/run-vm.sh` (Linux): [`docs/dev-setup.md`](../dev-setup.md), "Build, disk, boot". The VM forwards SSH to `127.0.0.1` port 2222. Use `-Work` to keep profiles and installed games across boots.
- **On real hardware:** write the installer ISO to a USB stick ([`docs/dev-setup.md`](../dev-setup.md), "Installer ISO"). It erases every disk in the machine.
- Both carry the **developer SSH key** for `root`: create one with `ssh-keygen -t ed25519 -N "" -f ~/.ssh/ruyaos_dev` and put its public half in `image/bib/config.toml` before building. **A dev image is for test machines only**: anyone with the private key is root on it.

```sh
ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1
```

(Use `127.0.0.1`, not `localhost`: IPv6 breaks the forward.) Create a profile through the first-boot wizard first; games are launched for a profile.

## Install, run, stop, from SSH

Install a build: [Getting started](getting-started.md). To start the game for a profile exactly as the shell will (`p1` is the profile id from `Profiles1.ListProfiles`), and stop it:

```sh
runuser -u ruya-shell -- busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 Launch ss org.example.Game p1
runuser -u ruya-shell -- busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 ListRunning
runuser -u ruya-shell -- busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 Stop s ruya-app-ruya-p1-org.example.Game.service
busctl --system monitor org.ruyaos.Session1
```

`Launch` answers `ss "ok" "<instance>"`; the last command prints `AppStarted` and `AppExited` with the reason (`quit`, `crashed`, `killed`, `launch-failed`). The statuses `Launch` can answer instead are in the problems table below. Only `ruya-shell` and `root` may call the service; that is why the commands run as `ruya-shell`.

**Running `flatpak run` yourself** (as root, over SSH) is fine for a quick look, but it is not what the console does: it runs as root, with root's data directory, and it is not your profile's game. Use it for `--command=sh` and for quick output; use the commands above to test lifecycle and saves.

## Where things are

| What | Where |
|---|---|
| Profiles | Unix users `ruya-p<N>`; homes `/var/home/ruya-p<N>` (mode 0700, readable by root) |
| Your game, installed | `/var/lib/flatpak/app/<app-id>` (system-wide) |
| Your game's data | `/var/home/ruya-p<N>/.var/app/<app-id>/{data,config,cache}`; inside the sandbox the `$XDG_*` variables point at them |
| The unit | `ruya-app-ruya-p<N>-<app-id>.service`, in the profile's own systemd user manager; the sandbox is in `app-flatpak-<app-id>-<n>.scope` |
| Console logs | `journalctl -b --no-pager` |

Look at the unit from root (the `| cat` matters in scripts: a call over `-M` hands its stderr to PID 1, and SELinux only lets it write a pipe):

```sh
systemctl --user -M ruya-p1@.host status ruya-app-ruya-p1-org.example.Game.service 2>&1 | cat
systemctl --user -M ruya-p1@.host list-units 'app-flatpak-*' 'ruya-app-*' 2>&1 | cat
```

**Your game's own output** (stdout, stderr) goes to the unit's journal. One exception: the stderr of a Windows game in a `.play` package (Wine or Proton) does not; the journal gets only its last lines, and only when the game ends with an error soon after its start ([A Windows game that dies while it loads](play-packages.md#a-windows-game-that-dies-while-it-loads)). The filter the project uses for the shell is by user: `journalctl -b _UID=$(id -u ruya-p1) --no-pager | tail -50`. For a profile's game this is what `scripts/vm-sample-check.sh` tries and reports as a note, not a failure, when it finds nothing; **confirm on your first run** that your lines appear there.

## Inside the sandbox

```sh
flatpak run --command=sh org.example.Game                  # a shell in your sandbox
flatpak run --env=SDL_VIDEODRIVER=dummy org.example.Game   # one run with an environment variable
flatpak ps                                                  # running sandboxes
flatpak info --show-permissions org.example.Game            # your permissions as Flatpak sees them
flatpak override --show org.example.Game                    # overrides on top of them
flatpak kill org.example.Game                               # a hard kill, see below
```

Inside the sandbox `echo $XDG_DATA_HOME` shows your data directory and `find $XDG_DATA_HOME $XDG_CONFIG_HOME $XDG_CACHE_HOME -type f -mmin -5` shows what your game wrote in the last five minutes ([Saves and data](saves-and-data.md)).

## Break it on purpose

Test these before you publish; each takes a minute. (The sample's `scripts/vm-sample-check.sh` does 1, 3 and 4 for you.)

1. **Stop it as the console does.** Send `SIGTERM` to your game's own process, not to the `flatpak run` command: `kill -TERM $(pgrep -u ruya-p1 -x my-game)` (the process name is your binary's). Then look at the save. Or use `Session1.Stop`, which sends it to every process of the app. Stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s. Your game must save, exit with status 0 and be gone well inside 5 seconds; `AppExited` must say `quit`, not `killed` (a Stop alone gives `killed` only after the 30 s). In our test, sending `SIGTERM` only to the `flatpak run` command did **not** stop the sandbox, so that is not a valid test.
2. **Pull the plug.** `flatpak kill <app-id>` ends the sandbox at once, with no signal your game can handle (a real power cut is the same, or worse). Do it while the game is saving: add a long pause between writing the temporary file and renaming it in a test build, or just hammer the save button and kill. Start again: the previous good save must load. For a whole-machine cut, `quit` in the QEMU monitor (`127.0.0.1:4444`) ends the VM without a shutdown.
3. **Damage the newest save** (with `ruya-saves`: the `data-<n>` with the highest number): overwrite it with a few bytes and start the game; it must start from the one before it.
4. **Quit and start again**: the progress is still there.
5. **Uninstall and reinstall**: with "keep data" (the default) the save is still there; the Store does it with `Uninstall(id, false)`.
6. **No audio device, no controller, no network** (when you do not ask for it): the game starts and plays.
7. **A second profile**: it starts with an empty save of its own; the first profile's save is unchanged.
8. **Freeze it, as Ruya Hub does.** Opening the Hub freezes your game; the same call is available from a root shell on a dev machine (only root and the shell may call it, and the profile must be the signed-in one; it is the console's own call, not something your game uses). Take the instance from `ListRunning`:

```sh
busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 Freeze s ruya-app-ruya-p1-org.example.Game.service
sleep 600   # ten minutes; also try 10 seconds
busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 Thaw s ruya-app-ruya-p1-org.example.Game.service
```

   Then check what [Full screen and lifecycle](fullscreen-and-lifecycle.md) asks: nothing teleports or fast-forwards, your pause menu or reconnect runs, the online session recovers, and `Stop` on a frozen game (the service thaws it first) still ends in a save and exit status 0 within 5 seconds (stop sends `SIGTERM`; the service sends `SIGKILL` after up to 30 s; the player can Force quit from 5 s on (a console choice that may change), so save and exit within 5 s).

## Headless testing

A display is not needed to test logic and saves. SDL has dummy drivers:

```sh
flatpak run --env=SDL_VIDEODRIVER=dummy --env=SDL_AUDIODRIVER=dummy org.example.Game
```

Engines have headless modes too (`--headless` in Godot). The sample game has `make test`, a unit test of its save code with no SDL, which also runs inside the Flatpak build.

## Testing the Platform API off the console

*Experimental, like the API ([Lifecycle events](fullscreen-and-lifecycle.md#lifecycle-events-experimental)). Tried on Ubuntu 24.04 and Fedora 44.*

You can call the [Platform API](api-surface.md) on any Linux PC, without a console: the **developer mock**, `ruya-platform-mock`, serves `org.ruyaos.Platform1` on your session bus. It is one program that needs nothing installed (x86_64). Three scenarios are ready to run, from the folder the program is in:

| You are writing | Start this and leave it running |
|---|---|
| A game that saves when the console asks | `./ruya-platform-mock --scenario scenarios/saves.json` |
| An emulator, or a game that asks for a ROM | `./ruya-platform-mock --scenario scenarios/roms.json` |
| A game for several players | `./ruya-platform-mock --scenario scenarios/players.json` |

Then start your game in a second terminal. It talks to the system bus, as on a console; this points it at the mock:

```sh
DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS ./my-game
```

Each scenario file says at its top what you can do next from a third terminal (`./ruya-platform-mock fire stopping 5000`, `./ruya-platform-mock answer once <id>`). For the ROMs the mock prints a line per entry when it starts: its id, which `answer` and `launch` take, and its primary SHA-1, which a `hash` request sends:

```text
ruya-platform-mock: the ROM entries (id, primary SHA-1, system, title):
  11111111111111111111111111111111 sha1 d08e0df549ca7cf74f095aeeb6cd1b852d5fc829 nes "One File"
```

A download with the mock and `ruya-pack` is **planned**. Today you make them from the RuyaOS repository, with [rustup](https://rustup.rs) and a C compiler (it only links); the two programs and the scenarios are then in `output/dev-tools`, and you can copy them to any x86_64 Linux PC:

```sh
rustup target add x86_64-unknown-linux-musl
bash scripts/dev-tools.sh build output/dev-tools
```

The mock is not a copy of the console's rules: it runs the console's own service code (the same statuses, the rate limit of 10 calls, the limit of 8 registered connections per instance, the `SaveDone` rules, the per-app permission), and replaces only what a PC does not have. On a console the caller's app, instance and profile come from its Flatpak sandbox; with the mock they come from a **scenario file**:

```json
{
  "profile": "p1",
  "profiles": ["p1", "p2"],
  "active": "p1",
  "default_app": "demo",
  "apps": {
    "demo": { "app_id": "org.example.Game", "instance": "1" },
    "other": { "app_id": "org.example.Other", "instance": "2" }
  }
}
```

Every process that connects is the app named by `RUYA_MOCK_APP=<name>` in its environment, or the `default_app` without it; a name the file does not have makes it an unsandboxed caller (`not-an-app`). Every caller belongs to `profile`; `active` is the signed-in profile. `comment`, a list of lines, is for whoever reads the file (JSON has no comments of its own); an entry of `entries` below may have one too. The mock runs on Linux only (it reads `/proc`). Where your D-Bus daemon does not pass the caller's process descriptor (`ProcessFD`; Ubuntu 24.04's does not) the mock finds the caller by its process id and says so at start. Only the mock does that: a console refuses such a caller.

In a test, use a private bus, so nothing else on your desktop sees it:

```sh
dbus-run-session -- sh
mock=./ruya-platform-mock
$mock --scenario my-scenario.json &
$mock wait
# Your game talks to the system bus, as on a console; point it at this bus:
DBUS_SYSTEM_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS ./my-game &
$mock fire resume 1500            # Resume(1500) to the default app; --app <name> for another
$mock fire background
$mock fire stopping 5000          # waits; prints saved, timeout or not-registered
$mock launch "" 00112233445566778899aabbccddeeff   # the console starts the default app with that ROM ("" for none); not ok: exit 1
$mock switch-profile p2           # another player signs in: Register is not-allowed now
busctl --user call org.ruyaos.Platform1 /org/ruyaos/Platform1 org.ruyaos.Platform1.Manage SetPermission sssb p1 org.example.Game lifecycle false
```

`fire` sends what the console sends (the same as `Manage.NotifyLifecycle` with your app's scope) and prints the console's answer; the last line is the player turning lifecycle events off for your app (Settings > Privacy, planned). `$mock fault Register not-allowed` makes `Register` answer a wrong status on purpose (`$mock fault Register` ends it), to check that your test or your app notices. An app of the scenario is one instance until it ends: `$mock fire ended 0` is the console's "your instance has gone", and what the instance held goes with it (a "this time" grant, a launch ROM). The app's **next run is a new instance**, as on a console: the same app id, another instance id and so another scope, so a process you start after the `ended` is the app's second run, and `Launch` of it (`$mock launch <app> <rom id>`, the console starting your app with a ROM, `""` for none; it prints the answer and exits 1 when that is not `ok`) is answered `ok`. A launch record that arrives late for the run that ended is refused by the service, never given to the next run; through the mock's `Launch` you cannot send one, because it names the app and so reaches the app's next run. `EndLaunch` ends the launch and not the instance (its registration stays), so a `Launch` after it is still refused until `fire ended`. Another app's scope never changes; the first run keeps the instance id of the scenario file, and a later run's id is that id followed by the run's number. What the mock does **not** do: freeze your process (stop it with `kill -STOP` and `kill -CONT` to see your clock gap), run a sandbox, or send anything by itself (nothing happens until you `fire`).

**Players** (RUY-2362, [Who is playing](players.md)): the mock serves `org.ruyaos.Platform1.Players` over seats of its own. Seat 1 is the `active` profile's. The scenario's `players`, a list of `{ "slot": 2, "profile": "p2" }`, sit there at start (slots 2 to 4, a profile in one seat only), and `colors` gives a profile the colour it chose: an id of the console's list (`/usr/share/ruyaos/looks/looks.toml`, such as `blue`), `""` for a guest's grey, and the list's first colour for a profile you leave out. While it runs: `$mock join 3 p3` (a profile of the scenario sits down; whoever sat there is out), `$mock leave 3`, `$mock away 1 on` and `off` (the seat's controller), and `$mock input off` and `on` (the console does not know the seats: seat 1 alone). `$mock switch-profile p2` empties the seats 2 to 4, as on a console. Each prints the answer; `invalid-argument` for a seat that cannot be.

**ROMs** (RUY-1357, RUY-1307): the mock also serves `org.ruyaos.Platform1.Roms` over the collection your scenario names in `entries` (experimental: the format may still change):

```json
{
  "entries": [
    { "id": "00112233445566778899aabbccddeeff", "system": "psx", "title": "My Disc", "primary": 1, "discs": 2,
      "members": [ { "name": "My Disc.m3u", "text": "My Disc (Disc 1).bin\nMy Disc (Disc 2).bin\n" },
                   { "name": "My Disc (Disc 1).bin", "file": "roms/disc1.bin" },
                   { "name": "My Disc (Disc 2).bin", "file": "roms/disc2.bin" } ] }
  ]
}
```

(the key goes into the scenario file beside `apps`)

Each entry has an `id` (32 lowercase hex), a `system` of the console's system list (`/usr/share/ruyaos/systems.toml`; the mock has the image's list built in), optionally a `title` (default: the first member's name without its extension) and a `region`, and 1 to 128 `members`, each a plain file name (no `/`, no control character, unique in the entry) with either `file` (a path, relative to the scenario file's folder) or `text` (the bytes themselves). `primary` (default 0) is the member whose SHA-1 is the record's hash, the one a console identifies the entry by. The members are in the order a console serves them ([ROMs](roms.md#sets-multi-disc-and-multi-track-games)): a set of more than one member starts with its descriptor (a `.m3u`, `.cue` or `.gdi`) and its `primary` is one of the files after it, never the descriptor; a single file's `primary` is 0. `discs` (default 1) is the entry's disc count, which `ListRoms` serves as the record's `discs` ([ROMs](roms.md#sets-multi-disc-and-multi-track-games)): the mock holds it to the console's rule given there, and refuses a scenario that breaks it or gives a negative number, a string or a fraction. The mock copies the members into its state folder, read-only, and computes their sizes and SHA-1s from those bytes, so what `OpenRom` hands your app is exactly what `ListRoms` describes; a scenario with an entry it cannot serve is refused at start with the reason. Without `entries` the collection is empty. A console's bus passes up to 253 descriptors in one message, a plain `dbus-run-session` bus 16: for an entry of more than 16 members, start the private bus with a configuration that includes your distribution's `session.conf` and sets `<limit name="max_message_unix_fds">253</limit>`, as `scripts/conformance.sh` does.

You answer a request as the player would, without a shell: `$mock answer once 00112233445566778899aabbccddeeff` waits (10 s, `--wait <s>`) for the one request waiting (`--app <app id>` when several apps ask) and answers it; `always`, `deny` and `cancel` work as on a console. As there, a `hash` or `pick` request goes on only once the console knows what it started your app with, or 8 s after your app's first call ([ROMs](roms.md)): run `$mock launch "" ""` before your app asks and there is no wait. With `always` and `once` you name the entries the player grants: for a pick the ones picked, for a hash request every entry of its system whose primary SHA-1 is one the app sent, no more and no fewer (anything else is `invalid-argument` and the request stays open); `deny` and `cancel` take none. An entry's primary SHA-1 is the plain SHA-1 of its primary member's bytes, `sha1sum` of that file (the value the mock prints at start and `ListRoms` reports as its `hashes.sha1`); of a single file with a copier header (a `snes` file of 512 bytes over a multiple of 1024) it is the SHA-1 of the bytes after it, and `ListRoms` reports the `header`, as a console does ([ROMs](roms.md#listing-and-opening)). The same with busctl: `busctl --user call org.ruyaos.Platform1 /org/ruyaos/Platform1 org.ruyaos.Platform1.Manage ListAccessRequests` shows the request and `AnswerAccess ssas <request> once 1 00112233445566778899aabbccddeeff` answers it. A stored answer needs no request at all: `busctl --user call org.ruyaos.Platform1 /org/ruyaos/Platform1 org.ruyaos.Platform1.Manage SetPermission sssb p1 org.example.Game rom.<sha1> true` is the player's earlier `always` for that hash, so a hash request for it is answered without a card (after the same wait for what the console started your app with; `$mock launch "" <entry id>` with one of several allowed entries gives your app that one only). `false`, or `ClearPermission sss p1 org.example.Game rom.<sha1>`, withdraws it: the next `OpenRom` of an entry it gave is `not-allowed`, while the descriptors your app already holds keep reading. `$mock remove-entry <id>` takes an entry out of the collection, as a player deleting it would (an id your app still holds then answers `not-found`). `$mock deliver-cover <id>` gives an entry a new box art cover under a new `art` token, as the console's cover fetch does (the scenario entry's `art`, `{"file": ...}` or `{"text": ...}`, is its cover from the start; without one the cover is a few placeholder bytes, no image): until then a token never changes, so your app's cache keyed by it can be tested both ways. A scenario entry whose `system` is `""` is one that needs a system: `ListRoms` never lists it, and `OpenRomArt` answers it as an id that does not exist.

**The ROM manager door** (RUY-1390; first-party only, [The ROM manager door](rom-manager-door.md)): the mock serves `org.ruyaos.Platform1.RomsManage` too, over the same collection, and admits the image's manager app (`org.ruyaos.RomManager`) only in an instance the mock's `Launch` started, as a console does; your own app gets `not-allowed` from every call. The control interface (`api/dbus/org.ruyaos.Platform1Mock.xml`) plays the shell's and the game data service's parts: `AnswerManage` answers a manager request, `SetAdmin sb p1 false` makes a profile standard (`true` an admin; the scenario's `admins` is only the start), `StartJob s p2` starts an import job for a profile, `StartMove ss p1 internal` a move of games (the drive of `SetDriveLocation` by its id in `ListLocations`), `FinishJob` ends one (an `ok` import counts 3 added, 1 duplicate, 4 not games and 2 problems, an `ok` move 3 moved and 2 problems; a failed or cancelled one counts 0, but on a console it counts what it reached, so do not take 0 for granted), `SetImportAvailable b true` plugs in a drive, `SetDriveLocation ss present <entry id>` puts that entry on a location on a drive (`read-only`: nothing can be written there; `absent`: unplugged, the entry stays listed with `available` false; `none ""`: no such location again) and sends `LocationsChanged`, `SetPlayApps sass system:nes 2 "One" "Two" "One"` gives a system its apps by title with the chosen one last (`rom:<entry id>` gives one game its ports, chosen `""`; the mock keeps one choice per system for all profiles, a console one per player; `AnswerManage` with `ok` on a `choose-default-app` request chooses the system's first app that is not already the chosen one; `ok` on a `move` request starts a move job, on `add-location` it puts the drive of `SetDriveLocation` there with no job, on `remove-location` it takes that drive and its entries out of the collection; an `ok` for a location the mock does not have answers `not-found` to you and the request stays open; any other answer changes nothing. On a console an `ok` may come with a job or without one for `move` and `add-location`: follow the job when there is one, and do not assume it is empty) and `StopLibrary b true` lets the library not answer. Call them with `busctl --user call org.ruyaos.Platform1Mock /org/ruyaos/Platform1Mock org.ruyaos.Platform1Mock <method> <signature> <arguments>`.

**The saves door** (RUY-2208; first-party only, [The saves door](saves-manager-door.md)): the mock serves `org.ruyaos.Platform1.SavesManage` over the saves of `services/ruya-platform/src/mock/saves.rs`, which the scenario's `profile` has, and admits the image's Saves app (`org.ruyaos.Saves`) as it admits the manager app above. `RestartSaves` plays a new start of the console's saves service (a `GamesChanged` with no ids), `SetSavesState sb listing true` switches on what passes or is rare (`starting`, `listing`, `unread`, `low-disk`, `interrupted`, `versions-unknown`, `slots-not-listed`; `false` switches it off), and `StopLibrary` leaves out the names of the apps.

`samples/platform-demo` (C, sd-bus, CC0) is the smallest app that uses all of it; its `make test` runs it with no service at all, then against the mock: a clock gap, `Resume`, a second player who joins and leaves, and a `Stopping` answered with a save and `SaveDone`. `samples/rom-reader` (C, sd-bus, CC0) does the same for the ROM door: its `make test` asks for a pick that `answer once` grants, reads the cue set it was given and checks every member against its record, reads it again as what its instance holds, and runs on when there is no service or the player says no. `samples/chip8` (C, SDL3, CC0; `ruya-roms`, `ruya-saves` and `ruya-lifecycle`) tests an emulator the same way, without a window (`chip8 --headless <frames>` prints the display's hash): a pick that `answer once` grants, the display after 60 frames, a stop and a start that goes on where it left, a damaged save, `fire stopping` answered with a save and `SaveDone`, a SIGTERM alone, a launch with no ROM (it waits its 5 seconds, then asks), a launch whose ROM the mock grants late (`$mock launch`: the player reads it on `Roms.HeldChanged`, without asking), and a player who says no or a ROM that does not fit. The console answers one app instance a burst of 10 calls and then 2 a second, so a test that starts the app again and again waits between runs (`settle` in its `tests/session.sh`). **Conformance:** `bash scripts/conformance.sh` (from the repository) runs the console's conformance cases against the mock: every public element, valid calls and the abuse cases (an unsandboxed caller, a flood, a ninth connection, `SaveDone` without or after its `Stopping`, an inactive profile, the capability turned off during the run, no signal to another app or profile; for the ROM door a pick granted once and opened as one set, a request the app cancels, `OpenRomArt` outside a grant (an existing, a missing and a needs-system id alike, `OpenRom` of a needs-system id too), after the launch's end, of a held entry without a cover, after `deliver-cover` (an fd kept from before still reads), while the profile is not the active one, after the entry was deleted, and its flood, three hash requests that answer alike and ask the collection nothing, a three-member set with each descriptor a read-only regular file, a set of 128 members (a cue and 127 tracks) in one reply, an ungranted and a missing id that answer alike (`not-allowed`, the collection asked the same), `not-found` only for a held entry that is gone, a withdrawn `always` that stops the next `OpenRom` while a held descriptor still reads, a set with more files than the app's `max_fds` (`too-many-fds`), a scope with a control character, and an `OpenRom` flood that is `rate-limited`). The run's private bus passes up to 253 descriptors in one message, as the console's dbus-broker does (a plain session bus passes 16). It prints `PASS` or `FAIL` per case and `CONFORMANCE: n/m`, or `CONFORMANCE: NOT RUN` with the reason when it cannot run; a check that did not run is never reported as passed. The same run against a console's own service is **planned**.

**QML apps (planned: the `RuyaPlatform` module reaches apps with the runtime extension, Kit-3).** The QML bindings (`Lifecycle`; RUY-1407) carry a mock of their own, so an app's Qt Quick tests run offscreen with no bus at all: with `RUYA_SERVICES=mock` (the default off Linux) the singleton answers as the service does (`Register` and then the events; `SaveDone` `not-registered` before a `Register`, `not-allowed` without a `Stopping` before it). Your test plays the console with the same words as the mock above: `Lifecycle.mockFire("resume", 1500)`, `mockFire("background")`, `mockFire("stopping", 5000)` (sent only after your `registerInstance()`), `Lifecycle.mockFail("Register", "not-allowed")` (`mockFail("Register", "")` ends it) and `mockReset()`. Each `tst_*.qml` file gets a fresh engine, so a fresh, unregistered connection. On Linux the bindings talk to the system bus; point them at the developer mock with `DBUS_SYSTEM_BUS_ADDRESS` as above.

## Common problems

| Symptom | Cause and fix |
|---|---|
| The game is not in the Games row | The *desktop entry* needs `Categories=Game;` (the metainfo's category is another file); it must be installed **system-wide** (`flatpak install --system`; `--user` installs are not seen); wait a few seconds (the list refreshes every 2 s) |
| `Launch` answers `unknown-app` | Not installed system-wide: check `flatpak list --system --app` |
| `Launch` answers `unknown-profile` | The profile id is wrong; use an id from `Profiles1.ListProfiles` |
| `Launch` answers `already-running` | One instance per profile and app; `Stop` it first |
| `Launch` answers `invalid` | The app id is not a valid Flatpak id |
| `AppExited` with `launch-failed` or `crashed` right after start | Read the journal. If the unit's journal says `no instance id`, `malformed instance id` or `instance scope not active`, the console stopped the run because it could not identify it (`launch-failed`, not the app's fault). A frequent cause is no display: the app lacks `--socket=wayland` (an X11-only app gets a private X server: the journal of its unit says `ruya-session x11: <id> runs on display :N`, or why it did not start), or the journal says `ruya-session x11: the X11 bridge stopped: ...` (the X11 bridge, the satellite or its Xwayland, died under the running app; the app ends `crashed` even when it exited 0), or its window came while its profile was not the signed-in one (the shell's journal says `ruya-compositor: refused ... of uid N`). A `.play` whose launcher stopped before the game for a reason the player can act on (a failed setup step, a `${rom}` that got no ROM; [the list](play-packages.md#when-your-game-does-not-start)) ends `launch-failed` with a `LaunchFailed` signal naming its code just before, and the unit's journal says `<id> could not start: <code>` (ADR-060) |
| No window, no picture | The same causes: the app lacks `--socket=wayland`, or its profile is not the signed-in one (look for `ruya-compositor: refused` in the shell's journal) |
| The game does not see the controller | The controller has not joined as a player, or your game does not open pads that arrive later (hot-plug): [Controller input](controller-input.md) |
| No sound | The app lacks `--socket=pulseaudio`, or it asks for PipeWire's own API, which profile apps are not offered: [Audio and video](audio-and-video.md) |
| Install fails with `missing-runtime` | The machine is offline or cannot reach Flathub; the runtime is fetched on install |
| Install or update ends `refused` | Your app asks for a folder and one below it, or for more than an app's override may hold; the journal of `ruya-store` names it. See [Permissions and sandbox](permissions-and-sandbox.md) |
| Install fails with `signature` | The remote is unsigned or its key is wrong; see [Publishing](publishing.md) |
| `AppExited` says `killed` | The game ignored `SIGTERM` for 30 seconds, the player chose Force quit (offered from 5 s on), or something else killed it; fix the save and exit path so it is done within 5 s |
| Saves are gone after reinstalling | The data was deleted ("also delete my data" on uninstall), or the game wrote saves in the cache directory; [Saves and data](saves-and-data.md) |
| A save is half written after a kill | The save is not atomic; [Saves and data](saves-and-data.md) |
| `systemctl --user -M ...` hangs or says "Connection reset by peer" in a script | stderr must go to a pipe: `2>&1 | cat` |

## Checklist

- [ ] The game runs from a clean install on a dev machine, for a profile, through `Session1`.
- [ ] You sent it `SIGTERM` the way the console does and it saved and exited with status 0 in a second or two.
- [ ] You killed it during a save and the next start loaded the previous save.
- [ ] You froze it for 10 seconds and for 10 minutes and thawed it, and it resumed sanely (clamped time, network checked).
- [ ] A damaged newest save falls back to the one before it.
- [ ] It runs with no audio device and with no controller, and starts headless for your own tests.
- [ ] You looked at the unit's log and it says nothing alarming.

## Sources

Checked on 2026-11-06 against: `docs/dev-setup.md` (dev image, SSH, VM, monitor port, `-Work`, installer ISO); `scripts/vm-session-check.sh` and `scripts/vm-sample-check.sh` (the `Session1` calls, the unit and scope names, the `2>&1 | cat` pitfall); `api/dbus/org.ruyaos.Session1.xml` (statuses); `services/ruya-session/src/spawner.rs` (`unit_name`, `scope_pattern`), `session.rs`; `services/ruya-library/src/watch.rs` (2 s refresh) and `flatpak.rs`; `docs/specs/03-services-and-apps.md` sections 4.1, 4.3 (job error statuses); `image/CLAUDE.md` (the `-M` stderr rule); `flatpak run --command=sh`, `--env`, `ps`, `kill`, `info --show-permissions` and `override --show` run on the sample (Flatpak 1.18.4, WSL), including a SIGTERM to all sandbox processes (saved, 3 of 3), to the game only (saved) and to `flatpak run` only (the sandbox kept running), and `flatpak kill` (no save line). Not run on a RuyaOS machine yet: the journal filter for a profile's game, `list-units` over `-M` (the sample check, a lead run, will show). Updated on 2026-11-23 for RUY-158 against `services/ruya-platform/src/mock.rs`, `src/bin/ruya-platform-mock.rs` and `src/bin/ruya-platform-conformance/`, `api/dbus/org.ruyaos.Platform1Mock.xml`, `scripts/conformance.sh` and `samples/platform-demo`; the mock and the runner were built and their unit tests run on Windows, their Linux runs (the mock on a bus, the conformance run, the sample's `make test`) were not run when this was written. Updated on 2026-11-29 for RUY-1357 (the ROM door in the mock, its four conformance cases) against `services/ruya-platform/src/mock.rs` (`MockGameData`), `src/roms_dbus.rs` and `api/dbus/org.ruyaos.Platform1.xml`; built and unit-tested on Windows, the Linux runs not run when this was written. Updated on 2026-12-05 for RUY-1307 (the scenario's `entries`, `answer` and `remove-entry`, the new conformance cases, the bus's descriptor limit) against `services/ruya-platform/src/mock.rs`, `src/grants.rs`, `src/bin/ruya-platform-mock.rs`, `src/bin/ruya-platform-conformance/` and `scripts/conformance.sh`; built and unit-tested on Windows, the Linux runs (the conformance run, `vm-platform-check.sh roms`) not run when this was written. Updated on 2026-12-05 for RUY-1308 (the scenario's member order, `samples/rom-reader`) against `services/ruya-platform/src/mock.rs` (`entry_problem`) and `samples/rom-reader/tests/session.sh`; the sample's `make test` not run on this Windows host when this was written. Updated on 2026-12-28 for RUY-2460 (the static programs, the ready scenarios, the listing, a bus without `ProcessFD`) against `scripts/dev-tools.sh`, `services/ruya-platform/scenarios/`, `src/mock.rs` and `src/identity.rs`; the programs were started in clean Ubuntu 24.04 and Fedora 44 containers, and `make test` of platform-demo, rom-reader and chip8 ran on Ubuntu 24.04's own bus.
