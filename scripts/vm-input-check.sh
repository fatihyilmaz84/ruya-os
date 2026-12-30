#!/usr/bin/env bash
# modes: caps check close confirm coop cost fallback forget guide hold join match nodes owner players profiles restart seat seathold security shell shutdown shutdown-verify signals start startpad twopads uinput useractive
# signs-out: fallback shell
# Checks Ruya Input (ruya-inputd, org.ruyaos.Input1, RUY-3 / T-367) inside a running VM, as root:
# the service runs as ruya-input, a uinput "physical" pad gets a virtual Xbox 360-style pad for
# the routed profile whose ACL names only that profile's user, other users are refused, the route
# switches what the pads reach (busctl cannot hold a route: a caller that leaves the bus locks it,
# so vm-input-probe.py holds its own bus connection), rumble is forwarded, and a killed service
# is back within 0.5 s. The restart step (RUY-597) runs three kills and passes when the MEDIAN is at most
# 500 ms and the worst at most 1000 ms: the first run after heavy checks is slow (644 ms once; a lone re-run
# gave 190-426 ms), and the 1000 ms ceiling still catches a real regression. Copy and run (boot with plain smoke-test.ps1 -Keep):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-input-check.sh scripts/vm-input-probe.py scripts/vm_dbus.py scripts/vm_uinput_trust.py scripts/vm_uhid_pad.py scripts/vm_input_motion.py scripts/vm_input_matched.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-wait.sh root@127.0.0.1:/root/lib/   (join)
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-input-check.sh [check|restart|security|caps|profiles|forget|shell|close|shutdown|shutdown-verify|fallback|confirm|hold|twopads|startpad|guide|owner|nodes|uinput|match|cost|start|useractive|signals|players|seathold|coop|join|seat]
# The probe's stand-in pads are root's uinput devices, which root vouches for (vm_uinput_trust.py next to the probe,
# RUY-1063): a uinput device nobody vouched for is foreign and ruya-inputd never reads it.
# `startpad` (RUY-837) with the shell stopped like `twopads`: a uinput pad signs the profile in; the profile user opens no
# /dev/input node; PreparePads answers ok within 1 s with the route still `shell`; right after the answer the profile user's
# one look at /dev/input (a game that scans once at its start, as Neverball does) opens exactly ruya-input/pad1; the route
# `app` keeps that node, and the descriptor the "game" opened before it hears the pad's BTN_EAST. The journal must show
# the prepared pad's "ready" line before "bound to instance" (pads ready before the game's route).
# `profiles` ends with the RUY-468 step (`forget` runs it alone): see forget_check. Like `join`, it makes a profile as the
# admin $me with PIN 1234.
# `join` (RUY-628) with the shell running: busctl plays the calls of "Who's playing?" with a PIN, in the shell's order,
# for a profile "Check Joiner" (PIN 1234, made as the admin $me with PIN 1234 and removed at the end) and the probe's
# test pad: VerifyPin with a wrong PIN answers wrong-pin and ActiveProfile stays, the right PIN answers ok and
# ActiveProfile still stays; JoinPlayer(pad, joiner) answers ok with a seat of 2-4, ListPlayers (busctl --json=short)
# has that seat, LeavePlayer gives it back. The shell's own D-Bus path (Profiles.verifyPin, Input.joinPlayer) is
# unverified by this mode.
# `owner` (RUY-38, 06 section 11.3) with the shell stopped like `twopads`: two uinput pads; while the route is locked both
# navigate; B presses, then A, and the probe signs the profile in, so A is player 1. Then B's BTN_SOUTH gives no key on
# RuyaOS Navigation and `busctl monitor` sees ForeignInput(B, "press"), B's Guide gives no KEY_HOMEPAGE and a
# ForeignInput(B, "guide"), A's BTN_SOUTH gives KEY_ENTER; SetNavigator(B) flips who navigates (A's Guide gives nothing),
# SetNavigator("") flips it back. Since RUY-38 only player 1's pad navigates after a sign-in, so `confirm`, `hold` and
# `start` seat the pad they press as player 1 (JoinPlayer) first.
# `seathold` (RUY-627; `hold` is RUY-479's StartTest check) with the shell stopped like `players`: a runtime drop-in sets
# RUYA_SEAT_HOLD_SECS=5 on ruya-inputd (journaled at start; the drop-in is removed and the service restarted at the end, also
# after a FAIL) and a second profile "Check Player" is made and removed. Uinput pad B is seat 2 in `app` (ruya-input/pad2);
# B's device is destroyed and made again with the same phys (its stable id) within the hold: ListPlayers (JSON) has seat 2
# held, then held false with B's id, pad2 keeps its sysname, and `udevadm monitor` saw no remove of it; B destroyed again,
# after 6 s seat 2 is gone but pad2 stays, the same device (RUY-681), until the probe's route leaves the game; B made
# again then stays unseated. Seat 1's pad A destroyed for 6 s and made again (RUY-1547, ADR-017 point 9): seat 1 is A's
# again with no JoinPlayer, on the same pad1, with no remove of it.
# `coop` (RUY-681, split-screen co-op) with the same drop-in, profile and stopped shell as `seathold`: pad A signs the
# profile in, pad B joins as player 2, and in the route `app` both virtual pads exist; a test client opens pad2 as the
# profile user and hears B's BTN_SOUTH (and not A's button). B is destroyed for 7 s (past the 5 s hold): seat 2 ends,
# pad2 is still there with the same sysname and the client's descriptor still reads (no ENODEV); B back and joined
# again as player 2 is pad2 again (the same sysname, and the client's open descriptor hears it). When the client's game
# ends (the probe routes `shell`), pad2 is gone and the descriptor reads ENODEV.
# `players` (RUY-121) with the shell stopped like `twopads`: three uinput pads; a second profile "Check Player" is made with
# CreateProfile (as the admin $me, PIN 1234) and removed at the end. Pad A presses, then the probe routes the profile: ListPlayers
# (busctl --json=short) has seat 1 = A; JoinPlayer(B, the second profile) answers ok 2; in the route app ruya-input/pad1 is A and
# pad2 is B (read as the profile user), the unseated third pad has no virtual pad (the seat gate, on since RUY-122: no pad3,
# no pad5) and its button reaches neither; LeavePlayer(2) removes pad2, pad1 stays, B gets none. Since RUY-121 only a
# seated pad gets a virtual pad: the other modes seat their pads (JoinPlayer, or a press before the sign-in), and `twopads`,
# `guide` and the probe's `twoprofiles` seat the second pad as the other profile.
# `useractive` (RUY-588) with the shell stopped like `twopads`: a uinput pad's press in route `app` makes ruya-inputd emit Input1.UserActive
# once (seen with busctl monitor), not for stick noise or in route `shell`, not again within 30 s, and once more after them.
# `signals` (RUY-594) with the shell stopped like `useractive`: Input1's broadcast signals reach only root and ruya-shell (the bus
# policy's receive rules). Plain bus clients (vm-input-probe.py listen) run as root and ruya-shell and must hear
# UserActive while a pad is pressed, and nothing of the probe's button test, whose TestInput reaches the probe alone (RUY-463); as nobody, the profile user, ruya-link and ruya-library they must hear none, and must hear the
# bus's own NameOwnerChanged (so their silence is the policy's). `vm-security-check.sh signals` runs this step.
# `confirm` (RUY-40) checks the family's confirm button with a uinput pad announcing Nintendo's vendor
# id: BTN_EAST gives KEY_ENTER and BTN_SOUTH KEY_ESC on RuyaOS Navigation, `south` swaps them back, `east`
# gives them to every family. Per controller (RUY-603): a second pad set to `south` while the first is `east`
# confirms with its bottom button and the first with its right one, GetConfirmButtons lists both, `family`
# removes each; the ConfirmButton property is the mode of the pad that pressed last; bad modes, bad device ids,
# accounts and the old two-argument call are refused. It stops
# ruya-compositor@tty1 for the block (an Accept must not reach a live Home, RUY-473) and starts it again; run
# it alone, not inside `check`.
# `hold` (RUY-479) checks StartTest(device_id, hold_left_stick) with the same pad and the same stopped compositor:
# without the flag the left stick sends Right/Left, with it no arrow key (the D-pad still sends Right), a stick
# held when the hold starts is released once, after StopTest a pushed stick stays quiet until it was neutral,
# and the old one-argument StartTest is refused. Run it alone, not inside `check`.
# `twopads` (RUY-540) checks the numbering of the virtual pads with two uinput pads: the pad that signed the profile in is
# ruya-input/pad1, created first (the lower event node, SDL index 0), whichever of the two it is; the profile user opens
# pad1 and hears that pad's button and not the idle pad's. It routes by its own bus connection and ends on `shell`.
# The journal must show, on each entry to `app`, pad2 ready only after pad1 was ready (RUY-541: a one-pad game gets pad1;
# since RUY-681 both are made at once and only pad2's ACL waits).
# Then (RUY-545, probe `twoprofiles`) two slots assigned over Input1, the device's of one pad and the Nintendo family's
# for a pad with Nintendo's vendor id: each virtual pad emits its own pad's profile, and emptying the family's slot
# changes only that pad; a slot the profile's match does not name is refused. Afterwards each slot it used gets back the
# profile it held before (ListProfiles read first) and its own profiles are deleted.
# `guide` (RUY-11, changed by RUY-38) with two uinput pads (shell stopped like `twopads`): before a sign-in (route locked)
# either pad's Guide gives KEY_HOMEPAGE; in route `app` with pad 0 as player 1 and pad 1 as player 2, pad 0's Guide, held
# 0.6 s, gives KEY_HOMEPAGE down and up on RuyaOS Navigation, pad 1's gives none and a ForeignInput "player-guide", and
# neither gives a BTN_MODE on either virtual pad the profile user reads.
# `uinput` (RUY-1063, 06 section 3 rule 1) with the shell running (like `nodes`): /dev/uinput opens read-write for the
# signed-in profile's user only, for the other profile's after a switch, for neither when locked (no named entry then); a
# keyboard and a pad with phys ruya-input/pad1 that the profile user makes are foreign (RUYA_INPUT_ORIGIN=foreign,
# ruya-input's, that user's ACL entry only and none while the other profile is signed in, no ruya-shell entry, no tag
# that gives access, LIBINPUT_IGNORE_DEVICE=1) and ruya-inputd logs no "using" line for them; a keyboard with KEY_POWER and
# a set of buttons (KEY_POWER, KEY_SLEEP, the lid) that user makes are never a power switch to udev (at add, a second add,
# change), logind opens neither and logs no key of theirs, while it holds the console's own power button and the same
# buttons vouched for by root (RUY-2313; pressed while logind is inhibited, then again without, only when all that
# passed); radio keys change nothing (RUY-2328: from a device of that user and from root's, at each key, while
# ruya-radio-keys.service and ruya-inputd restart and over a daemon-reexec; a VM gets a stand-in Bluetooth radio, hci_vhci,
# a control step that stops the socket and a step where that service fails and ruya-inputd must start all the same (up to
# a minute, the socket's limit), hardware none of them); after a restart of
# ruya-inputd its navigation keyboard has its marker (/run/ruya-input/own/inputN), RUYA_INPUT_ORIGIN=own and uaccess,
# the shell holds the new node open, and a virtual pad made in the route app carries the marker too; the kernel's
# Ctrl+Alt+Del (its SIGINT to init, eight in a second) starts nothing and SysRq is off (RUY-2321). Run it alone.
# `match` (RUY-2301, 06 section 3) with the shell running: pads made through /dev/uhid (vm_uhid_pad.py next to this script).
# /dev/uhid is root:ruya-input 0660 and opens for ruya-input, not for a profile user or ruya-shell; uhid, hid_playstation and
# hid_nintendo are loaded; every node of a stand-in DualSense with HID_PHYS ruya-input/check (pad, motion, touchpad, headset
# jack, mouse, hidraw) is ruya-input's, 0600, own, no tag that gives access, not looked into by udev (RUY-2442), at add and after a change, nobody else opens it, ruya-inputd does
# not read it and logind does not watch it; two more stand-ins (root's with another phys, one on the Bluetooth bus whose name
# spells our phys) are hardware that ruya-inputd reads. Then, with the compositor stopped, in a game
# that gets matched pads (RUY-2332, RUY-2339, 06 section 5.5; vm_input_motion.py next to this script): it has a DualSense and
# no Xbox pad, whose three nodes say the player's seat in their uniq; a stand-in DualSense's turn rate, acceleration, two fingers and click are read back from the virtual DualSense, one report for each
# of the pad's, its clock going on; `overlay` gives rest, then silence, with the pad's sensor nodes closed; back in `app`
# the motion is there again and old touches are not; a motion node whose ACL comes late is read then; a pad
# that goes in the game leaves no thread or descriptor of ruya-inputd behind; a game with Xbox pads has an Xbox pad only and
# no sensor node is opened; pads prepared as matched are ready within 1 s and the game's route keeps them. At its end it
# waits until the shell that it starts again has shown itself, and so has sent its route.
# Before that wait (RUY-2305, vm_input_matched.py): the pads ruya-inputd makes, a DualSense for a stand-in DualSense
# and a Switch Pro for a stand-in Switch Pro. Their nodes and names; the pad, motion and touchpad nodes are
# ruya-input's with the player's entry, every other node (hidraw among them) with none; the player's user cannot open
# hidraw, another profile's user no node, for reading or writing; ruya-inputd holds none open and does not list the
# pad; a rumble on the virtual pad reaches the stand-in; what the player does while the game is held is not in the
# descriptors the game kept; South and East come by their place; the descriptors end (ENODEV) when the pad goes and
# when ruya-inputd is killed, and it makes the pad again after that. Player lights: the service does not carry them,
# said as a NOTE (RUY-2540); without hid_nintendo the Switch Pro is SKIPPED. Run it alone.
# `cost` (RUY-2305, 06 section 5.5) with the shell stopped: over 60 s with a held game and 0, 1 and 4 Switch Pros it
# prints the CPU time (utime + stime) and the voluntary context switches of ruya-inputd. It FAILs above generous limits
# (vm_input_matched.py says why they are what they are), or when the pads it counts are not there, before or after the 60 s. Interrupted (INT, TERM, HUP) it still removes the two
# profiles and its directory, as `players` does. A signal to the script alone is handled when the probe ends. It makes two more
# profiles for players 3 and 4 and removes them; without hid_nintendo it exits 2, SKIPPED. Needs vm-input-probe.py,
# vm_dbus.py, vm_uhid_pad.py, vm_input_motion.py and vm_input_matched.py. About 4 minutes; run it alone.
# `seat` (RUY-2299) with the shell stopped like `players`: a game's program reads which player holds each pad with the
# SDK's ruya_input_seat. Two stand-in pads are player 1 and 2, first in a game that gets Xbox pads, then two DualSense in
# one that gets matched pads; pad-sdl-probe.py runs in a Flatpak sandbox as the profile's user, on SDL 3 and SDL 2, and the
# pad on which player 1's button is heard has to say seat 1, player 2's seat 2; so does every node the game can open
# (vm_input_seat.py). Then samples/two-players runs in the sandbox: each player has the place of the seat, the bottom button
# is player 1's and rumbles player 1's pad only, and player 2 leaves (LeavePlayer) and is back on the same place. It needs,
# next to this script, vm_input_seat.py, pad-sdl-probe.py, and libruya.so and two-players, which scripts/sample-vm-files.sh
# builds; without one of those two the mode exits 2, SKIPPED.
# `nodes` (RUY-446) checks the virtual pad node (phys ruya-input/pad<n>) the way 06 section 3 rule 3 says: ruya-input's,
# user rw and nothing for group and other (getfacl; stat's group bits show the ACL mask), no uaccess tag, no ACL entry for
# ruya-shell, the profile user's entry; the navigation keyboard keeps uaccess, a ruya-input/kbm* node that ruya-inputd did
# not make has none (RUY-1063: a phys proves nothing). Run it alone, not inside `check`, with the
# shell running (RUY-581: the step fails without it).
# `start` (RUY-583) checks the chain inputd -> evdev -> xkb -> Qt for Start: with the shell running at Home, a uinput pad taps
# BTN_START; the shell must log "ruya-shell: options menu open (<card|pill|row>)" exactly once (the second tap closes the
# menu and logs nothing), and `vm-inject-key.py menu` (KEY_COMPOSE) must open it too. Needs Home with a focused card (a
# game installed) and vm-inject-key.py in /root. Run it alone, not inside `check`.
# `check` runs the first four, then `caps` and `profiles`. `profiles` (RUY-42) checks the controller
# profiles over busctl: the built-ins, validation (a bad file, 64 KiB + 1), storage in
# /var/lib/ruya-input/profiles/<profile>/ (0700 / 0600, ruya-input's, unreadable to the profile
# user), a restart keeps them, a game's controls over its emulator's (RUY-2452), the bus policy; `check`'s probe also remaps South to East on a live
# virtual pad and reads East (the remap changes the virtual pad's output). `caps` (RUY-39 / T-368) lists the probe's uinput pad through ListDevices and
# checks its GetCapabilities descriptor (an unknown model: what the kernel shows, nothing inferred) and
# that StartTest answers; a test that busctl starts ends at once with reason "caller" (busctl leaves
# the bus), which the journal says. Since RUY-409 the shell drives the route itself, so `check` and `shell`
# first make their own state (RUY-430): they stop every running app through Session1, lock and sign
# $me in again, and wait for the route `shell` (Home). The probe takes the route over with its own bus
# connection and leaves the bus, which locks the route (that is part of the check); `check` then gives
# the route back by Lock and a new sign-in, so the shell sends its own route again. Where the shell is
# not running, `check` skips this and works as before. `shell` (RUY-409) checks that the running shell drives the route:
# sign-in routes `shell`, launching the Wayland test app (test.ruyaos.fixture.TestWaylandClient, which
# `vm-session-check.sh display` installs) routes `app` and makes a virtual pad for a test pad, the
# Guide opens the Hub and routes `overlay` (RUY-541: the Hub's Freeze and the Thaw keep the same virtual pad event
# node, the overlay names the app and inputd logs no pad destroyed or made meanwhile), a kill -9 of the service gets the route again from the
# shell, and Lock routes `locked` and destroys the virtual pad. It also needs vm-inject-key.py in
# /root. Run it after `check` or alone; it signs in the first profile (no PIN, or PIN 1234). On an empty profile store it creates the admin "Check Admin" (PIN 1234)
# and a standard "Check Kid"; with one profile it adds "Check Other" with that admin's PIN 1234.
# Profiles that were there are used as they are; the ones the check made stay (a fresh disk).
# `close` (RUY-611) closes a running game from the Hub the way a player does (Guide, Menu, Down, Return on Close app, injected by
# vm-inject-key.py): the game's virtual pad must stay until its unit is gone (a game saves its controller choice on quit;
# LibreQuake saved joy_device -1 after its pads were destroyed under it), so the journal shows no "virtual pad ... destroyed"
# before the last journal line of the game's unit, the route stays overlay with the game's instance until the exit and is
# shell afterwards. Needs the shell running, the Wayland test app (see `shell`), vm-input-probe.py and vm-inject-key.py.
# `shutdown` and `shutdown-verify` (RUY-1238) are the two halves of `vm-reboot-check.ps1 -PadShutdown` (the queue cannot
# reboot): `shutdown` starts like `close` (test pad, test app in front, the Hub freezes it), then chooses Home, so the
# game waits frozen behind Home with its virtual pad and the route overlay, and keeps its instance in
# /root/vm-input-shutdown-instance; the reboot follows (through logind, so ruya-session's StopAll thaws and stops it).
# `shutdown-verify`, on the next boot, reads the previous boot's journal (judge_shutdown_pads): after ruya-session's "the
# system goes down" line no "virtual pad ... destroyed" and no route shell or locked of ruya-inputd before the game's unit
# ended (the shell's stop hold; before it the thaw of the stop sent "shell" and the game quit without its pad).
# `fallback` (RUY-410) checks the compositor's emergency pad reader: it masks ruya-inputd
# (systemctl mask --runtime --now), waits for the shell's journal line "ruya-shell: input fallback on"
# (3 s without an owner of org.ruyaos.Input1), locks to the picker and lets a uinput pad
# (vm-input-probe.py navpad) tap the D-pad and A until the profile without a PIN is signed in
# (Profiles1 ActiveProfile), then unmasks and checks "input fallback off" and the service back. It
# needs the shell running and the probe next to this script; it creates the standard profile
# "Check Pad" (no PIN) when every profile has one.
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
svc=org.ruyaos.Input1
path=/org/ruyaos/Input1
ifc=org.ruyaos.Input1
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
here="$(cd "$(dirname "$0")" && pwd)"
probe="$here/vm-input-probe.py"
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# The probe in a directory the profile users can read, with the modules it imports: its D-Bus client
# (vm_dbus.py, RUY-157), the vouching its stand-in devices need (vm_uinput_trust.py, RUY-1063), the
# uhid stand-ins (vm_uhid_pad.py, RUY-2301) and the steps `motion` (vm_input_motion.py, RUY-2332), `matched` and `cost`
# (vm_input_matched.py, RUY-2305) and `seat`
# (vm_input_seat.py and what it runs in the sandbox, RUY-2299).
install_probe() {
    chmod 0755 "$1"
    install -m 0644 "$probe" "$1/vm-input-probe.py"
    for m in vm_dbus.py vm_uinput_trust.py vm_uhid_pad.py vm_input_motion.py vm_input_matched.py vm_input_seat.py pad-sdl-probe.py libruya.so; do
        [ -f "$here/$m" ] && install -m 0644 "$here/$m" "$1/$m"
    done
    [ -f "$here/two-players" ] && install -m 0755 "$here/two-players" "$1/two-players"
    return 0
}

