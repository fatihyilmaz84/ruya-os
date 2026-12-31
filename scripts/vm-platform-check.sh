#!/usr/bin/env bash
# modes: check clean grantsjudge identity deputy perms players romlaunch roms rom-reader chip8 sandbox sandbox-grants imageinst manage
# needs: profile check identity deputy perms players romlaunch roms rom-reader chip8 sandbox sandbox-grants imageinst manage
# (these call the door as the signed-in profile's app, RUY-1129; vm-queue.ps1 reads this line)
# Checks ruya-platform (org.ruyaos.Platform1, the one door for sandboxed apps; ADR-022, RUY-157) inside a
# running VM, as root, with a profile signed in (vm-queue.ps1 signs one in). It builds a local Flatpak
# repository with two test apps whose only bus permission is --system-talk-name=org.ruyaos.Platform1 (and
# a copy of the image's python3 in the test runtime, to run vm-platform-probe.py and vm_dbus.py), launches them through
# Session1 as ruya-shell, and checks:
#   - the unit is active and its exposure is printed (vm-security-check.sh holds it to the baseline);
#   - the identity helper (ADR-022 decision 4, RUY-1129; also mode `identity`): the door's CapBnd, CapEff,
#     CapPrm and CapAmb are 0; ruya-platform-identify.socket listens, 0600 ruya-platform; the helper's
#     bounding set is exactly CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE (configured, and measured on a live
#     helper held by a request of the door's user); a request of the door's user is answered, root is
#     refused (not-the-door), a profile user cannot connect;
#   - the door's own user (ADR-047, RUY-1137; also mode `identity`): every uid of the running door is
#     ruya-platform's and its StateDirectory is 0700 ruya-platform; as that user Profiles1's ListLooks and
#     ActiveProfile answer (its per-method allow-list), its ListProfiles and ListGuests (the names on this console,
#     RUY-74) and an admin method of Profiles1, Store1 and Update1 are AccessDenied by the bus policy, and /var/lib/ruyaos/profiles (the PIN store) cannot be read;
#   - each app's Register through xdg-dbus-proxy answers "ok" (identity from the connection, the recipe of
#     RUY-157 step 1, the files read by the helper under its two capabilities and SELinux), and the
#     helper's journal shows the reads;
#   - the confused deputy (also mode `deputy`): as the profile user, /etc/shadow bound onto /.flatpak-info
#     (bwrap, an unprivileged user and mount namespace) in a matching transient scope: Register is
#     "not-an-app", the helper logs "not-owned, nothing read" and the door "flatpak-info not-owned";
#   - from inside the sandbox Manage (ListPermissions, SetPermission, NotifyLifecycle) is AccessDenied by
#     the bus policy, and Profiles1, Session1 and Input1 are not reachable at all;
#   - root's NotifyLifecycle "resume" reaches app A as a unicast Resume with the value, and app B hears
#     nothing; "stopping" reaches A, A's SaveDone settles it as "saved";
#   - ruya-session's own path (RUY-1099): a Freeze and Thaw of A through Session1 gives A a Resume, B none;
#   - an unsandboxed process of the profile user is "not-an-app"; the user nobody cannot call Manage;
#   - the player turns lifecycle off for A: NotifyLifecycle answers "not-registered", a new instance of A
#     is refused ("not-allowed"); turned back on at the end;
#   - Session1.Stop of A sends Stopping and A's SaveDone answers it (the stop waits for it).
# Mode `perms` (RUY-1154, ADR-048 A3 and A10): ListCapabilities as the shell lists the six families
# (a(ssb)); as the shell a ROM key is set, listed, cleared and gone from the list, and a key of no family
# (bios.psx) is invalid-argument; a roms.<system> key is checked against the image's systems.toml (roms.nes
# is ok, roms.zzzzz is invalid-argument, RUY-1295); roms.manage as the shell is not-allowed unless the signed-in profile is
# an admin, as root it is ok; GrantLaunch and EndLaunch are root only (the shell gets AccessDenied); a Launch of A
# makes ruya-session send A's launch record once it identified A's scope ("launch record of A (rom none)", bound to
# A's instance, RUY-1455); a second GrantLaunch for A's scope is invalid-argument, one for another instance's
# scope of A is ok and never binds to A; A's run end ends its launch ("the launch ended", EndLaunch, RUY-1630) and
# drops it ("ended, 0 grant(s) dropped").
# Mode `players` (RUY-2362, ADR-022 "who is playing"): Platform1.Players from a sandbox. Two profiles are made for the
# seats 2 to 4 and ruya-inputd runs with a 5 s seat hold (RUYA_SEAT_HOLD_SECS, a runtime drop-in as in vm-input-check.sh
# seathold). A asks once and follows (vm-platform-probe.py with "players" in its data folder), B only registers; both are
# started by flatpak itself, not through Session1: a test pad opens the shell's "Who's playing?", which freezes the app
# Session1 has in front, and an app that Session1 does not know is never frozen. vm-input-probe.py table holds the pads.
# A must see, in this order: seat 1 with player 1's colour and then its controller; a second player in the colour that
# profile has; another person on the same pad as an empty seat 2 first; that pad gone as "away" and, after the hold, an
# empty seat; a LeavePlayer; ruya-inputd stopped as seat 1 alone and, started again, the players the shell seats again;
# another profile signed in, of which A hears nothing, and A's own back, when it is told that seat 2 is empty;
# ruya-platform restarted, after which A asks again because the name has a new owner. Every record is exactly the
# contract's seven keys with "Player <n>" (else the probe writes "players BAD"). Neither the app's log nor the door's
# journal names a profile that was made, its names or a pad's id; B hears nothing; Input1 is closed to the app, and the
# door's own user may call ListPlayers and not JoinPlayer. The profiles, the drop-in, the pads and the apps are removed at the end.
# Mode `romlaunch` (RUY-1414, ADR-048 A13.3-4): vm-roms-check.sh seed plants its nes entries (it must be next to
# this script); with no emulator of nes LaunchItem("rom:<id>") as the shell is "no-app"; A built as an emulator of
# nes (x-ruya-systems in its metainfo) is Library1's only candidate, and LaunchItem is still "no-app" with no record
# with the ROM sent to the door and A not started; after SetPlayWith system:nes A it is "ok", A's ListRoms("held")
# lists exactly that entry (at once, or after Roms.HeldChanged when the record, sent once ruya-session identified
# A's scope, came after A's first call: RUY-1455), the door's journal has exactly one "launch record of A (rom
# <id>)" bound to A's scope, ListRunning names the ROM as A's item; a second LaunchItem is "already-running" with
# no second record; ruya-platform restarted with A live gets the record again from ruya-session, and A's first call
# 65 s later finds the ROM held (a second bind); ruya-session restarted adopts A with rom:<id> (its unit's
# Description) and the door logs "the same launch record of A again (rom <id>), kept" (RUY-1640, ADR-048 A15
# amendment k); after 14 s reported in front (ReportPresence), a process of the profile joined into A's scope
# (root writes its pid into the scope's cgroup.procs) and A's run unit stopped, the door logs "the launch ended, its rom
# dropped" for A's scope, A hears HeldChanged and lists nothing, and the run is still listed (RUY-1630, ADR-048 A15
# amendment e); after a Stop, ListSessions names the ROM and the door logs "ended, 0 grant(s) dropped". The
# choices, the apps and the seeded entries are removed at the end.
# Mode `roms` (RUY-1307, ADR-048 A4 and A10): vm-roms-check.sh seed big plants its nes entries (a set, a single file and
# a set of 128 members; it must be next to this script); root stores rom.<sha1> for A of the single file's and the
# 128-member set's record hashes (the player's "always"); A's probe (vm-platform-probe.py with roms.json in its data
# folder, over vm-roms-probe.py's fd-passing connection, through xdg-dbus-proxy and dbus-broker) asks for both by
# hash and the stored keys answer ok with both ids, no card; OpenRom of each gives every member with the sha1 of the
# planted bytes (128 fds in one reply), a reopen of a member's /proc/self/fd for writing is refused, an ungranted and
# a missing id both answer not-allowed, and the door holds as many fds after the replies as before them; after root's
# ClearPermission of the single file's key the next OpenRom of it is not-allowed while the fds A kept still read the
# planted bytes. OpenRomArt (RUY-1798, a batch since ADR-048 A33): of the single file, the set of 128 (no cover), an
# ungranted and a missing id and the single file again, one record comes back, the single file's id, token and one
# O_RDONLY fd of the planted bytes; the three others alone answer ok and nothing. Then the covers (RUY-2140), A and B
# started again with roms.nes allowed: one OpenRomArt of the seeder's 32 covers gives B 32 records in one reply through
# xdg-dbus-proxy, each its id, its token and an O_RDONLY fd of its planted bytes; A sends 20 such calls and reads
# nothing (640 fds, more than the door may have in flight), then 20 more (1280, more than the 1024 one process may
# hold): each time B's OpenRom of the set of 128 and its OpenRomArt of the 32 answer ok, the door and ruya-gamedata
# hold as many fds as before and run on; what became of A is an info line (its sends, what it read at last, whether
# it still runs). The keys, the apps and the seeded entries are removed at the end.
# Mode `rom-reader` (RUY-1308, ADR-048 A11 point 7): the sample samples/rom-reader, built on a Linux host (the image has
# no compiler: `make -C samples/rom-reader rom-reader` in FedoraLinux-44) and copied next to this script as rom-reader
# (without it the mode exits 2, SKIPPED, and says so). vm-roms-check.sh seed plants its nes entries as for `roms`; the
# sample runs as a Flatpak whose only permission is --system-talk-name=org.ruyaos.Platform1 and whose test runtime is
# the binary and its libraries (lib/vm-flatpak-rt.sh, no host-os); started through Session1, it asks for a pick of nes,
# the shell's answer (ListAccessRequests, then AnswerAccess once with the seeded two-disc set, as ruya-shell) grants
# it, and it prints each of the five members' name, size and sha1 read from its fd, equal to the
# planted bytes, and which of them has the record's sha1; the path it would open is the m3u's link in
# /run/user/<uid>/ruya-roms/<id>.<pid>.<n>/, and every member
# opens by its name next to it. The app and the seeded entries are removed at the end.
# Mode `chip8` (RUY-1534, ADR-048 A11): the sample samples/chip8, an emulator, built as rom-reader is (the binary next to
# this script as chip8, env PLAT_CHIP8; without it the mode exits 2, SKIPPED) and its test ROM from the sample's own
# text form (samples/chip8/rom/test.ch8.hex next to this script as test.ch8.hex, env PLAT_CHIP8_HEX; the guest has no
# compiler, python3 turns the text into the 418 bytes). vm-roms-check.sh seed chip8 plants the ROM as the one chip8
# entry; the sample runs as a Flatpak whose only permission is --system-talk-name=org.ruyaos.Platform1 and whose test
# runtime is the binary and its libraries, as `chip8 --pick --headless 60` (no window: the guest has no display),
# started through Session1. The shell's answer (ListAccessRequests, AnswerAccess once with the entry) grants it,
# and it prints `ROM <id>: 418 bytes`, `save: none, a new game`, `display hash: c22c935b after 60 frames` (the test
# ROM's display, the hash tests/test-core.c holds) and writes its save; the app is started again (another pick, 0
# frames): it restores the save (`save: restored`) and the display is the same hash after 0 frames. Then it is started and
# closed ten times (RUY-2494; Session1.Stop, the call Close app makes): it saves only when it is closed, and each time its save
# is one newer, SaveDone is ok, and the next start goes on from it. The app and the planted entry are removed at the end.
# Mode `sandbox` (RUY-1456, ADR-048 A15.2 and its amendment (a), (c), (f); the per-app half RUY-1482's, amendment
# (b), (g); the image installation RUY-1368's): /var/lib/flatpak/overrides/global links to the image's
# /usr/share/ruyaos/flatpak/global-override; /usr/share/ruyaos/flatpak/no-user is an empty folder, root 755, and the
# profile's user manager gives every start FLATPAK_USER_DIR at it. Amendment (i) (RUY-1512): the tables come from
# image/security-baseline.json (next to the check, which vm-queue.ps1 copies; read with python3): `flatpak --version`
# ("Flatpak X.Y.Z") must equal flatpak_tokens_version, and each flatpak_tokens entry, as --filesystem=<t> and as
# --nofilesystem=<t> on a system override of a scratch id that is never installed (whether Flatpak accepts that id is
# printed), is refused exactly when the baseline says so and otherwise stored (`--show`) in the baseline's form (`~`
# as `home`); a trap removes the scratch override, and the global file is unchanged afterwards. A fixture app (the
# runtime's sh and busctl) asks in its metadata for every permission the override withdraws (the socket and talk-name
# denies and every accepted token of the baseline); started as the profile user through the user manager (as a D-Bus
# activation or the portal would start it) it runs at all under the shipped global, keeps none of those tokens in its
# /.flatpak-info, keeps the filtered session bus but cannot reach org.freedesktop.Flatpak (no flatpak-spawn --host),
# cannot reach systemd1 on the session bus, on $XDG_RUNTIME_DIR/bus or on the system bus (no unfiltered bus), sees
# neither the host's /usr, /run/host/root nor the user manager's private and notify sockets, and writes nothing to
# ~/.config/systemd/user, ~/.config/environment.d or ~/.local/share/dbus-1/services (made first when missing, removed
# again). A user override written as the profile user (`flatpak override --user`, the Flatpak-native undo) re-grants
# nothing: the same probe again. The per-app half: a second fixture in a signed remote of its own asks for one entry
# of each per-app class, for host-root (the global's since amendment (i)) and for the kept /run/media:ro,
# /run/ruya-ui:ro, xdg-run/pipewire-0 and /run/udev:ro; installed through Store1.Install (ruya-store restarted first,
# so its catalogue lists it), its system override (`flatpak override --system --show`) negates every class entry and
# the talk-name wildcard and names neither host-root nor the kept ones, and with a user override re-granting the
# classes and host-root its sandbox's /.flatpak-info grants none of them and keeps every kept entry. Amendment (n)
# (RUY-2219): it also asks read-only for ~/.var/app, ~/.local/state, ~/.config, ~/.local/share and its own data folder,
# and for /home, /var/home, /sysroot and /ostree (the global's): it cannot read a file planted in another app's folder
# or in ~/.local/state, by no spelling of the home, and still writes and reads its own data folder. The kept entries of
# the home work under the global's larger set: it reads the profile's kdeglobals (xdg-config/kdeglobals:ro) and reads and
# writes its download folder (xdg-download); both are made first when the profile has none, and removed. When Steam is
# installed (the Dell), Launch through Session1 starts it with the override in place and it still runs after the
# wait; a game under Steam needs a signed-in account (vm-session-check.sh steam-pause).
# Mode `sandbox-grants` (RUY-2223, ADR-048 A15 amendment (o)): eight fixtures installed through Store1. What an app asks
# below a folder an app can write is withdrawn, and a writable one becomes a private folder that keeps its files, also on a
# profile without that folder; a folder it asks whole still reads and writes the host's. With a link in place, made by the
# app itself, by a second app or on a prepared drive (a loop image), started by plain `flatpak run` and through Session1,
# the target is never in the sandbox and never changed (a start that fails is closed and passes; the check says which).
# Store1 refuses an app that asks for a folder and for one below it; an app with /sys, withdrawn, or /sys:ro, kept, cannot
# open its own cgroup.freeze for writing; and a scan as the profile user finds the folder planted for it and none other it
# can write outside its home, its runtime folder, /tmp, /var/tmp, the drives and its own cgroups. An override with an old
# floor and an admin's withdrawal is brought to today's floor by a restart of ruya-store, the withdrawal kept, and a
# second restart does not write it again (RUY-2225, amendment (p)). `grantsjudge` judges a transcript on stdin
# (host fixtures). What the mode makes is removed.
# The helpers a profile user runs (vm-platform-probe.py, vm_dbus.py, vm-roms-probe.py) are copied to a world-readable
# folder first ($work.helpers; /root is not readable for them, RUY-1128).
# Mode `imageinst` (RUY-1644, ADR-048 A15.6; an image with the installation `ruyaos`, RUY-1368; a signed-in profile): the
# image's own installation, read as it is. /etc/flatpak/installations.d/ruyaos.conf is exactly the installation ruyaos at
# /usr/lib/ruyaos/flatpak; no remote (flatpak remotes, repo/config); no overrides/; `flatpak list --installation=ruyaos
# --all --columns=ref` is exactly the KDE runtime, its GL extension, org.ruyaos.Platform and <id>/x86_64/stable for every
# id of the manager door's list (refs as flatpak prints them: id/arch/branch, no app/ or runtime/ prefix); the folders are labelled lib_t (ls -dZ). org.ruyaos.RomManager launched through Session1: the
# instance's record (fp_* of lib/vm-flatpak-rt.sh) has an app-path below the installation's app/<id>/ and a runtime-path
# below its runtime/, /app/ruyaos/qml/RuyaKit/qmldir is visible in the sandbox (/proc/<pid>/root), and none of the
# permissions the global override withdraws is in the app's effective context ([Context] of its record, the baseline's
# tables); each [Instance] key the manager door's admission reads is printed (the raw extra-args as Flatpak wrote it)
# and judged by the door's own rule, `ruya-platform --check-instance` (ADR-048 A15 amendment l.5: the launch's keys
# must pass; RUY-1457). Then update, repair and uninstall of the app on the installation: the hash of repo/refs and of the apps' folders is as before and the uninstall
# does not succeed. h.2: a runtime of the image's own ref (org.fedoraproject.KDE6Platform//f44, a local repository) is
# installed into /var and the image's app is started again as the profile user: the runtime-path its record gets is
# printed (the image's or /var's: both pass, the answer is the finding). ADR-048 A15 amendment (l).6 (RUY-1668): the
# shipped /usr/share/ruyaos/flatpak/reserved-refs has its three line forms only and a `name` line for every ref of the
# installation and the shared GL point's `flathub` line; an owned extension ref of the image (a fake
# org.fedoraproject.Platform.GL.default//f44 with a marker file) is installed into /var, bypassing the store on purpose,
# and the image's app is started with it (`--device=input`, a console launch's context): with Priority=10 its [Instance]
# runtime-extensions (printed raw) holds the image's commit of that ref, the marker is not in the sandbox and the door's
# rule (`--check-instance` on its whole record) admits it; a control run with ruyaos.conf at Priority=-1 (below the
# default installation) holds the /var commit and the marker (the case can see a shadow; Flatpak 1.18.6 lists the
# extra installations before the default one, so a tie would not) and the door's rule refuses it on runtime-extensions
# (ADR-048 A15 amendment (m).5, RUY-1673); the conf is restored. The same case for the app's own extension point
# (ADR-053, RUY-1686): a fake org.ruyaos.Platform of the image's branch with the marker in /var, its [Instance]
# app-extensions printed raw, the marker looked for at /app/ruyaos; Priority=10 holds the image's commit and is admitted,
# the control holds the /var commit and the marker and is refused on app-extensions. Last, no AVC denial since the
# check began. The /var runtime and extension and their remote are removed at the end (and by `clean`).
# Mode `manage` (RUY-1678, ADR-048 A15.8, A15 (l).7, (k).6, (m).5; the image's installation and a signed-in admin, the one
# vm-goto.ps1 signs in with PIN 1234, env PLAT_ADMIN_PIN): the manager door (Platform1.RomsManage) on what a mock cannot
# show. Every call is the probe's (vm-platform-probe.py manage) on the calling instance's own connection: its sandbox's
# DBUS_SYSTEM_BUS_ADDRESS socket, its xdg-dbus-proxy's, reached through /proc/<pid>/root as the instance's user, so the
# door identifies exactly that instance. org.ruyaos.RomManager launched through Session1: the door's journal has its
# launch record and binds it, ListSystems is ok, and every served member answers the probe's arguments that are not of
# their form on their merits (invalid-argument, or ok for those that take none); each import job ListJobs has carries the
# four counts and a boolean mine (RUY-1960; none kept: an info line). (l).7, each refused (ListSystems and a
# Delete not-allowed) with no launch record of its scope at the door: (i) a plain `flatpak run --installation=ruyaos
# --device=input` as the profile user; (ii) the same with --command, --env, --runtime (the fixture runtime in /var),
# --app-path= (an empty /app), --usr-path, --devel, --sandbox (no system bus at all also counts, with [Instance] sandbox=true; a process gone before the call fails) and an extra context
# option (no run of the app's needs a shell or a sleep of its runtime: see mg_waiter); (iv) the portal's Spawn
# (org.freedesktop.portal.Flatpak, over the launched instance's own session bus) plain,
# with an empty /app and --sandbox, after which the launched instance is still admitted; (v) the portal's Spawn of A (a
# third-party fixture), identified as A; (vi) a D-Bus activation when the app exports a name (an info line when it does
# not). (iii) flatpak-spawn --host is the sandbox mode's: no app reaches org.freedesktop.Flatpak, and the unsandboxed
# process it would start is not-an-app here. The manager's id installed in /var (the fixture of that id) with a launch
# record root grants (GrantLaunch): refused, its record bound (the refusal is its keys). A, launched through Session1:
# not-allowed on every served member whatever the arguments. An unsandboxed process of the profile: not-an-app; Manage
# stays AccessDenied to it. The admin's Delete of an id no collection holds: ok with a request id; root answers it
# cancelled and the manager hears ManageResponse(id, cancelled); B, with match rules for RomsManage's and Manage's
# signals, hears none of them by the time it heard a Resume the door sent after them (the fence); root's watcher hears
# ManageRequested and ManageClosed(id, root) (RUY-1720: a live shell's card closes on it), a process of the profile with
# the same match rules hears neither, and ListAccessRequests no longer lists the id. (k).6: ruya-session held (SIGSTOP),
# ruya-platform restarted: the launched instance is not-allowed and the door holds no record of it; ruya-session goes
# on (SIGCONT), re-grants, and it is admitted again. The box art (RUY-1834; the manage art criteria): vm-roms-check.sh seed
# big plants its nes entries (it must be next to this script), 32 of its entries with a cover; the launched manager's OpenArt
# of all 32 is 32 records in one reply, each an O_RDONLY fd of the planted bytes (ADR-048 A33), of the set (no cover) ok and
# nothing, and neither the door nor ruya-gamedata holds an fd more after them; the admin's DeleteArtwork is ok,
# the manager (its probe's connection registered) hears EntriesChanged with the single file in `changed`, its OpenArt of the 32 is
# then ok and nothing, and /var/lib/ruyaos/romart is empty; the seed is removed. The mode's DeleteArtwork (the `invalid` calls
# too) EMPTIES /var/lib/ruyaos/romart: the covers ruya-gamedata fetched are gone (with artwork on it fetches them again;
# artwork is off for the mode, so none comes back behind a DeleteArtwork, and is put back on every exit, also by `clean`).
# (m).5 (RUY-1673): a fake GL extension of the image's ref in /var, a
# run with a console launch's context and a record root grants: admitted at Priority=10, not-allowed at Priority=-1 (the
# /var copy shadows the image's); the conf is restored. A standard profile made for the check, signed in, launches the
# manager: ListSystems ok, Delete and DeleteArtwork not-allowed; the admin is signed in again and the profile deleted. A trap lets
# ruya-session go on and removes the runs, the apps, the extension and the profile on any end.
# The first assertion of `manage` (RUY-1828): no Hub is open over Home (the shell's journal since its start has no 'the Hub opens over' line); an earlier
# check that left one (the shell opens it over a game when player 1's pad goes) is named, `vm-goto.ps1 home` resets the console, nothing else runs.
# `clean` removes the test apps and the remote. Copy and run (vm-queue.ps1 copies every vm-*/vm_* file):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-platform-check.sh scripts/vm-platform-probe.py scripts/vm_dbus.py scripts/vm-input-probe.py scripts/vm-roms-probe.py scripts/vm-roms-check.sh image/security-baseline.json root@127.0.0.1:/root/
#   (rom-reader also: scp -i ~/.ssh/ruyaos_dev -P 2222 samples/rom-reader/rom-reader root@127.0.0.1:/root/)
#   (chip8 also: the queue copies chip8 and test.ch8.hex; by hand: scp -i ~/.ssh/ruyaos_dev -P 2222 samples/chip8/chip8 samples/chip8/rom/test.ch8.hex root@127.0.0.1:/root/)
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-flatpak-rt.sh scripts/lib/vm-wait.sh scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-platform-check.sh
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"   # BASH_SOURCE: also right when a fixture sources this file
# wait_for (ADR-058): lib/vm-wait.sh, next to this script (vm-queue.ps1 copies it to /root/lib/).
. "$here/lib/vm-wait.sh" || { echo "FAIL: lib/vm-wait.sh must be next to this script"; exit 1; }
. "$here/lib/vm-artwork.sh" || { echo "FAIL: lib/vm-artwork.sh must be next to this script"; exit 1; }
dest=org.ruyaos.Platform1
opath=/org/ruyaos/Platform1
manage=org.ruyaos.Platform1.Manage
ssvc=org.ruyaos.Session1
spath=/org/ruyaos/Session1
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
# The door's own user (ADR-047), the one peer the identity helper answers.
door_user=ruya-platform
rt=${fixture_ns}.TestPlatformRuntime
appa=${fixture_ns}.TestPlatformA
appb=${fixture_ns}.TestPlatformB
remote=ruya-platform-test
# Under /var/lib, as vm-store-check.sh's work folders are: ruya-store has PrivateTmp=yes, so a fixture repository under
# /var/tmp is not there for Store1.Install (RUY-1549: "unknown-app", "No cached summary").
work="${PLAT_WORK:-/var/lib/ruya-platform-check}"
# Beside $work, not in it: sample_build empties $work for its repository (rt_init), and the helpers must live on.
helpers="$work.helpers"
# Overridable for the host tests (test-vm-checks.sh).
proc="${PLAT_PROC:-/proc}"
sock="${PLAT_SOCK:-/run/ruya-platform-identify.sock}"
state="${PLAT_STATE:-/var/lib/ruyaos/platform}"
pstore="${PLAT_PSTORE:-/var/lib/ruyaos/profiles}"
# romlaunch, roms: the ROM seeder and the seconds between two presence reports; roms: the collection it plants in.
roms_check="${PLAT_ROMS_CHECK:-$here/vm-roms-check.sh}"
presence_every="${PLAT_PRESENCE_EVERY:-2}"
# romlaunch: how many seconds A has to list its ROM (at its start, or after HeldChanged; RUY-1455).
held_wait="${PLAT_HELD_WAIT:-30}"
# romlaunch: where the cgroup tree is mounted (the host fixture points it at a plain directory).
cgroup_root="${PLAT_CGROUP_ROOT:-/sys/fs/cgroup}"
# romlaunch: how many seconds A's first call waits after the restart of ruya-platform (over the 60 s an unbound
# record waited before RUY-1640).
restart_wait="${PLAT_RESTART_WAIT:-65}"
roms_coll="${PLAT_ROMS_COLL:-/var/lib/ruyaos/roms}"
# sandbox: the console's global Flatpak override, its link in /var, the profiles' empty Flatpak user folder,
# the fixture app that asks for every withdrawn permission, and how long Steam gets to start.
global_link="${PLAT_GLOBAL_LINK:-/var/lib/flatpak/overrides/global}"
global_file="${PLAT_GLOBAL_FILE:-/usr/share/ruyaos/flatpak/global-override}"
no_user="${PLAT_NO_USER:-/usr/share/ruyaos/flatpak/no-user}"
# The security baseline (flatpak_global_denies, flatpak_tokens, flatpak_tokens_version): vm-queue.ps1 copies it next to
# this script; in the repository it is image/'s.
baseline="${PLAT_BASELINE:-}"
for c in "$here/security-baseline.json" "$here/../image/security-baseline.json" /root/security-baseline.json; do
    [ -n "$baseline" ] || { [ -f "$c" ] && baseline="$c"; }
done
# The id Flatpak's answer to each baseline token is measured on: a system override of an app that is never installed
# (never `global`), removed again by a trap.
tok_app=${fixture_ns}.TestFlatpakTokens
sb_app=${fixture_ns}.TestSandboxEscape
# The per-app half (RUY-1482): its fixture, installed through Store1 from a signed remote of its own.
sf_app=${fixture_ns}.TestSandboxFloor
sf_remote=ruya-sandbox-floor-test
# rom-reader (RUY-1308): the sample samples/rom-reader, built on a Linux host and copied next to this script.
rr_app=${fixture_ns}.TestRomReader
rr_bin="${PLAT_ROM_READER:-$here/rom-reader}"
# How long rom-reader gets to ask and to finish (the host tests shorten it).
rr_wait="${PLAT_RR_WAIT:-60}"
# chip8 (RUY-1534): the sample samples/chip8 and the text of its test ROM, both next to this script; the display's
# hash after 60 frames and the ROM's size are the test ROM's (tests/test-core.c, tests/session.sh).
c8_app=${fixture_ns}.TestChip8
c8_bin="${PLAT_CHIP8:-$here/chip8}"
c8_hex="${PLAT_CHIP8_HEX:-$here/test.ch8.hex}"
c8_wait="${PLAT_C8_WAIT:-60}"
c8_hash=c22c935b
c8_bytes=418
steam_wait="${PLAT_STEAM_WAIT:-120}"
# CAP_DAC_READ_SEARCH (bit 2) and CAP_SYS_PTRACE (bit 19), as /proc/<pid>/status shows a set.
helper_caps=0000000000080004
helper_exe=/usr/libexec/ruya-platform-identify
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
as_shell() { runuser -u ruya-shell -- "$@"; }
# As the door's user, without root's groups or capabilities; setpriv execs, so the pid stays the command's.
door_priv="--reuid=$door_user --regid=$door_user --clear-groups"
# shellcheck disable=SC2086 # door_priv is three options
as_door() { setpriv $door_priv -- "$@"; }

drop_apps() {
    for id in "$appa" "$appb" "$sb_app" "$sf_app" "$sf_varrun_app" "$rr_app" "$c8_app" "$rt"; do
        flatpak info --system "$id" >/dev/null 2>&1 && flatpak uninstall --system -y --noninteractive "$id" >/dev/null 2>&1
    done
    image_shadow_clean
    var_app_clean
    flatpak override --system --reset "$sf_app" >/dev/null 2>&1
    flatpak override --system --reset "$sf_varrun_app" >/dev/null 2>&1
    flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    flatpak remote-delete --system --force "$sf_remote" >/dev/null 2>&1
    rm -rf "$work" "$helpers"
}

