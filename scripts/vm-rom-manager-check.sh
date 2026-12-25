#!/usr/bin/env bash
# modes: check play art clean
# needs: profile check play art
# (Play is a request of an admitted, non-guest profile; vm-queue.ps1 signs the one it uses in before this check, RUY-1662)
# Checks the ROM Manager (org.ruyaos.RomManager, ADR-048 A12, ADR-015) on an image, as far as an image can run it today
# (RUY-1662, the architect's check 4 of RUY-1421, part A): the real app, launched by Session1 from the image's own installation,
# asks the manager door (Platform1.RomsManage) to play a planted chip8 entry, and the live shell starts the game.
# What is proven elsewhere is not rebuilt here: the image installation and the app's admission by its launch record and its
# [Instance] keys are `vm-platform-check.sh imageinst` and `manage` (this script sources that file for their helpers: the calls
# on the launched instance's own xdg-dbus-proxy socket, its launch record, the Flatpak fixtures; RUY-1678). Not run here, for want
# of the pieces: an import (the shell's import sheet, RUY-1740), the match of an entry and
# the fetch of its art (RUY-1797).
# Mode `check` is play, then art. Mode `play` (a signed-in profile, a console that shows the shell, nothing open over Home, the sample binary and its ROM text): the first assertion is that no Hub is open over Home (an earlier check, vm-kit-check.sh before RUY-1828, left one open when player 1's pad went with an app in front: then the shell never sees the app focus and Play answers `failed`): the shell's journal since its start has no 'the Hub opens over' line, else the FAIL says `a Hub is open over Home: an earlier check left it` and vm-goto.ps1 home resets the console; the sample
# samples/chip8 (built in FedoraLinux-44 as for `vm-platform-check.sh chip8`, next to this script as chip8, env PLAT_CHIP8; its
# ROM's text next to it as test.ch8.hex, env PLAT_CHIP8_HEX; without either the mode exits 2, SKIPPED, and says so) is installed
# as a Flatpak that is an emulator of chip8 (x-ruya-systems) and runs the ROM it was started with, without a window
# (`chip8 --held --headless -1`: the shell's start of it is what is checked, not its picture). vm-roms-check.sh seed chip8
# plants the ROM as the one chip8 entry, the player's choice (Library1.SetPlayWith system:chip8) names the fixture, so the shell
# starts the game without its picker. org.ruyaos.RomManager is launched through Session1 (as the shell's Launch does), and its
# own connection to the door, through its xdg-dbus-proxy (/proc/<pid>/root of its sandbox, as the instance's user), asks
# RomsManage.Play(<id>). The shell takes the request when the app that asked is the one in front (its window needs a moment
# to be: the ask is repeated while the answer is `failed`, up to PLAT_RM_TRIES times, PLAT_RM_PAUSE seconds apart). Asserted:
# first, with no emulator of chip8 installed (Library1 knows the entry and lists no candidate), Play's ManageResponse is
# `no-app`; then the fixture is installed and chosen and
# Play answers ok with a request id; the shell's ManageResponse for it is ok; Session1.ListRunning has rom:<id>; the door's
# journal shows ruya-session's launch record of the chip8 fixture with that ROM; after both ended, Session1.GetLastPlayed has
# the ROM and the manager's Flatpak app, the ROM later, and again after a restart of ruya-session (RUY-2120). The fixtures, the choice and the planted entry
# are removed at the end (also on an early end), and the VM is clean (no fixture ref, no remote, nothing of the fixtures runs).
# Mode `art` (RUY-1800; the profile and the console as for play, no sample): vm-roms-check.sh seed cover plants one chip8 entry
# with a WebP cover of 200 x 300; the manager is launched as in play, and Return, injected by vm-inject-key.py as a player's A
# (at most twice, PLAT_RM_ART_WAIT seconds apart: the first may come before the window is in front), opens that system. The
# app's own log then says `ruya-platform-binding: box art: the first cover is decoded (webp, 200 x 300)`: the kit asked OpenArt
# through the sandbox's proxy, got the fd and Qt's WebP plugin of the app's runtime decoded the picture for its card. A picture the runtime
# cannot read says `it is no webp picture` there, and that line is the FAIL. The picture on the screen is not looked at.
# `clean` removes every fixture. Copy and run (vm-queue.ps1 copies every vm-* file, the samples' files and lib/vm-*.sh):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-rom-manager-check.sh scripts/vm-platform-check.sh scripts/vm-platform-probe.py scripts/vm_dbus.py scripts/vm-roms-probe.py scripts/vm-roms-check.sh scripts/vm-inject-key.py scripts/vm_walk.py scripts/vm_uinput_trust.py samples/chip8/chip8 samples/chip8/rom/test.ch8.hex root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-flatpak-rt.sh scripts/lib/vm-wait.sh scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-rom-manager-check.sh play
set -u
here="$(cd "$(dirname "$0")" && pwd)"
# The helpers (and the mode dispatch of that script, which does not run when it is sourced).
# shellcheck source=vm-platform-check.sh
. "$here/vm-platform-check.sh" || { echo "FAIL: vm-platform-check.sh must be next to this script"; exit 1; }