profiles() { busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"'; }

# Two profile accounts: the signed-in one and another.
two_profiles() {
    local ids
    ids="$(profiles)"
    if [ -z "$ids" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "" "" 2 name s "Check Admin" role s admin 1234 >/dev/null
        ids="$(profiles)"
    fi
    if [ "$(echo "$ids" | wc -l)" -lt 2 ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$(echo "$ids" | head -1)" 1234 2 name s "Check Kid" role s standard "" >/dev/null
        ids="$(profiles)"
    fi
    me="$(echo "$ids" | head -1)"
    other="$(echo "$ids" | grep -v "^$me\$" | head -1)"
}

nav_input() {
    local d
    for d in /sys/class/input/input*; do
        [ "$(cat "$d/name" 2>/dev/null)" = "RuyaOS Navigation" ] && { basename "$d"; return; }
    done
}

# --- bus_refuses begin (test-vm-checks.sh runs this block)
# The bus refuses user $1 the Input1 call $2...: its access-denied error, not just any (a wrong signature is one too).
bus_refuses() {
    local who="$1" out; shift
    out="$(runuser -u "$who" -- busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1)" && { bad "$who could call $1: $out"; return; }
    case "$out" in *"ccess denied"*|*AccessDenied*) ok "$1 from $who: access denied" ;; *) bad "$1 from $who failed otherwise: $out" ;; esac
}
# --- bus_refuses end

unit_check() {
    echo "--- unit, user and bus policy"
    if systemctl is-active ruya-inputd >/dev/null; then ok "ruya-inputd is active"; else bad "ruya-inputd not active"; return 1; fi
    local pid user owner out
    pid="$(systemctl show -p MainPID --value ruya-inputd)"
    user="$(ps -o user= -p "$pid" | tr -d ' ')"
    [ "$user" = ruya-input ] && ok "it runs as ruya-input" || bad "it runs as '$user'"
    owner="$(busctl --system status "$svc" 2>/dev/null | grep -E '^UID=' | head -1)"
    [ "$owner" = "UID=$(id -u ruya-input)" ] && ok "ruya-input owns $svc" || bad "owner of $svc: '$owner'"
    out="$(busctl --system get-property "$svc" "$path" "$ifc" Route 2>&1)"
    echo "Route: $out"
    case "$out" in 's "shell"'|'s "locked"') ok "the Route property reads ($out)";; *) bad "Route: $out";; esac
    bus_refuses nobody ListDevices
    bus_refuses "ruya-$me" SetRoute ssssss app x org.x.Y flatpak:org.x.Y "$me" xbox
    if lsmod | grep -qw '^joydev'; then bad "joydev is loaded (legacy js nodes, 06 section 3)"; else ok "joydev is not loaded"; fi
    if modprobe joydev >/dev/null 2>&1; then bad "modprobe joydev succeeded"; modprobe -r joydev; else ok "modprobe joydev is refused (blacklisted)"; fi
    if lsinitrd "/usr/lib/modules/$(uname -r)/initramfs.img" 2>/dev/null | grep -q 'joydev\.ko'; then bad "joydev is in the initramfs"; else ok "joydev is not in the initramfs"; fi
    # RUY-1063: ruya-input owns it (mode 0600; the signed-in profile's ACL entry shows as the group bits).
    [ "$(stat -c '%U' /dev/uinput)" = ruya-input ] && ok "/dev/uinput is ruya-input's" || bad "/dev/uinput: $(stat -c '%U %G %a' /dev/uinput)"
}