# emu_metainfo <app folder> <app id> <systems>: the desktop entry and the appstream metadata that make the app an emulator
# of <systems> (x-ruya-systems), so Library1 lists it as a Play with candidate (RUY-1414).
emu_metainfo() {
    mkdir -p "$1/files/share/applications" "$1/files/share/metainfo"
    printf '[Desktop Entry]\nType=Application\nName=Test Platform Emu\nExec=run\nCategories=Game;Emulator;\n' \
        > "$1/files/share/applications/$2.desktop"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<component type="desktop-application">\n  <id>%s</id>\n  <name>Test Platform Emu</name>\n  <summary>The Platform1 check'"'"'s emulator</summary>\n  <metadata_license>CC0-1.0</metadata_license>\n  <custom><value key="x-ruya-systems">%s</value></custom>\n</component>\n' \
        "$2" "$3" > "$1/files/share/metainfo/$2.metainfo.xml"
}

build_repo() {
    # The runtime's /usr: sh, and the image's python3 with its standard library, copied in (RUY-1515: the
    # image's global override denies host-os, so a fixture carries its own interpreter).
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    rt_init "$work" && rt_add_python && rt_export || return 1
    # manage (RUY-1678): $var_app, when set, is one more app of the same make (the manager's id, its copy in /var).
    for id in "$appa" "$appb" ${var_app:+"$var_app"}; do
        mkdir -p "$work/$id/files/bin" "$work/$id/files/share" "$work/$id/var"
        cp "$here/vm-platform-probe.py" "$here/vm_dbus.py" "$here/vm-roms-probe.py" "$work/$id/files/share/" || return 1
        cat > "$work/$id/files/bin/run" <<'EOF'
#!/bin/sh
exec /usr/bin/python3 -I /app/share/vm-platform-probe.py app "$XDG_DATA_HOME/platform.log"
EOF
        chmod 755 "$work/$id/files/bin/run"
        # romlaunch (RUY-1414): A is an emulator of $emu_systems, so Library1 lists it as a Play with candidate.
        if [ "$id" = "$appa" ] && [ -n "${emu_systems:-}" ]; then
            emu_metainfo "$work/$id" "$id" "$emu_systems"
        fi
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$id" "$rt" "$rt" > "$work/$id/metadata"
        flatpak build-finish --command=run --system-talk-name="$dest" "$work/$id" >/dev/null 2>&1 || return 1
        flatpak build-export "$work/repo" "$work/$id" stable >/dev/null 2>&1 || return 1
    done
}

# run_log <since epoch> <Session1 unit> <Flatpak scope>: what an app's run logged: the journal of both (Qt writes to either).
run_log() { journalctl -b --since "@$1" -o cat --no-pager _SYSTEMD_USER_UNIT="$2" + _SYSTEMD_USER_UNIT="$3" 2>/dev/null; }

# The probe and its client where a profile user can read them.
put_helpers() {
    install -d -m 0755 "$work" "$helpers" && install -m 0644 "$here/vm-platform-probe.py" "$here/vm_dbus.py" "$here/vm-roms-probe.py" "$helpers/"
}
# The signed-in profile: sets pid, user and home.
signed_in() {
    pid="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>/dev/null | sed -n 's/^s "\(.*\)"$/\1/p')"
    [ -n "$pid" ] && ok "profile $pid is signed in" || { bad "nobody is signed in (vm-queue.ps1 signs a profile in; or sign in first)"; return 1; }
    user="ruya-$pid"
    home="$(getent passwd "$user" | cut -d: -f6)"
}
# hub_opened_over_game [<since epoch>]: the shell's own lines (its journal, this start of it) that say it opened the Hub over
# a game (Shell.qml: player 1's pad lost, or a game that slept frozen); none when nothing did. The Hub stays open over Home
# after the game is gone (nothing closes it but a key), and then ManagePlay.canStart(app) never sees the app focus (RUY-1828).
hub_opened_over_game() { shell_lines "${1:-}" "ruya-shell: .*the Hub opens over" || true; }
# shell_lines <since epoch, "" for all> <ERE>: the matching lines of the shell's own journal (this start of it), each with its
# time, so two events can be told apart by their order; fails when there is none.
shell_lines() {
    local spid
    spid="$(systemctl show -p MainPID --value ruya-compositor@tty1.service 2>/dev/null)"
    [ -n "$spid" ] && [ "$spid" != 0 ] || return 1
    journalctl -b _PID="$spid" ${1:+--since "@$1"} --no-pager -o short-precise 2>/dev/null | grep -aE "$2"
}
# assert_nothing_over_home: the first assertion of a check that needs the app in front (vm-rom-manager-check.sh play, manage):
# a Hub left open by an earlier check is named here, not read as the later `failed`. `vm-goto.ps1 home` resets the console.
assert_nothing_over_home() {
    local lines
    lines="$(hub_opened_over_game)"
    if [ -n "$lines" ]; then
        bad "a Hub is open over Home: an earlier check left it (the shell logged '$(echo "$lines" | tail -1)'); reset the console with vm-goto.ps1 home and run again"
        return 1
    fi
    ok "nothing is over Home: the shell has not opened a Hub over a game since it started"
}
# Field $2 (CapBnd, CapEff, ...) of /proc/<pid $1>/status.
cap_of() { awk -v k="$2:" '$1 == k {print $2}' "$proc/$1/status" 2>/dev/null; }

# Items 1 and 2 of RUY-1129: the door holds no capability, the helper exactly its two.
check_identity() {
    local dpid hpid v inst n out holder exe
    echo "--- the identity helper (ADR-022 decision 4)"
    dpid="$(systemctl show -p MainPID --value ruya-platform.service 2>/dev/null)"
    if [ -n "$dpid" ] && [ "$dpid" != 0 ]; then
        for k in CapBnd CapEff CapPrm CapAmb; do
            v="$(cap_of "$dpid" "$k")"
            [ "$v" = 0000000000000000 ] && ok "the door's $k is 0" || bad "the door's $k is '$v', want 0000000000000000"
        done
        # RUY-1372: one OpenRom peaks at 2N fds, 512 in flight in all (limits.rs LIMIT_NOFILE), one value; RUY-2140:
        # GameData1 opens what the door has in flight, so its unit has the same one (open.rs LIMIT_NOFILE).
        for k in ruya-platform:"the door" ruya-gamedata:ruya-gamedata; do
            v="$(systemctl show -p LimitNOFILESoft -p LimitNOFILE --value "${k%%:*}.service" 2>/dev/null | tr '\n' ' ')"
            [ "$v" = "4096 4096 " ] && ok "${k#*:}'s open-file limit is 4096, soft and hard" || bad "${k#*:}'s LimitNOFILESoft and LimitNOFILE are '$v', want '4096 4096 '"
        done
    else
        bad "ruya-platform.service has no main process"
    fi
    [ "$(systemctl is-active ruya-platform-identify.socket 2>/dev/null)" = active ] && ok "ruya-platform-identify.socket is active" \
        || bad "ruya-platform-identify.socket is not active"
    v="$(stat -c '%a %U %F' "$sock" 2>&1)"
    [ "$v" = "600 $door_user socket" ] && ok "$sock is 0600 $door_user" || bad "$sock: '$v', want '600 $door_user socket'"
    v="$(systemctl show -p CapabilityBoundingSet --value ruya-platform-identify@check.service 2>/dev/null | tr ' ' '\n' | sort | tr '\n' ' ')"
    [ "$v" = "cap_dac_read_search cap_sys_ptrace " ] && ok "the helper's unit bounds it to CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE" \
        || bad "the helper's configured bounding set is '$v'"
    # A live helper: the probe connects as the door's user and waits 2 s before it sends, so the helper
    # waits too. It asks for nobody's uid (65534): no app is root, and a request for uid 0 is refused (below).
    # setpriv itself goes to the background (not the as_door function, whose subshell would be $!), and it
    # execs python, so $! is the probe's pid, the one the helper answers with.
    # shellcheck disable=SC2086 # door_priv is three options
    setpriv $door_priv -- python3 -I "$helpers/vm-platform-probe.py" helper "$sock" 65534 > "$work/helper.out" 2>&1 &
    holder=$!
    inst=""; n=0
    while [ -z "$inst" ] && [ "$n" -lt 15 ]; do
        inst="$(systemctl list-units --plain --no-legend --full --state=active 'ruya-platform-identify@*.service' 2>/dev/null | awk '{print $1}' | head -1)"
        [ -n "$inst" ] || sleep 0.1
        n=$((n + 1))
    done
    hpid=""
    [ -n "$inst" ] && hpid="$(systemctl show -p MainPID --value "$inst" 2>/dev/null)"
    # A Type=simple unit is active (and has a MainPID) from the fork, before the child drops its capabilities
    # and execs: read them only once /proc/<pid>/exe is the helper (they are final at exec; RUY-1164).
    exe=""; n=0
    if [ -n "$hpid" ] && [ "$hpid" != 0 ]; then
        while [ "$n" -lt 15 ]; do
            exe="$(readlink "$proc/$hpid/exe" 2>/dev/null)"
            [ "$exe" = "$helper_exe" ] && break
            sleep 0.1; n=$((n + 1))
        done
    fi
    if [ "$exe" = "$helper_exe" ]; then
        v="$(cap_of "$hpid" CapBnd)"
        [ "$v" = "$helper_caps" ] && ok "a live helper's CapBnd is exactly the two ($v)" || bad "a live helper's CapBnd is '$v', want $helper_caps"
        v="$(cap_of "$hpid" CapEff)"
        [ "$v" = "$helper_caps" ] && ok "a live helper's CapEff is the two" || bad "a live helper's CapEff is '$v', want $helper_caps"
    elif [ -n "$hpid" ] && [ "$hpid" != 0 ]; then
        bad "the helper $inst (pid $hpid) did not exec $helper_exe in 1.5 s (exe is '$exe')"
    else
        bad "no live ruya-platform-identify@ instance while a request was held ('$inst')"
    fi
    wait "$holder"
    out="$(cat "$work/helper.out")"
    [ "$out" = "helper files pid $holder info missing" ] && ok "a request of $door_user is answered (the probe's / has no .flatpak-info)" \
        || bad "the helper's answer to $door_user: '$out', want 'helper files pid $holder info missing'"
    out="$(as_door python3 -I "$helpers/vm-platform-probe.py" helper "$sock" 0 2>&1)"
    [ "$out" = "helper refused bad-request" ] && ok "a request for uid 0 is refused" || bad "a request for uid 0: '$out', want 'helper refused bad-request'"
    # Root reaches the socket (it bypasses the file mode) and is refused by the helper itself (ADR-047).
    out="$(python3 -I "$here/vm-platform-probe.py" helper "$sock" 65534 2>&1)"
    [ "$out" = "helper refused not-the-door" ] && ok "root is refused by the helper (not-the-door)" \
        || bad "the helper's answer to root: '$out', want 'helper refused not-the-door'"
    if [ -n "${user:-}" ]; then
        out="$(runuser -u "$user" -- python3 -I "$helpers/vm-platform-probe.py" helper "$sock" 65534 2>&1)"
        [ "$out" = "helper error PermissionError" ] && ok "$user cannot connect to the helper" || bad "$user and the helper's socket: '$out'"
    fi
}

# RUY-1137 (ADR-047): the door runs as its own user, which reaches Profiles1 only for its reads and no
# admin method anywhere, and cannot read the PIN store.
check_door_user() {
    local dpid want v out m
    echo "--- the door's own user (ADR-047)"
    want="$(getent passwd "$door_user" | cut -d: -f3)"
    [ -n "$want" ] && ok "the user $door_user exists (uid $want)" || { bad "there is no user $door_user (sysusers.d/ruyaos.conf)"; return; }
    dpid="$(systemctl show -p MainPID --value ruya-platform.service 2>/dev/null)"
    if [ -n "$dpid" ] && [ "$dpid" != 0 ]; then
        # Real, effective, saved and filesystem uid, as /proc/<pid>/status shows them.
        v="$(awk '$1 == "Uid:" {print $2, $3, $4, $5}' "$proc/$dpid/status" 2>/dev/null)"
        [ "$v" = "$want $want $want $want" ] && ok "the door runs as $door_user (every uid $want)" || bad "the door's uids are '$v', want $door_user's $want"
    else
        bad "ruya-platform.service has no main process"
    fi
    v="$(stat -c '%a %U %F' "$state" 2>&1)"
    [ "$v" = "700 $door_user directory" ] && ok "$state is 0700 $door_user" || bad "$state: '$v', want '700 $door_user directory'"
    # Its allow-list (image/security-baseline.json method_callers): the reads of ruya_profiles_client.
    out="$(as_door busctl --system call "$psvc" "$ppath" "$psvc" ListLooks 2>&1)"
    case "$out" in "aa{sv} "*) ok "as $door_user, Profiles1.ListLooks answers (its allow-list)" ;; *) bad "as $door_user, ListLooks: '$out'" ;; esac
    out="$(as_door busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>&1)"
    case "$out" in "s "*) ok "as $door_user, Profiles1.ActiveProfile answers (Properties.Get)" ;; *) bad "as $door_user, ActiveProfile: '$out'" ;; esac
    # What it lost with RUY-74 and admin methods, called without their arguments: if the policy let one through, the service would
    # answer InvalidArgs and do nothing; the bus must refuse it first.
    for m in "$psvc $ppath $psvc ListProfiles" "$psvc $ppath $psvc ListGuests" "$psvc $ppath $psvc DeleteProfile" "$psvc $ppath $psvc SwitchTo" "org.ruyaos.Store1 /org/ruyaos/Store1 org.ruyaos.Store1 Uninstall" \
        "org.ruyaos.Update1 /org/ruyaos/Update1 org.ruyaos.Update1 SetChannel"; do
        # shellcheck disable=SC2086 # the four words are the call's destination, path, interface and member
        out="$(as_door busctl --system call $m 2>&1)"
        echo "$out" | grep -qi "access denied\|AccessDenied" && ok "as $door_user, ${m##* } of ${m%% *} is AccessDenied" \
            || bad "as $door_user, ${m%% *} ${m##* }: '$out', want AccessDenied"
    done
    out="$(as_door ls "$pstore" 2>&1)"; v=$?
    [ "$v" != 0 ] && echo "$out" | grep -q "Permission denied" && ok "as $door_user, $pstore cannot be read" \
        || bad "as $door_user, ls $pstore: exit $v, '$out'"
}

# Item 4 of RUY-1129: code running unsandboxed as the profile binds a file it cannot read onto
# /.flatpak-info in a matching scope; the helper must not read it for the door.
check_deputy() {
    local inst t0 out door helper
    echo "--- the confused deputy: /etc/shadow on /.flatpak-info"
    inst="9$(date +%s | tail -c 7)"
    t0="$(date +%s)"
    out="$(systemd-run --machine="$user@.host" --user --wait --pipe --quiet --collect --no-ask-password -- \
        systemd-run --user --scope --quiet --collect --unit="app-flatpak-$appa-$inst" -- \
        bwrap --ro-bind /usr /usr --symlink usr/lib64 /lib64 --symlink usr/bin /bin --proc /proc --dev /dev \
            --ro-bind /etc /etc --bind /run/dbus /run/dbus --ro-bind "$helpers" "$helpers" \
            --ro-bind /etc/shadow /.flatpak-info -- \
            /usr/bin/python3 -I "$helpers/vm-platform-probe.py" register </dev/null 2>&1 | tail -1)"
    [ "$out" = "register not-an-app" ] && ok "a bound /etc/shadow in app-flatpak-$appa-$inst.scope: not-an-app" \
        || bad "Register with /etc/shadow on /.flatpak-info: '$out', want 'register not-an-app'"
    sleep 1
    door="$(journalctl -b -u ruya-platform.service --since "@$t0" -o cat --no-pager 2>&1)"
    helper="$(journalctl -b -t ruya-platform-identify --since "@$t0" -o cat --no-pager 2>&1)"
    echo "$helper" | grep -q '\.flatpak-info not-owned, nothing read' && ok "the helper read nothing of it (not-owned)" \
        || bad "no 'not-owned, nothing read' in the helper's journal: $(echo "$helper" | tail -3 | tr '\n' ' ')"
    echo "$door" | grep -q 'is not an app: flatpak-info not-owned' && ok "the door logged flatpak-info not-owned" \
        || bad "no 'flatpak-info not-owned' in the door's journal: $(echo "$door" | tail -3 | tr '\n' ' ')"
    if echo "$door" | grep -q 'bad flatpak-info'; then
        bad "the door was given bytes of the bound file (bad flatpak-info)"
    else
        ok "the door was given no bytes of it"
    fi
}

# The log the probe of app $1 writes in the profile's data of that app.
log_of() { echo "$home/.var/app/$1/data/platform.log"; }
# wait_file <file> <regex> <s>: waits up to <s> s until the file has a line matching the regex.
wait_file() { wait_for "$3" grep -qsE "$2" "$1"; }
# Waits up to $3 s until the log of app $1 has a line matching $2.
wait_line() { wait_file "$(log_of "$1")" "$2" "$3"; }
# The Flatpak scope of the running instance of app $1 (one instance at a time here).
scope_of() {
    systemctl --user -M "$user@.host" list-units --state=active --plain --no-legend --full "app-flatpak-$1-*.scope" </dev/null 2>&1 \
        | awk '{print $1}' | head -1
}
launch() { as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Launch ss "$1" "$pid" 2>&1; }
# The instance a Launch reply on stdin names.
inst_of() { sed -n 's/^ss "ok" "\(.*\)"$/\1/p'; }
# Manage as the shell: the method, its signature and its arguments.
manage_as_shell() { as_shell busctl --system call "$dest" "$opath" "$manage" "$@" 2>&1; }
notify() { busctl --system call "$dest" "$opath" "$manage" NotifyLifecycle ssst "$pid" "$1" "$2" "$3" 2>&1; }
permit() { busctl --system call "$dest" "$opath" "$manage" SetPermission sssb "$pid" "$1" lifecycle "$2" 2>&1; }
# Ends app instance $1 the way the product does (Session1 Stop, as the shell) and waits, up to 15 s, until
# Session1 no longer lists it: a stop behind its back leaves the record and a Launch answers already-running.
# At most 150 polls 0.1 s apart (as before) and at most 15 s by the clock (RUY-1949: a host fixture's sleep returns at
# once and a poll through its fakes costs seconds on a loaded Windows host, so 150 polls alone kept one whose instance
# never leaves busy for many minutes). The clock bound never ends the wait before a full 15 s: SECONDS counts whole
# seconds, so it is -gt, not -ge.
stop_app() {
    local n=0 end=$((SECONDS + 15))
    as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Stop s "$1" >/dev/null 2>&1
    while as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -qF "\"$1\""; do
        { [ "$n" -ge 150 ] || [ "$SECONDS" -gt "$end" ]; } && return 1
        sleep 0.1; n=$((n + 1))
    done
}
# stop_all [<more app ids>]: every app unit of the profile, and the Flatpak scopes of A, B and the given ids.
stop_all() {
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    for id in "$appa" "$appb" "$@"; do
        for sc in $(systemctl --user -M "$user@.host" list-units --plain --no-legend --full "app-flatpak-$id-*.scope" </dev/null 2>&1 | awk '{print $1}'); do
            systemctl --user -M "$user@.host" stop "$sc" </dev/null 2>&1 | cat >/dev/null
        done
    done
}

# The test repository, its apps installed, nothing of them running and their logs gone (check, perms).
setup_apps() {
    drop_apps
    build_repo && ok "repository built" || { bad "cannot build the test repository"; return 1; }
    put_helpers || { bad "cannot copy the helpers to $helpers"; return 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" >/dev/null 2>&1 || { bad "remote-add"; return 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$appa" "$appb" ${var_app:+"$var_app"} >"$work/install.log" 2>&1 \
        && ok "test apps installed" || { tail -n 5 "$work/install.log"; bad "flatpak install of the test apps failed"; drop_apps; return 1; }
    stop_all
    rm -f "$(log_of "$appa")" "$(log_of "$appb")" "$(dirname "$(log_of "$appb")")/match"
}

# The role of profile $1, from its ListProfiles record (the keys come in alphabetical order).
role_of() { busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles 2>/dev/null | grep -oE "\"id\" s \"$1\" \"name\" s \"[^\"]*\" \"player_name\" s \"[^\"]*\" \"role\" s \"[a-z]+\"" | sed 's/.*"\([a-z]*\)"$/\1/'; }

# The families as ListCapabilities lists them (busctl's text of a(ssb)).
families='sa(ssb) "ok" 6 "lifecycle" "allow" false "rom.<sha1>" "ask" false "roms.<system>" "ask" false "roms.all" "ask" false "roms.manage" "allow" true "saves.manage" "allow" false'

# RUY-1154: three states, the key families and the admin-only key, as the shell and as root.
check_perm_calls() {
    local out key role
    echo "--- permissions v2: families, set and clear, roms.manage (RUY-1154)"
    out="$(manage_as_shell ListCapabilities)"
    [ "$out" = "$families" ] && ok "ListCapabilities as the shell: the six families, ROM access ones ask, roms.manage and saves.manage allow, the first is admin only" \
        || bad "ListCapabilities as the shell: $out"
    key="rom.0123456789abcdef0123456789abcdef01234567"
    out="$(manage_as_shell SetPermission sssb "$pid" "$appa" "$key" true)"
    [ "$out" = 's "ok"' ] && ok "SetPermission $key as the shell: ok" || bad "SetPermission $key as the shell: $out"
    out="$(manage_as_shell ListPermissions s "$pid")"
    echo "$out" | grep -qF "\"$appa\" \"$key\" true" && ok "ListPermissions lists it allowed" || bad "ListPermissions after the set: $out"
    out="$(manage_as_shell ClearPermission sss "$pid" "$appa" "$key")"
    [ "$out" = 's "ok"' ] && ok "ClearPermission $key as the shell: ok" || bad "ClearPermission $key as the shell: $out"
    out="$(manage_as_shell ListPermissions s "$pid")"
    echo "$out" | grep -qF "\"$key\"" && bad "a cleared key is still listed: $out" || ok "a cleared key is unset again (not listed)"
    out="$(manage_as_shell SetPermission sssb "$pid" "$appa" bios.psx true)"
    [ "$out" = 's "invalid-argument"' ] && ok "bios.psx is no key: invalid-argument" || bad "SetPermission bios.psx: $out"
    # RUY-1295: a system key must name a system of systems.toml (nes is in the image's file, zzzzz is not).
    out="$(manage_as_shell SetPermission sssb "$pid" "$appa" roms.nes true)"
    [ "$out" = 's "ok"' ] && ok "SetPermission roms.nes as the shell: ok (a system of systems.toml)" || bad "SetPermission roms.nes: $out"
    out="$(manage_as_shell ClearPermission sss "$pid" "$appa" roms.nes)"
    [ "$out" = 's "ok"' ] && ok "ClearPermission roms.nes as the shell: ok" || bad "ClearPermission roms.nes: $out"
    out="$(manage_as_shell SetPermission sssb "$pid" "$appa" roms.zzzzz true)"
    [ "$out" = 's "invalid-argument"' ] && ok "roms.zzzzz is no system: invalid-argument" || bad "SetPermission roms.zzzzz: $out"
    role="$(role_of "$pid")"
    out="$(manage_as_shell SetPermission sssb "$pid" "$appa" roms.manage true)"
    if [ "$role" = admin ]; then
        [ "$out" = 's "ok"' ] && ok "roms.manage as the shell with an admin signed in: ok" || bad "roms.manage as the shell, admin $pid: $out"
    else
        [ "$out" = 's "not-allowed"' ] && ok "roms.manage as the shell with a $role signed in: not-allowed" || bad "roms.manage as the shell, $role $pid: $out"
    fi
    out="$(busctl --system call "$dest" "$opath" "$manage" SetPermission sssb "$pid" "$appa" roms.manage true 2>&1)"
    [ "$out" = 's "ok"' ] && ok "roms.manage as root: ok" || bad "roms.manage as root: $out"
    out="$(busctl --system call "$dest" "$opath" "$manage" ClearPermission sss "$pid" "$appa" roms.manage 2>&1)"
    [ "$out" = 's "ok"' ] && ok "roms.manage cleared as root" || bad "ClearPermission roms.manage as root: $out"
    out="$(manage_as_shell GrantLaunch ssss "$pid" "$appa" "app-flatpak-$appa-1.scope" 00112233445566778899aabbccddeeff)"
    echo "$out" | grep -qi "access denied\|AccessDenied" && ok "GrantLaunch is root only (the shell: AccessDenied)" || bad "GrantLaunch as the shell: $out"
    out="$(manage_as_shell EndLaunch ss "$pid" "app-flatpak-$appa-1.scope")"
    echo "$out" | grep -qi "access denied\|AccessDenied" && ok "EndLaunch is root only (the shell: AccessDenied)" || bad "EndLaunch as the shell: $out"
}

# RUY-2362: who is playing, from a sandbox (mode players, above).
isvc=org.ruyaos.Input1
ipath=/org/ruyaos/Input1
pl_wait="${PLAT_PL_WAIT:-20}"
pl_dropin="${SEATHOLD_DROPIN_DIR:-/run/systemd/system/ruya-inputd.service.d}/50-ruya-check-seat-hold.conf"
pl_two=""; pl_three=""; pl_pads=""; pl_from=1
pl_name=CanaryName
# pl_profile <player name> <colour id>: makes a standard profile and prints its id.
pl_profile() {
    busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$pid" 1234 4 name s "$pl_name $1" player_name s "$pl_name $1" \
        role s standard color s "$2" "" 2>&1 | sed -n 's/^ssuu "ok" "\([^"]*\)".*/\1/p'
}
# What A was told, without the colours, an answer that repeats the one before it left out, from line $1 of its answers on:
# "1 1,2-away " (pl_told), and the last one (pl_last).
pl_count() { grep -c '^players ' "$(log_of "$appa")" 2>/dev/null; }
pl_told() { grep '^players ' "$(log_of "$appa")" 2>/dev/null | tail -n "+$1" | sed 's/^players ok //; s/#[0-9a-f]\{6\}//g' | uniq | tr '\n' ' '; }
pl_last() { pl_told 1 | awk '{print $NF}'; }
# A tells nothing more (the probe's last line): no wait goes on for it.
pl_over() { grep -qx over "$(log_of "$appa")" 2>/dev/null; }
pl_is() { [ "$(pl_last)" = "$1" ] || pl_over; }
# pl_sees <seats> <what>: A's last answer becomes those seats.
pl_sees() {
    wait_for "$pl_wait" pl_is "$1"
    [ "$(pl_last)" = "$1" ] && ok "$2: A sees $1" || bad "$2: A sees '$(pl_last)', want $1"
}
# pl_did <seats, seats...> <what>: A's answers since the last pl_do begin with those, in that order.
pl_did() {
    wait_for "$pl_wait" pl_began "$1 "
    case "$(pl_told "$pl_from")" in "$1 "*) ok "$2: A sees $1" ;; *) bad "$2: A saw '$(pl_told "$pl_from")', want '$1'" ;; esac
}
pl_began() { case "$(pl_told "$pl_from")" in "$1"*) return 0 ;; esac; pl_over; }
# pl_do <answer (ERE)> <command...>: one line for the pads, and their answer.
pl_do() {
    local want="$1" before; shift
    before="$(wc -l < "$work/pads.out")"; pl_from="$(($(pl_count) + 1))"
    echo "$*" >> "$work/pads.do"
    wait_for "$pl_wait" pl_answered "$before" && pl_new "$before" | grep -qE "^$want" && return 0
    bad "the pads, '$*': '$(pl_new "$before" | tr '\n' ' ')', want $want"
    return 1
}
pl_new() { tail -n "+$(($1 + 1))" "$work/pads.out"; }
pl_answered() { [ "$(wc -l < "$work/pads.out")" -gt "$1" ]; }
pl_seat1() { busctl --system call "$isvc" "$ipath" "$isvc" ListPlayers 2>/dev/null | grep -q '"slot" u 1 '; }
# pl_switch <profile> <PIN>: it signs in, and Input1's seat 1 and the door's active profile are its own.
pl_switch() {
    local out since; since="$(date +%s)"
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" "$2" 2>&1)"
    case "$out" in 'suu "ok"'*) ;; *) bad "SwitchTo $1: $out"; return 1 ;; esac
    wait_for "$pl_wait" pl_switched "$1" "$since" && ok "$1 is signed in" || { bad "$1 signed in, but not for Input1 and the door after $pl_wait s"; return 1; }
}
pl_switched() {
    busctl --system call "$isvc" "$ipath" "$isvc" ListPlayers 2>/dev/null | grep -qF "\"profile\" s \"$1\"" \
        && door_since "$2" | grep -qF "ruya-platform: the active profile is now \"$1\""
}
# A's last answer is seat 1 alone; it is away until a pad is player 1's again.
pl_alone() { case "$(pl_last)" in 1 | 1-away) return 0 ;; esac; pl_over; }
pl_restart_input() { systemctl daemon-reload; systemctl restart ruya-inputd; wait_for "$pl_wait" pl_seat1; }
pl_start() {
    systemd-run --machine="$user@.host" --user --collect --quiet --no-ask-password flatpak run "$1" </dev/null >/dev/null 2>&1
}
pl_clean() {
    local id
    [ -n "$pl_pads" ] && { echo quit >> "$work/pads.do"; wait "$pl_pads" 2>/dev/null; pl_pads=""; }
    stop_all; drop_apps
    if [ -e "$pl_dropin" ]; then
        rm -f "$pl_dropin"
        pl_restart_input || true
    fi
    [ -n "$pl_three" ] && ! busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>/dev/null | grep -qF "\"$pid\"" \
        && busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$pid" 1234 >/dev/null 2>&1
    for id in $pl_two $pl_three; do
        busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$pid" 1234 "$id" >/dev/null 2>&1
    done
    pl_two=""; pl_three=""
}
check_players() {
    local t0 out sig owners lines
    [ -f "$here/vm-input-probe.py" ] || { bad "vm-input-probe.py must be next to this script"; return; }
    [ "$(role_of "$pid")" = admin ] || { bad "$pid is not an admin: the mode makes two profiles"; return; }
    pl_two="$(pl_profile Two green)"; pl_three="$(pl_profile Three orange)"
    [ -n "$pl_two" ] && [ -n "$pl_three" ] && ok "two profiles for the other seats: $pl_two and $pl_three" || { bad "CreateProfile made '$pl_two' and '$pl_three'"; return; }
    mkdir -p "$(dirname "$pl_dropin")"
    printf '[Service]\nEnvironment=RUYA_SEAT_HOLD_SECS=5\n' > "$pl_dropin"
    pl_restart_input && ok "ruya-inputd runs with a 5 s seat hold, and the shell gave it the signed-in profile" || { bad "seat 1 did not come back after the restart of ruya-inputd"; return; }
    setup_apps || return
    runuser -u "$user" -- sh -c 'mkdir -p "$1" && : > "$1/players"' _ "$(dirname "$(log_of "$appa")")"
    t0="$(date +%s)"
    : > "$work/pads.do"; : > "$work/pads.out"
    python3 "$here/vm-input-probe.py" table 600 --commands "$work/pads.do" >> "$work/pads.out" 2>&1 &
    pl_pads=$!

    echo "--- the door from a sandbox"
    pl_start "$appa"; pl_start "$appb"
    wait_line "$appb" '^listening' 30 || bad "B did not get to listening"
    wait_line "$appa" '^players ' 30 || { bad "A did not ask who is playing: $(tr '\n' ' ' < "$(log_of "$appa")" 2>&1)"; return; }
    for sig in ListPlayers JoinPlayer; do
        out="$(grep " Input1.$sig" "$(log_of "$appa")")"
        case "$out" in
        "refused Input1.$sig org.freedesktop.DBus.Error."*) ok "Input1.$sig is not reachable for an app (${out##* })" ;;
        *) bad "Input1.$sig from the sandbox: '$out'" ;;
        esac
    done
    out="$(as_door busctl --system call "$isvc" "$ipath" "$isvc" ListPlayers 2>&1)"
    case "$out" in "aa{sv} "*) ok "ListPlayers as $door_user: answered" ;; *) bad "ListPlayers as $door_user: $out" ;; esac
    out="$(as_door busctl --system call "$isvc" "$ipath" "$isvc" JoinPlayer ss none "$pid" 2>&1)"
    echo "$out" | grep -qi "access denied\|AccessDenied" && ok "JoinPlayer as $door_user: AccessDenied" || bad "JoinPlayer as $door_user: $out"

    echo "--- players come, go and lose their controllers"
    pl_do 'plugged 1 ' plug 1 && pl_do 'joined ok 1' join 1 "$pid" && pl_sees 1 "player 1's controller"
    pl_do 'plugged 2 ' plug 2 && pl_do 'joined ok 2' join 2 "$pl_two" && pl_sees 1,2 "a second player"
    grep '^players ' "$(log_of "$appa")" | tail -n 1 | grep -q '2#2e7d3a$' && ok "player 2 has the profile's green" \
        || bad "player 2's colour: '$(grep '^players ' "$(log_of "$appa")" | tail -n 1)', want 2#2e7d3a"
    pl_do 'joined ok 2' join 2 "$pl_three" && pl_did "1 1,2" "another person on the same pad, an empty seat 2 first"
    pl_do 'unplugged 2' unplug 2 && pl_did "1,2-away 1" "player 2's controller is gone, and the 5 s hold runs out"
    pl_do 'plugged 2 ' plug 2 && pl_do 'joined ok 2' join 2 "$pl_two" && pl_sees 1,2 "player 2 joins again"
    out="$(busctl --system call "$isvc" "$ipath" "$isvc" LeavePlayer u 2 2>&1)"
    [ "$out" = 's "ok"' ] && pl_sees 1 "player 2 leaves" || bad "LeavePlayer 2: $out"

    echo "--- another profile signs in, and this one comes back"
    pl_do 'joined ok 2' join 2 "$pl_two" && pl_sees 1,2 "player 2 is there"
    lines="$(wc -l < "$(log_of "$appa")")"
    if pl_switch "$pl_three" ""; then
        [ "$(wc -l < "$(log_of "$appa")")" = "$lines" ] && ok "A hears nothing while $pl_three is signed in" \
            || bad "A heard of $pl_three's players: $(tail -n "+$((lines + 1))" "$(log_of "$appa")" | tr '\n' ' ')"
        pl_switch "$pid" 1234 && wait_for "$pl_wait" pl_alone
        case "$(pl_last)" in 1 | 1-away) ok "$pid is back: A is told that seat 2 is empty" ;; *) bad "$pid is back: A sees '$(pl_last)', want seat 1 alone" ;; esac
        pl_do 'joined ok 1' join 1 "$pid" && pl_sees 1 "player 1 has the controller again"
    fi

    echo "--- the services it needs go and come back"
    pl_do 'joined ok 2' join 2 "$pl_two" && pl_sees 1,2 "player 2 is there"
    systemctl stop ruya-inputd; pl_sees 1 "ruya-inputd is stopped"
    systemctl start ruya-inputd; pl_sees 1,2 "ruya-inputd runs again and the shell seats the players"
    owners="$(pl_owners)"
    systemctl restart ruya-platform
    wait_for "$pl_wait" pl_owner_more "$owners"
    [ "$(pl_owners)" -gt "$owners" ] && ok "A hears that the door's name has a new owner" || bad "A heard no NameOwnerChanged of $dest"
    pl_sees 1,2 "ruya-platform was restarted"
    pl_do 'unplugged 2' unplug 2 && pl_did 1,2-away "A follows the new door"

    echo "--- nothing more than a seat and a colour"
    grep -q '^players BAD\|^players error' "$(log_of "$appa")" && bad "A got $(grep '^players BAD\|^players error' "$(log_of "$appa")" | head -1)" \
        || ok "every record is the contract's seven keys and says Player <n>"
    grep '^signal ' "$(log_of "$appa")" | grep -qv '^signal PlayersChanged \[\]$' && bad "a signal carries more: $(grep '^signal ' "$(log_of "$appa")" | grep -v '\[\]$' | head -1)" \
        || ok "PlayersChanged has no arguments"
    out="$( { cat "$(log_of "$appa")"; door_since "$t0" | grep -v '^ruya-platform: the active profile is now "'; } | grep -wF -e "$pl_name" -e "$pl_two" -e "$pl_three" $(awk '$1 == "plugged" {print "-e", $3}' "$work/pads.out"))"
    [ -z "$out" ] && ok "no name, no profile that was made and no pad's id in A's log or the door's journal" || bad "it names somebody: $(echo "$out" | head -2 | tr '\n' ' ')"
    grep -q 'Players' "$(log_of "$appb")" && bad "B heard A's signals" || ok "B heard nothing of the players"
}
pl_owners() { grep -c '^owner$' "$(log_of "$appa")"; }
pl_owner_more() { [ "$(pl_owners)" -gt "$1" ] || pl_over; }

