#!/usr/bin/env bash
# modes: check ui pad sound clean
# needs: profile check ui pad sound
# resets-home: check pad sound
# Checks the kit's app host on an image (ADR-015 A2.3, A3.3, A4; RUY-1785, the Kit-3 VM check): the real org.ruyaos.RomManager,
# launched through Session1 from the image's `ruyaos` installation as the shell does (a read-only /usr takes no fixture app,
# RUY-1368 lead-78), with RuyaAppHost::install() in its main. The profile vm-queue.ps1 signed in is profile A (an admin
# with PIN 1234, PLAT_ADMIN_PIN, as vm-platform-check.sh manage assumes). This script sources vm-platform-check.sh for its
# helpers (the sign-in, Session1's Launch and Stop, the instance record and its scope, RUY-1678).
# Mode `ui` (the shell's ui.json for apps, ADR-015 A2.3, RUY-1782/1783): with no app of A running (so before A's first app
#   starts), /run/ruya-ui/ruya-<A> exists, ruya-shell's, 0750, with the access ACL user:ruya-<A>:r-x and the same default
#   ACL, and A's user reads a ui.json of version 1 in it; /run/ruya-ui holds no socket (A15 g, also once the app runs). The
#   app's log (the journal of its Session1 unit and its Flatpak scope) says it read that file. A theme change (the check
#   writes ui.json as the writer does: as ruya-shell, .ui.json.tmp renamed over it) reaches the running app: its log has
#   "ruya-apphost: theme <key>". A profile B made for the check (CreateProfile) refreshes the shell's profile list: B's folder
#   appears, A's folder is the same one (same inode: the shell never removes and recreates a listed user's folder, so the
#   app's folder watch holds; KitUiReader does not re-watch a folder that was removed and made again, which only happens
#   to a profile that was deleted, whose apps are gone with it), B's user can neither list A's folder nor read A's ui.json,
#   and a second theme change still reaches the running app. ui.json is put back and B deleted at the end.
# Mode `pad` (the app's pad, A3.3, RUY-1788): a uinput "physical" pad seated as A's player 1 (vm-input-probe.py pad: the
#   shell asks "Who's playing?" for it as for any new controller, the pad answers Not now, then a JoinPlayer seats it; pad_start);
#   with the app in front its virtual pad ruya-input/pad1 appears and the app reads it (one of its file descriptors is that
#   node). A stand-in second node with the phys ruya-input/pad1, made by A's user (vm-input-probe.py mkdev pad): the app
#   logs "two ruya-input/pad1 nodes; reading none" once and holds no pad1 node open (so no key of either reaches it); with
#   the stand-in gone it reads the one pad1 again. The stand-in is made like the real pad1 (RUY-1828): the check prints
#   `ls -lZ` and `getfacl` of both nodes and fails when their owner, group, mode, context or ACL differ (a node the app
#   cannot open is no second pad1 for it).
# Mode `sound` (AppSfx, A4.3): the pad as in `pad`; the button ui.json's pad1Confirm names (south when it is empty) is tapped
#   on the physical pad while `pw-dump --monitor` (as ruya-shell, the console's PipeWire) runs: an output stream
#   (Stream/Output/Audio) shows up whose client is the app's sound server (ruya-pulse@<user>, in ruya-shell's manager:
#   the app plays through it, so the client's pipewire.sec.pid is that server's MainPID, not the app's) and whose
#   application.process.binary is the binary of the app's process (vm_pw_probe.py, the reader vm-session-check.sh parks a
#   frozen app's sound by, RUY-1828). The stream must have been `running` after the tap: the app's cue stream is open from
#   its start and rests suspended between cues (RUY-2200), so one that is only there played nothing. The app's log must not
#   have "from another thread" or "Invalid socket", the signs of the Qt fault that hung the shell (RUY-2198). uiSoundGain 0 in ui.json is a FAIL that says so (the cue is silent by design then).
# `check` runs ui, pad and sound on one launch of the app. At the end (and after a FAIL) the app is stopped first and the
#   seated pad ends after it: with player 1's pad gone while the app is in front the shell opens the Hub over the game, and
#   that Hub stays open over Home (RUY-1828). The check proves the shell opened none (its journal since the launch); a Hub
#   that did open is a FAIL that says to run `vm-goto.ps1 home` (the host's reset of the console; vm-queue.ps1 runs it after
#   check, pad and sound, the `# resets-home:` line above, RUY-1835).
#   `clean` stops the app, deletes profile B if it is left and puts
# ui.json back. Copy and run (vm-queue.ps1 copies every vm-*/vm_* file and lib/vm-*.sh):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-kit-check.sh scripts/vm-platform-check.sh scripts/vm-input-probe.py scripts/vm_dbus.py scripts/vm_uinput_trust.py scripts/vm_pw_probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-flatpak-rt.sh scripts/lib/vm-wait.sh scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-kit-check.sh check
set -u
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=vm-platform-check.sh
. "$here/vm-platform-check.sh" || { echo "FAIL: vm-platform-check.sh must be next to this script"; exit 1; }