# How often the shell is asked again while it answers `failed`, the seconds between, and how long Library1 gets to list the
# planted entry and the fixture as its candidate (the host tests shorten them).
rm_tries="${PLAT_RM_TRIES:-8}"
rm_pause="${PLAT_RM_PAUSE:-3}"
rm_lib_wait="${PLAT_RM_LIB_WAIT:-60}"
rm_out=""; rm_req=""; rm_status=""
# art: the key's script, how long one press gets to bring the cover, and the cover: a WebP picture of one colour, 200 x 300.
rm_inject="${PLAT_INJECT:-$here/vm-inject-key.py}"
rm_art_wait="${PLAT_RM_ART_WAIT:-30}"
rm_cover=UklGRsYAAABXRUJQVlA4ILoAAAAQEQCdASrIACwBPu12uFappyUjoCgBMB2JaW7hdrEaHAAAE9gHvtk5D32ych77ZOQ99snIfRqa5OQ9+AIB77ZOR/zych77cy/T2yciIHk5D32zGWntk5D6F9LteLlAy8XJyHwH6Xa8XJziIuTkPfgCAe+2Tkf88nIe+3Mv09snIiB5OQ99sxlp7ZOQ+hfS7XcAAP7+Gwf+HLHsVX/8OO/PV6+t9OTB1pl/bKCH6IUB4hQAAAAAAAAAAAA=
rm_cover_read="ruya-platform-binding: box art: the first cover is decoded (webp, 200 x 300)"