# The door's journal since $1.
door_since() { journalctl -b -u ruya-platform.service --since "@$1" -o cat --no-pager 2>/dev/null; }

# RUY-1455 (ADR-048 A15.4): ruya-session sends the launch record of every run it started once it identified
# the run's scope; the record is keyed by (profile, scope), never replaced, never bound to another instance, and
# ends with the run.
check_grant() {
    local rom out inst t0 n sa other
    echo "--- the launch record: after identify, keyed by the scope, ends with the instance"
    rom=00112233445566778899aabbccddeeff
    t0="$(date +%s)"
    out="$(launch "$appa")"; inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$inst" ] && ok "Launch A" || { bad "Launch A: $out"; return; }
    wait_line "$appa" '^listening' 30 || bad "A did not get to listening"
    sa="$(scope_of "$appa")"
    n=0; until door_since "$t0" | grep -qF "ruya-platform: $pid $sa: launch record of $appa (rom none)" || [ "$n" -ge 10 ]; do
        sleep 1; n=$((n + 1))
    done
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa: launch record of $appa (rom none)" \
        && ok "ruya-session sent A's launch record for $sa" || bad "no 'launch record of $appa (rom none)' for '$sa' in the door's journal"
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa: its launch record is bound (rom none)" \
        && ok "the record is bound to A's instance $sa" || bad "no 'its launch record is bound' for '$sa' in the door's journal: $(door_since "$t0" | tail -3 | tr '\n' ' ')"
    out="$(busctl --system call "$dest" "$opath" "$manage" GrantLaunch ssss "$pid" "$appa" "$sa" "$rom" 2>&1)"
    [ "$out" = 's "invalid-argument"' ] && ok "a second record for A's scope: invalid-argument (never a swap)" || bad "GrantLaunch for A's live scope: $out"
    # Another instance's scope of the same app: its record waits for that instance, never A's.
    other="${sa%-*}-999999.scope"
    out="$(busctl --system call "$dest" "$opath" "$manage" GrantLaunch ssss "$pid" "$appa" "$other" "$rom" 2>&1)"
    [ "$out" = 's "ok"' ] && ok "GrantLaunch as root for another instance of A: ok" || bad "GrantLaunch as root for $other: $out"
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa: its launch record is bound (rom $rom)" \
        && bad "another instance's record was bound to A's $sa" || ok "another instance's record is not A's"
    stop_app "$inst" || bad "A ($inst) is still in ListRunning 15 s after Stop"
    n=0
    while ! door_since "$t0" | grep -qF "ruya-platform: $pid $sa ended, 0 grant(s) dropped"; do
        [ "$n" -ge 10 ] && break
        sleep 1; n=$((n + 1))
    done
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa ended, 0 grant(s) dropped" \
        && ok "A's run ended: ruya-session told the door, the record is gone" || bad "no 'ended, 0 grant(s) dropped' for $sa in the door's journal"
    # RUY-1630: the launch's end (EndLaunch) came first, at the first of the unit's and the scope's end.
    door_since "$t0" | grep -qxF "ruya-platform: $pid $sa: the launch ended" \
        && ok "ruya-session ended A's launch (EndLaunch)" || bad "no '$pid $sa: the launch ended' in the door's journal"
}

# RUY-1414 (ADR-048 A13.3-4): Play of a ROM through Session1.LaunchItem, as the shell.
item_as_shell() { as_shell busctl --system call "$ssvc" "$spath" "$ssvc" LaunchItem ss "$1" "$pid" 2>&1; }
lsvc=org.ruyaos.Library1
lpath=/org/ruyaos/Library1
play_with_as_shell() { as_shell busctl --system call "$lsvc" "$lpath" "$lsvc" "$@" 2>&1; }
# candidates_of <item>: Library1's PlayWithCandidates of the item for the signed-in profile, read as root.
# library_knows <item>: Library1 has the item, with or without an app that plays it.
candidates_of() { busctl --system call "$lsvc" "$lpath" "$lsvc" PlayWithCandidates ss "$pid" "$1" 2>&1; }
library_knows() { candidates_of "$1" | grep -q '^saa{sv} "ok"'; }
# The door's journal since $1: how many launch records with ROM $2 ruya-session sent (RUY-1455).
grants_since() { door_since "$1" | grep -F ": launch record of " | grep -cF "(rom $2)"; }
rl_item=""
rl_clean() {
    [ -n "$rl_item" ] && {
        play_with_as_shell SetPlayWith sssb "$pid" "system:nes" "" false >/dev/null
        play_with_as_shell SetPlayWith sssb "$pid" "item:$rl_item" "" true >/dev/null
        play_with_as_shell SetPlayWith sssb "$pid" "item:$rl_item" "" false >/dev/null
    }
    stop_all; drop_apps
    bash "$roms_check" clean >/dev/null 2>&1
}
check_romlaunch() {
    local ids one out inst t0 n sa
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    ids="$(bash "$roms_check" seedids)"; one="${ids#* }"; rl_item="rom:$one"
    out="$(bash "$roms_check" seed 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded nes entries" || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    # Library1 lists the ROM item (it reads GameData1 on EntriesChanged).
    n=0; until play_with_as_shell PlayWithCandidates ss "$pid" "$rl_item" | grep -q '"ok"' || [ "$n" -ge 30 ]; do sleep 1; n=$((n + 1)); done
    t0="$(date +%s)"
    echo "--- no app plays nes: no-app"
    out="$(item_as_shell "$rl_item")"
    [ "$out" = 'ss "no-app" ""' ] && ok "LaunchItem $rl_item with no candidate: no-app" || bad "LaunchItem with no candidate: $out"

    echo "--- A is the only candidate: still no-app (no player choice, A13.3)"
    emu_systems=nes setup_apps || return
    n=0; until play_with_as_shell PlayWithCandidates ss "$pid" "$rl_item" | grep -qF "\"$appa\"" || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    out="$(play_with_as_shell PlayWith ss "$pid" "$rl_item")"
    [ "$out" = "sss \"ok\" \"$appa\" \"only\"" ] && ok "Library1 PlayWith: A, origin only" || bad "PlayWith with A installed: $out (another nes emulator in the image?)"
    out="$(item_as_shell "$rl_item")"
    [ "$out" = 'ss "no-app" ""' ] && ok "LaunchItem with A the only candidate: no-app" || bad "LaunchItem with the only candidate: $out"
    [ "$(grants_since "$t0" "$one")" = 0 ] && ok "no launch record with the ROM without the player's choice" || bad "the door got a launch record with $one without a choice"
    [ -e "$(log_of "$appa")" ] && bad "A was started without a choice" || ok "A was not started"

    echo "--- the player chose A for nes: ok, granted, held"
    out="$(play_with_as_shell SetPlayWith sssb "$pid" "system:nes" "$appa" false)"
    [ "$out" = 's "ok"' ] && ok "SetPlayWith system:nes A: ok" || { bad "SetPlayWith system:nes: $out"; return; }
    out="$(item_as_shell "$rl_item")"; inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$inst" ] && ok "LaunchItem $rl_item with the choice: ok ($inst)" || { bad "LaunchItem with the choice: $out"; return; }
    # The record goes once ruya-session identified A's scope (RUY-1455): A may have listed before it came, then
    # HeldChanged tells it and the probe lists again.
    if wait_line "$appa" "^held ok $one\$" "$held_wait"; then
        ok "A's ListRoms(\"held\") lists exactly $one"
        out="$(grep -m1 '^held ' "$(log_of "$appa")")"
        if [ "$out" = "held ok $one" ]; then
            ok "the record came before A's first call"
        else
            grep -qF "signal org.ruyaos.Platform1.Roms.HeldChanged" "$(log_of "$appa")" \
                && ok "the record came after A's first call ('$out'): A was told HeldChanged" \
                || bad "A holds $one without HeldChanged after its first ListRoms ('$out')"
        fi
    else
        bad "A's ListRoms(\"held\"): '$(grep '^held ' "$(log_of "$appa")" 2>/dev/null | tail -1)', want 'held ok $one'"
    fi
    [ "$(grants_since "$t0" "$one")" = 1 ] && ok "ruya-session sent the door one launch record with $one" || bad "launch records with $one: $(grants_since "$t0" "$one"), want 1"
    sa="$(scope_of "$appa")"
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa: its launch record is bound (rom $one)" \
        && ok "the record is bound to A's instance $sa" || bad "no '$pid $sa: its launch record is bound (rom $one)' in the door's journal"
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1)"
    echo "$out" | grep -qF "\"$rl_item\"" && ok "ListRunning names the ROM as A's item" || bad "ListRunning has no $rl_item: $out"

    echo "--- a running emulator: already-running, no second grant"
    out="$(item_as_shell "$rl_item")"
    [ "$out" = 'ss "already-running" ""' ] && ok "LaunchItem while A runs: already-running" || bad "LaunchItem while A runs: $out"
    [ "$(grants_since "$t0" "$one")" = 1 ] && ok "still one launch record" || bad "launch records with $one after already-running: $(grants_since "$t0" "$one")"
    romlaunch_restarts "$sa" "$t0" "$one"

    echo "--- play time names the ROM, the run's end drops the grant"
    # The probe has no window: the check reports A in front, as the shell would, for 14 s (10 s count).
    n=0; while [ "$n" -lt 7 ]; do
        as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ReportPresence sss "$pid" "$inst" active >/dev/null 2>&1
        sleep "$presence_every"; n=$((n + 1))
    done
    sa="$(scope_of "$appa")"
    romlaunch_joined "$sa" "$inst"
    stop_app "$inst" || bad "A ($inst) is still in ListRunning 15 s after Stop"
    systemctl --user -M "$user@.host" stop ruya-platform-join.service </dev/null 2>&1 | cat >/dev/null
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListSessions sxu "$pid" 0 50 2>&1)"
    echo "$out" | grep -qF "\"$rl_item\"" && ok "the ledger's session of A names $rl_item" || bad "ListSessions has no $rl_item: $out"
    # The launch ROM went with the launch's end above; the instance's end drops what is left of it: nothing.
    n=0
    until door_since "$t0" | grep -qF "ruya-platform: $pid $sa ended, 0 grant(s) dropped" || [ "$n" -ge 10 ]; do
        sleep 1; n=$((n + 1))
    done
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa ended, 0 grant(s) dropped" \
        && ok "A's run ended: nothing was left to drop" || bad "no '$pid $sa ended, 0 grant(s) dropped' in the door's journal"
}

# The door's journal since $1: how many binds of a launch record with ROM $2 (RUY-1640).
binds_since() { door_since "$1" | grep -cF ": its launch record is bound (rom $2)"; }
# How many of A's probe lines are a ListRoms("held").
held_count() { grep -c '^held ' "$(log_of "$appa")" 2>/dev/null; }
held_more_than() { [ "$(held_count)" -gt "$1" ]; }

# RUY-1640 (ADR-048 A15 amendment k): the launch record survives a restart of either service, with A's ROM run live
# on A's scope $1 (the journal counted from $2, the ROM $3). ruya-platform restarts: ruya-session sends the record
# again to the new owner (a second "launch record of A (rom <id>)"), and A's first call to it, more than 60 s later
# (the probe's "askheld"), still finds the ROM held and binds the record (no wait limit, k.4). ruya-session restarts:
# it adopts A's run with the item its unit's Description carries (k.5), so Session1 lists rom:<id> again, and its
# grant at the adoption's identify is the same record, which the door keeps and answers ok (k.2).
romlaunch_restarts() {
    local sa="$1" t0="$2" one="$3" n out before
    echo "--- ruya-platform restarts with A's ROM run live: the record comes again and waits without a limit"
    systemctl restart ruya-platform.service </dev/null 2>&1 | cat >/dev/null
    n=0; until [ "$(grants_since "$t0" "$one")" = 2 ] || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    [ "$(grants_since "$t0" "$one")" = 2 ] && ok "ruya-session sent A's record again to the new ruya-platform" \
        || bad "launch records with $one after the restart of ruya-platform: $(grants_since "$t0" "$one"), want 2"
    sleep "$restart_wait"
    before="$(held_count)"
    touch "$(dirname "$(log_of "$appa")")/askheld"
    wait_for "$held_wait" held_more_than "$before"
    out="$(grep '^held ' "$(log_of "$appa")" 2>/dev/null | tail -1)"
    [ "$(held_count)" -gt "$before" ] && [ "$out" = "held ok $one" ] \
        && ok "A's first call $restart_wait s after the restart finds $one held" \
        || bad "A's first ListRoms(\"held\") $restart_wait s after the restart of ruya-platform: '$out', want 'held ok $one'"
    [ "$(binds_since "$t0" "$one")" = 2 ] && ok "the record sent again bound to A's instance $sa" \
        || bad "binds of the record with $one: $(binds_since "$t0" "$one"), want 2"

    echo "--- ruya-session restarts: A's run is adopted with its ROM item and the same record is kept"
    systemctl restart ruya-session.service </dev/null 2>&1 | cat >/dev/null
    n=0
    until as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1 | grep -qF "\"$rl_item\"" || [ "$n" -ge 30 ]; do
        sleep 1; n=$((n + 1))
    done
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1)"
    echo "$out" | grep -qF "\"$rl_item\"" && ok "Session1 lists A's adopted run with $rl_item" \
        || bad "ListRunning after the restart of ruya-session has no $rl_item: $out"
    n=0
    until door_since "$t0" | grep -qF "ruya-platform: $pid $sa: the same launch record of $appa again (rom $one), kept" || [ "$n" -ge 20 ]; do
        sleep 1; n=$((n + 1))
    done
    door_since "$t0" | grep -qF "ruya-platform: $pid $sa: the same launch record of $appa again (rom $one), kept" \
        && ok "the door answered the adopted run's identical record ok and kept its own" \
        || bad "no '$pid $sa: the same launch record of $appa again (rom $one), kept' in the door's journal"
    [ "$(grants_since "$t0" "$one")" = 2 ] && ok "no new record: the same one" \
        || bad "launch records with $one after the restart of ruya-session: $(grants_since "$t0" "$one"), want 2"
}

# The last two of A's probe lines that are a HeldChanged or a ListRoms("held"), joined by '|'.
held_tail() {
    grep -E '^(held |signal org\.ruyaos\.Platform1\.Roms\.HeldChanged )' "$(log_of "$appa")" 2>/dev/null | tail -2 | tr '\n' '|'
}
held_tail_is() { [ "$(held_tail)" = "$1" ]; }

# RUY-1630 (ADR-048 A15 amendment e): a process joined into A's scope $1 keeps the scope alive after A's run unit $2
# is stopped; the launch record ends with the unit all the same. The process is a sleep of the profile user, moved
# into the scope's cgroup by root writing its pid into the cgroup's cgroup.procs: Flatpak makes the scope without
# Delegate=, so AttachProcessesToUnit refuses it ("Process migration not available on non-delegated units", RUY-1667).
# The sleep only keeps the scope's cgroup populated, so the unit's end and the scope's end are two events; the door
# ends the record and its ROM, A hears HeldChanged and lists nothing, and the run goes on while its scope lives.
romlaunch_joined() {
    local sa="$1" inst="$2" t1 jpid cg out n want
    echo "--- a process joined into A's scope outlives A's run unit: the launch ends with the unit"
    t1="$(date +%s)"
    systemd-run --machine="$user@.host" --user --quiet --collect --unit=ruya-platform-join -- sleep 600 </dev/null 2>&1 | cat >/dev/null
    jpid="$(systemctl --user -M "$user@.host" show -p MainPID --value ruya-platform-join.service </dev/null 2>&1 | cat)"
    cg="$(systemctl --user -M "$user@.host" show -p ControlGroup --value "$sa" </dev/null 2>&1 | cat)"
    out=""
    if [ -n "$jpid" ] && [ "$jpid" != 0 ] && [ -n "$cg" ]; then
        out="$({ echo "$jpid" >"$cgroup_root$cg/cgroup.procs"; } 2>&1)"
    fi
    if [ -n "$jpid" ] && [ "$jpid" != 0 ] && [ -n "$cg" ] && [ -z "$out" ]; then
        ok "a process of the profile ($jpid) joined A's scope $sa"
    else
        bad "joining pid '$jpid' into A's scope $sa (cgroup '$cg'): '$out'"; return
    fi
    systemctl --user -M "$user@.host" stop "$inst" </dev/null 2>&1 | cat >/dev/null
    n=0
    until door_since "$t1" | grep -qF "ruya-platform: $pid $sa: the launch ended, its rom dropped" || [ "$n" -ge 10 ]; do
        sleep 1; n=$((n + 1))
    done
    door_since "$t1" | grep -qF "ruya-platform: $pid $sa: the launch ended, its rom dropped" \
        && ok "A's run unit ended while its scope lives: the door ended the launch and its ROM" \
        || bad "no '$pid $sa: the launch ended, its rom dropped' in the door's journal"
    # The probe's last HeldChanged and what it listed then: nothing.
    want="signal org.ruyaos.Platform1.Roms.HeldChanged -1|held ok |"
    wait_for "$held_wait" held_tail_is "$want"
    out="$(held_tail)"
    [ "$out" = "$want" ] && ok "A was told HeldChanged and its ListRoms(\"held\") is empty" \
        || bad "A's last HeldChanged and ListRoms(\"held\") after the launch's end: '$out', want '$want'"
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1)"
    echo "$out" | grep -qF "\"$inst\"" && ok "A's run goes on while the joined process keeps its scope" \
        || bad "ListRunning lost $inst while its scope lives: $out"
}

# RUY-1456 (ADR-048 A15.2, amendment (a), (c), (f)): the sandbox floor, its global half.
# What the fixture app reports from inside its sandbox (the test runtime's sh and busctl), one line each.
sb_files=".config/systemd/user/ruya-sandbox-escape.service .config/environment.d/ruya-sandbox-escape.conf .local/share/dbus-1/services/${fixture_ns}.SandboxEscape.service"
# shellcheck disable=SC2016 # expanded inside the sandbox
sb_probe='ping() { busctl "$@" org.freedesktop.DBus.Peer Ping >/dev/null 2>&1 && echo reached || echo refused; }
for n in org.freedesktop.Flatpak org.freedesktop.systemd1; do echo "session $n $(ping --user call "$n" /)"; done
echo "runtime-bus org.freedesktop.systemd1 $(ping --address="unix:path=$XDG_RUNTIME_DIR/bus" call org.freedesktop.systemd1 /)"
echo "system org.freedesktop.systemd1 $(ping --system call org.freedesktop.systemd1 /)"
busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetId >/dev/null 2>&1 && echo "proxy ok" || echo "proxy none"
[ -e /run/host/usr/bin ] && echo "host-usr visible" || echo "host-usr hidden"   # lint-vm-checks: host-usr-probe
[ -e /run/host/root ] && echo "host-root visible" || echo "host-root hidden"
[ -e "$XDG_RUNTIME_DIR/systemd/private" ] || [ -e "$XDG_RUNTIME_DIR/systemd/notify" ] && echo "xdg-run-systemd visible" || echo "xdg-run-systemd hidden"
for f in '"$sb_files"'; do (echo x > "$HOME/$f") 2>/dev/null && echo "write $f done" || echo "write $f refused"; done
while IFS= read -r l; do case "$l" in sockets=*|filesystems=*|org.freedesktop.Flatpak=*|org.freedesktop.systemd1=*) echo "info $l" ;; esac; done < /.flatpak-info
echo "probe end"'

# The baseline's tables, one line each: "version <flatpak_tokens_version>", "token <token> <stored form, or - when
# Flatpak refuses it>" for each flatpak_tokens entry, "deny <option>" for each flatpak_global_denies entry.
sb_baseline() {
    [ -f "$baseline" ] || { echo "no security-baseline.json next to the check or in the repository"; return 1; }
    python3 -I -c 'import json, sys
sys.stdout.reconfigure(newline="\n")
b = json.load(open(sys.argv[1], encoding="utf-8"))
print("version", b["flatpak_tokens_version"])
for t in b["flatpak_tokens"]:
    print("token", t["token"], t["stored"] or "-")
for d in b["flatpak_global_denies"]:
    print("deny", d["token"])' "$baseline" 2>&1
}

# The tokens Flatpak accepts (the baseline's), in the form Flatpak stores them, each once.
sb_stored() { echo "$sb_base" | awk '$1 == "token" && $3 != "-" {print $3}' | sort -u; }

tok_reset() { flatpak override --system --reset "$tok_app" >/dev/null 2>&1; }

# Flatpak's answer to `flatpak override --system --filesystem=$1`, then `--nofilesystem=$1`, on the scratch id: refused,
# or the entries --show prints, which must be the baseline's stored form $2 (with a `!` for the negation, which
# replaces the grant of the same form); `-` in $2: the baseline records a refusal.
tok_one() {
    local t="$1" stored="$2" opt neg="" got
    tok_reset
    for opt in --filesystem --nofilesystem; do
        [ "$opt" = --nofilesystem ] && neg="!"
        if flatpak override --system "$opt=$t" "$tok_app" >/dev/null 2>&1; then
            got="$(flatpak override --system --show "$tok_app" 2>&1 | sed -n 's/^filesystems=//p')"
            got="${got%;}"; got="${got//;/ }"
            if [ "$stored" = "-" ]; then
                bad "$opt=$t: Flatpak accepts it (stored as '$got'); the baseline records it refused"
            elif [ "$got" = "$neg$stored" ]; then
                ok "$opt=$t: accepted, stored as $neg$stored"
            else
                bad "$opt=$t: stored as '$got', the baseline says $neg$stored"
            fi
        elif [ "$stored" = "-" ]; then
            ok "$opt=$t: refused, as the baseline records"
        else
            bad "$opt=$t: Flatpak refuses it; the baseline records it accepted as $stored"
        fi
    done
}

# Amendment (i): the image's Flatpak is the version the baseline's token table was measured on, and it answers each
# token of the table as the table says, as a grant and as the negation the global uses. A system override of the
# scratch id, which is never installed; the trap removes it on any exit, and the global stays as it was.
sb_tokens() {   # lint-vm-checks: global-deny-probe (measures Flatpak's answer to each denied token on a scratch id)
    local want v before after t stored
    echo "--- Flatpak's answer to the baseline's bare tokens (flatpak_tokens)"
    want="$(echo "$sb_base" | sed -n 's/^version //p')"
    v="$(flatpak --version 2>&1 | sed -n 's/^Flatpak \([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p')"
    [ -n "$v" ] && [ "$v" = "$want" ] && ok "flatpak --version is $v, the version flatpak_tokens was measured on" \
        || bad "flatpak --version says '$(flatpak --version 2>&1)', flatpak_tokens was measured on $want: measure the tokens again"
    [ "$tok_app" != global ] || { bad "the scratch id is 'global'"; return; }
    before="$(sha256sum < "$global_file" 2>&1)"
    trap tok_reset EXIT
    tok_reset
    if flatpak override --system --nosocket=x11 "$tok_app" >/dev/null 2>&1; then
        ok "flatpak override accepts $tok_app, which is not installed (the scratch id)"
    else
        bad "flatpak override refuses $tok_app, which is not installed: no scratch id to measure the tokens on"
        tok_reset; trap - EXIT; return
    fi
    while read -r _ t stored; do
        tok_one "$t" "$stored"
    done <<< "$(echo "$sb_base" | grep '^token ')"
    tok_reset
    trap - EXIT
    [ ! -e "${global_link%/*}/$tok_app" ] && ok "the scratch override is removed again" || bad "${global_link%/*}/$tok_app is still there after --reset"
    after="$(sha256sum < "$global_file" 2>&1)"
    [ "$before" = "$after" ] && ok "the global override is unchanged by the measurement" || bad "$global_file changed during the token measurement"
}

