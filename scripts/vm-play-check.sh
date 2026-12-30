#!/usr/bin/env bash
# modes: asknet bumpbuild bundled bundledpkg bundledver check compat32 exit-codes exit-codes-windows exitpkg exitwinpkg generation helper lastjob launch launch-windows launchfailjudge libprobe lifecycle lifelogjudge lstate modpath offline parse perms pkgid registry-after registry-cut remove removeapp rollback rom-build rom-door rom-tile romlogjudge rompkg romport romstatejudge romwaitjudge runid running signals sysrunner verify winpkg withid
# Checks ruya-play (org.ruyaos.Play1, RUY-829, the lead's run under RUY-100) inside a running VM,
# as root. [RUYA_PIN=<digits>] is the PIN of the profile the launch modes sign in (tried after no PIN,
# before 1234), as for dell-hub-check.sh; it is never printed. The last line, `vm-play-check <mode>: PASS|FAIL`, is
# printed after the cleanup and is the exit status: a cleanup that fails (Play1.Remove) makes it FAIL (RUY-1318). Modes:
#   check  (default) every step below
#   asknet host fixtures only: `asknet <in.zip> <out.zip>` copies a package whose play.json asks
#          for network, multiarch and gamemode (`asks_network`, the perms and remove modes use it)
#   withid host fixtures only: `withid <in.zip> <out.zip> <id>` copies a package with the id of its
#          play.json changed (the helper verify and perms use)
#   removeapp `removeapp play.<id>` (RUY-1001): the one way a check removes a .play app: Play1.Remove
#          as an admin, waiting for the job's end, so ruya-play records the uninstall (a bare
#          `flatpak uninstall` leaves the build recorded, and the next install of that build is refused
#          build.not_newer). Exit 0 when the job finishes ok or the app is not installed; vm-library-check.sh
#          calls it, so copy this script next to that one. Every cleanup here goes through it too
#          First every queued or running job of the app is cancelled and waited for (RUY-1820, 300 s): an interrupted
#          install would arrive after the Remove; a job that does not end is a FAIL that says the app may stay
#   helper the helper's sandbox only: systemd-analyze security of ruya-play.service and of a probe
#          unit started with the helper's own properties (ruya-play --helper-argv), no network and
#          no write outside its state folder from inside it, reading a USB source and an incoming/
#          file (root 0600) through the passed descriptor, the StateDirectory handover
#   verify RUY-834: install the sample (developer mode, from incoming/), Play1.Verify -> a job that
#          finishes ok; append a byte to one deployed file as root -> invalid-package with
#          package.hash_mismatch (state/jobs); an extra file -> invalid-package; restored -> ok;
#          Verify of an unknown id is unknown-app, of "" invalid
#   perms  RUY-851: a copy of the sample that asks for network, multiarch and gamemode installs
#          unsigned (developer mode, from incoming/); `flatpak info --show-permissions` of the app
#          equals exactly the set 05 section 8 maps those to (no filesystem, no other bus name),
#          and the deployment's share/ruyaos/play/trust.json says format 1, unverified, no signer,
#          no store signature; then (RUY-854) the console's permission list covers the app: Store1
#          GetPermissions (as root, an admin) answers for it right after the install with the network
#          allowed and withdrawable, the sandbox `flatpak run` builds reaches a listener on the
#          host's loopback, WithdrawPermission network is ok and writes `shared=!network;` into the
#          app's override only (`flatpak info --show-metadata`, the deployment's own, is byte for byte
#          what it was before, also after the reset; `--show-permissions` is metadata merged with the
#          override, so it lacks network after the withdrawal, RUY-1002), the next sandbox cannot
#          connect, ResetPermissions removes the override and the connection works again
#   remove RUY-816: install the sample (developer mode, from incoming/), Play1.Remove without
#          admin_approved is forbidden, of "" invalid, of an app that is not play.<id> or not
#          installed unknown-app; with admin_approved a job that finishes ok (kind remove, phase
#          removing in state/jobs): the deployment is gone, Flatpak no longer lists the app, the
#          installed build is forgotten (state/installed.json), a second Remove is unknown-app, the
#          package installs again, and the shell-less cleanup leaves nothing behind. RUY-923: the
#          sample asks for the network; an admin withdraws it (Store1 WithdrawPermission, an override
#          in /var/lib/flatpak/overrides), and the removal drops that override too (`flatpak
#          override --system --show` is empty) so the reinstall starts with nothing withdrawn. RUY-2423:
#          then the sample is updated, both refs of an id that is not installed are planted in the repo
#          and ruya-play is restarted: the planted refs are gone, no prune is owed, the sample keeps
#          both its refs and rolls back
#   rollback RUY-1245: install the sample asking for the network (developer mode, from incoming/), then
#          its next build (bumpbuild: payload/hello-game changed) over it. Before the update GetPrevious
#          is no-previous; after it GetPrevious names the first build, the local repo
#          (/var/lib/ruya-play/repo) holds exactly the app's stable ref and ruyaos/previous/play.<id>
#          (the commit Flatpak had deployed before the update; stable the one it deploys now), and
#          the local remote offers no app/.../previous branch. An admin withdraws the network
#          (Store1). Rollback without admin_approved is forbidden; with it a job ends ok (kind
#          rollback in state/jobs): the deployment's play.json names the first build again and
#          hello-game has its first SHA-256, Flatpak's commit is a new one (stable in the repo, never
#          the old commit: no flatpak update --commit), installed.json records the first build
#          without previous, the kept ref is gone and both commits of before are pruned (ostree prune
#          --refs-only --depth=0: the dropped kept build and the new head's parent), the override
#          still says shared=!network, GetPrevious and a second Rollback are no-previous and change
#          nothing, the first build again is refused build.not_newer, the next build installs again
#          (an update), and the removal leaves no ref of the app in the repo
#   running RUY-1265 (05 section 7.3, the running-app guard): the native sample installed (developer mode, from
#          incoming/) and its next build over it (play.json's build only: the game stays playable and a build is
#          kept), then started as a profile through Session1.Launch as the launch mode does (AppStarted is the "it
#          runs" this check reads, never ListRunning). While it runs: an Install of the build after that, a Remove
#          and a Rollback each finish app-running (state/jobs: error app.running) and change nothing (Flatpak's
#          deployed commit, `flatpak info --show-commit`, and the app's entry in installed.json as they were);
#          Freeze (Session1) then Remove is app-running still; Thaw, Stop, then Remove finishes ok. One INFO
#          line shows what Flatpak itself lists of the running instance (`flatpak ps`); Flatpak's own uninstall
#          or update of it is not tried (a check never changes a .play app outside Play1, RUY-1001). RUY-1286: with
#          the game running (thawed again) ruya-play is restarted with the app's recorded generation set to 0: the
#          start-up re-commit is skipped (the log line "not recommitted: it is running"), Flatpak's commit and the
#          installed.json entry are unchanged and no "recommitted" line appears; after Stop the next restart commits it.
#          Its own id (<id>_running)
#   rom-door RUY-1937, RUY-1973 (ADR-039 amendment, 05 section 8): samples/hello-recomp as a .play (rompkg: the sample's
#          own play.json and art from hello-recomp-package.zip, chip8 and the libraries it was built with in payload/, and
#          payload/run, a wrapper that passes the command's arguments on and logs the sha1 of --rom), installed unsigned
#          (developer mode, from incoming/) under its own id (<id>_romdoor) and started as a profile. Build 1 has no
#          requires.rom (it asks for a pick): `flatpak info --show-permissions` has no [System Bus Policy] line, and the
#          game cannot reach Platform1 (its log, with the SDK's RUYA_DEBUG=1, says "ruya: no system bus" or "ruya: the console's service is not there", never "Register: ok" or a ROM).
#          Build 2, the update with the sample's own requires.rom (system chip8, the test ROM's SHA-1 and size, asserted
#          equal to what c8_rom makes), installs without an admin gate and has exactly `[System Bus Policy]
#          org.ruyaos.Platform1=talk`. Before the starts what the package page asks before an install (RUY-2009): Play1
#          Inspect of build 1 names no ROM, of build 2 that system, size and SHA-1, and Library1 MatchRom of that need is
#          the seeded entry, of another SHA-1 no entry. Three starts of it: (1) Session1.Launch, the launcher asks the door by hash, the
#          shell answers once with the seeded entry (AnswerAccess as ruya-shell, never root: vm-platform-check.sh
#          answer_once) and the port gets `--rom /proc/self/fd/N`: its log has the sha1 of that fd and "ROM <crc32 and
#          24 zeros>: 418 bytes" (chip8 --rom asks for no ROM and names it by its CRC-32); (2) Session1.LaunchItem of
#          rom:<id> after SetPlayWith item:rom:<id> for the port (answer_once is NOT armed: it could pass by answering the card, the
#          wrong path): the launcher gets the ROM through HeldChanged, and the door's journal shows one launch record
#          with it, bound to the instance;
#          (3) Launch with the player saying no (answer_once deny): Session1 LaunchFailed launch.rom_cancelled directly
#          before AppExited launch-failed (ADR-060), no ROM line, and the launcher's state.json holds launch_failed
#          {"code": "launch.rom_cancelled"}. Each start ends before the next. The test ROM is made
#          from its text (vm-platform-check.sh c8_rom) and seeded as the one chip8 entry (vm-roms-check.sh seed chip8),
#          removed again at the end. Needs chip8, test.ch8.hex and hello-recomp-package.zip (env PLAY_CHIP8,
#          PLAY_CHIP8_HEX, PLAY_ROMPKG), vm-platform-check.sh and vm-roms-check.sh next to this script; without the
#          first three it exits 2, SKIPPED
#   lifecycle RUY-2365 (ADR-039 amendment 4): rom-door's package without requires.rom under its own id (<id>_life).
#          Build 1 asks for nothing: no [System Bus Policy] line, and the game's SDK (RUYA_DEBUG=1) says "no system bus" or
#          "the console's service is not there", never "Register: ok". Build 2, the update with permissions.platform ["lifecycle"], installs without an
#          admin gate and has exactly the door's line; started as a profile it says "ruya: Register: ok", and after
#          Session1.Stop (chip8 --pick waits on the door's card, which nobody answers) "Stopping: saving, N ms left" then
#          "ruya: SaveDone: ok", and it ends as quit. Needs what rom-door needs, and is SKIPPED (exit 2) without it
#   rom-tile RUY-1994 (ADR-048 A24): rom-door's build 2 under its own id (<id>_romtile), started five times as rom:<id> after
#          SetPlayWith: no Manage.AccessRequested for it on the bus (busctl monitor of Platform1), every RequestRomAccess
#          of the launcher ended, five launch records with the ROM, and the port's log has the ROM's sha1 each time. An INFO
#          line says how many starts asked before their launch record came (the race A24 closes; the others got the ROM
#          from ListRoms("held")): at least one must, so ruya-session, which sends that record, is stopped (SIGSTOP) from each
#          start's answer until the launcher asked, at most 5 s. Then one Session1.Launch, the port's own page, no ROM: the card comes within 3 s of the
#          launcher's request (the bus's own timestamps), so it did not wait for the 8 s deadline, and the shell answers it
#          once. Then two copies (RUY-2110, ADR-048 A32): the package accepts a second dump too (the test ROM and one
#          more zero byte), which becomes the second chip8 entry, and both are stored as Always (Manage.SetPermission
#          rom.<sha1>). Five starts from the second one's tile: the port reads the second's sha1 each time although the
#          first is first in its list, with no card, and at least one of them asked before its launch record came. One
#          start from the port's own page reads the first. Needs what rom-door needs, and is SKIPPED (exit 2) without it
#   rom-build RUY-2146 (ADR-064 points 1, 4 and 6): a stored "Always" is for the build and the maker it was given to, not
#          for the app id. The same sample under an id of this run (it is signed in the end, see check): build 1 unsigned,
#          its card answered Always (AnswerAccess as ruya-shell); the next start has no card and reads the ROM; after
#          build 2, unsigned, the permission is gone from Manage.ListPermissions within 15 s, and its start has the card.
#          Then ruya-platform and ruya-library are stopped, Play1.Remove takes the app away, and once both run again the
#          permission is gone (the first whole list of installed apps after the start). Build 3, signed with a key made
#          for this run, has the card once; build 4, its update with the same key, has none and keeps the permission.
#          RUY-2147 (ruya-library's half of it): each build is also chosen with Play with for the game, for the profile and
#          for all profiles, and is pinned. Build 1's choice counts until build 2 and is gone from both files then, the pin
#          is not; the removal takes the choices and the pin; build 3's choice goes along with build 4.
#          Needs what rom-door needs, and is SKIPPED (exit 2) without it. Leaves one small trust record, as check does
#   romport `romport install|remove <part>` (RUY-1820, vm-roms-check.sh default-app): rom-door's build 2 left installed as
#          a port, under the sample's id with _<part>. install (developer mode, from incoming/; the mode is put back) replaces
#          a copy an earlier run left and prints the Flatpak app id last; exit 2, SKIPPED, without chip8, the sample package
#          or ruya-pack (env PLAY_CHIP8, PLAY_ROMPKG, PLAY_PACK). remove is removeapp of that id
#   rompkg host fixtures only: `rompkg <package.zip> <out dir> <id> <chip8> [none|<requires json>]` writes rom-door's
#          source folder (ldd names the libraries); vm-library-check.sh romlink uses it too
#   lifelogjudge host fixtures only: `lifelogjudge <log> closed|open` prints PASS or FAIL: <why> for what lifecycle
#          asserts of the game's log
#   romlogjudge, romstatejudge, launchfailjudge host fixtures only: `romlogjudge <log> <rom file>`,
#          `romstatejudge <state.json> <code>` and `launchfailjudge <monitor.log> <app id> <instance> <code>` print PASS
#          or FAIL: <why> for what rom-door asserts of a port's log, the launcher's status file and Session1's signals;
#          `romwaitjudge <monitor.log> <app id> tile|page` the same for what rom-tile asserts of Platform1's messages
#   lastjob host fixtures only: `lastjob <state/jobs> <kind>` prints "<status> <error>" of the newest finished job
#          of that kind in the job table ("-" for an empty error, "none" without such a job; running reads it)
#   launch RUY-902 (ADR-037/038): the native sample installed (developer mode, from incoming/) and started as a
#          profile through Session1.Launch (the check makes one when the VM has none, as vm-sample-check.sh
#          does, and removes it again): AppStarted, the save in the app's data folder (plays=1), Stop ends
#          it with AppExited "quit", a second Launch loads the save (plays=2), the launcher wrote its
#          status file (no runner), no init_t AVC denial and no SIGSYS in the journal. SDL runs on its
#          dummy drivers (a flatpak override the check removes again)
#   launch-windows RUY-902: the Windows sample (zip: /root/hello-play-wine.play.zip, built by
#          scripts/play-vm-files.sh) installed as a copy whose command is its 32-bit console program
#          check.exe and which asks for multiarch (nothing else); signed in as the profile, the default
#          routes taken away (the game runs offline; the runtime is installed before that). The launch
#          ends by itself: AppExited code 0, reason "quit"; in the prefix (${prefix}, the Proton
#          prefix under the app's data folder) check.txt says launches=1, pointer_bits=32, wow64=1,
#          network=closed; the launcher's status file says the OS's GE-Proton ran the setup step once;
#          a second Launch of the same profile finds the save (launches=2); the app has no network
#          permission; no init_t AVC denial and no SIGSYS in the journal. The routes come back at exit.
#          RUY-1019 (ADR-040): the sample's programs are in its run.writable folder Program/, so the
#          launcher runs check.exe from the profile's game tree (<data>/.ruya-play/game): the path
#          GetModuleFileNameW gives (module= in check.txt, Z: being /) is in that tree, the file
#          check.exe writes beside itself (beside.txt) is there after each launch and survives the
#          relaunch, the status file records game_build; then the next build of the package (build+1,
#          its check.ini changed: bumpbuild) is installed over it and launched a third time: check.exe
#          reads the new check.ini (edition=2: the file it never changed was replaced), beside.txt
#          says launches=3 (what it wrote was kept) and game_build is the new build
#          RUY-1247 (the rollback clause): then Play1 GetPrevious names the first build and Rollback (admin) puts
#          it back; a fourth launch reads the first build's check.ini (edition=1), beside.txt and the prefix
#          save keep counting (4) and game_build is the first build again; the next build installs again over
#          it and a fifth launch is edition=2, counting on (5). (The native rollback mode has the rest.)
#          RUY-2350: then the state a cut in the middle of a prefix rebuild leaves is planted (backup_of 0, the save
#          only in proton-epoch-0-backup/, no prefix) and a sixth launch has the save back (launches=6), nothing pending
#          RUY-2351: then the prefix is deleted and a start is stopped while GE-Proton fills the new one: the status
#          file has no epoch, and the next launch makes the prefix again and ends well; the same on plain Wine (last
#          step). It prints how long the launcher's first program took: Proton's extra start
#          RUY-2272: none of these launches left a line of the game in the journal; then a build whose check.exe
#          needs a DLL nobody has (NOSUCH.dll) crashes, and the journal has the launcher's lines that name it, no
#          path of the player's home in them
#          RUY-2273: then a build whose command is hello.exe, which runs until it is closed: Stop ends it within
#          10 s (it took systemd's 30 s while Wine's pad helper outlived the game; a NOTE says when that helper was
#          not there to outlive it), and a start right after works
#          RUY-2338: that hello.exe has PROTON_DISABLE_HIDRAW=1 and SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0 in its
#          environment, though its package asks for the opposite (run.env); last, a build that runs on the OS's
#          plain Wine: check.exe ends by itself and the new prefix has the registry value DisableHidraw=1
#          RUY-2375: that change of the runner leaves GE-Proton's prefix, its save and its record as they were; and
#          the journal says how long the flush of the registry took at the end of the first launch
#          RUY-1039: in the app's sandbox, with the runner's files/lib/x86_64-linux-gnu first in
#          LD_LIBRARY_PATH as the proton script has it, libSDL2, libSDL3, libudev, libvulkan, libfreetype,
#          libgnutls and libpulse each load (a child process per library: an abort is a FAIL line); and
#          with a held uinput pad (vm-input-probe.py pad, next to this script; there before the sign-in,
#          hold_pad: the check locks the console first, RUY-2285) routed by the shell, the
#          winebus winedevice holds the virtual pad's /dev/input/event* during the first launch
#   bundled RUY-1248 (05 section 6.2, the epic's definition of done): which runner a launch uses. The Windows
#          sample (zip: /root/hello-play-wine.play.zip) installed as a copy whose component is `source: newest`
#          with a bundled copy of the OS's family (proton-ge) one version above the image's GE-Proton. The
#          bundled copy is not GE-Proton's 1.5 GiB but a folder of two files: its runner.json and a `proton`
#          script that records its own run (<data>/bundled-runner-ran, one "<version> <verb>" line per call)
#          and then execs the image's GE-Proton, so the launcher really starts the bundled entry and the
#          game really runs. Signed in as the profile, Library1 ResolveRunner and the launcher's status
#          file (runner=<source>/<family>/<version>) say which runner: (1) with no choice the bundled copy
#          (ResolveRunner package and the launch), its script ran for the game; (2) with the profile's choice
#          `System` (Library1 SetRunnerChoice, which ruya-session passes as --runner=system, RUY-904) the
#          image's GE-Proton and the script did not run; (3) the next build of the package with `source:
#          bundled` ignores that choice: ResolveRunner answers the bundled copy as a fallback, the launch
#          uses it and the script ran again. check.txt counts the three launches (launches=3). The profile's
#          choice is put back to package at exit. Needs vm-runner-check.sh next to this script, as launch-windows
#   exit-codes RUY-2022 (ADR-060 amendment 1): the native sample as a copy that declares run.exit_codes {"1": "ok",
#          "42": "ok"} and whose program ends with the code the check wrote to <data>/exit-code (exitpkg). One start each:
#          42 and 1 (declared) end AppExited 0 "quit" and app-run's journal line names the real code; 4 (not declared) is
#          4 "crashed"; then its setup step ends with 1: LaunchFailed launch.setup_failed and AppExited "launch-failed"
#          (ADR-060 amendment 2, RUY-2074); then the launcher itself fails (its status file is a folder), which has no
#          code: 125 "crashed", though the package declares 1. A Flatpak failure before the launcher ran is a host test only (app_run.rs)
#   exit-codes-windows RUY-2022: whether the exit code of a Windows program arrives unchanged through GE-Proton. The Windows
#          sample (it declares {"42": "ok"}) with check.exe as its program, which ends with the exit= of check.ini (exitwinpkg):
#          exit=42 ends AppExited 0 "quit" with the real code 42 in the journal; the next build has exit=4: 4 "crashed".
#          Needs the zip and the scripts launch-windows needs, but no route is taken away
#   registry-cut RUY-2375, first half: the Windows sample runs twice, and 3 s after its second end, which wrote the registry,
#          THE MACHINE GOES OFF without a sync (sysrq o). QEMU ends; boot the same disk again, without a snapshot, and run
#          the second half. On any other machine (its DMI vendor is not QEMU) it changes nothing and exits 2:
#              .\scripts\vm-queue.ps1 -Checks "vm-play-check.sh registry-cut"
#              .\scripts\vm-queue.ps1 -NoFresh -Checks "vm-play-check.sh registry-after"
#   registry-after  the second half: system.reg and user.reg are what they were before the cut, and the game starts in
#          the same prefix with its save (launches=3)
#   exitpkg, exitwinpkg host fixtures only: `exitpkg <in.zip> <out.zip> <id>` and `exitwinpkg <in.zip> <out.zip> <id>` write
#          the two modes' packages
#   bundledver host fixtures only: `bundledver <runners dir>` prints the version of the bundled copy:
#          the newest proton-ge below the directory with its last number raised by one (GE-Proton11-13 is GE-Proton11-14)
#   bundledpkg host fixtures only: `bundledpkg <in.zip> <out.zip> <id> <source> <bump> <runners dir>` copies the
#          Windows sample as launch-windows installs it (winpkg) with the component's source set to <source> and
#          the bundled copy above (runner.json, the `proton` script, both in play.files), its build raised by <bump>
#   libprobe host fixtures only: `libprobe <runner root> "<soname>..."` runs the sandbox probe of the library
#          loads in this shell (the fixture puts a python3 shim in PATH)
#   signals host fixtures only: `signals <monitor.log> <member> <app id>` prints one line per such
#          Session1 signal in a `busctl --json=short monitor` log: the instance and the arguments
#          after the app id ("inst" for AppStarted, "inst 0 quit" for AppExited)
#   winpkg host fixtures only: `winpkg <in.zip> <out.zip> <id>` copies a package with the id changed, its
#          command set to ${game}/Program/check.exe and permissions.multiarch true (what launch-windows installs)
#   bumpbuild host fixtures only: `bumpbuild <in.zip> <out.zip> <path> <text>` copies a package as its next
#          build (build+1) with payload/<path> holding <text> and its play.files line updated (size, SHA-256);
#          prints the new build (launch-windows installs it as the update); with `<old> <new>` for <text> the
#          file keeps its bytes but for the one place that says <old>
#   modpath host fixtures only: `modpath <check.txt>` prints the module= path of check.exe's report as the
#          Unix path Wine maps it to (Z:\a\b is /a/b); nothing and status 1 for another drive or no line
#   lstate host fixtures only: `lstate <state.json>` prints the launcher's status file as
#          "epoch=<n> setup_done=<ids> runner=<source>/<family>/<version>" (runner "none" for a native game, epoch
#          "none" without a complete prefix), then " game=<n>" when it records the build of a game tree (game_build, RUY-1019) and " backup_of=<n>"
#          while a prefix rebuild is pending (RUY-2350)
#   sysrunner host fixtures only: `sysrunner <runners dir>` prints "<family>/<version>" of the newest
#          proton-ge runner.json below it (the OS's GE-Proton launch-windows expects in the status file);
#          which folder is the newest is `vm-runner-check.sh newest`, so that script must be next to this one
#   compat32 host fixtures only: `compat32 <app id>` prints the Compat.i386 ref of the app's runtime and exits 1
#          when it is not installed (launch-windows FAILs naming it: a 32-bit program needs /lib/ld-linux.so.2)
#   offline host fixtures only: `offline on|off <dir>` takes the default routes away (kept in <dir>) or
#          puts them back; launch-windows uses it around its launches
#   runid  host fixtures only: `runid <id>` prints the id check would use for <id>
#   pkgid  host fixtures only: `pkgid <id> <part>` prints "<id>_<part>" (the one id-suffix rule,
#          RUY-887; vm-library-check.sh asks it for its own id), FAIL when it passes 120 bytes (PLAY_MAX_ID_BYTES)
#   generation host fixtures only: `generation <installed.json> <id> [<n>]` prints the metadata
#          generation recorded for <id> (0 when the entry has none, "none" without an entry), after
#          setting it to <n>. `check` uses it (RUY-900, ADR-038): the install stamps a generation;
#          set back to 0 with the service stopped, the next start commits the app again (log line
#          "recommitted play.<id>", a new commit, the generation stamped, the runners' point in the
#          metadata), and the start after that plans no recommit for it. Then (RUY-2502) the device key is
#          dated 2020-01-01, and the app's head exported again an hour and then a year ahead (signed
#          with gpg's clock faked in a copy of the key's home) is updated to, after which the same
#          recommit still installs a new commit, which keeps that date
#   Every mode that installs uses its own package id (RUY-877): "<id>_c<run>" for check (one
#   fresh id per run, RUY-879; its signed-A/B steps need one id within the run, on purpose; rom-build too),
#   "<id>_verify" for verify and "<id>_perms" for perms (pkg_id), written into a copy of the sample's
#   play.json. ruya-play keeps a signer's trust record for an id after an uninstall (05 section
#   9), so a shared id made a later install different-developer. verify and perms install
#   unsigned, so no key record can block their fixed ids; check signs with a new key A each run,
#   so it takes a new id each run and leaves one small trust record behind, by design. The modes
#   pass in any order, and check any number of times, on one VM.
#   parse  host fixtures only (scripts/test-vm-checks.sh): reads busctl --json=short on stdin;
#          `parse status` prints a call's first string, `parse job <id>` the job's state and
#          status, `parse sources` the listed paths, `parse items` Library1's ids; `parse perms`
#          reads Flatpak permission sections instead and prints one sorted line per entry
#          ("[Context] shared=network")
#
# The packages: samples/hello-play-native built as scripts/ci-samples-linux.sh does (RUY-822),
# without its clean-up, and ruya-pack from the same build:
#   scp -P 2222 samples/hello-play-native/hello-play-native.play.zip \
#       services/target-samples/release/ruya-pack scripts/vm-play-check.sh root@127.0.0.1:/root/
#   ssh -p 2222 root@127.0.0.1 bash /root/vm-play-check.sh check /root/hello-play-native.play.zip /root/ruya-pack
# Optional: TESTBIN=<dir> with the Linux test binaries of ruya-play (`cargo test -p ruya-play
# --no-run` on a Linux host: toctou-*, modes-*, jobs-*) runs the Unix-only core tests here too.
#
# From the package the check makes, with ruya-pack and python3: an unsigned copy (the sample), one
# signed by key A, one signed by key B (same id: different-developer), one signed by A with its
# play.json changed after signing (bad-signature) and a zip bomb. They go on a loop vfat image
# mounted at /run/media/ruya-shell/PLAYCHECK nosuid,nodev,noexec (as ruya-devices mounts drives).
# The steps: an unsigned package without developer mode is needs-developer-mode; the tampered one
# is bad-signature; the bomb is refused and the service keeps its PID; the A package installs
# (flatpak list --system, Library1.ListItems, Session1.Launch when a profile exists; the check
# creates none: without one that step is a SKIP with its reason, so create a profile in the shell
# first, or the launch goes uncovered); the B
# package is different-developer; after every refusal staging/ is empty and no new play.* app is
# installed; ListSources lists the drive's packages; a drive mounted without noexec is
# unknown-source; a download in incoming/ inspects. At exit everything is removed again, the app
# through Play1.Remove (`removeapp`).
# JSON is parsed by key, never by key order.
set -u
mode="${1:-check}"
zip="${2:-/root/hello-play-native.play.zip}"
pack="${3:-/root/ruya-pack}"
# These run the Windows sample (RUY-902, RUY-1248, RUY-2022); every other mode the native one.
case "$mode" in
launch-windows | bundled | exit-codes-windows | registry-cut) [ -n "${2:-}" ] || zip=/root/hello-play-wine.play.zip ;;
esac
svc=org.ruyaos.Play1
obj=/org/ruyaos/Play1
work=/var/lib/ruya-play-check
usb=/run/media/ruya-shell/PLAYCHECK
loose=/run/media/ruya-shell/PLAYLOOSE
state=/var/lib/ruya-play
# staging/ and inspect/ live on the helpers' mount (RUY-866, 05 section 7.3).
staging=/var/lib/private/ruya-play-work/staging
fail=0
since="$(date '+%Y-%m-%d %H:%M:%S')"

