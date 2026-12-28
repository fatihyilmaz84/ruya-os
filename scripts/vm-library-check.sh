#!/usr/bin/env bash
# modes: added addedjudge check choicejudge clean firstparty guestid home homejudge homesteps iconfolder iconjudge image imagejudge installations installedjudge installjudge madeprofile play playid playjudge playwith pwjudge readsjudge romlink romlinkjudge roms romsjudge runners runnersjudge scanjudge security seed steam steamids views viewsjudge viewssteps
# needs: profile home installations playwith runners steam views
# (installations reads the signed-in profile's Library, RUY-137; steam signs that profile in and makes its second one itself, RUY-1102; home, runners and views make one of their own, whose data ruya-library keeps across a restart, ADR-062; vm-queue.ps1 reads this line)
# Checks ruya-library (org.ruyaos.Library1, T-112 / T-163 / T-183) inside a running VM, as root. It builds a
# tiny signed Flatpak repository (one runtime, a game and an app, no download, like
# vm-store-check.sh), adds it through Store1, installs and uninstalls through Store1 and watches
# Library1 over the system bus. Copy and run:
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-library-check.sh root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-wait.sh scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/   (check, play, firstparty, home, views)
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-library-check.sh [check|seed|security|clean]
#   check     the whole cycle (install, title, update without Rescan, ItemsChanged, uninstall,
#             refused callers), cleans up after (also when it stops early: an exit trap, T-193).
#             RUY-458 (ADR-063): the installed game and app get an art.icon by themselves, a WebP in
#             /var/cache/ruyaos/library-art (2750 ruya-library:ruya-shell, the file 640) that ruya-shell reads and
#             nobody and a profile user do not; the update gives another path and the old file goes; a restart of
#             ruya-library has the icon again and starts no picture helper; the uninstall removes the file.
#             `iconfolder <app id>` (part of check, RUY-2119): without the picture folder ruya-library starts, lists
#             that app without an icon and says so in the journal; the folder is made again and the icon is back.
#             RUY-2145 (ADR-064): at once after the install, the update and the uninstall InstalledApps is "ok" and has
#             the app in the commit flatpak deployed, made by "remote:<the test remote>" (then not at all), and
#             InstalledAppsChanged follows each. `play` has the unsigned sample with no maker.
#             `installedjudge <app id> <commit> <maker>` judges InstalledApps (busctl --json=short) on stdin;
#             an empty commit: the app must not be in it
#             `iconjudge <app id>` judges the icon of that app in ListItems (busctl --json=short) on stdin
#   seed      leaves the test game and app installed, for a screenshot of the shell (clean removes;
#             a seed that failed cleans up itself)
#   clean     removes the test remote, apps and repository
#   play      RUY-852: installs the .play sample through Play1 (developer mode, from incoming/),
#             then Library1 must list it with play true, its title, the art of its package as
#             paths ruya-shell can read, genres, a tier when ruya-play wrote trust.json, no
#             play_signer_key_id (the sample installs unsigned) and play_screenshots equal to the
#             screenshots its play.json declares, in order, as paths ruya-shell can read (RUY-886);
#             removes the sample and puts developer mode back (also on a failure). The sample is
#             installed as "<its id>_library" (RUY-877), so this passes after vm-play-check.sh in
#             any order.
#             vm-library-check.sh play [/root/hello-play-native.play.zip]  (the sample as for
#             vm-play-check.sh; copy vm-play-check.sh next to this script, its `withid` mode
#             writes the package's new id, RUY-878); `playid <id>` prints the id the play mode
#             installs under (host fixtures); `playjudge <id> [screenshots [key id]]` reads ListItems as busctl --json=short on stdin
#             (host fixtures, scripts/test-vm-checks.sh)
#   runners   RUY-959: Library1 ListRunners (as ruya-shell) lists the image's GE-Proton with its
#             kind and version; then the .play sample is installed as for `play` and a profile's
#             runner choice for it (SetRunnerChoice "system") is stored in
#             /var/lib/ruyaos/library/<profile>.json (a kept profile the check makes and removes), survives `systemctl restart ruya-library`
#             and is cleared by "package" (no file left); an unknown choice is "invalid", an id that
#             is not installed "unknown". Removes the sample after.
#             Needs a profile (vm-goto.ps1 home, admin PIN 1234), which makes the check's own.
#             vm-library-check.sh runners [/root/hello-play-native.play.zip]
#             `runnersjudge` judges ListRunners as busctl --json=short on stdin (host fixtures);
#             `choicejudge <choice>` judges a GetRunnerChoice reply (busctl's text, `ss "ok" "<choice>"`:
#             the contract returns status and choice) on stdin, PASS when it is ok with that choice
#   steam     RUY-1056 (ADR-045): a Steam folder in the first profile's home (two games, a Proton tool,
#             a manifest that is a link); signed in as that profile ListItems has exactly the two steam:
#             items, also while a second profile is in front, whose own list has none; PutProfileItems from
#             ruya-shell is AccessDenied; ruya-library keeps ProtectHome=yes; after
#             `systemctl restart ruya-library` the items come back without a sign-in: ListItems is
#             "reading" first and then "ok" (ADR-065), ItemsChanged follows, and "ok" still comes, without
#             the games, when the reader fails (a drop-in for the profile's run-*.service makes it wait 3 s, so
#             that a poll sees "reading", and then fail; removed after); a unit with the
#             reader's properties starts in the profile's manager, with its systemd-analyze --user
#             security; and as the reader's unit (RUY-1102) a write to the home and to /run/user/<uid>
#             fails on a read-only file system and socket() of every family ends the process.
#             Needs a profile (vm-goto.ps1 home, admin PIN 1234); makes a second one when there is
#             none and removes it, and the folder, after (also on a failure).
#             `steamids` prints the steam: ids of a ListItems reply (busctl's text) on stdin (host fixtures);
#             `readsjudge [reader's ms]` judges the statuses of ListItems after a restart, one a line, on stdin (host fixtures);
#             `scanjudge` judges the sandbox probe's output on stdin (host fixtures)
#   installations  RUY-137: one game, two installations. Installs the test game (Flatpak, through Store1) and the
#             .play sample (as for `play`), signs in the first profile, links them (LinkInstallations as
#             ruya-shell: one game under the Flatpak's id, confidence confirmed), sets the Flatpak as the
#             preferred one (SetPreferredInstallation: the game's launch is the Flatpak's), finds both in
#             /var/lib/ruyaos/library/<profile>.json (format 7), restarts ruya-library and finds the
#             state back, then UnlinkInstallation splits
#             them (two games, nothing of them left in the file). Removes both after (also on a failure).
#             vm-library-check.sh installations [/root/hello-play-native.play.zip] (vm-play-check.sh next
#             to it, as for `play`). Needs a profile (vm-goto.ps1 home, admin PIN 1234).
#             `installjudge linked <a> <b> <preferred>` | `installjudge apart <a> <b>` judges ListItems as
#             busctl --json=short on stdin (host fixtures)
#   roms      RUY-144 (ADR-048 point 7): vm-roms-check.sh seed plants a two-disc set (an m3u, two cues and
#             their bins) and a single file in GameData1 and restarts ruya-gamedata; within 30 s Library1
#             (as ruya-shell) lists each entry as exactly ONE game "rom:<entry-id>" of one installation:
#             source rom, kind game, launch "" (no Play yet), available, the set with rom_members 5 and
#             rom_discs 2, the file 1 and 1, rom_system nes with a display name; the journal has the
#             library's "N ROM entries (0 left out)" line; after vm-roms-check.sh clean (another restart)
#             both leave the list. vm-roms-check.sh must be next to this script (vm-queue.ps1 copies it);
#             its policy mode checks that ruya-library may call ListEntries only.
#             `romsjudge present|gone <set id> <single id>` judges ListItems as busctl --json=short on stdin
#             (host fixtures)
#   added     RUY-1880 (Recently added): a Flatpak installed and a ROM imported after the service's first reads have
#             `added` above 0 (the time ruya-library first saw them: the check's start or later), the image's own apps
#             (`flatpak list --installation=ruyaos`) 0 (the baseline), and a restart of ruya-library keeps every value.
#             vm-roms-check.sh must be next to this script. `addedjudge <floor> <id>=<zero|new>` (up to four ids) judges ListItems
#             as busctl --json=short on stdin (host fixtures)
#   romlink   RUY-1985 (ADR-039 amendment, ADR-048 A13.2): a .play port and the ROM entry its requires.rom names are
#             linked both ways in ListItems. vm-roms-check.sh seed chip8 plants a small file as the one chip8 entry;
#             vm-play-check.sh rompkg (the one packaging of a ROM-door port: samples/hello-recomp's play.json and art, chip8 in
#             payload/) writes a package whose requires.rom names that file's SHA-1, ruya-pack builds it and it is
#             installed as the play mode installs the sample (developer mode, "<id>_library"). As ruya-shell, within
#             60 s the port's game serves play_rom_system chip8, its system name, the name "RomLink test ROM" and
#             play_rom_matches ["rom:<entry>"], play_rom_match_labels with that dump's label "Test, Rev 1" (RUY-2023),
#             and the entry's game rom_ports ["flatpak:play.<id>"] and a rom_size;
#             after vm-roms-check.sh clean the port has no match, the entry is gone and ItemsChanged fired; seeded
#             again, the link is back. Removes the port, the entry and its files after (also on a failure).
#             vm-library-check.sh romlink [/root/hello-recomp-package.zip [/root/ruya-pack]]; needs chip8
#             (env PLAY_CHIP8, else next to this script; without it exit 2, SKIPPED), vm-play-check.sh and
#             vm-roms-check.sh next to it. `romlinkjudge linked|apart <port app id> <entry id>` judges ListItems as
#             busctl --json=short on stdin (host fixtures)
#   playwith  RUY-1413 (ADR-048 A13.1-2): vm-roms-check.sh seed plants its two nes entries; two emulator Flatpaks
#             (TestEmu declares x-ruya-systems "nes", TestEmu2 "snes, nes") and an app with a malformed value
#             ("nes,../x": no candidate) are installed through Store1. As ruya-shell: PlayWithCandidates of the
#             single entry lists exactly the two emulators; PlayWith is "no_app" (two, none chosen);
#             SetPlayWith system:nes TestEmu gives origin "system" and the profile's file is format 7 with
#             play_with; SetPlayWith of the item for all profiles gives "item_all" and writes
#             all-profiles.console.json (ruya-library's, 0600); a temporary guest (CreateGuest, with the profile
#             signed in) gets "not_allowed" for an all-profiles SetPlayWith and the console file is unchanged;
#             both choices survive `systemctl restart ruya-library`;
#             a non-candidate app and a malformed key are "invalid". As ruya-library, Profiles1 ListGuests and
#             ListProfiles are allowed and its ActiveProfile AccessDenied (its allow-list). Clears its choices, removes the apps and the
#             entries after (also on a failure). Needs a profile (vm-goto.ps1 home) and vm-roms-check.sh next to it.
#             `pwjudge <status> <app> <origin>` judges a PlayWith reply (busctl's text, `sss ...`) on stdin,
#             `guestid` prints the id of an "ok" CreateGuest reply (`ssu "ok" "<id>" <n>`) on stdin (host fixtures)
#   image     RUY-1454 (ADR-048 A15.6): Library1 lists the image's own Flatpak installation `ruyaos` beside
#             --system. Without a `ruyaos` installation (no installations.d file; no image has one before
#             RUY-1368): flatpak's message says it is missing, Rescan and ListItems answer, and the journal
#             has no "Flatpak list unavailable" line. Then it makes a TEMPORARY installation named ruyaos
#             (/etc/flatpak/installations.d/ruyaos.conf with a marker line, Path under the check's work
#             folder), installs the test game and app in it and the game system-wide too: ListItems holds
#             the game ONCE (in both) and the app (image only); after the game leaves the image's
#             installation it is still listed (the system's); after the app leaves it is gone. The service
#             watches /var/lib/flatpak only, so each change here is followed by Rescan. Removes the
#             installation file, folder, apps and remote after (also on a failure). On an image that HAS
#             the installation (RUY-1368) it checks that every app of `flatpak list --installation=ruyaos`
#             and of --system is listed once, and makes nothing. The temporary installation's files are not
#             under /usr/lib/ruyaos/flatpak, where the service reads desktop entries and metainfo of the
#             image's apps, so titles are not judged here.
#             `imagejudge <app id>...` judges ListItems as busctl --json=short on stdin: each id in exactly
#             one record with one flatpak installation (host fixtures); an argument `<app id>=<title>` also
#             judges the record's title
#   firstparty  RUY-1855: the REAL installation of the image (no fixture installation: it needs an image with
#             RUY-1368's installation, like duplicate-id of vm-session-check.sh) lists the first-party app:
#             /etc/flatpak/installations.d/ruyaos.conf is tmpfiles' link to /usr/share/ruyaos/flatpak/ruyaos.conf,
#             `flatpak list --installation=ruyaos` has org.ruyaos.RomManager and Library1 ListItems (as
#             ruya-shell) holds flatpak:org.ruyaos.RomManager once with the title "ROM Manager" (what the
#             shell's Apps section shows) and an art.icon as in check. Then the Dell's case: the link (and its folder, when it is then empty) is
#             removed, flatpak no longer finds the installation, a Rescan lists no first-party app and the
#             journal has ruya-library's warning (it found no installation); `systemd-tmpfiles --create
#             /usr/lib/tmpfiles.d/ruyaos.conf` (what the boot unit does for this file, without its --remove
#             lines) makes the link again and a Rescan lists the app once more. The folder and link are made again whatever happens (exit trap).
#             Needs no profile and no fixture app.
#   home      RUY-1879: the Home calls as ruya-shell, on a kept profile the check makes and removes (never signed in): GetHome is the
#             default Home (three rows, nothing pinned or hidden) and leaves no file. With the test game and app
#             installed, PinItem, MovePin, UnpinItem, SetItemHidden (hide and show), SetHomeRowHidden and MoveHomeRow
#             are "ok", each sends one HomeChanged with the profile's id (busctl monitor) and is in GetHome; a repeated
#             PinItem sends none. They are in the profile's file (ruya-library's, 0600) and back after `systemctl restart
#             ruya-library`; an id no profile has gets the default Home; an item that is not installed is "unknown";
#             undone, the file is gone. Needs a profile (vm-goto.ps1 home, admin PIN 1234), which makes the check's own.
#             `madeprofile` makes such a profile and removes it again (host fixtures). `homejudge <rows> <pinned> <hidden>` judges a GetHome reply
#             (busctl --json=short) on stdin: ids separated by commas, a hidden row as "-<id>"; `homesteps <item> <item>
#             <monitor log>` runs the calls alone (both for the host fixtures)
#   views     RUY-1914: the calls of the library views as ruya-shell, on a kept profile the check makes and removes (never signed
#             in): GetViews has none and leaves no file. SetView of Games and of Apps is "ok", each sends one ViewsChanged
#             with the profile's id (busctl monitor) and is in GetViews; the same view again sends none; an unknown sort is
#             "invalid" and changes nothing; the default view removes the page's. They are in the profile's file
#             (ruya-library's, 0600) and back after `systemctl restart ruya-library`; an id no profile has gets none; the
#             file goes with the profile. Needs a profile (vm-goto.ps1 home, admin PIN 1234), which makes the check's own.
#             `viewsjudge <views>` judges a GetViews reply (busctl --json=short) on stdin: pages by name, separated by
#             spaces, each `<page>=<sources>/<systems>/<query>/<sort>/<size>`, a list's values separated by commas;
#             `viewssteps <monitor log>` runs the calls alone (both for the host fixtures)
#   security  see vm-security-check.sh (unit hardening)
# Boot the VM with plain smoke-test.ps1 -Keep (or -Work -Keep for the screenshot).
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
svc=org.ruyaos.Library1
path=/org/ruyaos/Library1
ifc=org.ruyaos.Library1
store=org.ruyaos.Store1
spath=/org/ruyaos/Store1
game=${fixture_ns}.TestGame
notes=${fixture_ns}.TestNotes
rt=${fixture_ns}.TestRuntime
remote=ruyaos-libtest
work=/var/lib/ruya-library-test
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