# The game's item as Library1 and Session1 name it; the conditions the mode waits for.
rm_candidate() { candidates_of "$rm_item" | grep -qF "\"$c8_app\""; }
rm_running() { as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1 | grep -qF "\"$rm_item\""; }
# rm_record <since> <entry id>: the door's journal has ruya-session's launch record of the fixture with that ROM.
rm_record() { door_since "$1" | grep -qF ": launch record of $c8_app (rom $2)"; }
# rm_in_front <instance>: the shell's report that this app is in front, for 16 s (the service drops a run under 10 s; the live
# shell, which reports every 20 s, may say otherwise for one of the 2 s steps).
rm_in_front() {
    local i
    for i in 1 2 3 4 5 6 7 8; do
        as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ReportPresence sss "$pid" "$1" active >/dev/null 2>&1
        sleep 2
    done
}
# rm_order <what>: the profile's play record has the ROM and the Flatpak app, the ROM as the later one.
rm_order() {
    local out rom app
    out="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" GetLastPlayed s "$pid" 2>&1)"
    rom="$(echo "$out" | sed -n "s/.*\"$rm_item\" \([0-9]*\).*/\1/p")"
    app="$(echo "$out" | sed -n "s/.*\"flatpak:$image_app\" \([0-9]*\).*/\1/p")"
    [ -n "$rom" ] && [ -n "$app" ] && [ "$rom" -gt "$app" ] && ok "$1: $rm_item ($rom) was played after flatpak:$image_app ($app)" \
        || bad "$1: $rm_item at '$rom', flatpak:$image_app at '$app', want both and the ROM later: $(echo "$out" | cut -c1-300)"
}
# The fixture: the sample as an emulator of chip8 that plays the ROM its launch record holds, until it is stopped.
rm_build() {
    sample_build "$c8_app" "$c8_bin" chip8 <<'EOF'
#!/bin/sh
exec /usr/bin/chip8 --held --headless -1 > "$XDG_DATA_HOME/platform.log" 2>&1
EOF
}
# rm_play <instance folder> <entry id>: the manager's Play on its own connection and the shell's answer to it, asked again while
# the answer is `failed` (the shell starts a game only for the app in front, and a window that has just opened is not yet);
# sets rm_out (the probe's lines of the last ask), rm_req (the request id Play answered) and rm_status (the shell's answer).
rm_play() {
    local n=0
    while :; do
        rm_out="$(mg_ask "$user" "$1" "Play=$2" "response=$mg_wait")"
        rm_req="$(echo "$rm_out" | sed -n 's/^manage Play ok \([^ ]*\)$/\1/p')"
        rm_status="$(echo "$rm_out" | sed -n 's/^response [^ ]* \([a-z-]*\)$/\1/p')"
        [ "$rm_status" = failed ] && [ "$n" -lt "$rm_tries" ] || return 0
        n=$((n + 1)); sleep "$rm_pause"
    done
}