# RUY-1014: .play art is WebP (05); Qt decodes it only with qt6-qtimageformats. The plugin file is there
# and the shell's journal since boot has no "Unsupported image format" (WEBP_PLUGIN: a host fixture's path).
# Left out: the covers vm-roms-check.sh and vm-romfetch-check.sh plant for their own entries (ids c0ffee..., no real
# id starts so by chance), which are no pictures and which the shell may ask for in the same boot.
webp_checks() {
    local plugin="${WEBP_PLUGIN:-/usr/lib64/qt6/plugins/imageformats/libqwebp.so}" bad_img
    [ -f "$plugin" ] && ok "the Qt WebP image plugin is installed" || bad "the Qt WebP image plugin is missing: $plugin"
    bad_img="$(journalctl -b -o cat 2>/dev/null | grep -a 'Unsupported image format' | grep -av '/romart/c0ffee' | head -3)"
    [ -z "$bad_img" ] && ok "no Unsupported image format in the journal since boot"         || bad "the shell could not decode an image: $bad_img"
}

# ADR-036: no SELinux denial of PID 1 (init_t) while the check ran. A denied OpenFile= of the
# source shows up only as "missing" (graceful), so the journal is the proof.
module_check() { # <name>: the SELinux module is loaded
    [ -n "$(semodule -l 2>/dev/null | grep -x "$1")" ] && ok "the SELinux module $1 is loaded" || bad "the SELinux module $1 is not loaded"
}
avc_checks() {
    module_check ruya_play_openfile
    local denied
    denied="$(journalctl --since "$since" -o cat 2>/dev/null | grep 'avc:  denied' | grep 'scontext=system_u:system_r:init_t')"
    [ -z "$denied" ] && ok "no init_t AVC denial during the check" \
        || bad "init_t AVC denials during the check: $(echo "$denied" | head -3)"
}
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

# --- JSON (busctl --json=short), by key ---------------------------------------------------------
parse() { # <what> [arg]
    python3 -c '
import json, sys
what = sys.argv[1]
arg = sys.argv[2] if len(sys.argv) > 2 else ""
doc = json.load(sys.stdin)
data = doc.get("data", [])
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
if what == "status":
    print(data[0] if data else "")
elif what == "second":
    print(data[1] if len(data) > 1 else "")
elif what == "nth":
    # the answer at position arg (0 is the first), e.g. the build of GetPrevious (2)
    i = int(arg)
    print(data[i] if len(data) > i else "")
elif what == "job":
    for j in (data[0] if data else []):
        if val(j.get("id")) == arg:
            print(val(j.get("state")), val(j.get("status")))
            break
elif what == "active":
    # the jobs queued or running of the app arg; an install names no app until its manifest is read, so those of a
    # check'"'"'s own package (the file or the drive) count too
    for j in (data[0] if data else []):
        app, path = val(j.get("app")), val(j.get("path")) or ""
        ours = "/incoming/vm-" in path or path.startswith(("/run/media/ruya-shell/PLAYCHECK/", "/run/media/ruya-shell/PLAYLOOSE/"))
        if val(j.get("state")) != "finished" and (app == arg or not app and val(j.get("kind")) == "install" and ours):
            print(val(j.get("id")))
elif what == "sources":
    for s in (data[0] if data else []):
        print(val(s.get("path")))
elif what == "items":
    for s in (data[1] if len(data) > 1 else []):
        print(val(s.get("id")))
elif what == "keys":
    # A Store1 GetPermissions answer (sasasasas): the list named by arg
    i = {"effective": 1, "withdrawn": 2, "withdrawable": 3, "console": 4}.get(arg, 0)
    print(" ".join(data[i]) if i and len(data) > i else "")
elif what == "key":
    rec = data[1] if len(data) > 1 else {}
    print(val(rec.get(arg)) if arg in rec else "")
elif what == "artpaths":
    # the vetted art of an Inspect record: every role path, then the screenshot paths (RUY-1038)
    rec = data[1] if len(data) > 1 else {}
    for p in (val(rec.get("art")) or {}).values():
        print(p)
    for p in (val(rec.get("screenshots")) or []):
        print(p)
elif what == "romneed":
    # What an Inspect record says of the ROM a port needs (RUY-2009): "<system> <size> <sha1>...", "none" without the keys
    rec = data[1] if len(data) > 1 else {}
    keys = ("play_rom_system", "play_rom_size", "play_rom_sha1s", "play_rom_name", "play_rom_system_name")
    if not any(k in rec for k in keys):
        print("none")
    elif not val(rec.get("play_rom_name")) or not val(rec.get("play_rom_system_name")):
        print("a need without the name of its game or its system")
    else:
        print(val(rec.get("play_rom_system")), val(rec.get("play_rom_size")), *(val(rec.get("play_rom_sha1s")) or []))
elif what == "codes":
    rec = data[1] if len(data) > 1 else {}
    for p in (val(rec.get("problems")) or []):
        print(p[0])
elif what == "resolution":
    # A Library1 ResolveRunner answer (sa{sv}): "<source>/<family>/<version>" as the launcher status file
    # names a runner, then " fallback" when the choice asked for could not be honoured (RUY-905);
    # "refused <code>" when the launch would refuse; "<status>" alone when the status is not ok
    rec = data[1] if len(data) > 1 else {}
    if data and data[0] != "ok":
        print(data[0])
    elif "play_runner" in rec:
        family, _, version = val(rec["play_runner"]).partition(" ")
        print("%s/%s/%s%s" % (val(rec.get("play_runner_source")), family, version, " fallback" if val(rec.get("play_fallback")) else ""))
    elif "play_resolve_code" in rec:
        print("refused " + val(rec["play_resolve_code"]))
    else:
        print("no runner")
' "$@"
}

# Flatpak permission sections (flatpak info --show-permissions) as sorted "[Section] key=value"
# lines, one per list entry, so order and trailing semicolons do not matter.
perm_lines() {
    python3 -c '
import sys
section, out = None, set()
for line in sys.stdin:
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    if line.startswith("[") and line.endswith("]"):
        section = line[1:-1]
        continue
    if section is None or "=" not in line:
        continue
    key, value = line.split("=", 1)
    if section == "Context":
        for v in value.split(";"):
            if v:
                out.add("[%s] %s=%s" % (section, key, v))
    else:
        out.add("[%s] %s=%s" % (section, key, value))
for x in sorted(out):
    print(x)
'
}

# What 05 section 8 maps the perms package to: the native runner's base set plus network,
# multiarch and gamemode.
PERMS_WANT='[Context] devices=dri
[Context] features=multiarch
[Context] shared=ipc
[Context] shared=network
[Context] sockets=pulseaudio
[Context] sockets=wayland
[Session Bus Policy] com.feralinteractive.GameMode=talk'

# What the sandbox of an app can do, one fact per line (RUY-854): whether it connects to the TCP
# port in $1 on 127.0.0.1 (the host's loopback is reachable only with the network shared; a sandbox
# whose network was withdrawn has its own) and how many interfaces other than lo it sees.
# $PROC_NET_DEV points the host fixtures at a made-up table.
NET_PROBE='n=0
while read -r line; do
    case "$line" in
        *:*) name="${line%%:*}"; name="${name// /}"; [ "$name" != lo ] && n=$((n + 1)) ;;
    esac
done < "${PROC_NET_DEV:-/proc/net/dev}"
echo "net=$n"
if (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; then echo "connect=yes"; else echo "connect=no"; fi'

# patch_manifest <in.zip> <out.zip> <json>: a copy of a package whose top-level play.json has the JSON
# merge patch applied (an object merges key by key, anything else replaces; RFC 7386 without null).
# The sample is unsigned and play.files does not list play.json, so nothing else names what changes; a
# signed package would need signing again.
patch_manifest() {
    python3 - "$1" "$2" "$3" <<'PY'
import json, sys, zipfile
src, out, patch = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
def merge(doc, patch):
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(doc.get(key), dict):
            merge(doc[key], value)
        else:
            doc[key] = value
sample = zipfile.ZipFile(src)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for i in sample.infolist():
        b = sample.read(i.filename)
        if i.filename.endswith("play.json") and i.filename.count("/") <= 1:
            m = json.loads(b)
            merge(m, patch)
            b = json.dumps(m, indent=2).encode()
        z.writestr(i, b)
PY
}

# with_id <in.zip> <out.zip> <id>: a copy of a package with <id> as its id (RUY-877).
with_id() {
    patch_manifest "$1" "$2" "$(python3 -c 'import json, sys; print(json.dumps({"id": sys.argv[1]}))' "$3")"
}

# windows_pkg <in.zip> <out.zip> <id>: what launch-windows installs: the Windows sample under <id>
# with check.exe, its 32-bit console program in its writable folder Program/ (RUY-1019), as the
# command, and the one permission 32-bit code needs (RUY-902; the headless VM cannot play hello.exe,
# which waits for the arrow keys).
windows_pkg() {
    patch_manifest "$1" "$2" "$(python3 -c '
import json, sys
print(json.dumps({"id": sys.argv[1], "run": {"command": ["${game}/Program/check.exe"]}, "permissions": {"multiarch": True}}))
' "$3")"
}

# bundled_version <runners dir>: the version of the bundled copy bundled_pkg makes (RUY-1248): the OS's
# newest proton-ge with its last number raised by one, so the bundled copy is the higher of the two
# (05 section 6.2: `newest` takes the higher version, a tie goes to the bundled copy; the rise keeps the
# check from passing on a tie). GE-Proton11-13 gives GE-Proton11-14.
bundled_version() {
    local dir
    dir="$(system_runner_dir "$1")" || return 1
    python3 -I - "$1/$dir/runner.json" <<'PY'
import json, re, sys
with open(sys.argv[1], encoding="utf-8") as f:
    version = json.load(f)["version"]
raised = re.sub(r"(\d+)(\D*)$", lambda m: str(int(m.group(1)) + 1) + m.group(2), version)
if raised == version or len(raised) > 32:
    sys.exit("bundled_version: no version above %s" % version)
print(raised)
PY
}

# bundled_pkg <in.zip> <out.zip> <id> <source> <bump> <runners dir>: what the bundled mode installs (RUY-1248):
# the Windows sample as launch-windows installs it (windows_pkg), its component given `source: <source>` and a
# bundled copy under components/proton of the OS's family and kind with the version bundled_version gives,
# its build raised by <bump>. The copy is two files, listed in play.files: runner.json, and `proton` (with the
# licence text a bundled component needs, licences/proton-CC0-1.0.txt, ruya-pack validate wants it), a
# script that appends "<version> <first argument>" to <data>/bundled-runner-ran and runs the image's GE-Proton
# (/app/runners/<its folder>/proton) with the same arguments. So the launcher starts the bundled entry as it
# starts any bundled runner and the game runs on a real Proton, while the package holds none of GE-Proton's
# 1.5 GiB (nothing of it is redistributed). Whether the bundled or the system runner ran is the status file's
# runner= and the marker file.
bundled_pkg() {
    local dir ver
    dir="$(system_runner_dir "$6")" || return 1
    ver="$(bundled_version "$6")" || return 1
    windows_pkg "$1" "$2.win" "$3" || return 1
    python3 -I - "$2.win" "$2" "$4" "$5" "$ver" "$dir" "$6/$dir/runner.json" <<'PY'
import hashlib, json, sys, zipfile
src, out, source, bump, version, runner_dir, system_json = sys.argv[1:8]
with open(system_json, encoding="utf-8") as f:
    system = json.load(f)
runner = {"format": 1, "family": system["family"], "kind": system["kind"], "version": version, "arch": "x86_64",
          "entry": {"proton": "proton"}, "licence": "CC0-1.0"}
script = """#!/bin/sh
# The bundled runner of vm-play-check.sh bundled (RUY-1248): records that the launcher started it, then
# is the image's GE-Proton. It holds none of GE-Proton's files.
echo "@VERSION@ $1" >> "${XDG_DATA_HOME:?}/bundled-runner-ran"
exec /app/runners/@DIR@/proton "$@"
""".replace("@VERSION@", version).replace("@DIR@", runner_dir)
# A bundled component needs its licence text under licences/ (05 section 6.2; ruya-pack validate: licence.text_missing).
licence = "The two files in components/proton are dedicated to the public domain (CC0-1.0).\n"
new = {
    "components/proton/proton": (script.encode(), 1),
    "components/proton/runner.json": ((json.dumps(runner, indent=2) + "\n").encode(), 0),
    "licences/proton-CC0-1.0.txt": (licence.encode(), 0),
}
z = zipfile.ZipFile(src)
roots = [n[: -len("play.json")] for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1]
if len(roots) != 1:
    sys.exit("bundled_pkg: %s has no single play.json" % src)
root = roots[0]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as o:
    for i in z.infolist():
        b, name = z.read(i.filename), i.filename[len(root):]
        if name in new:
            sys.exit("bundled_pkg: %s already has %s" % (src, name))
        if name == "play.json":
            m = json.loads(b)
            m["build"] += int(bump)
            c = next(c for c in m["components"] if c["id"] == m["run"]["component"])
            c["source"] = source
            c.setdefault("min", system["version"])
            c["bundled"] = {"path": "components/proton", "version": version, "licence": "CC0-1.0"}
            b = json.dumps(m, indent=2).encode()
        elif name == "play.files":
            lines = [json.loads(l) for l in b.decode("utf-8").splitlines()]
            for path, (data, x) in new.items():
                e = {"p": path, "t": "f", "s": len(data), "h": hashlib.sha256(data).hexdigest()}
                if x:
                    e["x"] = 1
                lines.append(e)
            lines.sort(key=lambda e: e["p"].encode("utf-8"))
            b = ("\n".join(json.dumps(e, separators=(",", ":"), ensure_ascii=False) for e in lines) + "\n").encode("utf-8")
        o.writestr(i, b)
    for path, (data, x) in new.items():
        o.writestr(root + path, data)
PY
    local rc=$?
    rm -f "$2.win"
    return "$rc"
}

# bump_build <in.zip> <out.zip> <path> <text>: the next build of a package (play.json build+1) whose
# file payload/<path> holds <text>, its play.files line given the new size and SHA-256 (the package
# stays unsigned, as launch-windows installs it); prints the new build. What launch-windows installs as
# the update (RUY-1019). With two texts instead of one the file keeps its bytes, but the first text, which is in it
# once, is the second (RUY-2272: the name of a DLL nobody has).
bump_build() {
    python3 -I - "$@" <<'PY'
import hashlib, json, sys, zipfile
src, out, rel = sys.argv[1:4]
path, texts = "payload/" + rel, [t.encode() for t in sys.argv[4:6]]
z = zipfile.ZipFile(src)
roots = [n[: -len("play.json")] for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1]
if len(roots) != 1 or (roots[0] + path) not in z.namelist():
    sys.exit("bump_build: %s has no single play.json or no %s" % (src, path))
root, build = roots[0], None
data = texts[0]
if len(texts) == 2:
    data = z.read(root + path)
    if data.count(texts[0]) != 1:
        sys.exit("bump_build: %s is not in %s once" % (sys.argv[4], path))
    data = data.replace(*texts)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as o:
    for i in z.infolist():
        b, name = z.read(i.filename), i.filename[len(root):]
        if name == "play.json":
            m = json.loads(b)
            m["build"] = build = m["build"] + 1
            b = json.dumps(m, indent=2).encode()
        elif name == "play.files":
            lines = []
            for line in b.decode("utf-8").splitlines():
                e = json.loads(line)
                if e.get("p") == path:
                    e["s"], e["h"] = len(data), hashlib.sha256(data).hexdigest()
                lines.append(json.dumps(e, separators=(",", ":"), ensure_ascii=False))
            b = ("\n".join(lines) + "\n").encode("utf-8")
        elif name == path:
            b = data
        o.writestr(i, b)
print(build)
PY
}

# exit_pkg <in.zip> <out.zip> <id>: what exit-codes installs (RUY-2022): the native sample under <id>, declaring 1 and 42 as
# normal ends, its program a script that ends with the code in <data>/exit-code after 5 s (a game that ran, not a start
# that failed). The same script is its setup step, `setup`, which ends with the code in <data>/setup-code, else 0.
exit_pkg() {
    patch_manifest "$1" "$2.id" "$(python3 -c '
import json, sys
print(json.dumps({"id": sys.argv[1], "run": {"exit_codes": {"1": "ok", "42": "ok"},
    "setup": [{"id": "vmcheck", "command": ["${payload}/hello-game", "setup"]}]}}))
' "$3")" || return 1
    bump_build "$2.id" "$2" hello-game '#!/bin/sh
[ "$1" = setup ] && exit "$(cat "$XDG_DATA_HOME/setup-code" 2>/dev/null || echo 0)"
sleep 5
exit "$(cat "$XDG_DATA_HOME/exit-code")"
' >/dev/null
}

# exit_windows_pkg <in.zip> <out.zip> <id>: what exit-codes-windows installs first: the Windows sample as launch-windows
# has it, check.exe told to end with 3, the code the sample's play.json declares.
exit_windows_pkg() {
    windows_pkg "$1" "$2.win" "$3" && bump_build "$2.win" "$2" Program/check.ini 'edition=1
exit=42
' >/dev/null
}

# module_path <check.txt>: the module= line of check.exe's report (GetModuleFileNameW's path, RUY-1019)
# as the Unix path Wine maps it to: Z: is / (dosdevices/z:), so Z:\a\b is /a/b. Prints nothing and
# returns 1 for another drive, no such line or no file.
module_path() {
    python3 -I - "$1" <<'PY'
import sys
try:
    lines = open(sys.argv[1], encoding="utf-8", errors="replace").read().splitlines()
except OSError:
    sys.exit(1)
m = next((l[len("module="):].strip() for l in lines if l.startswith("module=")), "")
if len(m) < 3 or m[0] not in "zZ" or m[1:3] != ":\\":
    sys.exit(1)
print(m[2:].replace("\\", "/"))
PY
}

# asks_network <in.zip> <out.zip>: a copy of a package whose play.json asks for network, multiarch
# and gamemode (perms: the 05 section 8 mapping; remove: an app with a permission to withdraw).
asks_network() {
    patch_manifest "$1" "$2" '{"permissions": {"network": true, "multiarch": true, "gamemode": true}}'
}

# --- rom-door (RUY-1937, ADR-039 amendment) ----------------------------------------------------------------
# The one system-bus line a .play can have, from requires.rom or permissions.platform (ruya_play_trust::PLATFORM_TALK; the host fixtures
# check it against services/ruya-play-trust/tests/golden/permission-grants.txt).
ROM_DOOR_LINE='[System Bus Policy] org.ruyaos.Platform1=talk'
# samples/chip8 and the text of its test ROM next to this script, as for vm-platform-check.sh chip8 (RUY-1534).
rd_bin="${PLAY_CHIP8:-$(dirname "$0")/chip8}"
rd_hex="${PLAY_CHIP8_HEX:-$(dirname "$0")/test.ch8.hex}"
# samples/hello-recomp's package/ (play.json and art), zipped by scripts/vm-queue-lib.ps1 (Get-SampleVmFiles).
rd_pkg="${PLAY_ROMPKG:-$(dirname "$0")/hello-recomp-package.zip}"

# rom_sample_there: the built sample rom-door's package is made of is next to this script; else one SKIPPED line and 2.
rom_sample_there() {
    [ -x "$rd_bin" ] || { echo "SKIPPED: no chip8 at $rd_bin: build it in FedoraLinux-44 with 'make -C samples/chip8 chip8' and copy it next to this script"; return 2; }
    [ -f "$rd_hex" ] || { echo "SKIPPED: no test ROM text at $rd_hex: copy samples/chip8/rom/test.ch8.hex next to this script"; return 2; }
    [ -f "$rd_pkg" ] || { echo "SKIPPED: no sample package at $rd_pkg: zip samples/hello-recomp/package (scripts/vm-queue.ps1 does) and copy it next to this script"; return 2; }
}

# rom_pkg <package.zip> <out dir> <id> <chip8> [none|<requires json>]: the source folder of a .play that is
# samples/hello-recomp (RUY-1973, the one ROM-door sample: scripts/vm-queue-lib.ps1 zips its package/ for the guest):
# the sample's own play.json (its id set) and art, payload/chip8, the libraries it loads (ldd) with their loader in
# payload/lib, and payload/run. The one deviation from the sample, because the guest built chip8 and the Flatpak runtime's
# libraries are not the ones it was linked with: the command's first element `${payload}/chip8` is `${payload}/run`,
# a wrapper that starts chip8 on those libraries headless, passes the command's other arguments on (`--rom ${rom}`
# reaches chip8 unchanged) and logs sha1sum of its `--rom` argument (the fd path, opened afresh: chip8's offset is
# untouched) to $XDG_DATA_HOME/platform.log, which chip8's output follows. The sample's `requires` stays; `none` drops it
# and the `--rom ${rom}` with it (${rom} needs requires.rom; the wrapper then asks for a pick), a JSON object replaces it.
# ruya-pack build makes the package from the folder.
rom_pkg() {
    local out="$2" name path
    rm -rf "$out" && mkdir -p "$out/payload/lib" || return 1
    python3 -I - "$1" "$out" "$3" "${5:-}" <<'PY' || return 1
import json, os, sys, zipfile
src, out, pid, req = sys.argv[1:5]
z = zipfile.ZipFile(src)
top = next(n for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1)
root = top[: -len("play.json")]
m = json.loads(z.read(top))
m["id"] = pid
cmd = m["run"]["command"]
if cmd[0] != "${payload}/chip8":
    sys.exit("the sample's command starts with " + cmd[0] + ", not ${payload}/chip8")
cmd[0] = "${payload}/run"
if req == "none":
    m.pop("requires", None)
    m["run"]["command"] = cmd[:1]
elif req:
    m["requires"] = json.loads(req)
with open(os.path.join(out, "play.json"), "w", encoding="utf-8") as f:
    json.dump(m, f, indent=2)
for n in z.namelist():
    rel = n[len(root):]
    if n.startswith(root + "art/") and not n.endswith("/"):
        os.makedirs(os.path.dirname(os.path.join(out, rel)), exist_ok=True)
        with open(os.path.join(out, rel), "wb") as f:
            f.write(z.read(n))
PY
    install -m 0755 "$4" "$out/payload/chip8" || return 1
    # "libx.so.1 => /usr/lib64/libx.so.1 (0x...)" under its own name; the loader ("/lib64/ld-linux-x86-64.so.2 (0x...)") too.
    ldd "$4" | awk '$2 == "=>" && $3 ~ /^\// {print $1, $3} $1 ~ /^\// && $2 ~ /^\(/ {n = $1; sub(/.*\//, "", n); print n, $1}' > "$out/libs" || return 1
    [ -s "$out/libs" ] || return 1
    while read -r name path; do
        cp -L "$path" "$out/payload/lib/$name" || return 1
    done < "$out/libs"
    rm -f "$out/libs"
    cat > "$out/payload/run" <<'RUN'
#!/bin/sh
# vm-play-check.sh rom-door: samples/chip8 on the libraries it was built with, headless, with the command's arguments.
d="${0%/*}"
log="$XDG_DATA_HOME/platform.log"
: > "$log"
[ "$#" = 0 ] && set -- --pick
prev=""
for a in "$@"; do
    [ "$prev" = --rom ] && sha1sum "$a" >> "$log" 2>&1
    prev="$a"
done
export RUYA_DEBUG=1 # the SDK's own lines, which the checks read
exec "$d/lib/ld-linux-x86-64.so.2" --library-path "$d/lib" "$d/chip8" "$@" --headless 60 >> "$log" 2>&1
RUN
    chmod 0755 "$out/payload/run" "$out/payload/lib/ld-linux-x86-64.so.2"
}

# rom_log_judge <log> <rom file>: what the port's log must say after a start with ${rom} and the ROM in <rom file>: the
# sha1 of its --rom argument as an fd path (the console opened the ROM and passed it), and the line `chip8 --rom` prints
# for the bytes it read. That branch opens no bus (no Register line) and names the ROM by its CRC-32 (%08x and 24
# zeros), not by the collection's entry id. Prints nothing and returns 0, else the reason.
rom_log_judge() {
    local line sha want
    [ -f "$1" ] || { echo "no log at $1"; return 1; }
    sha="$(sha1sum "$2" | cut -d' ' -f1)"
    line="$(grep -E '^[0-9a-f]{40}  ' "$1" | head -1)"
    [ -n "$line" ] || { echo "the wrapper logged no sha1 of --rom (the port got no --rom argument, or no ROM): $(tr '\n' ' ' < "$1" | cut -c1-300)"; return 1; }
    case "$line" in *"  /proc/self/fd/"[0-9]*) ;; *) echo "the --rom argument is not an inherited fd: '$line'"; return 1 ;; esac
    [ "${line%% *}" = "$sha" ] || { echo "the port's ROM has sha1 ${line%% *}, want $sha"; return 1; }
    want="$(python3 -I -c 'import sys, zlib; rom = open(sys.argv[1], "rb").read(); print("ROM %08x%s: %d bytes" % (zlib.crc32(rom), "0" * 24, len(rom)))' "$2")"
    grep -qxF "$want" "$1" || { echo "the port's log has no '$want': $(tr '\n' ' ' < "$1" | cut -c1-300)"; return 1; }
}

# What a game's SDK prints with RUYA_DEBUG=1 when its sandbox cannot reach Platform1.
NO_DOOR_LINE="^ruya: (no system bus: |the console's service is not there)"

# life_log_judge <log> closed|open: what the game's log must say in the lifecycle mode. closed: chip8 could not reach
# Platform1 and never registered (the lines "ruya: " are ruya-bus's, with RUYA_DEBUG=1). open: it registered, was told Stopping and answered SaveDone, in that order. Prints
# nothing and returns 0, else the reason.
life_log_judge() {
    local said
    [ -f "$1" ] || { echo "no log at $1"; return 1; }
    said="$(tr '\n' ' ' < "$1" | cut -c1-300)"
    if [ "$2" = closed ]; then
        grep -qE "$NO_DOOR_LINE" "$1" && ! grep -q '^ruya: Register: ok$' "$1" && return 0
        echo "the game reached Platform1, or did not say it could not: $said"
        return 1
    fi
    awk '/^ruya: Register: ok$/ && n == 0 {n = 1} /^Stopping: saving, [0-9]+ ms left$/ && n == 1 {n = 2} /^ruya: SaveDone: ok$/ && n == 2 {n = 3} END {exit n != 3}' "$1" \
        || { echo "want Register: ok, then Stopping, then SaveDone: ok: $said"; return 1; }
}