as_shell() { runuser -u ruya-shell -- "$@"; }
# in_front: the signed-in profile, "" for nobody.
in_front() { busctl --system get-property org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ActiveProfile 2>/dev/null | cut -d'"' -f2; }
# list_items [profile]: Library1's answer for it (ADR-065); for the signed-in one without an argument.
list_items() { as_shell busctl --system call "$svc" "$path" "$ifc" ListItems s "${1-$(in_front)}"; }
rescan() { as_shell busctl --system call "$svc" "$path" "$ifc" Rescan s "$(in_front)"; }
# The text keys of one item's record as busctl's text prints them ("title" s "Test Game"), one per line:
# read from the JSON reply, so a game's nested installations (RUY-137) never mix with another record.
record_of() {
    list_items_json | python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
for rec in (json.load(sys.stdin).get("data") or ["", []])[1]:
    if val(rec.get("id")) == sys.argv[1]:
        for k, v in sorted(rec.items()):
            if isinstance(v, dict) and v.get("type") == "s":
                print("\"%s\" s \"%s\"" % (k, v["data"]))
' "flatpak:$1"
}
# --- RUY-458: an installed Flatpak's icon ----------------------------------------------------------
icon_dir="${LIBRARY_ART_DIR:-/var/cache/ruyaos/library-art}"
# icon_path <app id>: ListItems (busctl --json=short) on stdin -> the art.icon of flatpak:<app id>, "" without one
icon_path() {
    python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = (json.load(sys.stdin).get("data") or ["", []])[1]
except ValueError:
    recs = []
for rec in recs:
    if val(rec.get("id")) == "flatpak:" + sys.argv[1]:
        print((val(rec.get("art")) or {}).get("icon", ""))
' "$1"
}
# icon_other <app id> <path>: the app has an icon now, and another one than <path>; it is in $icon_now
icon_other() {
    icon_now="$(list_items_json 2>/dev/null | icon_path "$1")"
    [ -n "$icon_now" ] && [ "$icon_now" != "$2" ]
}
no_file() { [ ! -e "$1" ]; }
# icon_judge <app id> <path>: the path is a checked picture's, a WebP the shell can read and no player can
icon_judge() {
    local name="${2#"$icon_dir"/}" got user
    if [ "$name" != "$2" ] && echo "$name" | grep -Eq '^flatpak-[0-9a-f]{64}\.webp$'; then ok "art.icon of $1 is a checked picture's path"
    else bad "art.icon of $1 is '$2'"; return; fi
    got="$(stat -c '%a %U %G' "$icon_dir" 2>&1)"
    [ "$got" = "2750 ruya-library ruya-shell" ] && ok "$icon_dir is $got" || bad "$icon_dir is '$got', want 2750 ruya-library ruya-shell"
    got="$(stat -c '%a %U %G' "$2" 2>&1)"
    [ "$got" = "640 ruya-library ruya-shell" ] && ok "the icon is $got" || bad "the icon is '$got', want 640 ruya-library ruya-shell"
    [ "$(as_shell head -c 12 "$2" 2>/dev/null | tr -d '\0' | grep -ac '^RIFF.*WEBP$')" = 1 ] && ok "ruya-shell reads it, a WebP" || bad "ruya-shell reads no WebP from $2"
    for user in nobody $(getent passwd | cut -d: -f1 | grep -E '^ruya-p[0-9]+$' | head -1); do
        runuser -u "$user" -- head -c 1 "$2" >/dev/null 2>&1 && bad "$user can read the icon" || ok "$user cannot read the icon"
    done
}

# icon_folder_check <app id>: a missing picture folder costs the pictures, never the library (RUY-2119)
icon_folder_check() {
    local since
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    icon_folder_gone=1
    rm -rf "${icon_dir:?}"
    systemctl restart ruya-library && systemctl is-active --quiet ruya-library && ok "ruya-library starts without $icon_dir" || bad "ruya-library does not start without $icon_dir"
    wait_for 60 no_icons_said "$since" && ok "and says so in the journal" || bad "no line about the missing $icon_dir in the journal"
    list_items_json | grep -q "\"flatpak:$1\"" && ok "it lists $1" || bad "$1 is not listed without $icon_dir"
    icon_other "$1" "" && bad "$1 has the icon '$icon_now' without $icon_dir" || ok "$1 has no icon"
    icon_folder_back
    wait_for 60 icon_other "$1" "" && ok "with the folder the icon is back" || bad "no icon after $icon_dir was made again"
}
no_icons_said() { journalctl -u ruya-library --since "$1" -o cat --no-pager 2>/dev/null | grep -qF "ruya-library: no icons, $icon_dir does not open"; }
icon_folder_back() {
    [ -n "${icon_folder_gone:-}" ] || return 0
    systemd-tmpfiles --create --prefix="$icon_dir" && systemctl restart ruya-library && icon_folder_gone="" || bad "$icon_dir was not made again"
}

signals() { local n; n="$(grep -c "\"member\":\"${1:-ItemsChanged}\"" "$work/signals.log" 2>/dev/null)"; echo "${n:-0}"; }

# installed_judge <app id> <commit> <maker>: InstalledApps on stdin has the app in that build, or not at all
installed_judge() {
    python3 -c '
import json, sys
app, commit, maker = sys.argv[1:]
try:
    status, rows = json.load(sys.stdin)["data"]
except (ValueError, KeyError, TypeError):
    status, rows = "no reply", []
got = [r[1:] for r in rows if r[0] == app]
want = [["system", commit, maker]] if commit else []
print("PASS" if status == "ok" and got == want else f"FAIL: status {status}, {app} is {got}, want {want}")
' "$1" "$2" "$3"
}
# installed_verdict <app id> <commit> <maker>: the verdict on the reply on stdin
installed_verdict() {
    local out
    out="$(installed_judge "$1" "$2" "$3")"
    [ "$out" = PASS ] && ok "InstalledApps has $1 in ${2:-no} build, made by '$3'" || bad "InstalledApps: ${out#FAIL: }"
}
installed_answers() {
    installed_json="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" InstalledApps 2>&1)"
    [[ "$installed_json" == *'"data":["ok"'* ]]
}
# installed_now <app id> <maker>: the first complete answer agrees with flatpak about the app ("failed" is right
# while Store1's job still works on it)
installed_now() {
    wait_for 30 installed_answers || true
    installed_verdict "$1" "$(flatpak info --system --show-commit "$1" 2>/dev/null)" "$2" <<< "$installed_json" # not a pipe: $fail must survive
}
installed_told() { [ "$(signals InstalledAppsChanged)" -gt "$1" ]; }
# installed_changed <count before>: the signal came since
installed_changed() { wait_for 30 installed_told "$1" && ok "InstalledAppsChanged fired" || bad "no InstalledAppsChanged"; }

# make_app <id> <name> <categories> [systems]: an app with a desktop entry in the repository. Every call
# builds the directory from scratch (build-finish refuses one that is already finalized), so a
# second call exports a new commit on `stable`.
make_app() {
    local id="$1" name="$2" cats="$3" dir="$work/app-$1"
    rm -rf "$dir"
    mkdir -p "$dir/files/bin" "$dir/files/share/applications" "$dir/files/share/metainfo" "$dir/var"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=hello\n' "$id" "$rt" "$rt" > "$dir/metadata"
    printf '#!/bin/sh\necho hello\n' > "$dir/files/bin/hello"; chmod 755 "$dir/files/bin/hello"
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=hello\nCategories=%s\n' "$name" "$cats" > "$dir/files/share/applications/$id.desktop"
    # Its icon, a square of one colour that comes from the name: a renamed version has another one (RUY-458).
    local icons="$dir/files/share/icons/hicolor/256x256/apps"
    mkdir -p "$icons"
    python3 -c '
import hashlib, struct, sys, zlib
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
row = b"\0" + hashlib.sha256(sys.argv[1].encode()).digest()[:3] * 256
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 256, 256, 8, 2, 0, 0, 0))
                        + chunk(b"IDAT", zlib.compress(row * 256)) + chunk(b"IEND", b""))
' "$name" > "$icons/$id.png" || return 1
    # make_app's optional 4th argument: the x-ruya-systems value of an emulator (RUY-1413).
    local custom=""
    [ -n "${4:-}" ] && custom="<custom><value key=\"x-ruya-systems\">$4</value></custom>"
    cat > "$dir/files/share/metainfo/$id.metainfo.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$id</id>
  <name>$name</name>
  <summary>A tiny app for the library check</summary>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>MIT</project_license>
  <developer_name>RuyaOS</developer_name>
  <description><p>Nothing to see.</p></description>
  $custom
</component>
EOF
    flatpak build-finish --command=hello "$dir" || return 1
    flatpak build-export $sign "$work/repo" "$dir" stable || return 1
}

build_repo() {
    rm -rf "$work"; mkdir -p "$work/gpg" "$work/rt/usr/share/ruya-test" "$work/rt/files" "$work/rt/var"
    chmod 700 "$work/gpg"
    gpg --homedir "$work/gpg" --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "ruya-library-test <test@example.org>" default default never >/dev/null 2>&1 || return 1
    key="$(gpg --homedir "$work/gpg" --list-keys --with-colons | awk -F: '/^pub/ {k=$5} END {print k}')"
    echo hello > "$work/rt/usr/share/ruya-test/hello"
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$rt" "$rt" "$rt" > "$work/rt/metadata"
    sign="--gpg-sign=$key --gpg-homedir=$work/gpg"
    flatpak build-export --runtime $sign "$work/repo" "$work/rt" stable || return 1
    make_app "$game" "Test Game" "Game;ArcadeGame;" || return 1
    make_app "$notes" "Test Notes" "Utility;" || return 1
    flatpak build-update-repo $sign "$work/repo" || echo "(build-update-repo warned: appstream data may be missing)"
    {
        printf '[Flatpak Repo]\nTitle=Library check\nUrl=file://%s/repo\n' "$work"
        printf 'GPGKey=%s\n' "$(gpg --homedir "$work/gpg" --export "$key" | base64 -w0)"
    } > "$work/test.flatpakrepo"
}

# add_remote <app id>...: the test repository as a source; returns once Store1 knows each app the caller installs.
add_remote() {
    local out id n=0
    out="$(busctl --system call "$store" "$spath" "$store" AddRemote ss "$remote" "file://$work/test.flatpakrepo")"
    case "$out" in 's "ok"') ok "AddRemote of the test repository by root";; *) bad "AddRemote: $out"; return 1;; esac
    # The catalogue is read again in the background, and Install needs the app in it. An earlier mode's apps of the same ids
    # can still be in it (Store1 does not hear a source removed with flatpak), so every app to be installed is asked for.
    for id in "$@"; do
        until as_shell busctl --system call "$store" "$spath" "$store" GetApp s "$id" 2>/dev/null | grep -q '^sa{sv} "ok"'; do
            [ "$n" -lt 90 ] || { bad "$id is not in the store catalogue $n s after AddRemote"; return 1; }
            sleep 1; n=$((n + 1))
        done
    done
    echo "the test apps were in the store catalogue after about $n s"
}

# install_app <id>: queue through Store1 as ruya-shell
install_app() {
    local out
    out="$(as_shell busctl --system call "$store" "$spath" "$store" Install sssas "$1" "" "" 0)"
    case "$out" in 'ss "ok"'*) ok "Install $1 queued";; *) bad "Install $1: $out"; return 1;; esac
}

# wait_listed <id> <yes|no> <seconds>: until ListItems has (or has not) flatpak:<id>
wait_listed() {
    local n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        if list_items | grep -q "\"flatpak:$1\""; then [ "$2" = yes ] && { echo "$n"; return 0; }
        else [ "$2" = no ] && { echo "$n"; return 0; }; fi
        sleep 1; n=$((n + 1))
    done
    return 1
}

# wait_record <id> <text> <seconds>: until the item's record contains <text> (no Rescan is sent)
wait_record() {
    local n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        if record_of "$1" | grep -q "$2"; then echo "$n"; return 0; fi
        sleep 1; n=$((n + 1))
    done
    return 1
}

# --- RUY-852: a .play app in the library -----------------------------------------------------------
play_svc=org.ruyaos.Play1
play_obj=/org/ruyaos/Play1
play_state=/var/lib/ruya-play
play_id=""
play_dev=""

# play_fields <app id>: ListItems (busctl --json=short) on stdin -> one "key=value" line per fact of
# the item flatpak:play.<id>, read by key; "found=no" when it is not listed. The art is
# "art.<role>=<path>".
play_fields() {
    python3 -c '
import json, sys
want = "flatpak:play." + sys.argv[1]
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
doc = json.load(sys.stdin)
for rec in (doc.get("data") or ["", []])[1]:
    if val(rec.get("id")) != want:
        continue
    print("found=yes")
    for k in ("play", "title", "controller", "play_tier", "play_signer", "play_signer_key_id",
              "play_runner", "play_runner_source", "play_runner_tested", "play_resolve_error"):
        if k in rec:
            v = val(rec[k])
            print("%s=%s" % (k, str(v).lower() if isinstance(v, bool) else v))
    if "genres" in rec:
        print("genres=%s" % ",".join(val(rec["genres"])))
    if "players" in rec:
        print("players=%s-%s" % tuple(val(rec["players"])))
    for role, path in sorted((val(rec.get("art")) or {}).items()):
        print("art.%s=%s" % (role, path))
    for i, path in enumerate(val(rec.get("play_screenshots")) or []):
        print("shot.%d=%s" % (i, path))
    sys.exit(0)
print("found=no")
' "$1"
}

# judge_readable <app id> <what> <path>: the path lies in the app's deployment and ruya-shell can read it
judge_readable() {
    case "$3" in
        /var/lib/flatpak/app/play."$1"/*|"${PLAY_FIXTURE_ROOT:-/nonexistent}"/*) ;;
        *) bad "$2 is outside the deployment: $3"; return ;;
    esac
    as_shell test -r "$3" && ok "ruya-shell can read $2" || bad "ruya-shell cannot read $2: $3"
}

# judge_signer_key_id <fields> <expected key id>: play_signer_key_id is absent when the expected id
# is empty (an unsigned sample), else it is exactly that id (32 hex, 05 section 9)
judge_signer_key_id() {
    local got
    got="$(echo "$1" | sed -n 's/^play_signer_key_id=//p')"
    if [ -z "$2" ]; then
        [ -z "$got" ] && ok "an unsigned sample has no play_signer_key_id" || bad "play_signer_key_id is '$got' for an unsigned sample"
    else
        [ "$got" = "$2" ] && echo "$got" | grep -Eq '^[0-9a-f]{32}$' && ok "play_signer_key_id is the signer's key id" || bad "play_signer_key_id is '$got', not $2"
    fi
}

# judge_screenshots <app id> <fields> <expected count>: play_screenshots lists the sample's
# screenshots (the 1080p files, screenshot-<n>-1080.*, n rising), as paths ruya-shell can read;
# the key is absent when the sample has none
judge_screenshots() {
    local shots n=0 line path name idx prev=-1 ordered=yes
    shots="$(echo "$2" | grep '^shot\.' || true)"
    [ -n "$shots" ] && n="$(echo "$shots" | wc -l)"
    [ "$n" = "$3" ] && ok "play_screenshots lists $3 screenshot(s)" || { bad "play_screenshots lists $n, the sample has $3"; return; }
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        path="${line#*=}"; name="${path##*/}"
        idx="$(echo "$name" | sed -n 's/^screenshot-\([0-9]\{1,\}\)-1080\..*$/\1/p')"
        { [ -n "$idx" ] && [ "$idx" -gt "$prev" ]; } || ordered=no
        [ -n "$idx" ] && prev="$idx"
        judge_readable "$1" "screenshot ${line%%=*}" "$path"
    done <<< "$shots"
    [ "$ordered" = yes ] && ok "the screenshots are the 1080p files in order" || bad "the screenshots are not screenshot-<n>-1080 files in rising order"
}

# judge_runner <fields>: the sample is a native game, so the launcher's own resolution
# (ruya-library's dry run, RUY-903) has no runner for it and nothing to refuse. A play_resolve_error
# here means ruya-library could not read the deployment the way the launcher will (the sentence is
# printed), a play_runner* key that the resolution invented a runner.
judge_runner() {
    local err
    err="$(echo "$1" | sed -n 's/^play_resolve_error=//p')"
    [ -z "$err" ] && ok "the launch would not refuse the sample (no play_resolve_error)" || bad "play_resolve_error for the sample: $err"
    echo "$1" | grep -q '^play_runner' && bad "a native sample has a play_runner key" || ok "a native sample has no play_runner keys"
}