# Where the shell writes ui.json (the compositor unit's RuntimeDirectory, RuyaKit::UiJson::Directory), the input devices'
# sysfs, the check's own folder (the probe where a profile user can read it) and the deadline of a wait (wait_for,
# lib/vm-wait.sh through vm-platform-check.sh: every wait ends on its event, ADR-058); the host tests move them.
ui_dir="${KIT_UI_DIR:-/run/ruya-ui}"
sys_input="${KIT_SYS_INPUT:-/sys/class/input}"
kwork="${KIT_WORK:-/var/lib/ruya-kit-check}"
kwait="${KIT_WAIT:-60}"
khelp="$kwork/helpers"
pad1_phys="ruya-input/pad1"
k_inst=""; k_dir=""; k_sc=""; k_apid=""; k_t0=""; k_b=""; k_orig=""; k_padpid=""; k_padid=""; k_padt0=""; k_standin=""; k_hold=""; k_real_node=""; k_standin_node=""

kit_helpers() {
    install -d -m 0755 "$kwork" "$khelp" || return 1
    for f in vm-input-probe.py vm_dbus.py vm_uinput_trust.py; do
        install -m 0644 "$here/$f" "$khelp/$f" || return 1
    done
}
# The app's log since its launch.
app_log() { run_log "$k_t0" "$k_inst" "$k_sc"; }
# app_line <fixed text>: waits up to $kwait s for that line in the app's log.
app_line() { wait_for "$kwait" app_logged "$1"; }
app_logged() { app_log | grep -qF "$1"; }
# The event nodes whose input device has the phys ruya-input/pad1, one a line.
pad1_nodes() {
    local d e
    for d in "$sys_input"/input*; do
        [ "$(cat "$d/phys" 2>/dev/null)" = "$pad1_phys" ] || continue
        for e in "$d"/event*; do [ -e "$e" ] && echo "/dev/input/$(basename "$e")"; done
    done
}
# The pad1 nodes the app's process holds open, one a line.
app_pad1_fds() {
    local nodes f t
    nodes="$(pad1_nodes)"
    [ -n "$nodes" ] && [ -n "$k_apid" ] || return 0
    for f in "$proc/$k_apid"/fd/*; do
        t="$(readlink "$f" 2>/dev/null)" || continue
        echo "$nodes" | grep -qxF "$t" && echo "$t"
    done
}
running_list() { as_shell busctl --system call "$ssvc" "$spath" "$ssvc" ListRunning 2>&1; }
kit_idle() { [ "$(running_list)" = "aa{sv} 0" ]; }
one_pad1_read() { [ "$(pad1_nodes | wc -l)" = 1 ] && [ "$(app_pad1_fds | wc -l)" = 1 ]; }
two_pad1_none_read() { [ "$(pad1_nodes | wc -l)" = 2 ] && [ -z "$(app_pad1_fds)" ]; }
# ui_set <key> <JSON value>: writes A's ui.json with that field changed, the way the shell's writer does (as ruya-shell, the
# temporary file renamed over it).
ui_set() {
    as_shell python3 -I -c '
import json, os, sys
folder, key, value = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
doc = json.load(open(folder + "/ui.json", encoding="utf-8"))
doc[key] = value
tmp = folder + "/.ui.json.tmp"
fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
os.write(fd, json.dumps(doc, sort_keys=True, separators=(",", ":")).encode())
os.close(fd)
os.replace(tmp, folder + "/ui.json")
' "$ui_dir/$user" "$1" "$2"
}
# ui_get <key>: the field of A's ui.json (as A's user reads it), "" when it is missing.
ui_get() {
    runuser -u "$user" -- python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], ""))' \
        "$ui_dir/$user/ui.json" "$1" 2>/dev/null | tr -d '\r'
}
# Puts the ui.json the check found back (as ruya-shell, through the temporary file).
ui_restore() {
    [ -n "$k_orig" ] || return 0
    as_shell python3 -I -c '
import os, sys
folder = sys.argv[1]
fd = os.open(folder + "/.ui.json.tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o640)
os.write(fd, sys.stdin.buffer.read())
os.close(fd)
os.replace(folder + "/.ui.json.tmp", folder + "/ui.json")
' "$ui_dir/$user" < "$kwork/ui.json.orig" && k_orig=""
}
sockets_in_ui() { find "$ui_dir" -type s 2>/dev/null; }

# Before A's first app: the folder, its owner, mode and ACLs, A's ui.json; no socket anywhere in the directory.
check_ui_before() {
    local folder="$ui_dir/$user" running acl got
    echo "--- before a first app of $pid: A's folder in $ui_dir"
    # ListRunning holds every profile's apps: one an earlier check of the queue ended a moment ago (vm-platform-check.sh manage
    # stops its app as another profile and deletes that profile) may still be "stopping": wait for the list to empty.
    wait_for "$kwait" kit_idle && ok "no app runs (ListRunning is empty)" \
        || bad "an app still runs (of any profile, the list says which), so this is not before $pid's first app: $(running_list)"
    [ -d "$folder" ] && ok "$folder exists" || { bad "no $folder before $pid's first app (the shell writes it at the sign-in)"; return 1; }
    got="$(stat -c '%U %a' "$folder" 2>&1)"
    [ "$got" = "ruya-shell 750" ] && ok "$folder is ruya-shell's, 0750" || bad "$folder is '$got', want 'ruya-shell 750'"
    acl="$(getfacl -cp "$folder" 2>&1)"
    echo "$acl" | grep -qx "user:$user:r-x" && ok "its access ACL lets $user in (user:$user:r-x)" || bad "no access ACL entry user:$user:r-x on $folder: $(echo $acl)"
    echo "$acl" | grep -qx "default:user:$user:r-x" && ok "its default ACL hands $user the files (default:user:$user:r-x)" || bad "no default ACL entry user:$user:r-x on $folder: $(echo $acl)"
    [ "$(ui_get version)" = 1 ] && ok "$user reads $folder/ui.json, version 1" || bad "$user cannot read a ui.json of version 1 in $folder"
    got="$(sockets_in_ui)"
    [ -z "$got" ] && ok "$ui_dir holds no socket" || bad "sockets in $ui_dir: $(echo $got)"
    cp "$folder/ui.json" "$kwork/ui.json.orig" && k_orig=yes
}

# The real app, launched through Session1 for A as the shell does; sets k_inst, k_dir, k_sc and k_apid.
kit_launch() {
    local out before
    echo "--- the real $image_app, launched through Session1"
    k_t0="$(date +%s)"
    before="$(fp_instance_dir "$run_user/$uid" "$image_app")"
    out="$(launch "$image_app")"; k_inst="$(echo "$out" | inst_of)"
    [ -n "$k_inst" ] && ok "Launch $image_app through Session1: $k_inst" || { bad "Launch $image_app: $out"; return 1; }
    k_dir="$(mg_instance "$uid" "$image_app" "$before")"
    [ -n "$k_dir" ] || { bad "no instance record of $image_app with its sandbox's process (it ended first, or $mg_wait s passed)"; return 1; }
    k_sc="$(mg_scope "$k_dir")"; k_apid="$(FP_PROC="$proc" fp_app_pid "$k_dir")"
    ok "its scope is $k_sc, its process $k_apid"
}

# A running app follows ui.json: the theme, and again after a refresh of the profile list.
check_ui_app() {
    local folder="$ui_dir/$user" out ino1 ino2 bu got
    echo "--- the running app follows A's ui.json"
    app_line "ruya-apphost: $folder/ui.json: read" && ok "the app read $folder/ui.json (its log)" \
        || bad "no 'ruya-apphost: $folder/ui.json: read' in the app's log in $kwait s: $(app_log | grep -F ruya-apphost | tail -3 | tr '\n' ' ')"
    got="$(sockets_in_ui)"
    [ -z "$got" ] && ok "$ui_dir holds no socket with the app running" || bad "sockets in $ui_dir with the app running: $(echo $got)"
    ui_set theme '"vm-kit-check-1"' || bad "cannot write $folder/ui.json as ruya-shell"
    app_line "ruya-apphost: theme vm-kit-check-1" && ok "a theme change reached the running app (its log: theme vm-kit-check-1)" \
        || bad "no 'ruya-apphost: theme vm-kit-check-1' in the app's log $kwait s after the change"

    echo "--- profile B: the profile list is refreshed, A's folder stays A's and the same"
    ino1="$(stat -c %i "$folder" 2>&1)"
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$pid" "$admin_pin" 2 name s "Check Kit" role s standard "" 2>&1)"
    case "$out" in 'ssuu "ok" '*) k_b="$(echo "$out" | cut -d'"' -f4)" ;; esac
    [ -n "$k_b" ] && ok "CreateProfile made profile B, $k_b" || { bad "CreateProfile Check Kit: $out"; return; }
    bu="ruya-$k_b"
    wait_for "$kwait" test -d "$ui_dir/$bu" && ok "the shell made B's folder $ui_dir/$bu (the profile list was refreshed)" \
        || bad "no $ui_dir/$bu $kwait s after CreateProfile: the shell did not refresh its profile list"
    ino2="$(stat -c %i "$folder" 2>&1)"
    [ "$ino1" = "$ino2" ] && ok "A's folder is the same one after the refresh (inode $ino1): the app's folder watch holds" \
        || bad "A's folder was made again by the refresh (inode $ino1, now $ino2): KitUiReader does not re-watch it"
    out="$(runuser -u "$bu" -- ls "$folder" 2>&1)" && bad "B ($bu) lists A's folder: $out" || ok "B ($bu) cannot list A's folder"
    out="$(runuser -u "$bu" -- cat "$folder/ui.json" 2>&1)" && bad "B ($bu) reads A's ui.json" || ok "B ($bu) cannot read A's ui.json"
    ui_set theme '"vm-kit-check-2"' || bad "cannot write $folder/ui.json as ruya-shell"
    app_line "ruya-apphost: theme vm-kit-check-2" && ok "after the refresh a theme change still reaches the running app (theme vm-kit-check-2)" \
        || bad "no 'ruya-apphost: theme vm-kit-check-2' in the app's log $kwait s after the change that followed the refresh"
}

# Ruya Input's journal of this boot ([<since epoch>]), its own lines only.
inputd_log() { journalctl -b ${1:+--since "@$1"} -u ruya-inputd.service -o cat --no-pager 2>/dev/null; }
# The shell's "Who's playing?" opened for the probe's pad: it made that pad the navigator (SetNavigator, journal "navigator
# <id>"). prompt_closed: the prompt let it go again after that (SetNavigator ""). Both read only the journal since this
# probe started (k_padt0): the id is stable_id(salt, phys vm-check/pad0) (identity.rs), the same on every run on one install
# and for every check that uses the probe's pad0, so a whole-boot read would pass at once on an earlier run's pair (RUY-1936).
prompt_opened() { inputd_log "$k_padt0" | grep -qxF "ruya-inputd: navigator $k_padid"; }
prompt_closed() {
    inputd_log "$k_padt0" | awk -v o="ruya-inputd: navigator $k_padid" -v c='ruya-inputd: navigator cleared (SetNavigator "")' \
        '$0 == o {s = 1; next} s && $0 == c {f = 1} END {exit !f}'
}
# The physical stand-in pad, seated as A's player 1, held until the end; taps on request (vm-input-probe.py pad --commands).
# A pad that connects while a profile is signed in is a new controller with no player: the shell asks "Who's playing?" for
# it (ADR-017 points 2-3, RUY-122) and the prompt covers the app, so Ruya Input's route is "overlay" and no virtual pad is
# made. A JoinPlayer from here races that prompt (0.0.122, 0.0.124: in the queue it opened first and stayed open over the
# app, RUY-1936), so the check answers it as a player does: Not now with the pad's Back (east: a new pad has no Confirm
# choice of its own, so its family's applies, and the probe's pad is of the generic family, 06 section 11.2), and seats the
# pad only once the prompt has let it go.
pad_start() {
    # Both emptied before the job: an earlier run's lines must not be read while the job is not scheduled yet (RUY-1979).
    : > "$kwork/pad.cmd"
    : > "$kwork/pad.out"
    k_padt0="$(date +%s)"
    python3 "$khelp/vm-input-probe.py" pad 600 --commands "$kwork/pad.cmd" > "$kwork/pad.out" 2>&1 &
    k_padpid=$!
    wait_file "$kwork/pad.out" '^pad (id|not listed)' "$kwait"
    k_padid="$(sed -n 's/^pad id //p' "$kwork/pad.out")"
    [ -n "$k_padid" ] || { bad "the stand-in pad is not in Input1's device list: $(tr '\n' ' ' < "$kwork/pad.out")"; return 1; }
    wait_for "$kwait" prompt_opened && ok "the shell asks Who's playing? for the new pad $k_padid (it made it the navigator)" \
        || { bad "no 'navigator $k_padid' in Ruya Input's journal $kwait s after the pad came: the shell did not ask Who's playing? for a new controller (something covers Home?)"; return 1; }
    echo "tap east" >> "$kwork/pad.cmd"
    wait_for "$kwait" prompt_closed && ok "Not now on the pad (Back) closed the prompt (navigator cleared)" \
        || { bad "the prompt for $k_padid is still open $kwait s after the pad's Back (no 'navigator cleared (SetNavigator \"\")' after its 'navigator' line): $(tr '\n' ' ' < "$kwork/pad.out")"; return 1; }
    echo "join $pid" >> "$kwork/pad.cmd"
    wait_file "$kwork/pad.out" '^joined ' "$kwait" && grep -q '^joined ok 1$' "$kwork/pad.out" \
        && ok "the uinput pad is seated as $pid's player 1" || { bad "the stand-in pad was not seated as player 1: $(tr '\n' ' ' < "$kwork/pad.out")"; return 1; }
}
job_gone() { ! kill -0 "$1" 2>/dev/null; }
# end_job <pid>: a background job that was told to end gets 5 s to do it, then TERM, then KILL, so the wait for it ends
# whatever the job does with a signal (RUY-1992).
end_job() {
    wait_for 5 job_gone "$1" || { kill "$1" 2>/dev/null; wait_for 5 job_gone "$1" || kill -KILL "$1" 2>/dev/null; }
    wait "$1" 2>/dev/null
}
# Ends the pad through its commands ("quit": its device and root's marker go with it); a kill only when it does not end.
pad_stop() {
    [ -n "$k_padpid" ] || return 0
    echo quit >> "$kwork/pad.cmd"
    end_job "$k_padpid"; k_padpid=""
}
# The stand-in second pad1 (vm-input-probe.py mkdev pad, as A's user). mkdev holds its device until its time ran out "or stdin
# closes" (cmd_mkdev), and a background job of this script has /dev/null for stdin: it would see EOF at once and destroy the
# device (0.0.123: the app's real pad1 was there, the stand-in was gone before the check looked). So the job's stdin is a fifo
# this shell holds open (read-write, so opening it does not wait for a writer); the job gets no copy of that descriptor, or
# closing ours would never be an EOF to it. vm-input-probe.py's own check gives mkdev a pipe the same way.
standin_start() {
    local hold="$kwork/standin.hold"
    rm -f "$hold"; mkfifo -m 0600 "$hold" || return 1
    exec {k_hold}<>"$hold"
    : > "$kwork/standin.out"
    runuser -u "$user" -- python3 "$khelp/vm-input-probe.py" mkdev pad --seconds 600 < "$hold" {k_hold}>&- > "$kwork/standin.out" 2>&1 &
    k_standin=$!
}
# Ends the stand-in the way mkdev ends by design: its stdin closes, it destroys its device; a kill only when it does not end.
standin_stop() {
    [ -n "$k_hold" ] && { exec {k_hold}>&-; k_hold=""; rm -f "$kwork/standin.hold"; }
    [ -n "$k_standin" ] || return 0
    end_job "$k_standin"; k_standin=""
}

# node_perms <node>: owner, group, mode (with its ACL mark) and security context of a device node, from `ls -lZ`.
node_perms() { ls -lZ "$1" 2>&1 | awk '{print $1, $3, $4, $5}'; }
# standin_acl_same: the stand-in's node has the real pad1's owner, mode, context and ACL (RUY-1828: a stand-in the app cannot
# open is not "a second pad1 node", and PadDevices counts it differently; so the stand-in is made like the real one).
standin_acl_same() {
    [ "$(node_perms "$k_real_node")" = "$(node_perms "$k_standin_node")" ] \
        && [ "$(getfacl -cp "$k_real_node" 2>&1)" = "$(getfacl -cp "$k_standin_node" 2>&1)" ]
}
# The app reads ruya-input/pad1; with a second such node it reads none (one log line) until that one is gone.
check_pad() {
    local n
    echo "--- the app's pad: ruya-input/pad1"
    wait_for "$kwait" one_pad1_read && ok "the pad appears: one $pad1_phys node ($(pad1_nodes)), and the app reads it" \
        || { bad "the app does not read the one $pad1_phys in $kwait s: nodes '$(pad1_nodes | tr '\n' ' ')', the app's '$(app_pad1_fds | tr '\n' ' ')'; Ruya Input's routes since the launch (a route 'overlay': something of the shell covers the app): $(inputd_log "$k_t0" | grep -E '^ruya-inputd: (route|virtual pad|navigator)' | tr '\n' ' ')"; return 1; }
    k_real_node="$(pad1_nodes)"
    echo "--- a stand-in second $pad1_phys, made by $user"
    standin_start || { bad "cannot make the stand-in's stdin (mkfifo in $kwork)"; return 1; }
    wait_file "$kwork/standin.out" '^(made|refused) ' "$kwait" && grep -q '^made ' "$kwork/standin.out" \
        && ok "$user made a second $pad1_phys node ($(cut -d' ' -f3 "$kwork/standin.out"))" || { bad "no stand-in: $(tr '\n' ' ' < "$kwork/standin.out")"; return 1; }
    k_standin_node="$(cut -d' ' -f3 "$kwork/standin.out")"
    echo "    real pad1 $k_real_node: $(node_perms "$k_real_node")"; getfacl -cp "$k_real_node" 2>&1 | sed 's/^/        /'
    echo "    stand-in $k_standin_node: $(node_perms "$k_standin_node")"; getfacl -cp "$k_standin_node" 2>&1 | sed 's/^/        /'
    getfacl -cp "$k_real_node" 2>&1 | grep -qx "user:$user:rw-" && ok "the real pad1 node has the access ACL user:$user:rw-" \
        || bad "the real pad1 node $k_real_node has no ACL entry user:$user:rw-: $(getfacl -cp "$k_real_node" 2>&1 | tr '\n' ' ')"
    wait_for "$kwait" standin_acl_same && ok "the stand-in $k_standin_node has the same owner, group, mode, context and ACL as the real pad1 $k_real_node" \
        || bad "the stand-in $k_standin_node differs from the real pad1 $k_real_node: '$(node_perms "$k_standin_node")' against '$(node_perms "$k_real_node")'; ACL '$(getfacl -cp "$k_standin_node" 2>&1 | tr '\n' ' ')' against '$(getfacl -cp "$k_real_node" 2>&1 | tr '\n' ' ')'"
    wait_for "$kwait" two_pad1_none_read && ok "two $pad1_phys nodes: the app holds none open, so no key of either reaches it" \
        || bad "two $pad1_phys nodes, but the app still holds '$(app_pad1_fds | tr '\n' ' ')'"
    app_line "two ruya-input/pad1 nodes; reading none" || bad "no 'two ruya-input/pad1 nodes; reading none' in the app's log"
    sleep 2
    n="$(app_log | grep -cF "two ruya-input/pad1 nodes; reading none")"
    [ "$n" = 1 ] && ok "the app logged 'two ruya-input/pad1 nodes; reading none' once" || bad "the app logged 'two ruya-input/pad1 nodes; reading none' $n times, want once"
    standin_stop
    wait_for "$kwait" one_pad1_read && ok "the stand-in gone, the app reads the one $pad1_phys again" \
        || bad "the stand-in is gone but the app does not read the one $pad1_phys in $kwait s"
}

# AppSfx: a synthetic Accept plays a cue whose stream is the app's. The app plays through its profile's own sound server
# (ruya-pulse@<user>, in ruya-shell's manager), so the stream's client in the console's PipeWire is that server's: its
# pipewire.sec.pid is the server's MainPID, never the app's. The reader (vm_pw_probe.py, the one vm-session-check.sh parks
# a frozen app's sound by) lists that server's output streams with their application.process.binary: the app's is the
# binary of its own process.
# stream_fact <binary> ran|rests|there: reads the reader's lines; does an output stream of that binary say so? ran: it was
# running after the given place in the monitor's output; rests: none of them is running now; there: one exists.
stream_fact() {
    awk -v w="$1" -v q="$2" '
        $1 ~ /^stream_binary=[0-9]+$/ && $2 == w {mine[substr($1, 15)] = 1; there = 1}
        $1 ~ /^stream_state=[0-9]+$/ && (substr($1, 14) in mine) {if ($2 == "running") now = 1; if ($3 == "ran=yes") ran = 1}
        END {exit !(q == "ran" ? ran : q == "rests" ? !now : there)}'
}
# cue_played <server pid> <binary> <from byte>: was an output stream of that server and binary running in the monitor's
# output after that byte? cue_rests <server pid> <binary>: is none of them running now (an earlier cue has ended;
# no answer before the monitor's first dump is whole)?
cue_played() { python3 -I "$here/vm_pw_probe.py" "$kwork/pw.json" "$1" "$3" 2>/dev/null | stream_fact "$2" ran; }
cue_rests() { local out; out="$(python3 -I "$here/vm_pw_probe.py" "$kwork/pw.json" "$1" 2>/dev/null)" && echo "$out" | stream_fact "$2" rests; }
cue_or_over() { cue_played "$1" "$2" "$3" || job_gone "$4"; }
check_sound() {
    local confirm gain shell_uid out ppid bin want from
    echo "--- AppSfx: the app's cue on a synthetic Accept"
    wait_for "$kwait" one_pad1_read || { bad "the app does not read the one $pad1_phys: no Accept can reach it"; return 1; }
    confirm="$(ui_get pad1Confirm)"; [ -n "$confirm" ] || confirm=south
    case "$confirm" in south|east) ;; *) bad "ui.json's pad1Confirm is '$confirm', not south, east or empty"; return 1 ;; esac
    gain="$(ui_get uiSoundGain)"
    case "$gain" in 0|0.0) bad "ui.json's uiSoundGain is $gain: the UI sounds channel is at 0, so the cue is silent by design"; return 1 ;; esac
    ppid="$(systemctl --user -M ruya-shell@.host show -p MainPID --value "ruya-pulse@$user.service" </dev/null 2>/dev/null | cat)"
    case "$ppid" in ''|0|*[!0-9]*) bad "ruya-pulse@$user has no MainPID ('$ppid'): the app's sound server is not running"; return 1 ;; esac
    bin="$(readlink "$proc/$k_apid/exe" 2>/dev/null)"; want="${bin##*/}"
    [ -n "$want" ] || { bad "cannot read the binary of the app's process $k_apid ($proc/$k_apid/exe)"; return 1; }
    shell_uid="$(id -u ruya-shell)"
    # Not through as_shell: $! is then runuser itself, which hands the TERM below on to the monitor.
    : > "$kwork/pw.json"
    runuser -u ruya-shell -- env XDG_RUNTIME_DIR="/run/user/$shell_uid" timeout "$((kwait + 10))" pw-dump --monitor > "$kwork/pw.json" 2>/dev/null &
    local mon=$!
    # The monitor is connected once its first dump is in the file; the cue plays only after the tap.
    wait_for "$kwait" cue_rests "$ppid" "$want" || bad "a stream of $want still runs $kwait s before the Accept: the cue stream never rests (it is suspended about a second after a cue), or pw-dump gave no dump"
    from="$(wc -c < "$kwork/pw.json")"
    echo "tap $confirm" >> "$kwork/pad.cmd"
    wait_file "$kwork/pad.out" "^tapped $confirm\$" "$kwait" && ok "Accept ($confirm, ui.json's pad1Confirm) tapped on the pad" \
        || bad "the stand-in pad did not tap $confirm: $(tr '\n' ' ' < "$kwork/pad.out")"
    wait_for "$kwait" cue_or_over "$ppid" "$want" "$from" "$mon"
    kill "$mon" 2>/dev/null; end_job "$mon"
    out="$(python3 -I "$here/vm_pw_probe.py" "$kwork/pw.json" "$ppid" "$from" 2>&1)"
    echo "$out" | sed 's/^/    /'
    if echo "$out" | stream_fact "$want" ran; then
        ok "an output stream of ruya-pulse@$user (pid $ppid, the client's pipewire.sec.pid) whose application.process.binary is $want played: the app's cue"
    elif echo "$out" | stream_fact "$want" there; then
        bad "the output stream of ruya-pulse@$user (pid $ppid) whose application.process.binary is $want was not running in the $kwait s after the Accept: it is open but played nothing"
    else
        bad "no output stream of ruya-pulse@$user (pid $ppid) with application.process.binary $want in the $kwait s after the Accept (the lines above: every stream of that server)"
    fi
    out="$(app_log | grep -E 'from another thread|Invalid socket')"
    [ -z "$out" ] && ok "the app's log has no object used from another thread and no invalid socket (RUY-2198)" \
        || bad "the app's log has $(echo "$out" | wc -l) lines of the fault that hung the shell (RUY-2198): $(echo "$out" | head -1)"
}