# launch_failed_judge <monitor.log> <app id> <instance> <code>: Session1 told why before it told the end (RUY-1972, ADR-060):
# the instance's LaunchFailed <code> is directly followed by its AppExited with the reason launch-failed.
launch_failed_judge() {
    python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import json, sys
log, app, inst, code = sys.argv[1:5]
got = []
for line in open(log, encoding="utf-8", errors="replace"):
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    data = (msg.get("payload") or {}).get("data") or []
    if msg.get("member") and data[:2] == [inst, app]:
        got.append([msg.get("member")] + data[2:])
want = ["LaunchFailed", code]
i = got.index(want) if want in got else -1
if i < 0 or i + 1 >= len(got) or got[i + 1][0] != "AppExited" or got[i + 1][-1] != "launch-failed":
    sys.exit("want LaunchFailed " + code + " then AppExited launch-failed, got " + json.dumps(got))
PY
}

# rom_state_judge <state.json> <code>: the launcher's status file says the launch failed with <code> (state.rs).
rom_state_judge() {
    python3 -I - "$1" "$2" <<'PY'
import json, sys
try:
    got = json.load(open(sys.argv[1], encoding="utf-8")).get("launch_failed")
except (OSError, ValueError) as e:
    sys.exit("no readable " + sys.argv[1] + ": " + str(e))
if got != {"code": sys.argv[2]}:
    sys.exit("launch_failed is " + json.dumps(got) + ", want " + json.dumps({"code": sys.argv[2]}))
PY
}

# rom_wait_judge <monitor.log> <app id> tile|page: what the bus shows of the launcher's requests (ADR-048 A24). tile (only
# rom:<id> starts so far): no AccessRequested for the app, and every RequestRomAccess ended (its RomAccessResponse, or the
# launcher's own CancelRomAccess once HeldChanged told it of the ROM); prints how many asked. page: the last RequestRomAccess
# is followed by the app's AccessRequested within 3 s, by the messages' timestamp-realtime (microseconds). Prints what it saw
# and returns 0, else the reason.
rom_wait_judge() {
    python3 -I - "$1" "$2" "$3" <<'PY'
import json, sys
log, app, start = sys.argv[1:4]
asked, ended, cards = [], set(), []
for line in open(log, encoding="utf-8", errors="replace"):
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    data = (msg.get("payload") or {}).get("data") or []
    member = msg.get("member")
    if member == "RequestRomAccess" and msg.get("type") == "method_call":
        asked.append(msg)
    elif data and (member == "RomAccessResponse" or member == "CancelRomAccess" and msg.get("type") == "method_call"):
        ended.add(data[0])
    elif member == "AccessRequested" and data[2:3] == [app]:
        cards.append(msg)
if start == "tile":
    if cards:
        sys.exit("the shell was asked %d time(s) for a ROM the player started it with" % len(cards))
    if len(ended) != len(asked):
        sys.exit("%d request(s) and %d end(s): a wait did not end" % (len(asked), len(ended)))
    print("%d request(s), each ended, no card" % len(asked))
    sys.exit(0)
if not asked:
    sys.exit("no RequestRomAccess on the bus")
try:
    since = int(asked[-1]["timestamp-realtime"])
    waited = min(t - since for t in (int(c["timestamp-realtime"]) for c in cards) if t >= since) / 1e6
except (KeyError, ValueError):
    sys.exit("no AccessRequested with a timestamp after the last request (%d card(s))" % len(cards))
if waited > 3:
    sys.exit("the card came %.1f s after the request, want within 3 s" % waited)
print("the card came %.1f s after the request" % waited)
PY
}

# The format's longest id (MAX_ID_BYTES in services/ruya-play-format/src/limits.rs; the host fixtures
# check the two agree). ruya-play refuses a longer id, so pkg_id must not make one.
PLAY_MAX_ID_BYTES=120

# pkg_id <id> <part>: the package id a mode installs under, "<id>_<part>": the part is joined to the
# last id part with "_", so the id stays valid whatever that part holds (a "-" is allowed in the last
# part only, so a new dotted part after it would break the id). The one id-suffix rule: every mode
# (check, verify, perms) and vm-library-check.sh (`pkgid` mode) go through it. Prints nothing and
# returns 1 when the result would pass PLAY_MAX_ID_BYTES.
pkg_id() {
    local r="$1_$2"
    [ "${#r}" -le "$PLAY_MAX_ID_BYTES" ] || { echo "FAIL: the package id '$r' is longer than $PLAY_MAX_ID_BYTES bytes; the sample's id is too long for this check" >&2; return 1; }
    echo "$r"
}

# run_id <id>: check's package id for this run: the part "c<time>x<pid>" starts with a letter (a part
# may not start with a digit, ruya-play-format check_id) and the pid keeps two runs in one second apart.
run_id() { pkg_id "$1" "c$(date +%s)x$$"; }

# generation <installed.json> <id> [<n>]: the metadata generation recorded for <id> (RUY-900; an
# entry without one reads 0, no entry prints "none"), after setting it to <n> when given.
generation() {
    python3 - "$@" <<'PY'
import json, sys
path, ident = sys.argv[1], sys.argv[2].lower()
with open(path) as f:
    doc = json.load(f)
entry = next((e for e in doc["installed"] if e["id"].lower() == ident), None)
if entry is None:
    print("none")
    sys.exit(0)
if len(sys.argv) > 3:
    entry["generation"] = int(sys.argv[3])
    with open(path, "w") as f:
        json.dump(doc, f, indent=2)
        f.write("\n")
print(entry.get("generation", 0))
PY
}

# last_job <state/jobs> <kind>: "<status> <error>" of the newest finished job of <kind> in the job table
# (JSON Lines after a header line, written oldest first), "-" for an empty error; "none" without such a job.
last_job() {
    python3 -I - "$1" "$2" <<'PY'
import json, sys
found = "none"
for line in open(sys.argv[1], encoding="utf-8"):
    j = json.loads(line)
    if j.get("kind") == sys.argv[2] and j.get("state") == "finished":
        found = "%s %s" % (j.get("status") or "-", j.get("error") or "-")
print(found)
PY
}

# wait_play_log <since> <grep -E pattern> <seconds>: ruya-play's journal since <since> (`date '+%Y-%m-%d %H:%M:%S'`)
# has a line matching the pattern, polled once a second for up to <seconds>; 0 when it has.
wait_play_log() {
    local n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        journalctl -u ruya-play.service --since "$1" -o cat | grep -qE "$2" && return 0
        sleep 1; n=$((n + 1))
    done
    return 1
}

# play_service start|restart: the service as a check wants it. systemd refuses a sixth start within ten seconds, and a
# check may restart it that often on purpose (RUY-2502): its count of starts is cleared first.
play_service() {
    systemctl reset-failed ruya-play.service 2>/dev/null
    systemctl "$1" ruya-play.service
}

# ADR-038 (RUY-900): an app recorded with an older metadata generation is committed again at the
# next start, once. The service is stopped while installed.json is edited (it keeps the file in
# memory), and the second start must plan nothing for the app.
recommit_check() { # <id>
    local id="$1" before t
    before="$(flatpak info --system --show-commit "play.$id" 2>/dev/null)"
    systemctl stop ruya-play.service
    generation "$state/state/installed.json" "$id" 0 >/dev/null
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    play_service start || { bad "ruya-play.service did not start for the recommit"; return; }
    wait_play_log "$t" "^ruya-play: recommitted play.$id\$" 120
    journalctl -u ruya-play.service --since "$t" -o cat | grep -qx "ruya-play: recommitted play.$id" \
        && ok "play.$id of generation 0 is committed again at start" \
        || bad "play.$id of generation 0 was not committed again: $(journalctl -u ruya-play.service --since "$t" -o cat | grep "play.$id" | tail -3)"
    [ "$(generation "$state/state/installed.json" "$id")" -ge 1 ] 2>/dev/null \
        && ok "its generation is stamped again" \
        || bad "installed.json has generation $(generation "$state/state/installed.json" "$id") for $id"
    [ "$(flatpak info --system --show-commit "play.$id" 2>/dev/null)" != "$before" ] \
        && ok "a new commit of play.$id is installed" || bad "play.$id still has commit $before"
    flatpak info --system --show-metadata "play.$id" 2>/dev/null | grep -qx '\[Extension org.ruyaos.Play.Runner\]' \
        && ok "the new metadata declares the runners' point" || bad "the new metadata has no org.ruyaos.Play.Runner point"
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    play_service restart || { bad "ruya-play.service did not start again after the recommit"; return; }
    wait_play_log "$t" "^ruya-play: serving" 30 \
        || { bad "ruya-play.service did not serve again within 30 s: nothing says what it plans"; return; }
    journalctl -u ruya-play.service --since "$t" -o cat | grep -q "Recommit { id: \"$id\" }" \
        && bad "play.$id is planned for a recommit again on an unchanged generation" \
        || ok "a second start plans no recommit for play.$id"
}

# RUY-2502: a console whose clock was ahead. The device key has a fixed date, and an app committed an hour and
# then a year ahead still takes the service's next commit (without it Flatpak refuses it: "Update is older than
# current version"). The ahead commit is the app's head exported again, dated so and signed with a copy of the
# device key's home whose gpg.conf fakes gpg's clock; the VM's clock is never touched.
clock_ahead_check() { # <id>
    local id="$1" ref="app/play.$1/x86_64/stable" listed key ahead now stamp dir shown
    listed="$(gpg --batch --homedir "$state/gnupg" --list-secret-keys --with-colons 2>/dev/null)"
    shown="$(echo "$listed" | awk -F: '$1 == "sec" { print $6; exit }')"
    [ "$shown" = 1577836800 ] && ok "the device key is dated 2020-01-01" || bad "the device key is dated ${shown:-nothing}, not 1577836800 (2020-01-01)"
    key="$(echo "$listed" | awk -F: '$1 == "fpr" { print $10; exit }')"
    for ahead in 3600 31536000; do
        now="$(date +%s)"
        stamp="$(date -u -d "@$((now + ahead))" +%Y-%m-%dT%H:%M:%SZ)"
        dir="$work/ahead-$ahead"
        shown=installed
        rm -rf "$dir" "$dir.gnupg"
        cp -a "$state/gnupg" "$dir.gnupg" && echo "faked-system-time $((now + ahead))" >"$dir.gnupg/gpg.conf" \
            && ostree checkout "--repo=$state/repo" --user-mode "$ref" "$dir" \
            && flatpak build-export "--gpg-sign=$key" "--gpg-homedir=$dir.gnupg" --arch=x86_64 "--timestamp=$stamp" "$state/repo" "$dir" stable >/dev/null \
            && flatpak update --system -y --noninteractive "play.$id" >/dev/null \
            || shown=""
        gpgconf --homedir "$dir.gnupg" --kill all >/dev/null 2>&1
        [ -n "$shown" ] || { bad "cannot install play.$id committed $ahead s ahead"; return; }
        recommit_check "$id"
        shown="$(ostree show "--repo=$state/repo" "$ref" | sed -n 's/^Date:  *//p' | head -1)"
        [ "$shown" = "$(date -u -d "$stamp" '+%Y-%m-%d %H:%M:%S +0000')" ] \
            && ok "the commit after one $ahead s ahead keeps its date" || bad "the commit after one $ahead s ahead is dated $shown, not $stamp"
        rm -rf "$dir" "$dir.gnupg"
    done
}

# --- launching the installed samples as a profile (RUY-902) -----------------------------------------

# signals <monitor.log> <member> <app id>: one line per Session1 signal <member> of the app in a
# `busctl --json=short monitor` log: the instance, then the arguments after the app id (AppStarted:
# "inst"; AppExited: "inst 0 quit", the exit code and the reason; LaunchFailed, ADR-060:
# "inst launch.rom_cancelled", the launcher's code). Other lines are skipped, a call of the same name too: ruya-session calls
# Saves1.AppStarted(profile, app) before the app starts (RUY-2281).
signals() {
    python3 - "$1" "$2" "$3" <<'PY'
import json, sys
log, member, app = sys.argv[1:4]
for line in open(log, encoding="utf-8", errors="replace"):
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    if msg.get("type") != "signal" or msg.get("member") != member:
        continue
    data = (msg.get("payload") or {}).get("data") or []
    if len(data) > 1 and data[1] == app:
        print(" ".join(str(x) for x in [data[0]] + data[2:]))
PY
}

# launcher_state <state.json>: the launcher's status file (05 section 6.3, step 7) as
# "epoch=<n> setup_done=<ids> runner=<source>/<family>/<version>" ("runner=none" for a native game, "epoch=none"
# without a complete prefix, RUY-2351),
# then " game=<n>" when it records the build of a game tree (game_build, RUY-1019).
launcher_state() {
    python3 - "$1" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        state = json.load(f)
except (OSError, ValueError) as e:
    print("unreadable: %s" % e)
    sys.exit(0)
r = state.get("runner")
runner = "none" if r is None else "%s/%s/%s" % (r.get("source"), r.get("family"), r.get("version"))
game = "" if state.get("game_build") is None else " game=%s" % state.get("game_build")
epoch = "none" if state.get("epoch") is None else state.get("epoch")
pending = "" if state.get("backup_of") is None else " backup_of=%s" % state.get("backup_of")
pending += "" if state.get("making") is None else " making=%s" % state.get("making")
print("epoch=%s setup_done=%s runner=%s%s%s" % (epoch, ",".join(state.get("setup_done", [])), runner, game, pending))
PY
}

# compat_i386 <app>: prints the Compat.i386 ref of the app's runtime (the 32-bit loader, /lib/ld-linux.so.2, a 32-bit
# Windows program needs inside the sandbox, RUY-999); fails when that ref is not installed. It asks flatpak about the
# refs instead of starting the sandbox, which needs the profile's session and a display.
compat_i386() {
    local rt
    rt="$(flatpak info --system --show-runtime "$1" 2>/dev/null)" || return 1
    echo "${rt%%/*}.Compat.i386/${rt#*/}"
    flatpak info --system "${rt%%/*}.Compat.i386/${rt#*/}" >/dev/null 2>&1
}

# system_runner_dir <runners dir>: the folder name of the newest proton-ge runner below <dir>. Which
# folder is the newest is vm-runner-check.sh's `newest` mode (one copy of the version rule).
system_runner_dir() {
    local rc
    rc="$(dirname "$0")/vm-runner-check.sh"
    [ -f "$rc" ] || { echo "no $rc: copy vm-runner-check.sh next to this script" >&2; return 1; }
    bash "$rc" newest "$1" family=proton-ge
}

# system_runner <runners dir>: "<family>/<version>" of the newest proton-ge runner.json one folder below
# <dir> (the OS's GE-Proton: what the status file names after a system-runner launch); its runner.json
# says the rest.
system_runner() {
    local dir
    dir="$(system_runner_dir "$1")" || return 1
    python3 -I - "$1/$dir/runner.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    r = json.load(f)
print("%s/%s" % (r["family"], r["version"]))
PY
}

# RUY-1039: the libraries a Windows game's runtime must still load with GE-Proton's own library folder
# first in LD_LIBRARY_PATH (the `proton` script puts files/lib/x86_64-linux-gnu first). A runner library
# that shadows a runtime one it is older than breaks the dlopen that needs the newer one: GE-Proton's
# libxkbcommon 0.9.2 broke libSDL3, sdl2-compat aborted winebus and no game saw a controller.
RUNNER_LIBS="libSDL2-2.0.so.0 libSDL3.so.0 libudev.so.1 libvulkan.so.1 libfreetype.so.6 libgnutls.so.30 libpulse.so.0"
# LIB_PROBE <runner root> <soname>...: run inside the sandbox; one line "ok <soname>" or "FAIL <soname>:
# <last line of the error>" each. Every load is a child process: a library that aborts the process is a
# FAIL line, not the end of the check.
LIB_PROBE='root="$1"; shift
export LD_LIBRARY_PATH="$root/files/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
for lib in "$@"; do
    if err="$(python3 -I -c "import ctypes, sys; ctypes.CDLL(sys.argv[1])" "$lib" 2>&1)"; then
        echo "ok $lib"
    else
        echo "FAIL $lib: $(echo "$err" | tail -n 1)"
    fi
done'

# runner_lib_checks <app id> <runner folder>: RUNNER_LIBS load in the app's sandbox with the runner's
# library folder first.
runner_lib_checks() {
    local line out
    echo "--- RUY-1039: the runtime's libraries load with the runner's library folder first"
    out="$(flatpak run --system --command=bash "$1" -c "$LIB_PROBE" probe "/app/runners/$2" $RUNNER_LIBS 2>&1)"
    for lib in $RUNNER_LIBS; do
        line="$(echo "$out" | grep -m1 -F " $lib")"
        case "$line" in
            "ok $lib") ok "$lib loads with $2's libraries first" ;;
            *) bad "$lib with $2's libraries first: ${line:-no answer: $out}" ;;
        esac
    done
}

# pad_diagnostics <since>: what a "no winebus winedevice held a virtual pad" failure needs to be read (RUY-1373): the
# virtual pads that exist now (phys ruya-input/pad<n> under $sysinput) with their node's mode and ACL, and
# ruya-inputd's journal since <since> ("YYYY-MM-DD HH:MM:SS", taken before the launch).
sysinput=/sys/class/input
pad_diagnostics() {
    local d n found=""
    echo "--- virtual pads under $sysinput (phys ruya-input/pad*)"
    for d in "$sysinput"/event*; do
        [ -e "$d" ] || continue
        case "$(cat "$d/device/phys" 2>/dev/null)" in
            ruya-input/pad*)
                found=1; n="${d##*/}"
                echo "$n: phys $(cat "$d/device/phys") name $(cat "$d/device/name" 2>/dev/null)"
                ls -l "/dev/input/$n" 2>&1
                getfacl -p "/dev/input/$n" 2>&1 ;;
        esac
    done
    [ -n "$found" ] || echo "no ruya-input/pad* node"
    echo "--- journalctl -u ruya-inputd --since \"$1\""
    journalctl -u ruya-inputd --since "$1" --no-pager 2>&1 | tail -n 60
}

# watch_winebus <result file> <seconds> [<proc> <sysinput>]: in the background, until the winedevice that hosts Wine's
# winebus holds a virtual pad's event node (phys ruya-input/pad<n>): writes "<pid> <node>" to the file. The winedevice
# lives only while Wine does, a few seconds of a launch of 19 s, so this is one process that looks ten times a second:
# the loop it replaces started a grep for every process and a readlink for every descriptor, and came round too rarely
# to be sure to see it (RUY-2308). <result file>.others gets the other holders, for the failure's line.
# --- watch_winebus begin (test-vm-checks.sh sources these lines)
watch_winebus() {
    : > "$1"; : > "$1.others"
    exec python3 -I - "$1" "$2" "${3:-/proc}" "${4:-/sys/class/input}" <<'WATCHEOF'
import glob, os, sys, time

out, seconds, proc, sysinput = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4]


def text(path):
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:                 # gone since it was listed
        return ""


def pad_nodes():
    return {"/dev/input/" + os.path.basename(d) for d in glob.glob(sysinput + "/event*")
            if text(d + "/device/phys").startswith("ruya-input/pad")}


def holders(nodes):
    for pid in filter(str.isdigit, os.listdir(proc)):
        try:
            for fd in os.scandir("%s/%s/fd" % (proc, pid)):
                node = os.readlink(fd.path)
                if node in nodes:
                    yield pid, node
        except OSError:
            continue


others, end = set(), time.monotonic() + seconds
while time.monotonic() < end:
    nodes = pad_nodes()
    for pid, node in holders(nodes) if nodes else ():
        if "winebus" in text("%s/%s/maps" % (proc, pid)):
            with open(out, "w") as f:
                f.write("%s %s\n" % (pid, node))
            sys.exit(0)
        name = "%s (%s)" % (text("%s/%s/comm" % (proc, pid)).strip(), pid)
        if name not in others:
            others.add(name)
            with open(out + ".others", "a") as f:
                f.write(name + "\n")
    time.sleep(0.1)
WATCHEOF
}
# --- watch_winebus end

# offline <on|off> <dir>: on takes the default routes away (IPv4 and IPv6) and keeps them in <dir>; off puts
# them back. The guest stays reachable on its own subnet, so the ssh session lives. Prints nothing. Both
# directions go through every route of both families, note a failure and return 1 at the end (a half-done
# `on` is undone by `off`, whatever failed; the caller sets its "routes are away" flag before `on`). `off`
# restores with `ip route replace`, so a route that is back already is no error, and removes a family's
# saved file only when all its routes are back.
offline() {
    local act="$1" dir="$2" fam r failed=0 left
    for fam in -4 -6; do
        if [ "$act" = on ]; then
            ip "$fam" route show default >> "$dir/routes$fam"
            while [ -n "$(ip "$fam" route show default)" ]; do
                ip "$fam" route del default || { failed=1; break; }
            done
        else
            [ -f "$dir/routes$fam" ] || continue
            left=0
            while read -r r; do
                [ -n "$r" ] || continue
                ip "$fam" route replace $r || { left=1; failed=1; }
            done < "$dir/routes$fam"
            [ "$left" = 0 ] && rm -f "$dir/routes$fam"
        fi
    done
    return "$failed"
}

if [ "$mode" = parse ]; then
    if [ "${2:-}" = perms ]; then
        perm_lines
        exit $?
    fi
    parse "${2:-}" "${3:-}"
    exit $?
fi
if [ "$mode" = asknet ]; then
    asks_network "${2:?in.zip}" "${3:?out.zip}"
    exit $?
fi
if [ "$mode" = rompkg ]; then
    rom_pkg "${2:?package.zip}" "${3:?out dir}" "${4:?id}" "${5:?chip8}" "${6:-}"
    exit $?
fi
if [ "$mode" = romlogjudge ]; then
    out="$(rom_log_judge "${2:?log}" "${3:?rom file}")" && echo "PASS: rom_log_judge" || echo "FAIL: $out"
    exit 0
fi
if [ "$mode" = lifelogjudge ]; then
    out="$(life_log_judge "${2:?log}" "${3:?closed|open}")" && echo "PASS: life_log_judge" || echo "FAIL: $out"
    exit 0
fi
if [ "$mode" = launchfailjudge ]; then
    out="$(launch_failed_judge "${2:?monitor.log}" "${3:?app id}" "${4:?instance}" "${5:?code}" 2>&1)" && echo "PASS: launch_failed_judge" || echo "FAIL: $out"
    exit 0
fi
if [ "$mode" = romstatejudge ]; then
    out="$(rom_state_judge "${2:?state.json}" "${3:?code}" 2>&1)" && echo "PASS: rom_state_judge" || echo "FAIL: $out"
    exit 0
fi
if [ "$mode" = romwaitjudge ]; then
    out="$(rom_wait_judge "${2:?monitor.log}" "${3:?app id}" "${4:?tile|page}" 2>&1)" && echo "PASS: rom_wait_judge: $out" || echo "FAIL: $out"
    exit 0
fi
if [ "$mode" = withid ]; then
    with_id "${2:?in.zip}" "${3:?out.zip}" "${4:?id}"
    exit $?
fi
if [ "$mode" = pkgid ]; then
    pkg_id "${2:?id}" "${3:?part}"
    exit $?
fi
if [ "$mode" = runid ]; then
    run_id "${2:?id}"
    exit $?
fi
if [ "$mode" = lastjob ]; then
    last_job "${2:?state/jobs}" "${3:?kind}"
    exit $?
fi
if [ "$mode" = generation ]; then
    generation "${2:?installed.json}" "${3:?id}" ${4:+"$4"}
    exit $?
fi
if [ "$mode" = signals ]; then
    signals "${2:?monitor.log}" "${3:?member}" "${4:?app id}"
    exit $?
fi
if [ "$mode" = winpkg ]; then
    windows_pkg "${2:?in.zip}" "${3:?out.zip}" "${4:?id}"
    exit $?
fi
if [ "$mode" = exitpkg ]; then
    exit_pkg "${2:?in.zip}" "${3:?out.zip}" "${4:?id}"
    exit $?
fi
if [ "$mode" = exitwinpkg ]; then
    exit_windows_pkg "${2:?in.zip}" "${3:?out.zip}" "${4:?id}"
    exit $?
fi
if [ "$mode" = lstate ]; then
    launcher_state "${2:?state.json}"
    exit $?
fi
if [ "$mode" = bumpbuild ]; then
    bump_build "${2:?in.zip}" "${3:?out.zip}" "${4:?path}" "${5:?text}" ${6+"$6"}
    exit $?
fi
if [ "$mode" = modpath ]; then
    module_path "${2:?check.txt}"
    exit $?
fi
if [ "$mode" = sysrunner ]; then
    system_runner "${2:?runners dir}"
    exit $?
fi
if [ "$mode" = bundledver ]; then
    bundled_version "${2:?runners dir}"
    exit $?
fi
if [ "$mode" = bundledpkg ]; then
    bundled_pkg "${2:?in.zip}" "${3:?out.zip}" "${4:?id}" "${5:?source}" "${6:?bump}" "${7:?runners dir}"
    exit $?
fi
if [ "$mode" = libprobe ]; then
    # shellcheck disable=SC2086 # the sonames are a word list
    bash -c "$LIB_PROBE" probe "${2:?runner root}" ${3:?sonames}
    exit $?
fi
if [ "$mode" = compat32 ]; then
    compat_i386 "${2:?app id}"
    exit $?
fi
if [ "$mode" = offline ]; then
    offline "${2:?on|off}" "${3:?dir}"
    exit $?
fi

# rom-door, rom-tile, rom-build and lifecycle need the built sample, which the guest cannot build: without it the mode cannot run (exit 2, as
# vm-platform-check.sh chip8 says it).
if [ "$mode" = rom-door ] || [ "$mode" = rom-tile ] || [ "$mode" = rom-build ] || [ "$mode" = lifecycle ]; then
    rom_sample_there || exit 2
fi
[ "$(id -u)" = 0 ] || { echo "FAIL: run as root"; exit 1; }
as_shell() { runuser -u ruya-shell -- "$@"; }
call() { as_shell busctl --system --json=short call "$svc" "$obj" "$svc" "$@"; }

id_of() { # the package id from play.json in the zip
    python3 - "$1" <<'PY'
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
name = next(n for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1)
print(json.loads(z.read(name))["id"])
PY
}

leftovers() { # the service's staging/ exists and is empty after a finished job
    [ -d "$staging" ] || return 1
    n="$(find "$staging" -mindepth 1 2>/dev/null | wc -l)"
    [ "$n" = 0 ] || return 1
    return 0
}

# Inspect <path> is ok, its record's verdict is <verdict>, and it lists no internal fault
# (staging.*, helper.*): on 0.0.93 the method said ok while the record held staging.io (RUY-866).
# Rule problems (an unsigned package's tier, a broken optional art slot) are not faults here.
# An empty <verdict> accepts any. Prints "ok" or what was wrong.
inspect_clean() {
    out="$(call Inspect s "$1")" || { echo "call-failed"; return; }
    st="$(echo "$out" | parse status)"
    [ "$st" = ok ] || { echo "$st"; return; }
    verdict="$(echo "$out" | parse key verdict)"
    faults="$(echo "$out" | parse codes | grep -E '^(staging|helper)\.' | tr '\n' ' ')"
    if [ -n "$faults" ]; then echo "ok with faults: $faults"
    elif [ -n "${2:-}" ] && [ "$verdict" != "$2" ]; then echo "verdict $verdict, want $2"
    else echo ok; fi
}