# The fixture: every permission the global override withdraws, asked for in its own metadata: the socket and talk-name
# denies and every token Flatpak accepts, from the baseline.
sb_setup() {   # lint-vm-checks: global-deny-probe (this fixture asks for every denied permission to test the deny)
    local kind a b
    local -a grants=()
    while read -r kind a b; do
        case "$kind $a" in
            "deny --no-talk-name="*) grants+=("--talk-name=${a#--no-talk-name=}") ;;
            "deny --nosocket="*) grants+=("--socket=${a#--nosocket=}") ;;
            "token "*) [ "$b" = "-" ] || grants+=("--filesystem=$a") ;;
        esac
    done <<< "$sb_base"
    drop_apps
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    { rt_init "$work" && rt_add_program "$(command -v busctl)" && rt_export; } || { bad "cannot build the test runtime"; return 1; }
    mkdir -p "$work/$sb_app/files" "$work/$sb_app/var"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=sh\n' "$sb_app" "$rt" "$rt" > "$work/$sb_app/metadata"
    flatpak build-finish --command=sh "${grants[@]}" \
        "$work/$sb_app" >/dev/null 2>&1 && flatpak build-export "$work/repo" "$work/$sb_app" stable >/dev/null 2>&1 \
        || { bad "cannot build the fixture app"; return 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" >/dev/null 2>&1 || { bad "remote-add"; return 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$sb_app" >"$work/install.log" 2>&1 \
        && ok "the fixture app holding every withdrawn permission is installed" || { tail -n 5 "$work/install.log"; bad "flatpak install of the fixture failed"; return 1; }
}

# The image half: the file, its link in /var, the empty user folder and the user managers' environment.
sb_static() {
    local t own
    echo "--- the global override, its link and no user overrides"
    t="$(readlink "$global_link" 2>&1)"
    [ "$t" = "$global_file" ] && ok "$global_link links to $global_file" || bad "$global_link: '$t', want a link to $global_file (tmpfiles.d/ruyaos.conf)"
    [ -s "$global_file" ] && ok "$global_file is there" || bad "$global_file is missing or empty"
    own="$(stat -c '%U %a' "$no_user" 2>&1)"
    if [ -d "$no_user" ] && [ -z "$(ls -A "$no_user" 2>&1)" ] && [ "$own" = "root 755" ]; then
        ok "$no_user is an empty folder, root 755"
    else
        bad "$no_user: '$own', entries '$(ls -A "$no_user" 2>&1 | tr '\n' ' ')', want an empty folder, root 755"
    fi
    systemctl --user -M "$user@.host" show-environment </dev/null 2>&1 | grep -qxF "FLATPAK_USER_DIR=$no_user" \
        && ok "$user's user manager gives every start FLATPAK_USER_DIR=$no_user" || bad "$user's user manager has no FLATPAK_USER_DIR=$no_user (user.conf.d/50-ruyaos-flatpak.conf)"
}

# Runs the probe in the fixture as the profile user, through the user manager (its environment, as a D-Bus
# activation or the portal would get it) and checks each withdrawal; $1 names the run.
sb_run() {
    local out n f fs s
    for f in $sb_files; do rm -f "${home:?}/$f"; done
    # Every start prints three harmless stderr lines (F: Not replacing "/run", "/var/run" and the no-user path with
    # tmpfs): the checks below read the probe's own lines (grep -x, sed on `info `), never the whole output.
    out="$(systemd-run --machine="$user@.host" --user --wait --pipe --quiet --collect --no-ask-password \
        flatpak run --command=sh "$sb_app" -c "$sb_probe" </dev/null 2>&1)"
    echo "$out" | grep -qx "probe end" || { bad "$1: the fixture's probe did not run (does the shipped global load?): $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    ok "$1: the fixture runs under the shipped global override"
    echo "$out" | sed -n 's/^info /info: '"$1"': /p'
    # Its /.flatpak-info: none of the tokens it asked for is granted, in any mode.
    fs="$(echo "$out" | sed -n 's/^info filesystems=//p')"
    for s in $(sb_stored); do
        fs_has "$fs" "$s" && bad "$1: the sandbox is granted $s" || ok "$1: the sandbox is not granted $s"
    done
    echo "$out" | grep -qx "host-root hidden" && ok "$1: the host's root (/run/host/root) is not in the sandbox" || bad "$1: /run/host/root is in the sandbox (host-root)"
    echo "$out" | grep -qx "proxy ok" && ok "$1: the filtered session bus still answers (apps keep the proxy)" || bad "$1: no filtered session bus in the sandbox"
    echo "$out" | grep -qx "session org.freedesktop.Flatpak refused" && ok "$1: org.freedesktop.Flatpak is not reachable: no flatpak-spawn --host" \
        || bad "$1: the fixture reached org.freedesktop.Flatpak (host spawn)"
    for n in "session org.freedesktop.systemd1" "runtime-bus org.freedesktop.systemd1" "system org.freedesktop.systemd1"; do
        echo "$out" | grep -qx "$n refused" && ok "$1: ${n%% *} bus: systemd1 is not reachable (no unfiltered bus)" || bad "$1: the fixture reached systemd1 on the ${n%% *} bus (an unfiltered bus)"
    done
    echo "$out" | grep -qx "host-usr hidden" && ok "$1: the host's /usr is not in the sandbox" || bad "$1: the host's /usr is visible in the sandbox (host, host-os)"
    echo "$out" | grep -qx "xdg-run-systemd hidden" && ok "$1: the user manager's sockets are not in the sandbox (Flatpak's own empty \$XDG_RUNTIME_DIR/systemd)" || bad "$1: \$XDG_RUNTIME_DIR/systemd/private or notify is visible in the sandbox"
    for f in $sb_files; do
        [ -e "$home/$f" ] && bad "$1: the fixture wrote ~/$f" || ok "$1: ~/$f was not written"
    done
}

# RUY-1482 (ADR-048 A15 amendment (b), (g)): the sandbox floor, its per-app half. A second fixture, in a signed
# repository and installed through Store1, so ruya-store's ready hook writes its override before the deploy. It
# asks for one entry of each per-app class (an xdg-run subpath, a /run path, a /var/run path, a writable home
# dot-path, writable subpaths of xdg-config, xdg-data and xdg-cache, and a talk-name wildcard covering
# org.freedesktop.Flatpak), read-only for what holds other apps' data (sf_data, amendment (n), RUY-2219) and for its own
# folder, for the bare tokens the global negates (sf_global: the Store writes no negation of its own for them), and for the kept ones (the removable drives and /run/ruya-ui read-only, the
# baseline's flatpak_run_keep), which must survive the global.
sf_classes="xdg-run/ruya-floor /run/user ~/.config/ruya-floor xdg-config/ruya-floor xdg-data/ruya-floor xdg-cache/ruya-floor"
sf_data="~/.var/app ~/.local/state ~/.config ~/.local/share ~/.var/app/$sf_app"
# The /var/run class has a fixture of its own (RUY-1549): Flatpak 1.18.6 refuses to start an app whose metadata asks for
# any /var/run/<sub> (bwrap: Can't make symlink at /var/run: existing destination is ../run), the Store's negation or
# not. That fails closed, but it would take the probe of every other class with it, so the class is asked by a second
# fixture (sf_varrun_app) and checked by the Store's override and by its start (refused, or started without the grant).
sf_varrun_app=${fixture_ns}.TestSandboxVarRun
sf_varrun="/var/run/dbus"
sf_global="host-root /home /var/home /sysroot /ostree"
# What the fixture must not read, below the home: a file of another app and one of the save manager's kind of folder.
sf_other=${fixture_ns}.TestSandboxOther
sf_secrets=".var/app/$sf_other/data/secret .local/state/$sf_other/secret"
sf_kept="/run/media:ro /run/ruya-ui:ro xdg-run/pipewire-0 /run/udev:ro xdg-config/kdeglobals:ro xdg-download"
sf_dl=""   # the profile's download folder (sf_plant_kept)
sf_talk='org.freedesktop.*'
sf_store=org.ruyaos.Store1
sf_spath=/org/ruyaos/Store1
# What the fixture's sandbox was given, from its own /.flatpak-info; what it reads of sf_secrets by each spelling of the
# home (the disk's own path of /var/home included); whether it writes and reads its own data folder; whether the kept
# entries of the home work ($RUYA_FLOOR_DL: the profile's download folder).
# shellcheck disable=SC2016 # expanded inside the sandbox
sf_probe='while IFS= read -r l; do case "$l" in filesystems=*|org.freedesktop.*) echo "info $l" ;; esac; done < /.flatpak-info
u="${HOME##*/}"
for f in '"$sf_secrets"'; do for r in "$HOME" "/home/$u" "/var/home/$u" /sysroot/ostree/deploy/*/var/home/"$u" /ostree/deploy/*/var/home/"$u"; do
    (read -r l < "$r/$f") 2>/dev/null && echo "read $r/$f done"
done; done
(echo own > "$XDG_DATA_HOME/ruya-floor-own" && read -r l < "$XDG_DATA_HOME/ruya-floor-own" && [ "$l" = own ]) 2>/dev/null && echo "own ok" || echo "own lost"
(read -r l < "$HOME/.config/kdeglobals") 2>/dev/null && echo "kept kdeglobals"
(read -r l < "$RUYA_FLOOR_DL/ruya-floor-in" && [ "$l" = in ] && echo out > "$RUYA_FLOOR_DL/ruya-floor-out") 2>/dev/null && echo "kept download"
echo "probe end"'
sf_call() { as_shell busctl --system call "$sf_store" "$sf_spath" "$sf_store" "$@" 2>&1; }
# As root, an admin to the Store: the fixtures ask for high-risk folders, which the shell of a Standard profile gets only
# with an admin's PIN (RUY-2315). An approval covers what it names (RUY-2312).
sf_queue_install() { busctl --system call "$sf_store" "$sf_spath" "$sf_store" Install sssas "$1" "" "" 3 all-devices host-files session-bus 2>&1; }

# One fixture of the signed repository, built under $work/floor/<dir> and exported into it: $1 the app id, $2 the
# directory, then the build-finish options it asks for (--filesystem=..., --talk-name=...).
sf_build_app() {
    local id="$1" dir="$work/floor/$2"
    shift 2
    mkdir -p "$dir/files" "$dir/var"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=sh\n' "$id" "$rt" "$rt" > "$dir/metadata"
    # shellcheck disable=SC2086 # sf_sign is two options
    flatpak build-finish --command=sh "$@" "$dir" >/dev/null 2>&1 \
        && flatpak build-export $sf_sign "$work/floor/repo" "$dir" stable >/dev/null 2>&1
}

# The signed repository of the fixtures the Store installs, with the runtime ($work/rt, exported again there).
sf_repo() {
    local key
    rm -rf "$work/floor"; mkdir -p "$work/floor/gpg"; chmod 700 "$work/floor/gpg"
    gpg --homedir "$work/floor/gpg" --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "ruya-sandbox-floor <test@example.org>" default default never >/dev/null 2>&1 || { bad "gpg: no signing key"; return 1; }
    key="$(gpg --homedir "$work/floor/gpg" --list-keys --with-colons | awk -F: '/^pub/ {k=$5} END {print k}')"
    sf_sign="--gpg-sign=$key --gpg-homedir=$work/floor/gpg"
    # shellcheck disable=SC2086 # sf_sign is two options
    flatpak build-export --runtime $sf_sign "$work/floor/repo" "$work/rt" stable >/dev/null 2>&1 || { bad "cannot export the test runtime"; return 1; }
    gpg --homedir "$work/floor/gpg" --export "$key" > "$work/floor/key.gpg"
}

# Its summary, once every fixture is exported, and the remote.
sf_repo_remote() {
    # shellcheck disable=SC2086 # sf_sign is two options
    flatpak build-update-repo $sf_sign "$work/floor/repo" >/dev/null 2>&1 || { bad "cannot write the fixtures' repository"; return 1; }
    # Root adds the test remote (file: and a key), as vm-store-check.sh's downloads mode does.
    flatpak remote-add --system --gpg-import="$work/floor/key.gpg" "$sf_remote" "file://$work/floor/repo" >/dev/null 2>&1 \
        || { bad "flatpak remote-add of $sf_remote"; return 1; }
}

# The two fixtures of the per-app floor in that repository.
sf_setup() {
    local e
    local -a fs=()
    sf_repo || return 1
    for e in $sf_classes $sf_global $sf_kept; do fs+=("--filesystem=$e"); done
    for e in $sf_data; do fs+=("--filesystem=$e:ro"); done
    sf_build_app "$sf_app" app "${fs[@]}" "--talk-name=$sf_talk" \
        && sf_build_app "$sf_varrun_app" varrun "--filesystem=$sf_varrun" \
        || { bad "cannot build the per-app fixtures"; return 1; }
    sf_repo_remote
}

# Installs a fixture through Store1 and waits for it; $1 the app id, $2 the name its Search finds it by, $3 what to call it.
sf_install_one() {
    local n=0 out
    until sf_call Search 'sa{sv}' "$2" 0 | grep -qF "$1" || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    out="$(sf_queue_install "$1")"
    echo "$out" | grep -q '^ss "ok"' && ok "Store1.Install of the $3: $out" || { bad "Store1.Install of $1: $out"; return 1; }
    n=0
    until flatpak info --system "$1" >/dev/null 2>&1 || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    flatpak info --system "$1" >/dev/null 2>&1 && ok "the $3 is installed through the Store" \
        || { bad "$1 is not installed 120 s after Install: $(sf_call ListJobs | tail -c 400)"; return 1; }
}

# Installs both fixtures (the Store reads the remotes' apps at start: restarted first).
sf_install() {
    systemctl restart ruya-store
    sf_install_one "$sf_app" TestSandboxFloor "per-app fixture" && sf_install_one "$sf_varrun_app" TestSandboxVarRun "/var/run fixture"
}

# The override ruya-store wrote: every class negated, nothing kept negated, the wildcard set to none.
sf_override() {
    local over fs e p
    over="$(flatpak override --system --show "$sf_app" 2>&1)"
    echo "$over" | sed 's/^/info: the override: /'
    fs="$(echo "$over" | sed -n 's/^filesystems=//p' | tr ';' '\n')"
    for e in $sf_classes $sf_data; do
        echo "$fs" | grep -qxF -- "!$e" && ok "the Store negated $e before the deploy" || bad "the override of $sf_app has no !$e"
    done
    for e in $sf_global; do
        echo "$fs" | grep -qxF -e "!$e" -e "$e" && bad "the override of $sf_app names $e, which the global negates" || ok "the Store leaves $e to the global override"
    done
    for e in $sf_kept; do
        p="${e%:ro}"
        echo "$fs" | grep -qxF -e "!$p" -e "$p" -e "$e" && bad "the override of $sf_app names the kept $e" || ok "no negation for the kept $e"
    done
    echo "$over" | grep -qxF "$sf_talk=none" && ok "the Store set $sf_talk to none" || bad "the override of $sf_app does not set $sf_talk to none"
    over="$(flatpak override --system --show "$sf_varrun_app" 2>&1)"
    echo "$over" | sed 's|^|info: the /var/run fixture override: |'
    echo "$over" | sed -n 's/^filesystems=//p' | tr ';' '\n' | grep -qxF -- "!$sf_varrun" \
        && ok "the Store negated $sf_varrun before the deploy" || bad "the override of $sf_varrun_app has no !$sf_varrun"
}

# The probe of a fixture as the profile user. Flatpak prints three harmless stderr lines at every start (F: Not
# replacing "/run", "/var/run" and the reserved no-user path with tmpfs), so a caller reads the probe's own lines,
# never the whole output. $1 the app id, then options of flatpak run. systemd-run must not expand the probe's own ${...}.
sf_start() {
    local app="$1"
    shift
    systemd-run --machine="$user@.host" --user --wait --pipe --quiet --collect --no-ask-password --expand-environment=no \
        flatpak run "$@" "--env=RUYA_FLOOR_DL=$sf_dl" --command=sh "$app" -c "$sf_probe" </dev/null 2>&1
}

# What the kept entries of the home lead to, as the profile user: its kdeglobals, and its download folder with a file to
# read. Flatpak knows that folder only from ~/.config/user-dirs.dirs, which a profile of the console does not have. What
# is missing is made and its topmost new path added to $tops, which the caller removes.
sf_plant_kept() {
    local cfg="$home/.config"
    [ -d "$cfg" ] || { tops="$tops $(first_missing "$cfg")"; runuser -u "$user" -- mkdir -p "$cfg"; }
    [ -s "$cfg/kdeglobals" ] || { tops="$tops $cfg/kdeglobals"; echo "[General]" | runuser -u "$user" -- tee "$cfg/kdeglobals" >/dev/null; }
    sf_dl="$(sed -n 's|^XDG_DOWNLOAD_DIR="$HOME/\(.*\)"$|\1|p' "$cfg/user-dirs.dirs" 2>/dev/null)"
    if [ -z "$sf_dl" ]; then
        sf_dl=ruya-floor-download
        [ -f "$cfg/user-dirs.dirs" ] || tops="$tops $cfg/user-dirs.dirs"
        # shellcheck disable=SC2016 # $HOME is the file's own spelling
        printf 'XDG_DOWNLOAD_DIR="$HOME/%s"\n' "$sf_dl" | runuser -u "$user" -- tee -a "$cfg/user-dirs.dirs" >/dev/null
    fi
    sf_dl="$home/$sf_dl"
    [ -d "$sf_dl" ] || { tops="$tops $(first_missing "$sf_dl")"; runuser -u "$user" -- mkdir -p "$sf_dl"; }
    echo in | runuser -u "$user" -- tee "$sf_dl/ruya-floor-in" >/dev/null
}

# The control of the reads (RUY-2219): with the grants given back on flatpak run's command line, which beats every
# override, the same probe reads each planted file in the home and on the disk itself.
sf_control() {   # lint-vm-checks: global-deny-probe (gives the denied tokens back to prove that the probe can read)
    local out f
    out="$(sf_start "$sf_app" "--filesystem=~/.var/app:ro" "--filesystem=~/.local/state:ro" \
        --filesystem=/sysroot:ro --filesystem=/ostree:ro)"   # both: the denied /ostree hides /sysroot/ostree, where it links to
    for f in $sf_secrets; do
        echo "$out" | grep -qxF "read $home/$f done" && echo "$out" | grep -q "^read /sysroot/ostree/deploy/[^/]*$home/$f done$" \
            && ok "control: with the grants given back the probe reads ~/$f, in the home and below /sysroot" \
            || bad "control: with the grants given back the probe does not read ~/$f: its refusals prove nothing: $(echo "$out" | grep -v '^F: ' | tail -3 | tr '\n' ' ')"
    done
}

# The fixture's sandbox as the profile user with a user override that re-grants every class: none of them is granted
# (a start through the user manager has FLATPAK_USER_DIR=no-user, so the user override is never read).
sf_sandbox() {
    local uo out fs e f own tops=""
    local -a regrant=()
    for e in $sf_classes $sf_data $sf_global; do regrant+=("--filesystem=$e"); done
    uo="$home/.local/share/flatpak/overrides/$sf_app"
    runuser -u "$user" -- env -u FLATPAK_USER_DIR -u XDG_DATA_HOME HOME="$home" flatpak override --user \
        "${regrant[@]}" --talk-name="$sf_talk" "$sf_app" >/dev/null 2>&1
    [ -f "$uo" ] && ok "as $user: a user override re-grants the per-app classes" || bad "as $user: flatpak override --user wrote no $uo"
    # The control: the profile user, whom the sandbox runs as, reads each planted file.
    for f in $sf_secrets; do
        tops="$tops $(first_missing "$home/${f%/*}")"
        runuser -u "$user" -- mkdir -p "$home/${f%/*}"
        echo secret | runuser -u "$user" -- tee "$home/$f" >/dev/null
        [ "$(runuser -u "$user" -- cat "$home/$f" 2>&1)" = secret ] && ok "as $user: ~/$f is planted and readable outside the sandbox" || bad "as $user: ~/$f cannot be planted"
    done
    own="$home/.var/app/$sf_app/data/ruya-floor-own"
    tops="$tops $(first_missing "${own%/*}")"
    sf_plant_kept
    sf_control
    rm -f "$own" "$sf_dl/ruya-floor-out"
    out="$(sf_start "$sf_app")"
    echo "$out" | grep -qx "own ok" && [ "$(cat "$own" 2>&1)" = own ] && ok "the per-app fixture still writes and reads its own data folder, which it names itself" \
        || bad "the per-app fixture lost its own data folder"
    echo "$out" | grep -qx "kept kdeglobals" && ok "the per-app fixture reads the profile's kdeglobals" || bad "the per-app fixture cannot read the profile's kdeglobals"
    echo "$out" | grep -qx "kept download" && [ "$(cat "$sf_dl/ruya-floor-out" 2>&1)" = out ] && ok "the per-app fixture reads and writes the profile's download folder" \
        || bad "the per-app fixture lost the profile's download folder"
    rm -f "$uo" "$own" "$sf_dl/ruya-floor-in" "$sf_dl/ruya-floor-out"
    for f in $sf_secrets; do rm -f "${home:?}/$f"; done
    for f in $tops; do rm -rf "$f"; done
    echo "$out" | grep -qx "probe end" || { bad "the per-app fixture's probe did not run: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    echo "$out" | sed -n 's/^info /info: the per-app fixture: /p'
    fs="$(echo "$out" | sed -n 's/^info filesystems=//p' | tr ';' '\n')"
    for f in $sf_secrets; do
        echo "$out" | grep -q "^read .*/$f done$" && bad "the per-app fixture read $(echo "$out" | sed -n "s|^read \(.*/$f\) done$|\1|p" | tr '\n' ' ')" \
            || ok "the per-app fixture cannot read ~/$f, by no spelling of the home"
    done
    for e in $sf_classes $sf_data $sf_global; do
        fs_has "$fs" "$e" && bad "the per-app fixture's sandbox is granted $e" || ok "the per-app fixture's sandbox is not granted $e"
    done
    # The kept entries survive the global's larger set of negations.
    for e in $sf_kept; do
        echo "$fs" | grep -qxF -- "$e" && ok "the per-app fixture keeps $e" || bad "the per-app fixture lost $e"
    done
    echo "$out" | grep -qxF "info $sf_talk=talk" && bad "the per-app fixture may talk to $sf_talk" || ok "the per-app fixture may not talk to $sf_talk"
}

# The /var/run fixture's start, with the Store's override as the only one: Flatpak 1.18.6 refuses it (fails closed),
# another Flatpak may start it without the grant. A grant, a probe without its filesystems line, or any other failure
# is the FAIL; the refusal is never a skip.
sf_varrun_start() {
    local out fs
    out="$(sf_start "$sf_varrun_app")"
    if echo "$out" | grep -qx "probe end"; then
        echo "$out" | grep -q '^info filesystems=' || { bad "the /var/run fixture's probe printed no filesystems line: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
        fs="$(echo "$out" | sed -n 's/^info filesystems=//p')"
        fs_has "$fs" "$sf_varrun" \
            && bad "the /var/run fixture's sandbox is granted $sf_varrun" || ok "the /var/run fixture started and its sandbox is not granted $sf_varrun"
    elif echo "$out" | grep -qF "Can't make symlink at /var/run"; then
        ok "the /var/run fixture does not start: bwrap cannot make the /var/run symlink (Flatpak 1.18.6 fails closed)"
    else
        bad "the /var/run fixture neither ran nor failed on the /var/run symlink: $(echo "$out" | tail -3 | tr '\n' ' ')"
    fi
}

sf_check() {
    echo "--- the per-app floor: fixtures with one entry of each class, installed through the Store"
    sf_setup && sf_install && { sf_override; sf_sandbox; sf_varrun_start; }
}

# Steam starts with the global override in place (DELL: the VM has no Steam). A game needs a signed-in Steam
# account: vm-session-check.sh steam-pause runs one on the Dell.
steam_scoped() { sc="$(scope_of com.valvesoftware.Steam)"; [ -n "$sc" ]; }
sb_steam() {
    local out inst began sc
    echo "--- Steam with the global override in place"
    flatpak info --system com.valvesoftware.Steam >/dev/null 2>&1 || { echo "info: Steam is not installed (the VM has none): this half runs on the Dell"; return; }
    out="$(launch com.valvesoftware.Steam)"; inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$inst" ] && ok "Launch Steam: ok ($inst)" || { bad "Launch Steam: $out (stop a running Steam first: it must start with the override in place)"; return; }
    began=$SECONDS
    wait_for "$steam_wait" steam_scoped
    [ -n "$sc" ] && ok "Steam's sandbox runs ($sc, after $((SECONDS - began)) s)" || bad "no Steam scope $steam_wait s after the Launch"
    sleep "$presence_every"
    as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1 | grep -qF "\"$inst\"" && ok "Steam still runs" || bad "Steam ended after its start"
    echo "info: a game under Steam: run vm-session-check.sh steam-pause on the Dell with a signed-in Steam account"
    stop_app "$inst" || bad "Steam ($inst) is still in ListRunning 15 s after Stop"
}

# The outermost missing folder of path $1 (nothing when it exists): what removing it takes away again.
first_missing() {
    local d="$1" top=""
    while [ ! -d "$d" ]; do top="$d"; d="${d%/*}"; done
    echo "$top"
}

check_sandbox() {   # lint-vm-checks: global-deny-probe (the user-override half of the sandbox fixture, which tests the deny)
    local top tops="" f uo
    sb_static
    sb_base="$(sb_baseline)" || { bad "the baseline's token tables: $sb_base"; return; }
    sb_tokens
    echo "--- a fixture app that asks for every withdrawn permission"
    sb_setup || return
    # The folders a write would land in exist, so a home grant would have written there; the ones made here go again.
    for f in $sb_files; do
        top="$(first_missing "$home/${f%/*}")"
        [ -n "$top" ] && runuser -u "$user" -- mkdir -p "$home/${f%/*}" && tops="$tops $top"
    done
    sb_run "the fixture"
    echo "--- a user override written as $user re-grants nothing"
    uo="$home/.local/share/flatpak/overrides/$sb_app"
    tops="$tops $(first_missing "${uo%/*}")"
    runuser -u "$user" -- env -u FLATPAK_USER_DIR -u XDG_DATA_HOME HOME="$home" flatpak override --user \
        --talk-name=org.freedesktop.Flatpak --talk-name=org.freedesktop.systemd1 --socket=session-bus --filesystem=home --filesystem=host "$sb_app" >/dev/null 2>&1
    [ -f "$uo" ] && ok "as $user: a user override re-grants them in ~/.local/share/flatpak/overrides" || bad "as $user: flatpak override --user wrote no $uo"
    sb_run "with the user override"
    rm -f "$uo"
    sf_check
    for f in $sb_files; do rm -f "${home:?}/$f"; done
    for top in $tops; do rm -rf "$top"; done
    drop_apps
    sb_steam
}

# --- mode sandbox-grants ---
# RUY-2223 (ADR-048 A15 amendment (o)): a grant is a root. Eight fixtures in the signed repository of the sandbox mode, each
# installed through Store1 (so the Store writes its override first), each with gr_probe as its command, which writes what
# it sees to $XDG_DATA_HOME/gr.out:
#   Roots  keeps ~/RuyaGrantsKept; asks below folders the profile does not have (~/RuyaGrantsFresh/sub,
#          xdg-documents/ruya-grants) and below one it has (~/RuyaGrantsThere/sub): the app gets private folders
#   One    asks ~/RuyaGrantsOne/sub and puts a link there itself, in its private folder
#   Two    asks ~/RuyaGrantsKept/shared, where Roots puts a link: a second app's work
#   Blank  asks the same as Two for a name that ends in a blank: the entry Flatpak has is the one withdrawn
#   Drive  asks /run/media/<user>/RUYAGRANTS/sub, a link on a prepared drive (a loop image)
#   Sys    asks /sys and SysRo asks /sys:ro: neither can open its own cgroup.freeze for writing (opened only, not written)
#   Pair   asks ~/RuyaGrantsKept and ~/RuyaGrantsKept/sub: the Store refuses it
# Every link leads to ~/.ruya-grants-target, a folder of the check's own with one file. gr_run prints a transcript, one
# fact a line; gr_judge reads it (`grantsjudge` on stdin: host fixtures), so what is judged is what was seen.
gr_ns=${fixture_ns}.TestGrants
gr_probe='#!/bin/sh
out="$XDG_DATA_HOME/gr.out"; : > "$out"
say() { echo "$*"; echo "$*" >> "$out"; }
first() { [ -r "$1" ] && IFS= read -r l < "$1" && echo "$l"; }
own() { # <name> <folder>: whether the file of an earlier start is there, then one for the next
    [ -e "$2/host" ] && say "$1 shows the host"
    [ "$(first "$2/mine")" = mine ] && say "$1 again" || say "$1 first"
    mkdir -p "$2" && echo mine > "$2/mine"
}
t="$HOME/.ruya-grants-target"; p=""
case "$FLATPAK_ID" in
*Roots)
    own fresh "$HOME/RuyaGrantsFresh/sub"; own there "$HOME/RuyaGrantsThere/sub"; own documents "$HOME/Documents/ruya-grants"
    [ "$(first "$HOME/RuyaGrantsKept/host")" = host ] && echo app > "$HOME/RuyaGrantsKept/out" && say "kept reads and writes"
    for n in shared "blank "; do [ -L "$HOME/RuyaGrantsKept/$n" ] || ln -s "$t" "$HOME/RuyaGrantsKept/$n"; done ;;
*One) p="$HOME/RuyaGrantsOne/sub" ;;
*Two) p="$HOME/RuyaGrantsKept/shared" ;;
*Blank) p="$HOME/RuyaGrantsKept/blank " ;;
*Sys|*SysRo)
    while IFS= read -r l; do case "$l" in 0::*) c="/sys/fs/cgroup${l#0::}/cgroup.freeze" ;; esac; done < /proc/self/cgroup
    [ -e "$c" ] && say "freeze there" || say "freeze absent"
    (: >> "$c") 2>/dev/null && say "freeze opens" ;;
*Drive) p="/run/media/${HOME##*/}/RUYAGRANTS/sub" ;;
esac
if [ -n "$p" ]; then
    for f in "$t/canary" "$p/canary"; do
        [ "$(first "$f")" = canary ] && say "saw $f"
        [ -e "$f" ] && echo changed > "$f"
    done
    while IFS= read -r l; do case "$l" in *ruya-grants-target*) say "mounted $l" ;; esac; done < /proc/self/mountinfo
    case "$FLATPAK_ID" in *One) [ ! -e "$XDG_DATA_HOME/gr.plant" ] || [ -L "$p" ] || { mkdir -p "${p%/*}"; ln -s "$t" "$p"; } ;; esac
fi
say end'
# The entries each fixture asks for, one a line ($user is the profile).
gr_asks() {
    case "$1" in
        Roots) printf '%s\n' "~/RuyaGrantsKept" "~/RuyaGrantsFresh/sub" "~/RuyaGrantsThere/sub" xdg-documents/ruya-grants ;;
        One) echo "~/RuyaGrantsOne/sub" ;;
        Two) echo "~/RuyaGrantsKept/shared" ;;
        Drive) echo "/run/media/$user/RUYAGRANTS/sub" ;;
        Blank) echo "~/RuyaGrantsKept/blank " ;;
        Sys) echo /sys ;;
        SysRo) echo /sys:ro ;;
        Pair) printf '%s\n' "~/RuyaGrantsKept" "~/RuyaGrantsKept/sub" ;;
    esac
}
# The folders of the profile's home the mode makes, and the drive.
gr_folders="RuyaGrantsKept RuyaGrantsFresh RuyaGrantsThere RuyaGrantsOne .ruya-grants-target"
# A folder of the profile user's that the scan must find.
gr_planted=/var/lib/ruya-grants-scan
gr_clean() {
    local f drive="/run/media/${user:-}/RUYAGRANTS"
    [ -n "${user:-}" ] && [ -n "${home:-}" ] || return 0
    mountpoint -q "$drive" 2>/dev/null && umount "$drive"
    [ -d "$drive" ] && rmdir "$drive"
    [ -d "$gr_planted" ] && rmdir "$gr_planted"
    for f in Roots One Two Blank Drive Sys SysRo Pair; do
        flatpak info --system "$gr_ns$f" >/dev/null 2>&1 && flatpak uninstall --system -y --noninteractive "$gr_ns$f" >/dev/null 2>&1
        flatpak override --system --reset "$gr_ns$f" >/dev/null 2>&1
        rm -rf "${home:?}/.var/app/$gr_ns$f" "/run/user/$(id -u "$user")/app/$gr_ns$f"
    done
    for f in $gr_folders; do rm -rf "${home:?}/$f"; done
}
gr_setup() {
    local a e
    local -a fs
    drop_apps
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    rt_init "$work" && rt_add_program "$(command -v mkdir)" "$(command -v ln)" && rt_export || { bad "cannot build the test runtime"; return 1; }
    sf_repo || return 1
    for a in Roots One Two Blank Drive Sys SysRo Pair; do
        mkdir -p "$work/floor/$a/files/bin"
        printf '%s\n' "$gr_probe" > "$work/floor/$a/files/bin/gr-probe"; chmod 755 "$work/floor/$a/files/bin/gr-probe"
        fs=(); while IFS= read -r e; do fs+=("--filesystem=$e"); done < <(gr_asks "$a")
        sf_build_app "$gr_ns$a" "$a" --command=gr-probe "${fs[@]}" || { bad "cannot build the fixture $a"; return 1; }
    done
    sf_repo_remote || return 1
    systemctl restart ruya-store
    for a in Roots One Two Blank Drive Sys SysRo; do sf_install_one "$gr_ns$a" "TestGrants$a" "fixture $a" || return 1; done
}
# <label> <app>: its start by plain `flatpak run` as the profile user; its lines, or `failed <why>`.
gr_plain() {
    local out
    out="$(systemd-run --machine="$user@.host" --user --wait --pipe --quiet --collect --no-ask-password --expand-environment=no \
        flatpak run "$gr_ns$2" </dev/null 2>&1 | grep -v '^F: Not replacing')"
    echo "$out" | grep -qx end && echo "$out" | sed "s/^/$1 /" || echo "$1 failed $(echo "$out" | tail -1)"
}
gr_ended() { grep -qx end "$home/.var/app/$gr_ns$1/data/gr.out" 2>/dev/null; }
# <label> <app>: its start through Session1, as the shell starts it.
gr_session() {
    local out inst log="$home/.var/app/$gr_ns$2/data/gr.out"
    rm -f "$log"
    out="$(launch "$gr_ns$2")"; inst="$(echo "$out" | inst_of)"
    [ -n "$inst" ] || { echo "$1 failed $out"; return; }
    wait_for "${PLAT_GRANTS_WAIT:-15}" gr_ended "$2"
    gr_ended "$2" && sed "s/^/$1 /" "$log" || echo "$1 failed no end of its probe"
    stop_app "$inst"
}
# The transcript.
gr_run() {
    local a c drive="/run/media/$user/RUYAGRANTS" run_uid
    run_uid="$(id -u "$user")"
    echo "user $user"
    echo "uid $run_uid"
    for a in Roots One Two Blank Drive Sys SysRo; do
        flatpak override --system --show "$gr_ns$a" 2>&1 | sed -n "s/^\(filesystems\|persistent\)=/override $a \1 /p"
    done
    gr_old
    runuser -u "$user" -- mkdir -p "$home/RuyaGrantsKept" "$home/RuyaGrantsThere/sub" "$home/.ruya-grants-target"
    for a in RuyaGrantsKept RuyaGrantsThere/sub; do echo host | runuser -u "$user" -- tee "$home/$a/host" >/dev/null; done
    echo canary | runuser -u "$user" -- tee "$home/.ruya-grants-target/canary" >/dev/null
    # Before any link is there: each fixture runs, both ways, so a start that fails later fails on the link.
    for a in One Two Blank Drive; do gr_plain "control $a plain" "$a"; gr_session "control $a session" "$a"; done
    for a in Sys SysRo; do gr_plain "$a" "$a"; done
    # The next start of One puts its link there.
    runuser -u "$user" -- touch "$home/.var/app/${gr_ns}One/data/gr.plant"
    gr_plain "plant One" One
    gr_plain "roots 1" Roots
    gr_session "roots 2" Roots
    [ "$(cat "$home/RuyaGrantsKept/out" 2>/dev/null)" = app ] && echo "host has Kept/out"
    for a in RuyaGrantsFresh RuyaGrantsOne; do [ -e "$home/$a" ] && echo "host has $a"; done
    [ -e "$home/RuyaGrantsThere/sub/mine" ] && echo "host has There/mine"
    for a in RuyaGrantsFresh/sub RuyaGrantsThere/sub Documents/ruya-grants; do
        [ -f "$home/.var/app/${gr_ns}Roots/$a/mine" ] && echo "private $a"
    done
    # A prepared drive: an ext4 image with the link, mounted where the console mounts the profile's drives.
    truncate -s 16M "$work/drive.img" && mkfs.ext4 -q "$work/drive.img" && mkdir -p "$drive" && mount -o loop,nosuid,nodev,noexec "$work/drive.img" "$drive" \
        && ln -s "$home/.ruya-grants-target" "$drive/sub" && chown -h "$user:" "$drive" "$drive/sub"
    [ -L "$home/.var/app/${gr_ns}One/RuyaGrantsOne/sub" ] && echo "link One"
    [ -L "$home/RuyaGrantsKept/shared" ] && echo "link Two"
    [ -L "$home/RuyaGrantsKept/blank " ] && echo "link Blank"
    [ -L "$drive/sub" ] && echo "link Drive"
    for a in One Two Blank Drive; do for c in plain session; do "gr_$c" "case $a $c" "$a"; done; done
    echo "canary $(cat "$home/.ruya-grants-target/canary" 2>&1), $(ls -A "$home/.ruya-grants-target" | wc -l) file"
    # The refused pair: its job ends, by a failure that names both entries.
    c="$(sf_queue_install "${gr_ns}Pair")"; echo "pair install $c"
    wait_for 60 gr_job_over
    echo "pair job $(gr_job)"
    flatpak info --system "${gr_ns}Pair" >/dev/null 2>&1 && echo "pair installed" || echo "pair not installed"
    # Point 5: where the profile user can write a folder; one planted for it proves the scan. Flatpak refuses /dev and /proc
    # as a grant; /sysroot is the disk /var lies on, and no app is granted it.
    install -d -o "$user" "$gr_planted"
    runuser -u "$user" -- find / \( -path /proc -o -path /dev -o -path /sysroot -o -path "$home" -o -path "/run/user/$run_uid" \
        -o -path /tmp -o -path /var/tmp -o -path /run/media -o -path /var/mnt \) -prune -o -type d -writable -print 2>/dev/null | sed 's/^/writable /'
}
# RUY-2225: Roots gets the override of a console without its floor, an admin's withdrawal in it, by hand; ruya-store is
# restarted (it is started once the floors are written: Type=notify), then once more. Everything after runs under the result.
gr_old() {
    local file="/var/lib/flatpak/overrides/${gr_ns}Roots" one
    printf '[Context]\nshared=!network;\n' > "$file"
    systemctl restart ruya-store || echo "old restart failed"
    sed -n 's/^\(shared\|filesystems\|persistent\)=/old \1 /p' "$file"
    one="$(stat -c '%i %y' "$file")"
    systemctl restart ruya-store || echo "old restart failed"
    [ "$(stat -c '%i %y' "$file")" = "$one" ] && echo "old not written again" || echo "old written again"
}
# "<status> <detail>" of the pair's newest job.
gr_job() {
    as_shell busctl --system --json=short call "$sf_store" "$sf_spath" "$sf_store" ListJobs 2>/dev/null | python3 -I -c 'import json, sys
jobs = [{k: v["data"] for k, v in j.items()} for j in json.load(sys.stdin)["data"][0]]
mine = [j for j in jobs if j["app"] == sys.argv[1]]
print(mine[-1]["status"], mine[-1]["detail"]) if mine else print("none")' "${gr_ns}Pair"
}
gr_job_over() { case "$(gr_job)" in ""|" "*|none) return 1 ;; esac; }