# play_judge <app id> [screenshots in the sample] [expected signer key id]: ListItems on stdin;
# PASS/FAIL lines, sets $fail
play_judge() {
    local f line role path
    f="$(play_fields "$1")"
    echo "$f"
    echo "$f" | grep -q '^found=yes$' && ok "play.$1 is in ListItems" || { bad "play.$1 is not in ListItems"; return; }
    echo "$f" | grep -q '^play=true$' && ok "the item says play true" || bad "play is not true"
    echo "$f" | grep -q '^title=.\+' && ok "the item has the title from play.json" || bad "no title"
    echo "$f" | grep -q '^genres=' && ok "the item lists genres" || bad "no genres key"
    echo "$f" | grep -q '^art\.icon=' && ok "the art has the icon role" || bad "no icon in the art"
    while IFS= read -r line; do
        role="${line#art.}"; role="${role%%=*}"; path="${line#*=}"
        judge_readable "$1" "the $role art" "$path"
    done < <(echo "$f" | grep '^art\.')
    judge_signer_key_id "$f" "${3:-}"
    judge_screenshots "$1" "$f" "${2:-0}"
    judge_runner "$f"
    # A tier is present only when ruya-play wrote trust.json; when it is there it is a known one.
    if echo "$f" | grep -q '^play_tier='; then
        echo "$f" | grep -Eq '^play_tier=(official|developer|unverified)$' && ok "the tier is a known one" || bad "unknown tier"
    else
        echo "(no play_tier: trust.json is not written yet, or unreadable)"
    fi
}

# The id the play mode installs the sample under (RUY-877): vm-play-check.sh's one id-suffix rule.
play_pkg_id() { bash "$(dirname "$0")/vm-play-check.sh" pkgid "$1" library; }

# play_install <zip>: installs the sample through Play1 under its own id; sets $play_id and
# $shots (the screenshots its play.json declares). Returns 1 (with a FAIL line) when it did not.
play_install() {
    local zip="$1" out job n line playcheck
    [ -f "$zip" ] || { bad "no sample at $zip"; return 1; }
    playcheck="$(dirname "$0")/vm-play-check.sh"
    [ -f "$playcheck" ] || { bad "no $playcheck: copy vm-play-check.sh next to this script"; return 1; }
    # The sample's id and the number of screenshots its play.json declares (the sample installs unsigned).
    { read -r play_id; read -r shots; } < <(python3 - "$zip" <<'PY'
import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
name = next(n for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1)
m = json.loads(z.read(name))
print(m["id"])
print(len(m.get("art", {}).get("screenshots", [])))
PY
)
    play_dev="$(busctl --system --json=short call "$play_svc" "$play_obj" "$play_svc" GetDeveloperMode | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print("true" if d and d[0]=="ok" and d[1] else "false")')"
    busctl --system call "$play_svc" "$play_obj" "$play_svc" SetDeveloperMode 'ba{sv}' true 1 admin_approved b true >/dev/null || { bad "cannot turn developer mode on"; return 1; }
    mkdir -p "$play_state/incoming"
    # RUY-877: its own id ("<id>_library"), so vm-play-check.sh's records for the sample's id never
    # meet this unsigned install (ruya-play keeps a signer's trust record after an uninstall).
    play_id="$(play_pkg_id "$play_id")" || { bad "no package id for the sample $play_id"; return 1; }
    # The one id rewrite lives in vm-play-check.sh (RUY-878), which sits next to this script.
    bash "$playcheck" withid "$zip" "$play_state/incoming/vm-library-check.play.zip" "$play_id" \
        || { bad "$playcheck withid: no copy of the sample with the id $play_id"; return 1; }
    chmod 0600 "$play_state/incoming/vm-library-check.play.zip"
    out="$(busctl --system --json=short call "$play_svc" "$play_obj" "$play_svc" Install 'sa{sv}' "$play_state/incoming/vm-library-check.play.zip" 1 admin_approved b true)"         || { bad "Play1.Install failed"; return 1; }
    job="$(echo "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; print(d[1] if len(d)>1 else "")')"
    n=0
    while [ "$n" -lt 300 ]; do
        line="$(busctl --system --json=short call "$play_svc" "$play_obj" "$play_svc" ListJobs | python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
for j in (json.load(sys.stdin).get("data") or [[]])[0]:
    if val(j.get("id")) == sys.argv[1]:
        print(val(j.get("state")), val(j.get("status")))
' "$job")"
        case "$line" in finished\ *) break ;; esac
        sleep 1; n=$((n + 1))
    done
    [ "$line" = "finished ok" ] && ok "the sample installs" || { bad "the sample install: ${line:-timeout}"; return 1; }
    n=0
    until list_items_json | play_fields "$play_id" | grep -q '^found=yes$' || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
}

# play_check <zip>
play_check() {
    local json
    play_install "$1" || return
    json="$(list_items_json)"
    play_judge "$play_id" "$shots" "" <<< "$json" # not a pipe: $fail must survive
    wait_lib
    installed_now "play.$play_id" ""
}

# runners_judge: Library1 ListRunners as busctl --json=short on stdin. Every runner has a family,
# a kind and a version; the image's GE-Proton (family proton-ge, kind proton) is one of them.
runners_judge() {
    local f
    f="$(python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
data = json.load(sys.stdin).get("data") or [[]]
for r in data[0]:
    r = {k: val(v) for k, v in r.items()}
    print("\t".join(str(r.get(k) or "") for k in ("family", "kind", "version", "licence", "source_url")))
')"
    echo "$f"
    [ -n "$f" ] && ok "ListRunners lists $(echo "$f" | wc -l) runner(s)" || { bad "ListRunners lists no runner"; return; }
    echo "$f" | awk -F'\t' '$1 == "" || $2 == "" || $3 == "" { bad = 1 } END { exit bad }' && ok "every runner has a family, a kind and a version" || bad "a runner without a family, kind or version"
    echo "$f" | awk -F'\t' '$1 == "proton-ge" && $2 == "proton" && $3 ~ /^GE-Proton/ { found = 1 } END { exit !found }' && ok "the image's GE-Proton is listed" || bad "no proton-ge runner of kind proton with a GE-Proton version"
}

choice_of() { as_shell busctl --system call "$svc" "$path" "$ifc" GetRunnerChoice ss "$1" "$2"; }
# choice_judge <choice>: a GetRunnerChoice reply on stdin (two strings, status and choice) is ok with <choice>.
choice_judge() { [ "$(cat)" = "ss \"ok\" \"$1\"" ]; }
# choice_is <profile> <id> <choice>
choice_is() { choice_of "$1" "$2" 2>/dev/null | choice_judge "$3"; }
set_choice() { as_shell busctl --system call "$svc" "$path" "$ifc" SetRunnerChoice sss "$1" "$2" "$3"; }

# runners_check <zip>
runners_check() {
    local id prof file n=0 got listing
    listing="$(mktemp)"
    as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListRunners > "$listing" 2>&1 || bad "ListRunners failed: $(cat "$listing")"
    runners_judge < "$listing"
    rm -f "$listing"
    play_install "$1" || return
    id="flatpak:play.$play_id"
    profile_make "Check Runners" || return
    prof="$made_profile"; file=/var/lib/ruyaos/library/$prof.json
    got="$(set_choice "$prof" "$id" system)"
    [ "$got" = 's "ok"' ] && ok "SetRunnerChoice system: ok" || bad "SetRunnerChoice system: $got"
    choice_is "$prof" "$id" system && ok "GetRunnerChoice: system" || bad "GetRunnerChoice: $(choice_of "$prof" "$id")"
    [ "$(stat -c '%U %a' "$file" 2>/dev/null)" = "ruya-library 600" ] && ok "the choice is in $file (ruya-library, 0600)" || bad "$file: $(stat -c '%U %a' "$file" 2>&1)"
    systemctl restart ruya-library
    until choice_is "$prof" "$id" system || [ "$n" -ge 30 ]; do sleep 1; n=$((n + 1)); done
    choice_is "$prof" "$id" system && ok "the choice survives a restart of ruya-library" || bad "after a restart GetRunnerChoice: $(choice_of "$prof" "$id")"
    [ "$(set_choice "$prof" "$id" proton)" = 's "invalid"' ] && ok "an unknown choice is invalid" || bad "SetRunnerChoice proton: $(set_choice "$prof" "$id" proton)"
    [ "$(set_choice "$prof" "flatpak:play.not.installed" system)" = 's "unknown"' ] && ok "an id that is not installed is unknown" || bad "SetRunnerChoice of no item: $(set_choice "$prof" "flatpak:play.not.installed" system)"
    [ "$(set_choice "$prof" "$id" package)" = 's "ok"' ] && choice_is "$prof" "$id" package && ok "package clears the choice" || bad "SetRunnerChoice package: $(choice_of "$prof" "$id")"
    [ ! -e "$file" ] && ok "no choice left, no file" || bad "$file is left"
}
list_items_json() { as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListItems s "$(in_front)"; }

# --- steam (RUY-1056, ADR-045): the per-profile Steam reader
# steam_ids: the distinct "steam:<digits>" item ids of a ListItems reply (busctl's text) on stdin, sorted.
steam_ids() { grep -o '"steam:[0-9]*"' | tr -d '"' | sort -u; }
# The reader's unit properties, as spawner::PROFILE_SCAN_PROPERTIES in ruya-session has them
# (test-vm-checks.sh keeps the two the same): the security report and the sandbox probe run in a unit
# built like the reader's.
scan_properties="MemoryMax=512M TasksMax=16 NoNewPrivileges=yes PrivateNetwork=yes ProtectSystem=strict ProtectHome=read-only PrivateTmp=yes SystemCallFilter=@system-service SystemCallFilter=~@network-io MemoryDenyWriteExecute=yes LockPersonality=yes RestrictNamespaces=yes CapabilityBoundingSet= PrivatePIDs=yes ProtectControlGroups=yes TemporaryFileSystem=/dev/shm KillSignal=SIGKILL"
# The reader's RuntimeMaxSec, spawner::PROFILE_SCAN_RUNTIME_SECS (test-vm-checks.sh keeps the two the same).
scan_runtime=20
# The sandbox probe (RUY-1102), run as the reader's unit: a write to the home and to /run/user/<uid>,
# a read of the home, and socket() of four families (python3 imports socket first, the control). RUY-2219: a signal to
# the user's manager ($other, a line steam_check puts before the probe), a file planted in the host's /dev/shm, and
# cgroup.freeze of the unit itself and of the user's app.slice opened for writing (nothing is written).
scan_shm=/dev/shm/ruya-scan-probe
scan_probe='ulimit -c 0
for d in "home=$HOME" "runuser=/run/user/$(id -u)"; do
    f="${d#*=}/.ruya-scan-probe"
    if err="$( { : > "$f"; } 2>&1 )"; then rm -f "$f"; echo "write ${d%%=*}: written"
    else case "$err" in *"Read-only file system"*) echo "write ${d%%=*}: read-only";; *) echo "write ${d%%=*}: other: $err";; esac; fi
done
ls -d "$HOME/." >/dev/null 2>&1 && echo "read home: ok" || echo "read home: failed"
python3 -c "import socket" >/dev/null 2>&1; echo "python: rc$?"
for fam in AF_UNIX AF_INET AF_INET6 AF_NETLINK; do
    python3 -c "import socket, sys; f = getattr(socket, sys.argv[1]); socket.socket(f, socket.SOCK_RAW if f == socket.AF_NETLINK else socket.SOCK_DGRAM).close()" "$fam" >/dev/null 2>&1
    echo "socket $fam: rc$?"
done
kill -0 "$other" 2>/dev/null && echo "signal: sent" || echo "signal: no such process"
[ -e '"$scan_shm"' ] && echo "shm: shared" || echo "shm: its own"
u="$(id -u)"
for c in "unit=$(cut -d: -f3 /proc/self/cgroup)" "apps=/user.slice/user-$u.slice/user@$u.service/app.slice"; do
    if err="$( { : >> "/sys/fs/cgroup${c#*=}/cgroup.freeze"; } 2>&1 )"; then echo "freeze ${c%%=*}: open"
    else case "$err" in *"Read-only file system"*) echo "freeze ${c%%=*}: read-only";; *) echo "freeze ${c%%=*}: other: $err";; esac; fi