check_rom_manager_play() {
    local rom id out t0 inst dir sc game
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; return; }   # fp_*, rt_init
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    uid="$(id -u "$user")"

    echo "--- the entry: a chip8 ROM in the collection, no emulator of chip8 installed"
    rom="$work/test.ch8"
    c8_rom "$rom" && ok "the test ROM is $c8_bytes bytes, made from its text" \
        || { bad "the test ROM made from $c8_hex is '$(stat -c %s "$rom" 2>&1)' bytes, want $c8_bytes"; return; }
    id="$(bash "$roms_check" seedids chip8)"; rm_item="rom:$id"
    out="$(bash "$roms_check" seed chip8 "$rom" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the chip8 entry $id" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }
    wait_for "$rm_lib_wait" library_knows "$rm_item" && ok "Library1 knows $rm_item" \
        || { bad "Library1 does not know $rm_item: $(candidates_of "$rm_item" | cut -c1-200)"; return; }
    out="$(candidates_of "$rm_item")"
    [ "$out" = 'saa{sv} "ok" 0' ] && ok "no installed app plays it" || bad "candidates before the fixture is installed: $(echo "$out" | cut -c1-200) (another chip8 emulator in the image?)"
    put_helpers || { bad "cannot copy the helpers to $helpers"; return; }
    echo "--- the real RomManager, launched through Session1 as the shell does"
    t0="$(date +%s)"
    rm_launch || return
    mg_door_line "$t0" "$pid" "$sc" "launch record of $image_app (rom none)" && ok "ruya-session sent the door its launch record ($sc)" \
        || bad "no '$pid $sc: launch record of $image_app (rom none)' in the door's journal"

    echo "--- its Play before any emulator of chip8 is installed: the shell answers no-app"
    rm_play "$dir" "$id"
    [ "$rm_status" = no-app ] && ok "Play($id) with no emulator installed: ManageResponse($rm_req, no-app)" \
        || bad "Play with no emulator installed: '${rm_status:-none}' (the lines: '$(echo $rm_out)'), want no-app"

    echo "--- the fixture that plays chip8 is installed, the player chooses it"
    rm_build && ok "the chip8 fixture is built (an emulator of chip8; its runtime: the sample and its libraries)" || { bad "cannot build the chip8 fixture"; return; }
    sample_install "$c8_app" chip8 || return
    rm -rf "$home/.var/app/$c8_app"
    wait_for "$rm_lib_wait" rm_candidate && ok "Library1 lists $rm_item with the fixture as its Play with candidate" \
        || { bad "Library1 does not list the fixture as a candidate for $rm_item: $(candidates_of "$rm_item" | cut -c1-200)"; return; }
    out="$(play_with_as_shell SetPlayWith sssb "$pid" system:chip8 "$c8_app" false)"
    [ "$out" = 's "ok"' ] && ok "SetPlayWith system:chip8 the fixture: ok (the shell starts a chip8 game without its picker)" \
        || { bad "SetPlayWith system:chip8: $out"; return; }

    echo "--- its Play of the chip8 entry, on its own connection to the door: the live shell starts the game"
    t0="$(date +%s)"
    rm_play "$dir" "$id"
    [ -n "$rm_req" ] && ok "RomsManage.Play($id) from the manager: ok, request $rm_req" \
        || { bad "the manager's Play: '$(echo $rm_out)', want ok and a request id"; return; }
    [ "$rm_status" = ok ] && ok "the shell answered the request: ManageResponse($rm_req, ok), the game is starting" \
        || { bad "the shell's answer to the Play: '${rm_status:-none}' (the lines: '$(echo $rm_out)'), want ok (failed: the manager was not the app in front or the shell erred; no-app: Library1 lists no candidate for chip8; unavailable: a member's drive is absent; not-found: Library1 does not know the entry; none: no live shell took the request)"; return; }
    wait_for "$mg_wait" rm_running && ok "Session1.ListRunning has $rm_item: the game runs" \
        || bad "ListRunning has no $rm_item $mg_wait s after the shell's ok"
    wait_for "$mg_wait" rm_record "$t0" "$id" && ok "the door's journal has ruya-session's launch record of $c8_app (rom $id)" \
        || bad "no ': launch record of $c8_app (rom $id)' in the door's journal: $(door_since "$t0" | grep -F ': launch record of ' | tail -3 | tr '\n' ' ')"

    echo "--- each is in front long enough to count as played"
    game="$(as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1 | grep -o "ruya-app-[^\"]*$c8_app[^\"]*\.service" | head -1)"
    rm_in_front "$inst"
    [ -z "$game" ] || rm_in_front "$game"

    echo "--- both end through Session1, the game last"
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"
    sleep 2
    [ -z "$game" ] || stop_app "$game" || bad "the game ($game) is still in ListRunning 15 s after Stop"

    echo "--- the play record names both, the game as the last played (what Home orders Continue playing by, RUY-2120)"
    rm_order "GetLastPlayed"
    systemctl restart ruya-session
    wait_for "$mg_wait" systemctl is-active --quiet ruya-session || bad "ruya-session is not active after its restart"
    rm_order "GetLastPlayed after a restart of ruya-session"
}