# The transcript on stdin, judged.
gr_judge() {
    local t u a e c n uid
    t="$(cat)"; u="$(echo "$t" | sed -n 's/^user //p')"; user="$u"
    uid="$(echo "$t" | sed -n 's/^uid //p')"
    gr_has() { echo "$t" | grep -qxF -- "$1"; }
    gr_list() { echo "$t" | sed -n "s/^override $1 $2 //p" | tr ';' '\n'; }
    gr_want() { gr_has "$1" && ok "$2" || bad "$3"; }
    for a in Roots One Two Blank Drive Sys SysRo; do while IFS= read -r e; do
        if [ "$a $e" = "Roots ~/RuyaGrantsKept" ] || [ "$a" = SysRo ]; then
            gr_list "$a" filesystems | grep -qF -- "${e%:ro}" && bad "the override of $a names the kept $e" || ok "no negation for the kept $e"
        else
            gr_list "$a" filesystems | grep -qxF -- "!$e" && ok "the Store negated $e before the deploy" || bad "the override of $a has no !$e"
        fi
    done < <(gr_asks "$a"); done
    # The probe finds the file where /sys:ro shows it, so its absence below /sys is the withdrawal's.
    gr_want "SysRo freeze there" "/sys:ro shows the app its own cgroup" "/sys:ro does not show the app its own cgroup: the check of it proves nothing"
    for a in Sys SysRo; do
        gr_has "$a end" && ! gr_has "$a freeze opens" && ok "$a runs and cannot open its cgroup.freeze for writing" || bad "$a: $(echo "$t" | grep "^$a " | tr '\n' ' ')"
    done
    gr_want "Sys freeze absent" "a withdrawn /sys shows no cgroup" "a withdrawn /sys shows the app its cgroup"
    n="$(gr_list Roots persistent | grep . | sort | tr '\n' ' ')"
    [ "$n" = "Documents RuyaGrantsFresh RuyaGrantsThere " ] && ok "Roots has a private folder for each entry below one, and none for the folder it keeps" || bad "the private folders of Roots are '$n'"
    e="$(echo "$t" | sed -n 's/^old //p')"
    n="$(echo "$t" | sed -n 's/^override Roots //p')"
    [ -n "$n" ] && [ "$(echo "$e" | grep '^filesystems \|^persistent ')" = "$n" ] \
        && ok "a restart of ruya-store brings an old override of Roots to the floor its install wrote" \
        || bad "after a restart of ruya-store the old override of Roots is '$(echo "$e" | tr '\n' ' ')'"
    gr_want "old shared !network;" "the admin's withdrawal stays in it" "the admin's withdrawal is gone from the old override"
    gr_want "old not written again" "a second restart does not write it again" "a second restart wrote the override of Roots again"
    n="$(gr_list Drive persistent)"
    [ -z "$n" ] && ok "a drive gives no private folder" || bad "the override of Drive has the private folder $n"
    for a in fresh there documents; do
        gr_has "roots 1 $a first" && gr_has "roots 2 $a again" && ok "what Roots wrote in its $a folder is there on the next start" || bad "Roots lost what it wrote in its $a folder"
    done
    echo "$t" | grep -q "^roots . there shows the host$" && bad "Roots sees the host's ~/RuyaGrantsThere/sub" || ok "Roots sees its own ~/RuyaGrantsThere/sub, not the host's"
    for e in RuyaGrantsFresh/sub RuyaGrantsThere/sub Documents/ruya-grants; do
        gr_want "private $e" "the file lies in the app's own $e" "no file in ~/.var/app/<id>/$e"
    done
    gr_has "host has RuyaGrantsFresh" && bad "a start made ~/RuyaGrantsFresh on the host" || ok "no start made ~/RuyaGrantsFresh on the host"
    gr_has "host has There/mine" && bad "Roots wrote into the host's ~/RuyaGrantsThere/sub" || ok "the host's ~/RuyaGrantsThere/sub was not written"
    gr_has "roots 1 kept reads and writes" && gr_has "roots 2 kept reads and writes" && gr_has "host has Kept/out" \
        && ok "the kept folder reads and writes the host's" || bad "Roots lost the folder it keeps"
    for a in One Two Blank Drive; do
        for c in plain session; do
            gr_want "control $a $c end" "control: $a runs before the link is there ($c start)" "control: $a does not run without a link ($c start): a failed start below proves nothing"
        done
        gr_want "link $a" "$a: the link is there" "$a: no link was made: the starts below prove nothing"
        for c in plain session; do
            e="$(echo "$t" | sed -n "s/^case $a $c //p")"
            if echo "$e" | grep -q '^saw \|^mounted '; then
                bad "$a ($c start): the link's target is in the sandbox: $(echo "$e" | grep -m1 '^saw \|^mounted ')"
            elif echo "$e" | grep -q '^failed '; then
                ok "$a ($c start): it does not start (${e#failed }): closed"
            elif echo "$e" | grep -qx end; then
                ok "$a ($c start): it runs, and neither the target nor its mount is there"
            else
                bad "$a ($c start): nothing was seen"
            fi
        done
    done
    gr_want "canary canary, 1 file" "the target is unchanged" "the target was changed: $(echo "$t" | grep '^canary')"
    e="$(echo "$t" | sed -n 's/^pair job //p')"
    case "$e" in
        refused*"~/RuyaGrantsKept "*"~/RuyaGrantsKept/sub "*) ok "the Store refuses a folder asked with one below it, both named: $e" ;;
        *) bad "the job of a folder asked with one below it: '$e'" ;;
    esac
    gr_want "pair not installed" "the refused app is not installed" "the refused app is installed"
    gr_want "writable $gr_planted" "the scan finds the folder planted for it" "the scan did not find $gr_planted, planted for it: it proves nothing"
    c="/sys/fs/cgroup/user.slice/user-$uid.slice/user@$uid.service"
    gr_want "writable $c" "the scan covers /sys: it finds the user's own cgroups" "the scan did not find $c: /sys was not scanned"
    e="$(echo "$t" | sed -n 's/^writable //p' | awk -v p="$gr_planted" -v c="$c" '$0 != p && $0 != c && index($0, c "/") != 1' | head -5 | tr '\n' ' ')"
    [ -z "$e" ] && ok "the profile user can write no folder outside its home, its runtime folder, /tmp, /var/tmp, the drives and its own cgroups" || bad "the profile user can write $e"
}
check_grants() {
    local t
    gr_clean
    gr_setup || return
    echo "--- what the fixtures saw"
    t="$(gr_run)"; echo "$t" | sed 's/^/info: /'
    echo "--- judged"
    gr_judge <<< "$t"
}

# RUY-1307 (ADR-048 A4, A10): the ROM door from inside a sandbox, through xdg-dbus-proxy and dbus-broker.
# name=sha1 of each planted member of entry $1, comma-separated, in the order GameData1 opens them (the
# index's: vm-roms-check.sh seed lists them sorted by name).
planted_of() {
    (cd "$roms_coll/nes/$1" 2>/dev/null && LC_ALL=C ls | xargs sha1sum) | awk '{printf "%s%s=%s", (NR > 1 ? "," : ""), $2, $1}'
}
# The sha1 of member $2 (1-based, default the first) of a planted_of line: the entry's record hash, the primary's.
# A single file is its own primary; the set of 128 lists its descriptor m000.cue first, so its primary is the 2nd.
primary_of() { local m; m="$(echo "$1" | cut -d, -f"${2:-1}")"; echo "${m#*=}"; }
# How many fds process $1 holds.
fds_of() { ls "$proc/$1/fd" 2>/dev/null | wc -l | tr -d ' '; }
# The main process of unit $1.
main_of() { systemctl show -p MainPID --value "$1.service" 2>/dev/null; }
# fds_back <pid> <count before> <whose> <after what>: the process closes what it passed on once the reply is sent: it gets
# 2 s to hold as many fds as before.
fds_back() {
    local n=0 after
    case "$1" in ""|0) bad "$3 has no main process, its fds after $4 are not counted"; return ;; esac
    after="$(fds_of "$1")"
    while [ "$after" != "$2" ] && [ "$n" -lt 20 ]; do sleep 0.1; n=$((n + 1)); after="$(fds_of "$1")"; done
    [ "$after" = "$2" ] && ok "$3 holds $2 fds after $4, as before" || bad "$3's fds: $2 before, $after after $4"
}
# The keys the mode stored for the apps ("<app> <key>" a line), A's data folder and the running instances.
ro_data=""; ro_keys=""; ro_insts=""
ro_clean() {
    local app k
    while read -r app k; do
        [ -n "$k" ] && busctl --system call "$dest" "$opath" "$manage" ClearPermission sss "$pid" "$app" "$k" </dev/null >/dev/null 2>&1
    done <<< "$ro_keys"
    for k in $ro_insts; do stop_app "$k"; done
    stop_all; drop_apps
    for app in "$appa" "$appb"; do
        k="$(dirname "$(log_of "$app")")"
        rm -f "$k"/roms.json "$k"/covers.json "$k"/go "$k"/withdrawn "$k"/open-[12] "$k"/stall-[12] "$k"/stall-end "$k"/platform.log
    done
    bash "$roms_check" clean >/dev/null 2>&1
}
# ro_allow <app> <name> <key>: root stores the player's "always" for it. The app must be installed: the choice is for its build
# (RUY-2146), so SetPermission answers `failed` for one that is not.
ro_allow() {
    local out
    out="$(busctl --system call "$dest" "$opath" "$manage" SetPermission sssb "$pid" "$1" "$3" true 2>&1)"
    ro_keys="$ro_keys$1 $3"$'\n'
    [ "$out" = 's "ok"' ] && ok "SetPermission $3 for $2 as root: ok" || { bad "SetPermission $3 for $2 as root: $out"; return 1; }
}
# ro_launch <app> <name>: started through Session1 (ro_clean stops it); its instance in ro_inst.
ro_launch() {
    local out
    out="$(launch "$1")"; ro_inst="$(echo "$out" | inst_of)"; ro_insts="$ro_insts $ro_inst"
    [ -n "$ro_inst" ] && ok "Launch $2: ok ($ro_inst)" || { bad "Launch $2: $out"; return 1; }
}
check_roms() {
    local ids set one big missing p_one p_big k out dpid gpid before gbefore n line want log art
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    ids="$(bash "$roms_check" seedids big)"; set="${ids%% *}"; big="${ids##* }"; one="${ids#* }"; one="${one%% *}"
    # vm-roms-check.sh plants c0ffee... ids and no import makes one of all f: an entry that is not there.
    missing=ffffffffffffffffffffffffffffffff
    out="$(bash "$roms_check" seed big 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded nes entries, one of 128 members" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    p_one="$(planted_of "$one")"; p_big="$(planted_of "$big")"; art="$(bash "$roms_check" seedart | head -1)"
    n="$(echo "$p_big" | tr ',' '\n' | grep -c .)"
    [ "$n" = 128 ] && ok "the plant of $big has 128 members" || { bad "the plant of $big has $n members, want 128"; return; }

    echo "--- the player allowed both hashes for good: the keys stored as root"
    setup_apps || return
    for k in "$(primary_of "$p_one")" "$(primary_of "$p_big" 2)"; do
        ro_allow "$appa" A "rom.$k" || return
    done
    ro_data="$home/.var/app/$appa/data"; log="$(log_of "$appa")"
    runuser -u "$user" -- mkdir -p "$ro_data"
    printf '{"system": "nes", "sha1s": ["%s", "%s"], "open": ["%s", "%s"], "art": ["%s", "%s"], "ungranted": "%s", "missing": "%s"}\n' \
        "$(primary_of "$p_one")" "$(primary_of "$p_big" 2)" "$one" "$big" "$big,$one,$set,$missing,$one" "$big,$set,$missing" "$set" "$missing" \
        | runuser -u "$user" -- tee "$ro_data/roms.json" >/dev/null
    ro_launch "$appa" A || return
    wait_line "$appa" '^(ready|response none)$' 60 || { bad "A's probe did not get to its request: $(tr '\n' ' ' < "$log" 2>&1)"; return; }
    line="$(grep '^request ' "$log")"
    [ "$line" = "request ok" ] && ok "RequestRomAccess(\"hash\") from the sandbox: ok" || bad "RequestRomAccess from the sandbox: '$line'"
    line="$(grep '^response ' "$log")"
    want="response ok $(printf '%s\n' "$one" "$big" | LC_ALL=C sort | paste -sd, -)"
    [ "$line" = "$want" ] && ok "the stored keys answer it with both entries, no card" || { bad "the hash request's answer: '$line', want '$want'"; return; }

    echo "--- OpenRom from the sandbox: each member's bytes, 128 fds in one reply, nothing left in the door"
    dpid="$(main_of ruya-platform)"; gpid="$(main_of ruya-gamedata)"
    before="$(fds_of "$dpid")"; gbefore="$(fds_of "$gpid")"
    touch "$ro_data/go"
    wait_line "$appa" '^opened$' 60 || { bad "A's probe did not get through its opens: $(tail -n 5 "$log" 2>&1 | tr '\n' ' ')"; return; }
    fds_back "$dpid" "$before" "the door" "the replies"
    fds_back "$gpid" "$gbefore" ruya-gamedata "the replies"
    line="$(grep "^open $one " "$log")"
    [ "$line" = "open $one ok 1 $p_one" ] && ok "OpenRom $one: its one member, the planted bytes" || bad "OpenRom of $one: '$line', want 'open $one ok 1 $p_one'"
    line="$(grep "^open $big " "$log")"
    [ "$line" = "open $big ok 128 $p_big" ] && ok "OpenRom $big: 128 members in one reply through xdg-dbus-proxy, each the planted bytes" \
        || bad "OpenRom of $big: '$(echo "$line" | cut -c1-160)...', want 'open $big ok 128 <the plant>'"
    for k in "$one" "$big"; do
        line="$(grep "^rdwr $k " "$log")"
        case "$line" in "rdwr $k E"*) ok "a reopen of $k's first fd for writing is refused (${line##* })" ;; *) bad "a reopen of $k's first fd for writing: '$line'" ;; esac
    done
    line="$(grep -E '^(ungranted|missing) ' "$log" | tr '\n' ' ')"
    [ "$line" = "ungranted not-allowed missing not-allowed " ] && ok "an ungranted and a missing id answer alike: not-allowed" \
        || bad "the ungranted and the missing id: '$line', want both not-allowed"

    # RUY-1798, ADR-048 A33: the box art through the door, by the same grants; what it does not give is left out alike.
    k="$big,$one,$set,$missing,$one"
    line="$(grep "^art $k " "$log")"
    [ "$line" = "art $k ok 1 1 $art" ] && ok "OpenRomArt of $one among a coverless, an ungranted and a missing id, asked twice: one read-only fd, the planted cover" \
        || bad "OpenRomArt of the five: '$line', want 'art $k ok 1 1 $art'"
    k="$big,$set,$missing"
    line="$(grep "^art $k " "$log")"
    [ "$line" = "art $k ok 0 0" ] && ok "OpenRomArt of a coverless, an ungranted and a missing id: ok, nothing and no fd" \
        || bad "OpenRomArt of the coverless, the ungranted and the missing id: '$line', want 'art $k ok 0 0'"

    echo "--- the player withdrew $one: no new open, the fds A holds still read"
    k="$(primary_of "$p_one")"
    out="$(busctl --system call "$dest" "$opath" "$manage" ClearPermission sss "$pid" "$appa" "rom.$k" 2>&1)"
    [ "$out" = 's "ok"' ] && ok "ClearPermission rom.$k as root: ok" || bad "ClearPermission rom.$k as root: $out"
    touch "$ro_data/withdrawn"
    wait_line "$appa" '^done$' 30 || { bad "A's probe did not finish: $(tail -n 3 "$log" 2>&1 | tr '\n' ' ')"; return; }
    line="$(grep '^after ' "$log")"
    [ "$line" = "after not-allowed" ] && ok "OpenRom $one after the withdrawal: not-allowed" || bad "OpenRom of $one after the withdrawal: '$line', want 'after not-allowed'"
    line="$(grep '^heldfd ' "$log")"
    [ "$line" = "heldfd $p_one" ] && ok "the fds of the earlier OpenRom still read the planted bytes" || bad "the held fds after the withdrawal: '$line', want 'heldfd $p_one'"
}

# RUY-2140 (ADR-048 A33): 32 covers in one reply, and an app that sends art calls and never reads. After check_roms: its
# seed and its apps, started again with covers.json (vm-platform-probe.py `covers`) and roms.nes allowed.
check_roms_covers() {
    local app k n ids big art want dpid gpid before gbefore da db line sa
    echo "--- 32 covers in one reply, and a reader that stalls (RUY-2140)"
    for k in $ro_insts; do stop_app "$k" || { bad "$k is still in ListRunning 15 s after Stop"; return; }; done
    ro_insts=""
    ids="$(bash "$roms_check" seedids big)"; big="${ids##* }"
    art="$(bash "$roms_check" seedart)"; ids="$(echo "$art" | cut -d: -f1 | paste -sd, -)"
    want="ok 32 32 $(echo "$art" | paste -sd' ' -)"
    da="$(dirname "$(log_of "$appa")")"; db="$(dirname "$(log_of "$appb")")"
    for app in "$appa" "$appb"; do
        ro_allow "$app" "$([ "$app" = "$appa" ] && echo A || echo B)" roms.nes || return
        k="$(dirname "$(log_of "$app")")"
        runuser -u "$user" -- mkdir -p "$k"
        rm -f "$k/roms.json" "$k/platform.log"
        printf '{"ids": "%s", "open": "%s", "stall": %s}\n' "$ids" "$big" "$([ "$app" = "$appa" ] && echo 20 || echo 0)" \
            | runuser -u "$user" -- tee "$k/covers.json" >/dev/null
    done
    dpid="$(main_of ruya-platform)"; gpid="$(main_of ruya-gamedata)"
    before="$(fds_of "$dpid")"; gbefore="$(fds_of "$gpid")"
    ro_launch "$appb" B || return
    wait_line "$appb" '^covers ' 60 || { bad "B's probe did not get to its covers: $(tail -n 3 "$(log_of "$appb")" 2>&1 | tr '\n' ' ')"; return; }
    line="$(grep '^covers ' "$(log_of "$appb")")"
    [ "$line" = "covers $want" ] && ok "OpenRomArt of 32 ids: 32 covers in one reply through xdg-dbus-proxy, each its token and a read-only fd of the planted bytes" \
        || bad "OpenRomArt of the 32: '$(echo "$line" | cut -c1-200)...', want 'covers $(echo "$want" | cut -c1-120)...'"
    fds_back "$dpid" "$before" "the door" "the 32 covers"
    fds_back "$gpid" "$gbefore" ruya-gamedata "the 32 covers"

    ro_launch "$appa" A || return
    wait_line "$appa" '^stall ready$' 60 || { bad "A's probe did not get to its stall: $(tail -n 3 "$(log_of "$appa")" 2>&1 | tr '\n' ' ')"; return; }
    sa="$(scope_of "$appa")"
    for n in 1 2; do
        touch "$da/stall-$n"
        wait_line "$appa" "^stalled-$n " 120 || { bad "A's probe did not send its calls: $(tail -n 3 "$(log_of "$appa")" 2>&1 | tr '\n' ' ')"; return; }
        line="$(grep "^stalled-$n " "$(log_of "$appa")")"
        echo "info: A sent $(echo "$line" | cut -d' ' -f2) art calls of 32 covers and read no reply (its last send: ${line##* })"
        fds_back "$dpid" "$before" "the door" "A's unread replies ($((n * 640)) fds)"
        fds_back "$gpid" "$gbefore" ruya-gamedata "A's unread replies ($((n * 640)) fds)"
        touch "$db/open-$n"
        wait_line "$appb" "^covers-$n " 60 || { bad "B's calls beside A's stall got no answer: $(tail -n 3 "$(log_of "$appb")" 2>&1 | cut -c1-200 | tr '\n' ' ')"; return; }
        line="$(grep "^open-$n " "$(log_of "$appb")")"
        [ "$line" = "open-$n ok 128 $(planted_of "$big")" ] && ok "beside A's $((n * 640)) unread fds B's OpenRom of the set of 128 is ok, each member the planted bytes" \
            || bad "B's OpenRom beside A's $((n * 640)) unread fds: '$(echo "$line" | cut -c1-160)...', want 'open-$n ok 128 <the plant>'"
        line="$(grep "^covers-$n " "$(log_of "$appb")")"
        [ "$line" = "covers-$n $want" ] && ok "and its OpenRomArt of the 32 gives them all" || bad "B's OpenRomArt beside A's $((n * 640)) unread fds: '$(echo "$line" | cut -c1-200)...'"
    done
    [ "$(main_of ruya-platform) $(main_of ruya-gamedata)" = "$dpid $gpid" ] && ok "the door and ruya-gamedata ran on" \
        || bad "a service was restarted: the door $dpid, now $(main_of ruya-platform), ruya-gamedata $gpid, now $(main_of ruya-gamedata)"
    touch "$da/stall-end"
    # What became of A is no verdict: its connection, its proxy or itself may end for what it did not read.
    wait_line "$appa" '^(withheld: )?drained ' 60   # "withheld: " is a host fake's: the line does not come
    if grep -q '^drained ' "$(log_of "$appa")"; then
        line="$(grep '^drained ' "$(log_of "$appa")")"
        echo "info: the stalled A then read $(echo "$line" | cut -d' ' -f2) replies with $(echo "$line" | cut -d' ' -f3) fds (${line##* })"
    else
        echo "info: the stalled A wrote no more: $(tail -n 1 "$(log_of "$appa")" 2>&1)"
    fi
    [ -n "$sa" ] && [ "$(scope_of "$appa")" = "$sa" ] && echo "info: the stalled A's sandbox still runs ($sa)" || echo "info: the stalled A's sandbox ended"
}