done'
# scan_judge: judges the probe's output on stdin (host fixtures in test-vm-checks.sh). Both writes must
# fail on a read-only file system, the home must still read, and every socket() must end python3 by
# SIGSYS (rc159: the system-call filter's kill), after a python3 that only imports socket ran (rc0). No signal reaches
# another process, /dev/shm is its own and no cgroup.freeze opens for writing (RUY-2219).
scan_judge() {
    local out ok=1 d fam
    out="$(cat)"
    for d in home runuser; do
        echo "$out" | grep -qx "write $d: read-only" || { echo "FAIL: a write to the $d as the reader's unit: $(echo "$out" | grep "^write $d" || echo 'not tried')"; ok=0; }
    done
    echo "$out" | grep -qx 'read home: ok' || { echo "FAIL: the reader's unit cannot read the home"; ok=0; }
    echo "$out" | grep -qx 'python: rc0' || { echo "FAIL: python3 does not run in the reader's unit: $(echo "$out" | grep '^python')"; ok=0; }
    for fam in AF_UNIX AF_INET AF_INET6 AF_NETLINK; do
        echo "$out" | grep -qx "socket $fam: rc159" || { echo "FAIL: socket($fam) in the reader's unit: $(echo "$out" | grep "^socket $fam:" || echo 'not tried')"; ok=0; }
    done
    echo "$out" | grep -qx 'signal: no such process' || { echo "FAIL: the reader's unit can signal another process of the user: $(echo "$out" | grep '^signal' || echo 'not tried')"; ok=0; }
    echo "$out" | grep -qx 'shm: its own' || { echo "FAIL: the reader's unit has the host's /dev/shm: $(echo "$out" | grep '^shm' || echo 'not tried')"; ok=0; }
    for d in unit apps; do
        echo "$out" | grep -qx "freeze $d: read-only" || { echo "FAIL: cgroup.freeze ($d) opened for writing as the reader's unit: $(echo "$out" | grep "^freeze $d" || echo 'not tried')"; ok=0; }
    done
    [ "$ok" = 1 ] && echo "PASS: as the reader's unit the home and /run/user are read-only, the home reads, socket() of every family ends the process, no other process, shared memory or cgroup.freeze is in reach"
    [ "$ok" = 1 ]
}
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
# sign_in <profile>: SwitchTo with no PIN, then the dev PIN 1234 when a PIN is asked; prints the reply.
sign_in() {
    local out
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" "" 2>&1)"
    case "$out" in *'"wrong-pin"'*|*'"pin-required"'*) out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" 1234 2>&1)";; esac
    echo "$out"
}
# The kept profile a mode made for itself and the admin that made it. State stored for an id no profile has does not
# outlive a restart of ruya-library (ADR-062), so a mode that restarts it needs a real one.
made_profile=""
made_admin=""
# profile_make <name>: a kept standard profile without a PIN, made by the first profile (the admin, dev PIN 1234).
profile_make() {
    local out
    made_admin="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"' | head -1)"
    [ -n "$made_admin" ] || { bad "a profile is needed (vm-goto.ps1 home)"; return 1; }
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$made_admin" 1234 2 name s "$1" role s standard "" 2>&1)"
    case "$out" in 'ssuu "ok" '*) made_profile="$(echo "$out" | cut -d'"' -f4)";; esac
    [ -n "$made_profile" ] && ok "CreateProfile made $made_profile ($1)" || { bad "CreateProfile $1: $out"; return 1; }
}
# profile_unmake: removes it, when there is one. DeleteProfile refuses the active profile: then the admin signs in first.
profile_unmake() {
    local out
    [ -n "$made_profile" ] || return 0
    out="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>&1)"
    [ "$out" = "s \"$made_profile\"" ] && sign_in "$made_admin" >/dev/null
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$made_admin" 1234 "$made_profile" 2>&1)"
    case "$out" in 'suu "ok"'*) ok "DeleteProfile $made_profile: the check's profile is removed";; *) bad "DeleteProfile $made_profile: $out";; esac
    made_profile=""
}
# wait_steam <expected ids, one per line, or ""> <seconds> <profile>: until its list is whole ("ok") and its Steam ids
# are exactly those; prints the seconds it took.
wait_steam() {
    local n=0 out
    while [ "$n" -lt "$2" ]; do   # vmt-wait: RUY-2050 a counted poll
        out="$(list_items "$3" 2>/dev/null)"
        [[ "$out" == 'saa{sv} "ok" '* ]] && [ "$(echo "$out" | steam_ids)" = "$1" ] && { echo "$n"; return 0; }
        sleep 1; n=$((n + 1))
    done
    return 1
}
# statuses <profile> <seconds>: the status of ListItems at each poll, one a line, until "ok"; a poll without an answer
# (the service is starting) has none.
statuses() {
    local end=$((SECONDS + $2)) out
    while [ "$SECONDS" -lt "$end" ]; do   # vmt-wait: RUY-2091 polls without a pause: "reading" is short
        out="$(list_items "$1" 2>/dev/null | cut -d'"' -f2)"
        [ -n "$out" ] && echo "$out"
        [ "$out" = ok ] && return 0
    done
    return 1
}
# reader_ms <profile> <since>: how long ruya-session says the profile's last reader since then took or needed to fail, in
# ms; "" when it says nothing.
reader_ms() {
    journalctl --sync
    journalctl -b -u ruya-session --since "@$2" --no-pager -o cat | sed -nE "s/.*the Steam reader of $1 (took|failed after) ([0-9]+) ms.*/\2/p" | tail -1
}
# reads_judge [reader's ms]: those statuses on stdin. PASS when the first answers are "reading" and then one is "ok", and
# also when all are "ok" while the journal says that the reader ended in under a second: it was over before the first poll,
# so no poll could see "reading". Else FAIL: <why>.
reads_judge() {
    local seen
    seen="$(uniq | tr '\n' ' ')"
    [ "$seen" = "reading ok " ] && { echo PASS; return 0; }
    [ "$seen" = "ok " ] && [[ "${1:-}" =~ ^[0-9]+$ ]] && [ "$1" -lt 1000 ] && { echo PASS; return 0; }
    echo "FAIL: ListItems said '${seen% }' and the reader took '${1:-}' ms, want 'reading ok'"
    return 1
}
# --- reader drop-in begin (test-vm-checks.sh runs this block)
# reader_slow <user> <exit code>: a drop-in for each unit systemd-run names in the user's manager (the reader is one): 3 s
# pass before it starts, so polls see "reading"; with an exit code other than 0 it then fails. Made as the user, so nothing in
# the user's runtime folder is root's.
reader_user=""
reader_made=()   # the folders that were not there, outermost first
reader_slow() {
    local dir
    [ "$reader_user" = "$1" ] || reader_mend
    reader_user="$1"
    dir="${READER_RUN:-/run/user}/$(id -u "$1")/systemd"
    for dir in "$dir" "$dir/user" "$dir/user/run-.service.d"; do
        [ -d "$dir" ] || { runuser -u "$1" -- mkdir "$dir" && reader_made+=("$dir"); }
    done
    printf "[Service]\nExecStartPre=/usr/bin/sh -c 'sleep 3; exit %s'\n" "$2" | runuser -u "$1" -- tee "$dir/ruya-check.conf" >/dev/null
    systemctl --user --machine="$1@.host" daemon-reload
}
# reader_mend: removes the drop-in and the folders made for it (one that is in use by now stays, the user's own).
reader_mend() {
    local n
    [ -n "$reader_user" ] || return 0
    rm -f "${READER_RUN:-/run/user}/$(id -u "$reader_user")/systemd/user/run-.service.d/ruya-check.conf"
    for ((n = ${#reader_made[@]} - 1; n >= 0; n--)); do rmdir "${reader_made[$n]}" 2>/dev/null; done
    systemctl --user --machine="$reader_user@.host" daemon-reload
    reader_made=(); reader_user=""
}
# --- reader drop-in end
steam_manifest() { # <appid> <name> <StateFlags>
    printf '"AppState"\n{\n\t"appid"\t\t"%s"\n\t"name"\t\t"%s"\n\t"StateFlags"\t\t"%s"\n\t"LastPlayed"\t\t"1700000000"\n}\n' "$1" "$2" "$3"
}
# What the steam mode made in the profile's home (removed by the exit trap).
steam_made=()
steam_clean() {
    reader_mend
    rm -f "$scan_shm"
    [ "${#steam_made[@]}" -gt 0 ] && rm -rf "${steam_made[@]}"
    steam_made=()
    profile_unmake
}
steam_check() {
    local ids me other user home apps out before t0 s want seen
    ids="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"')"
    me="$(echo "$ids" | head -1)"; other="$(echo "$ids" | grep -v "^$me\$" | head -1)"
    [ -n "$me" ] || { bad "a profile is needed (vm-goto.ps1 home)"; exit 1; }
    if [ -z "$other" ]; then
        # The VM queue's fresh disk has the one profile vm-goto.ps1 made (admin, PIN 1234): a second
        # one for the switch, removed by the exit trap.
        profile_make "Check Steam" || exit 1
        other="$made_profile"
    fi
    user="ruya-$me"; home="$(getent passwd "$user" | cut -d: -f6)"
    [ -d "$home" ] || { bad "no home for $user"; exit 1; }
    echo "--- a Steam folder in $me's home: two games, a Proton tool and a linked manifest"
    [ -e "$home/.local/share/Steam" ] && { bad "$home/.local/share/Steam exists already: not touched"; exit 1; }
    apps="$home/.local/share/Steam/steamapps"
    steam_made=("$home/.local/share/Steam" "$home/linked-manifest.acf")
    runuser -u "$user" -- mkdir -p "$apps"
    steam_manifest 70 "Half-Life" 4 | runuser -u "$user" -- tee "$apps/appmanifest_70.acf" >/dev/null
    steam_manifest 220 "Half-Life 2" 4 | runuser -u "$user" -- tee "$apps/appmanifest_220.acf" >/dev/null
    steam_manifest 1493710 "Proton Experimental" 4 | runuser -u "$user" -- tee "$apps/appmanifest_1493710.acf" >/dev/null
    steam_manifest 400 "Portal" 4 | runuser -u "$user" -- tee "$home/linked-manifest.acf" >/dev/null
    runuser -u "$user" -- ln -s "$home/linked-manifest.acf" "$apps/appmanifest_400.acf"
    mkdir -p "$work"
    stdbuf -oL busctl --system --json=short monitor "$svc" > "$work/signals.log" 2>&1 &
    mon=$!
    sleep 2

    echo "--- signed in as $me: exactly the two games"
    out="$(sign_in "$me")"
    case "$out" in 'suu "ok"'*) ok "$me signed in";; *) bad "SwitchTo $me: $out"; exit 1;; esac
    # When $me was in front already the sign-in changed nothing: Rescan asks for its scan (ProfileScanWanted).
    rescan >/dev/null
    want="$(printf 'steam:220\nsteam:70')"
    s="$(wait_steam "$want" 40 "$me")" && ok "ListItems has steam:70 and steam:220 after about $s s (no Proton tool, no linked manifest)" || bad "the Steam items of $me: $(list_items "$me" | steam_ids | tr '\n' ' ')"
    journalctl -b -u ruya-session --no-pager -o cat | grep -a -E "Steam reader of $me took|Steam items of $me put" | tail -2

    echo "--- $other in front: each profile's list is its own"
    out="$(sign_in "$other")"
    case "$out" in 'suu "ok"'*) ok "$other signed in";; *) bad "SwitchTo $other: $out";; esac
    s="$(wait_steam "" 60 "$other")" && ok "no Steam item for $other after about $s s" || bad "Steam items for $other: $(list_items "$other" | steam_ids | tr '\n' ' ')"
    [ "$(list_items "$me" | steam_ids)" = "$want" ] && ok "the list of $me still has its two games" || bad "$me's Steam items while $other is in front: $(list_items "$me" | steam_ids | tr '\n' ' ')"

    echo "--- the root-only member is refused to ruya-shell"
    if out="$(as_shell busctl --system call "$svc" "$path" "$ifc" PutProfileItems ss "$me" '{"version":1,"items":[]}' 2>&1)"; then
        bad "ruya-shell could call PutProfileItems: $out"
    else
        case "$out" in *"ccess denied"*|*AccessDenied*) ok "PutProfileItems from ruya-shell: AccessDenied";; *) bad "PutProfileItems from ruya-shell failed otherwise: $out";; esac
    fi

    echo "--- ruya-library reads no home"
    [ "$(systemctl show -p ProtectHome --value ruya-library)" = yes ] && ok "ruya-library has ProtectHome=yes" || bad "ProtectHome: $(systemctl show -p ProtectHome --value ruya-library)"

    echo "--- a restarted ruya-library gets $me's items back without a sign-in"
    out="$(sign_in "$me")"
    wait_steam "$want" 40 "$me" >/dev/null || bad "$me's items did not come back on the sign-in"
    reader_slow "$user" 0
    before="$(signals)"
    # milliseconds: with whole seconds the fast reader of the sign-in just before could count as this one
    t0="$(date +%s.%3N)"
    systemctl restart ruya-library
    seen="$(statuses "$me" 60)"
    out="$(echo "$seen" | reads_judge "$(reader_ms "$me" "$t0")")"
    [ "$out" = PASS ] && ok "after the restart ListItems is reading, then ok" || bad "after the restart: ${out#FAIL: }"
    s="$(wait_steam "$want" 5 "$me")" && ok "the two games are back with it, no sign-in" || bad "after the restart: $(list_items "$me" | steam_ids | tr '\n' ' ')"
    sleep 1
    [ "$(signals)" -gt "$before" ] && ok "ItemsChanged fired at the end of the reads" || bad "no ItemsChanged at the end of the reads"
    journalctl -b -u ruya-session --since "@$t0" --no-pager -o cat | grep -a -E "Steam reader|Steam items" | tail -3

    echo "--- a reader that fails: ok still comes, with what is known"
    reader_slow "$user" 1
    before="$(signals)"
    t0="$(date +%s.%3N)"
    systemctl restart ruya-library
    seen="$(statuses "$me" 40)"   # under the 45 s after which the service ends a read by itself
    out="$(echo "$seen" | reads_judge "$(reader_ms "$me" "$t0")")"
    [ "$out" = PASS ] && ok "ListItems is reading, then ok" || bad "with a reader that fails: ${out#FAIL: }"
    [ -z "$(list_items "$me" | steam_ids)" ] && ok "without the games nobody could read" || bad "Steam items from a reader that failed: $(list_items "$me" | steam_ids | tr '\n' ' ')"
    sleep 1
    [ "$(signals)" -gt "$before" ] && ok "ItemsChanged fired" || bad "no ItemsChanged after the failed read"
    journalctl -b -u ruya-session --since "@$t0" --no-pager -o cat | grep -a -q "the Steam reader of $me failed" && ok "the journal names the failure" || bad "ruya-session did not say that the reader failed"
    reader_mend
    rescan >/dev/null
    s="$(wait_steam "$want" 40 "$me")" && ok "the reader works again: the games are back after about $s s" || bad "after the repair: $(list_items "$me" | steam_ids | tr '\n' ' ')"
    kill "$mon" 2>/dev/null; mon=""

    echo "--- the reader's unit hardening (a unit built like it, in $me's manager)"
    local props=() p uid
    for p in $scan_properties; do props+=("--property=$p"); done
    systemd-run --user --machine="$user@.host" --quiet --unit=ruya-scan-security-check --property=RemainAfterExit=yes "${props[@]}" -- /bin/true \
        && ok "a unit with every reader property starts (none refused by the user manager)" || bad "the user manager refused a reader property (see the journal)"
    uid="$(id -u "$user")"
    runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$uid" systemd-analyze --user security ruya-scan-security-check.service | tail -3
    systemctl --user --machine="$user@.host" stop ruya-scan-security-check.service >/dev/null 2>&1

    echo "--- the reader's sandbox holds (RUY-1102, RUY-2219): as its unit, in $me's manager"
    # The controls: outside the unit the same user signals its manager and sees the planted file.
    other="$(systemctl show -p MainPID --value "user@$uid.service")"
    runuser -u "$user" -- touch "$scan_shm"
    # A MainPID of 0 (no manager) would signal the caller's own group.
    [ "${other:-0}" -gt 1 ] && runuser -u "$user" -- kill -0 "$other" && [ -e "$scan_shm" ] && ok "control: $user signals its manager ($other) and $scan_shm is planted" || bad "control: $user cannot signal its manager ($other) or $scan_shm is not there"
    # The probe goes in on stdin (--pipe): the manager expands $ in a unit's command line.
    printf 'other=%s\n%s\n' "$other" "$scan_probe" | systemd-run --user --machine="$user@.host" --pipe --wait --quiet --collect --no-ask-password \
        "--property=RuntimeMaxSec=$scan_runtime" "${props[@]}" -- /bin/bash -s 2>&1 | scan_judge || fail=1
}

# --- RUY-137: one game, several installations ------------------------------------------------------
# install_judge linked <a> <b> <preferred> | apart <a> <b>: ListItems (busctl --json=short) on stdin.
# linked: one record holds both installations, under the id <a> (the anchor), confidence "confirmed",
# only <preferred> is marked preferred and the record's launch is its; no other record holds either.
# apart: each is a game of its own (a record with its id and that one installation). Prints PASS or
# FAIL: <why>.
install_judge() {
    python3 -c '
import json, sys
mode, a, b = sys.argv[1:4]
pref = sys.argv[4] if len(sys.argv) > 4 else ""
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = (json.load(sys.stdin).get("data") or ["", []])[1]
except ValueError:
    recs = None
def installs(r):
    return [{k: val(x) for k, x in i.items()} for i in (val(r.get("installations")) or [])]
def holding(x):
    return [r for r in recs if any(i.get("id") == x for i in installs(r))]
why = []
if recs is None:
    why.append("no ListItems reply")
elif mode == "linked":
    both = [r for r in recs if {a, b} <= {i.get("id") for i in installs(r)}]
    if len(both) != 1:
        why.append("%d records hold both" % len(both))
    else:
        r = both[0]
        if val(r.get("id")) != a:
            why.append("the game is %s, not %s" % (val(r.get("id")), a))
        if val(r.get("confidence")) != "confirmed":
            why.append("confidence %s" % val(r.get("confidence")))
        chosen = [i.get("id") for i in installs(r) if i.get("preferred")]
        if chosen != [pref]:
            why.append("preferred %s, not %s" % (chosen, pref))
        launch = [i.get("launch") for i in installs(r) if i.get("id") == pref]
        if [val(r.get("launch"))] != launch:
            why.append("launch %s is not the launch of %s" % (val(r.get("launch")), pref))
    if len(holding(a)) != 1 or len(holding(b)) != 1:
        why.append("an installation in more than one record")
elif mode == "apart":
    for x in (a, b):
        h = holding(x)
        if len(h) != 1 or val(h[0].get("id")) != x or len(installs(h[0])) != 1:
            why.append("%s is not a game of its own" % x)
else:
    why.append("unknown mode %s" % mode)
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$@"
}

# install_verdict <mode> <a> <b> [preferred]: install_judge's answer as a PASS or FAIL line (installjudge).
install_verdict() {
    local out
    out="$(install_judge "$@")"
    [ "$out" = PASS ] && ok "install_judge $1: the records agree" || bad "install_judge $1: ${out#FAIL: }"
}