# Install <path> and wait for the job to finish; prints the JobFinished status.
install_wait() {
    out="$(call Install 'sa{sv}' "$1" 1 admin_approved b true)" || { echo "call-failed"; return; }
    st="$(echo "$out" | parse status)"
    [ "$st" = ok ] || { echo "method-$st"; return; }
    job="$(echo "$out" | parse second)"
    n=0
    while [ "$n" -lt 300 ]; do
        line="$(call ListJobs | parse job "$job")"
        case "$line" in finished\ *) echo "${line#finished }"; return ;; esac
        sleep 1; n=$((n + 1))
    done
    echo "timeout"
}

dev_mode() { call SetDeveloperMode 'ba{sv}' "$1" 1 admin_approved b true | parse status; }

pid_of() { systemctl show -p MainPID --value ruya-play.service; }

# --- the helper's sandbox ------------------------------------------------------------------------
helper_checks() {
    echo "== systemd-analyze security =="
    systemd-analyze security ruya-play.service | tail -1
    mapfile -t argv < <(/usr/bin/ruya-play --helper-argv "$1")
    [ "${#argv[@]}" -gt 3 ] || { bad "ruya-play --helper-argv printed no command line"; return; }
    # The helper's own properties around a probe instead of the helper.
    # In /run, not /tmp: PID 1 (init_t) opens it for the probe unit and may not write the ssh
    # session's user_tmp_t files (a check artefact, lead-34).
    pout="$(mktemp -p /run)"
    probe=()
    skip=0
    for a in "${argv[@]}"; do
        [ "$a" = "--" ] && break
        if [ "$skip" = 1 ]; then
            skip=0
            case "$a" in
                Standard*=*) unset 'probe[-1]' ;;  # the helper's request and output files are not the probe's
                *) probe+=("$a") ;;
            esac
            continue
        fi
        [ "$a" = "-p" ] && skip=1
        case "$a" in --unit=*) probe+=("--unit=ruya-play-helper-probe") ;; *) probe+=("$a") ;; esac
    done
    # RUY-839: never --pipe (PID 1 may not use our descriptors): the manager opens the output file.
    probe+=(-p "StandardOutput=file:$pout" -p "StandardError=inherit")
    "${probe[@]}" -- /bin/bash -c '
        if (exec 4<>/dev/tcp/1.1.1.1/80) 2>/dev/null; then echo NET-OPEN; else echo NET-CLOSED; fi
        if touch /var/lib/ruya-play/x 2>/dev/null || touch /etc/x 2>/dev/null; then echo WRITE-OUTSIDE; else echo WRITE-CONFINED; fi
        if touch /var/lib/ruya-play-helper-probe/x 2>/dev/null; then echo WRITE-STATE; fi
        if [ -n "${LISTEN_FDS:-}" ] && head -c 4 <&3 >/dev/null 2>&1; then echo READ-FD; else echo NO-FD; fi
        sleep 3' < /dev/null > /dev/null 2>&1 &
    probe_pid=$!
    sleep 1
    echo "probe unit: $(systemd-analyze security ruya-play-helper-probe.service 2>/dev/null | tail -1)"
    wait "$probe_pid"
    out="$(cat "$pout")"; rm -f "$pout"
    case "$out" in *NET-OPEN*) bad "the helper's sandbox reaches the network" ;; *NET-CLOSED*) ok "the helper's sandbox has no network" ;; *) bad "the network probe did not run: $out" ;; esac
    case "$out" in *WRITE-OUTSIDE*) bad "the helper's sandbox writes outside its state folder" ;; *WRITE-CONFINED*) ok "the helper's sandbox cannot write outside its state folder" ;; esac
    case "$out" in *WRITE-STATE*) ok "the helper's sandbox writes its StateDirectory" ;; *) bad "the helper's sandbox cannot write its StateDirectory" ;; esac
    case "$out" in *READ-FD*) ok "the helper reads the passed descriptor of $1" ;; *) bad "the helper got no readable descriptor for $1" ;; esac
    rm -rf /var/lib/private/ruya-play-helper-probe
    rm -f /var/lib/ruya-play-helper-probe
}

# Wait for the job a Verify or Remove call named (its busctl output is $1, or empty when the call
# failed); prints "<method status> <job status or ->" and, once accepted, the job.
job_wait() {
    [ -n "$1" ] || { echo "call-failed -"; return; }
    st="$(echo "$1" | parse status)"
    [ "$st" = ok ] || { echo "$st -"; return; }
    job="$(echo "$1" | parse second)"
    n=0
    while [ "$n" -lt 300 ]; do
        line="$(call ListJobs | parse job "$job")"
        case "$line" in finished\ *) echo "ok ${line#finished } $job"; return ;; esac
        sleep 1; n=$((n + 1))
    done
    echo "ok timeout $job"
}

# Verify <id> and wait for the job (RUY-834).
verify_wait() { job_wait "$(call Verify s "$1")"; }

verify_checks() {
    app="/var/lib/flatpak/app/play.$appid/current/active/files"
    [ -d "$app" ] || { bad "no deployment at $app"; return; }
    set -- $(verify_wait "play.$appid")
    [ "$1 $2" = "ok ok" ] && ok "Verify of the installed sample finishes ok" || bad "Verify of the installed sample: $*"
    # One listed file, from the stored play.files.
    victim="$(python3 - "$app/play.files" <<'PY'
import json, sys
for line in open(sys.argv[1], encoding="utf-8"):
    e = json.loads(line)
    if e["t"] == "f" and e["s"] > 0:
        print(e["p"])
        break
PY
)"
    [ -n "$victim" ] && [ -f "$app/$victim" ] || { bad "no listed file to damage in $app/play.files"; return; }
    size="$(stat -c %s "$app/$victim")"
    printf x >> "$app/$victim"
    set -- $(verify_wait "play.$appid")
    [ "$1 $2" = "ok invalid-package" ] && ok "a changed file makes Verify finish invalid-package" || bad "Verify after damaging $victim: $*"
    grep -q 'package.hash_mismatch' "$state/state/jobs" && ok "the job table records package.hash_mismatch" || bad "state/jobs has no package.hash_mismatch"
    # RUY-1330: the table is written by ruya_jobs::table through ruya_fs::write_atomic, 0600.
    jmode="$(stat -c %a "$state/state/jobs")"
    [ "$jmode" = 600 ] && ok "the job table is mode 0600" || bad "state/jobs is mode $jmode, not 600"
    truncate -s "$size" "$app/$victim"
    : > "$app/zz-extra-file"
    set -- $(verify_wait "play.$appid")
    [ "$1 $2" = "ok invalid-package" ] && ok "an extra file makes Verify finish invalid-package" || bad "Verify with an extra file: $*"
    rm -f "$app/zz-extra-file"
    set -- $(verify_wait "play.$appid")
    [ "$1 $2" = "ok ok" ] && ok "Verify is ok again once the damage is undone" || bad "Verify after the repair: $*"
    set -- $(verify_wait "play.com.example.not-installed")
    [ "$1" = unknown-app ] && ok "Verify of an app that is not installed is unknown-app" || bad "Verify of an unknown app: $*"
    set -- $(verify_wait "")
    [ "$1" = invalid ] && ok "Verify of an empty id is invalid" || bad "Verify of an empty id: $*"
}

store_call() { busctl --system --json=short call org.ruyaos.Store1 /org/ruyaos/Store1 org.ruyaos.Store1 "$@" 2>&1; }
# The app's override on one line (for a failure message).
override_text() { flatpak override --system --show "$1" 2>&1 | tr '\n' ' '; }

# Remove <app id> as an admin and wait for the job (RUY-816).
remove_wait() { job_wait "$(call Remove 'sa{sv}' "$1" 1 admin_approved b true)"; }

# settle_jobs <flatpak app id>: no job of the app is queued or running afterwards. Remove answers unknown-app while the
# app's install job is still on the way (a check interrupted, or past install_wait), and the app arrives later: each job
# is cancelled and waited for, 300 s by the clock.
settle_jobs() {
    local jobs job end=$((SECONDS + 300))
    while :; do
        jobs="$(call ListJobs | parse active "$1")" || { bad "Play1.ListJobs did not answer: $1 may stay installed"; return 1; }
        [ -n "$jobs" ] || return 0
        [ "$SECONDS" -lt "$end" ] || break
        for job in $jobs; do call Cancel s "$job" >/dev/null 2>&1; done
        sleep 1
    done
    bad "the job $(echo $jobs) of $1 did not end: the app may stay installed"
    return 1
}

# remove_app <flatpak app id> (RUY-1001): the one way a check removes a .play app, the `removeapp` mode:
# through Play1.Remove and the job's end, so ruya-play forgets the build too. An app that is not
# installed is nothing to remove, once no job of it is left (settle_jobs).
remove_app() {
    local st job
    settle_jobs "$1" || return 1
    read -r st job _ <<< "$(remove_wait "$1")"
    case "$st $job" in
        "ok ok" | "unknown-app -") return 0 ;;
    esac
    bad "Play1.Remove of $1: $st $job"
    return 1
}

remove_checks() {
    app="/var/lib/flatpak/app/play.$appid"
    [ -d "$app" ] || { bad "no deployment at $app"; return; }
    grep -q "\"$appid\"" "$state/state/installed.json" && ok "the install recorded the build" || bad "state/installed.json has no entry for $appid"
    # The refusals first: nothing may be removed by them.
    set -- $(call Remove 'sa{sv}' "play.$appid" 0 | parse status)
    [ "$1" = forbidden ] && ok "Remove without admin_approved is forbidden" || bad "Remove without admin_approved: $*"
    set -- $(call Remove 'sa{sv}' "" 1 admin_approved b true | parse status)
    [ "$1" = invalid ] && ok "Remove of an empty id is invalid" || bad "Remove of an empty id: $*"
    set -- $(remove_wait "org.example.NotPlay")
    [ "$1" = unknown-app ] && ok "Remove of an app that is not play.<id> is unknown-app" || bad "Remove of a non-play app: $*"
    set -- $(remove_wait "play.com.example.not-installed")
    [ "$1" = unknown-app ] && ok "Remove of an app that is not installed is unknown-app" || bad "Remove of an unknown app: $*"
    [ -d "$app" ] && ok "the refusals removed nothing" || bad "a refused Remove removed $app"
    # RUY-923: an admin withdrew the network, so the app has an override that the removal must drop.
    [ "$(store_call WithdrawPermission ss "play.$appid" network | parse status)" = ok ] && ok "WithdrawPermission network by root" || bad "WithdrawPermission network"
    flatpak override --system --show "play.$appid" | grep -q '^shared=!network;' && ok "the app has an override (shared=!network)" || bad "no override to remove: $(override_text "play.$appid")"
    # The removal.
    set -- $(remove_wait "play.$appid")
    [ "$1 $2" = "ok ok" ] && ok "Remove of the installed sample finishes ok" || bad "Remove of the installed sample: $*"
    [ ! -e "$app" ] && ok "the deployment is gone" || bad "$app is still there after Remove"
    flatpak list --system --app --columns=application 2>/dev/null | grep -qx "play.$appid" && bad "flatpak still lists play.$appid" || ok "flatpak no longer lists play.$appid"
    grep -q "\"$appid\"" "$state/state/installed.json" && bad "state/installed.json still has $appid" || ok "the installed build is forgotten"
    [ -z "$(flatpak override --system --show "play.$appid" 2>&1)" ] && ok "the removal left no override" || bad "the override outlived the app: $(override_text "play.$appid")"
    python3 - "$state/state/jobs" "$3" <<'PY' && ok "the job table records kind remove, phase removing, ok" || bad "state/jobs has no finished remove job $3"
import json, sys
for line in open(sys.argv[1], encoding="utf-8"):
    j = json.loads(line)
    if j.get("job") == sys.argv[2] and (j.get("kind"), j.get("phase"), j.get("status")) == ("remove", "removing", "ok"):
        sys.exit(0)
sys.exit(1)
PY
    set -- $(remove_wait "play.$appid")
    [ "$1" = unknown-app ] && ok "a second Remove is unknown-app" || bad "the second Remove: $*"
    # What was removed installs again.
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the package installs again after Remove" || bad "the reinstall: $got"
    # A failed call lists nothing withdrawn too: its status must be ok first (RUY-923 review).
    out="$(store_call GetPermissions s "play.$appid")"
    if [ "$(echo "$out" | parse status)" != ok ]; then
        bad "GetPermissions after the reinstall: $out"
    elif echo " $(echo "$out" | parse keys withdrawn) " | grep -q ' network '; then
        bad "the reinstall starts with the network withdrawn"
    else
        ok "the reinstall starts with nothing withdrawn"
    fi
    leftover_checks
}

# RUY-2423: what a cut Remove or a failed install leaves (refs in the service's repo whose app is not
# deployed) goes at the next start of ruya-play; the installed sample keeps its builds and rolls back.
leftover_checks() {
    local gone="${appid}_leftover" app="/var/lib/flatpak/app/play.$appid/current/active/files" b1 commit got t st jst job
    b1="$(build_in "$app/play.json")"
    bump_build "$work/remove.play.zip" "$work/remove-next.play.zip" hello-game 'remove check: the next build' >/dev/null || { bad "bump_build: no next build of the sample"; return; }
    install -m 0600 "$work/remove-next.play.zip" "$state/incoming/vm-play-check-next.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check-next.play.zip")"
    [ "$got" = ok ] || { bad "the next build of the sample: $got"; return; }
    commit="$(deployed_commit "$appid")"
    ostree refs --repo="$repo" --create="app/play.$gone/x86_64/stable" "$commit" \
        && ostree refs --repo="$repo" --create="ruyaos/previous/play.$gone" "$commit" \
        || { bad "no refs could be planted in $repo"; return; }
    [ -n "$(refs_of "$gone")" ] && ok "refs of an app that is not installed are planted" || bad "the planted refs are not listed"
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    play_service restart || { bad "ruya-play.service did not restart"; return; }
    # Logged once the clean-up is over, its prune included.
    wait_play_log "$t" "^ruya-play: dropped ruyaos/previous/play\.$gone:" 180
    [ -z "$(refs_of "$gone")" ] && ok "the start dropped the refs of the app that is not installed" || bad "refs after the restart: '$(refs_of "$gone")'"
    [ ! -e "$state/state/repo-unpruned" ] && ok "no prune is owed" || bad "the prune marker is still there"
    [ "$(refs_of "$appid")" = "app/play.$appid/x86_64/stable ruyaos/previous/play.$appid" ] && ok "the installed sample keeps both its refs" || bad "the sample's refs after the restart: '$(refs_of "$appid")'"
    read -r st jst job <<< "$(rollback_wait "play.$appid")"
    [ "$st $jst" = "ok ok" ] && [ "$(build_in "$app/play.json")" = "$b1" ] && ok "the installed sample still rolls back to build $b1" || bad "the rollback after the clean-up: $st $jst, build $(build_in "$app/play.json")"
}

# --- rollback (RUY-1245) ----------------------------------------------------------------------------------
repo="$state/repo"
# The refs of play.<id> in the service's repo (its app/ branches and the kept build's
# ruyaos/previous/play.<id>), sorted, on one line.
refs_of() { ostree refs --repo="$repo" 2>/dev/null | grep -E "^(app/play\.$1/|ruyaos/previous/play\.$1\$)" | sort | tr '\n' ' ' | sed 's/ $//'; }
# The commit Flatpak has deployed for play.<id>.
deployed_commit() { flatpak info --system --show-commit "play.$1" 2>/dev/null | tr -d '[:space:]'; }
# Rollback <app id> as an admin and wait for the job: "<method status> <job status> <job>", job_wait's three words
# (RUY-1318: read them as `read -r st jst job`; the second word is the job's status, not its name).
rollback_wait() { job_wait "$(call Rollback 'sa{sv}' "$1" 1 admin_approved b true)"; }
# sha_of <file>: the file's SHA-256, nothing when there is no such file.
sha_of() { [ -f "$1" ] && sha256sum "$1" | cut -d' ' -f1; }
# has_sha <file> <sum>: the file exists and has that SHA-256. An empty <sum> never matches: two missing files
# have two empty sums (RUY-1318: 'is the first build's again' once passed on two of them).
has_sha() { [ -n "$2" ] && [ "$(sha_of "$1")" = "$2" ]; }
# The build in a play.json.
build_in() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["build"])' "$1"; }

rollback_checks() {
    local app="/var/lib/flatpak/app/play.$appid/current/active/files" out b1 b2 sum1 c1 c2 c3 st jst job
    local game="$app/payload/hello-game"   # the package's payload/ path, as play.files lists it
    b1="$(build_in "$app/play.json")"
    sum1="$(sha_of "$game")"
    [ -n "$sum1" ] && ok "hello-game of build $b1 has a SHA-256" || { bad "no $game to take a SHA-256 of"; return; }
    c1="$(deployed_commit "$appid")"
    set -- $(call GetPrevious s "play.$appid" | parse status)
    [ "$1" = no-previous ] && ok "GetPrevious before an update is no-previous" || bad "GetPrevious before an update: $*"
    got="$(install_wait "$state/incoming/vm-play-check-next.play.zip")"
    [ "$got" = ok ] && ok "the next build installs over it" || { bad "the update: $got"; return; }
    b2="$(build_in "$app/play.json")"
    c2="$(deployed_commit "$appid")"
    [ "$b2" -gt "$b1" ] && ok "the update is build $b2 (was $b1)" || bad "the deployed build after the update: $b2"
    [ "$(refs_of "$appid")" = "app/play.$appid/x86_64/stable ruyaos/previous/play.$appid" ] && ok "the repo holds the app's stable ref and its kept build (ruyaos/previous)" || bad "the repo's refs: '$(refs_of "$appid")'"
    [ -n "$c1" ] && [ "$(ostree rev-parse --repo="$repo" "ruyaos/previous/play.$appid" 2>&1)" = "$c1" ] && ok "the kept build is the commit deployed before the update" || bad "ruyaos/previous/play.$appid is not $c1"
    # Outside app/: Flatpak offers no previous branch of the app on the local remote.
    flatpak remote-info --system ruyaos-play-local "app/play.$appid/x86_64/previous" >/dev/null 2>&1 && bad "the local remote offers a previous branch of play.$appid" || ok "the local remote offers no previous branch"
    [ -n "$c2" ] && [ "$(ostree rev-parse --repo="$repo" "app/play.$appid/x86_64/stable" 2>&1)" = "$c2" ] && ok "stable is the update's deployed commit" || bad "stable is not $c2"
    out="$(call GetPrevious s "play.$appid")"
    [ "$(echo "$out" | parse status) $(echo "$out" | parse nth 2)" = "ok $b1" ] && ok "GetPrevious names build $b1" || bad "GetPrevious after the update: $out"
    # An admin's withdrawal, which the rollback must keep.
    [ "$(store_call WithdrawPermission ss "play.$appid" network | parse status)" = ok ] && ok "WithdrawPermission network by root" || bad "WithdrawPermission network"
    set -- $(call Rollback 'sa{sv}' "play.$appid" 0 | parse status)
    [ "$1" = forbidden ] && ok "Rollback without admin_approved is forbidden" || bad "Rollback without admin_approved: $*"
    read -r st jst job <<< "$(rollback_wait "play.$appid")"
    [ "$st $jst" = "ok ok" ] && ok "Rollback finishes ok" || { bad "Rollback: $st $jst"; return; }
    [ "$(build_in "$app/play.json")" = "$b1" ] && ok "the deployment is build $b1 again" || bad "the deployed build after the rollback: $(build_in "$app/play.json")"
    has_sha "$game" "$sum1" && ok "hello-game is the first build's again" || bad "hello-game differs from build $b1's (or is gone): '$(sha_of "$game")' is not '$sum1'"
    c3="$(deployed_commit "$appid")"
    [ -n "$c3" ] && [ "$c3" != "$c1" ] && [ "$c3" != "$c2" ] && ok "the rollback deployed a new commit" || bad "the deployed commit after the rollback: $c3 (before: $c1, $c2)"
    [ "$(ostree rev-parse --repo="$repo" "app/play.$appid/x86_64/stable" 2>&1)" = "$c3" ] && ok "the repo's stable head is the deployed commit" || bad "stable is not $c3"
    [ "$(refs_of "$appid")" = "app/play.$appid/x86_64/stable" ] && ok "the kept build's ref is gone" || bad "the repo's refs after the rollback: '$(refs_of "$appid")'"
    # ostree prune --refs-only --depth=0 (Fedora's ostree): the dropped previous and stable's parent go.
    for c in "$c1" "$c2"; do
        ostree show --repo="$repo" "$c" >/dev/null 2>&1 && bad "commit $c is still in the repo" || ok "commit $c was pruned"
    done
    python3 - "$state/state/installed.json" "$appid" "$b1" <<'PY' && ok "installed.json records build $b1 and keeps nothing" || bad "installed.json after the rollback: $(cat "$state/state/installed.json")"
import json, sys
for e in json.load(open(sys.argv[1], encoding="utf-8"))["installed"]:
    if e["id"] == sys.argv[2].lower():
        sys.exit(0 if e["build"] == int(sys.argv[3]) and "previous" not in e else 1)
sys.exit(1)
PY
    python3 - "$state/state/jobs" "$job" <<'PY' && ok "the job table records kind rollback, ok" || bad "state/jobs has no finished rollback job"
import json, sys
for line in open(sys.argv[1], encoding="utf-8"):
    j = json.loads(line)
    if j.get("job") == sys.argv[2] and (j.get("kind"), j.get("status")) == ("rollback", "ok"):
        sys.exit(0)
sys.exit(1)
PY
    flatpak override --system --show "play.$appid" | grep -q '^shared=!network;' && ok "the rollback kept the admin's withdrawal" || bad "the override after the rollback: $(override_text "play.$appid")"
    set -- $(call GetPrevious s "play.$appid" | parse status)
    [ "$1" = no-previous ] && ok "GetPrevious after the rollback is no-previous" || bad "GetPrevious after the rollback: $*"
    set -- $(rollback_wait "play.$appid")
    [ "$1" = no-previous ] && ok "a second Rollback is no-previous" || bad "the second Rollback: $*"
    [ "$(build_in "$app/play.json") $(deployed_commit "$appid")" = "$b1 $c3" ] && ok "the refused Rollback changed nothing" || bad "the deployment after the refused Rollback"
    # A hand-made package of a build not above the one rolled back to is no install (build.not_newer).
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = invalid-package ] && grep -q 'build.not_newer' "$state/state/jobs" && ok "build $b1 again is refused build.not_newer" || bad "build $b1 over itself: $got"
    got="$(install_wait "$state/incoming/vm-play-check-next.play.zip")"
    [ "$got" = ok ] && ok "build $b2 installs again (an update)" || bad "build $b2 after the rollback: $got"
    set -- $(remove_wait "play.$appid")
    [ "$1 $2" = "ok ok" ] && ok "Remove finishes ok" || bad "Remove: $*"
    [ -z "$(refs_of "$appid")" ] && ok "the removal left no ref of the app in the repo" || bad "refs after the removal: '$(refs_of "$appid")'"
}

# --- launch and launch-windows (RUY-902) ---------------------------------------------------------------
sesvc=org.ruyaos.Session1
sepath=/org/ruyaos/Session1
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
# What the cleanup undoes: the profile the check made (lcreated, with the admin ladmin that makes it
# deletable), the monitor, the running instance, the SDL override, the removed routes. lzip is the
# package launch_run installed (launch-windows makes its update from it).
lprof=""; ladmin=""; lcreated=""; lmon=""; linst=""; lover=""; lrouted=0; lzip=""; lpad=""; lwatch=""; lchoice=""

list_profiles() { busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"'; }

# launch_profile: the profile the game runs as (lprof): the VM's first one, else an admin and a standard
# profile made here, as vm-sample-check.sh does (the last admin cannot be deleted, so the cleanup removes
# the standard one only).
launch_profile() {
    lprof="$(list_profiles | head -1)"
    if [ -z "$lprof" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "" "" 2 name s "Check Admin" role s admin 1234 >/dev/null
        ladmin="$(list_profiles | head -1)"
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$ladmin" 1234 2 name s "Check Kid" role s standard "" >/dev/null
        lprof="$(list_profiles | grep -vx "$ladmin" | head -1)"
        lcreated="$lprof"
    fi
    [ -n "$lprof" ] && ok "profile $lprof (made by the check: ${lcreated:-no})" || { bad "cannot find or make a profile to run the game as"; return 1; }
}

# sign_in <profile>: a profile without a PIN, else with RUYA_PIN when it is set (the Dell's profile),
# else with 1234 (what vm-goto.ps1 makes), the order dell-hub-check.sh signin uses. The PIN is only
# ever an argument of busctl: never echoed (the failure line prints the reply), and no `set -x` here.
sign_in() {
    local out pin
    for pin in "" ${RUYA_PIN:+"$RUYA_PIN"} 1234; do
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" "$pin")"
        case "$out" in 'suu "ok"'*) return 0 ;; esac
    done
    echo "SwitchTo $1: $out"; return 1
}

# start_monitor [<service>...]: Session1's signals into $work/signals.log (read with `signals`), and the messages of each
# <service> given.
start_monitor() {
    : > "$work/signals.log"
    busctl --system --json=short monitor "$sesvc" "$@" >> "$work/signals.log" 2>&1 &
    lmon=$!
    sleep 2
}

# wait_signal <member> <app id> <n> <seconds>: the fields of the n-th such signal, once it came.
wait_signal() {
    local i=0 line
    while [ "$i" -lt "$4" ]; do   # vmt-wait: RUY-2050 a counted poll
        line="$(signals "$work/signals.log" "$1" "$2" | sed -n "${3}p")"
        [ -n "$line" ] && { echo "$line"; return 0; }
        sleep 1; i=$((i + 1))
    done
    return 1
}

# The RequestRomAccess calls on the monitor's log so far.
requests_seen() { grep -c '"member":"RequestRomAccess"' "$work/signals.log" 2>/dev/null || true; }
# hold_record <requests before the launch>: makes the race of ADR-048 A24 happen. The launch record of a start comes from
# ruya-session once it saw the run's scope, and it has always been there before the launcher asked: so ruya-session stands
# still (SIGSTOP) from the launch's answer until the launcher's request is on the bus, at most 5 s (the door waits 8 s for a
# record), then goes on.
rd_held=""
hold_record() {
    local n=0
    rd_held=1
    systemctl kill --kill-whom=main --signal=SIGSTOP ruya-session.service || { bad "cannot stop ruya-session for a moment"; return; }
    until [ "$(requests_seen)" -gt "$1" ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done   # vmt-wait: RUY-2050 a counted poll
    release_record
}
release_record() {
    [ -z "$rd_held" ] || systemctl kill --kill-whom=main --signal=SIGCONT ruya-session.service
    rd_held=""
}

# start_app <app id> <n> [<item> [hold]]: Session1.Launch as lprof (with <item>, e.g. rom:<id>: Session1.LaunchItem of it); linst is the instance once it answered ok and the
# n-th AppStarted of the app came.
start_app() {
    local out asked=0
    [ -z "${4:-}" ] || asked="$(requests_seen)"
    if [ -n "${3:-}" ]; then
        out="$(as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" LaunchItem ss "$3" "$lprof")"
    else
        out="$(as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" Launch ss "$1" "$lprof")"
    fi
    linst="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$linst" ] && ok "Session1.${3:+LaunchItem $3 / }Launch of $1 answered ok ($linst)" || { bad "Launch of ${3:-$1}: $out"; return 1; }
    [ -z "${4:-}" ] || hold_record "$asked"
    wait_signal AppStarted "$1" "$2" 60 >/dev/null && ok "AppStarted arrived (launch $2)" || { bad "no AppStarted within 60 s (launch $2)"; return 1; }
}