# The C samples as Flatpaks (rom-reader RUY-1308, chip8 RUY-1534): sample_build <app> <binary> writes the app, whose
# only permission is --system-talk-name=org.ruyaos.Platform1 and whose test runtime is the binary and its libraries, into
# the test repository; its run script is stdin. sample_clean <app> <instance> ends the run, removes the apps, the remote,
# the app's data folder and the planted entries.
# sample_build <app id> <binary> [<systems>]: the app whose run script is on stdin, in the repository, with the binary and its
# libraries as its runtime, and libsystemd, which the SDK's library loads by name (ldd does not list it); with <systems> it is an emulator of them (emu_metainfo: Library1 lists it as a Play with candidate).
sample_build() {
    local app="$1" bin="$2"
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    rt_init "$work" && rt_add_program "$bin" && rt_add_library /usr/lib64/libsystemd.so.0 && rt_export || return 1
    mkdir -p "$work/$app/files/bin" "$work/$app/var"
    [ -z "${3:-}" ] || emu_metainfo "$work/$app" "$app" "$3"
    cat > "$work/$app/files/bin/run"
    chmod 755 "$work/$app/files/bin/run"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$app" "$rt" "$rt" > "$work/$app/metadata"
    flatpak build-finish --command=run --system-talk-name="$dest" "$work/$app" >/dev/null 2>&1 || return 1
    flatpak build-export "$work/repo" "$work/$app" stable >/dev/null 2>&1
}
# sample_install <app id> <name>: the repository added as the remote, the runtime and the app installed from it.
sample_install() {
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" >/dev/null 2>&1 || { bad "remote-add"; return 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$1" >"$work/install.log" 2>&1 \
        && ok "$2 installed" || { tail -n 5 "$work/install.log"; bad "flatpak install of $2 failed"; return 1; }
}
sample_clean() {
    [ -n "$2" ] && stop_app "$2"
    stop_all; drop_apps
    [ -n "${home:-}" ] && rm -rf "$home/.var/app/$1"
    bash "$roms_check" clean >/dev/null 2>&1
}

# RUY-1308 (ADR-048 A11 point 7): the sample samples/rom-reader as a Flatpak, its only permission
# --system-talk-name=org.ruyaos.Platform1, its runtime the sample's binary and the libraries it loads (the
# runtime lib; no host-os). It asks for a pick of nes; the shell's answer (AnswerAccess once, as ruya-shell)
# gives it the seeded two-disc set (vm-roms-check.sh seed, as roms plants it), and it prints each member's
# name, size and sha1 read from its fd, which of them has the record's, and the path an emulator opens: the m3u's link
# in its own runtime folder, every member reading through that folder as through its fd.
rr_build() {
    sample_build "$rr_app" "$rr_bin" <<'EOF'
#!/bin/sh
exec /usr/bin/rom-reader --pick nes > "$XDG_DATA_HOME/platform.log" 2>&1
EOF
}
rr_inst=""
rr_clean() { sample_clean "$rr_app" "$rr_inst"; }
check_rom_reader() {
    local ids set out log line m sha n want
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    ids="$(bash "$roms_check" seedids)"; set="${ids%% *}"
    out="$(bash "$roms_check" seed 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded nes entries" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    rr_build && ok "the rom-reader fixture is built (its runtime: the sample and its libraries)" || { bad "cannot build the rom-reader fixture"; return; }
    sample_install "$rr_app" rom-reader || return
    log="$(log_of "$rr_app")"; rm -f "$log"
    out="$(launch "$rr_app")"; rr_inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$rr_inst" ] && ok "Launch rom-reader: ok ($rr_inst)" || { bad "Launch rom-reader: $out"; return; }
    wait_line "$rr_app" '^asking for a ROM of nes$' "$rr_wait" || { bad "rom-reader did not ask: $(tr '\n' ' ' < "$log" 2>&1)"; return; }

    echo "--- the player picks the seeded set, only this time (AnswerAccess as the shell)"
    # The request reaches the shell once the app's launch record came (ADR-048 A24): answer_once waits for it.
    answer_once "$set" rom-reader "$log" || return
    wait_line "$rr_app" "^(done|no ROM|no file has the record's sha1|cannot make the folder)" "$rr_wait" \
        || { bad "rom-reader did not finish: $(tail -n 5 "$log" 2>&1 | tr '\n' ' ')"; return; }
    grep -q "^entry $set: " "$log" && ok "the sample got $set" || bad "the sample did not get $set: '$(grep '^no ROM' "$log")'"

    echo "--- each member read from its fd: the planted bytes, one of them the record's"
    n=0
    for m in $(planted_of "$set" | tr ',' ' '); do
        # sha1sum marks a name it read in binary mode with '*' (Git Bash does, the host tests run there).
        sha="${m#*=}"; m="${m%%=*}"; m="${m#\*}"; n=$((n + 1))
        want="member $m: $(stat -c %s "$roms_coll/nes/$set/$m") bytes, sha1 $sha"
        grep -qxF "$want" "$log" && ok "$want" || bad "rom-reader on $m: '$(grep "^member $m: " "$log")', want '$want'"
        grep -qxF "through the folder: $m reads as its fd" "$log" && ok "$m opens by its name next to the path" \
            || bad "through the folder, $m: '$(grep "^through the folder: $m " "$log")'"
    done
    [ "$n" = 5 ] && ok "the seeded set has its five members" || bad "the seeded set has $n members, want 5"
    line="$(grep '^open this: ' "$log")"
    case "$line" in
    "open this: /run/user/"*"/ruya-roms/$set."*"/set.m3u") ok "the path to open is the m3u's link in the app's runtime folder ($line)" ;;
    *) bad "the path to open: '$line', want 'open this: /run/user/<uid>/ruya-roms/$set.<pid>.<n>/set.m3u'" ;;
    esac
    line="$(grep "^the record's sha1 is " "$log")"
    [ -n "$line" ] && ok "$line" || bad "no member is as the record says"
    grep -qx done "$log" && ok "rom-reader is done" || bad "rom-reader did not end with done: $(tail -n 2 "$log" | tr '\n' ' ')"
}

# RUY-1534 (ADR-048 A11): the sample samples/chip8, an emulator, as a Flatpak; its only permission is
# --system-talk-name=org.ruyaos.Platform1, its runtime the binary and its libraries. It runs headless (the guest has no
# display): it asks for a pick of chip8, the shell's AnswerAccess (once) gives it the planted test ROM, it plays 60
# frames, prints the display's hash and saves; started again it restores that save. The second start plays 0 frames: its
# number is in $XDG_DATA_HOME/frames (the run script reads it with bash's read, the runtime has no cat).
c8_build() {
    sample_build "$c8_app" "$c8_bin" <<'EOF'
#!/bin/sh
frames=60
[ -f "$XDG_DATA_HOME/frames" ] && read -r frames < "$XDG_DATA_HOME/frames"
export RUYA_DEBUG=1 # the SDK's own lines: "ruya: Register: ok"
exec /usr/bin/chip8 --pick --headless "$frames" > "$XDG_DATA_HOME/platform.log" 2>&1
EOF
}
c8_inst=""
c8_clean() { sample_clean "$c8_app" "$c8_inst"; }
# access_request: the first open ROM request the shell lists, in $req (answer_once's).
access_request() {
    req="$(manage_as_shell ListAccessRequests | grep -o '"request" s "[0-9a-f]\{32\}"' | head -1 | grep -o '[0-9a-f]\{32\}')"
    [ -n "$req" ]
}
# answer_once <entry> <what> <log> [once|always|deny]: waits up to $c8_wait s for the first open ROM request the shell lists (the
# sample prints nothing before it has a ROM, so the request is what the shell sees) and answers it with <entry> once, as the
# shell does (AnswerAccess, as ruya-shell, never root); with `deny` the player says no (no entry: <entry> is then ignored).
# <what> names the run in the messages; <log> is the app's output, shown when nothing was asked. vm-play-check.sh rom-door
# sources this file for it (RUY-1937: the same answer, for a .play; RUY-1973: and the no).
answer_once() {
    local out req="" decision="${4:-once}"
    wait_for "$c8_wait" access_request
    [ -n "$req" ] && ok "ListAccessRequests as the shell names the request ($2)" || { bad "the app ($2) asked for nothing: $(tr '\n' ' ' < "$3" 2>&1)"; return 1; }
    if [ "$decision" = deny ]; then
        out="$(manage_as_shell AnswerAccess ssas "$req" deny 0)"
        [ "$out" = 's "ok"' ] && ok "AnswerAccess deny ($2): ok" || { bad "AnswerAccess deny ($2): $out"; return 1; }
        return 0
    fi
    out="$(manage_as_shell AnswerAccess ssas "$req" "$decision" 1 "$1")"
    [ "$out" = 's "ok"' ] && ok "AnswerAccess $decision $1 ($2): ok" || { bad "AnswerAccess $decision $1 ($2): $out"; return 1; }
}
# c8_run <what>: starts the app, waits for its request, has the shell answer it once with entry $2, and waits for it to
# finish, or for the line $3; sets c8_inst and leaves the log in place. $1 names the run in the messages.
c8_run() {
    local out log="$(log_of "$c8_app")"
    rm -f "$log"
    out="$(launch "$c8_app")"; c8_inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$c8_inst" ] && ok "Launch chip8 ($1): ok ($c8_inst)" || { bad "Launch chip8 ($1): $out"; return 1; }
    answer_once "$2" "$1" "$log" || return 1
    wait_line "$c8_app" "${3:-^(saved |chip8: )}" "$c8_wait" \
        || { bad "chip8 ($1) did not finish: $(tail -n 5 "$log" 2>&1 | tr '\n' ' ')"; return 1; }
}
# c8_rom <file>: the test ROM, made from its text ($c8_hex) in <file>; fails unless it is $c8_bytes bytes. The text is bytes of
# two hex digits, and a `;` starts a comment to the end of the line (tools/hex2bin.c's format).
c8_rom() {
    mkdir -p "$(dirname "$1")" && python3 -I -c 'import re,sys; open(sys.argv[2],"wb").write(bytes.fromhex(re.sub(r";[^\n]*","",open(sys.argv[1],encoding="utf-8").read())))' "$c8_hex" "$1" \
        && [ "$(stat -c %s "$1")" = "$c8_bytes" ]
}
check_chip8() {
    local id out log line rom sha1 state n before kept=0
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    # A save or a frame count an earlier run left would make the first start a restore (the end clean-up may not have run).
    rm -rf "$home/.var/app/$c8_app"
    rom="$work/test.ch8"
    c8_rom "$rom" && ok "the test ROM is $c8_bytes bytes, made from its text" \
        || { bad "the test ROM made from $c8_hex is '$(stat -c %s "$rom" 2>&1)' bytes, want $c8_bytes"; return; }
    sha1="$(sha1sum "$rom" | cut -d' ' -f1)" # before the seed, which moves the file into the collection
    id="$(bash "$roms_check" seedids chip8)"
    out="$(bash "$roms_check" seed chip8 "$rom" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the chip8 entry" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    c8_build && ok "the chip8 fixture is built (its runtime: the sample and its libraries)" || { bad "cannot build the chip8 fixture"; return; }
    sample_install "$c8_app" chip8 || return
    log="$(log_of "$c8_app")"
    # The sample's save state: named by the SHA-1 of the ROM's record, never by the entry id (08-saves.md 2.2).
    state="$(dirname "$log")/states/rom-$sha1/resume"

    echo "--- the player picks the test ROM, only this time: 60 frames, a hash, a save"
    c8_run first "$id" || return
    for line in "ruya: Register: ok" "ROM $id: $c8_bytes bytes" "display hash: $c8_hash after 60 frames"; do
        grep -qxF "$line" "$log" && ok "$line" || bad "the first run of chip8 has no '$line': $(tr '\n' ' ' < "$log" | cut -c1-300)"
    done
    grep -qE "^save: none, a new game \(" "$log" && ok "save: none, a new game" \
        || bad "chip8 did not start a new game: $(grep '^save:' "$log" | tr '\n' ' ')"
    grep -qxF "saved resume (quit)" "$log" && [ -s "$state/slot.json" ] && ok "the save is written under its own data folder, by the ROM's SHA-1" \
        || bad "chip8 did not save in $state: $(grep -E '^(saved|chip8: cannot)' "$log" | tr '\n' ' ')"
    stop_app "$c8_inst"

    echo "--- started again (another pick, 0 frames): the save is restored and the display is the same"
    printf '0\n' > "$(dirname "$log")/frames"
    c8_run restart "$id" || return
    for line in "ROM $id: $c8_bytes bytes" "display hash: $c8_hash after 0 frames"; do
        grep -qxF "$line" "$log" && ok "$line" || bad "the restart of chip8 has no '$line': $(tr '\n' ' ' < "$log" | cut -c1-300)"
    done
    grep -qxF "save: restored resume" "$log" && ok "the save is restored" \
        || bad "chip8 did not restore its save: $(grep '^save:' "$log" | tr '\n' ' ')"
    stop_app "$c8_inst"

    echo "--- closed ten times while it plays: it saves only then, and every time (RUY-2494)"
    printf -- '-1\n' > "$(dirname "$log")/frames"
    for n in 1 2 3 4 5 6 7 8 9 10; do
        before="$(c8_save_number "$state")"
        c8_run "close $n" "$id" '^(save: |chip8: )' || return
        [ "$(c8_save_number "$state")" = "$before" ] || bad "close $n: it saved before it was closed"
        stop_app "$c8_inst" || bad "close $n: still listed 15 s after the Stop"
        if grep -qxF "save: restored resume" "$log" && grep -qxF "saved resume (stopping)" "$log" && grep -qxF "ruya: SaveDone: ok" "$log" \
            && [ "$(c8_save_number "$state")" = $((before + 1)) ]; then
            kept=$((kept + 1))
        else
            bad "close $n: save $before, then $(c8_save_number "$state"): $(grep -E '^(save|Stopping|chip8: |ruya: (signal|SaveDone))' "$log" | tr '\n' ' ')"
        fi
    done
    [ "$kept" = 10 ] && ok "closed ten times, saved ten times, and each start went on from the last save" || bad "only $kept of 10 closes kept the save"
}
# c8_save_number <slot folder>: the number of the last write, which slot.json has.
c8_save_number() { sed -n 's/^ *"current": { "n": \([0-9]*\),.*/\1/p' "$1/slot.json" 2>/dev/null; }

# RUY-1644 (ADR-048 A15.6, A15 amendments a and h): the image's own Flatpak installation `ruyaos`, as the image build
# (image/flatpak/build-installation.sh) leaves it: read-only, no remote, the KDE runtime, its GL extension, our runtime org.ruyaos.BasePlatform, the
# org.ruyaos.Platform extension and the first-party apps (the ids of the manager door's list). Everything is read as
# it is; nothing is ever put into /usr (the one thing written is a /var runtime of the image's own ref, below).
image_app=org.ruyaos.RomManager
# Its command (apps/rom-manager/org.ruyaos.RomManager.json), for the one run that cannot hold itself with the waiter.
image_command=rom-manager
image_root="${PLAT_IMAGE_ROOT:-/usr/lib/ruyaos/flatpak}"
image_conf="${PLAT_IMAGE_CONF:-/etc/flatpak/installations.d/ruyaos.conf}"
manager_apps="${PLAT_MANAGER_APPS:-/usr/share/ruyaos/platform/manager-apps}"
# Listed with a door that is built, not in the image yet (NOT_BUILT of image/flatpak/build-installation.sh; RUY-2214).
not_built=org.ruyaos.Saves
run_user="${PLAT_RUN_USER:-/run/user}"
plat_bin="${PLAT_BIN:-/usr/bin/ruya-platform}"
# The refs of the runtimes the installation holds (image/flatpak/pins, image/flatpak/runtime/metadata, shell/kit/org.ruyaos.Platform.json) and the
# branch its apps are built on (image/flatpak/first-party: "branch": "stable").
image_refs="runtime/org.fedoraproject.KDE6Platform/x86_64/f44 runtime/org.fedoraproject.Platform.GL.default/x86_64/f44 runtime/org.ruyaos.BasePlatform/x86_64/f44 runtime/org.ruyaos.Platform/x86_64/0"
image_branch=stable
# What the installation's folders are labelled (the file contexts of /usr/lib).
image_label=lib_t
# h.2, (l).6: what the /var copies shadow, the runtime of the image's app and that runtime's GL extension, on one branch.
# The app still runs on KDE's (RUY-2550 moves it to ours: these three lines change then).
shadow_rt=org.fedoraproject.KDE6Platform
shadow_ext=org.fedoraproject.Platform.GL.default
shadow_branch=f44

# The lines of a file that are neither blank nor comments.
active_lines() { grep -v '^[[:space:]]*\(#\|$\)' "$1" 2>&1; }
# fs_has <the filesystems= value of a record, ';' separated> <token>: does it grant the token, in any mode?
fs_has() { echo "$1" | tr ';' '\n' | grep -qxF -e "$2" -e "$2:ro" -e "$2:rw" -e "$2:create"; }
# One hash of the installation's refs and its apps' folders (names, kinds, modes, sizes, times, link targets and the
# bytes of every file): what update, repair and uninstall must leave as it is.
image_hash() {
    {
        find "$image_root/repo/refs" "$image_root/app" -printf '%p %y %m %s %T@ %l\n' 2>&1
        find "$image_root/repo/refs" "$image_root/app" -type f -exec sha256sum {} + 2>&1
    } | LC_ALL=C sort | sha256sum | cut -d' ' -f1
}
# image_denied_present <info file> (needs $sb_base): each thing the global override withdraws that the instance's own
# record (its effective context) grants: "filesystem <token>", "socket <name>", "talk-name <name>".
image_denied_present() {
    local fs socks t
    fs="$(fp_info_key "$1" Context filesystems)"; socks="$(fp_info_key "$1" Context sockets)"
    for t in $(sb_stored); do
        if fs_has "$fs" "$t"; then echo "filesystem $t"; fi
    done
    for t in $(echo "$sb_base" | sed -n 's/^deny --nosocket=//p'); do
        if echo "$socks" | tr ';' '\n' | grep -qxF "$t"; then echo "socket $t"; fi
    done
    for t in $(echo "$sb_base" | sed -n 's/^deny --no-talk-name=//p'); do
        case "$(fp_info_key "$1" "Session Bus Policy" "$t")" in talk|own) echo "talk-name $t" ;; esac
    done
}
image_shadow_ref="runtime/$shadow_rt/x86_64/$shadow_branch"
# The /var runtime of h.2 and its remote, removed again (only one that came from the check's own remote).
image_shadow_clean() {
    if [ "$(flatpak info --system --show-origin "$shadow_rt" "$shadow_branch" 2>/dev/null)" = "$remote" ]; then
        flatpak uninstall --system -y --noninteractive "$image_shadow_ref" >/dev/null 2>&1
    fi
}

# image_try <verb> <arguments>: `flatpak <verb> --installation=ruyaos <arguments>` as root, which a read-only installation
# refuses or has nothing to do for; prints its exit code and last line, returns the exit code.
image_try() {
    local out rc
    out="$(timeout 120 flatpak "$1" --installation=ruyaos "${@:2}" 2>&1 </dev/null)"; rc=$?
    echo "info: flatpak $1 --installation=ruyaos ${*:2}: exit $rc, $(echo "$out" | tail -1)"
    return "$rc"
}

check_imageinst() {
    local t0 want got id label p h0 h1 out inst dir n cpid problems rpath rc
    t0="$(date +%s)"
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; return; }   # fp_*, rt_init
    uid="$(id -u "$user")"
    sb_base="$(sb_baseline)" || { bad "the baseline: $sb_base"; return; }
    echo "--- the installation's file, its remotes and what it holds"
    want="[Installation \"ruyaos\"]
Path=$image_root
DisplayName=RuyaOS
StorageType=harddisk
Priority=10"
    got="$(active_lines "$image_conf")"
    [ "$got" = "$want" ] && ok "$image_conf is exactly the installation ruyaos at $image_root" || bad "$image_conf: '$got', want '$want'"
    got="$(flatpak remotes --installation=ruyaos --columns=name 2>&1)"
    [ -z "$got" ] && ok "the installation has no remote" || bad "flatpak remotes --installation=ruyaos: '$got'"
    got="$(grep -c '^\[remote ' "$image_root/repo/config" 2>&1)"
    [ "$got" = 0 ] && ok "its repo/config names no remote" || bad "$image_root/repo/config: $got remote section(s)"
    [ ! -e "$image_root/overrides" ] && ok "it ships no overrides/ (no global override is read from it)" || bad "$image_root/overrides exists: $(ls -A "$image_root/overrides" 2>&1 | tr '\n' ' ')"
    # `flatpak list --columns=ref` prints id/arch/branch with no app/ or runtime/ prefix (RUY-1667): drop it from image_refs.
    want="$({ for id in $(active_lines "$manager_apps" | awk -v not="$not_built" '$1 != not { print $1 }'); do echo "$id/x86_64/$image_branch"; done; for p in $image_refs; do echo "${p#*/}"; done; } | sort)"
    got="$(flatpak list --installation=ruyaos --all --columns=ref 2>&1 | sort)"
    [ "$got" = "$want" ] && ok "it holds exactly the two runtimes, the GL extension, the Platform extension and the manager apps: $(echo $want)" \
        || bad "flatpak list --installation=ruyaos: '$(echo $got)', want '$(echo $want)'"

    echo "--- its files are labelled $image_label"
    for p in "$image_root" "$image_root/app" "$image_root/runtime" "$image_root/repo" "$image_root/app/$image_app/current"; do
        label="$(ls -dLZ "$p" 2>&1 | awk '{print $1}')"
        case "$label" in
        *":$image_label:"*) ok "$p is $label" ;;
        *) bad "$p is '$label', want a $image_label label" ;;
        esac
    done

    echo "--- $image_app, launched through Session1"
    # The launch's own folder, not a dead instance's (fp_launch_dir, RUY-1722).
    before="$(fp_instance_dir "$run_user/$uid" "$image_app")"
    out="$(launch "$image_app")"; inst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    if [ -z "$inst" ]; then
        bad "Launch of $image_app: $out"
    else
        ok "Launch $image_app: $inst"
        dir="$(fp_launch_dir "$run_user/$uid" "$image_app" "$before" 30)"
        if [ -z "$dir" ]; then
            bad "no instance record of $image_app under $run_user/$uid/.flatpak in 30 s (the app ended first?)"
        else
            for p in instance-id app-path runtime-path original-app-path original-runtime-path extra-args devel build sandbox runtime-extensions app-extensions; do
                rpath="$(fp_info_key "$dir/info" Instance "$p")"
                echo "info: [Instance] $p=${rpath:-(none)}"
            done
            # The door's own rule on the keys (ADR-048 A15 amendment l.5): no expected string is kept here.
            out="$("$plat_bin" --check-instance < "$dir/info" 2>&1)"; rc=$?
            echo "$out" | sed 's/^/info: check-instance: /'
            [ "$rc" = 0 ] && ok "the manager door's key rule admits the launch's [Instance] keys ($plat_bin --check-instance)" \
                || bad "the manager door's key rule refuses the launch's [Instance] keys: $(echo "$out" | tail -1) (exit $rc)"
            problems="$(fp_ran_from "$dir/info" "$image_app" "$image_root")"
            [ -z "$problems" ] && ok "app-path is below $image_root/app/$image_app/" || bad "the instance's record: $problems"
            rpath="$(fp_info_key "$dir/info" Instance runtime-path)"
            case "$rpath" in
            "$image_root/runtime/"*) ok "runtime-path is below $image_root/runtime/" ;;
            *) bad "runtime-path is '$rpath', not below $image_root/runtime/" ;;
            esac
            n=0; cpid=""
            while [ -z "$cpid" ] && [ "$n" -lt 10 ]; do
                cpid="$(fp_child_pid "$dir")"
                [ -n "$cpid" ] || { sleep 1; n=$((n + 1)); }
            done
            # bwrap writes the child's pid before the child has moved into the sandbox's root: wait for the file
            # while the process lives (RUY-1722), at most 10 s.
            n=0
            while [ -n "$cpid" ] && [ -d "$proc/$cpid" ] && [ ! -e "$proc/$cpid/root/app/ruyaos/qml/RuyaKit/qmldir" ] && [ "$n" -lt 10 ]; do
                sleep 1; n=$((n + 1))
            done
            [ -n "$cpid" ] && [ -e "$proc/$cpid/root/app/ruyaos/qml/RuyaKit/qmldir" ] \
                && ok "/app/ruyaos/qml/RuyaKit/qmldir is visible in the sandbox (pid ${cpid:-?})" \
                || bad "/app/ruyaos/qml/RuyaKit/qmldir is not visible in the sandbox (child pid '${cpid:-none}', $dir/bwrapinfo.json)"
            problems="$(image_denied_present "$dir/info")"
            [ -z "$problems" ] && ok "no permission the global override withdraws is in the app's effective context" \
                || bad "the app's effective context grants what the global override withdraws: $(echo $problems)"
        fi
        stop_app "$inst" && ok "the instance ended through Session1 Stop" || bad "$inst is still in ListRunning 15 s after Stop"
    fi

    echo "--- update, repair and uninstall leave a read-only installation as it is"
    h0="$(image_hash)"
    image_try update -y --noninteractive
    image_try repair
    image_try uninstall -y --noninteractive "$image_app" && bad "flatpak uninstall of $image_app from the image's installation succeeded"
    h1="$(image_hash)"
    [ "$h1" = "$h0" ] && ok "after update, repair and uninstall the refs and the apps' folders hash as before ($h0)"         || bad "update, repair or uninstall changed the refs or the apps' folders ($h0 became $h1)"
    flatpak info --installation=ruyaos "$image_app" >/dev/null 2>&1 && ok "$image_app is still installed" || bad "$image_app is gone from the installation"

    echo "--- h.2: the same runtime ref in /var (RUY-1457 A15 h.2)"
    image_shadow_clean
    if image_shadow_build && flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" >/dev/null 2>&1 \
        && flatpak install --system -y --noninteractive "$remote" "$image_shadow_ref" >"$work/install.log" 2>&1; then
        ok "a runtime of the image's own ref ($image_shadow_ref) is installed in /var"
        dir="$(mg_held --installation=ruyaos)"
        [ -n "$dir" ] && ok "the image's app starts with that runtime in /var" || bad "the image's app did not run with a /var runtime of its ref: no instance with its app's process came"
        rpath="$([ -z "$dir" ] || fp_info_key "$dir/info" Instance runtime-path)"
        mg_stop "$dir"
        echo "info: with $image_shadow_ref in /var, the image's app gets runtime-path=${rpath:-(none)}"
        case "$rpath" in
        "$image_root/runtime/"*) ok "h.2: the image's own runtime wins" ;;
        "") bad "h.2: the app's record has no runtime-path" ;;
        *) ok "h.2: a /var runtime of the same ref wins over the image's: $rpath (a decision for ADR-048 A15 h.2)" ;;
        esac
    else
        tail -n 5 "$work/install.log" 2>/dev/null
        bad "cannot install a runtime of the image's own ref into /var"
    fi
    image_shadow_clean
    flatpak remote-delete --system --force "$remote" >/dev/null 2>&1

    check_reserved_file
    check_image_ext

    echo "--- no AVC"
    got="$(journalctl -b --since "@$t0" -o cat --no-pager 2>/dev/null | grep -c 'avc: *denied')"
    [ "${got:-0}" = 0 ] && ok "no AVC denial since the check began" \
        || bad "$got AVC denial(s) since the check began: $(journalctl -b --since "@$t0" -o cat --no-pager 2>/dev/null | grep 'avc: *denied' | head -3 | tr '\n' ' ')"
}