# RUY-2321: the kernel's own keyboard shortcuts. With ctrl-alt-del 0 the kernel turns Ctrl+Alt+Del into SIGINT to
# init; seven in two seconds are systemd's burst. Sent only when the settings hold: without them it restarts.
# CHECK_INIT_INT stands in for the signal in the host fixtures.
kernel_keys_check() {
    echo "--- Ctrl+Alt+Del and SysRq do nothing, whichever keyboard sends them (RUY-2321)"
    local sysrq cad load burst jobs held=1
    sysrq="$(sysctl -n kernel.sysrq)"; cad="$(sysctl -n kernel.ctrl-alt-del)"
    load="$(systemctl show -P LoadState ctrl-alt-del.target)"; burst="$(systemctl show -P CtrlAltDelBurstAction)"
    [ "$sysrq" = 0 ] && ok "SysRq is off" || bad "kernel.sysrq is '$sysrq', want 0"
    [ "$cad" = 0 ] && ok "the kernel leaves Ctrl+Alt+Del to init" || { held=0; bad "kernel.ctrl-alt-del is '$cad', want 0"; }
    [ "$load" = masked ] && ok "ctrl-alt-del.target is masked" || { held=0; bad "ctrl-alt-del.target is '$load', want masked"; }
    [ "$burst" = none ] && ok "a burst of Ctrl+Alt+Del forces nothing" || { held=0; bad "CtrlAltDelBurstAction is '$burst', want none"; }
    [ "$held" = 1 ] || { bad "Ctrl+Alt+Del not sent: it would restart the console"; return; }
    # The real signal is for a console's init alone, never for the init of the host that runs the fixtures.
    [ -n "${CHECK_INIT_INT:-}" ] || [ -e /run/ostree-booted ] || { bad "Ctrl+Alt+Del not sent: this is not a RuyaOS console"; return; }
    for _ in 1 2 3 4 5 6 7 8; do ${CHECK_INIT_INT:-kill -INT 1}; sleep 0.1; done
    sleep 1
    jobs="$(systemctl list-jobs --no-legend)" || { bad "systemctl list-jobs failed: cannot tell what Ctrl+Alt+Del started"; return; }
    jobs="$(grep -E 'reboot|shutdown|ctrl-alt-del' <<< "$jobs")"
    [ -z "$jobs" ] && ok "eight Ctrl+Alt+Del in a second start nothing" || bad "Ctrl+Alt+Del started: $jobs"
}

routing_check() {
    echo "--- routing, ACLs, conformance and rumble (vm-input-probe.py)"
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    local since line dir
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    # The probe runs again as the profile users (the game, the refused opens): /root is 0700.
    dir="$(mktemp -d /var/tmp/ruya-input-check.XXXXXX)"
    install_probe "$dir"
    while IFS= read -r line; do
        case "$line" in
        PASS:*) ok "${line#PASS: }" ;;
        FAIL:*) bad "${line#FAIL: }" ;;
        *) echo "$line"; bad "the probe printed an unexpected line (traceback?)" ;;
        esac
    done < <(cd "$dir" && python3 "$dir/vm-input-probe.py" check --user "ruya-$me" --profile "$me" --other "ruya-$other" 2>&1)
    rm -rf "$dir"
    local log
    log="$(journalctl -u ruya-inputd --since "$since" --no-pager -o cat)"
    echo "$log" | grep -q "ready for ruya-$me (/dev/input/event[0-9]*, udev add)" \
        && ok "journal: the virtual pad was announced after its udev add event" \
        || bad "journal: no 'ready for ruya-$me (..., udev add)' line"
    echo "$log" | grep -q "re-asserted after udev change" \
        && ok "journal: the ACL was re-asserted after the change event" \
        || bad "journal: no 're-asserted after udev change' line"
    echo "$log" | grep -q "no udev event in 2 s\|no udev monitor" \
        && bad "journal: the udev monitor did not deliver (fallback used)" \
        || ok "journal: the udev monitor delivered (no fallback)"
    echo "$log" | grep -q "the route's caller .* left the bus: route locked" \
        && ok "journal: the caller leaving locked the route" \
        || bad "journal: no 'left the bus: route locked' line"
}

restart_check() {
    echo "--- kill -9: the navigation keyboard is back within 0.5 s, the shell opens it"
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    local i out ms spid fds node worst=0 times="" median
    for i in 1 2 3; do
        # vm-input-probe.py restart: kill -9, then polls sysfs every 5 ms for a new navigation node.
        out="$(python3 "$probe" restart)"
        ms="${out##* }"
        case "$out" in
        *" none "*|no-pid) bad "run $i: $out"; ms=5000 ;;
        *) echo "run $i: ${out% *} in $ms ms" ;;
        esac
        [ "$ms" -gt "$worst" ] && worst="$ms"
        times="$times$ms "
        sleep 2
    done
    # RUY-597: the median of the three must be <= 500 ms and the worst <= 1000 ms.
    median="$(printf '%s\n' $times | sort -n | sed -n 2p)"
    echo "restart times: $times(ms), median $median, worst $worst"
    if [ "$median" -gt 500 ]; then
        bad "navigation keyboard back: median $median ms is over 500 ms (runs: $times; target 0.5 s)"
    elif [ "$worst" -gt 1000 ]; then
        bad "navigation keyboard back: worst run $worst ms is over the 1000 ms ceiling (median $median ms; runs: $times)"
    else
        ok "navigation keyboard back: median $median ms (<= 500), worst $worst ms (<= 1000) (target 0.5 s)"
    fi
    spid="$(pgrep -u ruya-shell -x ruya-shell | head -1)"
    if [ -z "$spid" ]; then echo "UNVERIFIED: the shell is not running; cannot check that it opened the new node"; return; fi
    node="/dev/input/$(basename "$(ls -d /sys/class/input/"$(nav_input)"/event* 2>/dev/null | head -1)")"
    fds="$(ls -l /proc/"$spid"/fd 2>/dev/null | grep -c " $node\$")"
    [ "$fds" -ge 1 ] && ok "the shell has the new navigation node $node open: it stays navigable" || bad "the shell does not hold $node open"
    [ "$(systemctl show -p NRestarts --value ruya-inputd)" -ge 3 ] && ok "systemd restarted it (NRestarts $(systemctl show -p NRestarts --value ruya-inputd))" || bad "NRestarts too low"
}

# Controller profiles (RUY-42, 06 section 7) over busctl: built-ins, validation and its hostile cases,
# storage in the StateDirectory (0700 / 0600, owned by ruya-input), a restart keeps them, the bus
# policy. The remap on a live virtual pad is in `check` (vm-input-probe.py).
profiles_check() {
    echo "--- controller profiles (RUY-42)"
    local out dir file big
    dir="/var/lib/ruya-input/profiles/$me"
    file="$dir/vm-check-keep.json"
    out="$(busctl --system call "$svc" "$path" "$ifc" ListProfiles s "$me" 2>&1)"
    case "$out" in *'"ok"'*'"default"'*'"nintendo"'*) ok "ListProfiles lists the built-ins default and nintendo" ;; *) bad "ListProfiles: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" ListProfiles s shell 2>&1)"
    case "$out" in *'"unknown-profile"'*) ok "ListProfiles for ruya-shell: unknown-profile" ;; *) bad "ListProfiles shell: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" ValidateProfile s '{"schema_version":2,"id":"x","name":"x","scope":{"type":"global"},"script":"rm -rf /"}' 2>&1)"
    case "$out" in
    *'"invalid"'*'/schema_version: must be 1'*|*'"invalid"'*'unknown field script'*)
        echo "$out" | grep -q '/schema_version: must be 1' && echo "$out" | grep -q '/: unknown field script'             && ok "ValidateProfile refuses a bad file with path: message lines" || bad "ValidateProfile: $out" ;;
    *) bad "ValidateProfile: $out" ;;
    esac
    big="$(python3 -c 'import json; print(json.dumps({"schema_version": 1, "id": "big", "name": "B", "scope": {"type": "global"}}) + " " * 65536)')"
    out="$(busctl --system call "$svc" "$path" "$ifc" ValidateProfile s "$big" 2>&1)"
    case "$out" in *'"invalid"'*'larger than 65536 bytes'*) ok "ValidateProfile refuses more than 64 KiB" ;; *) bad "ValidateProfile of 64 KiB + 1: ${out:0:200}" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" SaveProfile ss "$me" '{"schema_version":1,"id":"vm-check-keep","name":"VM check","scope":{"type":"global"},"inherits":"nintendo"}' 2>&1)"
    case "$out" in *'"ok" "vm-check-keep"'*) ok "SaveProfile: ok" ;; *) bad "SaveProfile: $out" ;; esac
    [ "$(stat -c '%U %a' "$dir" 2>/dev/null)" = "ruya-input 700" ] && ok "$dir is ruya-input's, 0700" || bad "$dir: $(stat -c '%U %a' "$dir" 2>&1)"
    [ "$(stat -c '%U %a' "$file" 2>/dev/null)" = "ruya-input 600" ] && ok "the profile file is ruya-input's, 0600" || bad "$file: $(stat -c '%U %a' "$file" 2>&1)"
    runuser -u "ruya-$me" -- cat "$file" >/dev/null 2>&1 && bad "ruya-$me can read the stored profile" || ok "the profile user cannot read the stored file"
    out="$(busctl --system call "$svc" "$path" "$ifc" DeleteProfile ss "$me" nintendo 2>&1)"
    case "$out" in *'"not-allowed"'*) ok "DeleteProfile of a built-in: not-allowed" ;; *) bad "DeleteProfile nintendo: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" SaveProfile ss "$me" '{"schema_version":1,"id":"vm-check-orphan","name":"O","scope":{"type":"global"},"inherits":"ghost"}' 2>&1)"
    case "$out" in *'"invalid"'*'no built-in profile'*) ok "SaveProfile with a layout that is no built-in: invalid" ;; *) bad "SaveProfile orphan: $out" ;; esac
    game_controls_save
    systemctl restart ruya-inputd
    sleep 1
    game_controls_check
    game_removed_check
    out="$(busctl --system call "$svc" "$path" "$ifc" ListProfiles s "$me" 2>&1)"
    case "$out" in *'"vm-check-keep"'*) ok "the profile survives a restart of the service" ;; *) bad "after the restart: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" GetEffectiveProfile ssss "$me" "" "" "" 2>&1)"
    case "$out" in *'"ok"'*'inner_deadzone'*) ok "GetEffectiveProfile answers the merged profile" ;; *) bad "GetEffectiveProfile: ${out:0:200}" ;; esac
    bus_refuses nobody ListProfiles s "$me"
    out="$(busctl --system call "$svc" "$path" "$ifc" DeleteProfile ss "$me" vm-check-keep 2>&1)"
    case "$out" in *'"ok"'*) ok "DeleteProfile: ok" ;; *) bad "DeleteProfile: $out" ;; esac
    [ ! -e "$file" ] && ok "the file is gone" || bad "$file is still there"
}

# --- game controls begin (test-vm-checks.sh runs this block)
# Controls for one game (RUY-2452, 06 section 7.1), over busctl: a ROM's profile over its emulator's, assigned to the
# item (game_controls_save), kept over a restart and gone with ForgetItemControls (game_controls_check). A removed
# game's (RUY-2455): StoredItems lists it and ForgetItemControls with profile "" takes it for every player
# (game_removed_check). On a live pad: `check` (vm-input-probe.py).
game_app=${fixture_ns}.Emu
game_rom=rom:0123456789abcdef0123456789abcdef
input1() { busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }
game_controls_save() {
    echo "--- controls for one game (RUY-2452)"
    local out id item
    for id in vm-check-emu vm-check-rom; do
        item="$game_rom"; [ "$id" = vm-check-emu ] && item="flatpak:$game_app"
        out="$(input1 SaveProfile ss "$me" '{"schema_version":1,"id":"'"$id"'","name":"VM check","scope":{"type":"game","game_id":"'"$item"'"}}')"
        case "$out" in *'"ok" "'"$id"'"'*) ok "SaveProfile for $item: ok" ;; *) bad "SaveProfile for $item: $out" ;; esac
        out="$(input1 AssignProfile ssss "$me" "$item" "" "$id")"
        [ "$out" = 's "ok"' ] && ok "AssignProfile to $item: ok" || bad "AssignProfile to $item: $out"
    done
    out="$(input1 AssignProfile ssss "$me" steam:70 "" "")"
    [ "$out" = 's "invalid"' ] && ok "AssignProfile to a Steam game: invalid" || bad "AssignProfile to a Steam game: $out"
}
# The profiles a pad gets in the game, the game's first: what GetEffectiveProfile answers after the document.
game_chain() { local out; out="$(input1 GetEffectiveProfile ssss "$me" "" "$game_app" "$game_rom")"; echo "${out##*\}\"}"; }
game_controls_check() {
    local out dir="${INPUT_STATE_DIR:-/var/lib/ruya-input}/profiles/$me"
    out="$(game_chain)"
    case "$out" in *'"vm-check-rom" "vm-check-emu" '*) ok "after the restart the game's controls stand on its emulator's" ;; *) bad "the game's chain after the restart: $out" ;; esac
    out="$(input1 ForgetItemControls ss "$me" "$game_rom")"
    [ "$out" = 's "ok"' ] && ok "ForgetItemControls: ok" || bad "ForgetItemControls: $out"
    out="$(game_chain)"
    case "$out" in
    *vm-check-rom*) bad "the game's controls are still in force: $out" ;;
    *'"vm-check-emu" '*) ok "the game has its emulator's controls again" ;;
    *) bad "the emulator's controls went with the game's: $out" ;;
    esac
    input1 ForgetItemControls ss "$me" "flatpak:$game_app" >/dev/null
    out="$(ls "$dir" | grep -E '^vm-check-(emu|rom)' | tr '\n' ' ')"
    [ -z "$out" ] && ok "no file of the two is left" || bad "files are left in $dir: $out"
}
game_removed_check() {
    local out dir="${INPUT_STATE_DIR:-/var/lib/ruya-input}/profiles/$me"
    game_controls_save >/dev/null
    out="$(input1 StoredItems)"
    case "$out" in *"\"$game_rom\""*) ok "StoredItems lists the ROM that has controls" ;; *) bad "StoredItems without the ROM: $out" ;; esac
    out="$(input1 ForgetItemControls ss "" "$game_rom")"
    [ "$out" = 's "ok"' ] && ok "ForgetItemControls for every player: ok" || bad "ForgetItemControls for every player: $out"
    out="$(input1 StoredItems)"
    case "$out" in
    *"\"$game_rom\""*) bad "StoredItems still lists the removed ROM: $out" ;;
    *"\"flatpak:$game_app\""*) ok "StoredItems lists the emulator alone" ;;
    *) bad "StoredItems lost the emulator: $out" ;;
    esac
    [ -e "$dir/vm-check-rom.json" ] && bad "the removed ROM's file is left in $dir" || ok "the removed ROM's file is gone"
    out="$(input1 ForgetItemControls ss "" quake)"
    [ "$out" = 's "invalid"' ] && ok "ForgetItemControls of no item: invalid" || bad "ForgetItemControls of no item: $out"
    input1 ForgetItemControls ss "" "flatpak:$game_app" >/dev/null
}
# --- game controls end