# RUY-1342: prepare_pads <app id>: what the shell does before Session1.Launch (Shell.qml launchApp, RUY-837):
# Input1.PreparePads(app id, its item, lprof, xbox). check.exe has no window, so SetRoute "app" never comes, and without this
# nothing asks ruya-inputd for the profile's virtual pad. It first waits for the held pad to be seated (the
# probe's "joined ok 1" line: only a seated pad has a virtual pad). ruya-inputd destroys prepared pads that no
# SetRoute binds within 60 s ("prepared pads for <app id> were not used in 60 s"), so call it right before
# start_app.
# --- prepare_pads begin (test-vm-checks.sh sources these lines)
insvc=org.ruyaos.Input1
inpath=/org/ruyaos/Input1
prepare_pads() {
    local n=0 out
    if [ -n "$lpad" ]; then
        until grep -qx 'joined ok 1' "$work/pad.log" 2>/dev/null || [ "$n" -ge 15 ]; do sleep 1; n=$((n + 1)); done
        grep -qx 'joined ok 1' "$work/pad.log" 2>/dev/null \
            || { bad "the held pad was not seated within 15 s ($(tail -2 "$work/pad.log" 2>&1 | tr '\n' ' '))"; return 1; }
    fi
    out="$(as_shell busctl --system call "$insvc" "$inpath" "$insvc" PreparePads ssss "$1" "flatpak:$1" "$lprof" xbox)"
    [ "$out" = 's "ok"' ] && ok "Input1.PreparePads of $1 answered ok" || { bad "Input1.PreparePads of $1: $out"; return 1; }
}
# --- prepare_pads end

# hold_pad: the "physical" pad of the winebus check (vm-input-probe.py, 3600 s: longer than the late launches take), there before the profile signs in, as a
# player's is. One that comes while a profile is signed in is a new controller: the shell asks "Who's playing?" for it,
# and that prompt, which nobody here answers, pauses the game behind it as soon as it has a window (RUY-2285).
# seat_pad: once lprof is signed in the pad becomes its player 1 (the shell would do it on the pad's first press).
# prompt_absent: the shell did not ask for the pad (asking makes it the navigator, a line of Ruya Input's journal).
# --- hold_pad begin (test-vm-checks.sh sources these lines)
hold_pad() {
    local pdir n=0
    pdir="$(dirname "$0")"
    [ -f "$pdir/vm-input-probe.py" ] || { bad "no $pdir/vm-input-probe.py: copy it next to this script (the winebus pad check)"; return 1; }
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null 2>&1 || bad "Profiles1.Lock before the pad comes"
    lpadt="$(date +%s)"
    : > "$work/pad.cmd"
    : > "$work/pad.log"
    python3 "$pdir/vm-input-probe.py" pad 3600 --commands "$work/pad.cmd" > "$work/pad.log" 2>&1 &
    lpad=$!
    until grep -qE '^pad (id|not listed)' "$work/pad.log" || [ "$n" -ge 15 ]; do sleep 1; n=$((n + 1)); done
    grep -q '^pad id ' "$work/pad.log" || { bad "the held pad is not in Input1's device list ($(head -2 "$work/pad.log" | tr '\n' ' '))"; return 1; }
}
# Ruya Input knows the profile a moment after Profiles1 does, and refuses the join until then.
seat_pad() {
    local n=0
    [ -n "$lpad" ] || return 0
    until as_shell busctl --system call "$insvc" "$inpath" "$insvc" ListPlayers 2>/dev/null | grep -F "\"profile\" s \"$lprof\"" > /dev/null; do
        [ "$n" -lt 15 ] || { bad "Ruya Input has no seat for $lprof 15 s after the sign-in"; return 1; }
        sleep 1; n=$((n + 1))
    done
    echo "join $lprof" >> "$work/pad.cmd"
}
prompt_absent() {
    local id
    [ -n "$lpad" ] || return 0
    id="$(sed -n 's/^pad id //p' "$work/pad.log")"
    if journalctl -b --since "@$lpadt" -u ruya-inputd.service -o cat --no-pager 2>/dev/null | grep -xF "ruya-inputd: navigator $id" > /dev/null; then
        bad "the shell asks Who's playing? for the held pad: the prompt pauses the game"; return 1
    fi
    ok "no Who's playing? is open over the start"
}
# --- hold_pad end

# stop_app: Session1.Stop of the running instance (linst).
stop_app() {
    case "$(as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" Stop s "$linst")" in
        's "ok"') ok "Stop answered ok" ;;
        *) bad "Stop of $linst" ;;
    esac
}

# stop_wait <app id> <n> [<what>]: Session1.Stop of the running instance, then the n-th AppExited of the app (the
# instance is gone, so Play1.Remove is not met by the running guard, RUY-1265). Returns expect_exit's status.
stop_wait() {
    stop_app
    expect_exit "$1" "$2" 60 '*quit' "${3:-Stop ends $1}"
}

# expect_exit <app id> <n> <seconds> <pattern> <what>: the n-th AppExited of the app comes within
# <seconds> and its "<exit code> <reason>" matches the glob <pattern>.
expect_exit() {
    local line rest
    line="$(wait_signal AppExited "$1" "$2" "$3")" || { bad "$5: no AppExited within $3 s"; return 1; }
    linst=""
    rest="${line#* }"
    case "$rest" in
        $4) ok "$5: AppExited $rest" ;;
        *) bad "$5: AppExited '$rest', want '$4'"; return 1 ;;
    esac
}

# kv <file> <key>: the value of "<key>=<value>" in a text file (a save, check.txt); empty when none.
# CR is dropped: a Windows program writes its text files with CR LF (check.exe's check.txt, RUY-999).
kv() { sed -n "s/^$2=//p" "$1" 2>/dev/null | tr -d '\r' | head -1; }

# save_data <slot folder>: the file with the bytes of a slot's last save, whose number slot.json has (api/saves/).
save_data() { python3 -I -c 'import json, sys; print("%s/data-%d" % (sys.argv[1], json.load(open(sys.argv[1] + "/slot.json"))["current"]["n"]))' "$1" 2>/dev/null; }

# wait_save <slot folder> <key> <value> <seconds>: as wait_kv, for the last save of a slot.
wait_save() {
    local i=0
    while [ "$i" -lt "$4" ]; do   # vmt-wait: RUY-2050 a counted poll
        [ "$(kv "$(save_data "$1")" "$2")" = "$3" ] && return 0
        sleep 1; i=$((i + 1))
    done
    return 1
}

# wait_kv <file> <key> <value> <seconds>
wait_kv() {
    local i=0
    while [ "$i" -lt "$4" ]; do   # vmt-wait: RUY-2050 a counted poll
        [ "$(kv "$1" "$2")" = "$3" ] && return 0
        sleep 1; i=$((i + 1))
    done
    return 1
}

# Spike Q4: a 32-bit program in a sandbox without multiarch is killed with SIGSYS by Flatpak's seccomp
# filter; the journal would show the signal or the audit record (sig=31).
sigsys_checks() {
    local hits
    hits="$(journalctl --since "$since" -o cat 2>/dev/null | grep -aE 'SIGSYS|signal=SYS|status=31/SYS|sig=31 ' | head -3)"
    [ -z "$hits" ] && ok "no SIGSYS (seccomp kill) in the journal during the check" || bad "SIGSYS in the journal: $hits"
}

# launch: the native sample as a profile.
launch_checks() {
    local app="play.$appid" user="ruya-$lprof" data slot got
    data="/var/home/$user/.var/app/$app/data"
    slot="$data/saves/main/slot1"
    rm -rf "/var/home/$user/.var/app/$app"
    flatpak override --system --env=SDL_VIDEODRIVER=dummy --env=SDL_AUDIODRIVER=dummy "$app" && lover="$app"
    start_monitor
    echo "--- first launch: a new game"
    start_app "$app" 1 || return
    wait_save "$slot" plays 1 60 && ok "the save exists: $slot (plays=1)" || bad "no save with plays=1 within 60 s"
    [ "$(stat -c %U "$slot" 2>/dev/null)" = "$user" ] && ok "the save belongs to $user" || bad "owner of the save: $(stat -c %U "$slot" 2>&1)"
    stop_wait "$app" 1 "Stop ends the game" || return
    got="$(launcher_state "$data/.ruya-play/state.json")"
    case "$got" in *" runner=none") ok "the launcher wrote its status file for a native game ($got)" ;; *) bad "the launcher's status file: $got" ;; esac
    echo "--- second launch: it loads the save"
    start_app "$app" 2 || return
    wait_save "$slot" plays 2 60 && ok "plays=2: the first save was loaded and counted on" || bad "plays is $(kv "$(save_data "$slot")" plays), not 2"
    stop_wait "$app" 2 "the second Stop ends the game" || return
    avc_checks
    sigsys_checks
}

# launch_windows_rollback <app> <check.txt> <game tree> <data> <next build> <runner> (RUY-1247): after the
# update to build <next> has launched (launch 3), Play1 rolls back to the first build: the next launch
# (4) is the first build's (its check.ini, edition=1) on the game tree and the prefix it already had; then
# build <next> installs again over it and launches (5). Returns 1 when a step the rest needs failed.
launch_windows_rollback() {
    local app="$1" report="$2" game="$3" data="$4" next="$5" runner="$6" first out st jst job want got
    first=$((next - 1))
    echo "--- a rollback to build $first, then build $next again"
    out="$(call GetPrevious s "$app")"
    [ "$(echo "$out" | parse status) $(echo "$out" | parse nth 2)" = "ok $first" ] && ok "GetPrevious names build $first" || { bad "GetPrevious after the update: $out"; return 1; }
    read -r st jst job <<< "$(rollback_wait "$app")"
    [ "$st $jst" = "ok ok" ] && ok "Rollback finishes ok" || { bad "Rollback: $st $jst"; return 1; }
    [ "$(build_in "/var/lib/flatpak/app/$app/current/active/files/play.json")" = "$first" ] && ok "the deployment is build $first again" || bad "the deployed build after the rollback: $(build_in "/var/lib/flatpak/app/$app/current/active/files/play.json")"
    start_app "$app" 4 || return 1
    expect_exit "$app" 4 300 '0 quit' "check.exe ends by itself after the rollback" || return 1
    [ "$(kv "$report" edition)" = 1 ] && ok "edition=1: the rolled-back build's check.ini replaced build $next's" || bad "check.txt says edition=$(kv "$report" edition) after the rollback, want 1"
    [ "$(kv "$report" beside)" = 4 ] && [ "$(kv "$game/Program/beside.txt" launches)" = 4 ] && ok "beside.txt survived the rollback (launches=4): the game tree is the profile's own" \
        || bad "beside.txt after the rollback: check.txt says beside=$(kv "$report" beside), the file says launches=$(kv "$game/Program/beside.txt" launches)"
    [ "$(kv "$report" launches)" = 4 ] && ok "the save in the prefix survived the rollback (launches=4)" || bad "launches is $(kv "$report" launches) after the rollback, not 4"
    want="epoch=1 setup_done=first-run runner=system/$runner game=$first"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the status file records the first build's tree again: $got" || bad "the launcher's status file after the rollback says '$got', want '$want'"
    [ ! -e "$data/.ruya-play/game.new" ] && ok "no rebuild is left half-done after the rollback (no game.new)" || bad "$data/.ruya-play/game.new is still there after the rollback"
    # The package of build <next> is still in incoming/: above the rolled-back build, it is an update again.
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $next installs again over the rolled-back one" || { bad "build $next after the rollback: $got"; return 1; }
    start_app "$app" 5 || return 1
    expect_exit "$app" 5 300 '0 quit' "check.exe ends by itself after the second update" || return 1
    [ "$(kv "$report" edition)" = 2 ] && ok "edition=2 again: build $next's check.ini" || bad "check.txt says edition=$(kv "$report" edition) after the second update, want 2"
    [ "$(kv "$report" beside)" = 5 ] && [ "$(kv "$game/Program/beside.txt" launches)" = 5 ] && [ "$(kv "$report" launches)" = 5 ] && ok "beside.txt and the prefix save kept counting (launches=5)" \
        || bad "after the second update: beside=$(kv "$report" beside), beside.txt launches=$(kv "$game/Program/beside.txt" launches), launches=$(kv "$report" launches), want 5"
    want="epoch=1 setup_done=first-run runner=system/$runner game=$next"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the status file records build $next's tree again: $got" || bad "the launcher's status file after the second update says '$got', want '$want'"
}

# launch_windows_cut <app> <n> <data> <status> (RUY-2350): launch <n> of <app>, whose last launch left the save at <n>-1
# and the status file at <status>, from the state a cut leaves after a rebuild from epoch 0 removed the old prefix: the
# save is in proton-epoch-0-backup/ only, the status file says backup_of 0, there is no prefix.
launch_windows_cut() {
    local app="$1" n="$2" data="$3" want="$4" save="drive_c/users/steamuser/Documents/Hello Play" got backup pfx last
    backup="$data/.ruya-play/proton-epoch-0-backup"; pfx="$data/proton/pfx"; last=$((n - 1))
    echo "--- a prefix rebuild that was cut short: the save is in the backup, the prefix is gone"
    [ "$(kv "$pfx/$save/check.txt" launches)" = "$last" ] || { bad "the save before the cut says launches=$(kv "$pfx/$save/check.txt" launches), want $last"; return 1; }
    { mkdir -p "$backup/${save%/*}" && mv "$pfx/$save" "$backup/$save" && chown -R --reference="$data" "$backup" && rm -rf "$pfx" \
        && python3 - "$data/.ruya-play/state.json" <<'PY'
import json, sys
with open(sys.argv[1], "r+", encoding="utf-8") as f:
    state = json.load(f)
    state.update(epoch=0, backup_of=0)
    f.seek(0)
    json.dump(state, f)
    f.truncate()
PY
    } || { bad "the state of a cut rebuild could not be made in $data"; return 1; }
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "epoch=0 ${want#* } backup_of=0" ] && [ ! -e "$pfx" ] && ok "the rebuild is pending: $got, no prefix" || { bad "the planted status file says '$got'"; return 1; }
    start_app "$app" "$n" || return 1
    # The prefix is made again: as long as the first launch may take.
    expect_exit "$app" "$n" 600 '0 quit' "check.exe ends by itself after the cut" || return 1
    [ "$(kv "$pfx/$save/check.txt" launches)" = "$n" ] && ok "the save is back in the new prefix (launches=$n)" || bad "launches is $(kv "$pfx/$save/check.txt" launches) after the cut rebuild, not $n: the save is lost"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the rebuild is done: $got" || bad "the status file after the cut rebuild says '$got', want '$want'"
    [ "$(kv "$backup/$save/check.txt" launches)" = "$last" ] && ok "the backup stays (launches=$last)" || bad "the backup is gone or changed: launches=$(kv "$backup/$save/check.txt" launches)"
}

# stop_half <app> <n> <data> <prefix> (RUY-2351): start <n> of <app>, whose prefix is not there, stopped as soon as the
# runner makes it: the prefix is there, and the status file says that it is being made and has no epoch.
stop_half() {
    local app="$1" n="$2" data="$3" pfx="$4" got
    [ ! -e "$pfx" ] || { bad "$pfx is there before the start"; return 1; }
    start_app "$app" "$n" || return 1
    up_within 300 test -d "$pfx/drive_c" || { bad "no $pfx/drive_c within 300 s"; return 1; }
    stop_wait "$app" "$n" "a Stop while the prefix is filled" || return 1
    got="$(launcher_state "$data/.ruya-play/state.json")"
    case "$got" in
        "epoch=none "*" making=${pfx#"$data/"}") ok "the half made prefix is not recorded: $got" ;;
        *) bad "after the Stop the status file says '$got', want no epoch and the prefix in the making (or the Stop came after the prefix was complete)"; return 1 ;;
    esac
}

# first_program <since>: how long the launcher's first program in a new prefix took, as its journal says; fails without it.
first_program() {
    local line
    line="$(journalctl --since "$1" -o cat 2>/dev/null | grep -aF 'ruya-play-launch: the prefix is complete; ' | tail -1)"
    [ -n "$line" ] && echo "${line##* took }"
}

# registry_flush <since>: how long the launcher's flush of the registry took at the end of a game since then (RUY-2375), as
# its journal says; fails without it.
registry_flush() {
    local line
    line="$(journalctl --since "$1" -o cat 2>/dev/null | grep -aF 'ruya-play-launch: the registry is on disk; ' | tail -1)"
    [ -n "$line" ] && echo "${line##* took }"
}

# folder_record <state.json> <folder>: the launcher's record of a prefix folder that is not the last launch's (RUY-2375), as
# "epoch=<n> setup_done=<ids>"; "none" without one.
folder_record() {
    python3 - "$1" "$2" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    r = json.load(f).get("other_folders", {}).get(sys.argv[2])
print("none" if r is None else "epoch=%s setup_done=%s" % (r.get("epoch"), ",".join(r.get("setup_done", []))))
PY
}

# launch_windows_half <app> <n> <data> <status> (RUY-2351): launches <n> and <n>+1 of <app> on GE-Proton, after its prefix
# was deleted: the first is stopped while Proton fills the new one, the second makes it again and leaves <status>.
launch_windows_half() {
    local app="$1" n="$2" data="$3" want="$4" got t
    echo "--- a Stop while GE-Proton fills a new prefix"
    rm -rf "$data/proton"
    stop_half "$app" "$n" "$data" "$data/proton/pfx" || return 1
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    start_app "$app" "$((n + 1))" || return 1
    expect_exit "$app" "$((n + 1))" 600 '0 quit' "check.exe ends by itself in the prefix that was made again" || return 1
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the prefix is recorded: $got" || bad "the status file after the second start says '$got', want '$want'"
    got="$(first_program "$t")" && ok "Proton's extra start took $got" || bad "the journal does not say how long the first program took"
}

# pad_helper: is there a winedevice.exe that catches SIGTERM (signal 15, bit 14 of SigCgt), the process that outlives
# a stopped game (RUY-2273)?
pad_helper() {
    local s
    for s in /proc/[0-9]*/status; do
        [ "$(sed -n 's/^Name:[[:space:]]*//p' "$s" 2>/dev/null)" = winedevice.exe ] || continue
        [ $((0x$(sed -n 's/^SigCgt:.*\(....\)$/\1/p' "$s" 2>/dev/null) & 0x4000)) -ne 0 ] && return 0
    done
    return 1
}

# up_within <seconds> <command...>: the command is true by then.
up_within() {
    local end=$((SECONDS + $1))
    shift
    until "$@"; do
        [ "$SECONDS" -lt "$end" ] || return 1
        sleep 1
    done
}

# told_lines <since>: what the launcher told of a game's stderr since then (RUY-2272).
told_lines() { journalctl --since "$1" -o cat 2>/dev/null | grep -aF 'ruya-play-launch: | '; }

# pad_env_checks <pid>: a game's process has what every launch sets for its pad (RUY-2338; ruya-session's console_env).
# It does not prove that console_env sets the Proton one: the launcher sets that again for a .play (a unit test covers it).
sysproc=/proc
pad_env_checks() {
    local env want got
    env="$(tr '\0' '\n' < "$sysproc/$1/environ" 2>/dev/null)"
    for want in PROTON_DISABLE_HIDRAW=1 SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0; do
        got="$(echo "$env" | grep "^${want%%=*}=")"
        [ "$got" = "$want" ] && ok "the game has $want" || bad "the game has '${got:-no ${want%%=*}}', want $want"
    done
}

# winebus_value <system.reg> <name>: a value of the WineBus key as Wine writes it (dword:00000001). CurrentControlSet is a
# link to ControlSet001, and the letter case is that of whoever made the key.
winebus_value() {
    awk -v name="\"$2\"=" '
        /^\[/ { inside = (tolower($0) ~ /^\[system\\\\(currentcontrolset|controlset001)\\\\services\\\\winebus\]/) }
        inside && index(tolower($0), tolower(name)) == 1 { print substr($0, length(name) + 1); exit }' "$1" 2>/dev/null
}

# watch_installers <file> <seconds>: the Wine processes that ask to install Mono or Gecko (RUY-2417: their window waits
# for a click nobody gives), as seen once a second; the plain Wine step wants none.
watch_installers() {
    local end=$((SECONDS + $2))
    while [ "$SECONDS" -lt "$end" ]; do
        pgrep -af 'appwiz\.cpl install_' >> "$1"
        sleep 1
    done
}

# launch_windows_wine <app> <package> <n> <build> <data> (RUY-2338): launches <n> and <n>+1 of <app>, <package> as build
# <build> on the OS's plain Wine; the first is stopped while Wine fills the prefix (RUY-2351). This Wine knows no variable
# for hidraw: the launcher sets the registry value when it makes the prefix.
launch_windows_wine() {
    local app="$1" n="$3" build="$4" data="$5" got t proton save
    # What the change of the runner must leave alone (RUY-2375).
    save="$data/proton/pfx/drive_c/users/steamuser/Documents/Hello Play/check.txt"
    proton="$(sha256sum < "$save")"
    echo "--- plain Wine: the new prefix is kept off hidraw"
    patch_manifest "$2" "$work/launchwindows-wine.play.zip" "{\"build\": $build, \"components\": [{\"id\": \"wine\", \"type\": \"wine\", \"source\": \"system\", \"min\": \"11.0\"}], \"run\": {\"runner\": \"wine\", \"component\": \"wine\"}}" \
        || { bad "no copy of the sample for Wine"; return 1; }
    install -m 0600 "$work/launchwindows-wine.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $build, which runs on Wine, installs" || { bad "build $build: $got"; return 1; }
    : > "$work/wine-asked"
    watch_installers "$work/wine-asked" 900 &
    lwatch=$!
    stop_half "$app" "$n" "$data" "$data/prefix" || return 1
    n=$((n + 1))
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    start_app "$app" "$n" || return 1
    local ended=0
    expect_exit "$app" "$n" 600 '0 quit' "check.exe ends by itself on Wine" || ended=1
    kill "$lwatch" 2>/dev/null; lwatch=""
    [ ! -s "$work/wine-asked" ] && ok "Wine asked for no Mono and no Gecko" \
        || bad "Wine asked to install: $(head -1 "$work/wine-asked")"
    [ "$ended" = 0 ] || return 1
    got="$(first_program "$t")" && ok "Wine filled the prefix within $got" || bad "the journal does not say how long the first program took"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    case "$got" in *" runner=system/wine/"*) ok "the launcher's status file: $got" ;; *) bad "the launcher's status file says '$got', want the runner system/wine" ;; esac
    got="$(winebus_value "$data/prefix/system.reg" DisableHidraw)"
    [ "$got" = dword:00000001 ] && ok "the prefix has WineBus DisableHidraw=1" \
        || bad "WineBus DisableHidraw is '${got:-not there}' in $data/prefix/system.reg"
    [ "$(sha256sum < "$save")" = "$proton" ] && ok "the save in GE-Proton's prefix is as it was" || bad "the change to Wine changed the save in GE-Proton's prefix"
    got="$(folder_record "$data/.ruya-play/state.json" proton/pfx)"
    [ "$got" = "epoch=1 setup_done=first-run" ] && ok "GE-Proton's prefix keeps its record: $got" || bad "the record of GE-Proton's prefix is '$got'"
}

# launch_windows_ends <app> <package> <n> <since>: how a Windows game ends, launches <n> to <n>+2 of <app>, made from
# <package> (installed now). First the game that dies while it loads (RUY-2272; <since>: the first launch of this mode),
# then the Stop of one that runs (RUY-2273). Returns 1 when a step the rest needs failed.
launch_windows_ends() {
    local app="$1" pkg="$2" n="$3" since="$4" build got t0 took t
    echo "--- a game that dies while it loads says why"
    [ -z "$(told_lines "$since")" ] && ok "the journal has nothing of the games that ended normally" || bad "the journal has lines of a normal game: $(told_lines "$since" | head -2)"
    build="$(bump_build "$pkg" "$work/launchwindows-nodll.play.zip" Program/check.exe WS2_32.dll NOSUCH.dll)" || { bad "bump_build: no copy of check.exe that needs NOSUCH.dll"; return 1; }
    install -m 0600 "$work/launchwindows-nodll.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $build, whose check.exe needs NOSUCH.dll, installs" || { bad "build $build: $got"; return 1; }
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    start_app "$app" "$n" || return 1
    expect_exit "$app" "$n" 300 '[1-9]* crashed' "a game without its DLL ends with an error" || return 1
    got="$(told_lines "$t")"
    case "$got" in *NOSUCH.dll*) ok "the journal names the DLL: $(echo "$got" | grep -aF NOSUCH.dll | head -1)" ;; *) bad "the journal does not name NOSUCH.dll: ${got:-no line of the game}" ;; esac
    case "$got" in *"ruya-$lprof"*) bad "a line has a path of the player's home: $got" ;; *) ok "no path of the player's home is in the lines" ;; esac
    echo "--- Stop ends a running game at once"
    build=$((build + 1))
    patch_manifest "$pkg" "$work/launchwindows-runs.play.zip" "{\"build\": $build, \"run\": {\"command\": [\"\${game}/Program/hello.exe\"], \"env\": {\"PROTON_DISABLE_HIDRAW\": \"0\", \"PROTON_STEAMINPUT_FALLBACK\": \"1\"}}}" || { bad "no copy of the sample that runs hello.exe"; return 1; }
    install -m 0600 "$work/launchwindows-runs.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $build, which runs hello.exe, installs" || { bad "build $build: $got"; return 1; }
    n=$((n + 1))
    start_app "$app" "$n" || return 1
    up_within 300 pgrep -x hello.exe >/dev/null && ok "hello.exe runs" || { bad "no hello.exe within 300 s"; return 1; }
    pad_env_checks "$(pgrep -x hello.exe | head -1)"
    up_within 30 pad_helper && ok "Wine's pad helper runs and catches SIGTERM" || echo "NOTE: no winedevice.exe that catches SIGTERM: this Stop does not show that the helper is ended"
    t0="$(date +%s)"
    stop_wait "$app" "$n" "Stop ends the running game" || return 1
    took=$(($(date +%s) - t0))
    [ "$took" -le 10 ] && ok "it was over within $took s" || bad "it took $took s: something of the game outlived it (systemd's stop timeout is 30 s)"
    n=$((n + 1))
    start_app "$app" "$n" || return 1
    stop_wait "$app" "$n" "a start right after the Stop works, and ends"
}