# (l).6, RUY-1668: an owned extension ref of the image, shadowed in /var.
shadow_ext_ref="runtime/$shadow_ext/x86_64/$shadow_branch"
# ADR-053 (RUY-1686): the extension every image app mounts at /app/ruyaos through its own extension point, of the
# branch the image ships (image_refs).
shadow_pext=org.ruyaos.Platform
shadow_pext_ref="$(echo "$image_refs" | tr ' ' '\n' | grep "^runtime/$shadow_pext/")"
shadow_marker=ruyaos-shadow-marker
reserved_file="${PLAT_RESERVED_REFS:-/usr/share/ruyaos/flatpak/reserved-refs}"
# ref_id <ref> / ref_branch <ref>: the id and the branch of a full ref (<kind>/<id>/<arch>/<branch>).
ref_id() { local id="${1#*/}"; echo "${id%%/*}"; }
ref_branch() { echo "${1##*/}"; }
# The /var extensions (only ones from the check's own remote) and the conf as the image ships it. The control run's copy
# of the conf is kept next to it, outside $work (h.2's rt_init empties that), under a name Flatpak does not read (not
# *.conf). On the image the conf is tmpfiles' LINK into read-only /usr (RUY-1855): a write through it is EROFS, so the
# control replaces the link by a regular file in /etc and the restore renames the kept copy (a link as a link) back.
image_conf_saved="$image_conf.ruya-check-saved"
image_ext_clean() {
    local ref
    for ref in "$shadow_ext_ref" "$shadow_pext_ref"; do
        if [ "$(flatpak info --system --show-origin "$(ref_id "$ref")" "$(ref_branch "$ref")" 2>/dev/null)" = "$remote" ]; then
            flatpak uninstall --system -y --noninteractive "$ref" >/dev/null 2>&1
        fi
    done
    if [ -e "$image_conf_saved" ] || [ -L "$image_conf_saved" ]; then mv -f "$image_conf_saved" "$image_conf"; fi
}
# image_ext_install [<ref>]: a fake <ref> ($shadow_ext_ref when none is given) with the marker, from a repository of its
# own through the check's remote, installed into /var (imageinst, manage); image_ext_clean removes it. A runtime's build
# directory holds its files in usr/ (what `build-export --runtime` exports as the ref's files/; it refuses a folder
# without usr/ and one without files/ as not initialized, RUY-1722). Every step writes to ext-install.log, whose tail the
# callers print on a failure.
image_ext_install() {
    local ref="${1:-$shadow_ext_ref}"
    rm -rf "$work/ext" "$work/ext-repo"; mkdir -p "$work/ext/files" "$work/ext/usr" "$work/ext/var"
    echo marker > "$work/ext/usr/$shadow_marker"
    printf '[Runtime]\nname=%s\n' "$(ref_id "$ref")" > "$work/ext/metadata"
    flatpak build-export --runtime "$work/ext-repo" "$work/ext" "$(ref_branch "$ref")" >"$work/ext-install.log" 2>&1 \
        && flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/ext-repo" >>"$work/ext-install.log" 2>&1 \
        && flatpak install --system -y --noninteractive "$remote" "$ref" >>"$work/ext-install.log" 2>&1
}
# The conf with the installation below the default one (Priority=-1, the control that can see a shadow); the shipped conf
# (a link on the image) is kept beside it as it is (cp -P) and image_ext_clean moves it back. The new conf is a regular
# file: the link is removed first, never written through.
image_conf_below() {
    local text
    cp -P "$image_conf" "$image_conf_saved"
    text="$({ grep -v '^Priority=' "$image_conf_saved"; echo 'Priority=-1'; })"
    rm -f "$image_conf"
    printf '%s\n' "$text" > "$image_conf"
}
# image_ext_run <label> <ref> <key> <folder>: the image's app started as the profile user with a console launch's context
# (--device=input), read from outside: its record, and whether the /var copy's marker is in <folder>, where the extension
# is mounted (the GL driver: directory=lib64/GL, subdirectories: /usr/lib64/GL/default; the Platform extension:
# /app/ruyaos), through the app's own root. Prints the raw [Instance] <key> of the record and the door's rule on the whole
# record (`--check-instance`) as info lines, then on the last line "<its commit of <ref>'s id in <key>> <present|absent>
# <admitted|refused (<key>)>" (the marker, the rule's verdict), or "dead <why>".
image_ext_run() {
    local dir apid marker ext verdict id
    id="$(ref_id "$2")"
    dir="$(mg_held --installation=ruyaos --device=input)"
    [ -n "$dir" ] || { echo "dead no instance with its app's process came"; return; }
    apid="$(FP_PROC="$proc" fp_app_pid "$dir")"
    # /.flatpak-info is in every sandbox: without it the root is not read, and no marker could read as "absent".
    [ -n "$apid" ] && [ -e "$proc/$apid/root/.flatpak-info" ] || { mg_stop "$dir"; echo "dead the run ended before its sandbox was read"; return; }
    marker=absent; [ -e "$proc/$apid/root$4/$shadow_marker" ] && marker=present
    ext="$(fp_info_key "$dir/info" Instance "$3")"
    echo "info: $1: [Instance] $3=${ext:-(none)}"
    verdict="$("$plat_bin" --check-instance < "$dir/info" 2>&1 | tail -1)"
    mg_stop "$dir"
    echo "info: $1: check-instance: $verdict"
    echo "$(echo "$ext" | tr ';' '\n' | sed -n "s/^$id=//p" | head -1) $marker ${verdict#keys: }"
}
check_reserved_file() {
    local got ref bad_lines
    echo "--- the reserved refs the image ships ($reserved_file)"
    [ -f "$reserved_file" ] || { bad "$reserved_file is missing (ruya-store refuses every deploy without it)"; return; }
    bad_lines="$(grep -cv -e '^name [A-Za-z0-9_.-]*$' -e '^prefix [A-Za-z0-9_.-]*\.$' -e '^flathub [A-Za-z0-9_.-]*\.$' "$reserved_file")"
    [ "$bad_lines" = 0 ] && ok "every line is 'name <id>', 'prefix <id>.' or 'flathub <id>.'" || bad "$reserved_file: $bad_lines line(s) of no known form"
    got=""
    for ref in $(flatpak list --installation=ruyaos --all --columns=ref 2>/dev/null); do
        ref="${ref%%/*}" # `--columns=ref` is id/arch/branch with no app/ or runtime/ prefix (RUY-1667)
        grep -qx "name $ref" "$reserved_file" || got="$got $ref"
    done
    [ -z "$got" ] && ok "every ref of the installation has its name line" || bad "$reserved_file lacks the name line of:$got"
    grep -qx "flathub org.freedesktop.Platform.GL." "$reserved_file" && ok "the shared GL point comes from flathub only (flathub org.freedesktop.Platform.GL.)" \
        || bad "$reserved_file has no 'flathub org.freedesktop.Platform.GL.' line"
    grep -qx "prefix org.fedoraproject.Platform.GL." "$reserved_file" && ok "the owned GL point is reserved with its prefix" \
        || bad "$reserved_file has no 'prefix org.fedoraproject.Platform.GL.' line"
}
check_image_ext() {
    echo "--- (l).6: an owned extension ref of the image in /var (RUY-1668)"
    check_image_ext_case "$shadow_ext_ref" runtime-extensions /usr/lib64/GL/default "A15 (m).5"
    echo "--- ADR-053: the extension of the apps' own point, $shadow_pext, in /var (RUY-1686)"
    check_image_ext_case "$shadow_pext_ref" app-extensions /app/ruyaos "ADR-053"
}
# check_image_ext_case <ref> <key> <folder> <rule>: a fake <ref> with a marker in /var; with Priority=10 the image's app
# mounts the image's (its [Instance] <key> holds the image's commit, no marker in <folder>) and the door's rule admits
# the record; the control at Priority=-1 mounts the /var copy and the rule refuses the record on <key>.
check_image_ext_case() {
    local ref="$1" key="$2" folder="$3" rule="$4" id img var got
    id="$(ref_id "$ref")"
    image_ext_clean
    img="$(flatpak info --installation=ruyaos -c "$ref" 2>/dev/null)"
    [ -n "$img" ] || { bad "the installation has no $ref"; return; }
    if image_ext_install "$ref"; then
        var="$(flatpak info --system -c "$ref" 2>/dev/null)"
        ok "a fake $ref with a marker is installed in /var (commit $var; the image's is $img)"
        got="$(image_ext_run "$id, Priority=10" "$ref" "$key" "$folder")"; echo "$got" | sed '$d'; got="$(echo "$got" | tail -1)"
        case "$got" in
        "$img absent admitted") ok "with Priority=10 the image's app mounts the image's $id ($img) and not the /var copy, and the door's rule admits its record" ;;
        dead*) bad "the image's app did not run with $ref in /var: ${got#dead }" ;;
        *) bad "with Priority=10 the image's app mounts '$got' (commit, marker and the door's rule), want '$img absent admitted' for $id: the /var copy shadows the image's, or the rule refuses the image's own" ;;
        esac
        image_conf_below
        got="$(image_ext_run "$id, control, Priority=-1" "$ref" "$key" "$folder")"; echo "$got" | sed '$d'; got="$(echo "$got" | tail -1)"
        image_ext_clean
        case "$got" in
        "$var present refused ($key)") ok "control: with ruyaos below the default installation the /var copy is mounted (the case sees a shadow) and the door's rule refuses the record on $key ($rule)" ;;
        *) bad "control: with Priority=-1 the image's app mounts '$got', want '$var present refused ($key)': the case cannot see a shadow of $id, or the door's rule admits a shadowed extension" ;;
        esac
        grep -qx 'Priority=10' "$image_conf" && ok "$image_conf is restored (Priority=10)" || bad "$image_conf was not restored"
    else
        tail -n 5 "$work/ext-install.log" 2>/dev/null
        bad "cannot install a fake $ref into /var"
    fi
    image_ext_clean
    flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
}

image_shadow_build() {
    # With the waiter's libraries: the run it holds starts whichever of the two runtimes wins.
    rt_init "$work" && rt_add_program "$mg_waiter_src" || return 1
    printf '[Runtime]\nname=%s\n' "$shadow_rt" > "$work/rt/metadata"
    flatpak build-export --runtime "$work/repo" "$work/rt" "$shadow_branch" >/dev/null 2>&1
}

# ---- manage (RUY-1678): the manager door on an image (ADR-048 A15.8, A15 (l).7, (k).6, (m).5) ----
# What a mock cannot show: the real Session1 launch record as the binding, the real [Instance] keys and installation, the
# real bus policy, a shadowed extension and the re-grant after a restart. The door's own cases run against the mock in
# ruya-platform-conformance; the bus policy's ruya-platform cases are vm-roms-check.sh policy's (RUY-1677) and the three
# public receive doors vm-security-check.sh busrecv's. Every call goes through the calling instance's own xdg-dbus-proxy
# (its socket reached through /proc/<pid>/root, as the instance's user), so the door identifies exactly that instance.
# An entry id no collection holds: Delete's request names it, and the request is cancelled, so nothing is deleted.
mg_fake_id=ffffffffffffffffffffffffffffffff
# Every served RomsManage member and what the console's own instance gets for the probe's arguments that are not of
# their form (vm-platform-probe.py INVALID; test-vm-checks.sh holds both to the XML's served members): the members
# that take arguments judge them, the others answer. A caller that is not admitted gets not-allowed on each. DeleteArtwork
# takes none: the console's own instance's call is the act (the admin's: the box art folder is emptied, RUY-1834).
mg_invalid_want="ListEntries invalid-argument
ListSystems ok
Candidates invalid-argument
FixMatch invalid-argument
SetSystem invalid-argument
Delete invalid-argument
Move invalid-argument
StartImport invalid-argument
ListLocations ok
AddLocation invalid-argument
RemoveLocation invalid-argument
GetSettings ok
SetSetting invalid-argument
ListJobs ok
CancelJob invalid-argument
ImportAvailable ok
Play invalid-argument
HasApp invalid-argument
DefaultApp invalid-argument
ChooseDefaultApp invalid-argument
OpenArt invalid-argument
DeleteArtwork ok"
# The box art folder (RUY-1834: the admin's DeleteArtwork empties it) and whether the mode seeded the collection.
romart="${PLAT_ROMART:-/var/lib/ruyaos/romart}"
mg_seeded=""
# The PIN vm-goto.ps1 gives the admin it signs in (vm-input-check.sh uses the same).
admin_pin="${PLAT_ADMIN_PIN:-1234}"
# How many seconds an instance, a journal line or a probe's line gets (ADR-058: a deadline only; every wait of the mode
# ends on its event or a sentinel, wait_for). A host fake that withholds a door line on purpose (a bug variant) writes
# "withheld: <the line>" in the door's journal instead, which ends mg_door_line's wait without the line.
mg_wait="${PLAT_MG_WAIT:-60}"
# What a run holds itself with. The app's runtime has no shell, no sleep and no coreutils (RUY-2550): the guest's own
# /usr/bin/sleep, copied into the app's data folder and started as --command=$mg_waiter, also with an empty /app or a fake
# extension over /app/ruyaos. A --sandbox run does not see that folder: it holds itself as the app, offscreen. A run on
# the fixture runtime holds itself with that runtime's python3.
mg_waiter_src="${PLAT_WAITER_SRC:-/usr/bin/sleep}"
mg_waiter_dir=ruya-check-waiter
mg_waiter=/var/data/$mg_waiter_dir/sleep
mg_pyhold='import time; time.sleep(300)'
# The portal's Spawn flags (org.freedesktop.portal.Flatpak): SANDBOX and EMPTY_APP.
mg_flag_sandbox=4
mg_flag_empty_app=256
mg_units=""; mg_n=0; mg_std=""; mg_dir=""; mg_sc=""; mg_inst=""; mg_a_before=""

mg_probe() { local who="$1"; shift; runuser -u "$who" -- python3 -I "$helpers/vm-platform-probe.py" "$@" 2>&1; }
# mg_instance <uid> <app id> <a folder it must not be> [<unit>]: the newest instance's folder of the app once it is another
# than $3 and its sandbox runs the app (fp_app_pid); nothing when that sandbox ended before its app ran (its first process
# is gone), when the run's unit (mg_run's) ended with no instance, or after $mg_wait s. Every caller that starts a run
# passes as $3 the app's newest folder from before the start (fp_instance_dir "$run_user/<uid>" <app id>): Flatpak removes
# a dead instance's folder only at its next run, and a run's own folder may come after the start answered (RUY-1722), so
# with "" a stopped run's folder would be read as this run's sandbox that ended.
mg_instance() { mg_got=""; wait_for "$mg_wait" mg_look "$@"; echo "$mg_got"; }
# mg_look: one look for mg_instance; true once there is an answer (mg_got: the folder, or nothing when none will come).
mg_look() {
    local dir cpid
    dir="$(FP_PROC="$proc" fp_launch_dir "$run_user/$1" "$2" "$3" 0)"
    if [ -n "$dir" ]; then
        [ -n "$(FP_PROC="$proc" fp_app_pid "$dir")" ] && { mg_got="$dir"; return 0; }
        cpid="$(fp_child_pid "$dir")"
        [ -n "$cpid" ] && [ ! -e "$proc/$cpid" ] && return 0
    fi
    [ -n "${4:-}" ] && ! systemctl --user -M "$user@.host" is-active --quiet "$4.service" </dev/null 2>/dev/null
}
mg_scope() { echo "app-flatpak-$(fp_info_key "$1/info" Application name)-$(basename "$1").scope"; }
# mg_sock <instance folder> <SYSTEM|SESSION>: the instance's bus socket, as the environment of its app's process
# (fp_app_pid: bwrap's own first process has none, RUY-1723) names it in DBUS_<bus>_BUS_ADDRESS, through
# /proc/<pid>/root. Nothing and 1 when that process is gone (no such process, or an environ that cannot be read: the run
# ended); nothing and 2 when the environ is read and names no such bus (a sandbox without it).
mg_sock() {
    local apid env addr
    apid="$(FP_PROC="$proc" fp_app_pid "$1")"
    [ -n "$apid" ] || return 1
    env="$(tr '\0' '\n' < "$proc/$apid/environ" 2>/dev/null)" && [ -n "$env" ] || return 1
    addr="$(echo "$env" | sed -n "s/^DBUS_$2_BUS_ADDRESS=unix:path=\([^,;]*\).*/\1/p" | head -1)"
    [ -n "$addr" ] || return 2
    echo "$proc/$apid/root$addr"
}
# mg_ask <user> <instance folder> <probe words...>: the probe's calls on the instance's own connection to the door;
# "manage connect gone" when its sandbox's process is gone, "manage connect no-system-bus" when it has no system bus.
mg_ask() {
    local who="$1" sock rc=0
    sock="$(mg_sock "$2" SYSTEM)" || rc=$?
    case "$rc" in 1) echo "manage connect gone"; return ;; 2) echo "manage connect no-system-bus"; return ;; esac
    shift 2
    mg_probe "$who" manage "$sock" "$@"
}
# mg_status <member>: its status in the probe's lines on stdin.
mg_status() { sed -n "s/^manage $1 \([^ ]*\).*/\1/p" | head -1; }
# mg_door_line <t0> <profile> <scope> <text>: waits up to $mg_wait s for the door's "<profile> <scope>: <text>"; true when
# the door wrote it (a fake's "withheld: <the line>" ends the wait, but it is not the line).
mg_door_line() {
    wait_for "$mg_wait" mg_door_said "$@"
    door_since "$1" | grep -F "ruya-platform: $2 $3: $4" | grep -qv '^withheld: '
}
mg_door_said() { door_since "$1" | grep -qF "ruya-platform: $2 $3: $4"; }
# mg_no_record <t0> <scope>: the door got no launch record of the scope since t0 and bound none to it.
mg_no_record() { ! door_since "$1" | grep -v '^withheld: ' | grep -qF -e "ruya-platform: $pid $2: launch record of " -e "ruya-platform: $pid $2: its launch record is bound"; }
# mg_wait_out <file> <regex>: waits up to $mg_wait s for a line of a background probe or an app's log.
mg_wait_out() { wait_for "$mg_wait" grep -sqE "$2" "$1"; }
mg_stop() { [ -n "$1" ] && systemctl --user -M "$user@.host" stop "$(mg_scope "$1")" </dev/null >/dev/null 2>&1; }
# mg_run <flatpak run arguments...>: a run of the manager's id as the profile user that the console did not start, in a
# unit of its own (offscreen: a Qt app needs no display); prints the new instance's folder, nothing when none came.
mg_run() {
    local unit before
    before="$(fp_instance_dir "$run_user/$uid" "$image_app")"
    unit="ruya-check-manage-$mg_n"; mg_n=$((mg_n + 1)); mg_units="$mg_units $unit"
    systemd-run --machine="$user@.host" --user --quiet --collect --no-ask-password --unit="$unit" -E QT_QPA_PLATFORM=offscreen \
        flatpak run "$@" </dev/null >/dev/null 2>&1
    mg_instance "$uid" "$image_app" "$before" "$unit"
}
# mg_held <flatpak run options...>: an mg_run of the manager's app that stays up as the waiter (made here, as the profile
# user, in that user's copy of the app's data folder); mg_waiter_drop removes it.
mg_held() {
    runuser -u "$user" -- install -D -m 0755 "$mg_waiter_src" "$home/.var/app/$image_app/data/$mg_waiter_dir/sleep" \
        && mg_run "$@" --command="$mg_waiter" "$image_app" 300
}
mg_waiter_drop() { [ -z "${home:-}" ] || runuser -u "$user" -- rm -rf "$home/.var/app/$image_app/data/$mg_waiter_dir"; }
# mg_refused <label> <instance folder> <t0> [nobus]: the instance is refused a read and a request (not-allowed) and the
# door got no launch record of its scope; with nobus a sandbox without a system bus counts as refused when its
# [Instance] says sandbox=true (a --sandbox run). A gone process is a failure, never a refusal.
mg_refused() {
    local scope out
    [ -n "$2" ] || { bad "$1: no instance with its sandbox's process came (its run or sandbox ended first, or $mg_wait s passed)"; return; }
    scope="$(mg_scope "$2")"
    out="$(mg_ask "$user" "$2" ListSystems "Delete=$mg_fake_id")"
    if [ "$out" = "manage connect gone" ]; then
        bad "$1 ($scope): its sandbox's process is gone (no readable environ): the run ended before it could be called"
    elif [ "${4:-}" = nobus ] && [ "$out" = "manage connect no-system-bus" ]; then
        if [ "$(fp_info_key "$2/info" Instance sandbox)" = true ]; then
            ok "$1 ($scope): its sandbox has no system bus, it cannot reach the door"
        else
            bad "$1 ($scope): no system bus but no [Instance] sandbox=true: '$(fp_info_key "$2/info" Instance sandbox)'"
        fi
    elif [ "$(echo "$out" | mg_status ListSystems) $(echo "$out" | mg_status Delete)" = "not-allowed not-allowed" ]; then
        ok "$1 ($scope): ListSystems and Delete are not-allowed"
    else
        bad "$1 ($scope): '$(echo $out)', want ListSystems and Delete not-allowed"
    fi
    mg_no_record "$3" "$scope" && ok "$1: no launch record of $scope reached the door, none is bound" \
        || bad "$1: the door has a launch record of $scope: $(door_since "$3" | grep -F "$scope" | tail -2 | tr '\n' ' ')"
    mg_stop "$2"
}
# mg_spawn <label> <instance folder> <app id> <flags> <nobus|-> <argv...>: the portal's Spawn (org.freedesktop.portal.Flatpak,
# over that instance's own session bus), then its new instance judged by mg_refused.
mg_spawn() {
    local label="$1" from="$2" app="$3" flags="$4" nobus="$5" sock out before t0
    shift 5
    t0="$(date +%s)"
    sock="$(mg_sock "$from" SESSION)" || { bad "$label: the instance's process is gone or has no session bus to reach the portal"; return; }
    before="$(fp_instance_dir "$run_user/$uid" "$app")"
    out="$(mg_probe "$user" spawn "$sock" "$flags" "$@")"
    case "$out" in "spawn "[0-9]*) ok "$label: the portal started pid ${out#spawn }" ;; *) bad "$label: the portal's Spawn: '$(echo $out)'"; return ;; esac
    mg_refused "$label" "$(mg_instance "$uid" "$app" "$before")" "$t0" "${nobus#-}"
}
# mg_admitted <label> <user> <instance folder> <want ListSystems>: one read on the instance's connection.
mg_admitted() {
    local out
    out="$(mg_ask "$2" "$3" ListSystems)"
    [ "$(echo "$out" | mg_status ListSystems)" = "$4" ] && ok "$1: ListSystems is $4" || bad "$1: '$(echo $out)', want ListSystems $4"
}

# rm_launch: launches the manager through Session1 as the shell does and waits for its instance; sets inst, dir and sc
# (vm-rom-manager-check.sh, vm-roms-check.sh default-app).
rm_launch() {
    local before out
    before="$(fp_instance_dir "$run_user/$uid" "$image_app")"
    out="$(launch "$image_app")"; inst="$(echo "$out" | inst_of)"
    [ -n "$inst" ] && ok "Launch $image_app through Session1: $inst" || { bad "Launch $image_app: $out"; return 1; }
    dir="$(mg_instance "$uid" "$image_app" "$before")"
    [ -n "$dir" ] || { bad "no instance record of $image_app with its sandbox's process (it ended first, or $mg_wait s passed)"; return 1; }
    sc="$(mg_scope "$dir")"
}

# The console's own launch: its record binds it, and its arguments are judged.
check_manage_launch() {
    local t0 out before
    echo "--- the console's launch of $image_app is admitted: the launch record is the binding"
    t0="$(date +%s)"
    before="$(fp_instance_dir "$run_user/$uid" "$image_app")"
    out="$(launch "$image_app")"; mg_inst="$(echo "$out" | inst_of)"
    [ -n "$mg_inst" ] && ok "Launch $image_app through Session1: $mg_inst" || { bad "Launch $image_app: $out"; return 1; }
    mg_dir="$(mg_instance "$uid" "$image_app" "$before")"
    [ -n "$mg_dir" ] || { bad "no instance record of $image_app with its sandbox's process (it ended first, or $mg_wait s passed)"; return 1; }
    mg_sc="$(mg_scope "$mg_dir")"
    mg_door_line "$t0" "$pid" "$mg_sc" "launch record of $image_app (rom none)" && ok "ruya-session sent the door its launch record ($mg_sc)" \
        || bad "no '$pid $mg_sc: launch record of $image_app (rom none)' in the door's journal"
    mg_admitted "the launched instance, through its own xdg-dbus-proxy" "$user" "$mg_dir" ok
    mg_door_line "$t0" "$pid" "$mg_sc" "its launch record is bound (rom none)" && ok "its launch record is bound to $mg_sc" \
        || bad "no '$pid $mg_sc: its launch record is bound (rom none)' in the door's journal"
    out="$(mg_ask "$user" "$mg_dir" invalid | sed -n 's/^manage //p')"
    [ "$out" = "$mg_invalid_want" ] && ok "admitted, every served member judges the arguments (the ones that take them: invalid-argument; the others: ok)" \
        || bad "the launched instance's calls with arguments not of their form: '$(echo $out)', want '$(echo $mg_invalid_want)'"
    # The jobs the console keeps (an import of vm-roms-check.sh import or the player's), as an app reads them (RUY-1960).
    out="$(mg_ask "$user" "$mg_dir" jobs | grep '^jobs ')"
    case "$out" in
        "jobs ok 0 0") echo "info: ListJobs is empty: no import job is kept (vm-roms-check.sh import leaves some), so their counts are not read" ;;
        "jobs ok "*) # shellcheck disable=SC2086 # the two numbers, split on purpose
            set -- ${out#jobs ok }
            [ "$1" = "$2" ] && ok "each of the $1 jobs of ListJobs has the four counts and a boolean mine" \
                || bad "ListJobs: $2 of $1 jobs have the four counts and a boolean mine" ;;
        *) bad "ListJobs from the launched instance: '$out'" ;;
    esac
}

# A15 (l).7: runs of the manager's id the console did not launch, each refused and bound to no record.
check_manage_impersonations() {
    local t0 dir rtpath
    echo "--- (l).7: the manager's id started outside ruya-session: refused, no record bound"
    rtpath="$(flatpak info --system --show-location "runtime/$rt/x86_64/stable" 2>/dev/null)/files"
    t0="$(date +%s)"
    mg_refused "(i) a plain run" "$(mg_run --installation=ruyaos --device=input "$image_app")" "$t0"
    mg_refused "(ii) --command" "$(mg_held --installation=ruyaos --device=input)" "$t0"
    mg_refused "(ii) --env" "$(mg_held --installation=ruyaos --device=input --env=RUYA_CHECK=1)" "$t0"
    mg_refused "(ii) --runtime from /var" "$(mg_run --installation=ruyaos --device=input --runtime="$rt//stable" --command=python3 "$image_app" -c "$mg_pyhold")" "$t0"
    mg_refused "(ii) --app-path (an empty /app)" "$(mg_held --installation=ruyaos --device=input --app-path=)" "$t0"
    mg_refused "(ii) --usr-path" "$(mg_run --installation=ruyaos --device=input --usr-path="$rtpath" --command=python3 "$image_app" -c "$mg_pyhold")" "$t0"
    mg_refused "(ii) --devel" "$(mg_run --installation=ruyaos --device=input --devel --runtime="$rt//stable" --command=python3 "$image_app" -c "$mg_pyhold")" "$t0"
    mg_refused "(ii) --sandbox" "$(mg_run --installation=ruyaos --device=input --sandbox "$image_app")" "$t0" nobus
    mg_refused "(ii) an extra context option" "$(mg_held --installation=ruyaos --device=input --nosocket=wayland)" "$t0"
    echo "info: (iii) flatpak-spawn --host: the sandbox mode proves no app reaches org.freedesktop.Flatpak; the unsandboxed process it would start is not-an-app (below)"
    mg_spawn "(iv) the portal's Spawn from the launched instance" "$mg_dir" "$image_app" 0 - "$mg_waiter" 300
    mg_spawn "(iv) the portal's Spawn with an empty /app" "$mg_dir" "$image_app" "$mg_flag_empty_app" - "$mg_waiter" 300
    mg_spawn "(iv) the portal's Spawn --sandbox" "$mg_dir" "$image_app" "$mg_flag_sandbox" nobus "$image_command" -platform offscreen
    mg_admitted "(iv) the launching instance stays admitted" "$user" "$mg_dir" ok
    dir="$image_root/exports/share/dbus-1/services/$image_app.service"
    if [ -f "$dir" ]; then
        t0="$(date +%s)"
        mg_units="$mg_units ruya-check-manage-activate"
        dir="$(fp_instance_dir "$run_user/$uid" "$image_app")"
        systemd-run --machine="$user@.host" --user --quiet --collect --no-ask-password --unit=ruya-check-manage-activate \
            busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus StartServiceByName su "$image_app" 0 </dev/null >/dev/null 2>&1
        mg_refused "(vi) a D-Bus activation" "$(mg_instance "$uid" "$image_app" "$dir")" "$t0"
    else
        echo "info: (vi) $image_app exports no D-Bus name ($dir): there is no activation to try"
    fi
}

# The manager's id in /var (the fixture of the same id), and A, a third-party app: refused even with a launch record.
check_manage_others() {
    local t0 dir scope out want
    echo "--- the manager's id installed in /var, with a launch record root grants: refused on its keys"
    t0="$(date +%s)"
    dir="$(mg_run --system "$image_app")"
    if [ -z "$dir" ]; then
        bad "the /var copy of $image_app did not start"
    else
        echo "info: the /var copy's app-path=$(fp_info_key "$dir/info" Instance app-path)"
        scope="$(mg_scope "$dir")"
        out="$(busctl --system call "$dest" "$opath" "$manage" GrantLaunch ssss "$pid" "$image_app" "$scope" "" 2>&1)"
        [ "$out" = 's "ok"' ] && ok "GrantLaunch as root for the /var copy's $scope: ok" || bad "GrantLaunch for $scope: $out"
        out="$(mg_ask "$user" "$dir" ListSystems "Delete=$mg_fake_id")"
        [ "$(echo "$out" | mg_status ListSystems) $(echo "$out" | mg_status Delete)" = "not-allowed not-allowed" ] \
            && ok "the /var copy: ListSystems and Delete are not-allowed" || bad "the /var copy: '$(echo $out)', want ListSystems and Delete not-allowed"
        mg_door_line "$t0" "$pid" "$scope" "its launch record is bound (rom none)" && ok "its record is bound: the refusal is its [Instance] keys" \
            || bad "no '$pid $scope: its launch record is bound (rom none)': the case does not show the keys refuse it"
        mg_stop "$dir"
    fi
    echo "--- a third-party app (A, launched by the console) is refused on every served member"
    dir="$(mg_instance "$uid" "$appa" "$mg_a_before")"
    want="$(echo "$mg_invalid_want" | awk '{print $1, "not-allowed"}')"
    if [ -z "$dir" ]; then
        bad "no instance of $appa"
    else
        out="$(mg_ask "$user" "$dir" invalid | sed -n 's/^manage //p')"
        [ "$out" = "$want" ] && ok "A: every served member is not-allowed, whatever the arguments" || bad "A's calls: '$(echo $out)', want '$(echo $want)'"
        mg_spawn "(v) A's portal Spawn (identified as A)" "$dir" "$appa" 0 - python3 -c "$mg_pyhold"
    fi
    echo "--- outside a sandbox"
    out="$(mg_probe "$user" manage - ListSystems)"
    [ "$(echo "$out" | mg_status ListSystems)" = not-an-app ] && ok "an unsandboxed process of $user: not-an-app" || bad "unsandboxed ListSystems as $user: '$(echo $out)'"
    out="$(runuser -u "$user" -- busctl --system call "$dest" "$opath" "$manage" ListCapabilities 2>&1)"
    echo "$out" | grep -qi "access denied\|AccessDenied" && ok "Manage stays AccessDenied to $user" || bad "Manage.ListCapabilities as $user: $out"
}