# StoredConsoleProfiles' reply ('sas "ok" <n> "<id>" ...'): "ok", only profile ids, and <id> present or absent.
stored_check() { # <reply> <id> <present|absent>
    local ids n
    case "$1" in 'sas "ok" '*) ;; *) bad "StoredConsoleProfiles: $1"; return ;; esac
    n="$(echo "$1" | cut -d' ' -f3)"
    ids="$(echo "$1" | cut -d' ' -f4- | grep -o '"[^"]*"' | tr -d '"')"
    [ "$(echo "$ids" | grep -c .)" = "$n" ] || { bad "StoredConsoleProfiles: $n ids announced, not what it lists: $1"; return; }
    if echo "$ids" | grep -qvE '^[A-Za-z0-9_-]{1,32}$'; then
        bad "StoredConsoleProfiles lists a name that is no profile id: $1"
    else
        ok "StoredConsoleProfiles lists profile ids only ($n)"
    fi
    if echo "$ids" | grep -qx "$2"; then
        [ "$3" = present ] && ok "StoredConsoleProfiles lists $2" || bad "StoredConsoleProfiles still lists $2"
    else
        [ "$3" = absent ] && ok "StoredConsoleProfiles no longer lists $2" || bad "StoredConsoleProfiles does not list $2: $1"
    fi
}

# RUY-468 (06 section 7, "Storage"): a console profile's controller profiles go with it. busctl plays the shell:
# a throwaway profile "Check Forget" (no PIN, made as the admin $me with PIN 1234) gets a directory through
# SaveProfile, is deleted in Profiles1, and ForgetConsoleProfile removes the directory (a second call is "ok" too);
# StoredConsoleProfiles lists ids only, with it before and without it after. ForgetConsoleProfile "../x" answers
# "invalid" and leaves the state directory as it was (a sentinel $state/x/keep is made for it, removed at the end).
forget_check() {
    echo "--- a console profile's controller profiles go with it (RUY-468)"
    local state root out gone dir before after
    state="${INPUT_STATE_DIR:-/var/lib/ruya-input}"
    root="$state/profiles"
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$me" 1234 2 name s "Check Forget" role s standard "" 2>&1)"
    gone=""; case "$out" in 'ssuu "ok" '*) gone="$(echo "$out" | cut -d'"' -f4)" ;; esac
    [ -n "$gone" ] && ok "CreateProfile made $gone (Check Forget)" || { bad "CreateProfile Check Forget: $out"; return; }
    dir="$root/$gone"
    out="$(busctl --system call "$svc" "$path" "$ifc" SaveProfile ss "$gone" '{"schema_version":1,"id":"vm-check-forget","name":"VM check","scope":{"type":"global"}}' 2>&1)"
    case "$out" in *'"ok" "vm-check-forget"'*) ok "SaveProfile for $gone: ok" ;; *) bad "SaveProfile for $gone: $out" ;; esac
    [ -f "$dir/vm-check-forget.json" ] && ok "$dir holds the saved profile" || bad "$dir/vm-check-forget.json is not there"
    stored_check "$(busctl --system call "$svc" "$path" "$ifc" StoredConsoleProfiles 2>&1)" "$gone" present
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$me" 1234 "$gone" 2>&1)"
    case "$out" in 'suu "ok"'*) ok "DeleteProfile $gone in Profiles1: ok" ;; *) bad "DeleteProfile $gone: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" ForgetConsoleProfile s "$gone" 2>&1)"
    [ "$out" = 's "ok"' ] && ok "ForgetConsoleProfile $gone: ok" || bad "ForgetConsoleProfile $gone: $out"
    [ ! -e "$dir" ] && ok "$dir is gone" || bad "$dir is still there"
    out="$(busctl --system call "$svc" "$path" "$ifc" ForgetConsoleProfile s "$gone" 2>&1)"
    [ "$out" = 's "ok"' ] && ok "a second ForgetConsoleProfile $gone: ok (nothing there)" || bad "a second ForgetConsoleProfile $gone: $out"
    stored_check "$(busctl --system call "$svc" "$path" "$ifc" StoredConsoleProfiles 2>&1)" "$gone" absent
    mkdir -p "$state/x"
    echo keep > "$state/x/keep"
    before="$(find "$state" -mindepth 1 | sort)"
    out="$(busctl --system call "$svc" "$path" "$ifc" ForgetConsoleProfile s "../x" 2>&1)"
    after="$(find "$state" -mindepth 1 | sort)"
    [ "$out" = 's "invalid"' ] && ok "ForgetConsoleProfile ../x: invalid" || bad "ForgetConsoleProfile ../x: $out"
    [ -f "$state/x/keep" ] && [ "$before" = "$after" ] && ok "ForgetConsoleProfile ../x: nothing in $state changed" \
        || bad "ForgetConsoleProfile ../x changed $state: $(diff <(echo "$before") <(echo "$after") | head -5 | tr '\n' ' ')"
    rm -rf "$state/x"
}

security_check() {
    echo "--- systemd-analyze security ruya-inputd"
    local out level
    out="$(systemd-analyze security ruya-inputd --no-pager 2>&1)"
    echo "$out" | grep -E '✗|Overall' | tail -25
    level="$(echo "$out" | grep -o 'Overall exposure level for ruya-inputd.service: [0-9.]*' | grep -o '[0-9.]*$')"
    [ -n "$level" ] && ok "exposure $level (baseline in image/security-baseline.json, vm-security-check.sh)" || bad "no exposure level"
}

# The route as the service holds it: shell | app | overlay | locked.
route_now() { busctl --system get-property "$svc" "$path" "$ifc" Route 2>/dev/null | cut -d'"' -f2; }
# Waits up to $2 seconds for the Route property to read $1.
wait_route() {
    local n=0
    while [ "$n" -lt "$(( $2 * 10 ))" ]; do   # vmt-wait: RUY-2050 a counted poll
        [ "$(route_now)" = "$1" ] && return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
# The event node of a virtual pad (phys ruya-input/pad<n>), or "".
virtual_pad() {
    local d
    for d in /sys/class/input/input*; do
        case "$(cat "$d/phys" 2>/dev/null)" in ruya-input/pad*) basename "$(ls -d "$d"/event* 2>/dev/null | head -1)"; return;; esac
    done
}
# How many running apps Session1 reports frozen (the form vm-app-check.sh greps for).
frozen_count() {
    runuser -u ruya-shell -- busctl --system --json=short call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 ListRunning 2>/dev/null \
        | grep -o '"frozen":{"type":"b","data":true}' | wc -l
}
wait_pad() {   # $1: present | gone, $2: seconds
    local n=0
    while [ "$n" -lt "$(( $2 * 10 ))" ]; do   # vmt-wait: RUY-2050 a counted poll
        if [ -n "$(virtual_pad)" ]; then [ "$1" = present ] && return 0; else [ "$1" = gone ] && return 0; fi
        sleep 0.1; n=$((n + 1))
    done
    return 1
}

# Stops every running app through Session1 (as ruya-shell) and waits until ListRunning is empty.
stop_all_apps() {
    local ssvc=org.ruyaos.Session1 spath=/org/ruyaos/Session1 list i n=0
    list="$(runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -o 'ruya-app-[^"]*\.service' | sort -u)"
    for i in $list; do
        echo "stopping the running app $i"
        runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" Stop s "$i" >/dev/null 2>&1
    done
    while [ "$n" -lt 200 ]; do
        runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -q 'ruya-app-' || return 0
        sleep 0.1; n=$((n + 1))
    done
    return 1
}
# Signs $me in with the PIN it has (none, or 1234). Returns 1 with a FAIL line when that fails.
sign_in_me() {
    local out
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$me" "")"
    case "$out" in 'suu "ok"'*) ;; *) out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$me" 1234)";; esac
    case "$out" in 'suu "ok"'*) return 0;; *) bad "SwitchTo $me: $out"; return 1;; esac
}
# Lock, then sign $me in: the shell sends Input1.SetRoute for each step, so the route ends as `shell`.
# Needs the shell. Returns 1 with a FAIL line when the route does not settle.
settle_route() {
    local n=0
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    # The route may read `locked` already (the probe left the bus), so wait for the picker instead, and
    # give the shell a second to send: it sends on changes only, and a sign-in right behind the Lock
    # would leave its last sent route (shell) unchanged and send nothing.
    until [ -z "$(active_profile)" ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    [ -z "$(active_profile)" ] || { bad "Lock left $(active_profile) signed in"; return 1; }
    sleep 1
    wait_route locked 5 || { bad "after Lock the route reads '$(route_now)'"; return 1; }
    sign_in_me || return 1
    wait_route shell 10 || { bad "signed in at Home: the route reads '$(route_now)', not shell"; return 1; }
}
# Own state for `check` (RUY-430): no app in front, $me at Home, the route shell.
prepare_state() {
    echo "--- own state: no running app, $me at Home, the route shell (RUY-430)"
    if ! pgrep -u ruya-shell -x ruya-shell >/dev/null; then
        echo "NOTE: the shell is not running: the route is left as it is"
        return
    fi
    stop_all_apps && ok "no app is running" || bad "an app is still running after Stop"
    settle_route && ok "$me is at Home and the route is shell"
}
# After the probe left the bus the route is locked; the shell does not know (it sends on changes only).
restore_state() {
    pgrep -u ruya-shell -x ruya-shell >/dev/null || return
    settle_route && ok "the route is given back: the shell routes shell again"
}

# RUY-121: only a seated pad gets a virtual pad, and SwitchTo over busctl signs $me in without a pad (no press):
# the test pad of `vm-input-probe.py pad` ("Ruya VM Check Pad") joins as $me, which makes it player 1 (pad1).
seat_test_pad() {
    local id="" out n=0
    until [ -n "$id" ] || [ "$n" -ge 50 ]; do
        id="$(busctl --system --json=short call "$svc" "$path" "$ifc" ListDevices 2>/dev/null | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)["data"][0]
except (ValueError, KeyError, IndexError):
    rows = []
print(next((r["id"]["data"] for r in rows if r.get("name", {}).get("data") == "Ruya VM Check Pad"), ""))')"
        [ -n "$id" ] || { sleep 0.1; n=$((n + 1)); }
    done
    [ -n "$id" ] || { bad "the test pad is not in ListDevices"; return 1; }
    out="$(busctl --system call "$svc" "$path" "$ifc" JoinPlayer ss "$id" "$me")"
    case "$out" in 'su "ok" 1') ok "JoinPlayer: the test pad is player 1 ($id)" ;; *) bad "JoinPlayer $id $me: $out"; return 1 ;; esac
    test_pad="$id"
}
# Waits up to $1 seconds for a virtual pad with phys ruya-input/pad1 (player 1's).
wait_pad1() {
    local d n=0
    while [ "$n" -lt "$(( $1 * 10 ))" ]; do   # vmt-wait: RUY-2050 a counted poll
        for d in /sys/class/input/input*; do
            [ "$(cat "$d/phys" 2>/dev/null)" = ruya-input/pad1 ] && return 0
        done
        sleep 0.1; n=$((n + 1))
    done
    return 1
}