# The shell's own word that the app's window is gone. Session1 drops the instance when its processes have ended, the shell
# takes the window away when it has read that its connection ended, and only the latter is what its Hub rule reads
# (Shell.qml: appOpen and focusedApp): the pad must not leave before it, or on a slow VM the check itself makes the Hub open
# over a game that has already gone.
kit_window_gone() {
    shell_lines "$k_t0" 'ruya-compositor: app .* uid [0-9]+ pid ' >/dev/null || return 0   # it never showed a window
    wait_for "$kwait" shell_lines "$k_t0" 'ruya-compositor: app gone ' >/dev/null && ok "the shell took the app's window away (app gone)" \
        || bad "no 'ruya-compositor: app gone' in the shell's journal $kwait s after $image_app left ListRunning: the shell keeps the window of a process that has ended"
}
# Everything the modes made, undone: the app, the pads, profile B (A signed in again), ui.json. The app goes first: with
# player 1's pad gone while the app is in front the shell opens the Hub over the game ("player 1's controller is gone",
# Shell.qml player1Held), and that Hub stays open over Home after the game is gone, so the checks after this one find no
# app in front (RUY-1828). With the app stopped and its window gone first the pad's loss opens nothing; the journal proves it.
kit_clean() {
    local out hub
    standin_stop
    if [ -n "$k_inst" ]; then
        if stop_app "$k_inst"; then kit_window_gone; else bad "$image_app ($k_inst) is still in ListRunning 15 s after Stop"; fi
        k_inst=""
    fi
    pad_stop
    if [ -n "$k_t0" ]; then
        sleep 2
        hub="$(hub_opened_over_game "$k_t0")"
        [ -z "$hub" ] && ok "the shell is at Home with no Hub: it opened none over the app since the check began" \
            || bad "the shell opened a Hub (it stays open over Home and fails the checks after this one: reset it with vm-goto.ps1 home): $(echo "$hub" | tail -1) [the app's window: $(shell_lines "$k_t0" 'ruya-compositor: (app|surface) gone ' | tail -1)]"
    fi
    if [ -n "$k_b" ]; then
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$pid" "$admin_pin" "$k_b" 2>&1)"
        case "$out" in 'suu "ok"'*) ok "profile B ($k_b) is deleted"; k_b="" ;; *) bad "DeleteProfile $k_b: $out" ;; esac
    fi
    ui_restore || bad "cannot put $ui_dir/$user/ui.json back"
}