# installs_are <mode> <a> <b> [preferred] <seconds>: until install_judge passes; prints its last line.
installs_are() {
    local n=0 last secs="${*: -1}" args=("${@:1:$#-1}")
    while :; do
        last="$(list_items_json 2>/dev/null | install_judge "${args[@]}")"
        [ "$last" = PASS ] || [ "$n" -ge "$secs" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    echo "$last"
    [ "$last" = PASS ]
}

install_call() { as_shell busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }
installs_linked=""

# installations_check <zip>
installations_check() {
    local me out a b file
    me="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"' | head -1)"
    [ -n "$me" ] || { bad "a profile is needed (vm-goto.ps1 home)"; exit 1; }
    out="$(sign_in "$me")"
    case "$out" in 'suu "ok"'*) ok "$me signed in";; *) bad "SwitchTo $me: $out"; exit 1;; esac

    need_clean=1
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    add_remote "$game" || exit 1
    install_app "$game" || exit 1
    wait_listed "$game" yes 180 >/dev/null && ok "the test game is listed" || { bad "the test game never appeared"; exit 1; }
    play_install "$1" || exit 1
    a="flatpak:$game"; b="flatpak:play.$play_id"; file="/var/lib/ruyaos/library/$me.json"
    installs_are apart "$a" "$b" 5 >/dev/null && ok "two installations, two games" || bad "before the link: $(list_items_json | install_judge apart "$a" "$b")"

    echo "--- link, prefer, restart"
    out="$(install_call LinkInstallations sss "$me" "$a" "$b")"
    [ "$out" = 's "ok"' ] && { ok "LinkInstallations: ok"; installs_linked="$me $b"; } || bad "LinkInstallations: $out"
    out="$(install_call SetPreferredInstallation sss "$me" "$a" "$a")"
    [ "$out" = 's "ok"' ] && ok "SetPreferredInstallation: ok" || bad "SetPreferredInstallation: $out"
    out="$(installs_are linked "$a" "$b" "$a" 5)" && ok "one game under $a, the Flatpak preferred and launched" || bad "after the link: $out"
    grep -q '"format":7' "$file" 2>/dev/null && grep -q "$b" "$file" && grep -q "\"preferred\":{\"$a\":\"$a\"}" "$file" \
        && ok "the link and the preference are in $file (format 7)" || bad "$file: $(cat "$file" 2>&1)"
    [ "$(stat -c '%U %a' "$file" 2>/dev/null)" = "ruya-library 600" ] && ok "$file is ruya-library's, 0600" || bad "$file: $(stat -c '%U %a' "$file" 2>&1)"
    systemctl restart ruya-library
    out="$(installs_are linked "$a" "$b" "$a" 30)" && ok "the state is back after a restart of ruya-library" || bad "after the restart: $out"
    out="$(install_call SetPreferredInstallation sss "$me" "$a" "flatpak:play.not.installed")"
    [ "$out" = 's "unknown"' ] && ok "an installation that is not installed is unknown" || bad "SetPreferredInstallation of no item: $out"

    echo "--- unlink"
    out="$(install_call UnlinkInstallation ss "$me" "$b")"
    [ "$out" = 's "ok"' ] && { ok "UnlinkInstallation: ok"; installs_linked=""; } || bad "UnlinkInstallation: $out"
    out="$(installs_are apart "$a" "$b" 5)" && ok "two games again" || bad "after the unlink: $out"
    ! grep -q -e "$a" -e "$b" "$file" 2>/dev/null && ok "nothing of them is left in $file" || bad "$file still names them: $(cat "$file")"
    out="$(install_call UnlinkInstallation ss "$me" "$b")"
    [ "$out" = 's "invalid"' ] && ok "a second unlink has nothing to separate: invalid" || bad "the second UnlinkInstallation: $out"
}

# RUY-1879: home_judge <rows> <pinned> <hidden> reads a GetHome reply (busctl --json=short) on stdin: "ok" and exactly
# these rows (a hidden one as "-<id>"), pins and hidden items, each a comma separated list in order.
home_judge() {
    python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    status, home = json.load(sys.stdin)["data"]
    home = {k: val(v) for k, v in home.items()}
    got = [status, ",".join(("-" if h else "") + r for r, h in home.get("rows", [])),
           ",".join(home.get("pinned", [])), ",".join(home.get("hidden", []))]
except (ValueError, KeyError, TypeError, AttributeError):
    got = None
want = ["ok"] + sys.argv[1:4]
print("PASS" if got == want else "FAIL: %s, not %s" % (got if got else "no GetHome reply", want))
' "$@"
}

home_call() { as_shell busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }
home_of() { as_shell busctl --system --json=short call "$svc" "$path" "$ifc" GetHome s "$1" 2>/dev/null; }

# wait_for (ADR-058): lib/vm-wait.sh, next to this script (vm-queue.ps1 copies it to /root/lib/).
wait_lib() {
    local here; here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    . "$here/lib/vm-wait.sh" || { bad "lib/vm-wait.sh must be next to this script"; exit 1; }
}
# home_matches <profile> <rows> <pinned> <hidden>: home_judge on the profile's Home now; its line in $home_last.
home_matches() {
    home_last="$(home_of "$1" | home_judge "${@:2}")"
    [ "$home_last" = PASS ]
}
# home_is <seconds> <profile> <rows> <pinned> <hidden>: until home_matches; prints home_judge's last line.
home_is() {
    local home_last="" got=0
    wait_for "$1" home_matches "${@:2}" || got=1
    echo "$home_last"
    return "$got"
}

home_profile=vmhome   # no profile has this id; home_check puts the one it makes here, the fake of homesteps takes any
home_a=""; home_b=""   # the two items the check pins and hides
home_log="$work/signals.log"
home_clean() {
    local item
    for item in "$home_a" "$home_b"; do
        home_call UnpinItem ss "$home_profile" "$item" >/dev/null
        home_call SetItemHidden ssb "$home_profile" "$item" false >/dev/null
    done
    home_call SetHomeRowHidden ssb "$home_profile" continue false >/dev/null
    home_call MoveHomeRow ssu "$home_profile" added 2 >/dev/null
    home_a=""; home_b=""
}
home_signal=HomeChanged   # the signal home_step counts (the views mode: ViewsChanged)
# Those signals of the check's profile in the monitor's log.
home_signals() { grep "\"member\":\"$home_signal\"" "$home_log" 2>/dev/null | grep -c "\"data\":\[\"$home_profile\"\]"; }
# $home_want of them are there, or a host fake says it holds one back (ADR-058).
home_heard() { [ "$(home_signals)" -ge "$home_want" ] || grep -qs '"member":"withheld"' "$home_log"; }
# home_step <signals> <method> <signature> <argument>...: the call for the profile is "ok" and sends that many
# $home_signal (0 or 1) with its id. One too many that is late is counted by the next step.
home_step() {
    local out signals="$1" what="${*:4}"; shift
    what="$1 $what"
    out="$(home_call "$1" "$2" "$home_profile" "${@:3}")"
    [ "$out" = 's "ok"' ] && ok "$what: ok" || bad "$what: $out"
    home_want=$((home_want + signals))
    wait_for 10 home_heard
    out="$(home_signals)"
    [ "$out" = "$home_want" ] && ok "$what: $home_signal sent $signals times" || bad "$what: $out $home_signal for $home_profile so far, not $home_want"
    home_want="$out"
}
# home_shows <what> <rows> <pinned> <hidden>: home_judge on GetHome now (a setter's answer comes after its change).
home_shows() {
    local home_last=""
    home_matches "$home_profile" "${@:2}" && ok "GetHome: $1" || bad "GetHome: $1: ${home_last#FAIL: }"
}
# home_steps: every setter once, its answer, its signal and what GetHome says after it; $home_a and $home_b are listed.
home_steps() {
    local plain="continue,pinned,added"
    home_want="$(home_signals)"
    home_step 1 PinItem ss "$home_a"
    home_step 0 PinItem ss "$home_a"
    home_step 1 PinItem ss "$home_b"
    home_shows "the pins, the newest last" "$plain" "$home_a,$home_b" ""
    home_step 1 MovePin ssu "$home_b" 0
    home_shows "the moved pin first" "$plain" "$home_b,$home_a" ""
    home_step 1 SetItemHidden ssb "$home_a" true
    home_shows "the hidden item, still pinned" "$plain" "$home_b,$home_a" "$home_a"
    home_step 1 SetItemHidden ssb "$home_a" false
    home_shows "the item shown again" "$plain" "$home_b,$home_a" ""
    home_step 1 UnpinItem ss "$home_a"
    home_shows "one pin" "$plain" "$home_b" ""
    home_step 1 SetItemHidden ssb "$home_a" true
    home_step 1 SetHomeRowHidden ssb continue true
    home_step 1 MoveHomeRow ssu added 0
    home_shows "the rows, the pin and the hidden item" "added,-continue,pinned" "$home_b" "$home_a"
}

home_check() {
    local out file plain="continue,pinned,added"
    systemctl is-active ruya-library >/dev/null && ok "ruya-library is active" || { bad "ruya-library is not active"; exit 1; }
    profile_make "Check Home" || exit 1
    home_profile="$made_profile"; file="/var/lib/ruyaos/library/$home_profile.json"
    out="$(home_is 5 "$home_profile" "$plain" "" "")" && [ ! -e "$file" ] && ok "a profile that changed nothing has the default Home and no file" || bad "the default Home: $out, $(ls -l "$file" 2>&1)"
    need_clean=1
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    add_remote "$game" "$notes" || exit 1
    for out in "$game" "$notes"; do
        install_app "$out" || exit 1
        wait_listed "$out" yes 180 >/dev/null && ok "$out is listed" || { bad "$out never appeared"; exit 1; }
    done
    stdbuf -oL busctl --system --json=short monitor "$svc" > "$home_log" 2>&1 &
    mon=$!
    sleep 2
    home_a="flatpak:$game"; home_b="flatpak:$notes"
    home_steps
    kill "$mon" 2>/dev/null; mon=""
    [ "$(stat -c '%U %a' "$file" 2>/dev/null)" = "ruya-library 600" ] && ok "$file is ruya-library's, 0600" || bad "$file: $(stat -c '%U %a' "$file" 2>&1)"
    systemctl restart ruya-library
    out="$(home_is 30 "$home_profile" "added,-continue,pinned" "$home_b" "$home_a")" && ok "the Home is back after a restart of ruya-library" || bad "after the restart: $out"
    out="$(home_is 5 vmhome "$plain" "" "")" && ok "an id no profile has gets the default Home" || bad "the Home of an id no profile has: $out"
    out="$(home_call PinItem ss "$home_profile" "flatpak:${fixture_ns}.NotInstalled")"
    [ "$out" = 's "unknown"' ] && ok "an item that is not installed is unknown" || bad "PinItem of no item: $out"
    home_clean
    out="$(home_is 5 "$home_profile" "$plain" "" "")" && [ ! -e "$file" ] && ok "undone: the default Home again, and no file" || bad "undone: $out, $(ls -l "$file" 2>&1)"
}

# RUY-1914: views_judge <views> reads a GetViews reply (busctl --json=short) on stdin: "ok" and exactly these (viewsjudge above).
views_judge() {
    python3 -c '
import json, sys
def view(v):
    v = {k: x["data"] for k, x in v.items()}
    return "/".join([",".join(v.pop("source")), ",".join(v.pop("system")), v.pop("query"), v.pop("sort"), v.pop("size")] + sorted(v))
try:
    status, views = json.load(sys.stdin)["data"]
    got = [status, " ".join("%s=%s" % (p, view(v)) for p, v in sorted(views.items()))]
except (ValueError, KeyError, TypeError, AttributeError):
    got = None
want = ["ok", sys.argv[1]]
print("PASS" if got == want else "FAIL: %s, not %s" % (got if got else "no GetViews reply", want))
' "$1"
}
# views_match <profile> <views>: views_judge on GetViews now; its line in $views_last.
views_match() {
    views_last="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" GetViews s "$1" 2>/dev/null | views_judge "$2")"
    [ "$views_last" = PASS ]
}
# views_show <what> <views>: GetViews of the check's profile now (a setter's answer comes after its change).
views_show() {
    local views_last=""
    views_match "$home_profile" "$2" && ok "GetViews: $1" || bad "GetViews: $1: ${views_last#FAIL: }"
}
views_games="games=rom,steam/psx/two words/name/small"
# views_steps: SetView of both pages, its answers, its signals and what GetViews says after them. Games keeps $views_games.
views_steps() {
    local out games=(games 5 source as 2 rom steam system as 1 psx query s "two words" sort s name size s small)
    home_signal=ViewsChanged
    home_want="$(home_signals)"
    home_step 1 SetView 'ssa{sv}' "${games[@]}"
    home_step 0 SetView 'ssa{sv}' "${games[@]}"
    home_step 1 SetView 'ssa{sv}' apps 1 sort s added
    views_show "each page has its own" "apps=///added/medium $views_games"
    out="$(home_call SetView 'ssa{sv}' "$home_profile" games 1 sort s size)"
    [ "$out" = 's "invalid"' ] && ok "a sort that is none is invalid" || bad "SetView with an unknown sort: $out"
    home_step 1 SetView 'ssa{sv}' apps 0
    views_show "the default view is none, and the refused one changed nothing" "$views_games"
}

views_check() {
    local file views_last=""
    systemctl is-active ruya-library >/dev/null && ok "ruya-library is active" || { bad "ruya-library is not active"; exit 1; }
    profile_make "Check Views" || exit 1
    home_profile="$made_profile"; file="/var/lib/ruyaos/library/$home_profile.json"
    views_show "a profile that changed nothing has none" ""
    [ ! -e "$file" ] && ok "and no file" || bad "the file of a profile that changed nothing: $(ls -l "$file")"
    mkdir -p "$work"
    stdbuf -oL busctl --system --json=short monitor "$svc" > "$home_log" 2>&1 &
    mon=$!
    sleep 2
    views_steps
    kill "$mon" 2>/dev/null; mon=""
    [ "$(stat -c '%U %a' "$file" 2>/dev/null)" = "ruya-library 600" ] && ok "$file is ruya-library's, 0600" || bad "$file: $(stat -c '%U %a' "$file" 2>&1)"
    systemctl restart ruya-library
    wait_for 30 views_match "$home_profile" "$views_games" && ok "the view is back after a restart of ruya-library" || bad "after the restart: $views_last"
    views_match vmviews "" && ok "an id no profile has gets none" || bad "the views of an id no profile has: $views_last"
    profile_unmake
    wait_for 30 no_file "$file" && ok "the views went with the profile" || bad "$file is still there after DeleteProfile"
}

# RUY-144: roms_judge <present|gone> <set id> <single id> reads ListItems (busctl --json=short) on stdin.
# present: each entry is exactly one game "rom:<id>" of one installation (source rom, nothing to launch,
# available), the set with its five members and two discs, the single file one of each, both under the
# system "nes" with a display name; gone: no record holds either.
roms_judge() {
    python3 -c '
import json, sys
mode, set_id, one_id = sys.argv[1:4]
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = [{k: val(x) for k, x in r.items()} for r in (json.load(sys.stdin).get("data") or ["", []])[1]]
except (ValueError, AttributeError):
    recs = None
def installs(r):
    return [{k: val(x) for k, x in i.items()} for i in (r.get("installations") or [])]
def holding(x):
    return [r for r in recs if any(i.get("id") == x for i in installs(r))]
why = []
if recs is None:
    why.append("no ListItems reply")
elif mode == "gone":
    for e in (set_id, one_id):
        if holding("rom:" + e):
            why.append("rom:%s is still listed" % e)
elif mode == "present":
    for e, members, discs in ((set_id, 5, 2), (one_id, 1, 1)):
        rid = "rom:" + e
        h = holding(rid)
        if len(h) != 1:
            why.append("%d records hold %s" % (len(h), rid))
            continue
        r = h[0]
        got = (r.get("id"), r.get("source"), r.get("kind"), r.get("launch"))
        if got != (rid, "rom", "game", ""):
            why.append("%s is %s, want (%s, rom, game, \"\")" % (rid, got, rid))
        if (r.get("rom_members"), r.get("rom_discs")) != (members, discs):
            why.append("%s has %s members and %s discs, want %d and %d" % (rid, r.get("rom_members"), r.get("rom_discs"), members, discs))
        if r.get("rom_system") != "nes" or not r.get("rom_system_name"):
            why.append("%s system %s, name %s" % (rid, r.get("rom_system"), r.get("rom_system_name")))
        ins = installs(r)
        if [(i.get("id"), i.get("source"), i.get("available")) for i in ins] != [(rid, "rom", True)]:
            why.append("%s installations %s" % (rid, ins))
else:
    why.append("unknown mode %s" % mode)
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$@"
}