shell_check() {
    echo "--- the shell drives the route (RUY-409)"
    local wclient=${fixture_ns}.TestWaylandClient ssvc=org.ruyaos.Session1 spath=/org/ruyaos/Session1
    local suid since out inst padpid line
    suid="$(id -u ruya-shell)"
    pgrep -u ruya-shell -x ruya-shell >/dev/null || { bad "the shell is not running"; return; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    [ -f /root/vm-inject-key.py ] || { bad "/root/vm-inject-key.py is missing: copy it there"; return; }
    flatpak info --system "$wclient" >/dev/null 2>&1 || { bad "$wclient is not installed: run 'vm-session-check.sh display' first and not display-clean, which removes it"; return; }
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    python3 "$probe" pad 300 > /var/tmp/ruya-input-pad.log 2>&1 &
    padpid=$!
    local n=0; until grep -q "^pad " /var/tmp/ruya-input-pad.log || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    grep -q "^pad ready" /var/tmp/ruya-input-pad.log && ok "a test pad is connected ($(cat /var/tmp/ruya-input-pad.log))" || { bad "no test pad: $(cat /var/tmp/ruya-input-pad.log)"; kill "$padpid"; return; }

    # An app left by an earlier check (vm-session-check.sh display) would make Launch answer already-running.
    stop_all_apps && ok "no app is running before the test app starts" || { bad "an app is still running after Stop"; kill "$padpid"; return; }
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    wait_route locked 5 && ok "Lock: the shell routes locked" || bad "after Lock the route reads '$(route_now)'"
    sign_in_me && ok "$me signed in" || { kill "$padpid"; return; }
    wait_route shell 5 && ok "signed in at Home: the route is shell" || bad "after sign-in the route reads '$(route_now)'"
    [ -z "$(virtual_pad)" ] && ok "no virtual pad at Home" || bad "a virtual pad exists at Home: $(virtual_pad)"
    seat_test_pad || { kill "$padpid"; return; }

    out="$(runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" Launch ss "$wclient" "$me")"
    inst=""; case "$out" in 'ss "ok" '*) inst="$(echo "$out" | cut -d'"' -f4)";; esac
    [ -n "$inst" ] && ok "Launch $wclient as $me: $inst" || { bad "Launch: $out"; kill "$padpid"; return; }
    wait_route app 60 && ok "the test app in front: the route is app" || bad "with the app in front the route reads '$(route_now)'"
    wait_pad present 5 && ok "the test pad has a virtual pad for $me ($(virtual_pad))" || bad "no virtual pad with the app in front"

    # RUY-541: the Hub's Freeze keeps the app's virtual pad: the same event node under the Hub (frozen)
    # and after the Thaw, the overlay names the app, and inputd logs no pad destroyed or made meanwhile.
    local node_before hubsince n=0
    node_before="$(virtual_pad)"
    sleep 1                                      # journalctl --since has whole seconds
    hubsince="$(date '+%Y-%m-%d %H:%M:%S')"
    python3 /root/vm-inject-key.py guide >/dev/null 2>&1
    wait_route overlay 10 && ok "Guide opened the Hub: the route is overlay" || bad "with the Hub open the route reads '$(route_now)'"
    until [ "$(frozen_count)" -ge 1 ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    [ "$(frozen_count)" -ge 1 ] && ok "the Hub froze the app" || bad "the Hub did not freeze the app (Pause games in the Hub off?)"
    sleep 1                                      # an overlay without the instance would destroy the pad by now
    [ -n "$node_before" ] && [ "$(virtual_pad)" = "$node_before" ] && ok "the frozen app keeps its virtual pad ($node_before)" || bad "under the Hub the virtual pad is '$(virtual_pad)', before it was '$node_before'"
    python3 /root/vm-inject-key.py guide >/dev/null 2>&1
    wait_route app 10 && ok "Guide closed the Hub: the route is app again" || bad "after the Hub the route reads '$(route_now)'"
    n=0; until [ "$(frozen_count)" = 0 ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    [ "$(frozen_count)" = 0 ] && ok "the app was thawed" || bad "the app is still frozen after the Hub closed"
    [ "$(virtual_pad)" = "$node_before" ] && ok "after the Thaw the app has the same virtual pad ($node_before)" || bad "after the Thaw the virtual pad is '$(virtual_pad)', before the Hub '$node_before'"
    line="$(journalctl -u ruya-inputd --since "$hubsince" --no-pager -o cat | grep -E "virtual pad ruya-input/pad[0-9]+ (destroyed|created )|route overlay instance '' ")"
    [ -z "$line" ] && ok "journal: no virtual pad destroyed or made through the Hub, and the overlay named the app" || { echo "$line" | head -5; bad "journal: the Hub destroyed or made a virtual pad, or sent an overlay without the instance"; }

    # A restarted service starts in shell: the shell sends its route again (QDBusServiceWatcher).
    kill -9 "$(systemctl show -p MainPID --value ruya-inputd)"
    wait_route app 10 && ok "after kill -9 the shell routed app again" || bad "after kill -9 the route reads '$(route_now)'"
    # A new process knows no seats (RUY-121): the shell joins the players it knew again (Input replays them on the
    # new owner), so the test pad is player 1 and pad1 again. This waits for pad1 and for seat 1 on the test pad, not
    # for any pad (with the seat gate off before RUY-122 an unseated pad had a pad5 too).
    wait_pad1 5 && ok "... and the app has pad1 again" || bad "no ruya-input/pad1 after the restart: the shell did not join its players again"
    busctl --system call "$svc" "$path" "$ifc" ListPlayers | grep -q "\"$test_pad\"" \
        && ok "ListPlayers: the shell seated the test pad again ($test_pad)" \
        || bad "after the restart ListPlayers lacks the test pad: $(busctl --system call "$svc" "$path" "$ifc" ListPlayers)"

    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    wait_route locked 5 && ok "Lock with the app in front: the route is locked" || bad "after Lock the route reads '$(route_now)'"
    wait_pad gone 5 && ok "Lock destroyed the virtual pad" || bad "a virtual pad still exists after Lock: $(virtual_pad)"

    runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" Stop s "$inst" >/dev/null 2>&1
    kill "$padpid" 2>/dev/null
    line="$(journalctl -u ruya-inputd --since "$since" --no-pager -o cat | grep -E "^ruya-inputd: route (shell|app|overlay|locked) ")"
    echo "$line" | head -8
    if echo "$line" | grep -q "^ruya-inputd: route app instance '$inst' app '$wclient' profile '$me'"; then
        ok "journal: the shell routed app with Session1's instance, the app id and $me"
    else
        bad "journal: no route app line for $inst, $wclient and $me"
    fi
    if journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a -q "ruya-shell: Input1 SetRoute"; then
        journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a "ruya-shell: Input1 SetRoute" | head -3
        bad "the shell logged a failed or refused SetRoute"
    else
        ok "the shell logged no failed SetRoute"
    fi
}

# The start `close` and `shutdown` share (RUY-611, RUY-1238): a seated test pad (vm-input-probe.py, `pad_secs`
# seconds, immune to the SSH session's hang-up), the Wayland test app launched as $me and in front with its virtual
# pad, then the Guide's Hub over it, which freezes it and keeps that pad. Sets the caller's `inst`, `padpid`,
# `node_before` and `hub_since` (when Guide was pressed: the shell's focus lines count from there, vm_walk.py); returns 1 after a FAIL that leaves nothing to check (the pad stopped again). Needs the shell, the
# Wayland test app, the probe and vm-inject-key.py in /root, like shell_check.
hub_over_test_app() { # <pad_secs>
    local wclient=${fixture_ns}.TestWaylandClient ssvc=org.ruyaos.Session1 spath=/org/ruyaos/Session1 out n=0
    pgrep -u ruya-shell -x ruya-shell >/dev/null || { bad "the shell is not running"; return 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return 1; }
    [ -f /root/vm-inject-key.py ] || { bad "/root/vm-inject-key.py is missing: copy it there"; return 1; }
    flatpak info --system "$wclient" >/dev/null 2>&1 || { bad "$wclient is not installed: run 'vm-session-check.sh display' first and not display-clean, which removes it"; return 1; }
    nohup python3 "$probe" pad "$1" > /var/tmp/ruya-input-pad.log 2>&1 < /dev/null &
    padpid=$!
    until grep -q "^pad " /var/tmp/ruya-input-pad.log || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    grep -q "^pad ready" /var/tmp/ruya-input-pad.log && ok "a test pad is connected" || { bad "no test pad: $(cat /var/tmp/ruya-input-pad.log)"; kill "$padpid"; return 1; }
    stop_all_apps && ok "no app is running before the test app starts" || { bad "an app is still running after Stop"; kill "$padpid"; return 1; }
    settle_route || { kill "$padpid"; return 1; }
    seat_test_pad || { kill "$padpid"; return 1; }

    out="$(runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" Launch ss "$wclient" "$me")"
    inst=""; case "$out" in 'ss "ok" '*) inst="$(echo "$out" | cut -d'"' -f4)";; esac
    [ -n "$inst" ] && ok "Launch $wclient as $me: $inst" || { bad "Launch: $out"; kill "$padpid"; return 1; }
    wait_route app 60 && ok "the test app in front: the route is app" || bad "with the app in front the route reads '$(route_now)'"
    wait_pad present 5 && ok "the test pad has a virtual pad for $me ($(virtual_pad))" || bad "no virtual pad with the app in front"
    node_before="$(virtual_pad)"

    hub_since="$(date +%s.%N)"
    python3 /root/vm-inject-key.py guide >/dev/null 2>&1
    wait_route overlay 10 && ok "Guide opened the Hub: the route is overlay" || bad "with the Hub open the route reads '$(route_now)'"
    n=0; until [ "$(frozen_count)" -ge 1 ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    [ "$(frozen_count)" -ge 1 ] && ok "the Hub froze the app" || bad "the Hub did not freeze the app (Pause games in the Hub off?)"
    [ -n "$node_before" ] && [ "$(virtual_pad)" = "$node_before" ] && ok "the frozen app keeps its virtual pad ($node_before)" || bad "under the Hub the virtual pad is '$(virtual_pad)', before it was '$node_before'"
}

# RUY-611: Close app from the Hub keeps the game's virtual pads until its unit is gone.
close_check() {
    echo "--- Close app from the Hub keeps the pads until the game has exited (RUY-611)"
    local ssvc=org.ruyaos.Session1 spath=/org/ruyaos/Session1
    local inst padpid node_before hub_since closets unit_ts destroyed_ts first out n=0
    hub_over_test_app 300 || return

    # The app's row is focused when the Hub opens: Menu opens its options on Resume, Down is Close app, Return (RUY-2034).
    closets="$(date +%s.%N)"
    out="$(python3 /root/vm-inject-key.py --since "$hub_since" 'menu@quickMenuItem_app:.*' down return@optionsMenu 2>&1)" \
        || { bad "Close app was not pressed: $out"; kill "$padpid"; stop_all_apps >/dev/null 2>&1; return; }
    n=0
    until ! runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -q "$inst" || [ "$n" -ge 100 ]; do
        sleep 0.1; n=$((n + 1))
    done
    if runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -q "$inst"; then
        bad "Close app from the Hub did not end $inst (did the key presses reach the Hub?)"
    else
        ok "Close app ended $inst"
    fi
    wait_route shell 10 && ok "after the exit the route is shell" || bad "after the exit the route reads '$(route_now)'"
    wait_pad gone 5 && ok "... and the virtual pad is gone" || bad "a virtual pad still exists after the exit: $(virtual_pad)"

    # The order, by the journal's own clock: the game's unit has no later line than the first destroyed pad.
    # The app's unit lives in the profile's user manager, so `-u` (system units) finds nothing: match the user-unit
    # fields (its own lines and the manager's Stopping/Stopped lines). Only numeric stamps count: an empty result
    # used to print "-- No entries --", whose "--" compared as 0 and passed (lead-20, 0.0.81 queue).
    unit_ts="$(journalctl _SYSTEMD_USER_UNIT="$inst" + USER_UNIT="$inst" --since "@${closets%.*}" --no-pager -o short-unix 2>/dev/null | awk '$1 ~ /^[0-9]+(\.[0-9]+)?$/ {t = $1} END {print t}')"
    first="$(journalctl -u ruya-inputd --since "@${closets%.*}" --no-pager -o short-unix 2>/dev/null | grep -E "virtual pad ruya-input/pad[0-9]+ destroyed" | head -1)"
    destroyed_ts="${first%% *}"
    if [ -z "$destroyed_ts" ]; then
        bad "journal: no 'virtual pad ... destroyed' line after the Close"
    elif [ -z "$unit_ts" ]; then
        bad "journal: no line of $inst after the Close (was it run?)"
    elif awk -v d="$destroyed_ts" -v u="$unit_ts" 'BEGIN {exit !(d + 0 >= u + 0)}'; then
        ok "journal: the first pad destroyed ($destroyed_ts) is not before the game's unit ended ($unit_ts)"
    else
        echo "$first"
        bad "journal: a virtual pad was destroyed at $destroyed_ts, before the game's unit ended at $unit_ts"
    fi
    # The route changes only when the game is gone: the first `route shell` line after the Close is not before the unit's end.
    first="$(journalctl -u ruya-inputd --since "@${closets%.*}" --no-pager -o short-unix 2>/dev/null | grep -E "ruya-inputd: route (shell|locked) " | head -1)"
    if [ -n "$first" ] && [ -n "$unit_ts" ] && awk -v d="${first%% *}" -v u="$unit_ts" 'BEGIN {exit !(d + 0 >= u + 0)}'; then
        ok "journal: the route left the game only after its unit ended"
    else
        echo "$first"
        bad "journal: the route went to shell or locked before the game's unit ended (or no such line)"
    fi
    kill "$padpid" 2>/dev/null
    stop_all_apps >/dev/null 2>&1
}