# launch-windows: the Windows sample, offline, with a 32-bit command-line program.
launch_windows_checks() {
    local app="play.$appid" user="ruya-$lprof" data report runner perms want got ref game module next
    data="/var/home/$user/.var/app/$app/data"
    # ${prefix} of a Proton runner is <data>/proton/pfx (05 section 6.2.1); check.exe saves in Documents.
    report="$data/proton/pfx/drive_c/users/steamuser/Documents/Hello Play/check.txt"
    # ${game}, the profile's game tree of run.writable (ADR-040, RUY-1019); check.exe runs from Program/.
    game="$data/.ruya-play/game"
    echo "--- the platform and the sandbox"
    runner="$(system_runner /usr/lib/ruyaos/play/runners)" && ok "the image ships the GE-Proton runner $runner" \
        || { bad "no proton-ge runner.json under /usr/lib/ruyaos/play/runners"; return; }
    [ -x /usr/lib/ruyaos/play/launcher/bin/ruya-play-launch ] && ok "the launcher is in the image" || bad "no /usr/lib/ruyaos/play/launcher/bin/ruya-play-launch"
    module_check ruya_play_runners
    runner_lib_checks "$app" "$(system_runner_dir /usr/lib/ruyaos/play/runners)"
    ref="$(compat_i386 "$app")" && ok "the 32-bit loader is installed for $app: $ref" \
        || bad "$app's runtime has no 32-bit loader: ${ref:-no runtime} (Compat.i386) is not installed"
    perms="$(flatpak info --system --show-permissions "$app" 2>&1 | perm_lines)"
    echo "$perms" | grep -qx '\[Context\] features=multiarch' && ok "$app may run 32-bit code (features=multiarch)" || bad "$app has no multiarch permission: $perms"
    echo "$perms" | grep -q 'shared=network' && bad "$app has the network permission" || ok "$app has no network permission"
    rm -rf "/var/home/$user/.var/app/$app"
    hold_pad                        # before the sign-in, as a player's pad is
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return; }
    seat_pad
    start_monitor
    echo "--- offline"
    # The flag first: if `on` stops half-way, the cleanup still puts back what it took.
    lrouted=1
    offline on "$work" || { bad "the default routes could not be taken away"; return; }
    ip route get 1.1.1.1 >/dev/null 2>&1 && bad "the guest still has a route to the internet" || ok "the guest has no route to the internet"
    # RUY-1039: a "physical" pad is held (hold_pad), so the shell's route makes the virtual pad when the game starts; a
    # background watcher looks for the winebus winedevice holding that pad's event node while the game runs.
    if [ -n "$lpad" ]; then
        watch_winebus "$work/winebus.txt" 600 &
        lwatch=$!
    fi
    echo "--- first launch: a new prefix, the setup step, check.exe"
    # The game has no window for SetRoute: ask for the virtual pad as the shell does. A refusal is a FAIL line;
    # the launch goes on (its winebus check then says what is missing).
    lsince="$(date '+%Y-%m-%d %H:%M:%S')"
    prepare_pads "$app"
    prompt_absent
    start_app "$app" 1 || return
    # The first launch makes the prefix (GE-Proton) and runs the setup step: minutes in a VM.
    expect_exit "$app" 1 600 '0 quit' "check.exe ends by itself" || return
    got="$(registry_flush "$lsince")" && ok "the flush of the registry at its end took $got" || bad "the journal does not say that the registry was flushed at the end of the game"
    if [ -n "$lwatch" ]; then
        # The game ended by itself: the watcher either found the pad in a winebus process, or never will.
        kill "$lwatch" 2>/dev/null; lwatch=""
        got="$(cat "$work/winebus.txt" 2>/dev/null)"
        if [ -n "$got" ]; then
            ok "the winebus winedevice (pid ${got% *}) holds the virtual pad's ${got#* }"
        else
            bad "no winebus winedevice held a virtual pad's /dev/input/event* during the launch (held by $(paste -sd, "$work/winebus.txt.others" 2>/dev/null | grep . || echo nobody); $(cat "$work/pad.log" 2>&1 | head -2 | tr '\n' ' '))"
            pad_diagnostics "$lsince"
        fi
    fi
    if [ ! -f "$report" ]; then
        bad "no $report; check.txt is at: $(find "$data" -name check.txt 2>/dev/null | head -3)"
        return
    fi
    for want in launches=1 pointer_bits=32 wow64=1 network=closed; do
        [ "$(kv "$report" "${want%%=*}")" = "${want#*=}" ] && ok "check.txt says $want" || bad "check.txt says ${want%%=*}=$(kv "$report" "${want%%=*}"), want $want"
    done
    # The game tree: check.exe runs from it, finds its folder there and writes beside itself.
    module="$(module_path "$report")"
    case "$module" in
        */.var/app/"$app"/data/.ruya-play/game/Program/check.exe) ok "GetModuleFileNameW gives the program in \${game}: $module" ;;
        *) bad "check.exe's module path is '$(kv "$report" module)' (${module:-not on Z:}), not \${game}/Program/check.exe" ;;
    esac
    [ "$(kv "$report" edition)" = 1 ] && ok "check.exe read check.ini beside its program (edition=1)" || bad "check.txt says edition=$(kv "$report" edition), want 1 (check.ini beside the program)"
    [ "$(kv "$report" beside)" = 1 ] && [ "$(kv "$game/Program/beside.txt" launches)" = 1 ] && ok "check.exe wrote beside.txt next to itself, in \${game}/Program (launches=1)" \
        || bad "beside.txt: check.txt says beside=$(kv "$report" beside), $game/Program/beside.txt says launches=$(kv "$game/Program/beside.txt" launches)"
    want="epoch=1 setup_done=first-run runner=system/$runner game=1"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the launcher's status file: $got" || bad "the launcher's status file says '$got', want '$want'"
    echo "--- second launch: the save in the prefix survives"
    start_app "$app" 2 || return
    expect_exit "$app" 2 300 '0 quit' "check.exe ends by itself again" || return
    [ "$(kv "$report" launches)" = 2 ] && ok "launches=2: the save in the prefix survived the relaunch" || bad "launches is $(kv "$report" launches), not 2"
    [ "$(kv "$report" network)" = closed ] && ok "the second launch had no network either" || bad "the second launch reached the network"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the status file is the same after the relaunch (the setup step ran once)" || bad "the launcher's status file after the relaunch says '$got'"
    [ "$(kv "$game/Program/beside.txt" launches)" = 2 ] && [ "$(kv "$report" beside)" = 2 ] && ok "beside.txt survived the relaunch (launches=2)" || bad "beside.txt after the relaunch says launches=$(kv "$game/Program/beside.txt" launches)"
    echo "--- an update: the next build, its check.ini changed"
    next="$(bump_build "$lzip" "$work/launchwindows-next.play.zip" Program/check.ini 'edition=2')" || { bad "bump_build: no next build of $lzip"; return; }
    install -m 0600 "$work/launchwindows-next.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $next installs over the first (developer mode)" || { bad "the update to build $next: $got"; return; }
    start_app "$app" 3 || return
    expect_exit "$app" 3 300 '0 quit' "check.exe ends by itself after the update" || return
    [ "$(kv "$report" edition)" = 2 ] && ok "edition=2: the check.ini the game never changed was replaced by build $next's" || bad "check.txt says edition=$(kv "$report" edition) after the update, want 2"
    [ "$(kv "$report" beside)" = 3 ] && [ "$(kv "$game/Program/beside.txt" launches)" = 3 ] && ok "beside.txt survived the update (launches=3): what the game wrote is kept" \
        || bad "beside.txt after the update: check.txt says beside=$(kv "$report" beside), the file says launches=$(kv "$game/Program/beside.txt" launches)"
    [ "$(kv "$report" launches)" = 3 ] && ok "the save in the prefix survived the update (launches=3)" || bad "launches is $(kv "$report" launches) after the update, not 3"
    want="epoch=1 setup_done=first-run runner=system/$runner game=$next"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$want" ] && ok "the status file records the new build's tree: $got" || bad "the launcher's status file after the update says '$got', want '$want'"
    [ ! -e "$data/.ruya-play/game.new" ] && ok "no rebuild is left half-done (no game.new)" || bad "$data/.ruya-play/game.new is still there after the update"
    launch_windows_rollback "$app" "$report" "$game" "$data" "$next" "$runner" || return
    offline off "$work" && lrouted=0 || bad "the default routes could not be restored"
    launch_windows_cut "$app" 6 "$data" "$want" || return
    launch_windows_half "$app" 7 "$data" "$want" || return
    launch_windows_ends "$app" "$work/launchwindows-next.play.zip" 9 "$lsince" || return
    # launch_windows_ends made launches 9 to 11 and the two builds after <next>.
    launch_windows_wine "$app" "$work/launchwindows-next.play.zip" 12 "$((next + 3))" "$data" || return
    avc_checks
    sigsys_checks
}

# --- registry-cut, registry-after (RUY-2375): the power goes soon after a Windows game has ended ---------------
vendor="${PLAY_VENDOR:-/sys/class/dmi/id/sys_vendor}"
sysrq="${PLAY_SYSRQ:-/proc/sysrq-trigger}"
boot_id="${PLAY_BOOT_ID:-/proc/sys/kernel/random/boot_id}"
# The notes of the first half: the boot, the app and the profile, what the cleanup undoes, the registry's hashes.
rcnotes="$work/registry-cut"

# registry_cut_allowed: only the QEMU VM is powered off.
registry_cut_allowed() {
    local maker
    maker="$(cat "$vendor" 2>/dev/null)"
    [ "$maker" = QEMU ] || { echo "PLAY CHECK NOT RUN: 'registry-cut' powers the machine off, and this one is not the QEMU VM (its vendor is '$maker')"; return 1; }
}

registry_cut_checks() {
    local app="play.$appid" user="ruya-$lprof" data pfx t got
    data="/var/home/$user/.var/app/$app/data"; pfx="$data/proton/pfx"
    rm -rf "/var/home/$user/.var/app/$app" "$rcnotes"
    mkdir -p "$rcnotes"
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return 1; }
    start_monitor
    echo "--- a Windows game ends twice; then the power goes"
    start_app "$app" 1 || return 1
    expect_exit "$app" 1 600 '0 quit' "check.exe ends by itself" || return 1
    # Everything so far: from here on only the launcher's own flush may keep the registry.
    sync
    touch "$rcnotes/start"
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    start_app "$app" 2 || return 1
    expect_exit "$app" 2 300 '0 quit' "check.exe ends by itself again" || return 1
    got="$(registry_flush "$t")" && ok "the flush took $got" || bad "the journal does not say that the registry was flushed"
    [ "$pfx/system.reg" -nt "$rcnotes/start" ] || [ "$pfx/user.reg" -nt "$rcnotes/start" ] || { bad "the second run wrote no registry: a cut now proves nothing"; return 1; }
    sha256sum "$pfx/system.reg" "$pfx/user.reg" > "$rcnotes/registry" || { bad "no registry in $pfx"; return 1; }
    cat "$boot_id" > "$rcnotes/boot"
    printf 'appid=%s\nlprof=%s\nladmin=%s\nlcreated=%s\nbefore_dev=%s\n' "$appid" "$lprof" "$ladmin" "$lcreated" "$before_dev" > "$rcnotes/run"
    # The notes alone, never a plain sync.
    sync "$rcnotes/registry" "$rcnotes/boot" "$rcnotes/run" "$rcnotes"
}

registry_after_checks() {
    local app="play.$appid" user="ruya-$lprof" data pfx got before
    data="/var/home/$user/.var/app/$app/data"; pfx="$data/proton/pfx"
    [ "$(cat "$rcnotes/boot")" != "$(cat "$boot_id")" ] && ok "the machine was off" || { bad "it is still the same boot"; return 1; }
    for got in system.reg user.reg; do
        [ -s "$pfx/$got" ] && ok "$got is not empty" || bad "$got is empty or gone"
    done
    sha256sum --status -c "$rcnotes/registry" && ok "the registry is what the game's end left" || bad "the registry is not the one before the cut"
    before="$(launcher_state "$data/.ruya-play/state.json")"
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return 1; }
    start_monitor
    start_app "$app" 1 || return 1
    expect_exit "$app" 1 300 '0 quit' "check.exe ends by itself after the cut" || return 1
    got="$(kv "$pfx/drive_c/users/steamuser/Documents/Hello Play/check.txt" launches)"
    [ "$got" = 3 ] && ok "the save counts on (launches=3)" || bad "launches is '$got' after the cut, not 3"
    got="$(launcher_state "$data/.ruya-play/state.json")"
    [ "$got" = "$before" ] && ok "the prefix was not made again: $got" || bad "the status file says '$got', before the start '$before'"
}

# launch_run <id part> <package function> <checks function>: install the sample under its own id, with
# the package function (with_id or windows_pkg), then run the checks as a profile.
launch_run() {
    local part="$1" build="$2" checks="$3" got
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" "$part")" || { bad "no $part id for $appid"; return 1; }
    lzip="$work/$part.play.zip"
    "$build" "$zip" "$lzip" "$appid" || { bad "$build: no copy of the sample with the id $appid"; return 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/$part.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample installs (developer mode)" || { bad "the sample: $got"; return 1; }
    launch_profile || return 1
    "$checks"
}

# --- exit-codes, exit-codes-windows (RUY-2022): the exit codes a package declares, ADR-060 amendment 1 ------
# exit_case <app id> <n> <seconds> <code> ok|crashed <what>: the n-th start of the app ends by itself with the exit status
# <code>. ok: a normal end, AppExited 0 "quit", and app-run's journal line of this start names the real code; crashed:
# AppExited <code> "crashed" and no such line.
exit_case() {
    local app="$1" n="$2" code="$4" want="$4 crashed" t line said=""
    line="$app ended with exit code $code, which its package declares a normal end"
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    [ "$5" = ok ] && want="0 quit"
    start_app "$app" "$n" || return 1
    expect_exit "$app" "$n" "$3" "$want" "$6" || return 1
    # --since counts whole seconds, so the start before this one may be in it: only this start's own code counts.
    journalctl --since "$t" -o cat 2>/dev/null | grep -F "$line" > /dev/null && said=yes
    case "$5:$said" in
        ok:yes) ok "the journal names the real code: $code" ;;
        ok:) bad "the journal does not say that $app ended with the declared exit code $code"; return 1 ;;
        crashed:) ok "exit code $code is not taken for a normal end" ;;
        *) bad "app-run took exit code $code for a normal end"; return 1 ;;
    esac
}

# exit_codes: the native sample, one start per code, then a failure of the launcher's own.
# setup_case <app> <n>: the n-th start, whose setup step fails: the launcher's code, then AppExited launch-failed.
setup_case() {
    local app="$1" n="$2" inst out
    start_app "$app" "$n" || return 1
    inst="$linst"
    expect_exit "$app" "$n" 60 "-1 launch-failed" "a setup step ends with 1" || return 1
    out="$(launch_failed_judge "$work/signals.log" "$app" "$inst" launch.setup_failed 2>&1)" \
        && ok "Session1 said LaunchFailed launch.setup_failed directly before AppExited launch-failed" \
        || { bad "after the failed setup step: $out"; return 1; }
}
exit_codes_checks() {
    local app="play.$appid" user="ruya-$lprof" data
    data="/var/home/$user/.var/app/$app/data"
    rm -rf "/var/home/$user/.var/app/$app"
    start_monitor
    echo "--- declared codes, then one that is not"
    end_with() { runuser -u "$user" -- sh -c 'mkdir -p "$1" && echo "$2" > "$1/exit-code"' sh "$data" "$1" || bad "cannot write $data/exit-code"; }
    end_with 42; exit_case "$app" 1 60 42 ok "the game ends with 42 (declared ok)" || return
    end_with 1; exit_case "$app" 2 60 1 ok "the game ends with 1 (declared ok)" || return
    end_with 4; exit_case "$app" 3 60 4 crashed "the game ends with 4 (not declared)" || return
    echo "--- a setup step that fails (ADR-060 amendment 2)"
    runuser -u "$user" -- sh -c 'echo 1 > "$1/setup-code"' sh "$data" || bad "cannot write $data/setup-code"
    setup_case "$app" 4 || return
    runuser -u "$user" -- rm -f "$data/setup-code"
    echo "--- the launcher cannot start the game"
    rm -f "$data/.ruya-play/state.json"
    runuser -u "$user" -- mkdir "$data/.ruya-play/state.json" || { bad "cannot make $data/.ruya-play/state.json a folder"; return; }
    exit_case "$app" 5 60 125 crashed "the launcher fails before the game" || return
    avc_checks
}

# exit_codes_windows: check.exe on GE-Proton ends with a declared code, then, its next build, with another.
exit_codes_windows_checks() {
    local app="play.$appid" next got
    rm -rf "/var/home/ruya-$lprof/.var/app/$app"
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return; }
    start_monitor
    # The first launch makes the prefix (GE-Proton) and runs the setup step: minutes in a VM.
    exit_case "$app" 1 600 42 ok "check.exe ends with 42 (declared ok)" || return
    next="$(bump_build "$lzip" "$work/exitcodeswindows-next.play.zip" Program/check.ini 'edition=2
exit=4
')" || { bad "bump_build: no next build of $lzip"; return; }
    install -m 0600 "$work/exitcodeswindows-next.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "build $next, whose check.exe ends with 4, installs" || { bad "the update to build $next: $got"; return; }
    exit_case "$app" 2 300 4 crashed "check.exe ends with 4 (not declared)" || return
    avc_checks
}

# --- running (RUY-1265): the running-app guard, 05 section 7.3 -------------------------------------------
# install_build <zip> <build>: a copy of the unsigned <zip> as build <build> (play.json only: play.files does
# not list it, so the game's files stay what they were), installed through incoming/; prints the job's status.
install_build() {
    patch_manifest "$1" "$work/build-$2.play.zip" "{\"build\": $2}" || { echo "no-copy"; return; }
    install -m 0600 "$work/build-$2.play.zip" "$state/incoming/vm-play-check-next.play.zip"
    install_wait "$state/incoming/vm-play-check-next.play.zip"
}

# installed_entry <id>: the app's entry in installed.json on one line, keys sorted ("none" without one).
installed_entry() {
    python3 -I - "$state/state/installed.json" "$1" <<'PY'
import json, sys
for e in json.load(open(sys.argv[1], encoding="utf-8"))["installed"]:
    if e["id"].lower() == sys.argv[2].lower():
        print(json.dumps(e, sort_keys=True))
        sys.exit(0)
print("none")
PY
}

# refused_running <what> <kind> <answer> <before>: the newest <kind> job ended app-running with app.running,
# and the deployed commit and the installed.json entry are still <before> ("<commit> <entry>").
refused_running() {
    local got
    got="$(last_job "$state/state/jobs" "$2")"
    [ "$got" = "app-running app.running" ] && ok "$1 of the running game finishes app-running (app.running)" || bad "$1 of the running game: '$3', state/jobs says '$got'"
    [ "$(deployed_commit "$appid") $(installed_entry "$appid")" = "$4" ] && ok "$1 changed nothing (Flatpak's commit, installed.json)" || bad "$1 of the running game changed the app or its record"
}

# recommit_while_running (RUY-1286): ruya-play restarts while the game runs and its recorded generation is old,
# so the start-up reconcile plans a re-commit: it is skipped with the log line that says why, and Flatpak's
# deployed commit and the installed.json entry stay as they were (generation 0 included, so the next start
# plans it again). Needs the game running and Session1 up (it runs: the guard asked it).
recommit_while_running() {
    local before t
    systemctl stop ruya-play.service
    generation "$state/state/installed.json" "$appid" 0 >/dev/null
    before="$(deployed_commit "$appid") $(installed_entry "$appid")"
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    play_service start || { bad "ruya-play.service did not start while the game runs"; return; }
    wait_play_log "$t" "^ruya-play: play.$appid not recommitted: it is running" 120 \
        && ok "the start-up re-commit of the running play.$appid is skipped, with the reason logged" \
        || bad "no 'not recommitted: it is running' line for play.$appid: $(journalctl -u ruya-play.service --since "$t" -o cat | grep "play.$appid" | tail -3)"
    journalctl -u ruya-play.service --since "$t" -o cat | grep -q "^ruya-play: recommitted play.$appid\$" \
        && bad "play.$appid was committed again while it ran"
    [ "$(deployed_commit "$appid") $(installed_entry "$appid")" = "$before" ] \
        && ok "the restart replaced nothing of the running game (Flatpak's commit, installed.json)" \
        || bad "the restart changed the running game's app or its record"
}

running_checks() {
    local app="play.$appid" files="/var/lib/flatpak/app/play.$appid/current/active/files" b1 before got st job t out
    b1="$(build_in "$files/play.json")"
    got="$(install_build "$work/running.play.zip" $((b1 + 1)))"
    [ "$got" = ok ] && ok "build $((b1 + 1)) installs over it (build $b1 is kept)" || { bad "the update before the launch: $got"; return; }
    launch_profile || return
    # Freeze answers not-allowed to a caller no profile is signed in for (RUY-1318), as launch-windows signs in.
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return; }
    flatpak override --system --env=SDL_VIDEODRIVER=dummy --env=SDL_AUDIODRIVER=dummy "$app" && lover="$app"
    start_monitor
    start_app "$app" 1 || return
    # What Flatpak itself knows of it (informative). A check never removes or updates a .play app outside Play1
    # (RUY-1001: the records would go stale), so Flatpak's own uninstall or update of a running instance is not tried.
    echo "INFO: flatpak ps of the running $app: $(flatpak ps --columns=instance,application 2>&1 | grep -F "$app" | head -1 | tr -s '[:space:]' ' ')"
    before="$(deployed_commit "$appid") $(installed_entry "$appid")"
    got="$(install_build "$work/running.play.zip" $((b1 + 2)))"
    refused_running "Install of build $((b1 + 2))" install "$got" "$before"
    read -r st got job <<< "$(remove_wait "$app")"
    refused_running "Remove" remove "$st $got" "$before"
    read -r st got job <<< "$(rollback_wait "$app")"
    refused_running "Rollback" rollback "$st $got" "$before"
    out="$(as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" Freeze s "$linst")"
    case "$out" in
        's "ok"') ok "Freeze answered ok" ;;
        *) bad "Freeze of $linst: $out" ;;
    esac
    read -r st got job <<< "$(remove_wait "$app")"
    refused_running "Remove of the frozen game" remove "$st $got" "$before"
    as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" Thaw s "$linst" >/dev/null
    recommit_while_running
    stop_wait "$app" 1 "Stop ends the game" || return
    # The next start finds it stopped: the re-commit that was skipped goes through.
    t="$(date '+%Y-%m-%d %H:%M:%S')"
    play_service restart
    wait_play_log "$t" "^ruya-play: recommitted play.$appid\$" 120 \
        && ok "after the game stopped, the next start commits play.$appid again" \
        || bad "play.$appid was not committed again after the game stopped: $(journalctl -u ruya-play.service --since "$t" -o cat | grep "play.$appid" | tail -3)"
    read -r st got job <<< "$(remove_wait "$app")"
    [ "$st $got" = "ok ok" ] && ok "Remove after the game stopped finishes ok" || { bad "Remove after the game stopped: $st $got"; return; }
}

# --- bundled (RUY-1248): which runner a launch uses, 05 section 6.2 -----------------------------------------
lsvc=org.ruyaos.Library1
lpath=/org/ruyaos/Library1
runners_dir=/usr/lib/ruyaos/play/runners

bundled_newest_pkg() { bundled_pkg "$1" "$2" "$3" newest 0 "$runners_dir"; }

# resolved <app> <choice> <want> <seconds>: Library1 ResolveRunner of the app for the choice, as `parse
# resolution` words it; asked again for up to <seconds> until it is <want> (the library reads Flatpak's
# installation after an install or an update, a moment later). Prints the last answer.
resolved() {
    local i=0 got
    while :; do
        got="$(as_shell busctl --system --json=short call "$lsvc" "$lpath" "$lsvc" ResolveRunner ss "flatpak:$1" "$2" | parse resolution)"
        { [ "$got" = "$3" ] || [ "$i" -ge "$4" ]; } && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; i=$((i + 1))
    done
    echo "$got"
}

# set_choice <app> <choice>: the signed-in profile's runner choice for the app (Library1 SetRunnerChoice); prints
# busctl's answer, `s "ok"`. It runs in a command substitution (a subshell), so the caller records the choice
# for the cleanup, which puts it back to package, before it calls this.
set_choice() {
    as_shell busctl --system call "$lsvc" "$lpath" "$lsvc" SetRunnerChoice sss "$lprof" "flatpak:$1" "$2"
}

# game_runs <marker>: how often the bundled `proton` script was started for the game (its first argument is
# waitforexitandrun; the setup step's `run` does not count); 0 without the file.
game_runs() {
    local n
    n="$(grep -c ' waitforexitandrun$' "$1" 2>/dev/null)"
    echo "${n:-0}"
}

# expect_runner <runner> <data> <what>: the launcher's status file (05 section 6.3, step 7) names <runner>,
# "<source>/<family>/<version>", as the runner of the last launch, the prefix made once.
expect_runner() {
    local got
    got="$(launcher_state "$2/.ruya-play/state.json")"
    got="${got% game=*}"
    [ "$got" = "epoch=1 setup_done=first-run runner=$1" ] && ok "$3: the status file says the runner was $1" \
        || bad "$3: the status file says '$got', want 'epoch=1 setup_done=first-run runner=$1'"
}

# bundled: three launches of one app and what each ran. The image's runner is `sys` (<family>/<version>), the
# bundled copy `bundled/<family>/<version above it>`.
bundled_checks() {
    local app="play.$appid" user="ruya-$lprof" data report marker sys bundled got ref
    data="/var/home/$user/.var/app/$app/data"
    report="$data/proton/pfx/drive_c/users/steamuser/Documents/Hello Play/check.txt"
    marker="$data/bundled-runner-ran"
    echo "--- the runners: the image's, and the bundled copy one version above it"
    sys="$(system_runner "$runners_dir")" && ok "the image ships the GE-Proton runner $sys" || { bad "no proton-ge runner.json under $runners_dir"; return; }
    bundled="bundled/${sys%%/*}/$(bundled_version "$runners_dir")" || { bad "no version above the image's $sys"; return; }
    ok "the package bundles ${bundled#bundled/}, source newest"
    ref="$(compat_i386 "$app")" && ok "the 32-bit loader is installed for $app: $ref" \
        || bad "$app's runtime has no 32-bit loader: ${ref:-no runtime} (Compat.i386) is not installed"
    rm -rf "/var/home/$user/.var/app/$app"
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return; }
    start_monitor
    echo "--- ResolveRunner: the package's default and the System choice"
    got="$(resolved "$app" package "$bundled" 60)"
    [ "$got" = "$bundled" ] && ok "ResolveRunner(package): $got, the higher version wins under source newest" || bad "ResolveRunner(package) says '$got', want $bundled"
    got="$(resolved "$app" system "system/$sys" 5)"
    [ "$got" = "system/$sys" ] && ok "ResolveRunner(system): $got, the image's runner" || bad "ResolveRunner(system) says '$got', want system/$sys"
    echo "--- first launch: no choice of the player, the bundled copy runs (a new prefix, the setup step: minutes)"
    start_app "$app" 1 || return
    expect_exit "$app" 1 600 '0 quit' "check.exe ends by itself" || return
    expect_runner "$bundled" "$data" "first launch"
    [ "$(game_runs "$marker")" = 1 ] && grep -qx "${bundled##*/} waitforexitandrun" "$marker" \
        && ok "the bundled runner's own script started the game once (${bundled##*/})" \
        || bad "the bundled script ran the game $(game_runs "$marker") times, want once: $(tr '\n' '|' < "$marker" 2>&1)"
    [ "$(kv "$report" launches)" = 1 ] && ok "check.exe ran on it (launches=1)" || bad "check.txt says launches=$(kv "$report" launches), not 1 ($report)"
    echo "--- the player's choice System (Library1 SetRunnerChoice): the image's runner"
    lchoice="$app"
    got="$(set_choice "$app" system)"
    [ "$got" = 's "ok"' ] && ok "SetRunnerChoice system: ok" || { bad "SetRunnerChoice system: $got"; return; }
    start_app "$app" 2 || return
    expect_exit "$app" 2 300 '0 quit' "check.exe ends by itself on the system runner" || return
    expect_runner "system/$sys" "$data" "second launch (System)"
    [ "$(game_runs "$marker")" = 1 ] && ok "the bundled script did not run again: the image's GE-Proton started the game" \
        || bad "the bundled script ran the game $(game_runs "$marker") times after the System choice, want still once"
    [ "$(kv "$report" launches)" = 2 ] && ok "check.exe ran on it (launches=2)" || bad "check.txt says launches=$(kv "$report" launches), not 2"
    echo "--- the next build with source: bundled: the System choice does not apply (05 section 6.2)"
    bundled_pkg "$zip" "$work/bundled-only.play.zip" "$appid" bundled 1 "$runners_dir" || { bad "bundled_pkg: no source bundled copy of the sample"; return; }
    install -m 0600 "$work/bundled-only.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the source bundled build installs over the first" || { bad "the update to source bundled: $got"; return; }
    got="$(as_shell busctl --system call "$lsvc" "$lpath" "$lsvc" GetRunnerChoice ss "$lprof" "flatpak:$app")"
    [ "$got" = 'ss "ok" "system"' ] && ok "the profile's choice is still System" || bad "GetRunnerChoice: $got"
    got="$(resolved "$app" system "$bundled fallback" 60)"
    [ "$got" = "$bundled fallback" ] && ok "ResolveRunner(system) of source bundled: $got, the choice cannot be honoured" || bad "ResolveRunner(system) says '$got', want '$bundled fallback'"
    start_app "$app" 3 || return
    expect_exit "$app" 3 300 '0 quit' "check.exe ends by itself on the bundled copy again" || return
    expect_runner "$bundled" "$data" "third launch (source bundled, System chosen)"
    [ "$(game_runs "$marker")" = 2 ] && ok "the bundled script started the game again although the player chose System" \
        || bad "the bundled script ran the game $(game_runs "$marker") times, want twice"
    [ "$(kv "$report" launches)" = 3 ] && ok "check.exe ran on it (launches=3)" || bad "check.txt says launches=$(kv "$report" launches), not 3"
    avc_checks
    sigsys_checks
}