# The app's log since $t0; rm_art_said: it has a word about a cover, read or refused.
rm_log() { run_log "$t0" "$inst" "$sc"; }
rm_logged() { rm_log | grep -qF "$1"; }
rm_art_said() { rm_log | grep -qE "ruya-platform-binding: (box art|the box art of|OpenArt)"; }
check_rom_manager_art() {
    local id out t0 inst dir sc n=0
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; return; }   # fp_*
    [ -f "$roms_check" ] || { bad "vm-roms-check.sh must be next to this script"; return; }
    [ -f "$rm_inject" ] || { bad "$rm_inject is missing: copy it there"; return; }
    uid="$(id -u "$user")"

    echo "--- the entry: one chip8 game with a WebP cover in the box art store"
    mkdir -p "$work" && echo ruya-check > "$work/art.ch8" && echo "$rm_cover" | base64 -d > "$work/art.pic" \
        || { bad "cannot write the fixture's files in $work"; return; }
    id="$(bash "$roms_check" seedids chip8)"
    out="$(bash "$roms_check" seed cover "$work/art.ch8" "$work/art.pic" 2>&1)"
    echo "$out" | grep -q "ALL CHECKS PASSED" && ok "GameData1 holds the chip8 entry $id with a cover" \
        || { bad "the seed failed: $(echo "$out" | tail -3 | tr '\n' ' ')"; return; }

    echo "--- the real RomManager opens the system: its kit asks OpenArt and Qt reads the picture inside the sandbox"
    t0="$(date +%s)"
    rm_launch || return
    wait_for "$mg_wait" rm_logged "ruya-apphost: " || { bad "nothing of the app's host in its log $mg_wait s after the launch"; return; }
    until rm_art_said || [ "$n" -ge 2 ]; do
        n=$((n + 1))
        out="$(python3 "$rm_inject" --since "$t0" 'return@app:.*' 2>&1)" || { bad "the key was not pressed: $out"; return; }
        wait_for "$rm_art_wait" rm_art_said
    done
    rm_logged "$rm_cover_read" && ok "the app decoded the cover: webp, 200 x 300 (the runtime's WebP plugin, OpenArt's fd through the proxy)" \
        || bad "no '$rm_cover_read' in the app's log after $n presses of Return: $(rm_log | grep -F ruya-platform-binding | tail -3 | tr '\n' ' ')"
    stop_app "$inst" || bad "$image_app ($inst) is still in ListRunning 15 s after Stop"
}

# What the mode made, removed: the choice, every instance and fixture, the planted entry and the game's data.
rm_clean() {
    [ -z "${pid:-}" ] || play_with_as_shell SetPlayWith sssb "$pid" system:chip8 "" false >/dev/null
    stop_all "$image_app" "$c8_app"; drop_apps
    bash "$roms_check" clean >/dev/null 2>&1
    [ -z "${home:-}" ] || rm -rf "$home/.var/app/$c8_app"
}

# rm_run <check|play|art>: the checks of that mode, from the sign-in to the clean VM; ends the script.
rm_run() {
    if [ "$1" != art ]; then
        # Built on a Linux host, never here (the image has no compiler): without it the check cannot run.
        [ -x "$c8_bin" ] || { echo "SKIPPED: no chip8 at $c8_bin: build it in FedoraLinux-44 with 'make -C samples/chip8 chip8' and copy it next to this script"; exit 2; }
        [ -f "$c8_hex" ] || { echo "SKIPPED: no test ROM text at $c8_hex: copy samples/chip8/rom/test.ch8.hex next to this script"; exit 2; }
    fi
    signed_in || exit 1
    assert_nothing_over_home || { echo; echo "SOME CHECKS FAILED"; exit 1; }
    stop_all "$image_app" "$c8_app"; drop_apps
    # An early end still removes what the mode made.
    trap rm_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    [ "$1" = art ] || check_rom_manager_play
    [ "$1" = play ] || check_rom_manager_art
    rm_clean; trap - EXIT TERM INT
    left="$(mg_left | tr '\n' ' ')"
    [ -z "$left" ] && ok "the VM is clean: no fixture ref, no $remote remote, no instance of $image_app or the fixtures runs" \
        || bad "left on the VM after the mode: $left"
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail"
}

rm_item=""
mode="${1:-check}"
case "$mode" in
clean)
    # With nobody signed in there is no user manager to stop an instance in: the fixtures and the entry still go.
    if signed_in >/dev/null 2>&1; then rm_clean; else drop_apps; bash "$roms_check" clean >/dev/null 2>&1; fi
    echo "removed the ROM Manager check's fixtures"; exit 0 ;;
check) rm_run check ;;
play) rm_run play ;;
art) rm_run art ;;
*) echo "usage: $0 [check|play|art|clean]"; exit 2 ;;
esac