# RUY-1238: the instance `shutdown` left frozen behind Home, for `shutdown-verify` on the next boot.
shutdown_state=/root/vm-input-shutdown-instance

# The first half (before the reboot): the test app frozen behind Home with its virtual pad, the route overlay.
shutdown_check() {
    echo "--- a game frozen behind Home keeps its pads through the system going down (RUY-1238): before the reboot"
    local ssvc=org.ruyaos.Session1 spath=/org/ruyaos/Session1
    local inst padpid node_before hub_since out
    rm -f "$shutdown_state"
    hub_over_test_app 900 || return              # the pad outlives this SSH session until the reboot
    # The app's row is focused when the Hub opens and nothing else runs: Down is Home, Return.
    out="$(python3 /root/vm-inject-key.py --since "$hub_since" down return@quickMenuItem_home 2>&1)" \
        || { bad "Home was not pressed: $out"; kill "$padpid"; return; }
    sleep 2                                      # Home and the route settle; a Close would have ended it by now
    runuser -u ruya-shell -- busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>/dev/null | grep -q "$inst" \
        && ok "the game still runs ($inst)" || { bad "the game is gone: Down, Return did not choose Home"; kill "$padpid"; return; }
    [ "$(frozen_count)" -ge 1 ] && ok "the game stays frozen behind Home" || bad "the game is not frozen behind Home"
    [ "$(route_now)" = overlay ] && ok "Home with the frozen game behind it: the route is overlay" || bad "at Home the route reads '$(route_now)', not overlay"
    [ "$(virtual_pad)" = "$node_before" ] && ok "the frozen game keeps its virtual pad at Home ($node_before)" || bad "at Home the virtual pad is '$(virtual_pad)', before it was '$node_before'"
    echo "$inst" > "$shutdown_state"
    echo "Ready: reboot now (systemctl reboot, through logind) and run '$0 shutdown-verify' on the next boot."
}

# --- judge_shutdown_pads begin
# The previous boot's journal (-o short-unix) on stdin; $1 the time the game's unit ended (its last line in that
# boot). After ruya-session's "the system goes down" line, no virtual pad may be destroyed and the route may not go
# to shell or locked before that end: the thawed game still finds its pads while it quits. Returns 1 on a FAIL.
judge_shutdown_pads() { # <unit end, unix seconds>
    local text down first
    text="$(cat)"
    down="$(printf '%s\n' "$text" | grep -a "ruya-session: the system goes down, stopping every app first" | head -1 | awk '{print $1}')"
    case "$down" in
        ''|*[!0-9.]*) bad "journal: no 'the system goes down' line of ruya-session (was the reboot through logind?)"; return 1 ;;
    esac
    case "$1" in
        ''|*[!0-9.]*) bad "journal: no line of the game's unit in the previous boot (was it running?)"; return 1 ;;
    esac
    awk -v d="$down" -v u="$1" 'BEGIN {exit !(u + 0 >= d + 0)}' \
        || { bad "journal: the game's unit ended at $1, before the system went down at $down"; return 1; }
    ok "journal: the system went down at $down, the game's unit ended at $1"
    first="$(printf '%s\n' "$text" | grep -a -E "ruya-inputd: (virtual pad ruya-input/pad[0-9]+ destroyed|route (shell|locked) )" \
        | awk -v d="$down" -v u="$1" '$1 ~ /^[0-9]+(\.[0-9]+)?$/ && $1 + 0 >= d + 0 && $1 + 0 < u + 0' | head -1)"
    if [ -n "$first" ]; then
        echo "    $first"
        bad "journal: the game lost its pads while it quit (a pad destroyed or the route left it before its unit ended)"
        return 1
    fi
    ok "journal: no virtual pad destroyed and no route away from the game before its unit ended"
}
# --- judge_shutdown_pads end

# The second half (on the next boot): the order in the previous boot's journal (a persistent journal, as RUY-888's
# shutdown-verify needs).
shutdown_verify() {
    echo "--- a game frozen behind Home kept its pads through the system going down (RUY-1238): the previous boot"
    local inst unit_ts
    inst="$(cat "$shutdown_state" 2>/dev/null)"
    [ -n "$inst" ] || { bad "no instance from 'shutdown' ($shutdown_state): run it before the reboot"; return; }
    [ -n "$(journalctl -b -1 --no-pager -n 1 -o cat 2>/dev/null)" ] \
        && ok "the previous boot's journal is there" || { bad "no journal of the previous boot (journalctl -b -1)"; return; }
    # The app's unit lives in the profile's user manager: its own lines and the manager's Stopping/Stopped lines.
    unit_ts="$(journalctl -b -1 _SYSTEMD_USER_UNIT="$inst" + USER_UNIT="$inst" --no-pager -o short-unix 2>/dev/null | awk '$1 ~ /^[0-9]+(\.[0-9]+)?$/ {t = $1} END {print t}')"
    journalctl -b -1 --no-pager -o short-unix 2>/dev/null | judge_shutdown_pads "$unit_ts"
    rm -f "$shutdown_state"
}

# The first profile without a PIN, as "<index> <id>" in picker order (ListProfiles), or "".
profile_without_pin() {
    busctl --system --json=short call "$psvc" "$ppath" "$psvc" ListProfiles | python3 -c '
import json, sys
rows = json.load(sys.stdin)["data"][0]
for i, row in enumerate(rows):
    if not row["has_pin"]["data"]:
        print(i, row["id"]["data"], len(rows))
        break
'
}

active_profile() { busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile 2>/dev/null | cut -d'"' -f2; }

name_owned() { busctl --system status "$svc" >/dev/null 2>&1; }

# Waits up to $2 seconds for the shell's journal (since $since) to hold a line matching $1.
wait_shell_log() {
    local n=0
    while [ "$n" -lt "$(( $2 * 5 ))" ]; do   # vmt-wait: RUY-2050 a counted poll
        journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a -q "$1" && return 0
        sleep 0.2; n=$((n + 1))
    done
    return 1
}

fallback_restore() {
    systemctl unmask --runtime ruya-inputd >/dev/null 2>&1
    systemctl start ruya-inputd >/dev/null 2>&1
}

fallback_check() {
    echo "--- the emergency pad reader (RUY-410)"
    local row idx pid total ids padpid
    suid="$(id -u ruya-shell)"
    pgrep -u ruya-shell -x ruya-shell >/dev/null || { bad "the shell is not running"; return; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active before the check"; return; }
    row="$(profile_without_pin)"
    if [ -z "$row" ]; then
        ids="$(profiles)"
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$(echo "$ids" | head -1)" 1234 2 name s "Check Pad" role s standard "" >/dev/null
        row="$(profile_without_pin)"
    fi
    [ -n "$row" ] || { bad "no profile without a PIN to sign in with"; return; }
    set -- $row; idx=$1; pid=$2; total=$3
    ok "the pad will sign in $pid (picker position $((idx + 1)) of $total)"

    since="$(date '+%Y-%m-%d %H:%M:%S')"
    trap fallback_restore EXIT
    systemctl mask --runtime --now ruya-inputd >/dev/null 2>&1
    sleep 0.5
    if name_owned; then bad "org.ruyaos.Input1 still has an owner after the mask"; fallback_restore; return; fi
    ok "ruya-inputd is masked and stopped: the name has no owner"
    if journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a -q "ruya-shell: input fallback on"; then
        bad "the fallback was on at once (it waits 3 s)"
    else
        ok "not at once"
    fi
    wait_shell_log "ruya-shell: input fallback on" 6 && ok "journal: ruya-shell: input fallback on (within 6 s)" || bad "no 'input fallback on' line within 6 s"

    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    local n=0; until [ -z "$(active_profile)" ] || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    [ -z "$(active_profile)" ] && ok "Lock: the picker is up" || bad "Lock left $(active_profile) signed in"
    sleep 1
    python3 "$probe" navpad --settle 3 --lefts "$total" --rights "$idx" > /var/tmp/ruya-input-navpad.log 2>&1 &
    padpid=$!
    n=0; until [ "$(active_profile)" = "$pid" ] || [ "$n" -ge 150 ]; do sleep 0.1; n=$((n + 1)); done
    if [ "$(active_profile)" = "$pid" ]; then
        ok "a uinput pad's D-pad and A moved the picker's focus and signed in $pid, with ruya-inputd masked"
    else
        bad "the pad did not sign in $pid (active '$(active_profile)'); probe: $(cat /var/tmp/ruya-input-navpad.log)"
    fi
    wait "$padpid" 2>/dev/null

    since="$(date '+%Y-%m-%d %H:%M:%S')"
    fallback_restore
    trap - EXIT
    n=0; until name_owned || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    name_owned && ok "unmask: ruya-inputd is back and owns org.ruyaos.Input1" || bad "the name has no owner after the unmask"
    wait_shell_log "ruya-shell: input fallback off" 5 && ok "journal: ruya-shell: input fallback off" || bad "no 'input fallback off' line within 5 s of the service's return"
    [ -n "$(nav_input)" ] && ok "the service's navigation keyboard is back" || bad "no RuyaOS Navigation device after the unmask"
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
}

caps_check() {
    echo "--- capabilities and the button test (RUY-39)"
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    local padpid id caps out since n=0
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    python3 "$probe" pad 20 > /var/tmp/ruya-input-caps.log 2>&1 &
    padpid=$!
    # RUY-473: 15 s (the probe itself waits 3 s; right after restart_check's kill -9 of inputd 5 s was too short).
    until grep -q "^pad " /var/tmp/ruya-input-caps.log || [ "$n" -ge 150 ]; do sleep 0.1; n=$((n + 1)); done
    if ! grep -q "^pad ready" /var/tmp/ruya-input-caps.log; then
        bad "no test pad: $(cat /var/tmp/ruya-input-caps.log)"
        pgrep -af vm-input-probe
        ls -l /dev/uinput
        journalctl -u ruya-inputd --no-pager -n 20 2>&1
        kill "$padpid" 2>/dev/null
        return
    fi
    n=0
    until id="$(busctl --system --json=short call "$svc" "$path" "$ifc" ListDevices 2>/dev/null | python3 -c '
import json, sys
for d in json.load(sys.stdin)["data"][0]:
    if d.get("name", {}).get("data") == "Ruya VM Check Pad":
        print(d["id"]["data"])
')" && [ -n "$id" ] || [ "$n" -ge 30 ]; do sleep 0.1; n=$((n + 1)); done
    if [ -z "$id" ]; then bad "ListDevices does not list the uinput pad"; kill "$padpid" 2>/dev/null; return; fi
    ok "ListDevices lists the uinput pad as $id"
    caps="$(busctl --system --json=short call "$svc" "$path" "$ifc" GetCapabilities s "$id" 2>&1)"
    out="$(echo "$caps" | python3 -c '
import json, sys
status, caps = json.load(sys.stdin)["data"]
c = {name: (hw, drv, av, outp) for name, hw, drv, av, outp in caps}
want = {n: (True, True, True, True) for n in ("buttons", "sticks", "analog_triggers", "dpad", "rumble")}
want.update({n: (False, False, False, False) for n in ("gyro", "accelerometer", "touchpad", "trigger_rumble",
             "adaptive_triggers", "lightbar", "player_leds", "speaker", "microphone", "battery")})
bad = [f"{n} {c.get(n)} != {w}" for n, w in want.items() if c.get(n) != w]
print(status if not bad else status + ": " + "; ".join(bad))
' 2>&1)"
    [ "$out" = ok ] && ok "GetCapabilities: buttons, sticks, analog triggers, D-pad and rumble work and reach games; nothing else is claimed" || bad "GetCapabilities: $out ($caps)"
    out="$(busctl --system call "$svc" "$path" "$ifc" GetCapabilities s nope 2>&1)"
    case "$out" in *'"unknown-device"'*) ok "GetCapabilities of an unknown id: unknown-device" ;; *) bad "GetCapabilities nope: $out" ;; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" StartTest sb "$id" false 2>&1)"
    case "$out" in
    *'"ok"'*)
        sleep 1
        journalctl -u ruya-inputd --since "$since" --no-pager | grep -q "button test for $id ended: caller" \
            && ok "StartTest ok; the test ended when busctl left the bus" || bad "no 'button test for $id ended: caller' in the journal"
        ;;
    *'"not-allowed"'*) ok "StartTest: not-allowed (the route is $(busctl --system get-property "$svc" "$path" "$ifc" Route | cut -d'"' -f2))" ;;
    *) bad "StartTest: $out" ;;
    esac
    bus_refuses nobody StartTest sb "$id" true
    kill "$padpid" 2>/dev/null
    wait "$padpid" 2>/dev/null
}