# The cleanup's part: stop what the modes started, give back the routes, remove the profile's data and
# the profile the check made.
launch_cleanup() {
    # First: a check ended while ruya-session stands still (hold_record) lets it go on, the Stop below is asked of it.
    [ -z "${rd_held:-}" ] || release_record
    [ -n "$lmon" ] && kill "$lmon" 2>/dev/null
    [ -n "$lwatch" ] && kill "$lwatch" 2>/dev/null
    [ -n "$lpad" ] && kill "$lpad" 2>/dev/null
    if [ "$lrouted" = 1 ]; then
        offline off "$work" && lrouted=0 || bad "the default routes could not be restored: put them back with ip route replace (the saved routes are in $work)"
    fi
    if [ -n "$linst" ]; then
        as_shell busctl --system call "$sesvc" "$sepath" "$sesvc" Stop s "$linst" >/dev/null 2>&1
        sleep 3
    fi
    [ -n "$lover" ] && flatpak override --system --reset "$lover" >/dev/null 2>&1
    # The profile's runner choice (bundled): back to package, before the app goes (the library knows no choice for
    # an app that is not installed, and the profile is a real one).
    [ -n "$lchoice" ] && as_shell busctl --system call "$lsvc" "$lpath" "$lsvc" SetRunnerChoice sss "$lprof" "flatpak:$lchoice" package >/dev/null 2>&1
    [ -n "$lprof" ] && [ -n "${appid:-}" ] && rm -rf "/var/home/ruya-$lprof/.var/app/play.$appid"
    if [ -n "$lcreated" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null 2>&1
        busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$ladmin" 1234 "$lcreated" >/dev/null 2>&1
    fi
}

# verdict <label>: the run's last line, from $fail as it stands then.
verdict() { [ "$fail" = 0 ] && echo "$1: PASS" || echo "$1: FAIL"; }

# finish <label>: the end of a mode that has the EXIT trap. The verdict is printed by `cleanup`, after it, and is
# the exit status: a cleanup that fails (Play1.Remove of a running app) must never come after a PASS line
# (RUY-1318).
finish_label=""
finish() { finish_label="$1"; exit "$fail"; }

# The mount points of the check drives live under /run/media/ruya-shell, which udisks creates 0750 with an ACL for the
# shell. A root `mkdir -p` that makes the parent first leaves it 0755 and udisks keeps it, so `vm-storage-check.ps1 scan`
# fails "nobody can list /run/media/ruya-shell" (RUY-1373): remember whether this run made it and remove it at the end.
made_media=""
make_media_dirs() {
    [ -d "$(dirname "$usb")" ] || made_media=1
    mkdir -p "$work" "$usb" "$loose"
}
drop_media_dirs() {
    umount "$usb" "$loose" 2>/dev/null
    rmdir "$usb" "$loose" 2>/dev/null
    [ -z "$made_media" ] || rmdir "$(dirname "$usb")" 2>/dev/null
}

cleanup() {
    launch_cleanup
    local key
    for key in ${rd_choice:-}; do
        platform play_with_as_shell SetPlayWith sssb "$lprof" "$key" "" false >/dev/null 2>&1
        platform play_with_as_shell SetPlayWith sssb "$lprof" "$key" "" true >/dev/null 2>&1
    done
    for key in ${rd_always:-}; do door_manage ClearPermission sss "$lprof" "play.$appid" "$key" >/dev/null 2>&1; done
    [ -n "${listener:-}" ] && kill "$listener" 2>/dev/null
    [ -n "${appid:-}" ] && flatpak override --system --reset "play.$appid" >/dev/null 2>&1
    [ -n "${appid:-}" ] && remove_app "play.$appid"
    [ -n "${before_dev:-}" ] && dev_mode "$before_dev" >/dev/null 2>&1
    drop_media_dirs
    rm -rf "$work" "$state/incoming/vm-play-check.play.zip" "$state/incoming/vm-play-check-next.play.zip" "$state/incoming/vm-play-check-need.play.zip"
    # An exit inside the EXIT trap sets the script's status.
    [ -z "$finish_label" ] || verdict "$finish_label"
    [ "$fail" = 0 ] || exit 1
}

if [ "$mode" = removeapp ]; then
    remove_app "${2:?play.<id>}"
    exit $?
fi


# platform <function> <args>: one helper of vm-platform-check.sh (next to this script), in a subshell so its names stay
# its own: rom-door makes the test ROM (c8_rom) and answers the request as the shell (answer_once) as chip8 does there.
platform() { ( . "$(dirname "$0")/vm-platform-check.sh" && "$@" ); }

# rom_door_install <build> <requires> [<key>] [<platform>]: the sample's package (rom_pkg) as build <build> under appid, through incoming/;
# <requires> is rom_pkg's last argument ("none": the build without requires.rom, "": the sample's own), signed with <key> (ruya-pack keygen in $work),
# <platform> the JSON list of permissions.platform (none when empty). Prints the job's status.
rom_door_install() {
    local dir="$work/romdoor-$1" pkg="$work/romdoor-$1.play.zip"
    rom_pkg "$rd_pkg" "$dir" "$appid" "$rd_bin" "$2" || { echo "no-folder"; return; }
    python3 -I -c 'import json, sys; p = sys.argv[1]; m = json.load(open(p, encoding="utf-8")); m["build"] = int(sys.argv[2])
if sys.argv[3]: m.setdefault("permissions", {})["platform"] = json.loads(sys.argv[3])
json.dump(m, open(p, "w", encoding="utf-8"), indent=2)' "$dir/play.json" "$1" "${4:-}" \
        || { echo "no-build"; return; }
    "$pack" build "$dir" -o "$pkg" >"$work/romdoor-build.log" 2>&1 || { echo "ruya-pack build: $(tail -n 3 "$work/romdoor-build.log" | tr '\n' ' ')"; return; }
    [ -z "${3:-}" ] || "$pack" sign "$pkg" --key "$work/$3.key" >/dev/null || { echo "ruya-pack sign with key $3"; return; }
    install -m 0600 "$pkg" "$state/incoming/vm-play-check.play.zip"
    install_wait "$state/incoming/vm-play-check.play.zip"
}

# rom_port <install|remove> <part>: the romport mode (header).
rom_port() {
    local out
    [ "$1" != install ] || rom_sample_there || return 2
    appid="$(pkg_id "$(id_of "$rd_pkg")" "$2")" || return 1
    case "$1" in
    remove) remove_app "play.$appid"; return ;;
    install) ;;
    *) echo "FAIL: romport install|remove <part>"; return 1 ;;
    esac
    pack="${PLAY_PACK:-/root/ruya-pack}"
    chmod +x "$pack" 2>/dev/null  # scp from Windows drops the exec bit
    [ -x "$pack" ] || { echo "SKIPPED: no ruya-pack at $pack"; return 2; }
    remove_app "play.$appid" || return 1
    before_dev="$(call GetDeveloperMode | parse status)"
    [ -n "$before_dev" ] || { echo "FAIL: Play1 did not answer GetDeveloperMode"; return 1; }
    trap 'dev_mode "$before_dev" >/dev/null 2>&1; rm -rf "$work"/romdoor-* "$state/incoming/vm-play-check.play.zip"' EXIT
    trap 'exit 143' TERM; trap 'exit 130' INT
    dev_mode true >/dev/null
    mkdir -p "$work" "$state/incoming"
    out="$(rom_door_install 1 "")"
    [ "$out" = ok ] || { echo "FAIL: the port's install: $out"; return 1; }
    echo "play.$appid"
}
if [ "$mode" = romport ]; then
    rom_port "${2:?install|remove}" "${3:?part}"
    exit $?
fi

# rom_end <n> <what>: the n-th start of play.$appid ends (AppExited, 60 s) and its instance is gone, so that the next case's
# answer_once (which answers the first request of any app) cannot meet this one's card.
rom_end() { expect_exit "play.$appid" "$1" 60 '*' "$2"; }

# rom_door_ready <part> [<service>...]: what rom-door, rom-tile and rom-build start from, in the caller's rom, sha, id, log and
# failed_json (the launcher's state.json; never `state`, which is ruya-play's folder rom_door_install copies into): the
# test ROM ($rom, its $sha) equal to the sample's requires.rom, seeded as the entry $id; appid with <part>; the profile
# signed in with no data of the port; the monitor (start_monitor <service>...). Fails with its FAIL line printed.
rom_door_ready() {
    local out need part="$1"
    shift
    [ -f "$(dirname "$0")/vm-platform-check.sh" ] && [ -f "$(dirname "$0")/vm-roms-check.sh" ] \
        || { bad "vm-platform-check.sh and vm-roms-check.sh must be next to this script"; return 1; }
    dev_mode true >/dev/null
    mkdir -p "$state/incoming"
    rom="$work/test.ch8"
    PLAT_CHIP8_HEX="$rd_hex" platform c8_rom "$rom" && ok "the test ROM is $(stat -c %s "$rom") bytes, made from its text" \
        || { bad "the test ROM made from $rd_hex is '$(stat -c %s "$rom" 2>&1)' bytes"; return 1; }
    sha="$(sha1sum "$rom" | cut -d' ' -f1)"
    need="$(python3 -I -c 'import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
r = json.loads(z.read(next(n for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1)))["requires"]["rom"]
print(len(r), r[0]["system"], " ".join(d["sha1"] for d in r[0]["dumps"]), r[0]["dumps"][0].get("size"))' "$rd_pkg" 2>&1)"
    [ "$need" = "1 chip8 $sha $(stat -c %s "$rom")" ] && ok "the sample's requires.rom is the test ROM: chip8, $sha, $(stat -c %s "$rom") bytes" \
        || { bad "the sample's requires.rom is '$need', the test ROM is chip8 $sha $(stat -c %s "$rom") (samples/hello-recomp/package/play.json and samples/chip8/rom drifted apart)"; return 1; }
    id="$(bash "$(dirname "$0")/vm-roms-check.sh" seedids chip8)"
    out="$(bash "$(dirname "$0")/vm-roms-check.sh" seed chip8 "$rom" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the chip8 entry $id" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return 1; }
    appid="$(pkg_id "$appid" "$part")" || { bad "no $part id for $appid"; return 1; }
    launch_profile || return 1
    sign_in "$lprof" && ok "$lprof signed in" || { bad "cannot sign in $lprof"; return 1; }
    log="/var/home/ruya-$lprof/.var/app/play.$appid/data/platform.log"
    failed_json="/var/home/ruya-$lprof/.var/app/play.$appid/data/.ruya-play/state.json"
    rm -rf "/var/home/ruya-$lprof/.var/app/play.$appid"
    start_monitor "$@"
}

# door_manage <member> <signature> <args>: a call of the ROM door's Manage as root; prints busctl's answer, `s "ok"`.
door_manage() { busctl --system call org.ruyaos.Platform1 /org/ruyaos/Platform1 org.ruyaos.Platform1.Manage "$@" 2>&1; }

# rom_door_choice <id> [<all profiles: true|false>]: the player's choice of play.$appid for the game rom:<id> (LaunchItem answers no-app for a single candidate,
# A13.3), as the shell stores it: under the game's key, for Library1 refuses a port under a system's (RUY-2095). `cleanup`
# takes it back (rd_choice, the keys).
rom_door_choice() {
    local out have id="$1" key="item:rom:$1" all="${2:-false}"
    rd_choice="${rd_choice:-} $key"
    have=$((SECONDS + 60))
    until platform play_with_as_shell PlayWithCandidates ss "$lprof" "rom:$id" | grep -qF "\"play.$appid\""; do
        [ "$SECONDS" -gt "$have" ] && { bad "Library1 lists no play.$appid as a candidate for rom:$id within 60 s"; return 1; }
        sleep 1
    done
    out="$(platform play_with_as_shell SetPlayWith sssb "$lprof" "$key" "play.$appid" "$all")"
    [ "$out" = 's "ok"' ] && ok "SetPlayWith $key play.$appid: ok" || { bad "SetPlayWith $key play.$appid: $out"; return 1; }
}

# rom_door_need <build> <want>: Inspect of that build's package, as the shell opens it before an install, says <want> of the
# ROM it needs (`parse romneed`).
rom_door_need() {
    local got file="$state/incoming/vm-play-check-need.play.zip"
    install -m 0600 "$work/romdoor-$1.play.zip" "$file"
    got="$(call Inspect s "$file" | parse romneed)"
    rm -f "$file"
    [ "$got" = "$2" ] && ok "Inspect of build $1 before an install: the ROM it needs is '$2'" || bad "Inspect of build $1: the ROM it needs is '$got', want '$2'"
}

# rom_door_match <sha1> <want>: Library1's MatchRom of a chip8 package with that dump answers <want> (busctl's line) within
# 60 s: the library reads the collection again after a seed.
rom_door_match() {
    local got have=$((SECONDS + 60))
    until got="$(platform play_with_as_shell MatchRom sas chip8 1 "$1")"; [ "$got" = "$2" ]; do
        [ "$SECONDS" -gt "$have" ] && { bad "MatchRom chip8 $1: $got, want $2"; return 1; }
        sleep 1
    done
    ok "MatchRom chip8 $1: $got"
}

# rom-door (RUY-1937, RUY-1973): build 1 without requires.rom has no system-bus line and cannot reach the door; build 2,
# the update that brings the sample's own requires.rom, has exactly the door's line, and its three starts (hash answered
# once, rom:<id> from the player's choice, the player saying no) end as the header of this file says.
rom_door_checks() {
    local rom id sha out bus log failed_json inst t0
    rom_door_ready romdoor || return

    echo "--- build 1, without requires.rom: no system bus, the door out of reach"
    out="$(rom_door_install 1 none)"
    [ "$out" = ok ] && ok "the sample without requires.rom installs (developer mode)" || { bad "the sample without requires.rom: $out"; return; }
    bus="$(flatpak info --system --show-permissions "play.$appid" 2>&1 | perm_lines | grep '^\[System Bus Policy\]')"
    [ -z "$bus" ] && ok "play.$appid has no system-bus line" || bad "play.$appid without requires.rom has: $bus"
    start_app "play.$appid" 1 || return
    rom_end 1 "chip8 without the door ends by itself" || return
    if grep -qE "$NO_DOOR_LINE" "$log"; then
        ok "chip8 cannot reach Platform1: $(grep -m1 -E "$NO_DOOR_LINE" "$log")"
    else
        bad "chip8 without requires.rom: $(tr '\n' ' ' < "$log" 2>&1 | cut -c1-300)"
    fi
    grep -qE '^(ruya: Register: ok|ROM )' "$log" && bad "chip8 without requires.rom reached the door: $(grep -E '^(ruya: Register: ok|ROM )' "$log" | tr '\n' ' ')" \
        || ok "no Register and no ROM without requires.rom"

    echo "--- build 2, the update with the sample's requires.rom: the door's one line"
    out="$(rom_door_install 2 "")"
    [ "$out" = ok ] && ok "the update with requires.rom installs (developer mode, low risk: no admin gate)" || { bad "the update with requires.rom: $out"; return; }
    bus="$(flatpak info --system --show-permissions "play.$appid" 2>&1 | perm_lines | grep '^\[System Bus Policy\]')"
    [ "$bus" = "$ROM_DOOR_LINE" ] && ok "play.$appid has exactly $ROM_DOOR_LINE" || bad "play.$appid's system-bus lines: '$bus', want '$ROM_DOOR_LINE'"

    echo "--- the package page before an install: what the package needs and the player's copy of it (RUY-2009)"
    rom_door_need 1 none
    rom_door_need 2 "chip8 $(stat -c %s "$rom") $sha"
    rom_door_match "$sha" "sas \"ok\" 1 \"rom:$id\""
    rom_door_match 0000000000000000000000000000000000000000 'sas "ok" 0'

    echo "--- start 1, a hash request the shell answers once: the port reads the ROM through the fd"
    rm -f "$log"
    start_app "play.$appid" 2 || return
    platform answer_once "$id" "rom-door hash" "$log" || { fail=1; return; }
    rom_end 2 "chip8 with the door plays and ends by itself" || return
    out="$(rom_log_judge "$log" "$rom")" && ok "the port read the ROM through its fd: sha1 $sha, $(grep -m1 '^ROM ' "$log")" \
        || bad "the hash start: $out"

    echo "--- start 2, rom:$id from the player's choice (answer_once is not armed): the launch record carries the ROM"
    rom_door_choice "$id" || return
    rm -f "$log"
    t0="$(date +%s)"
    start_app "play.$appid" 3 "rom:$id" || return
    rom_end 3 "chip8 from rom:$id ends by itself" || return
    # The launcher got the ROM through HeldChanged: ruya-session sent the door one launch record with it, and the door
    # bound it to the instance (nobody answered a card).
    [ "$(platform grants_since "$t0" "$id")" = 1 ] && ok "ruya-session sent the door one launch record with $id" \
        || bad "launch records with $id: $(platform grants_since "$t0" "$id"), want 1"
    [ "$(platform binds_since "$t0" "$id")" = 1 ] && ok "the door bound the record to the port's instance" \
        || bad "binds of the record with $id: $(platform binds_since "$t0" "$id"), want 1"
    out="$(rom_log_judge "$log" "$rom")" && ok "the port read the ROM through its fd with no answer given: sha1 $sha" \
        || bad "the rom:$id start: $out"

    echo "--- start 3, the player says no: launch.rom_cancelled"
    rm -f "$log" "$failed_json"
    start_app "play.$appid" 4 || return
    inst="$linst"
    platform answer_once "$id" "rom-door declined" "$log" deny || { fail=1; return; }
    rom_end 4 "chip8 whose ROM was declined ends" || return
    grep -q '^ROM ' "$log" 2>/dev/null && bad "chip8 got a ROM although the player said no: $(grep '^ROM ' "$log" | tr '\n' ' ')" || ok "the port got no ROM"
    out="$(launch_failed_judge "$work/signals.log" "play.$appid" "$inst" launch.rom_cancelled 2>&1)" \
        && ok "Session1 said LaunchFailed launch.rom_cancelled directly before AppExited launch-failed" || bad "after the no: $out"
    out="$(rom_state_judge "$failed_json" launch.rom_cancelled 2>&1)" && ok "state.json has launch_failed launch.rom_cancelled" || bad "after the no: $out"
}

# lifecycle (RUY-2365, ADR-039 amendment 4): see the header. The door's line comes from permissions.platform alone.
lifecycle_checks() {
    local rom id sha out bus log failed_json why have
    rom_door_ready life || return

    echo "--- build 1, asking for nothing: no system bus, the door out of reach"
    out="$(rom_door_install 1 none)"
    [ "$out" = ok ] && ok "the game without permissions.platform installs (developer mode)" || { bad "the game without permissions.platform: $out"; return; }
    bus="$(flatpak info --system --show-permissions "play.$appid" 2>&1 | perm_lines | grep '^\[System Bus Policy\]')"
    [ -z "$bus" ] && ok "play.$appid has no system-bus line" || bad "play.$appid without permissions.platform has: $bus"
    start_app "play.$appid" 1 || return
    rom_end 1 "chip8 without the door ends by itself" || return
    why="$(life_log_judge "$log" closed)" && ok "no Register without permissions.platform: the door is out of reach" || bad "build 1: $why"

    echo "--- build 2, the update with permissions.platform [lifecycle]: the door's one line, Register, Stopping"
    out="$(rom_door_install 2 none "" '["lifecycle"]')"
    [ "$out" = ok ] && ok "the update with permissions.platform installs (developer mode, low risk: no admin gate)" || { bad "the update with permissions.platform: $out"; return; }
    bus="$(flatpak info --system --show-permissions "play.$appid" 2>&1 | perm_lines | grep '^\[System Bus Policy\]')"
    [ "$bus" = "$ROM_DOOR_LINE" ] && ok "play.$appid has exactly $ROM_DOOR_LINE" || bad "play.$appid's system-bus lines: '$bus', want '$ROM_DOOR_LINE'"
    rm -f "$log"
    start_app "play.$appid" 2 || return
    have=$((SECONDS + 60))
    until grep -q '^ruya: Register: ok$' "$log" 2>/dev/null; do
        [ "$SECONDS" -gt "$have" ] && { bad "the game did not register within 60 s: $(tr '\n' ' ' < "$log" 2>&1 | cut -c1-300)"; return; }
        sleep 1
    done
    stop_wait "play.$appid" 2 "Stop of the registered game" || return
    why="$(life_log_judge "$log" open)" && ok "Register ok, Stopping reached the game and SaveDone ok" || bad "build 2: $why"
}

# rom_tile_starts <id> <rom file> <rule>: five starts as rom:<id>, the first to the fifth of play.$appid in the monitor's log:
# the port reads that ROM each time, no card, five launch records with it, and the race <rule> closes was there.
rom_tile_starts() {
    local id="$1" want="$2" sha out t0 n early
    sha="$(sha1sum "$want" | cut -d' ' -f1)"
    t0="$(date +%s)"
    for n in 1 2 3 4 5; do
        rm -f "$log"
        start_app "play.$appid" "$n" "rom:$id" hold || return 1
        rom_end "$n" "start $n of rom:$id ends by itself" || return 1
        out="$(rom_log_judge "$log" "$want")" && ok "start $n: the port read the ROM through its fd: sha1 $sha" || bad "start $n of rom:$id: $out"
    done
    out="$(platform grants_since "$t0" "$id")"
    [ "$out" = 5 ] && ok "ruya-session sent the door five launch records with $id" || bad "launch records with $id: $out, want 5"
    if out="$(rom_wait_judge "$work/signals.log" "play.$appid" tile 2>&1)"; then
        early="${out%% *}"
        if [ "$early" = 0 ]; then
            bad "0 of 5 starts asked before their launch record came: this run proves nothing of $3, run rom-tile again"
        else
            ok "five starts from the tile: $out; $early of 5 asked before their launch record came"
        fi
    else
        bad "five starts from the tile: $out"
    fi
}

# rom-tile (RUY-1994, ADR-048 A24): five starts as rom:<id> with no card and the ROM each time, then one from the port's own
# page whose card does not wait for the 8 s deadline. Then rom_tile_two.
rom_tile_checks() {
    local rom id sha out log failed_json rom2 needs
    rom_door_ready romtile org.ruyaos.Platform1 || return
    # The second dump the port accepts: the same program and one zero byte more. Its entry comes with rom_tile_two.
    rom2="$work/test2.ch8"
    { cat "$rom"; printf '\0'; } > "$rom2"
    needs="$(printf '{"rom": [{"system": "chip8", "name": {"en": "Test"}, "dumps": [{"sha1": "%s"}, {"sha1": "%s"}]}]}' "$sha" "$(sha1sum "$rom2" | cut -d' ' -f1)")"
    out="$(rom_door_install 1 "$needs")"
    [ "$out" = ok ] && ok "the sample installs (developer mode)" || { bad "the sample: $out"; return; }
    rom_door_choice "$id" || return

    echo "--- five starts as rom:$id (answer_once is not armed): no card, the ROM each time"
    rom_tile_starts "$id" "$rom" A24 || return

    echo "--- a start from the port's own page (no ROM): the card does not wait for the deadline"
    rm -f "$log"
    start_app "play.$appid" 6 || return
    platform answer_once "$id" "rom-tile page" "$log" || { fail=1; return; }
    rom_end 6 "the start from the page ends by itself" || return
    out="$(rom_wait_judge "$work/signals.log" "play.$appid" page 2>&1)" && ok "the start from the page: $out" || bad "the start from the page: $out"
    out="$(rom_log_judge "$log" "$rom")" && ok "the port read the ROM the shell gave: sha1 $sha" || bad "the start from the page: $out"
    rom_tile_two
}

# rom-tile, two copies (RUY-2110, ADR-048 A32), after rom_tile_checks and with its names: both dumps are owned and stored as
# Always. The tile decides which one the port gets, not its place in the package's list; the port's own page gives the first.
rom_tile_two() {
    local id2 out file key
    echo "--- two copies, both stored as Always: five starts from the second one's tile"
    id2="$(bash "$(dirname "$0")/vm-roms-check.sh" seedids chip8 two)"; id2="${id2#* }"
    out="$(bash "$(dirname "$0")/vm-roms-check.sh" seed chip8 "$rom" "$rom2" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the second chip8 entry $id2 too" \
        || { bad "the seed of two failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    for file in "$rom" "$rom2"; do
        key="rom.$(sha1sum "$file" | cut -d' ' -f1)"
        rd_always="${rd_always:-} $key"
        out="$(door_manage SetPermission sssb "$lprof" "play.$appid" "$key" true)"
        [ "$out" = 's "ok"' ] && ok "SetPermission $key: ok" || { bad "SetPermission $key: $out"; return; }
    done
    rom_door_choice "$id2" || return
    : > "$work/signals.log"   # the monitor appends: the starts and requests from here on are counted alone
    rom_tile_starts "$id2" "$rom2" A32 || return

    echo "--- a start from the port's own page, both stored as Always: the first in its list, no card"
    rm -f "$log"
    start_app "play.$appid" 6 || return
    rom_end 6 "the start from the page with two copies ends by itself" || return
    out="$(rom_log_judge "$log" "$rom")" && ok "the page of the port gives the first dump of its list: sha1 $sha" || bad "the start from the page with two copies: $out"
    out="$(rom_wait_judge "$work/signals.log" "play.$appid" tile 2>&1)" && ok "with two copies: $out" || bad "with two copies: $out"
}

# rom_stored <yes|no>: within 15 s ListPermissions has (yes) or lacks (no) play.$appid's allowed rom.$sha for the profile.
rom_stored() {
    local out="" end=$((SECONDS + 15)) has
    while :; do
        out="$(door_manage ListPermissions s "$lprof")"
        case "$out" in
            'sa(ssb) "ok" '*"\"play.$appid\" \"rom.$sha\" true"*) has=yes ;;
            'sa(ssb) "ok" '*) has=no ;;
            *) has="" ;;
        esac
        [ "$has" = "$1" ] && return 0
        [ "$SECONDS" -lt "$end" ] || { echo "$out"; return 1; }
        sleep 1
    done
}

# rom_choose <what>: the player's Play with choice of play.$appid for the game, for the profile and for all profiles, and its pin.
rom_choose() {
    local out
    rom_door_choice "$id" && rom_door_choice "$id" true || return 1
    out="$(platform play_with_as_shell PinItem ss "$lprof" "flatpak:play.$appid")"
    [ "$out" = 's "ok"' ] && ok "$1 is chosen for the game and pinned" || { bad "$1: PinItem: $out"; return 1; }
}