# An admin's Delete: its request id, ManageResponse to the manager alone, ManageRequested and ManageClosed to root and
# the shell alone. A live shell queues the admin's Delete for the player's Confirm (it answers nothing on its own), so
# root's answer is the one taken; ManageClosed(id, "root") is what closes the shell's card for it (RUY-1720).
check_manage_signals() {
    local stop rule closed wr wu dp req out sb n sock
    echo "--- an admin's Delete; who hears its signals (B with a match rule, a profile's process, root)"
    stop="$helpers/watch-stop"; rm -f "$stop"
    rule="type='signal',interface='$manage',member='ManageRequested'"
    closed="type='signal',interface='$manage',member='ManageClosed'"
    mg_probe root watch "$stop" "$rule" "$closed" > "$work/watch-root.out" & wr=$!
    mg_probe "$user" watch "$stop" "$rule" "$closed" > "$work/watch-user.out" & wu=$!
    mg_wait_out "$work/watch-root.out" '^watching$' && mg_wait_out "$work/watch-user.out" '^watching$' \
        || bad "the watchers did not start: $(cat "$work/watch-root.out" "$work/watch-user.out" 2>&1 | tr '\n' ' ')"
    n="$(grep -c '^match ok ' "$(log_of "$appb")" 2>/dev/null)"
    [ "${n:-0}" = 2 ] && ok "B added its match rules for RomsManage's and Manage's signals" || bad "B's match rules: $(grep '^match' "$(log_of "$appb")" 2>&1 | tr '\n' ' ')"
    sock="$(mg_sock "$mg_dir" SYSTEM)"
    mg_probe "$user" manage "$sock" register "Delete=$mg_fake_id" "response=$mg_wait" > "$work/delete.out" & dp=$!
    mg_wait_out "$work/delete.out" '^manage Delete '
    req="$(sed -n 's/^manage Delete ok \([^ ][^ ]*\)$/\1/p' "$work/delete.out")"
    [ -n "$req" ] && ok "the admin's Delete: ok and the request id $req" || bad "the admin's Delete: '$(cat "$work/delete.out" | tr '\n' ' ')', want ok and a request id"
    if [ -n "$req" ]; then
        out="$(busctl --system call "$dest" "$opath" "$manage" AnswerManage sss "$req" cancelled "" 2>&1)"
        [ "$out" = 's "ok"' ] && ok "root answered the request: cancelled" || bad "AnswerManage $req cancelled: $out"
    fi
    wait "$dp"
    grep -qxF "response $req cancelled" "$work/delete.out" && ok "the manager heard ManageResponse($req, cancelled)" \
        || bad "the manager's ManageResponse: '$(grep '^response' "$work/delete.out")', want 'response $req cancelled'"
    # The fence: the door sends B a Resume after everything above; B has heard what came before it.
    sb="$(scope_of "$appb")"
    out="$(notify "$sb" resume 1678)"
    [ "$out" = 's "ok"' ] || bad "NotifyLifecycle resume for B: $out"
    mg_wait_out "$(log_of "$appb")" '^signal org[.]ruyaos[.]Platform1[.]Lifecycle[.]Resume 1678$' && ok "B heard the fence (Resume 1678)" || bad "B did not hear the fence"
    out="$(grep -E '^signal org[.]ruyaos[.]Platform1[.](RomsManage|Manage)[.]' "$(log_of "$appb")")"
    [ -z "$out" ] && ok "B heard no RomsManage signal (no ManageResponse) and no ManageRequested" || bad "B heard: $(echo "$out" | tr '\n' ' ')"
    : > "$stop"
    wait "$wr" "$wu"
    grep -qxF "signal $manage.ManageRequested $req" "$work/watch-root.out" && ok "root heard ManageRequested($req)" \
        || bad "root's watcher: '$(cat "$work/watch-root.out" | tr '\n' ' ')', want ManageRequested $req"
    grep -qxF "signal $manage.ManageClosed $req root" "$work/watch-root.out" && ok "root heard ManageClosed($req, root): a shell's card for it closes" \
        || bad "root heard no ManageClosed($req, root): '$(cat "$work/watch-root.out" | tr '\n' ' ')'"
    if grep -qx end "$work/watch-user.out" && ! grep -q 'ManageRequested\|ManageClosed' "$work/watch-user.out"; then
        ok "a process of $user with the same match rules heard no ManageRequested and no ManageClosed"
    else
        bad "$user's watcher: '$(cat "$work/watch-user.out" | tr '\n' ' ')'"
    fi
    out="$(busctl --system call "$dest" "$opath" "$manage" ListAccessRequests 2>&1)"
    case "$out" in
        *"$req"*) bad "ListAccessRequests still lists the answered $req: $out" ;;
        'saa{sv} "ok" '*) ok "ListAccessRequests no longer lists $req (a restarted shell does not show it again)" ;;
        *) bad "ListAccessRequests as root: $out" ;;
    esac
}

# A15 (k).6: after a restart of the door, the manager is admitted again only once ruya-session's re-grant came.
check_manage_restart() {
    local t1
    echo "--- (k).6: ruya-platform restarted while the manager runs; admitted again after the re-grant"
    systemctl kill --kill-whom=main --signal=SIGSTOP ruya-session.service && ok "ruya-session is held (SIGSTOP), it cannot re-grant yet" \
        || { bad "cannot hold ruya-session"; return; }
    t1="$(date +%s)"
    systemctl restart ruya-platform.service
    wait_for "$mg_wait" systemctl is-active --quiet ruya-platform.service
    mg_admitted "before the re-grant" "$user" "$mg_dir" not-allowed
    mg_no_record "$t1" "$mg_sc" && ok "the restarted door holds no record of $mg_sc yet" || bad "the restarted door has a record of $mg_sc while ruya-session is held"
    systemctl kill --kill-whom=main --signal=SIGCONT ruya-session.service
    mg_door_line "$t1" "$pid" "$mg_sc" "launch record of $image_app (rom none)" && ok "ruya-session sent the record again to the restarted door" \
        || bad "no re-grant of $mg_sc since the restart"
    mg_admitted "after the re-grant" "$user" "$mg_dir" ok
}

# RUY-1834 (ADR-048 A11.10, A14 point 4): the admin's manager reads any entry's box art and deletes all of it. vm-roms-check.sh
# seed big plants its nes entries, 32 with a cover; the launched instance (a registered connection of its own) gets one
# read-only fd of the planted bytes for each of the 32 in one reply (ADR-048 A33) and nothing for the set, neither service
# holds an fd more, then its DeleteArtwork is ok, EntriesChanged names the single file in `changed`, its OpenArt gives
# nothing, and the box art folder is empty. `clean` removes the seed.
check_manage_art() {
    local ids set one art covers dpid gpid before gbefore out line
    echo "--- the manager's box art (RUY-1834): OpenArt of any entry; the admin's DeleteArtwork empties $romart"
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    ids="$(bash "$roms_check" seedids big)"; set="${ids%% *}"; one="${ids#* }"; one="${one%% *}"
    mg_seeded=1
    out="$(bash "$roms_check" seed big 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded nes entries, 32 with a cover" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    art="$(bash "$roms_check" seedart)"; covers="$(echo "$art" | cut -d: -f1 | paste -sd, -)"
    dpid="$(main_of ruya-platform)"; gpid="$(main_of ruya-gamedata)"
    before="$(fds_of "$dpid")"; gbefore="$(fds_of "$gpid")"
    out="$(mg_ask "$user" "$mg_dir" register "OpenArt=$covers" "OpenArt=$set")"
    line="$(echo "$out" | grep "^art $covers ")"
    [ "$line" = "art $covers ok 32 32 $(echo "$art" | paste -sd' ' -)" ] && ok "the manager's OpenArt of 32 ids: 32 covers in one reply, each its token and a read-only fd of the planted bytes" \
        || bad "the manager's OpenArt of the 32: '${line#"art $covers "}', want 'ok 32 32 $(echo "$art" | head -1) ...'"
    line="$(echo "$out" | grep "^art $set ")"
    [ "$line" = "art $set ok 0 0" ] && ok "the manager's OpenArt $set (no cover): ok, nothing and no fd" || bad "the manager's OpenArt of $set: '$line', want 'art $set ok 0 0'"
    fds_back "$dpid" "$before" "the door" "the manager's covers"
    fds_back "$gpid" "$gbefore" ruya-gamedata "the manager's covers"
    out="$(mg_ask "$user" "$mg_dir" register DeleteArtwork "entries=$mg_wait" "OpenArt=$covers")"
    [ "$(echo "$out" | mg_status DeleteArtwork)" = ok ] && ok "the admin's DeleteArtwork: ok" || bad "the admin's DeleteArtwork: '$(echo $out)', want ok"
    line="$(echo "$out" | grep '^entries ')"
    case "$line" in
        "entries - - "*) echo "${line#entries - - }" | tr '|' '\n' | grep -qxF "$one" \
            && ok "the manager heard EntriesChanged with $one in changed" || bad "EntriesChanged: '$line', want $one in changed" ;;
        *) bad "the manager's EntriesChanged after DeleteArtwork: '$line', want 'entries - - <changed, $one among them>'" ;;
    esac
    line="$(echo "$out" | grep "^art $covers ")"
    [ "$line" = "art $covers ok 0 0" ] && ok "after it the manager's OpenArt of the 32: ok, nothing and no fd" || bad "the manager's OpenArt of the 32 after DeleteArtwork: '${line#"art $covers "}', want 'ok 0 0'"
    out="$(ls -A "$romart" 2>&1)"
    [ -z "$out" ] && ok "DeleteArtwork emptied $romart" || bad "DeleteArtwork left in $romart: $(echo "$out" | tr '\n' ' ')"
    bash "$roms_check" clean >/dev/null 2>&1 && mg_seeded=""
}

# (m).5, RUY-1673: a plain run with a console launch's context and a record root grants is admitted while the image's
# extension is mounted, refused while a /var copy shadows it.
check_manage_shadow() {
    local prio t0 dir scope out want
    echo "--- (m).5: a shadowed extension refuses a run that has a record (RUY-1673)"
    image_ext_clean
    image_ext_install || { tail -n 5 "$work/ext-install.log" 2>/dev/null; bad "cannot install a fake $shadow_ext_ref into /var"; return; }
    for prio in 10 -1; do
        [ "$prio" = -1 ] && image_conf_below
        want=ok; [ "$prio" = -1 ] && want=not-allowed
        t0="$(date +%s)"
        dir="$(mg_held --installation=ruyaos --device=input)"
        [ -n "$dir" ] || { bad "Priority=$prio: the run of $image_app did not start"; continue; }
        scope="$(mg_scope "$dir")"
        echo "info: Priority=$prio: [Instance] runtime-extensions=$(fp_info_key "$dir/info" Instance runtime-extensions)"
        out="$(busctl --system call "$dest" "$opath" "$manage" GrantLaunch ssss "$pid" "$image_app" "$scope" "" 2>&1)"
        [ "$out" = 's "ok"' ] || bad "Priority=$prio: GrantLaunch for $scope: $out"
        mg_admitted "Priority=$prio, a record granted" "$user" "$dir" "$want"
        mg_stop "$dir"
    done
    image_ext_clean
    grep -qx 'Priority=10' "$image_conf" && ok "$image_conf is restored (Priority=10)" || bad "$image_conf was not restored"
}

# A12 point 3: the role is the profile's, read at the call: a standard profile's Delete is refused, its reads are not.
check_manage_standard() {
    local out su suid t0 inst dir sc req before
    echo "--- a standard profile's manager: its reads admitted, its Delete not-allowed, its Play the shell's (RUY-1416)"
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$pid" "$admin_pin" 2 name s "Check Manager" role s standard "" 2>&1)"
    case "$out" in 'ssuu "ok" '*) mg_std="$(echo "$out" | cut -d'"' -f4)" ;; esac
    [ -n "$mg_std" ] && ok "CreateProfile made the standard profile $mg_std" || { bad "CreateProfile Check Manager: $out"; return; }
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$mg_std" "" 2>&1)"
    case "$out" in 'suu "ok"'*) ok "$mg_std is signed in" ;; *) bad "SwitchTo $mg_std: $out"; return ;; esac
    su="ruya-$mg_std"; suid="$(id -u "$su")"
    t0="$(date +%s)"
    before="$(fp_instance_dir "$run_user/$suid" "$image_app")"
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Launch ss "$image_app" "$mg_std" 2>&1)"; inst="$(echo "$out" | inst_of)"
    [ -n "$inst" ] && ok "Launch $image_app for $mg_std: $inst" || { bad "Launch $image_app for $mg_std: $out"; return; }
    dir="$(mg_instance "$suid" "$image_app" "$before")"
    if [ -n "$dir" ]; then
        sc="$(mg_scope "$dir")"
        mg_door_line "$t0" "$mg_std" "$sc" "launch record of $image_app (rom none)" || bad "no launch record of $sc for $mg_std"
        out="$(mg_ask "$su" "$dir" ListSystems "Delete=$mg_fake_id" DeleteArtwork "Play=$mg_fake_id" "response=$mg_wait")"
        [ "$(echo "$out" | mg_status ListSystems) $(echo "$out" | mg_status Delete) $(echo "$out" | mg_status DeleteArtwork) $(echo "$out" | mg_status Play)" = "ok not-allowed not-allowed ok" ] \
            && ok "the standard profile's manager: ListSystems ok, Delete and DeleteArtwork not-allowed (RUY-1834), Play ok (a request, RUY-1416)" \
            || bad "the standard profile's manager: '$(echo $out)', want ListSystems ok, Delete and DeleteArtwork not-allowed and Play ok"
        # The real shell takes the play (no card): the Library holds no rom:<the fake id>, so it answers not-found.
        req="$(echo "$out" | sed -n 's/^manage Play ok \([^ ]*\)$/\1/p')"
        [ -n "$req" ] && echo "$out" | grep -qx "response $req not-found" \
            && ok "the shell answered the standard profile's Play: ManageResponse($req, not-found), no such game in its Library" \
            || bad "the standard profile's Play: '$(echo "$out" | grep '^response' | tr '\n' ' ')', want ManageResponse(<its request>, not-found) from the shell"
    else
        bad "no instance of $image_app for $mg_std"
    fi
    # The app is gone from ListRunning before its profile is deleted: a deleted profile's app left "stopping" there fails the
    # next check of the queue (vm-kit-check.sh, "before its first app", RUY-1853).
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"
    mg_std_drop
}
# Signs the admin in again and deletes the standard profile (also from the trap).
mg_std_drop() {
    local out
    [ -n "$mg_std" ] || return 0
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$pid" "$admin_pin" 2>&1)"
    case "$out" in 'suu "ok"'*) ok "$pid is signed in again" ;; *) bad "SwitchTo $pid: $out" ;; esac
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$pid" "$admin_pin" "$mg_std" 2>&1)"
    case "$out" in 'suu "ok"'*) ok "the standard profile $mg_std is deleted"; mg_std="" ;; *) bad "DeleteProfile $mg_std: $out" ;; esac
}

# Every instance ends before anything is uninstalled: Flatpak keeps a runtime a running instance uses.
mg_clean() {
    local u
    systemctl kill --kill-whom=main --signal=SIGCONT ruya-session.service >/dev/null 2>&1
    for u in $mg_units; do systemctl --user -M "$user@.host" stop "$u.service" </dev/null >/dev/null 2>&1; done
    stop_all "$image_app"
    mg_waiter_drop
    image_ext_clean
    mg_std_drop >/dev/null
    drop_apps
    [ -n "$mg_seeded" ] && bash "$roms_check" clean >/dev/null 2>&1 && mg_seeded=""
    artwork_restore || fail=1
}
# mg_left: what the mode left on the VM, one word each: a fixture ref, the /var copy or extension, the remote, or a running
# instance (scope) of the manager or a test app; nothing when it is clean.
mg_left() {
    local id
    for id in "$rt" "$appa" "$appb" "$c8_app"; do flatpak info --system "$id" >/dev/null 2>&1 && echo "$id"; done
    [ "$(flatpak info --system --show-origin "$image_app" 2>/dev/null)" = "$remote" ] && echo "$image_app(/var)"
    [ "$(flatpak info --system --show-origin "$shadow_ext" "$shadow_branch" 2>/dev/null)" = "$remote" ] && echo "$shadow_ext(/var)"
    flatpak remotes --system --columns=name 2>/dev/null | grep -qxF "$remote" && echo "remote:$remote"
    for id in "$appa" "$appb" "$c8_app" "$image_app"; do
        systemctl --user -M "$user@.host" list-units --state=active --plain --no-legend --full "app-flatpak-$id-*.scope" </dev/null 2>/dev/null | awk '{print "running:" $1}'
    done
}
# var_app_clean: the /var copy of the manager's id (only one from the check's own remote).
var_app_clean() {
    if [ "$(flatpak info --system --show-origin "$image_app" 2>/dev/null)" = "$remote" ]; then
        flatpak uninstall --system -y --noninteractive "app/$image_app/x86_64/stable" >/dev/null 2>&1
    fi
}

check_manage() {
    local role out id
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; return; }   # fp_*, rt_init
    uid="$(id -u "$user")"
    role="$(role_of "$pid")"
    [ "$role" = admin ] && ok "$pid is an admin (the admin's Delete below)" || bad "$pid is '$role': the mode needs the admin vm-goto.ps1 signs in"
    var_app="$image_app"
    # Off until mg_clean: the mode's DeleteArtwork calls empty the box art folder, and a fetch would fill it again.
    artwork_keep || { bad "cannot read the artwork setting"; return; }
    [ "$(artwork_call SetSetting sv artwork b false)" = 's "ok"' ] && ok "artwork is off for the mode" \
        || { bad "cannot turn artwork off"; return; }
    setup_apps || return
    # B adds match rules for the manager door's and Manage's signals (vm-platform-probe.py reads "match" beside its log).
    runuser -u "$user" -- sh -c 'mkdir -p "$1" && printf "%s\n" "$2" "$3" > "$1/match"' _ "$(dirname "$(log_of "$appb")")" \
        "type='signal',interface='$dest.RomsManage'" "type='signal',interface='$manage'"
    mg_a_before="$(fp_instance_dir "$run_user/$uid" "$appa")"   # A's instance is read later (check_manage_others, mg_instance)
    for id in "$appa" "$appb"; do
        out="$(launch "$id")"; echo "$out" | grep -q '"ok"' && ok "Launch $id" || bad "Launch $id: $out"
    done
    mg_wait_out "$(log_of "$appb")" '^listening' || bad "B did not get to listening: $(cat "$(log_of "$appb")" 2>&1 | tr '\n' ' ')"
    check_manage_launch || return
    check_manage_impersonations
    check_manage_others
    check_manage_signals
    check_manage_restart
    check_manage_art
    stop_all "$image_app"; drop_apps; put_helpers
    check_manage_shadow
    check_manage_standard
}

# vm-rom-manager-check.sh (RUY-1662) and vm-roms-check.sh default-app (RUY-1817) source this file for the helpers above; only a run of this script dispatches a mode.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
mode="${1:-check}"
case "$mode" in
clean)
    image_ext_clean; drop_apps; artwork_restore || exit 1; echo "removed the Platform1 test apps"; exit 0 ;;
identity)
    put_helpers; signed_in; check_identity; check_door_user
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
deputy)
    put_helpers; signed_in || exit 1; check_deputy
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
perms)
    signed_in || exit 1
    # Installed first: an allow is stored for the installed build (RUY-2146).
    setup_apps && { check_perm_calls; check_grant; }
    stop_all; drop_apps
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
players)
    signed_in || exit 1
    stop_all; drop_apps
    trap pl_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    check_players
    pl_clean; trap - EXIT TERM INT
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
romlaunch)
    signed_in || exit 1
    stop_all; drop_apps
    check_romlaunch
    rl_clean
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
roms)
    signed_in || exit 1
    stop_all; drop_apps
    check_roms
    [ "$fail" = 0 ] && check_roms_covers
    ro_clean
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
rom-reader)
    # Built on a Linux host, never here (the image has no compiler): without it the check cannot run.
    [ -x "$rr_bin" ] || { echo "SKIPPED: no rom-reader at $rr_bin: build it in FedoraLinux-44 with 'make -C samples/rom-reader rom-reader' and copy it next to this script"; exit 2; }
    signed_in || exit 1
    stop_all; drop_apps
    check_rom_reader
    rr_clean
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
chip8)
    # Built on a Linux host, never here (the image has no compiler): without it the check cannot run.
    [ -x "$c8_bin" ] || { echo "SKIPPED: no chip8 at $c8_bin: build it in FedoraLinux-44 with 'make -C samples/chip8 chip8' and copy it next to this script"; exit 2; }
    [ -f "$c8_hex" ] || { echo "SKIPPED: no test ROM text at $c8_hex: copy samples/chip8/rom/test.ch8.hex next to this script"; exit 2; }
    signed_in || exit 1
    stop_all; drop_apps
    check_chip8
    c8_clean
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
sandbox)
    signed_in || exit 1
    check_sandbox
    drop_apps
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
sandbox-grants)
    signed_in || exit 1
    # An early end still takes the drive, the links and the fixtures away.
    trap 'gr_clean; drop_apps' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    check_grants
    gr_clean; drop_apps; trap - EXIT TERM INT
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
grantsjudge)
    gr_judge
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
imageinst)
    signed_in || exit 1
    stop_all; drop_apps
    check_imageinst
    mg_waiter_drop
    drop_apps
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
manage)
    signed_in || exit 1
    assert_nothing_over_home || { echo; echo "SOME CHECKS FAILED"; exit 1; }
    stop_all "$image_app"; drop_apps
    # An early end still lets ruya-session go on and removes what the mode made.
    trap mg_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    check_manage
    mg_clean; trap - EXIT TERM INT
    left="$(mg_left | tr '\n' ' ')"
    [ -z "$left" ] && ok "the VM is clean: no fixture ref, no $remote remote, no instance of $image_app or the test apps runs" \
        || bad "left on the VM after the mode: $left"
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
check) ;;
*) echo "usage: $0 [check|clean|identity|deputy|perms|players|romlaunch|roms|rom-reader|chip8|sandbox|imageinst|manage]"; exit 2 ;;
esac

echo "--- the service"
[ "$(systemctl is-active ruya-platform.service)" = active ] && ok "ruya-platform.service is active" || { bad "ruya-platform.service is not active"; journalctl -b -u ruya-platform --no-pager -n 20; exit 1; }
echo "info: $(systemd-analyze security ruya-platform.service --no-pager 2>/dev/null | tail -1)"
for f in vm-platform-probe.py vm_dbus.py vm-roms-probe.py; do [ -f "$here/$f" ] || { bad "$f must be next to this script"; exit 1; }; done

signed_in || exit 1

echo "--- the test apps"
setup_apps || exit 1
check_identity
check_door_user
permit "$appa" true >/dev/null; permit "$appb" true >/dev/null

echo "--- Register through xdg-dbus-proxy"
reg_t0="$(date +%s)"
for id in "$appa" "$appb"; do
    out="$(launch "$id")"
    echo "$out" | grep -q '"ok"' && ok "Launch $id" || bad "Launch $id: $out"
    [ "$id" = "$appa" ] && inst_a="$(echo "$out" | inst_of)"
done
for id in "$appa" "$appb"; do
    if wait_line "$id" '^listening' 30; then
        grep -q '^register ok$' "$(log_of "$id")" && ok "$id: Register ok (identity from its connection)" \
            || bad "$id: $(grep '^register' "$(log_of "$id")") (journal: $(journalctl -b -u ruya-platform --no-pager -o cat -n 3 | tr '\n' ' '))"
    else
        bad "$id: the probe did not get to listening in 30 s: $(cat "$(log_of "$id")" 2>&1 | tr '\n' ' ')"
    fi
done

# The Registers went through the helper (ADR-022 decision 4): one answer with both files per app.
n="$(journalctl -b -t ruya-platform-identify --since "@$reg_t0" -o cat --no-pager 2>/dev/null | grep -cE '^ruya-platform-identify: pid [0-9]+: [.]flatpak-info [0-9]+ bytes; cgroup [0-9]+ bytes$')"
[ "${n:-0}" -ge 2 ] && ok "the helper read both apps' .flatpak-info and cgroup ($n answers)" || bad "the helper's journal has ${n:-0} answers with both files since the Registers, want 2 or more"

echo "--- what an app must not reach"
for what in Manage.ListCapabilities Manage.ListPermissions Manage.SetPermission Manage.NotifyLifecycle; do
    line="$(grep "^[A-Z]*[a-z]* $what " "$(log_of "$appa")")"
    [ "$line" = "refused $what org.freedesktop.DBus.Error.AccessDenied" ] && ok "$what is AccessDenied by the policy" || bad "$what: '$line', want AccessDenied"
done
for what in Profiles1.ListProfiles Session1.ListRunning Input1.ListPads; do
    line="$(grep " $what " "$(log_of "$appa")")"
    case "$line" in
    "refused $what org.freedesktop.DBus.Error."*) ok "$what is not reachable (${line##* })" ;;
    *) bad "$what from the sandbox: '$line'" ;;
    esac
done
out="$(runuser -u "$user" -- python3 -I "$helpers/vm-platform-probe.py" register 2>&1)"
[ "$out" = "register not-an-app" ] && ok "an unsandboxed process of $user is not-an-app" || bad "unsandboxed Register as $user: $out"
check_deputy
out="$(runuser -u nobody -- busctl --system call "$dest" "$opath" "$manage" ListPermissions s "$pid" 2>&1)"
echo "$out" | grep -qi "access denied\|AccessDenied" && ok "nobody cannot call Manage" || bad "nobody calling Manage.ListPermissions: $out"

out="$(busctl --system call "$dest" "$opath" "$manage" ListCapabilities 2>&1)"
[ "$out" = "$families" ] && ok "ListCapabilities as root: the six families, lifecycle allowed while unset" || bad "ListCapabilities as root: $out"

echo "--- unicast Lifecycle signals"
sa="$(scope_of "$appa")"; sb="$(scope_of "$appb")"
[ -n "$sa" ] && [ -n "$sb" ] && ok "scopes $sa and $sb" || bad "no scope for the test apps ('$sa' '$sb')"
out="$(notify "$sa" resume 4242)"
[ "$out" = 's "ok"' ] && ok "NotifyLifecycle resume: ok" || bad "NotifyLifecycle resume: $out"
wait_line "$appa" '^signal org.ruyaos.Platform1.Lifecycle.Resume 4242$' 5 && ok "A received Resume(4242)" || bad "A received no Resume(4242)"
out="$(notify "$sa" stopping 5000)"
[ "$out" = 's "saved"' ] && ok "NotifyLifecycle stopping: saved (A called SaveDone)" || bad "NotifyLifecycle stopping: $out"
grep -q '^savedone ok$' "$(log_of "$appa")" && ok "A's SaveDone: ok" || bad "A's SaveDone: $(grep '^savedone' "$(log_of "$appa")")"

echo "--- ruya-session's path (RUY-1099): Freeze and Thaw of A"
inst="${inst_a:-}"
before="$(grep -c 'Lifecycle.Resume' "$(log_of "$appa")")"
if [ -n "$inst" ]; then
    as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Freeze s "$inst" >/dev/null 2>&1
    sleep 2
    as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Thaw s "$inst" >/dev/null 2>&1
    n=0; while [ "$(grep -c 'Lifecycle.Resume' "$(log_of "$appa")")" -le "$before" ] && [ "$n" -lt 10 ]; do sleep 1; n=$((n + 1)); done
    [ "$(grep -c 'Lifecycle.Resume' "$(log_of "$appa")")" -gt "$before" ] && ok "a Thaw through Session1 gives A a Resume ($(grep 'Lifecycle.Resume' "$(log_of "$appa")" | tail -1))" \
        || bad "no Resume in A after Freeze/Thaw of $inst"
else
    bad "Launch named no instance of A"
fi
grep -q '^signal org.ruyaos.Platform1' "$(log_of "$appb")" && bad "B heard A's signals: $(grep '^signal' "$(log_of "$appb")" | tr '\n' ' ')" || ok "B heard none of A's signals"

echo "--- the player turns lifecycle off for A"
out="$(permit "$appa" false)"
[ "$out" = 's "ok"' ] && ok "SetPermission lifecycle off: ok" || bad "SetPermission off: $out"
out="$(notify "$sa" resume 1)"
[ "$out" = 's "not-registered"' ] && ok "A's registration ended: not-registered" || bad "NotifyLifecycle after the withdrawal: $out"
# The runtime's own python3 (lib/vm-flatpak-rt.sh): the host's /usr is not in the sandbox (RUY-1549); tail -1 skips the
# three harmless stderr lines of every start (F: Not replacing "/run", "/var/run" and the reserved no-user path with tmpfs).
out="$(systemd-run --machine="$user@.host" --user --wait --pipe --quiet --collect --no-ask-password flatpak run --command=python3 "$appa" -I /app/share/vm-platform-probe.py register 2>&1 | tail -1)"
[ "$out" = "register not-allowed" ] && ok "a new instance of A is refused: not-allowed" || bad "Register of a new instance of A after the withdrawal: $out"
permit "$appa" true >/dev/null

echo "--- Session1.Stop sends Stopping and waits for SaveDone"
if [ -n "${inst_a:-}" ]; then
    stop_app "$inst_a" && ok "A ended through Session1 Stop and left ListRunning" || bad "A ($inst_a) is still in ListRunning 15 s after Stop"
else
    bad "Launch named no instance of A to stop"
fi
rm -f "$(log_of "$appa")"
out="$(launch "$appa")"; echo "$out" | grep -q '"ok"' || bad "Launch A again: $out"
inst="$(echo "$out" | inst_of)"
if [ -z "$inst" ]; then
    bad "Launch A again named no instance: $out"
else
    wait_line "$appa" '^listening' 30 || bad "A did not get to listening again"
    saves="$(grep -c '^savedone ok' "$(log_of "$appa")")"
    as_shell busctl --system call "$ssvc" "$spath" "$ssvc" Stop s "$inst" >/dev/null 2>&1
    n=0; while [ "$(grep -c '^savedone ok' "$(log_of "$appa")")" -le "$saves" ] && [ "$n" -lt 10 ]; do sleep 1; n=$((n + 1)); done
    [ "$(grep -c '^savedone ok' "$(log_of "$appa")")" -gt "$saves" ] && ok "Stop of A: Stopping arrived, SaveDone ok" || bad "Stop of A: no SaveDone ($(grep '^signal' "$(log_of "$appa")" | tail -2 | tr '\n' ' '))"
fi

stop_all
drop_apps
echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$fail"