# RUY-40: the family's own confirm button. A uinput pad announcing Nintendo's vendor id (0x057e) must
# give BTN_EAST = KEY_ENTER and BTN_SOUTH = KEY_ESC on RuyaOS Navigation; "south" swaps them back, "east"
# gives every family the right button; per controller since RUY-603 (a second pad keeps its own mode). An Accept must not reach a live Home (it launches an app,
# RUY-473), so the compositor (and with it the shell) is stopped for the block and restarted by the
# EXIT trap; the probe holds the route `shell` itself. Not part of `check` (it stops the screen).
confirm_restore() {
    systemctl start 'ruya-compositor@tty1' >/dev/null 2>&1
}

confirm_check() {
    echo "--- the family's confirm button, per controller (RUY-40, RUY-603)"
    stopped_shell_probe confirm
}

# RUY-479: StartTest's hold_left_stick, over the probe's own connection (a leaving caller ends a test).
hold_check() {
    echo "--- StartTest holds the left stick's arrow keys (RUY-479)"
    # The old one-argument call is refused: the signature is (s, b).
    local out
    out="$(busctl --system call "$svc" "$path" "$ifc" StartTest s nope 2>&1)" && bad "StartTest(s) was accepted: $out" || ok "StartTest(s) without the flag is refused"
    stopped_shell_probe hold
}

# ruya-inputd announces UserActive at most every 30 s, and the gate is one timestamp for the whole
# service; a check that counts UserActive restarts the service first, so a press of an earlier check
# (the queue runs `close` right before) cannot swallow its first announcement (lead-21, 0.0.83 queue).
fresh_activity_gate() {
    systemctl restart ruya-inputd || { bad "ruya-inputd did not restart"; return 1; }
    local n=0
    until busctl --system introspect org.ruyaos.Input1 /org/ruyaos/Input1 >/dev/null 2>&1 || [ "$n" -ge 50 ]; do sleep 0.2; n=$((n + 1)); done
    if [ "$n" -ge 50 ]; then bad "ruya-inputd is not on the bus 10 s after its restart"; return 1; fi
    ok "ruya-inputd restarted: the 30 s activity gate starts empty"
}

# What a check made and has to take away again, however it ends: profiles of its own and the probe's directory.
# Interrupted it takes them away too; the exit that follows runs stopped_shell_probe's trap, which starts the screen.
made_profiles=()
made_dir=""
make_profile() {   # <name> <PIN of the admin $me>: appends its id to made_profiles
    local out
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$me" "$2" 2 name s "$1" role s standard "")"
    case "$out" in
    'ssuu "ok" '*) made_profiles+=("$(echo "$out" | cut -d'"' -f4)") ;;
    *) bad "CreateProfile $1: $out"; return 1 ;;
    esac
    ok "CreateProfile made ${made_profiles[-1]} ($1)"
}
take_away() {
    local p out
    for p in "${made_profiles[@]}"; do
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$me" 1234 "$p")"
        case "$out" in 'suu "ok"'*) ok "DeleteProfile $p: the check's profile is removed" ;; *) bad "DeleteProfile $p: $out" ;; esac
    done
    made_profiles=()
    if [ -n "$made_dir" ]; then rm -rf "$made_dir"; fi
    made_dir=""
}
interrupted() {
    trap '' INT TERM HUP
    bad "interrupted"
    take_away
    exit 1
}
take_away_when_interrupted() { trap interrupted INT TERM HUP; }

# The probe command $1 with the compositor (and the shell) stopped, so no Accept or arrow reaches Home.
stopped_shell_probe() {
    local what="$1"
    shift
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active"; return; }
    trap confirm_restore EXIT
    systemctl stop 'ruya-compositor@tty1' >/dev/null 2>&1
    local n=0
    until ! pgrep -u ruya-shell -x ruya-shell >/dev/null || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    if pgrep -u ruya-shell -x ruya-shell >/dev/null; then
        bad "the shell still runs: an Accept would reach Home"
        confirm_restore; trap - EXIT
        return
    fi
    ok "the compositor and the shell are stopped: no Accept can start anything"
    # The probe's lines are shown as they are; a FAIL: line, a traceback or a non-zero exit fails the check.
    local out rc=0
    out="$(cd "${probe_cwd:-.}" && python3 "${probe_py:-$probe}" "$what" "$@" --profile "$me" 2>&1)" || rc=$?
    [ -n "$out" ] && echo "$out"
    if [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -qE '^(FAIL:|Traceback )'; then
        fail=1
    fi
    confirm_restore
    trap - EXIT
    ok "the compositor is started again"
}

# The probe's `$1` with the shell left running, from a directory the profile users can read; its lines are shown as they
# are, and a FAIL: line, a traceback or a non-zero exit fails the check.
probe_run() {
    local dir out rc=0
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    out="$(cd "$dir" && python3 "$dir/vm-input-probe.py" "$@" 2>&1)" || rc=$?
    [ -n "$out" ] && echo "$out"
    if [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -qE '^(FAIL:|Traceback )'; then fail=1; fi
    rm -rf "$dir"
}

# RUY-583: Start reaches the shell as Qt.Key_Menu (KEY_COMPOSE through xkb; KEY_MENU would be Qt.Key_MenuKB).
count_shell_log() {
    journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a -c "$1"
}

# RUY-597: every path out of start_check closes a menu that may be open (Back; harmless on a closed menu).
start_check() {
    start_steps
    [ -f /root/vm-inject-key.py ] && python3 /root/vm-inject-key.py back >/dev/null 2>&1
    return 0
}

start_steps() {
    echo "--- Start opens the Options menu (RUY-583)"
    local padpid n
    suid="$(id -u ruya-shell)"
    pgrep -u ruya-shell -x ruya-shell >/dev/null || { bad "the shell is not running"; return; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    [ -f /root/vm-inject-key.py ] || { bad "/root/vm-inject-key.py is missing: copy it there"; return; }
    stop_all_apps || { bad "an app is still running after Stop"; return; }
    settle_route || return
    sleep 2
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    # Open with the pad's Start, close with its second Start. RUY-38: the pad is player 1's first (only its pad navigates).
    python3 "$probe" navpad --settle 3 --start 2 --join "$me" > /var/tmp/ruya-input-start.log 2>&1 &
    padpid=$!
    wait "$padpid" 2>/dev/null
    grep -q "^pad ready" /var/tmp/ruya-input-start.log || { bad "no test pad: $(cat /var/tmp/ruya-input-start.log)"; return; }
    grep -q "^joined ok 1" /var/tmp/ruya-input-start.log || { bad "the test pad is not player 1: $(cat /var/tmp/ruya-input-start.log)"; return; }
    sleep 1
    n="$(count_shell_log 'ruya-shell: options menu open (')"
    if [ "$n" = 1 ]; then
        ok "pad Start: the shell logged one 'options menu open' line ($(journalctl -b _UID="$suid" --since "$since" --no-pager -o cat | grep -a 'options menu open' | head -1))"
    else
        bad "pad Start (two taps): $n 'options menu open' lines, expected 1 (0 means Start never reached the shell as Qt.Key_Menu, or Home had no focused card: the shell logs no signal for that, so install a game first)"
    fi
    # The second tap closed it: the keyboard path (KEY_COMPOSE) opens it again.
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    python3 /root/vm-inject-key.py menu >/dev/null 2>&1
    sleep 1
    n="$(count_shell_log 'ruya-shell: options menu open (')"
    [ "$n" = 1 ] && ok "KEY_COMPOSE from a keyboard opens it too" || bad "KEY_COMPOSE: $n 'options menu open' lines, expected 1"
}

# The stable id of the probe's test pad ("Ruya VM Check Pad") in ListDevices, "" when it is not listed (5 s).
test_pad_id() {
    local id="" n=0
    until [ -n "$id" ] || [ "$n" -ge 50 ]; do
        id="$(busctl --system --json=short call "$svc" "$path" "$ifc" ListDevices 2>/dev/null | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)["data"][0]
except (ValueError, KeyError, IndexError):
    rows = []
print(next((r["id"]["data"] for r in rows if r.get("name", {}).get("data") == "Ruya VM Check Pad"), ""))')"
        [ -n "$id" ] || { sleep 0.1; n=$((n + 1)); }
    done
    echo "$id"
}

# RUY-628: "Who's playing?" with a PIN, as the shell calls it (its own D-Bus path stays unverified: the shell over
# D-Bus only through the VM over SSH). A profile "Check Joiner" (PIN 1234) is made and removed at the end. A test pad
# connects; Profiles1.VerifyPin with a wrong PIN answers wrong-pin and ActiveProfile stays, the right one answers ok
# and ActiveProfile still stays; then Input1.JoinPlayer(pad, joiner) answers ok with a seat of 2-4, and ListPlayers in
# JSON has that seat with the joiner on the pad. LeavePlayer gives the seat back.
# pad_reported <log> <pid>: the stand-in pad wrote its "pad ..." line, or ended without one.
pad_reported() { grep -q "^pad " "$1" 2>/dev/null || ! kill -0 "$2" 2>/dev/null; }
join_check() {
    local out joiner="" pad="" padpid="" padlog slot before
    pgrep -u ruya-shell -x ruya-shell >/dev/null || { bad "the shell is not running (JoinPlayer needs a signed-in route)"; return; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; return; }
    . "$here/lib/vm-wait.sh" || { bad "lib/vm-wait.sh must be next to this script"; return; }
    [ "$(active_profile)" = "$me" ] || { sign_in_me && ok "$me signed in"; } || return
    wait_route shell 10 || { bad "signed in: the route reads '$(route_now)', not shell"; return; }
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$me" 1234 2 name s "Check Joiner" role s standard 1234)"
    case "$out" in 'ssuu "ok" '*) joiner="$(echo "$out" | cut -d'"' -f4)" ;; esac
    [ -n "$joiner" ] && ok "CreateProfile made $joiner (Check Joiner, PIN 1234)" || { bad "CreateProfile Check Joiner: $out"; return; }
    padlog="${CHECK_TMP:-/var/tmp}/ruya-input-join-pad.log"
    : > "$padlog"   # before the job: an earlier run's line must not be read while the job is not scheduled yet
    python3 "$probe" pad 120 > "$padlog" 2>&1 &
    padpid=$!
    wait_for 60 pad_reported "$padlog" "$padpid"
    if grep -q "^pad ready" "$padlog"; then
        pad="$(test_pad_id)"
        [ -n "$pad" ] && ok "a test pad is connected ($pad)" || bad "the test pad is not in ListDevices"
    else
        bad "no test pad: $(cat "$padlog")"
    fi
    if [ -n "$pad" ]; then
        before="$(active_profile)"
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" VerifyPin ss "$joiner" 0000)"
        case "$out" in 'suu "wrong-pin" '*) ok "VerifyPin with a wrong PIN: $out" ;; *) bad "VerifyPin $joiner 0000: $out, not wrong-pin" ;; esac
        [ "$(active_profile)" = "$before" ] && ok "a wrong PIN changes no ActiveProfile ($before)" \
            || bad "after a wrong VerifyPin ActiveProfile reads '$(active_profile)', not '$before'"
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" VerifyPin ss "$joiner" 1234)"
        case "$out" in 'suu "ok" '*) ok "VerifyPin with the right PIN: ok" ;; *) bad "VerifyPin $joiner 1234: $out, not ok" ;; esac
        [ "$(active_profile)" = "$before" ] && ok "the right PIN signs nobody in: ActiveProfile stays $before" \
            || bad "after VerifyPin ActiveProfile reads '$(active_profile)', not '$before'"
        out="$(busctl --system call "$svc" "$path" "$ifc" JoinPlayer ss "$pad" "$joiner")"
        slot=""; case "$out" in 'su "ok" '[234]) slot="${out##* }" ;; esac
        [ -n "$slot" ] && ok "JoinPlayer: $joiner is player $slot on the test pad" || bad "JoinPlayer $pad $joiner: $out"
        if [ -n "$slot" ]; then
            out="$(busctl --system --json=short call "$svc" "$path" "$ifc" ListPlayers 2>/dev/null | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)["data"][0]
except (ValueError, KeyError, IndexError):
    rows = []