# roms_are <present|gone> <set> <one> <seconds>: until roms_judge passes; prints its last line.
roms_are() {
    local n=0 last
    while :; do
        last="$(list_items_json 2>/dev/null | roms_judge "$1" "$2" "$3")"
        [ "$last" = PASS ] || [ "$n" -ge "$4" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    echo "$last"
    [ "$last" = PASS ]
}

roms_seeded=0
roms_here="$(cd "$(dirname "$0")" && pwd)"
# roms: entries vm-roms-check.sh seeds in GameData1 show in Library1 as games, one per entry.
roms_check() {
    local out ids set_id one_id
    [ -f "$roms_here/vm-roms-check.sh" ] || { bad "vm-roms-check.sh is not next to this script"; exit 1; }
    systemctl is-active ruya-library >/dev/null && ok "ruya-library is active" || { bad "ruya-library is not active"; exit 1; }
    ids="$(bash "$roms_here/vm-roms-check.sh" seedids)"; set_id="${ids% *}"; one_id="${ids#* }"
    roms_seeded=1
    out="$(bash "$roms_here/vm-roms-check.sh" seed 2>&1)"
    echo "$out" | sed 's/^/  vm-roms-check.sh seed: /'
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds a two-disc set and a single file" || { bad "the seed failed"; exit 1; }
    # ruya-gamedata restarted around the seed: its new owner makes ruya-library read the collection again.
    out="$(roms_are present "$set_id" "$one_id" 30)" && ok "Library1 lists the set as ONE game (5 files, 2 discs) and the single file as another, source rom, nothing to launch" \
        || bad "the ROM items: $out"
    out="$(journalctl -u ruya-library -b -o cat --no-pager 2>&1 | grep -a 'ROM entries' | tail -1)"
    echo "$out" | grep -qE '^ruya-library: [0-9]+ ROM entries \(0 left out\)' && ok "the library logged its read: $out" || bad "no read in the journal: '$out'"
    out="$(bash "$roms_here/vm-roms-check.sh" clean 2>&1)"; roms_seeded=0
    out="$(roms_are gone "$set_id" "$one_id" 30)" && ok "the games leave when the entries go (GameData1 restarted)" || bad "after the clean: $out"
}

# RUY-1880: added_judge <floor> <id>=<zero|new>... reads ListItems (busctl --json=short) on stdin. Each id (an
# item id such as flatpak:<app> or rom:<entry>) is held by exactly one record; zero: its `added` is 0 (it was there
# at the source's first read: the baseline); new: its `added` is a time at or after <floor> (unix seconds) and not
# in the future by more than a minute (the first-seen time of an item that arrived after the baseline). The value
# is the record's own, so a game's is the latest of its installations'.
added_judge() {
    python3 -c '
import json, sys, time
floor = int(sys.argv[1])
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = [{k: val(x) for k, x in r.items()} for r in (json.load(sys.stdin).get("data") or ["", []])[1]]
except (ValueError, AttributeError):
    recs = None
why = []
if recs is None:
    why.append("no ListItems reply")
else:
    for want in sys.argv[2:]:
        if not want:
            continue
        item, _, kind = want.partition("=")
        held = [r for r in recs if any(val(i.get("id")) == item for i in (r.get("installations") or []))]
        if len(held) != 1:
            why.append("%d records hold %s" % (len(held), item))
            continue
        added = held[0].get("added")
        if not isinstance(added, int):
            why.append("%s has no added (%r)" % (item, added))
        elif kind == "zero" and added != 0:
            why.append("%s added %d, want 0 (it was there at the baseline)" % (item, added))
        elif kind == "new" and not floor <= added <= time.time() + 60:
            why.append("%s added %d, want a time since %d" % (item, added, floor))
        elif kind not in ("zero", "new"):
            why.append("unknown want %s" % want)
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$@"
}

# added_of <id>: the `added` of the record that holds the installation <id>, from ListItems on stdin ("none" when
# there is no such record).
added_of() {
    python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
for r in (json.load(sys.stdin).get("data") or ["", []])[1]:
    r = {k: val(x) for k, x in r.items()}
    if any(val(i.get("id")) == sys.argv[1] for i in (r.get("installations") or [])):
        print(r.get("added"))
        sys.exit(0)
print("none")
' "$1"
}

# added_are <seconds> <floor> <id>=<zero|new>...: until added_judge passes; prints its last line.
added_are() {
    local n=0 last secs="$1" floor="$2"
    shift 2
    while :; do
        last="$(list_items_json 2>/dev/null | added_judge "$floor" "$@")"
        [ "$last" = PASS ] || [ "$n" -ge "$secs" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    echo "$last"
    [ "$last" = PASS ]
}

# RUY-1880 added: when the library first saw an item. A Flatpak installed and a ROM imported after the service's first
# reads have added > 0 (their first-seen time), the image's own apps 0 (the baseline), and a restart of ruya-library
# keeps every value (the store is /var/lib/ruyaos/library/added.console.json).
added_check() {
    local out ids set_id one_id floor image_ids gid before after
    [ -f "$roms_here/vm-roms-check.sh" ] || { bad "vm-roms-check.sh is not next to this script"; exit 1; }
    systemctl is-active ruya-library >/dev/null && ok "ruya-library is active" || { bad "ruya-library is not active"; exit 1; }
    floor="$(date +%s)"
    # The image's own apps were there at the first scan.
    image_ids=""
    for gid in $(flatpak list --installation=ruyaos --app --columns=application 2>/dev/null); do image_ids="$image_ids flatpak:$gid=zero"; done
    if [ -n "$image_ids" ]; then
        # shellcheck disable=SC2086 # one word per id, none has a space
        out="$(added_are 30 "$floor" $image_ids)" && ok "the image's apps have added 0:$image_ids" || bad "the image's apps: $out"
    else
        bad "no app in the image's installation: the image's apps (added 0) cannot be judged"
    fi
    echo "--- a Flatpak installed after the baseline"
    need_clean=1 # the exit trap removes the repository, the remote and the app
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    add_remote "$game" || exit 1
    install_app "$game" || exit 1
    wait_listed "$game" yes 180 >/dev/null && ok "the game is listed" || { bad "the game never appeared"; exit 1; }
    out="$(added_are 30 "$floor" "flatpak:$game=new")" && ok "the installed Flatpak has added since the check began" || bad "the Flatpak: $out"
    echo "--- a ROM imported after the baseline"
    ids="$(bash "$roms_here/vm-roms-check.sh" seedids)"; set_id="${ids% *}"; one_id="${ids#* }"
    roms_seeded=1
    out="$(bash "$roms_here/vm-roms-check.sh" seed 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the seeded entries" || { echo "$out" | sed 's/^/  vm-roms-check.sh seed: /'; bad "the seed failed"; exit 1; }
    out="$(added_are 30 "$floor" "rom:$set_id=new" "rom:$one_id=new")" && ok "the imported entries have added since the check began" || bad "the ROMs: $out"
    echo "--- a restart keeps them"
    before="$(list_items_json | added_of "flatpak:$game") $(list_items_json | added_of "rom:$set_id")"
    systemctl restart ruya-library && ok "ruya-library restarted" || { bad "cannot restart ruya-library"; exit 1; }
    out="$(added_are 60 "$floor" "flatpak:$game=new" "rom:$set_id=new" $image_ids)" && ok "after the restart the same items still have their times (and the image's apps 0)" || bad "after the restart: $out"
    after="$(list_items_json | added_of "flatpak:$game") $(list_items_json | added_of "rom:$set_id")"
    [ "$before" = "$after" ] && ok "the times are the same: $after" || bad "the times changed over the restart: '$before' then '$after'"
    out="$(bash "$roms_here/vm-roms-check.sh" clean 2>&1)"; roms_seeded=0
}

# RUY-1985: romlink_judge <linked|apart> <port app id> <entry id> reads ListItems (busctl --json=short) on stdin.
# linked: the game that holds the port's installation serves play_rom_system chip8, a play_rom_system_name, the
# play_rom_name the package wrote, play_rom_matches exactly ["rom:<entry>"] and play_rom_match_labels exactly that id with
# the label the package gave the dump (ADR-039 amendment 3), and the entry's game serves rom_ports exactly
# ["flatpak:<port>"] and a rom_size above 0; apart: the port is listed with play_rom_system, no match and no label, and no
# record holds the entry.
romlink_label="Test, Rev 1"
romlink_judge() {
    python3 -c '
import json, sys
label, mode, port, entry = sys.argv[1:5]
port, entry = "flatpak:" + port, "rom:" + entry
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = [{k: val(x) for k, x in r.items()} for r in (json.load(sys.stdin).get("data") or ["", []])[1]]
except (ValueError, AttributeError):
    recs = None
def holding(x):
    return [r for r in recs if any(val(i.get("id")) == x for i in (r.get("installations") or []))]
why = []
if recs is None:
    why.append("no ListItems reply")
elif mode not in ("linked", "apart"):
    why.append("unknown mode %s" % mode)
else:
    p = holding(port)
    if len(p) != 1:
        why.append("%d records hold %s" % (len(p), port))
    else:
        r = p[0]
        want = [entry] if mode == "linked" else []
        if r.get("play_rom_system") != "chip8" or not r.get("play_rom_system_name"):
            why.append("%s needs %s (%s)" % (port, r.get("play_rom_system"), r.get("play_rom_system_name")))
        if r.get("play_rom_name") != "RomLink test ROM":
            why.append("%s names %s" % (port, r.get("play_rom_name")))
        if r.get("play_rom_matches") != want:
            why.append("%s matches %s, want %s" % (port, r.get("play_rom_matches"), want))
        names = {m: label for m in want}
        if r.get("play_rom_match_labels") != names:
            why.append("%s labels %s, want %s" % (port, r.get("play_rom_match_labels"), names))
    e = holding(entry)
    if mode == "apart" and e:
        why.append("%s is still listed" % entry)
    if mode == "linked":
        if len(e) != 1:
            why.append("%d records hold %s" % (len(e), entry))
        elif e[0].get("rom_ports") != [port] or not (e[0].get("rom_size") or 0) > 0:
            why.append("%s ports %s, size %s" % (entry, e[0].get("rom_ports"), e[0].get("rom_size")))
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$romlink_label" "$@"
}

# romlink_are <linked|apart> <port> <entry> <seconds>: until romlink_judge passes; prints its last line.
romlink_are() {
    local n=0 last
    while :; do
        last="$(list_items_json 2>/dev/null | romlink_judge "$1" "$2" "$3")"
        [ "$last" = PASS ] || [ "$n" -ge "$4" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    echo "$last"
    [ "$last" = PASS ]
}

# romlink_seed <rom>: vm-roms-check.sh seed chip8 plants <rom> as the one chip8 entry and restarts ruya-gamedata.
romlink_seed() {
    local out
    roms_seeded=1
    out="$(bash "$roms_here/vm-roms-check.sh" seed chip8 "$1" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" || { echo "$out" | tail -3 | sed 's/^/  vm-roms-check.sh seed: /'; return 1; }
}

# romlink: a .play port whose requires.rom names a seeded chip8 entry is linked with it both ways (RUY-1985). The port
# is vm-play-check.sh rompkg's (the one packaging of a ROM-door port, built with ruya-pack) on samples/hello-recomp's package,
# installed as the play mode installs the sample; the ROM is any file, the collection keys its SHA-1.
romlink_check() {
    local zip="$1" pack="$2" chip8 rom sha id out before
    chip8="${PLAY_CHIP8:-$roms_here/chip8}"
    [ -x "$chip8" ] || { echo "SKIPPED: no chip8 at $chip8: build it in FedoraLinux-44 with 'make -C samples/chip8 chip8' and copy it next to this script"; exit 2; }
    for f in vm-roms-check.sh vm-play-check.sh; do [ -f "$roms_here/$f" ] || { bad "$f is not next to this script"; exit 1; }; done
    chmod +x "$pack" 2>/dev/null  # scp from Windows drops the exec bit
    [ -x "$pack" ] || { bad "no ruya-pack at $pack"; exit 1; }
    [ -f "$zip" ] || { bad "no sample package at $zip (scripts/vm-queue.ps1 zips samples/hello-recomp/package)"; exit 1; }
    systemctl is-active ruya-library >/dev/null && ok "ruya-library is active" || { bad "ruya-library is not active"; exit 1; }
    mkdir -p "$work"
    rom="$work/romlink.ch8"
    printf 'RuyaOS romlink test ROM\n' > "$rom"
    sha="$(sha1sum "$rom" | cut -d' ' -f1)"
    id="$(bash "$roms_here/vm-roms-check.sh" seedids chip8)"
    romlink_seed "$rom" && ok "GameData1 holds the chip8 entry $id" || { bad "the seed failed"; exit 1; }
    out="$(python3 -I -c 'import json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
print(json.loads(z.read(next(n for n in z.namelist() if n.endswith("play.json") and n.count("/") <= 1)))["id"])' "$zip")" \
        || { bad "no id in $zip"; exit 1; }
    bash "$roms_here/vm-play-check.sh" rompkg "$zip" "$work/romlink" "$out" "$chip8" \
        "{\"rom\": [{\"system\": \"chip8\", \"name\": {\"en\": \"RomLink test ROM\"}, \"dumps\": [{\"sha1\": \"$sha\", \"label\": \"$romlink_label\", \"size\": $(stat -c %s "$rom")}]}]}" \
        || { bad "vm-play-check.sh rompkg made no package folder"; exit 1; }
    "$pack" build "$work/romlink" -o "$work/romlink.play.zip" >"$work/romlink-build.log" 2>&1 \
        || { bad "ruya-pack build: $(tail -n 3 "$work/romlink-build.log" | tr '\n' ' ')"; exit 1; }
    stdbuf -oL busctl --system --json=short monitor "$svc" > "$work/signals.log" 2>&1 &
    mon=$!
    sleep 2
    play_install "$work/romlink.play.zip" || exit 1
    out="$(romlink_are linked "play.$play_id" "$id" 60)" && ok "the port play.$play_id lists the entry as its one match with the dump's label, and the entry the port" \
        || bad "linked: ${out#FAIL: }"
    before="$(signals)"
    out="$(bash "$roms_here/vm-roms-check.sh" clean 2>&1)"; roms_seeded=0
    out="$(romlink_are apart "play.$play_id" "$id" 30)" && ok "after the entry left, the port lists no match" || bad "after the clean: ${out#FAIL: }"
    sleep 1
    [ "$(signals)" -gt "$before" ] && ok "ItemsChanged fired for the change ($before -> $(signals))" || bad "no ItemsChanged after the entry left"
    romlink_seed "$rom" && ok "the entry is seeded again" || { bad "the second seed failed"; exit 1; }
    out="$(romlink_are linked "play.$play_id" "$id" 30)" && ok "the link is back with the entry" || bad "seeded again: ${out#FAIL: }"
    kill "$mon" 2>/dev/null; mon=""
    bash "$roms_here/vm-roms-check.sh" clean >/dev/null 2>&1; roms_seeded=0
}

# RUY-1413: pw_judge <status> <app> <origin> reads one PlayWith reply (busctl's text) on stdin.
pw_judge() {
    local got want
    got="$(cat)"; want="sss \"$1\" \"$2\" \"$3\""
    [ "$got" = "$want" ] && echo PASS || echo "FAIL: '$got', want '$want'"
}
pw_call() { as_shell busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }
# guest_id: the id of an "ok" CreateGuest reply (busctl's text) on stdin, nothing otherwise.
guest_id() { sed -n 's/^ssu "ok" "\(p[0-9][0-9]*\)" [0-9][0-9]*$/\1/p'; }
pw_guest=""
emu=${fixture_ns}.TestEmu
emu2=${fixture_ns}.TestEmu2
emubad=${fixture_ns}.TestEmuBad
pw_profile=""
pw_item=""
pw_clean() {
    [ -n "$pw_profile" ] && [ -n "$pw_item" ] && {
        pw_call SetPlayWith sssb "$pw_profile" "system:nes" "" false >/dev/null
        pw_call SetPlayWith sssb "$pw_profile" "item:$pw_item" "" true >/dev/null
    }
    [ -n "$pw_guest" ] && busctl --system call "$psvc" "$ppath" "$psvc" RemoveGuest s "$pw_guest" >/dev/null 2>&1
    pw_guest=""
    flatpak uninstall --system -y "$emu" "$emu2" "$emubad" >/dev/null 2>&1
    pw_profile=""
}
# playwith: the Play with store of Library1 against two emulators and the seeded ROM entries.
playwith_check() {
    local out me ids one file console n=0
    [ -f "$roms_here/vm-roms-check.sh" ] || { bad "vm-roms-check.sh is not next to this script"; exit 1; }
    me="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"' | head -1)"
    [ -n "$me" ] || { bad "a profile is needed (vm-goto.ps1 home)"; exit 1; }
    ids="$(bash "$roms_here/vm-roms-check.sh" seedids)"; one="${ids#* }"; pw_item="rom:$one"
    roms_seeded=1
    out="$(bash "$roms_here/vm-roms-check.sh" seed 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the two nes entries" || { bad "the seed failed: $out"; exit 1; }
    roms_are present "${ids% *}" "$one" 30 >/dev/null && ok "Library1 lists them" || { bad "the ROM items are not listed"; exit 1; }

    need_clean=1; pw_profile="$me"
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    make_app "$emu" "Test Emu" "Game;Emulator;" "nes" && make_app "$emu2" "Test Emu Two" "Game;Emulator;" "snes, nes" \
        && make_app "$emubad" "Test Emu Bad" "Game;Emulator;" "nes,../x" \
        && flatpak build-update-repo $sign "$work/repo" >/dev/null 2>&1 && ok "three emulators in the repository" || { bad "cannot build the emulators"; exit 1; }
    add_remote "$emu" "$emu2" "$emubad" || exit 1
    for a in "$emu" "$emu2" "$emubad"; do install_app "$a" || exit 1; done
    for a in "$emu" "$emu2" "$emubad"; do wait_listed "$a" yes 180 >/dev/null || { bad "$a never appeared"; exit 1; }; done
    ok "the emulators are listed"

    echo "--- candidates and resolution"
    out="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" PlayWithCandidates ss "$me" "$pw_item")"
    apps="$(echo "$out" | grep -o "\"${fixture_ns//./[.]}[.]TestEmu[A-Za-z0-9]*\"" | tr -d '"' | sort | tr '\n' ' ')"
    [ "$apps" = "$emu $emu2 " ] && ok "PlayWithCandidates: exactly the two emulators that declare nes (the malformed value is none)" || bad "PlayWithCandidates: '$apps' ($out)"
    out="$(pw_call PlayWith ss "$me" "$pw_item" | pw_judge no_app "" "")"
    [ "$out" = PASS ] && ok "PlayWith: no_app with two candidates and no choice" || bad "PlayWith before a choice: $out"
    out="$(pw_call SetPlayWith sssb "$me" "system:nes" "$emu" false)"
    [ "$out" = 's "ok"' ] && ok "SetPlayWith system:nes for $me: ok" || bad "SetPlayWith system: $out"
    out="$(pw_call PlayWith ss "$me" "$pw_item" | pw_judge ok "$emu" system)"
    [ "$out" = PASS ] && ok "PlayWith: the profile's system choice" || bad "PlayWith after the system choice: $out"
    file="/var/lib/ruyaos/library/$me.json"
    grep -q '"format":7' "$file" && grep -qE "\"system:nes\":\{\"app\":\"$emu\",\"commit\":\"[0-9a-f]{64}\"" "$file" \
        && ok "$file is format 7 with the choice and its build" || bad "$file: $(cat "$file" 2>&1)"
    out="$(pw_call SetPlayWith sssb "$me" "item:$pw_item" "$emu2" true)"
    [ "$out" = 's "ok"' ] && ok "SetPlayWith of the game for all profiles: ok" || bad "SetPlayWith all profiles: $out"
    out="$(pw_call PlayWith ss "$me" "$pw_item" | pw_judge ok "$emu2" item_all)"
    [ "$out" = PASS ] && ok "PlayWith: the all-profiles game choice beats the profile's system choice" || bad "PlayWith item_all: $out"
    console=/var/lib/ruyaos/library/all-profiles.console.json
    [ "$(stat -c '%U %a' "$console" 2>/dev/null)" = "ruya-library 600" ] && grep -qE "\"item:$pw_item\":\{\"app\":\"$emu2\",\"commit\":\"[0-9a-f]{64}\"" "$console" \
        && ok "$console holds it, ruya-library's, 0600" || bad "$console: $(stat -c '%U %a' "$console" 2>&1) $(cat "$console" 2>&1)"

    echo "--- a temporary guest may not set the all-profiles layer"
    out="$(sign_in "$me")"
    case "$out" in 'suu "ok"'*) ok "$me signed in";; *) bad "SwitchTo $me: $out";; esac
    pw_guest="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateGuest 2>&1 | guest_id)"
    if [ -n "$pw_guest" ]; then
        ok "CreateGuest: $pw_guest"
        before="$(sha1sum < "$console")"
        out="$(pw_call SetPlayWith sssb "$pw_guest" "system:nes" "$emu" true)"
        [ "$out" = 's "not_allowed"' ] && ok "SetPlayWith for all profiles as the guest $pw_guest: not_allowed" || bad "SetPlayWith as the guest: $out"
        [ "$(sha1sum < "$console")" = "$before" ] && ok "$console is unchanged" || bad "$console changed: $(cat "$console")"
        busctl --system call "$psvc" "$ppath" "$psvc" RemoveGuest s "$pw_guest" >/dev/null 2>&1; pw_guest=""
    else
        bad "CreateGuest gave no guest"
    fi
    systemctl restart ruya-library
    until pw_call PlayWith ss "$me" "$pw_item" | grep -q '"ok"' || [ "$n" -ge 30 ]; do sleep 1; n=$((n + 1)); done
    out="$(pw_call PlayWith ss "$me" "$pw_item" | pw_judge ok "$emu2" item_all)"
    [ "$out" = PASS ] && ok "the choices are back after a restart of ruya-library" || bad "after the restart: $out"

    echo "--- refused"
    out="$(pw_call SetPlayWith sssb "$me" "system:nes" "$game" false)"
    [ "$out" = 's "invalid"' ] && ok "an app that is no candidate is invalid" || bad "SetPlayWith of a non-candidate: $out"
    out="$(pw_call SetPlayWith sssb "$me" "system:../nes" "$emu" false)"
    [ "$out" = 's "invalid"' ] && ok "a malformed key is invalid" || bad "SetPlayWith of a malformed key: $out"
    out="$(setpriv --reuid=ruya-library --regid=ruya-library --clear-groups -- busctl --system call "$psvc" "$ppath" "$psvc" ListGuests 2>&1)"
    echo "$out" | grep -q '^a(ssu) ' && ok "ruya-library may call Profiles1 ListGuests" || bad "ListGuests as ruya-library: $out"
    out="$(setpriv --reuid=ruya-library --regid=ruya-library --clear-groups -- busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles 2>&1)"
    echo "$out" | grep -q '^aa{sv} ' && ok "ruya-library may call Profiles1 ListProfiles (ADR-062)" || bad "ListProfiles as ruya-library: $out"
    out="$(setpriv --reuid=ruya-library --regid=ruya-library --clear-groups -- busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>&1)"
    echo "$out" | grep -qE 'Access denied|AccessDenied' && ok "ruya-library may not read Profiles1 ActiveProfile" || bad "ActiveProfile as ruya-library: $out"

    echo "--- clean"
    out="$(pw_call SetPlayWith sssb "$me" "system:nes" "" false)"; [ "$out" = 's "ok"' ] || bad "clearing the system choice: $out"
    out="$(pw_call SetPlayWith sssb "$me" "item:$pw_item" "" true)"; [ "$out" = 's "ok"' ] || bad "clearing the all-profiles choice: $out"
    [ ! -e "$console" ] && ok "the console file goes with its last choice" || bad "$console is still there: $(cat "$console" 2>&1)"
    pw_clean
}