mode="${1:-check}"
case "$mode" in
clean)
    if signed_in >/dev/null 2>&1; then
        stop_all "$image_app"
        for b in $(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles 2>/dev/null | grep -oE '"id" s "p[0-9a-z]*" "name" s "Check Kit"' | cut -d'"' -f4); do
            busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$pid" "$admin_pin" "$b" >/dev/null 2>&1
        done
        [ -f "$kwork/ui.json.orig" ] && k_orig=yes && ui_restore
    fi
    rm -rf "$kwork"
    echo "removed the kit check's leftovers"; exit 0 ;;
check|ui|pad|sound)
    signed_in || exit 1
    uid="$(id -u "$user")"
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; exit 1; }
    kit_helpers || { bad "cannot copy the probe to $khelp"; exit 1; }
    stop_all "$image_app"
    # An early end still undoes what the mode made.
    trap kit_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    case "$mode" in check|ui) check_ui_before ;; esac
    seated=1
    case "$mode" in check|pad|sound) pad_start || seated=0 ;; esac
    if kit_launch; then
        case "$mode" in check|ui) check_ui_app ;; esac
        # Without a seated pad nothing of the pad or sound parts can happen: their waits would only run out.
        if [ "$seated" = 1 ]; then
            case "$mode" in check|pad) check_pad ;; esac
            case "$mode" in check|sound) check_sound ;; esac
        fi
    fi
    kit_clean; trap - EXIT TERM INT
    echo; [ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"; exit "$fail" ;;
*) echo "usage: $0 [check|ui|pad|sound|clean]"; exit 2 ;;
esac