want = (int(sys.argv[1]), sys.argv[2], sys.argv[3])
seats = [(r.get("slot", {}).get("data"), r.get("profile", {}).get("data"), r.get("device_id", {}).get("data")) for r in rows]
print("yes" if want in seats else "no %s" % seats)' "$slot" "$joiner" "$pad")"
            [ "$out" = yes ] && ok "ListPlayers (JSON): seat $slot is $joiner on the test pad" || bad "ListPlayers has no seat $slot for $joiner on $pad: $out"
            out="$(busctl --system call "$svc" "$path" "$ifc" LeavePlayer u "$slot")"
            case "$out" in 's "ok"') ok "LeavePlayer $slot: the seat is given back" ;; *) bad "LeavePlayer $slot: $out" ;; esac
        fi
    fi
    [ -n "$padpid" ] && kill "$padpid" 2>/dev/null
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$me" 1234 "$joiner")"
    case "$out" in 'suu "ok"'*) ok "DeleteProfile $joiner: the check's profile is removed" ;; *) bad "DeleteProfile $joiner: $out" ;; esac
}

mode="${1:-check}"
case "$mode" in
start)
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    start_check
    ;;
confirm)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    confirm_check
    ;;
startpad)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe startpad --user "ruya-$me"
    # The prepared pad is ready (its ACL set) before the game's route binds it.
    order="$(journalctl -u ruya-inputd --since "$since" --no-pager -o cat \
        | grep -E "pads prepared for ${fixture_ns//./[.]}[.]VmCheck|virtual pad ruya-input/pad1 ready|prepared pads for ${fixture_ns//./[.]}[.]VmCheck bound" \
        | awk '/pads prepared for/ {s = 1} s && /pad1 ready/ && !b {r = 1} /bound to instance/ {b = 1} END {print s + 0, r + 0, b + 0}')"
    case "$order" in
        "1 1 1") ok "journal: pads prepared, pad1 ready, then bound to the game's instance" ;;
        *) bad "journal: prepared, ready before bound, bound: $order" ;;
    esac
    rm -rf "$dir"
    ;;
twopads)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    # With the compositor and the shell stopped (RUY-573): the shell's own SetRoute calls (its start,
    # a South press signing a no-PIN profile in) land between the probe's and fail it at random.
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe twopads --user "ruya-$me" --other "$other"
    # RUY-541: on each entry to `app` pad2 is ready (its ACL set) only after pad1 is, so a game that opens the
    # first pad it can open gets pad1; since RUY-681 both are made at once. "<entries> <pad2 ready before pad1>".
    order="$(journalctl -u ruya-inputd --since "$since" --no-pager -o cat \
        | grep -E 'virtual pad ruya-input/pad[12] (created|ready) ' \
        | awk '/pad1 created/ {r = 0} /pad1 ready/ {r = 1} /pad2 ready/ {n++; if (!r) early++} END {print n + 0, early + 0}')"
    case "$order" in
        "0 "*) bad "journal: pad2 was never ready during twopads" ;;
        *" 0") ok "journal: pad2 was ready after pad1 was ready, ${order%% *} times" ;;
        *) bad "journal: pad2 was ready before pad1 was ready (entries, early: $order)" ;;
    esac
    echo "--- a profile per pad (RUY-545)"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe twoprofiles --user "ruya-$me" --other "$other"
    rm -rf "$dir"
    ;;
players)
    # RUY-121: the players' seats, with three uinput pads and a profile made for player 2 (removed at the end).
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    echo "--- the players' seats (RUY-121): a second profile for player 2"
    take_away_when_interrupted
    make_profile "Check Player" 1234 || { echo "SOME CHECKS FAILED"; exit 1; }
    made_dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$made_dir"
    probe_cwd="$made_dir" probe_py="$made_dir/vm-input-probe.py" stopped_shell_probe players --user "ruya-$me" --other "${made_profiles[0]}"
    # RUY-124: the owners file the probe's restart read back is private to ruya-input.
    st="$(stat -c '%a %U' /var/lib/ruya-input/owners.json 2>&1)"
    [ "$st" = "600 ruya-input" ] && ok "owners.json is 0600 ruya-input" || bad "owners.json: $st (want 600 ruya-input)"
    take_away
    ;;
seathold|coop)
    # RUY-627: the seat hold under RUYA_SEAT_HOLD_SECS=5, with a profile made for player 2 (removed at the end);
    # RUY-681 (`coop`): two players under one game, player 2's pad gone past the hold, same drop-in and profile.
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    if [ "$mode" = coop ]; then
        echo "--- split-screen co-op (RUY-681): player 2's pad reaches pad2, which outlives the hold until the game ends"
    else
        echo "--- a seat is held while its pad is gone (RUY-627): RUYA_SEAT_HOLD_SECS=5, a second profile for player 2"
    fi
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$me" 1234 2 name s "Check Player" role s standard "")"
    player2=""; case "$out" in 'ssuu "ok" '*) player2="$(echo "$out" | cut -d'"' -f4)" ;; esac
    [ -n "$player2" ] && ok "CreateProfile made $player2 (Check Player)" || { bad "CreateProfile Check Player: $out"; echo "SOME CHECKS FAILED"; exit 1; }
    dropin="${SEATHOLD_DROPIN_DIR:-/run/systemd/system/ruya-inputd.service.d}"
    mkdir -p "$dropin"
    printf '[Service]\nEnvironment=RUYA_SEAT_HOLD_SECS=5\n' > "$dropin/50-ruya-check-seat-hold.conf"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    systemctl daemon-reload
    systemctl restart ruya-inputd
    n=0; until name_owned || [ "$n" -ge 50 ]; do sleep 0.1; n=$((n + 1)); done
    journalctl -u ruya-inputd --since "$since" --no-pager -o cat | grep -q 'RUYA_SEAT_HOLD_SECS: a seat is held 5 s' \
        && ok "ruya-inputd journals the shortened hold (RUYA_SEAT_HOLD_SECS=5)" \
        || bad "no 'RUYA_SEAT_HOLD_SECS: a seat is held 5 s' line after the restart"
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe "$mode" --user "ruya-$me" --other "$player2"
    rm -rf "$dir"
    rm -f "$dropin/50-ruya-check-seat-hold.conf"
    systemctl daemon-reload
    systemctl restart ruya-inputd
    ok "the drop-in is removed and ruya-inputd restarted with the 60 s hold"
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$me" 1234 "$player2")"
    case "$out" in 'suu "ok"'*) ok "DeleteProfile $player2: the check's profile is removed" ;; *) bad "DeleteProfile $player2: $out" ;; esac
    ;;
useractive)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d /var/tmp/ruya-input-check.XXXXXX)"
    install_probe "$dir"
    echo "--- pad input to a game is announced as activity, at most every 30 s (RUY-588)"
    fresh_activity_gate || exit 1
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe useractive
    rm -rf "$dir"
    ;;
signals)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d /var/tmp/ruya-input-check.XXXXXX)"
    install_probe "$dir"
    echo "--- Input1's signals reach only root and ruya-shell (RUY-594)"
    fresh_activity_gate || exit 1
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe signals --user "ruya-$me"
    rm -rf "$dir"
    ;;
guide)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d /var/tmp/ruya-input-check.XXXXXX)"
    install_probe "$dir"
    echo "--- Guide never reaches a game (RUY-11); after a sign-in only player 1's reaches the shell (RUY-38)"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe guide --user "ruya-$me" --other "$other"
    rm -rf "$dir"
    ;;
owner)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    dir="$(mktemp -d /var/tmp/ruya-input-check.XXXXXX)"
    install_probe "$dir"
    echo "--- after a sign-in only player 1's pad navigates; another asks with ForeignInput; SetNavigator flips it (RUY-38)"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe owner
    rm -rf "$dir"
    ;;
match)
    two_profiles
    [ -n "$me" ] && [ -n "$other" ] && ok "profiles: $me and $other" || { bad "need two profiles"; exit 1; }
    for f in vm-input-probe.py vm_uhid_pad.py vm_input_motion.py vm_input_matched.py; do
        [ -f "$here/$f" ] || { bad "$f is missing: copy it next to this script"; exit 1; }
    done
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active"; exit 1; }
    echo "--- /dev/uhid, and a pad made through it is ours: every node closed, nobody reads it (RUY-2301)"
    probe_run match --user "ruya-$me" --other "ruya-$other"
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    echo "--- the pad's motion and touch on the virtual DualSense, read only while a game can use them (RUY-2332)"
    suid="$(id -u ruya-shell)"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe motion
    echo "--- the pads ruya-inputd makes: nodes, who opens them, rumble, hold, destroy and restart (RUY-2305)"
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe matched --user "ruya-$me" --other "ruya-$other"
    rm -rf "$dir"
    # The shell sends its route before its first frame: a check that comes next must not have its own route taken away.
    wait_shell_log '^ruya-shell: ready$' 60 && ok "the shell is back and has sent its route" || bad "the shell did not say 'ruya-shell: ready' within 60 s"
    ;;
cost)
    [ -d "${SYS_MODULE:-/sys/module}/hid_nintendo" ] || { echo "SKIPPED: no hid_nintendo in this kernel: there is no Switch Pro to measure"; exit 2; }
    two_profiles
    [ -n "$me" ] && [ -n "$other" ] && ok "profiles: $me and $other" || { bad "need two profiles"; exit 1; }
    for f in vm-input-probe.py vm_uhid_pad.py vm_input_motion.py vm_input_matched.py; do
        [ -f "$here/$f" ] || { bad "$f is missing: copy it next to this script"; exit 1; }
    done
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active"; exit 1; }
    echo "--- what a held game costs ruya-inputd with 0, 1 and 4 Switch Pros (RUY-2305): players 3 and 4"
    take_away_when_interrupted
    if make_profile "Check Cost 3" 1234 && make_profile "Check Cost 4" 1234; then
        made_dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
        install_probe "$made_dir"
        probe_cwd="$made_dir" probe_py="$made_dir/vm-input-probe.py" stopped_shell_probe cost --others "$other,${made_profiles[0]},${made_profiles[1]}"
    fi
    take_away
    ;;
seat)
    for f in libruya.so two-players; do
        [ -f "$here/$f" ] || { echo "SKIPPED: no $f next to this script: build it in FedoraLinux-44 with 'bash scripts/sample-vm-files.sh' and copy output/sample-vm/$f"; exit 2; }
    done
    two_profiles
    [ -n "$me" ] && [ -n "$other" ] && ok "profiles: $me and $other" || { bad "need two profiles"; exit 1; }
    for f in vm-input-probe.py vm_uhid_pad.py vm_input_seat.py pad-sdl-probe.py; do
        [ -f "$here/$f" ] || { bad "$f is missing: copy it next to this script"; exit 1; }
    done
    dir="$(mktemp -d "${CHECK_TMP:-/var/tmp}/ruya-input-check.XXXXXX")"
    install_probe "$dir"
    echo "--- a game's program reads which player holds each pad (RUY-2299)"
    probe_cwd="$dir" probe_py="$dir/vm-input-probe.py" stopped_shell_probe seat --other "$other"
    rm -rf "$dir"
    ;;
uinput)
    two_profiles
    [ -n "$me" ] && [ -n "$other" ] && ok "profiles: $me signs in, $other is the other" || { bad "need two profiles"; exit 1; }
    [ -f "$probe" ] || { bad "$probe is missing: copy it next to this script"; exit 1; }
    [ -f "$here/vm_uinput_trust.py" ] || { bad "vm_uinput_trust.py is missing: copy it next to this script"; exit 1; }
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active"; exit 1; }
    echo "--- /dev/uinput for the signed-in profile only; what a profile makes is foreign; ruya-inputd's devices are marked (RUY-1063)"
    probe_run uinput --user "ruya-$me" --profile "$me" --other "ruya-$other"
    kernel_keys_check
    ;;
nodes)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    # The shell stays UP (RUY-581): with it stopped, logind has no session to give an ACL entry and
    # "no ruya-shell entry" could not fail. The probe itself fails when the shell is not running.
    systemctl is-active ruya-inputd >/dev/null || { bad "ruya-inputd is not active"; exit 1; }
    probe_run nodes --user "ruya-$me" --profile "$me"
    ;;
hold)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    hold_check
    ;;
check)
    two_profiles
    [ -n "$me" ] && [ -n "$other" ] && ok "profiles: $me signs in, $other is the other user" || { bad "need two profiles"; exit 1; }
    prepare_state
    unit_check && routing_check
    restore_state
    restart_check
    security_check
    caps_check
    profiles_check
    ;;
restart) restart_check ;;
caps) caps_check ;;
profiles)
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    profiles_check
    forget_check
    ;;
forget)
    # The RUY-468 step of `profiles` on its own (its host fixture in test-vm-checks.sh runs this).
    two_profiles
    [ -n "$me" ] && ok "profile $me" || { bad "need a profile"; exit 1; }
    forget_check
    ;;
security) security_check ;;
fallback) fallback_check ;;
shell)
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    shell_check
    ;;
close)
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    close_check
    ;;
shutdown)
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    shutdown_check
    ;;
shutdown-verify) shutdown_verify ;;
join)
    two_profiles
    [ -n "$me" ] && ok "profile $me signs in" || { bad "need a profile"; exit 1; }
    echo "--- a joining player's PIN (VerifyPin, nobody signs in) and the seat (JoinPlayer, ListPlayers) (RUY-628)"
    join_check
    ;;
esac
[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$fail"