# --- RUY-1454 (ADR-048 A15.6): the image's installation `ruyaos` is listed beside --system
image_conf=/etc/flatpak/installations.d/ruyaos.conf
image_marker="# vm-library-check.sh image: temporary, removed by clean"
image_root="$work/image-installation"

# image_judge <app id>[=<title>]...: ListItems (busctl --json=short) on stdin. Each id is held by exactly ONE
# record (as its id or as an installation's id "flatpak:<id>"), that record has one installation, its
# source is flatpak and, with `=<title>`, its title is that. Prints PASS or FAIL: <why>.
image_judge() {
    python3 -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = (json.load(sys.stdin).get("data") or ["", []])[1]
except ValueError:
    recs = None
why = []
apps = [a for a in sys.argv[1:] if a]
if recs is None:
    why.append("no ListItems reply")
elif not apps:
    why.append("no app id to judge")
else:
    for arg in apps:
        app, _, title = arg.partition("=")
        want = "flatpak:" + app
        held = []
        for r in recs:
            installs = [{k: val(x) for k, x in i.items()} for i in (val(r.get("installations")) or [])]
            if want == val(r.get("id")) or any(i.get("id") == want for i in installs):
                held.append((r, installs))
        if len(held) != 1:
            why.append("%d records hold %s" % (len(held), want))
            continue
        rec, installs = held[0]
        if len(installs) != 1:
            why.append("%s holds %d installations, want 1" % (want, len(installs)))
        if val(rec.get("source")) != "flatpak":
            why.append("%s has the source %s" % (want, val(rec.get("source"))))
        if title and val(rec.get("title")) != title:
            why.append("%s is titled %r, want %r" % (want, val(rec.get("title")), title))
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$@"
}

# image_verdict <app id>...: image_judge's answer as a PASS or FAIL line (imagejudge); empty ids are ignored.
image_verdict() {
    local out ids
    ids="$(echo $*)"
    out="$(image_judge "$@")"
    [ "$out" = PASS ] && ok "image_judge: each of $ids is listed once" || bad "image_judge: ${out#FAIL: }"
}

# image_listed <seconds> <app id>...: Rescan, then until image_judge passes; prints its last line. The
# service watches /var/lib/flatpak only: the image's installation is read-only and changes with the
# image, so a change here needs a Rescan.
image_listed() {
    local n=0 last secs="$1"
    shift
    while :; do
        rescan >/dev/null 2>&1
        last="$(list_items_json 2>/dev/null | image_judge "$@")"
        [ "$last" = PASS ] || [ "$n" -ge "$secs" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    echo "$last"
}

# image_no_errors <since>: the service logged no failed list since then (a missing installation is no error)
image_no_errors() {
    if journalctl -u ruya-library --since "$1" --no-pager 2>/dev/null | grep -q 'Flatpak list unavailable'; then
        bad "ruya-library logged a failed Flatpak list: $(journalctl -u ruya-library --since "$1" --no-pager | grep 'Flatpak list unavailable' | tail -2)"
    else
        ok "ruya-library logged no failed Flatpak list"
    fi
}

# image_clean: removes what image_check made (the apps, the remote, the temporary installation file and
# folder); only a configuration file with image_marker is ours.
image_clean() {
    grep -qF "$image_marker" "$image_conf" 2>/dev/null || return 0
    flatpak uninstall --installation=ruyaos -y "$game" "$notes" "$rt" >/dev/null 2>&1
    flatpak remote-delete --installation=ruyaos --force "$remote" >/dev/null 2>&1
    rm -f "$image_conf"
    rm -rf "$image_root"
}

image_check() {
    local since out n ids id
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    echo "--- the image's installation beside --system (RUY-1454, ADR-048 A15.6)"
    if [ -e "$image_conf" ] && ! grep -qF "$image_marker" "$image_conf"; then
        # An image that has the installation (RUY-1368): its apps are read as they are.
        ok "the image has its own installation ($image_conf)"
        ids="$(flatpak list --installation=ruyaos --app --columns=application)"
        [ -n "$ids" ] && ok "it has apps: $(echo $ids)" || bad "the image installation has no apps"
        # shellcheck disable=SC2086
        out="$(image_listed 30 $ids)"
        [ "$out" = PASS ] && ok "ListItems holds each of them once, as one flatpak installation" || bad "image apps: ${out#FAIL: }"
        for id in $(flatpak list --system --app --columns=application); do
            echo "$ids" | grep -qx "$id" && continue
            list_items | grep -q "\"flatpak:$id\"" && continue
            bad "ListItems misses the system app $id"
        done
        image_no_errors "$since"
        return
    fi

    echo "--- no installation: flatpak says so, the library has no error"
    if out="$(flatpak list --installation=ruyaos --app 2>&1)"; then
        bad "flatpak lists an installation 'ruyaos' that has no configuration file: $out"
    else
        echo "$out"
        if echo "$out" | grep -qi 'installation' && echo "$out" | grep -qiE 'could not find|unknown|not found|no such'; then
            ok "flatpak says the installation is missing (the words ruya-library's installation_missing looks for)"
        else
            bad "flatpak's message for a missing installation is not one ruya-library knows: $out"
        fi
    fi
    out="$(rescan 2>&1)" && ok "Rescan answers" || bad "Rescan: $out"
    sleep 2
    list_items >/dev/null && ok "ListItems answers" || bad "ListItems failed"
    image_no_errors "$since"

    echo "--- a temporary installation named ruyaos (no image has one yet): the apps are listed once"
    need_clean=1
    build_repo && ok "repository built" || { bad "cannot build the test repository"; return 1; }
    add_remote "$game" || return 1
    mkdir -p "$image_root" "$(dirname "$image_conf")"
    printf '%s\n[Installation "ruyaos"]\nDisplayName=RuyaOS image (library check)\nPath=%s\nStorageType=harddisk\n' "$image_marker" "$image_root" > "$image_conf"
    flatpak remote-add --installation=ruyaos "$remote" "$work/test.flatpakrepo" && ok "the repository is a remote of the temporary installation" || { bad "remote-add --installation=ruyaos failed"; return 1; }
    flatpak install --installation=ruyaos -y --noninteractive "$remote" "$game" "$notes" >/dev/null 2>&1 && ok "the game and the app are installed in it" || { bad "install --installation=ruyaos failed"; return 1; }
    install_app "$game" || return 1
    wait_listed "$game" yes 180 >/dev/null && ok "the game is installed system-wide too" || { bad "the system install never listed"; return 1; }
    flatpak list --system --app --columns=application | grep -qx "$game" && ok "$game is in both installations" || bad "$game is not in the system installation"
    out="$(image_listed 30 "$game" "$notes")"
    [ "$out" = PASS ] && ok "an id in both lists is one item; the image-only app is listed" || bad "both installations: ${out#FAIL: }"
    flatpak uninstall --installation=ruyaos -y "$game" >/dev/null 2>&1 && ok "the game left the image's installation" || bad "uninstall --installation=ruyaos of the game failed"
    out="$(image_listed 30 "$game" "$notes")"
    [ "$out" = PASS ] && ok "the game stays (the system's), the app stays (the image's)" || bad "after the game left the image: ${out#FAIL: }"
    flatpak uninstall --installation=ruyaos -y "$notes" >/dev/null 2>&1 && ok "the app left the image's installation" || bad "uninstall --installation=ruyaos of the app failed"
    out="$(image_listed 30 "$game")"
    n=0
    while list_items | grep -q "\"flatpak:$notes\"" && [ "$n" -lt 30 ]; do
        rescan >/dev/null 2>&1; sleep 1; n=$((n + 1))
    done
    list_items | grep -q "\"flatpak:$notes\"" && bad "the app is still listed after it left" || ok "the app is gone from ListItems"
    [ "$out" = PASS ] && ok "the game is still listed once" || bad "the game: ${out#FAIL: }"
    image_no_errors "$since"
}

# RUY-1855: the first-party app of the REAL image installation and the repair of its configuration.
first_party_app=org.ruyaos.RomManager
first_party_title="ROM Manager"
first_party_target=/usr/share/ruyaos/flatpak/ruyaos.conf
fp_removed=0
# firstparty_restore: the folder and link, made again by the unit that makes them at every boot.
# The repair at boot, run by hand for this file only and only `--create`: not `systemctl restart
# systemd-tmpfiles-setup.service`, which on a live system also runs the `--remove --boot` lines of every file (the R lines of
# ruya-play's staging folders, Fedora's `D! /tmp/.X11-unix`).
firstparty_repair() {
    systemd-tmpfiles --create /usr/lib/tmpfiles.d/ruyaos.conf
}
firstparty_restore() {
    [ "$fp_removed" = 1 ] || return 0
    firstparty_repair
    fp_removed=0
}
firstparty_check() {
    local since out n
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    echo "--- the real image installation lists the first-party app (RUY-1855)"
    [ "$(readlink "$image_conf" 2>/dev/null)" = "$first_party_target" ] && ok "$image_conf is the link to $first_party_target" \
        || { bad "$image_conf is not a link to $first_party_target (an image with RUY-1855's tmpfiles line is needed): $(ls -l "$image_conf" 2>&1)"; return 1; }
    flatpak list --installation=ruyaos --app --columns=application | grep -qx "$first_party_app" \
        && ok "flatpak lists $first_party_app in the installation ruyaos" || { bad "flatpak does not list $first_party_app in the installation ruyaos"; return 1; }
    out="$(image_listed 30 "$first_party_app=$first_party_title")"
    [ "$out" = PASS ] && ok "Library1 ListItems holds flatpak:$first_party_app once, titled \"$first_party_title\"" || bad "ListItems: ${out#FAIL: }"
    wait_for 60 icon_other "$first_party_app" "" || true
    icon_judge "$first_party_app" "$icon_now"   # RUY-458: the image's own installation has its icon too
    image_no_errors "$since"

    echo "--- the installation's folder is deleted (the Dell's case): the repair at boot makes it again"
    fp_removed=1
    rm -f "$image_conf"; rmdir "$(dirname "$image_conf")" 2>/dev/null
    flatpak list --installation=ruyaos --app >/dev/null 2>&1 && bad "flatpak still finds the installation without its folder" || ok "without the folder flatpak does not find the installation"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    n=0
    while [ "$n" -lt 30 ]; do
        rescan >/dev/null 2>&1
        list_items | grep -q "\"flatpak:$first_party_app\"" || break
        sleep 1; n=$((n + 1))
    done
    list_items | grep -q "\"flatpak:$first_party_app\"" && bad "ListItems still lists $first_party_app without the installation" || ok "ListItems lists no $first_party_app without the installation"
    journalctl -u ruya-library --since "$since" --no-pager 2>/dev/null | grep -q 'found no installation' \
        && ok "ruya-library warned that it found no installation" || bad "no 'found no installation' line in the journal of ruya-library"
    firstparty_repair
    [ "$(readlink "$image_conf" 2>/dev/null)" = "$first_party_target" ] && ok "the tmpfiles unit made the link again" || bad "the link is not back: $(ls -l "$image_conf" 2>&1)"
    fp_removed=0
    out="$(image_listed 30 "$first_party_app=$first_party_title")"
    [ "$out" = PASS ] && ok "after the repair ListItems holds $first_party_app again" || bad "after the repair: ${out#FAIL: }"
}

clean_all() {
    image_clean
    flatpak uninstall --system -y "$game" "$notes" "$rt" >/dev/null 2>&1
    flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work"
    need_clean=0
}

# T-193: whatever way check/seed ends (an early exit 1, Ctrl-C, ssh dropping), stop the signal
# monitor and, when the test repository, remote or apps may exist, remove them. seed keeps its
# apps when it succeeded (that is its purpose) and cleans up when it failed.
mon=""
need_clean=0
keep_on_success=0
play_clean() {
    # Through Play1.Remove (vm-play-check.sh removeapp), so ruya-play forgets the build: a bare flatpak
    # uninstall leaves it recorded and the next install of that build is refused (RUY-1001).
    [ -n "${play_id:-}" ] && { bash "$(dirname "$0")/vm-play-check.sh" removeapp "play.$play_id" || fail=1; }
    [ -n "${play_dev:-}" ] && busctl --system call "$play_svc" "$play_obj" "$play_svc" SetDeveloperMode 'ba{sv}' "$play_dev" 1 admin_approved b true >/dev/null 2>&1
    rm -f "$play_state/incoming/vm-library-check.play.zip"
    play_id=""
}
on_exit() {
    [ -n "$mon" ] && kill "$mon" 2>/dev/null
    firstparty_restore
    icon_folder_back
    # installations stopped between its link and its unlink: the profile keeps no link to the test apps.
    [ -n "${installs_linked:-}" ] && install_call UnlinkInstallation ss ${installs_linked} >/dev/null
    [ -n "${pw_profile:-}" ] && pw_clean
    [ -n "${home_a:-}" ] && home_clean
    steam_clean   # and the profile the check made, after what was stored for it is undone
    [ "${roms_seeded:-0}" = 1 ] && bash "$roms_here/vm-roms-check.sh" clean >/dev/null 2>&1
    [ -n "${play_id:-}" ] && play_clean
    if [ "$need_clean" = 1 ] && { [ "$keep_on_success" = 0 ] || [ "$fail" != 0 ]; }; then
        echo "--- clean up (trap)"
        clean_all
    fi
}
trap on_exit EXIT
trap 'fail=1; exit 1' INT TERM HUP

case "${1:-check}" in
play)
    play_check "${2:-/root/hello-play-native.play.zip}"
    play_clean
    ;;