# rom_chosen <yes|no> <what>: PlayWith answers play.$appid by the all-profiles choice (yes), or by no choice (no: "only" is the
# one candidate, which starts nothing).
rom_chosen() {
    local out want="no choice"
    [ "$1" = no ] || want="the choice"
    out="$(platform play_with_as_shell PlayWith ss "$lprof" "rom:$id")"
    case "$1 $out" in
        "yes sss \"ok\" \"play.$appid\" \"item_all\"" | "no sss \"ok\" \"play.$appid\" \"only\"" | 'no sss "no_app" "" ""')
            ok "$2: PlayWith has $want" ;;
        *) bad "$2: PlayWith: $out, want $want"; return 1 ;;
    esac
}

# rom_library <want>: within 15 s the library's files say <want> of play.$appid: "<choices of the profile> <of all profiles>
# <pins>", 0 or 1 each.
rom_library() {
    local out="" end=$((SECONDS + 15))
    while :; do
        out="$(python3 -I -c 'import json, os, sys
folder, profile, app = sys.argv[1:]
def of(name):
    try:
        return json.load(open(os.path.join(folder, name), encoding="utf-8"))
    except FileNotFoundError:
        return {}
mine, everyone = of(profile + ".json"), of("all-profiles.console.json")
chosen = lambda state: sum(c["app"] == app for c in state.get("play_with", {}).values())
print(chosen(mine), chosen(everyone), mine.get("home", {}).get("pinned", []).count("flatpak:" + app))' "${rd_library:-/var/lib/ruyaos/library}" "$lprof" "play.$appid" 2>&1)"
        [ "$out" = "$1" ] && return 0
        [ "$SECONDS" -lt "$end" ] || { echo "$out"; return 1; }
        sleep 1
    done
}

# rom_build_start <what> <always|none>: one start of play.$appid from its own page, which reads the ROM: `always` has the
# card, which the shell answers so; `none` has no card (answer_once is not armed).
rom_build_start() {
    local out
    rm -f "$log"
    : > "$work/signals.log"   # the monitor appends: each start is counted alone
    start_app "play.$appid" 1 || return 1
    if [ "$2" = always ]; then
        platform answer_once "$id" "$1" "$log" always || { fail=1; return 1; }
    fi
    rom_end 1 "$1 ends by itself" || return 1
    if [ "$2" = none ]; then
        out="$(rom_wait_judge "$work/signals.log" "play.$appid" tile 2>&1)" && ok "$1: $out" || { bad "$1: $out"; return 1; }
    fi
    out="$(rom_log_judge "$log" "$rom")" && ok "$1: the port read the ROM" || { bad "$1: $out"; return 1; }
    out="$(rom_stored yes)" && ok "$1: the Always is stored" || { bad "$1: no stored Always: $out"; return 1; }
}

# rom-build (RUY-2146, RUY-2147): the header of this file says what each step shows.
rom_build_checks() {
    local rom id sha out log failed_json
    rom_door_ready "c$(date +%s)x$$" org.ruyaos.Platform1 || return
    rd_always="rom.$sha"

    echo "--- build 1, unsigned: asked once, then never again"
    out="$(rom_door_install 1 "")"
    [ "$out" = ok ] && ok "build 1 installs unsigned (developer mode)" || { bad "build 1: $out"; return; }
    rom_build_start "build 1" always || return
    rom_build_start "build 1 again" none || return
    rom_choose "build 1" && rom_chosen yes "build 1" || return

    echo "--- build 2, unsigned, the same id: nobody can say it is the same maker's"
    out="$(rom_door_install 2 "")"
    [ "$out" = ok ] && ok "build 2 installs over it" || { bad "build 2: $out"; return; }
    out="$(rom_stored no)" && ok "the Always of build 1 is gone" || { bad "after build 2 the Always of build 1 is still stored: $out"; return; }
    rom_chosen no "build 2" || return
    out="$(rom_library "0 0 1")" && ok "both choices of build 1 are gone, the pin is not" || { bad "after build 2 the library keeps (choice, for all, pin): $out, want 0 0 1"; return; }
    rom_build_start "build 2" always || return
    rom_choose "build 2" && rom_chosen yes "build 2" || return

    echo "--- removed while ruya-platform and ruya-library are down"
    systemctl stop ruya-platform.service ruya-library.service
    remove_app "play.$appid" || return
    for out in ruya-platform ruya-library; do
        systemctl is-active -q "$out.service" && { bad "$out came back during the removal: this run proves nothing of it"; return; }
    done
    systemctl start ruya-library.service ruya-platform.service
    out="$(rom_stored no)" && ok "the Always went with the app, seen at the next start" || { bad "the app was removed and its Always is still stored: $out"; return; }
    out="$(rom_library "0 0 0")" && ok "its choices and its pin went with it" || { bad "the app was removed and the library keeps (choice, for all, pin): $out"; return; }

    echo "--- build 3, signed, and its update with the same key"
    (cd "$work" && "$pack" keygen a >/dev/null) || { bad "ruya-pack keygen"; return; }
    out="$(rom_door_install 3 "" a)"
    [ "$out" = ok ] && ok "build 3 installs signed" || { bad "build 3: $out"; return; }
    rom_chosen no "build 3" || return
    rom_build_start "build 3" always || return
    rom_choose "build 3" || return
    out="$(rom_door_install 4 "" a)"
    [ "$out" = ok ] && ok "build 4, signed with the same key, installs over it" || { bad "build 4: $out"; return; }
    rom_chosen yes "build 4" || return
    rom_build_start "build 4" none
    out="$(rom_library "1 1 1")" && ok "build 4 has the choices and the pin of build 3" || bad "after build 4 the library keeps (choice, for all, pin): $out, want 1 1 1"
}

[ -f "$zip" ] || { echo "FAIL: no package at $zip (build it as scripts/ci-samples-linux.sh does)"; exit 1; }
systemctl is-active -q ruya-play.service && ok "ruya-play.service is active" || bad "ruya-play.service is not active"
# RUY-867: RUY-866 moved staging/ and inspect/ to ruya-play-work; tmpfiles.d/ruya-play.conf removes the
# old folders at boot, so an upgraded console has none.
for old in staging inspect; do
    [ ! -e "$state/$old" ] && ok "the old $state/$old is gone" || bad "the old $state/$old still exists (tmpfiles R line)"
done

if [ "$mode" = helper ]; then
    mkdir -p "$state/incoming"
    install -m 0600 "$zip" "$state/incoming/vm-play-check.play.zip"
    helper_checks "$state/incoming/vm-play-check.play.zip"
    st="$(inspect_clean "$state/incoming/vm-play-check.play.zip" "")"
    [ "$st" = ok ] && ok "Inspect of an incoming/ file (root 0600) is ok, no internal fault" || bad "Inspect of an incoming/ file: $st"
    rm -f "$state/incoming/vm-play-check.play.zip"
    ls /var/lib/private 2>/dev/null | grep -q '^ruya-play-helper-' && bad "a helper state folder was left" || ok "no helper state folder is left"
    avc_checks
    verdict "vm-play-check helper"
    exit "$fail"
fi

if [ "$mode" = registry-after ]; then
    [ -s "$rcnotes/run" ] || { echo "PLAY CHECK NOT RUN: run 'registry-cut' first, and boot the same disk again"; exit 2; }
    for key in appid lprof ladmin lcreated before_dev; do printf -v "$key" '%s' "$(kv "$rcnotes/run" "$key")"; done
    trap cleanup EXIT
    registry_after_checks
    finish "vm-play-check registry-after"
fi
if [ "$mode" = registry-cut ]; then
    registry_cut_allowed || exit 2
fi

chmod +x "$pack" 2>/dev/null  # scp from Windows drops the exec bit
[ -x "$pack" ] || { echo "FAIL: no ruya-pack at $pack"; exit 1; }
trap cleanup EXIT
appid="$(id_of "$zip")"
before_dev="$(call GetDeveloperMode | parse status)"
make_media_dirs

if [ "$mode" = rom-door ]; then
    rom_door_checks
    bash "$(dirname "$0")/vm-roms-check.sh" clean >/dev/null 2>&1
    finish "vm-play-check rom-door"
fi

if [ "$mode" = lifecycle ]; then
    lifecycle_checks
    bash "$(dirname "$0")/vm-roms-check.sh" clean >/dev/null 2>&1
    finish "vm-play-check lifecycle"
fi

if [ "$mode" = rom-tile ]; then
    rom_tile_checks
    bash "$(dirname "$0")/vm-roms-check.sh" clean >/dev/null 2>&1
    finish "vm-play-check rom-tile"
fi

if [ "$mode" = rom-build ]; then
    rom_build_checks
    systemctl start ruya-library.service ruya-platform.service   # a step that failed between the stop and the start
    bash "$(dirname "$0")/vm-roms-check.sh" clean >/dev/null 2>&1
    finish "vm-play-check rom-build"
fi

if [ "$mode" = verify ]; then
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" verify)" || { bad "no verify id for $appid"; exit 1; }
    with_id "$zip" "$work/verify.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/verify.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample installs (developer mode)" || bad "the sample: $got"
    [ "$got" = ok ] && verify_checks
    finish "vm-play-check verify"
fi

if [ "$mode" = remove ]; then
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" remove)" || { bad "no remove id for $appid"; exit 1; }
    with_id "$zip" "$work/id.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
    asks_network "$work/id.play.zip" "$work/remove.play.zip" || { bad "asks_network: no copy of the sample asking for the network"; exit 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/remove.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample installs (developer mode)" || bad "the sample: $got"
    [ "$got" = ok ] && remove_checks
    finish "vm-play-check remove"
fi

if [ "$mode" = rollback ]; then
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" rollback)" || { bad "no rollback id for $appid"; exit 1; }
    with_id "$zip" "$work/id.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
    asks_network "$work/id.play.zip" "$work/rollback.play.zip" || { bad "asks_network: no copy of the sample asking for the network"; exit 1; }
    bump_build "$work/rollback.play.zip" "$work/rollback-next.play.zip" hello-game 'rollback check: the next build' >/dev/null || { bad "bump_build: no next build of the sample"; exit 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/rollback.play.zip" "$state/incoming/vm-play-check.play.zip"
    install -m 0600 "$work/rollback-next.play.zip" "$state/incoming/vm-play-check-next.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample installs (developer mode)" || bad "the sample: $got"
    [ "$got" = ok ] && rollback_checks
    finish "vm-play-check rollback"
fi

if [ "$mode" = running ]; then
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" running)" || { bad "no running id for $appid"; exit 1; }
    with_id "$zip" "$work/running.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/running.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample installs (developer mode)" || bad "the sample: $got"
    [ "$got" = ok ] && running_checks
    finish "vm-play-check running"
fi

# --- RUY-854: the console's permission list (Store1, RUY-744) for a .play app ----------------------
# A new sandbox each time: "net=N connect=yes|no" (the port is the listener's).
sandbox_net() { # <app> <port>
    flatpak run --system --command=bash "$1" -c "$NET_PROBE" probe "$2" 2>/dev/null | tr '\n' ' '
}
listener=""
# A listener on the host's loopback that accepts and closes; prints nothing, sets $port.
start_listener() {
    python3 -c '
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(8)
print(s.getsockname()[1], flush=True)
while True:
    c, _ = s.accept()
    c.close()
' > "$work/listener.port" &
    listener=$!
    n=0
    while [ ! -s "$work/listener.port" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    port="$(cat "$work/listener.port")"
    [ -n "$port" ]
}
permission_list_checks() { # <flatpak app id>
    local papp="$1" out now meta
    echo "--- RUY-854: the permission list covers the .play app"
    # No ListInstalled first: the service must know an app that ruya-play installed after it started.
    out="$(store_call GetPermissions s "$papp")"
    echo "GetPermissions: $out"
    [ "$(echo "$out" | parse status)" = ok ] && ok "Store1.GetPermissions answers for $papp (not unknown-app)" || bad "GetPermissions: $out"
    echo " $(echo "$out" | parse keys effective) " | grep -q ' network ' && ok "the network is among what the app has" || bad "no network in the effective set: $out"
    echo " $(echo "$out" | parse keys withdrawable) " | grep -q ' network ' && ok "the network is withdrawable" || bad "network is not withdrawable: $out"
    [ -z "$(echo "$out" | parse keys withdrawn)" ] && ok "nothing is withdrawn yet" || bad "withdrawn before any change: $out"
    store_call ListInstalled | grep -q "\"$papp\"" && ok "ListInstalled lists $papp" || bad "ListInstalled does not list $papp"

    start_listener || { bad "no listener on the loopback"; return; }
    now="$(sandbox_net "$papp" "$port")"
    echo "sandbox before: $now"
    case "$now" in *"connect=yes"*) ok "the sandbox connects to the host's listener before any withdrawal";; *) bad "the sandbox cannot connect before a withdrawal: '$now'";; esac

    # The deployment's own metadata: `--show-permissions` is that merged with the override, so it
    # lacks network after a withdrawal by design (RUY-1002).
    meta="$(flatpak info --system --show-metadata "$papp" 2>&1)"
    [ "$(store_call WithdrawPermission ss "$papp" network | parse status)" = ok ] && ok "WithdrawPermission network by root" || bad "WithdrawPermission network"
    flatpak override --system --show "$papp" | grep -q '^shared=!network;' && ok "the override says shared=!network" || bad "override: $(override_text "$papp")"
    echo " $(store_call GetPermissions s "$papp" | parse keys withdrawn) " | grep -q ' network ' && ok "GetPermissions reports network withdrawn" || bad "GetPermissions after the withdrawal"
    [ "$(flatpak info --system --show-metadata "$papp" 2>&1)" = "$meta" ] && ok "the generated metadata is unchanged (the withdrawal is the override alone)" || bad "the withdrawal changed the app's metadata"
    if flatpak info --system --show-permissions "$papp" 2>&1 | grep -qx 'shared=.*network'; then
        bad "the merged permissions still show network after the withdrawal"
    else
        ok "the merged permissions (metadata and override) no longer show network"
    fi
    now="$(sandbox_net "$papp" "$port")"
    echo "sandbox after: $now"
    case "$now" in *"connect=no"*) ok "the next launch cannot connect: the network is withdrawn";; *) bad "the sandbox still connects after the withdrawal: '$now'";; esac

    [ "$(store_call ResetPermissions s "$papp" | parse status)" = ok ] && ok "ResetPermissions by root" || bad "ResetPermissions"
    [ -z "$(flatpak override --system --show "$papp")" ] && ok "the reset left no override" || bad "an override is left: $(override_text "$papp")"
    [ "$(flatpak info --system --show-metadata "$papp" 2>&1)" = "$meta" ] && ok "the metadata is unchanged after the reset" || bad "the reset changed the app's metadata"
    now="$(sandbox_net "$papp" "$port")"
    case "$now" in *"connect=yes"*) ok "the network is back after the reset";; *) bad "the network did not come back: '$now'";; esac
    kill "$listener" 2>/dev/null
    listener=""
}

if [ "$mode" = perms ]; then
    dev_mode true >/dev/null
    appid="$(pkg_id "$appid" perms)" || { bad "no perms id for $appid"; exit 1; }
    with_id "$zip" "$work/id.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
    asks_network "$work/id.play.zip" "$work/perms.play.zip" || { bad "asks_network: no copy of the sample asking for the network"; exit 1; }
    mkdir -p "$state/incoming"
    install -m 0600 "$work/perms.play.zip" "$state/incoming/vm-play-check.play.zip"
    got="$(install_wait "$state/incoming/vm-play-check.play.zip")"
    [ "$got" = ok ] && ok "the sample asking for network, multiarch and gamemode installs (developer mode)" || bad "the perms package: $got"
    have="$(flatpak info --system --show-permissions "play.$appid" 2>&1 | perm_lines)"
    if [ "$have" = "$PERMS_WANT" ]; then
        ok "flatpak info --show-permissions play.$appid is exactly the mapped set"
    else
        bad "play.$appid's permissions differ from 05 section 8's mapping"
        diff <(echo "$PERMS_WANT") <(echo "$have") | sed 's/^/    /'
    fi
    trust="/var/lib/flatpak/app/play.$appid/current/active/files/share/ruyaos/play/trust.json"
    rec="$(python3 -c '
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
print(r.get("format"), r.get("tier"), r.get("signer_id"), r.get("signer_name"), r.get("store_signed"))
' "$trust" 2>&1)"
    [ "$rec" = "1 unverified None None False" ] && ok "the trust record says format 1, unverified, no signer" || bad "trust.json: $rec"
    [ "$got" = ok ] && permission_list_checks "play.$appid"
    finish "vm-play-check perms"
fi

if [ "$mode" = launch ]; then
    launch_run launch with_id launch_checks
    finish "vm-play-check launch"
fi

if [ "$mode" = launch-windows ]; then
    launch_run launchwindows windows_pkg launch_windows_checks
    finish "vm-play-check launch-windows"
fi

if [ "$mode" = registry-cut ]; then
    launch_run registrycut windows_pkg registry_cut_checks || finish "vm-play-check registry-cut"
    [ "$fail" = 0 ] || finish "vm-play-check registry-cut"
    # The app and its data stay for the second half, whose cleanup removes them.
    trap - EXIT
    kill "$lmon" 2>/dev/null
    verdict "vm-play-check registry-cut"
    echo "    THE MACHINE GOES OFF in 3 s; boot the same disk again and run: $0 registry-after"
    (sleep 3; echo o > "$sysrq") </dev/null >/dev/null 2>&1 &
    exit 0
fi

if [ "$mode" = bundled ]; then
    launch_run bundled bundled_newest_pkg bundled_checks
    finish "vm-play-check bundled"
fi

if [ "$mode" = exit-codes ]; then
    launch_run exitcodes exit_pkg exit_codes_checks
    finish "vm-play-check exit-codes"
fi

if [ "$mode" = exit-codes-windows ]; then
    launch_run exitcodeswindows exit_windows_pkg exit_codes_windows_checks
    finish "vm-play-check exit-codes-windows"
fi

# The packages: all made from one copy with this run's id, before anything is signed (RUY-879).
appid="$(run_id "$appid")" || { bad "no run id for $appid"; exit 1; }
with_id "$zip" "$work/run.play.zip" "$appid" || { bad "with_id: no copy of the sample with the id $appid"; exit 1; }
cp "$work/run.play.zip" "$work/unsigned.play.zip"
(cd "$work" && "$pack" keygen a >/dev/null && "$pack" keygen b >/dev/null) || bad "ruya-pack keygen"
for k in a b; do
    cp "$work/run.play.zip" "$work/signed-$k.play.zip"
    "$pack" sign "$work/signed-$k.play.zip" --key "$work/$k.key" >/dev/null || bad "ruya-pack sign with key $k"
done
python3 - "$work/signed-a.play.zip" "$work/tampered.play.zip" "$work/bomb.play.zip" <<'PY'
import sys, zipfile
src, tampered, bomb = sys.argv[1:4]
zin = zipfile.ZipFile(src)
with zipfile.ZipFile(tampered, "w", zipfile.ZIP_STORED) as z:
    for i in zin.infolist():
        b = zin.read(i.filename)
        if i.filename.endswith("play.json") and i.filename.count("/") <= 1:
            b = b.rstrip() + b"\n "  # still the same manifest, no longer the signed bytes
        z.writestr(i, b)
zin = zipfile.ZipFile(src)  # re-opened: writestr changed the ZipInfo objects above (Python 3.14: "Overlapped entries")
with zipfile.ZipFile(bomb, "w", zipfile.ZIP_DEFLATED) as z:
    for i in zin.infolist():
        if i.filename.endswith(("play.json", "play.files")):
            z.writestr(i, zin.read(i.filename))
    with z.open("payload/bomb.bin", "w", force_zip64=True) as f:
        chunk = bytes(1 << 20)
        for _ in range(4096):  # 4 GiB of zeros, a few MiB compressed
            f.write(chunk)
PY

# The drives: one as ruya-devices mounts it, one without noexec.
truncate -s 256M "$work/usb.img" && mkfs.vfat -n PLAYCHECK "$work/usb.img" >/dev/null
truncate -s 64M "$work/loose.img" && mkfs.vfat -n PLAYLOOSE "$work/loose.img" >/dev/null
uid="$(id -u ruya-shell)"
mount -o loop,nosuid,nodev,noexec,uid="$uid" "$work/usb.img" "$usb" || bad "mounting the check drive"
mount -o loop,nosuid,nodev,uid="$uid" "$work/loose.img" "$loose" || bad "mounting the loose drive"
cp "$work"/unsigned.play.zip "$work"/signed-a.play.zip "$work"/signed-b.play.zip "$work"/tampered.play.zip "$work"/bomb.play.zip "$usb/"
cp "$work/signed-a.play.zip" "$loose/"
sync

srcs="$(call ListSources | parse sources)"
for p in unsigned signed-a signed-b tampered bomb; do
    echo "$srcs" | grep -qx "$usb/$p.play.zip" && ok "ListSources lists $p.play.zip" || bad "ListSources lacks $p.play.zip: $srcs"
done
echo "$srcs" | grep -q "^$loose/" && bad "ListSources lists a drive mounted without noexec" || ok "ListSources skips a drive mounted without noexec"
st="$(call Inspect s "$loose/signed-a.play.zip" | parse status)"
[ "$st" = unknown-source ] && ok "Inspect on a drive without noexec is unknown-source" || bad "Inspect on a drive without noexec: $st"
st="$(inspect_clean "$usb/signed-a.play.zip" ok)"
[ "$st" = ok ] && ok "Inspect of a USB package is ok, no internal fault" || bad "Inspect of a USB package: $st"
# RUY-1038: the art Inspect returns is a copy under /run/ruya-play/inspect that only the shell reads
# (the vetted files in ruya-play-work are root's); a profile user is refused.
art="$(call Inspect s "$usb/signed-a.play.zip" | parse artpaths | tr -d '\r')"
[ -n "$art" ] && ok "Inspect of a USB package returns art paths" || bad "Inspect of a USB package returned no art"
for p in $art; do
    case "$p" in /run/ruya-play/inspect/inspect-*/*) ;; *) bad "art path $p is not under /run/ruya-play/inspect"; continue ;; esac
    as_shell head -c 16 "$p" >/dev/null 2>&1 && ok "ruya-shell reads $p" || bad "ruya-shell cannot read $p"
    runuser -u nobody -- head -c 16 "$p" >/dev/null 2>&1 && bad "nobody can read $p" || ok "nobody is refused $p"
done
# RUY-914: Inspect serves signer_name (the manifest's developer name) only beside a verified key.
rec="$(call Inspect s "$usb/signed-a.play.zip")"
name="$(echo "$rec" | parse key signer_name)"; dev="$(echo "$rec" | parse key developer)"
keyid="$(echo "$rec" | parse key signer_key_id)"
if [ -n "$name" ] && [ "$name" = "$dev" ] && [ -n "$keyid" ]; then
    ok "Inspect of a signed package: signer_name is the developer name, with the key"
else
    bad "Inspect of a signed package: signer_name '$name', developer '$dev', key '$keyid'"
fi
name="$(call Inspect s "$usb/unsigned.play.zip" | parse key signer_name)"
[ -z "$name" ] && ok "Inspect of an unsigned package serves no signer_name" || bad "Inspect of an unsigned package: signer_name '$name'"
st="$(call Inspect s /etc/shadow | parse status)"
[ "$st" = unknown-source ] && ok "Inspect of a path that is no candidate is unknown-source" || bad "Inspect /etc/shadow: $st"
st="$(as_shell busctl --system --json=short call "$svc" "$obj" "$svc" Install 'sa{sv}' "$usb/signed-a.play.zip" 0 | parse status)"
[ "$st" = forbidden ] && ok "Install without admin_approved is forbidden" || bad "Install without admin_approved: $st"

refused() { # <name> <package> <status>
    apps_before="$(flatpak list --system --app --columns=application | grep -c '^play\.')"
    got="$(install_wait "$usb/$2.play.zip")"
    [ "$got" = "$3" ] && ok "$1 is $3" || bad "$1: $got (want $3)"
    leftovers && ok "$1: nothing left in staging/" || bad "$1: staging/ is not empty"
    apps_after="$(flatpak list --system --app --columns=application | grep -c '^play\.')"
    [ "$apps_before" = "$apps_after" ] && ok "$1: no app was installed" || bad "$1: the installation changed"
}

dev_mode false >/dev/null
refused "an unsigned package without developer mode" unsigned needs-developer-mode
refused "a package changed after signing" tampered bad-signature
pid="$(pid_of)"
got="$(install_wait "$usb/bomb.play.zip")"
case "$got" in ok|timeout|call-failed) bad "the zip bomb: $got" ;; *) ok "the zip bomb is refused ($got)" ;; esac
[ "$(pid_of)" = "$pid" ] && systemctl is-active -q ruya-play.service && ok "the service survived the bomb" || bad "the service restarted or died on the bomb"
leftovers && ok "the bomb left nothing in staging/" || bad "the bomb left files in staging/"

got="$(install_wait "$usb/signed-a.play.zip")"
[ "$got" = ok ] && ok "the signed sample installs" || bad "the signed sample: $got"
flatpak list --system --app --columns=application | grep -qx "play.$appid" && ok "flatpak list --system has play.$appid" || bad "play.$appid is not in flatpak list --system"
flatpak info --system --show-metadata "play.$appid" 2>/dev/null | grep -q '^command=/app/launcher/bin/ruya-play-launch' && ok "the generated metadata runs the launcher" || bad "the generated metadata has no launcher command"
[ "$(generation "$state/state/installed.json" "$appid")" -ge 1 ] 2>/dev/null && ok "the install stamped a metadata generation" || bad "installed.json has no metadata generation for $appid"
recommit_check "$appid"
clock_ahead_check "$appid"
n=0; listed=""
while [ "$n" -lt 20 ]; do
    listed="$(as_shell busctl --system --json=short call org.ruyaos.Library1 /org/ruyaos/Library1 org.ruyaos.Library1 ListItems s "" | parse items)"
    echo "$listed" | grep -qx "flatpak:play.$appid" && break
    sleep 1; n=$((n + 1))
done
echo "$listed" | grep -qx "flatpak:play.$appid" && ok "Library1 lists flatpak:play.$appid" || bad "Library1 does not list flatpak:play.$appid (RUY-876: its item ids are flatpak:<id>)"
profile="$(busctl --system call org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ListProfiles | grep -o '"p[0-9]*"' | head -1 | tr -d '"')"
if [ -n "$profile" ]; then
    # Started, then stopped and waited for (RUY-1318): the cleanup removes the app, and a running one is refused
    # (app-running, RUY-1265).
    lprof="$profile"
    start_monitor
    start_app "play.$appid" 1 && stop_wait "play.$appid" 1
else
    echo "SKIP: no profile on this VM: Session1.Launch of play.$appid not run (create one in the shell first; this check creates none)"
fi
refused "the same id signed by another key" signed-b different-developer

mkdir -p "$state/incoming"
install -m 0600 "$work/signed-a.play.zip" "$state/incoming/vm-play-check.play.zip"
st="$(inspect_clean "$state/incoming/vm-play-check.play.zip" "")"
[ "$st" = ok ] && ok "Inspect of a download in incoming/ (root 0600) is ok, no internal fault" || bad "Inspect of a download in incoming/: $st"

helper_checks "$usb/signed-a.play.zip"

if [ -n "${TESTBIN:-}" ]; then
    for t in "$TESTBIN"/toctou-* "$TESTBIN"/modes-* "$TESTBIN"/jobs-*; do
        [ -x "$t" ] || continue
        case "$t" in *.d) continue ;; esac
        "$t" --include-ignored >/dev/null 2>&1 && ok "core test $(basename "$t")" || bad "core test $(basename "$t")"
    done
else
    echo "SKIP: TESTBIN not set: the Unix-only core tests (toctou.rs, modes.rs) did not run here"
fi
avc_checks
webp_checks

finish "vm-play-check"