playid)
    play_pkg_id "${2:?app id}"
    ;;
playjudge)
    play_judge "${2:?app id}" "${3:-0}" "${4:-}"
    ;;
runners)
    runners_check "${2:-/root/hello-play-native.play.zip}"
    profile_unmake
    play_clean
    ;;
runnersjudge)
    runners_judge
    ;;
installations)
    installations_check "${2:-/root/hello-play-native.play.zip}"
    play_clean
    clean_all
    ;;
installedjudge)
    installed_verdict "${2:?app id}" "${3:-}" "${4:-}"
    ;;
installjudge)
    install_verdict "${2:-}" "${3:-}" "${4:-}" "${5:-}"
    ;;
home)
    wait_lib
    home_check
    profile_unmake
    clean_all
    ;;
madeprofile)
    profile_make "Check Profile"
    profile_unmake
    ;;
homesteps)
    wait_lib
    home_a="${2:?item}"; home_b="${3:?item}"; home_log="${4:?log}"
    home_steps
    home_clean
    ;;
views)
    wait_lib
    views_check
    rm -rf "$work"
    ;;
viewssteps)
    wait_lib
    home_log="${2:?log}"
    views_steps
    ;;
viewsjudge)
    out="$(views_judge "${2:-}")"
    [ "$out" = PASS ] && ok "views_judge: the views are as asked" || bad "views_judge: ${out#FAIL: }"
    ;;
homejudge)
    out="$(home_judge "${2:-}" "${3:-}" "${4:-}")"
    [ "$out" = PASS ] && ok "home_judge: the Home is as asked" || bad "home_judge: ${out#FAIL: }"
    ;;
roms)
    roms_check
    ;;
added)
    added_check
    clean_all
    ;;
addedjudge)
    out="$(added_judge "${2:-0}" "${3:-}" "${4:-}" "${5:-}" "${6:-}")"
    [ "$out" = PASS ] && ok "added_judge: the records agree" || bad "added_judge: ${out#FAIL: }"
    ;;
romlink)
    romlink_check "${2:-/root/hello-recomp-package.zip}" "${3:-/root/ruya-pack}"
    play_clean
    rm -rf "$work/romlink" "$work/romlink.play.zip" "$work/romlink.ch8" "$work/romlink-build.log" "$work/signals.log"
    ;;
romlinkjudge)
    out="$(romlink_judge "${2:-}" "${3:-}" "${4:-}")"
    [ "$out" = PASS ] && ok "romlink_judge $2: the records agree" || bad "romlink_judge $2: ${out#FAIL: }"
    ;;
playwith)
    playwith_check
    clean_all
    ;;
guestid)
    guest_id; exit 0 # the id only, no verdict line
    ;;
image)
    image_check
    clean_all
    ;;
firstparty)
    wait_lib
    firstparty_check
    firstparty_restore
    ;;
iconfolder)
    wait_lib
    icon_folder_check "${2:?app id}"
    ;;
iconjudge)
    icon_judge "${2:?app id}" "$(icon_path "$2")"
    ;;
imagejudge)
    image_verdict "${2:-}" "${3:-}" "${4:-}" "${5:-}"
    ;;
pwjudge)
    out="$(pw_judge "${2:-}" "${3:-}" "${4:-}")"
    [ "$out" = PASS ] && ok "pw_judge: the reply is $2 $3 $4" || bad "pw_judge: ${out#FAIL: }"
    ;;
romsjudge)
    out="$(roms_judge "${2:-}" "${3:-}" "${4:-}")"
    [ "$out" = PASS ] && ok "roms_judge $2: the records agree" || bad "roms_judge $2: ${out#FAIL: }"
    ;;
steam)
    steam_check
    steam_clean # here, so a failed removal counts; the exit trap only covers an early stop
    ;;
steamids)
    steam_ids; exit 0 # ids only, no verdict line
    ;;
readsjudge)
    reads_judge "${2:-}" || fail=1
    ;;
scanjudge)
    scan_judge || fail=1
    ;;
choicejudge)
    choice_judge "${2:?choice}" && ok "the reply is ok with the choice ${2}" || bad "the reply is not ok with the choice ${2}"
    ;;
security)
    echo "unit hardening: scripts/vm-security-check.sh (one place, with a baseline)"
    ;;
clean)
    clean_all
    ;;
seed)
    need_clean=1; keep_on_success=1
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    add_remote "$game" "$notes" || exit 1
    install_app "$game"; install_app "$notes"
    wait_listed "$game" yes 180 >/dev/null && wait_listed "$notes" yes 60 >/dev/null && ok "both are in the library" || bad "not listed"
    ;;
check)
    wait_lib
    echo "--- unit"
    systemctl is-active ruya-library && ok "ruya-library is active" || bad "ruya-library not active"
    systemctl status ruya-library --no-pager | head -8
    uid="$(id -u ruya-library 2>/dev/null)"
    owner="$(busctl --system status "$svc" | sed -n 's/^UID=\([0-9]*\).*/\1/p')"
    echo "the name is owned by uid $owner (ruya-library is $uid)"
    [ -n "$uid" ] && [ "$owner" = "$uid" ] && ok "the service runs as its own user" || bad "owner uid"
    [ "$uid" != 0 ] && ok "not root" || bad "root"

    echo "--- the installed Flatpaks are listed"
    base="$(list_items)"
    echo "$base" | head -c 1200; echo
    # every installed app of the system installation, with the right id
    missing=0
    for id in $(flatpak list --system --app --columns=application); do
        echo "$base" | grep -q "\"flatpak:$id\"" || { echo "missing: $id"; missing=1; }
    done
    [ "$missing" = 0 ] && ok "ListItems has every app of 'flatpak list --system --app'" || bad "ListItems misses installed apps"
    # Steam items are per profile (RUY-1056, the steam mode); a fresh image's profiles have no Steam folder.
    echo "$base" | grep -q '"steam:' && bad "a Steam item without a profile Steam folder" || ok "no Steam items (no profile has a Steam folder yet)"
    echo "$base" | grep -q "$game" && bad "the test game is there before it is installed" || ok "the test game is not installed yet"

    echo "--- build a signed test repository"
    need_clean=1 # from here on the exit trap removes the repository, the remote and the apps
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    add_remote "$game" "$notes" || exit 1
    stdbuf -oL busctl --system --json=short monitor "$svc" > "$work/signals.log" 2>&1 &
    mon=$!
    sleep 2

    echo "--- Install: the app appears, ItemsChanged fires"
    before="$(signals)"; told="$(signals InstalledAppsChanged)"
    t0="$(date +%s)"
    install_app "$game" || exit 1
    s="$(wait_listed "$game" yes 180)" && ok "the game is in ListItems after about $s s" || bad "the game never appeared in ListItems"
    t1="$(date +%s)"; echo "install to listed: $((t1 - t0)) s"
    installed_now "$game" "remote:$remote"
    installed_changed "$told"
    sleep 1
    after="$(signals)"
    [ "$after" -gt "$before" ] && ok "ItemsChanged fired ($before -> $after)" || bad "no ItemsChanged after the install"
    rec="$(record_of "$game")"
    echo "$rec" | head -c 600; echo
    echo "$rec" | grep -q '"kind" s "game"' && ok "kind is game (Categories has Game)" || bad "kind of the test game: $rec"
    # `flatpak list` prints the id's last part ("TestGame") because the test repository has no
    # appstream catalogue; the service takes the name from the exported desktop entry (T-183).
    echo "$rec" | grep -q '"title" s "Test Game"' && ok "title is the desktop entry's Name, not the id's last part" || bad "title: $rec"
    echo "$rec" | grep -q '"source" s "flatpak"' && ok "source is flatpak" || bad "source"
    echo "$rec" | grep -q "\"launch\" s \"flatpak:$game\"" && ok "launch spec" || bad "launch"

    before="$(signals)"
    install_app "$notes" || exit 1
    wait_listed "$notes" yes 120 >/dev/null && ok "the second app is listed" || bad "the second app never appeared"
    rec="$(record_of "$notes")"
    echo "$rec" | grep -q '"kind" s "app"' && ok "kind is app (no Game category)" || bad "kind of the test app: $rec"

    echo "--- Icons: checked by the picture helper, the shell's to read (RUY-458, ADR-063)"
    wait_for 60 icon_other "$notes" "" || true
    notes_icon="$icon_now"
    icon_judge "$notes" "$notes_icon"
    wait_for 60 icon_other "$game" "" || true
    game_icon="$icon_now"
    icon_judge "$game" "$game_icon"

    echo "--- Update: a renamed and recategorised app is seen without Rescan (T-183)"
    before="$(signals)"
    commit_before="$(flatpak info --system --show-commit "$game")"
    told="$(signals InstalledAppsChanged)"
    make_app "$game" "Test Game Reloaded" "Utility;" && ok "a new version was exported" || { bad "cannot build the new version"; exit 1; }
    flatpak build-update-repo $sign "$work/repo" >/dev/null 2>&1 && ok "repository summary updated" || { bad "build-update-repo failed"; exit 1; }
    out="$(flatpak update --system -y --noninteractive "$game" 2>&1)" && ok "flatpak update of the test game" || { echo "$out"; bad "flatpak update failed"; exit 1; }
    installed_now "$game" "remote:$remote"
    installed_changed "$told"
    echo "$out" | tail -5
    # The check proves nothing unless the installed commit really changed.
    commit_after="$(flatpak info --system --show-commit "$game")"
    echo "commit $commit_before -> $commit_after"
    if echo "$out" | grep -qi "nothing to do" || [ -z "$commit_after" ] || [ "$commit_after" = "$commit_before" ]; then
        bad "flatpak update installed no new commit: the update check cannot run"; exit 1
    fi
    ok "the installed commit changed"
    s="$(wait_record "$game" '"title" s "Test Game Reloaded"' 60)" && ok "the new title is listed after about $s s, no Rescan" || bad "the title did not change: $(record_of "$game")"
    record_of "$game" | grep -q '"kind" s "app"' && ok "the new category made it an app" || bad "kind after the update: $(record_of "$game")"
    sleep 1
    after="$(signals)"
    [ "$after" -gt "$before" ] && ok "ItemsChanged fired for the update ($before -> $after)" || bad "no ItemsChanged after the update"
    wait_for 60 icon_other "$game" "$game_icon" && ok "the update has another icon path" || bad "the icon after the update: '$icon_now'"
    icon_judge "$game" "$icon_now"
    [ -n "$game_icon" ] && wait_for 30 no_file "$game_icon" && ok "the old icon's file is gone" || bad "the old icon's file '$game_icon' is still there"
    game_icon="$icon_now"

    echo "--- Uninstall: the app disappears, ItemsChanged fires"
    before="$(signals)"; told="$(signals InstalledAppsChanged)"
    out="$(as_shell busctl --system call "$store" "$spath" "$store" Uninstall sb "$game" false)"
    case "$out" in 'ss "ok"'*) ok "Uninstall queued";; *) bad "Uninstall: $out";; esac
    s="$(wait_listed "$game" no 120)" && ok "the game left ListItems after about $s s" || bad "the game is still listed"
    installed_now "$game" ""
    installed_changed "$told"
    sleep 1
    after="$(signals)"
    [ "$after" -gt "$before" ] && ok "ItemsChanged fired ($before -> $after)" || bad "no ItemsChanged after the uninstall"
    list_items | grep -q "\"flatpak:$notes\"" && ok "the other app is still listed" || bad "the other app vanished"
    [ -n "$game_icon" ] && wait_for 30 no_file "$game_icon" && ok "the game's icon file is gone" || bad "the game's icon file '$game_icon' is still there"

    echo "--- Rescan and other users"
    before="$(signals)"
    rescan >/dev/null && ok "Rescan by ruya-shell" || bad "Rescan failed"
    sleep 1
    [ "$(signals)" = "$before" ] && ok "Rescan of an unchanged library sends nothing" || bad "Rescan sent ItemsChanged for an unchanged list"
    if out="$(runuser -u nobody -- busctl --system call "$svc" "$path" "$ifc" ListItems s "" 2>&1)"; then
        bad "nobody could call ListItems: $out"
    else
        echo "$out"; ok "ListItems from nobody refused"
    fi
    if out="$(runuser -u ruya-library -- busctl --system call "$svc" "$path" "$ifc" ListItems s "" 2>&1)"; then
        bad "ruya-library could call itself: $out"
    else
        ok "the service account may not call it either"
    fi
    out="$(busctl --system call "$svc" "$path" "$ifc" ListItems s "" 2>&1)" && ok "root may call ListItems" || bad "root refused: $out"
    kill "$mon" 2>/dev/null; mon=""

    echo "--- a restart of ruya-library knows its pictures"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    systemctl restart ruya-library
    wait_for 60 icon_other "$notes" "" || true
    [ -n "$icon_now" ] && [ "$icon_now" = "$notes_icon" ] && ok "after a restart of ruya-library the icon is there again" || bad "after a restart the icon is '$icon_now', want '$notes_icon'"
    n="$(journalctl -u 'ruya-artvet@*' --since "$since" -o cat --no-pager 2>/dev/null | grep -c '^ruya-artvet: flatpak-icon')"
    [ "$n" = 0 ] && ok "and no picture helper was asked" || bad "the restart asked the picture helper $n times"
    icon_folder_check "$notes"
    journalctl -u ruya-library -b --no-pager | tail -8

    echo "--- clean up"
    clean_all
    ;;
esac
[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$fail"
