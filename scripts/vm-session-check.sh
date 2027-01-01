#!/usr/bin/env bash
# modes: check clean display display-clean duplicate-id frozen-adopt frozen-kill kill lasting-sound restart security services-lost shutdown shutdown-verify sleep steam-pause stop-save
# signs-out: shutdown
# needs: profile services-lost
# Checks ruya-session (org.ruyaos.Session1, T-162) inside a running VM, as root. It builds a tiny
# local Flatpak repository (one runtime made of the guest's own bash and sleep, two command-line
# apps: one that sleeps, one that exits 3), installs it system-wide,
# creates a profile through Profiles1 if there is none, and drives Launch / Stop over the system
# bus as ruya-shell. Copy and run (boot with plain smoke-test.ps1 -Keep):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-session-check.sh scripts/vm-session-probe.qml scripts/vm_pw_probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-wait.sh scripts/lib/vm-sound.sh scripts/lib/vm-flatpak-rt.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-session-check.sh [check|restart|kill|lasting-sound|frozen-kill|frozen-adopt|shutdown|shutdown-verify|sleep|security|services-lost|display|display-clean|duplicate-id|clean|steam-pause|stop-save]
# `frozen-kill` (ADR-052, RUY-1551) launches the sleeper as a profile that is not signed in (it locks the console when
# that profile is, and signs it in again at the end), waits until ruya-session froze it, SIGKILLs its scopes and
# checks that the run ends: AppExited "killed" within 10 s, no FrozenChanged(false) before it, ListRunning without it,
# the unit gone, no scope of the app left, and the journal's "thawed <unit> (scope gone)". Then Session1.Kill (RUY-2300)
# of a frozen X11 app of the signed-in profile: AppExited "killed" within 10 s, nothing left of its X server, and the
# profile's user manager still answers. Then the same with the app's main process killed by hand while it is frozen, as
# the memory killer would (RUY-2311): the manager must answer before anybody thaws or kills. Needs a profile, like `kill`.
# `frozen-adopt` (ADR-052, RUY-1838) does the same to a run that ruya-session ADOPTED: the frozen sleeper's run is
# there when `systemctl restart ruya-session` runs, and it must still be listed (frozen true, its unit still frozen).
# Two runs follow, each restarted over: a Stop (Session::stop_at thaws before it stops, thaw_before_stop: AppStopping,
# FrozenChanged(false), AppExited "quit", the unit gone within 10 s, not at systemd's stop timeout) and the scope kill
# of `frozen-kill` (the new service's scope watch sees the scope go and thaws the unit, then Gate::stop ends it:
# AppExited "killed" within 10 s, no FrozenChanged(false), ListRunning without it, the unit gone, no scope left,
# "thawed <unit> (scope gone)" in the journal of the new ruya-session). Needs a profile, like `frozen-kill`.
# Not covered here: the unit of a profile that is gone (RUY-1833's orphan thaw; the store is private to ruya-profiles
# and DeleteProfile ends the unit itself, so the check cannot make that state) and a Steam game's child scope (the VM
# has no Steam).
# `sleep` (ADR-051, RUY-1548) checks ruya-session's sleep delay lock, then suspends twice through logind
# (busctl Suspend) with the shell up and the saver running: stage_sleep moves the VM's no-suspend file
# (vm-no-suspend.cred) aside and makes systemd-suspend.service run a stub in place of systemd-sleep; the
# restore trap puts both back. PASS: the journal's "froze <instance> (sleep)" comes before the stub, the
# stub found the game's cgroup.freeze 1, 5 s after the wake the game is still frozen with frozen_by
# "sleep" and FrozenChanged(true, "sleep") sent, the sleep lock is held again, and Thaw answers ok. The
# second pass gives the unit SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true and the stub freezes and thaws
# user.slice the way systemd-sleep then does: the game stays frozen by its own freeze. Needs a profile.
# `shutdown` and `shutdown-verify` (RUY-888) are the two halves of `vm-reboot-check.ps1 -Shutdown` (the queue
# cannot reboot): `shutdown` checks ruya-session's shutdown delay lock (systemd-inhibit --list) and logind's
# 40 s InhibitDelayMaxSec, then launches a test game that saves at quit (its SIGTERM trap writes a file),
# freezes it and locks the console; the reboot follows. `shutdown-verify`, on the next boot, reads the
# previous boot's journal: ruya-session stopped the game before the shutdown and saw it end, the game
# wrote its file, and there is no SIGKILL of the profile's manager and no "Cannot stop frozen unit".
# Like `restart` they need a profile; `shutdown` installs the test apps, `shutdown-verify` removes them.
# `services-lost` (RUY-2118; also needs vm-work-probe.qml in /root) stops and starts ruya-session and ruya-update, one after
# the other, under a shell that runs (`ruya-shell --load`, offscreen, its own D-Bus clients) with an app open, and reads what
# that shell then says runs: "not known" while the service is away, so a Restart asks (and a Sleep only for ruya-update, which
# has jobs), and what the service says once it is back, with the app still open. Needs a profile, like `kill`.
# `duplicate-id` (RUY-1644, ADR-048 A15.6; needs an image with the installation `ruyaos` and a profile, like `restart`)
# installs into /var, from a local repository, a fixture under the id of the image's own app ($image_app), launches
# that id through Session1 and reads the instance's record (lib/vm-flatpak-rt.sh, fp_*): PASS when its app-path is
# below the image installation's app/<id>/ (the image's copy runs, not the one in /var), the fixture's marker file was
# never written, and Library1's ListItems holds the id once, with the image copy's title (the Name= of its exported desktop entry, as Library1 reads it; dup_listed). Removes the
# fixture, every other test app of this script (display's included: they share the runtime) and the remote at the end;
# the image's app is never touched.
# `kill` (RUY-736) runs a test app that ignores SIGTERM (it and a child it forks): Stop leaves it running,
# Kill ends it within 2 s with AppExited "killed" (no "Failed to kill unit" line: the gone unit is not
# named), Kill is refused while nobody is signed in, and without Kill the 30 s backstop ends it (about
# 80 s in all). Like `restart` it needs a profile and installs the test apps itself.
# `lasting-sound` (ADR-074, RUY-2536; needs a sound card: boot with -Audio, else exit 2) listens to the console's output
# while a test app plays a tone: PASS when it is heard again after the card was away for 3 s (its driver lets it go: a
# real removal) with the app running and with it frozen, after a WirePlumber restart in both states, and when a second app
# started beside the frozen one is heard; when the card suspends while the app is frozen; when an app's view of the sound
# is one sink, and it cannot mute the card; and when a sound server without WirePlumber does not count as started. Runs with the
# shell stopped. Needs a profile, like `kill`; about 3 minutes.
# `display` (T-164) checks the per-profile Wayland sockets and a profile's window in the app layer, and (T-376)
# that no ruya-shell PipeWire output stream exists with that window in front;
# it also needs vm-key-client.qml and vm-inject-key.py in /root (see the `display)` case).
# `check` (T-466) also plays a silent PulseAudio stream from a third scope of the app (python3 and
# libpulse-simple, through the profile's own sound server) and checks that the Freeze parks the
# profile's output (on ruya-silence; the card suspends when the VM has one: boot with -Audio), that the memory is
# reclaimed 30 s after the Freeze when swap is active (T-465's zram), and that the Thaw brings it
# back; this adds about 45 s. A second client in a fourth scope plays like OpenAL-soft (prebuf 0, writes
# all it is asked for, 8 channels at 192 kHz): in the 3 s after that freeze it must be asked for no
# more than 12 s of sound, keep playing and not abort (RUY-425; about 15 s more). It also (T-472)
# keeps the shell down for 20 s without linger and checks
# that ruya-shell's manager ends and that the next Launch has its profile's sound server again (about 25 s).
# T-165 (RUY-87): after the Freeze/Thaw steps a Lock must freeze the profile's app (its unit and every
# scope, FrozenChanged, the journal's "froze" line) with no Freeze from the check; a Thaw while locked
# is refused; after the sign-in a Thaw (the shell's sweep stands in) runs it again.
# RUY-1250: `check` (with the app idle) and `steam-pause` (with Steam and its game idle, before the Guide
# key) judge QUIET_SECS (default 30) of the journal once the service follows the profile's manager over
# its connection: no PAM session of the profile user and no run-p/run-u unit started (judge_quiet_link).
# `restart` (T-290) needs a profile (run `check` once on an empty store, or create one) and
# installs the test apps itself when they are missing.
# On an empty profile store the check creates the admin "Check Admin" (PIN 1234) and a standard
# profile "Check Kid", runs the apps as the kid and deletes it at the end (which also checks that a
# profile with a lingering manager and a running app can be deleted); the admin stays. Profiles
# that were there before are used as they are and not deleted.
# `steam-pause` (RUY-1054, ADR-042; DELL ONLY: the VM has no Steam, so the queue does not list it) runs on a
# machine where the signed-in profile has Steam running with a game: the Guide key (vm-inject-key.py in
# /root; the Hub's own path, a direct Freeze is thawed by the Hub's sweep, RUY-1080) pauses it for
# STEAM_PAUSE_SECS (default 120). PASS: the game's scope has cgroup.events frozen 1, every other Steam
# scope and the Steam unit frozen 0 and no disconnect line in Steam's connection_log; after Resume
# (Return on the focused card) all frozen 0. Exit 2 when Steam or its game is not running.
# `stop-save` (RUY-2491) proves that a stop leaves a game its connections until it has quit. Three test games
# (vm-stop-save-client.py; vm-x11-client.py and vm-platform-probe.py are needed too, all next to this script) run a copy
# of the guest's python3: one saves only on SIGTERM, 1.5 s after it, and holds a libdbus connection with the default
# that ends it when the bus goes; one does the same with an X11 connection; one ignores SIGTERM. PASS: the save is kept
# 10 of 10 times, 3 of 3 when frozen before the Stop and 3 of 3 in X11 mode; every proxy in the app's scopes ignores
# SIGTERM; the game that ignores it keeps its bus and ends "killed" at the 30 s backstop, and at once on Session1.Kill;
# nothing of the unit, a scope, a proxy or the X server is left each time; no SELinux denial names the proxy's file. For a
# sandbox started through the Flatpak portal (a Steam game's way), with and without a cleared environment, it says
# whether its proxy is ours too: a finding, not a failure. Runs on an image that has the change, or on an older one under
# an overlay with /usr/bin/ruya-session, /usr/libexec/ruyaos/dbus-proxy (0755, restorecon) and
# user.conf.d/50-ruyaos-flatpak.conf, after a restart of the VM. Without the change it fails. Needs a profile, like `kill`;
# about 3 minutes.
# Steam is not in it, and is to be measured by hand on the Dell: it runs in X11 mode and keeps its X server during a stop
# now, where the loss of it used to end Steam at once. Measure the time from the Stop to the end of its record:
# AppStopping to AppExited of its instance in `busctl --system monitor org.ruyaos.Session1`, five times each with Steam
# idle in its library, during a download and with a game running, and the reason ("quit", or "killed" at the 30 s backstop).
# When it regularly takes more than about 10 s: read which processes are left in its scopes (cgroup.procs) at 10 s. If it is
# Steam's own way out, ask it to quit by its own command (`steam -shutdown` in its sandbox) before the SIGTERM; if helpers
# stay after the client has gone, end those then. Not a shorter grace, and not an earlier end of the X server: both cost
# a game its save.
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
svc=org.ruyaos.Session1
path=/org/ruyaos/Session1
ifc=org.ruyaos.Session1
psvc=org.ruyaos.Profiles1
ppath=/org/ruyaos/Profiles1
rt=${fixture_ns}.TestRuntime
# RUY-546: a dash in the id, which systemd writes as \x2d in the Flatpak scope's name
# (app-flatpak-test.ruyaos.fixture.Test\x2dSleeper-<n>.scope). Three spellings of that name part: as a unit
# name, as a glob for systemctl (a backslash escapes in a glob, so ? stands for it) and as a regex.
sleeper=${fixture_ns}.Test-Sleeper
sleeper_unit="${fixture_ns}.Test"'\x2dSleeper'
sleeper_glob="${fixture_ns}.Test"'?x2dSleeper'
sleeper_re="${fixture_ns//./[.]}"'[.]Test[\]x2dSleeper'
crasher=${fixture_ns}.TestCrasher
# RUY-736: a game that does not close (it and its child ignore SIGTERM).
stubborn=${fixture_ns}.TestStubborn
# RUY-888: a game that saves at quit (its SIGTERM trap writes $XDG_DATA_HOME/saved and exits 0).
saver=${fixture_ns}.TestSaver
# RUY-2300: an app that runs in X11 mode (its only socket): its unit holds an X server, whose files are cleaned up after.
x11_sleeper=${fixture_ns}.TestX11Sleeper
# RUY-2491 (`stop-save`): games that save on their way out, on their own runtime with python3.
save_rt=${fixture_ns}.TestSaveRuntime
bus_saver=${fixture_ns}.TestBusSaver
x11_saver=${fixture_ns}.TestX11Saver
bus_stubborn=${fixture_ns}.TestBusStubborn
bus_proxy="${SESSION_BUS_PROXY:-/usr/libexec/ruyaos/dbus-proxy}"
cgroups="${SESSION_CGROUPS:-/sys/fs/cgroup}"   # (overridable for test-vm-checks.sh, as proc is)
proc="${SESSION_PROC:-/proc}"
# RUY-1644 (`duplicate-id`): the image's own app (image/flatpak/first-party) the /var fixture takes the id of, and the file
# that names the installation's folder (ADR-048 A15.6; its Path= is ruya_flatpak's IMAGE_ROOT).
image_app=org.ruyaos.RomManager
image_conf="${SESSION_IMAGE_CONF:-/etc/flatpak/installations.d/ruyaos.conf}"
run_user="${SESSION_RUN_USER:-/run/user}"   # a profile's runtime folder is $run_user/<uid> (overridable for test-vm-checks.sh)
x11_sockets="${SESSION_X11_SOCKETS:-/tmp/.X11-unix}"   # (overridable for test-vm-checks.sh)
lsvc=org.ruyaos.Library1
lpath=/org/ruyaos/Library1
wclient=${fixture_ns}.TestWaylandClient
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"   # lib/vm-flatpak-rt.sh is under it (the queue copies it there)
remote=ruyaos-session-test
work="${SESSION_WORK:-/var/lib/ruya-session-test}"
uid="$(id -u ruya-shell)"
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# wait_for (ADR-058): lib/vm-wait.sh, where vm-queue.ps1 and vm-reboot-check.ps1 copy it.
. "$here/lib/vm-wait.sh" || { bad "lib/vm-wait.sh must be next to this script"; exit 1; }
# The sound clients of an app, and the ear (RUY-2536).
. "$here/lib/vm-sound.sh" || { bad "lib/vm-sound.sh must be next to this script"; exit 1; }
# RUY-404: the Freeze part and the shell-restart step stop the compositor (and the first one enables
# the shell's linger). A run that aborts in between (Ctrl-C, ssh drop, `exit`) leaves the VM without
# a shell; this EXIT trap starts it again and takes back only the linger this run enabled. The flags
# are set right before the stop / enable and cleared right after the start / disable.
# --- restore trap begin (test-vm-checks.sh sources these lines)
stopped_compositor=no
enabled_linger=no
# ADR-052 (`frozen-kill`, `frozen-adopt`): frozen_sign_out locks the console of the signed-in profile $pid so that its
# apps are frozen as they start; frozen_sign_in signs it in again. The flag is yes in between: an aborted run
# (Ctrl-C, ssh drop, a failed step) must not leave the VM locked.
locked_console=no
# RUY-2308 (`steam-pause`, on a player's own console): the state it was found in (vm_console_state.py), put back at the end.
found_state=""
# RUY-2300 (`frozen-kill`): the shell is held (SIGSTOP) while an app is frozen, since its sweep thaws a Freeze it did not
# ask for (as in vm-x11-check.sh).
held_shell=no
release_shell() { [ "$held_shell" = no ] || { systemctl kill -s CONT ruya-compositor@tty1 && held_shell=no; }; }
# ADR-051 (`sleep`): the VM may not suspend (vm-no-suspend.cred puts AllowSuspend=no in vm_sleep_conf, RUY-459),
# so the check moves that file aside and gives systemd-suspend.service a stub (sleep_stub, through
# sleep_dropin) in place of systemd-sleep; unstage_sleep puts all of it back. The paths are variables so
# that test-vm-checks.sh can run it.
staged_sleep=no
vm_sleep_conf="${VM_SLEEP_CONF:-/run/systemd/sleep.conf.d/ruya-vm.conf}"
vm_sleep_saved="${VM_SLEEP_SAVED:-/run/ruya-sleep-check.ruya-vm.conf}"
sleep_dropin="${SLEEP_DROPIN:-/run/systemd/system/systemd-suspend.service.d/zz-ruya-sleep-check.conf}"
sleep_stub="${SLEEP_STUB:-/run/ruya-sleep-check-stub.sh}"
unstage_sleep() {
    rm -f "$sleep_dropin" "$sleep_stub"
    if [ -f "$vm_sleep_saved" ]; then
        mkdir -p "$(dirname "$vm_sleep_conf")" && mv -f "$vm_sleep_saved" "$vm_sleep_conf"
    fi
    systemctl daemon-reload && staged_sleep=no
}
restore_vm() {
    trap '' PIPE HUP   # a closed stdout (ssh with piped output) must not kill the restore
    [ "$held_shell" = no ] || echo "restore: the shell runs again (the run ended with it held)"
    release_shell
    if [ "$staged_sleep" = yes ]; then
        echo "restore: the VM's no-suspend setting and systemd-suspend.service as they were"
        unstage_sleep
    fi
    if [ "$stopped_compositor" = yes ]; then
        echo "restore: starting ruya-compositor@tty1 again (the run ended with the shell stopped)"
        systemctl start ruya-compositor@tty1 && stopped_compositor=no
    fi
    if [ "$enabled_linger" = yes ]; then
        echo "restore: taking back the linger of ruya-shell this run enabled"
        loginctl disable-linger ruya-shell && enabled_linger=no
    fi
    if [ "$locked_console" = yes ]; then
        echo "restore: signing $pid in again (the run ended with the console locked)"
        case "$(sign_in "$pid")" in 'suu "ok"'*) locked_console=no ;; esac
    fi
    if [ -n "$found_state" ]; then
        python3 "$here/vm_console_state.py" restore "$found_state" || { echo "FAIL: the console is not as it was found"; exit 1; }
        rm -f "$found_state"; found_state=""
    fi
}
trap restore_vm EXIT
# --- restore trap end
trap 'exit 130' INT
trap 'exit 143' TERM

as_shell() { runuser -u ruya-shell -- "$@"; }
# RUY-679: remove the test apps, loudly. Only the ids that are installed (a missing one is not a
# failure), and the output stays visible: a failed uninstall is a FAIL line and returns 1, so the
# caller does not delete the remote and orphan what is still installed (a remote-less runtime breaks
# the next check). A garbage id ("1794744702" once) looks "not installed", so before returning 0 it
# also fails when anything installed still comes from $remote.
# --- drop_test_apps begin (test-vm-checks.sh sources these lines)
drop_test_apps() {
    local ids="" id left
    for id in "$@"; do flatpak info --system "$id" >/dev/null 2>&1 && ids="$ids $id"; done
    if [ -n "$ids" ]; then
        # shellcheck disable=SC2086
        flatpak uninstall --system -y $ids || { bad "flatpak uninstall$ids failed: the test remote stays so that nothing is left without one"; return 1; }
    fi
    left="$(flatpak list --system --columns=application,origin 2>/dev/null | awk -v r="$remote" '$2 == r { print $1 }' | tr '\n' ' ')"
    [ -z "$left" ] && return 0
    bad "still installed from $remote: $left(not in the list given to drop_test_apps: $*); the remote stays"
    return 1
}
# --- drop_test_apps end
# extra_scope <user> <unit> <seconds>: a `sleep <seconds>` in a scope of that user's manager, in the
# background (T-435: a second app-flatpak-<app>-<n>.scope, as the Flatpak portal makes for an
# Electron app's zygote). `systemd-run --scope` does not work with --machine, so it runs as the user.
extra_scope() {
    xuid="$(id -u "$1")"
    runuser -u "$1" -- env XDG_RUNTIME_DIR="/run/user/$xuid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$xuid/bus" \
        systemd-run --user --scope --quiet --unit="$2" sleep "$3" </dev/null >/dev/null 2>&1 &
    n=0; until pgrep -u "$1" -f "sleep $3" >/dev/null 2>&1 || [ "$n" -ge 10 ]; do sleep 1; n=$((n + 1)); done
}
launch() { as_shell busctl --system call "$svc" "$path" "$ifc" Launch ss "$1" "$2"; }
launch_item() { as_shell busctl --system call "$svc" "$path" "$ifc" LaunchItem ss "$1" "$2"; }
# --- running_item begin
# running_item <instance>: reads a ListRunning answer (busctl --json=short) on stdin and prints
# "<item>|<parent>" of that instance's record (ADR-041, RUY-1051); "missing" when the record or a key is.
running_item() {
    python3 -I -c '
import json, sys
for rec in json.load(sys.stdin)["data"][0]:
    if rec.get("instance", {}).get("data") == sys.argv[1]:
        if "item" in rec and "parent" in rec:
            print(rec["item"]["data"] + "|" + rec["parent"]["data"])
            sys.exit(0)
print("missing")
' "$1"
}
# running_key <instance> <key>: the same answer on stdin, prints that key's value of the record ("missing"
# when the record or the key is; ADR-051's frozen_by).
running_key() {
    python3 -I -c '
import json, sys
for rec in json.load(sys.stdin)["data"][0]:
    if rec.get("instance", {}).get("data") == sys.argv[1] and sys.argv[2] in rec:
        print(rec[sys.argv[2]]["data"])
        sys.exit(0)
print("missing")
' "$1" "$2"
}
# --- running_item end
# --- app_unit begin
# app_unit_problem: reads `systemctl show -p Type -p NotifyAccess -p TimeoutStartUSec -p Environment
# -p UnsetEnvironment -p StatusText -p ExecStart <unit>` of a running app unit on stdin and prints, one per line,
# what it lacks of a launch unit (RUY-1481, ADR-048 A15.3): Type=notify, NotifyAccess=main, TimeoutStartSec 90 s,
# `ruya-session app-run` as its main process, the manager's own NOTIFY_SOCKET (neither set by the unit nor in
# UnsetEnvironment: app-run says READY there), no FLATPAK_USER_DIR of the unit's own (app-run gives the run its
# environment, ruya_flatpak::run_command: host-tested) and StatusText=instance=<digits>, what app-run said with
# READY. Prints nothing when the unit has all of it.
app_unit_problem() {
    local show env_ unset_
    show="$(cat)"
    unit_field() { printf '%s\n' "$show" | sed -n "s/^$1=//p"; }
    [ "$(unit_field Type)" = notify ] || echo "Type is '$(unit_field Type)', not notify"
    [ "$(unit_field NotifyAccess)" = main ] || echo "NotifyAccess is '$(unit_field NotifyAccess)', not main"
    [ "$(unit_field TimeoutStartUSec)" = "1min 30s" ] || echo "TimeoutStartUSec is '$(unit_field TimeoutStartUSec)', not 1min 30s"
    unit_field ExecStart | grep -qF 'argv[]=/usr/bin/ruya-session app-run ' \
        || echo "the main process is not ruya-session app-run: $(unit_field ExecStart)"
    env_="$(unit_field Environment | tr ' ' '\n')"
    unset_="$(unit_field UnsetEnvironment | tr ' ' '\n')"
    if printf '%s\n' "$env_" | grep -q '^NOTIFY_SOCKET='; then echo "NOTIFY_SOCKET is set"; fi
    if printf '%s\n' "$unset_" | grep -qx 'NOTIFY_SOCKET'; then echo "NOTIFY_SOCKET is in UnsetEnvironment"; fi
    if printf '%s\n' "$env_" | grep -q '^FLATPAK_USER_DIR='; then echo "the unit sets FLATPAK_USER_DIR"; fi
    unit_field StatusText | grep -Eqx 'instance=[0-9]{1,20}' || echo "StatusText is '$(unit_field StatusText)', not instance=<id>"
    return 0
}
# --- app_unit end
# --- exact_attach begin
# exact_attach <unit> <scope>: reads ruya-session's journal (-o cat) on stdin and judges the last
# "<unit>: attached <scope> (active at READY)" or "(not yet active at READY)" line (RUY-1495, ADR-048 A15.3):
# the run attached exactly <scope>, the scope of the instance its StatusText named. Prints "active at READY" or
# "not yet active at READY" when it did, "problem: <what>" otherwise. vm-x11-check.sh uses this copy too.
exact_attach() {
    local line got
    line="$(grep -a -F "$1: attached " | tail -1)"
    [ -n "$line" ] || { echo "problem: no '$1: attached' line"; return 0; }
    got="${line##*: attached }"
    got="${got%% *}"
    [ "$got" = "$2" ] || { echo "problem: attached $got, not $2"; return 0; }
    case "$line" in
        *" (active at READY)") echo "active at READY" ;;
        *" (not yet active at READY)") echo "not yet active at READY" ;;
        *) echo "problem: the attach line does not say whether the scope was active at READY: $line" ;;
    esac
}
# --- exact_attach end
# --- steam_pair begin
# steam_pair: reads a ListRunning answer (busctl --json=short) on stdin and prints
# "<steam instance>|<game instance>|<game appid>" of the first Steam instance with a game child
# (ADR-041: item "steam:<appid>", parent = the Steam instance), "none" when there is no such pair.
steam_pair() {
    python3 -I -c '
import json, sys
recs = [{k: v["data"] for k, v in r.items()} for r in json.load(sys.stdin)["data"][0]]
for child in recs:
    if child.get("item", "").startswith("steam:") and child.get("parent"):
        print("%s|%s|%s" % (child["parent"], child["instance"], child["item"][6:]))
        sys.exit(0)
print("none")
'
}
# --- steam_pair end
# --- steam_scope_game begin
# steam_probe <user> <scope>: the product's probe, as the profile user (spawner.rs steam_probe_command):
# stdout is the game's Steam app id (empty: Steam's own scope), exit 3 is "undecided".
steam_probe() {
    systemd-run --machine="$1@.host" --user --wait --pipe --quiet --collect --no-ask-password \
        --property=RuntimeMaxSec=3 -- /usr/bin/ruya-session steam-probe "$2" </dev/null 2>/dev/null
}
# steam_scope_game <user> <scope>: prints the game's app id, "-" for a scope of Steam's own, "?" when
# the probe stays undecided after 5 tries (PROBE_RETRY_SLEEP seconds apart, default 1).
steam_scope_game() {
    local n=0 out rc
    while :; do
        out="$(steam_probe "$1" "$2")"; rc=$?
        [ "$rc" = 3 ] || break
        n=$((n + 1))
        [ "$n" -lt 5 ] || { echo "?"; return 0; }
        sleep "${PROBE_RETRY_SLEEP:-1}"
    done
    echo "${out:--}"
}
# --- steam_scope_game end
stop_app() { as_shell busctl --system call "$svc" "$path" "$ifc" Stop s "$1"; }
kill_app() { as_shell busctl --system call "$svc" "$path" "$ifc" Kill s "$1"; }
running() { as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListRunning; }
freeze_app() { as_shell busctl --system call "$svc" "$path" "$ifc" Freeze s "$1"; }
thaw_app() { as_shell busctl --system call "$svc" "$path" "$ifc" Thaw s "$1"; }
# The cgroup freezer state of unit $2 in user $1's manager: running | freezing | frozen | thawing.
fstate() { systemctl --user -M "$1@.host" show -p FreezerState --value "$2" </dev/null 2>&1 | cat; }
# RUY-708: wait_fstate <user> <unit> <state> <seconds>: waits until the unit's FreezerState is the state
# (a thaw takes a moment: 'thawing' first), then PASS/FAIL with the value it tested last, read once.
# --- wait_fstate begin (test-vm-checks.sh sources these lines)
wait_fstate() {
    local n=0 got
    while :; do
        got="$(fstate "$1" "$2")"
        [ "$got" = "$3" ] && { ok "$2 is $3 (after $n s)"; return 0; }
        [ "$n" -ge "$4" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    bad "$2: FreezerState $got, not $3, after $n s"
    return 1
}
# RUY-711: assert_fstate <user> <unit> <state> <ok text> <context>: reads the FreezerState ONCE, PASS with
# the ok text or FAIL naming that value ("<unit>: FreezerState <read> <context>"). No wait: use it where
# the state is already settled, or must stay (a unit that stays frozen); wait_fstate after a Thaw.
assert_fstate() {
    local got
    got="$(fstate "$1" "$2")"
    [ "$got" = "$3" ] && { ok "$4"; return 0; }
    bad "$2: FreezerState $got $5"
    return 1
}
# --- wait_fstate end
# RUY-1342: wait_unit_gone <user> <unit> <seconds>: waits until the unit is inactive (or failed) in the user's
# manager, then PASS/FAIL with the state it read last. After a Stop the unit is still "deactivating" for a
# while, and ListRunning hides such a Stopping instance (session.rs), so a wait on ListRunning ends too
# early: a Launch of the same app in that window answers already-running (the Stop outlasts LAUNCH_WAIT, 8 s).
# --- wait_unit_gone begin (test-vm-checks.sh sources these lines)
unit_state() { systemctl --user -M "$1@.host" is-active "$2" </dev/null 2>&1 | cat; }
wait_unit_gone() {
    local n=0 got
    # RUY-1551: no name (a launch that failed) is a FAIL at once, never a wait on "Failed to mangle name".
    [ -n "$2" ] || { bad "wait_unit_gone: no unit name to wait for"; return 1; }
    while :; do
        got="$(unit_state "$1" "$2")"
        case "$got" in inactive|failed) ok "$2 is gone ($got, after $n s)"; return 0;; esac
        [ "$n" -ge "$3" ] && break   # vmt-wait: RUY-2050 a counted poll
        sleep 1; n=$((n + 1))
    done
    bad "$2 is still '$got' after $n s"
    return 1
}
# --- wait_unit_gone end
# The app's loaded, active Flatpak scopes in user $1's manager (exact names).
app_scope_names() {
    systemctl --user -M "$1@.host" list-units --plain --no-legend "app-flatpak-$sleeper_glob-*.scope" </dev/null 2>&1 | cat \
        | awk '$3 == "active" { print $1 }' | grep -E "^app-flatpak-$sleeper_re-[0-9]+[.]scope$"
}
# RUY-425: a PulseAudio client that plays like OpenAL-soft's pulse backend (SuperTuxKart's): prebuf 0,
# and its write callback writes all the server asks for (begin_write/write in a loop). After a gap in
# its loop (the freeze) it prints "gap=<s> catchup=<bytes asked in the 3 s after it> per_s=<bytes a
# second>", then "alive asked=<n>" every 5 s. Unpaused, the server asked a frozen stream for one more
# quantum every quantum: the catch-up grew with the freeze (2 h: about 2.6 GB of float stereo, and
# libpulse aborted in memblock.c stat_remove).
catchup_py='
import ctypes, os, sys, time
rate, channels = int(sys.argv[1]), int(sys.argv[2])
frame = 4 * channels
pa = ctypes.CDLL("libpulse.so.0")
class Spec(ctypes.Structure):
    _fields_ = [("format", ctypes.c_int), ("rate", ctypes.c_uint32), ("channels", ctypes.c_uint8)]
class Attr(ctypes.Structure):
    _fields_ = [(n, ctypes.c_uint32) for n in ("maxlength", "tlength", "prebuf", "minreq", "fragsize")]
vp = ctypes.c_void_p
for name, res, args in [
    ("pa_mainloop_new", vp, []), ("pa_mainloop_get_api", vp, [vp]),
    ("pa_mainloop_iterate", ctypes.c_int, [vp, ctypes.c_int, vp]),
    ("pa_context_new", vp, [vp, ctypes.c_char_p]),
    ("pa_context_connect", ctypes.c_int, [vp, ctypes.c_char_p, ctypes.c_int, vp]),
    ("pa_context_get_state", ctypes.c_int, [vp]),
    ("pa_stream_new", vp, [vp, ctypes.c_char_p, vp, vp]),
    ("pa_channel_map_init_extend", vp, [vp, ctypes.c_uint, ctypes.c_int]),
    ("pa_stream_set_write_callback", None, [vp, vp, vp]),
    ("pa_stream_connect_playback", ctypes.c_int, [vp, ctypes.c_char_p, vp, ctypes.c_int, vp, vp]),
    ("pa_stream_get_state", ctypes.c_int, [vp]),
    ("pa_stream_begin_write", ctypes.c_int, [vp, ctypes.POINTER(vp), ctypes.POINTER(ctypes.c_size_t)]),
    ("pa_stream_write", ctypes.c_int, [vp, vp, ctypes.c_size_t, vp, ctypes.c_int64, ctypes.c_int]),
]:
    f = getattr(pa, name); f.restype = res; f.argtypes = args
def say(line):
    sys.stdout.write(line + "\n"); sys.stdout.flush()
m = pa.pa_mainloop_new()
c = pa.pa_context_new(pa.pa_mainloop_get_api(m), b"ruya-check-catchup")
pa.pa_context_connect(c, None, 0, None)
while pa.pa_context_get_state(c) not in (4, 5, 6):
    pa.pa_mainloop_iterate(m, 1, None)
if pa.pa_context_get_state(c) != 4:
    say("error=context"); sys.exit(1)
spec = Spec(5, rate, channels)
tl = rate * frame // 20
attr = Attr(0xFFFFFFFF, tl, 0, tl // 3, 0xFFFFFFFF)
class Map(ctypes.Structure):
    _fields_ = [("channels", ctypes.c_uint8), ("map", ctypes.c_int * 32)]
cmap = Map()
pa.pa_channel_map_init_extend(ctypes.byref(cmap), channels, 2)
s = pa.pa_stream_new(c, b"catchup", ctypes.byref(spec), ctypes.byref(cmap))
if not s:
    say("error=stream_new"); sys.exit(1)
zero = ctypes.create_string_buffer(65536)
asked = [0]
WCB = ctypes.CFUNCTYPE(None, vp, ctypes.c_size_t, vp)
def on_write(stream, nbytes, _):
    asked[0] += nbytes
    while nbytes > 0:
        buf = vp(); n = ctypes.c_size_t(nbytes)
        if pa.pa_stream_begin_write(stream, ctypes.byref(buf), ctypes.byref(n)) == 0 and buf.value:
            n = min(n.value, nbytes)
            ctypes.memset(buf, 0, n)
            r = pa.pa_stream_write(stream, buf, n, None, 0, 0)
        else:
            n = min(nbytes, len(zero))
            r = pa.pa_stream_write(stream, zero, n, None, 0, 0)
        if r != 0:
            say("write_failed=%d" % r)
            return
        nbytes -= n
cb = WCB(on_write)
pa.pa_stream_set_write_callback(s, cb, None)
pa.pa_stream_connect_playback(s, None, ctypes.byref(attr), 0x2000 | 0x8 | 0x2, None, None)
while pa.pa_stream_get_state(s) not in (2, 3, 4):
    pa.pa_mainloop_iterate(m, 1, None)
if pa.pa_stream_get_state(s) != 2:
    say("error=stream"); sys.exit(1)
say("ready per_s=%d pid=%d" % (rate * frame, os.getpid()))
last = time.monotonic(); gap_at = None; base = 0; gap = 0.0; beat = last
while True:
    pre = asked[0]
    pa.pa_mainloop_iterate(m, 1, None)
    now = time.monotonic()
    if now - last > 3 and gap_at is None:
        gap_at, gap, base = now, now - last, pre
    if gap_at is not None and now - gap_at > 3:
        say("gap=%.1f catchup=%d per_s=%d" % (gap, asked[0] - base, rate * frame))
        gap_at = None; beat = now
    if now - beat > 5:
        say("alive asked=%d" % asked[0]); beat = now
    last = now
'
# catchup_scope <user> <unit> <log>: the client above (8 channels at 192 kHz, 6.1 MB a second, so a
# freeze of the check's length asks for hundreds of MB unpaused) in scope <unit>, its output in <log>.
catchup_scope() {
    as_sound_user "$1" systemd-run --user --scope --quiet --unit="$2" python3 -I -c "$catchup_py" 192000 8 </dev/null >"$3" 2>&1 &
}
# audio_probe <pulse server pid>: the shell's PipeWire graph as one line per fact: the output streams of
# that profile's sound server (by the client's pipewire.sec.pid) and the sinks they are linked to; the
# server's lasting output with its target.object and its sinks; whether ruya-silence exists; every sound
# card with its state. Empty when pw-dump fails. vm_pw_probe.py (next to this script, the
# queue copies it) reads the dump: vm-kit-check.sh matches the app's cue stream through the same reader.
audio_probe() {
    as_sound_shell pw-dump > "$work/pw-audio.json" 2>/dev/null \
        && python3 -I "$here/vm_pw_probe.py" "$work/pw-audio.json" "$1"
}
# RUY-404: every wait prints one line saying what it waited for and how long: "    wait ok|bad: <what>
# (N s of M s)". The label is the optional last argument; without it the pattern is printed.
wait_report() { # <ok|bad> <what> <waited> <limit>
    echo "    wait $1: $2 ($3 s of $4 s)"
}
# wait_seat: waits up to 10 s for ruya-shell's seat session (its manager is held by it again).
wait_seat() {
    n=0; seat=no
    while :; do
        loginctl list-sessions --no-legend 2>/dev/null | grep -E -q "ruya-shell +seat0" && { seat=yes; break; }
        [ "$n" -ge 10 ] && break
        sleep 1; n=$((n + 1))
    done
    if [ "$seat" = yes ]; then wait_report ok "ruya-shell's seat session" "$n" 10; else wait_report bad "ruya-shell's seat session" "$n" 10; fi
}
# wait_audio <pid> <extended regex> <seconds> [label]: waits until audio_probe prints a line matching it.
wait_audio() {
    n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        audio_probe "$1" | grep -E -q "$2" && { wait_report ok "${4:-audio: $2}" "$n" "$3"; return 0; }
        sleep 1; n=$((n + 1))
    done
    wait_report bad "${4:-audio: $2}" "$n" "$3"
    return 1
}
# streams_stay <when>: every app stream of the sound server $ppid is linked to the profile's lasting sink and nothing else.
streams_stay() {
    local lines
    lines="$(audio_probe "$ppid" | grep '^stream=')"
    if [ -n "$lines" ] && ! echo "$lines" | grep -v -q ' links=ruya-game-sound$'; then ok "the app's streams are linked to ruya-game-sound alone $1"
    else bad "the app's streams $1: ${lines:-none}"; fi
}
# shell_away: stops the shell for the steps its sweep would undo. ruya-shell's manager, and with it the console's sound,
# stays (T-470); what starts the shell again takes the linger back.
shell_away() {
    loginctl show-user ruya-shell -p Linger 2>/dev/null | grep -q yes || enabled_linger=yes
    loginctl enable-linger ruya-shell
    stopped_compositor=yes
    systemctl stop ruya-compositor@tty1 && ok "the shell is stopped" || bad "systemctl stop ruya-compositor@tty1"
}
# The anon bytes of the cgroup the process $1 is in.
anon_of() { awk '$1 == "anon" { print $2 }' "/sys/fs/cgroup$(cut -d: -f3 "/proc/$1/cgroup" 2>/dev/null)/memory.stat" 2>/dev/null; }
# no_scopes_left <user> <pass text> <fail text> (RUY-23): no app-flatpak scope of the sleeper is
# listed (any state) in the user's manager. A `systemctl` that fails is a FAIL, not "nothing listed".
no_scopes_left() {
    listed="$(systemctl --user -M "$1@.host" list-units --all --no-legend "app-flatpak-$sleeper_glob-*.scope" </dev/null 2>&1)" \
        || { bad "list-units of $1's manager failed, so no scope could be checked: $listed"; return 1; }
    if echo "$listed" | grep -q scope; then bad "$3"; else ok "$2"; fi
}
# --- judge_secs begin (test-vm-checks.sh sources these lines)
# judge_secs <what> <measured seconds> <lo> <hi> (RUY-736): PASS when lo <= measured <= hi, else a FAIL
# that names the window; a measurement that is not a number is a FAIL too.
judge_secs() {
    case "$2" in ''|*[!0-9]*) bad "$1: no time measured (got '$2')"; return 1;; esac
    if [ "$2" -ge "$3" ] && [ "$2" -le "$4" ]; then ok "$1 after $2 s (window $3-$4 s)"; return 0; fi
    bad "$1 after $2 s, outside the window $3-$4 s"
    return 1
}
# --- judge_secs end
# --- judge_stop_order begin (test-vm-checks.sh sources these lines)
# judge_stop_order <signal log> <instance> (RUY-1235): the Stop of a frozen app sends AppStopping first,
# then the FrozenChanged(false) of its thaw, and AppExited last (lines of `busctl --json=short monitor`).
# PASS in that order; a FAIL names the missing signal or the wrong order.
judge_stop_order() {
    local at_stop at_thaw at_exit
    at_stop="$(grep -n -F '"member":"AppStopping"' "$1" | grep -F "\"$2\"" | head -1 | cut -d: -f1)"
    at_thaw="$(grep -n -F '"member":"FrozenChanged"' "$1" | grep -F "\"$2\",false" | head -1 | cut -d: -f1)"
    at_exit="$(grep -n -F '"member":"AppExited"' "$1" | grep -F "\"$2\"" | head -1 | cut -d: -f1)"
    [ -n "$at_stop" ] || { bad "no AppStopping for $2 after its Stop"; return 1; }
    [ -n "$at_thaw" ] || { bad "no FrozenChanged(false) for $2 after its Stop"; return 1; }
    [ -n "$at_exit" ] || { bad "no AppExited for $2 after its Stop"; return 1; }
    if [ "$at_stop" -lt "$at_thaw" ] && [ "$at_thaw" -lt "$at_exit" ]; then
        ok "the Stop of $2 sent AppStopping, then FrozenChanged(false), then AppExited"
        return 0
    fi
    bad "the Stop of $2 sent its signals out of order (lines: AppStopping $at_stop, FrozenChanged(false) $at_thaw, AppExited $at_exit)"
    return 1
}
# --- judge_stop_order end
# --- judge_clean_end begin (test-vm-checks.sh sources these lines)
# judge_clean_end <what> <uid> (RUY-888), the journal on stdin: a FAIL when it shows that systemd had to
# kill an app of that user's manager ("user@<uid>.service: Killing process ... with signal SIGKILL") or
# could not stop a frozen one ("Cannot stop frozen unit ruya-app-..."); else a PASS.
judge_clean_end() {
    local hit
    hit="$(grep -a -E "user@$2[.]service: Killing process .* with signal SIGKILL|Cannot stop frozen unit" | head -3)"
    if [ -n "$hit" ]; then bad "$1: the journal shows a kill: $hit"; return 1; fi
    ok "$1: no SIGKILL and no 'Cannot stop frozen unit' in the journal"
}
# --- judge_clean_end end
# --- judge_limits begin (test-vm-checks.sh sources these lines)
# judge_limits <what> <MemTotal kB> [cgroup root] (RUY-855, RUY-1376), `systemctl --user show -p
# MemoryMax -p TasksMax -p ControlGroup app.slice` on stdin: the profile user's app.slice, where the
# image's drop-in puts the cap (a cap on the ruya-app-*.service held nothing: Flatpak's own scope has
# the game). `show` reports what was configured even when the user manager does not delegate memory
# and pids, so the kernel's own files decide: <root><ControlGroup>/memory.max must equal MemoryMax
# (about 90% of RAM, 85-95% here: systemd counts physical memory, MemTotal leaves the kernel's share
# out) and pids.max must be 8192. "infinity", a missing file or "max" is a FAIL.
judge_limits() {
    local out mem tasks cg root dir kmem kpids
    root="${3:-/sys/fs/cgroup}"
    out="$(cat)"
    mem="$(printf '%s\n' "$out" | sed -n 's/^MemoryMax=//p')"
    tasks="$(printf '%s\n' "$out" | sed -n 's/^TasksMax=//p')"
    cg="$(printf '%s\n' "$out" | sed -n 's/^ControlGroup=//p')"
    case "$mem" in ''|*[!0-9]*) bad "$1: MemoryMax is '$mem', not a byte count"; return 1;; esac
    if [ "$mem" -lt $(( $2 * 1024 * 85 / 100 )) ] || [ "$mem" -gt $(( $2 * 1024 * 95 / 100 )) ]; then
        bad "$1: MemoryMax=$mem is not about 90% of MemTotal ${2} kB"; return 1
    fi
    if [ "$tasks" != 8192 ]; then bad "$1: TasksMax is '$tasks', not 8192"; return 1; fi
    dir="$root$cg"
    if [ -z "$cg" ] || [ ! -d "$dir" ]; then bad "$1: no cgroup directory '$dir'"; return 1; fi
    kmem="$(cat "$dir/memory.max" 2>/dev/null)"
    kpids="$(cat "$dir/pids.max" 2>/dev/null)"
    if [ "$kmem" != "$mem" ]; then bad "$1: the kernel's memory.max is '${kmem:-missing}', not $mem (memory not delegated?)"; return 1; fi
    if [ "$kpids" != 8192 ]; then bad "$1: the kernel's pids.max is '${kpids:-missing}', not 8192 (pids not delegated?)"; return 1; fi
    ok "$1: memory.max=$mem bytes and pids.max=8192 in the kernel"
}
# judge_inside <what> <unit cgroup> <slice cgroup> (RUY-1376): the cap only holds what runs below
# it, so a unit's ControlGroup must start with the slice's ControlGroup and a "/".
judge_inside() {
    case "$2" in
        ''|/) bad "$1: the unit has no cgroup"; return 1;;
    esac
    case "$3" in
        ''|/) bad "$1: the slice has no cgroup"; return 1;;
    esac
    case "$2" in
        "$3"/*) ok "$1: $2 is below $3";;
        *) bad "$1: $2 is not below the capped slice $3"; return 1;;
    esac
}
# --- judge_limits end
# --- judge_quiet_link begin (test-vm-checks.sh sources these lines)
# judge_quiet_link <what> <user> (RUY-1250), the journal of an idle window on stdin: a game of the profile
# runs and nothing is asked of it, so ruya-session follows its scopes over the one connection to the
# user's manager and starts nothing there. Every `systemctl --machine=<user>@.host` (the old 5 s scope
# poll, 1 s for Steam) opened a PAM session for the user and a transient run-u/run-p unit in PID 1, both
# in the journal; a process that lives 60 ms is easily missed by `ps`, the journal is not. PASS when the
# window has neither; a FAIL counts them and shows the first three.
judge_quiet_link() {
    local hits n
    hits="$(grep -a -E "pam_unix\(systemd-user:session\): session opened for user $2([( ]|\$)|Started run-[pu][0-9][0-9a-z-]*[.]service" | head -50)"
    n="$(printf '%s' "$hits" | grep -c .)"
    if [ "$n" -eq 0 ]; then ok "$1: no PAM session of $2 and no run-p unit started"; return 0; fi
    bad "$1: $n PAM sessions of $2 or run-p units started: $(printf '%s\n' "$hits" | head -3 | tr '\n' '|')"
    return 1
}
# --- judge_quiet_link end
# quiet_window <user> <what> (RUY-1250): waits until the service follows the manager of <user> over its
# connection (its journal line), then judges ${QUIET_SECS:-30} s of the whole journal in which the
# check asks nothing of that profile.
quiet_window() {
    local n=0 t0 t1
    until journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a -q "following the manager of $1 over one connection" || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    [ "$n" -lt 20 ] || { bad "$2: no 'following the manager of $1 over one connection' line in the journal"; return 1; }
    sleep 2
    t0="$(date +%s)"; sleep "${QUIET_SECS:-30}"; t1="$(date +%s)"
    journalctl -b --no-pager -o cat --since "@$t0" --until "@$t1" 2>/dev/null | judge_quiet_link "$2" "$1"
}
# The unit name out of 'ss "ok" "ruya-app-..."'.
unit_of() { sed -n 's/^ss "ok" "\(.*\)"$/\1/p'; }
# sign_in <profile>: SwitchTo with no PIN, then the dev PIN 1234 when a PIN is asked; prints the reply.
sign_in() {
    local out
    out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" "" 2>&1)"
    case "$out" in *'"wrong-pin"'*|*'"pin-required"'*) out="$(busctl --system call "$psvc" "$ppath" "$psvc" SwitchTo ss "$1" 1234 2>&1)";; esac
    echo "$out"
}
# --- session_signals begin (test-vm-checks.sh sources these lines)
# start_monitor: a fresh $work/signals.log with the signals of Session1; sets $mon. Signals only: ruya-session also calls
# Saves1.AppStarted, before the app starts (RUY-2281).
start_monitor() {
    : > "$work/signals.log"
    busctl --system --json=short monitor --match "type='signal',path='$path',interface='$ifc'" >> "$work/signals.log" 2>&1 &
    mon=$!
    sleep 2
}
# app_process <user>: the sleeper's process. AppStarted says that Flatpak has made the instance; the sandbox then still
# starts its command (0.4 to 0.9 s later in the VM, RUY-2281).
app_process() {
    wait_for 10 pgrep -u "$1" -f "sleep 3000" >/dev/null && ok "the app's process runs as $1" || bad "no sleep process of $1 within 10 s"
}
# Waits for a line of the signal log (an extended-regex pattern), up to $2 seconds; $3 is an optional label.
wait_sig() {
    n=0
    while [ "$n" -lt "$2" ]; do   # vmt-wait: RUY-2050 a counted poll
        grep -E -q "$1" "$work/signals.log" && { wait_report ok "${3:-signal: $1}" "$n" "$2"; return 0; }
        sleep 1; n=$((n + 1))
    done
    wait_report bad "${3:-signal: $1}" "$n" "$2"
    return 1
}
# --- session_signals end
# RUY-679: a client of a profile that is not signed in meets two defences: ruya-session freezes its
# unit ("froze <unit>: its profile is not signed in"), and the compositor refuses its connection about
# 20 ms later. A frozen client never sees the broken connection, so it does not exit. Either ends the
# wait with a PASS: AppExited, or the unit frozen with that journal line. Args: unit, since (epoch), label.
# --- refused_client_ends begin (test-vm-checks.sh sources these lines)
refused_client_ends() {
    local n=0
    # vmt-wait: RUY-2050 session drop: the two defences are polled a counted 30 times, not awaited by the clock
    while [ "$n" -lt "${REFUSED_WAIT:-30}" ]; do
        grep -E -q "\"member\":\"AppExited\".*$wclient" "$work/signals.log" && { ok "$3 ended (AppExited)"; return 0; }
        journalctl -u ruya-session -b --no-pager -o cat --since "@$2" 2>/dev/null | grep -a -q "froze $1: its profile is not signed in" \
            && { ok "$3 is frozen by ruya-session (its profile is not signed in), so it never saw the refusal"; return 0; }
        sleep 1; n=$((n + 1))
    done
    bad "$3 neither ended nor was frozen within 30 s"
    return 1
}
# refused_or_frozen <unit> <since> <refusal pattern> <seconds> <label> (RUY-1852): the two defences against the client of
# a profile that is not signed in. ruya-session freezes its unit as it starts (RUY-568), normally before the client
# has connected, so the compositor logs no refusal; a client that connected first meets the refusal. PASS when the shell's
# journal has the refusal (an extended-regex <refusal pattern>) or ruya-session's journal the freeze of <unit>; FAIL
# when neither shows within <seconds> (both defences broken). Needs shell_log_since.
refused_or_frozen() {
    local n=0
    while [ "$n" -lt "$4" ]; do   # vmt-wait: RUY-2050 a counted poll
        shell_log_since "$2" | grep -a -E -q "$3" && { ok "the compositor refused $5"; return 0; }
        journalctl -u ruya-session -b --no-pager -o cat --since "@$2" 2>/dev/null | grep -a -q "froze $1: its profile is not signed in" \
            && { ok "ruya-session froze $5 as it started: the compositor never saw it connect"; return 0; }
        sleep 1; n=$((n + 1))
    done
    bad "neither the compositor refused $5 nor ruya-session froze it within $4 s"
    return 1
}
# --- refused_client_ends end
# Waits until `$1` (a command line) has no process of the profile user ($user, else ruya-p1) any more, up to 15 s.
gone() {
    n=0
    while pgrep -u "${user:-ruya-p1}" -f "$1" >/dev/null 2>&1; do
        [ "$n" -ge 15 ] && return 1
        sleep 1; n=$((n + 1))
    done
}

# --- judge_killed_end begin (test-vm-checks.sh sources these lines)
# judge_killed_end <signal log> <instance> (ADR-052, RUY-1551): a frozen run killed from outside ends with AppExited
# "killed" and nothing of the freezer: PASS for the reason, FAIL for another one or for none, and FAIL when a
# FrozenChanged(false) of the instance came (a thaw that no Thaw asked for is never announced). Prints the AppExited line.
judge_killed_end() {
    local line
    line="$(grep -F '"member":"AppExited"' "$1" | grep -F "\"$2\"" | head -1)"
    [ -n "$line" ] || { bad "no AppExited for $2 in the signals"; return 1; }
    echo "$line"
    case "$line" in
        *'"killed"'*) ok "reason killed" ;;
        *) bad "the AppExited of the killed frozen app is not killed: $line" ;;
    esac
    if grep -F '"member":"FrozenChanged"' "$1" | grep -q -F "\"$2\",false"; then
        bad "a FrozenChanged(false) was sent for it: an app that ends while frozen ends with AppExited alone"
    else
        ok "no FrozenChanged(false) for it: AppExited alone"
    fi
}
# --- judge_killed_end end
# --- judge_adopted_frozen begin (test-vm-checks.sh sources these lines)
# judge_adopted_frozen <instance> <FreezerState of its unit>, a ListRunning answer (busctl --json=short) on stdin
# (ADR-052, RUY-1838): after the restart of ruya-session the run it adopted is listed, listed as frozen (the
# adoption keeps what the profile's absence froze) and its unit is still frozen in the manager.
judge_adopted_frozen() {
    local json frozen
    json="$(cat)"
    printf '%s' "$json" | grep -q -F "\"$1\"" || { bad "ListRunning after the restart does not list $1"; return 1; }
    frozen="$(printf '%s' "$json" | running_key "$1" frozen)"
    [ "$frozen" = True ] || { bad "ListRunning lists $1 with frozen '$frozen', not True: the restart lost its frozen state"; return 1; }
    [ "$2" = frozen ] || { bad "the unit of $1 has FreezerState '$2' after the restart, not frozen"; return 1; }
    ok "the adopted $1 is listed frozen and its unit is still frozen"
}
# --- judge_adopted_frozen end
# --- quick_stops begin
# quick_stops <app> <profile> [step s] [bound s] (RUY-2097): 20 launches, each stopped a step (0.02 s) later after its
# Launch answered than the one before, so the Stops fall before the app's scope, while its sandbox is set up, and after.
# Each app must have left ListRunning within the bound (8 s, the wait of a Launch after a Stop): one that lived on is
# ended only by the 30 s backstop. Only an answer counts (RUY-2173): a Stop that does not say "ok" ends the check, and
# a ListRunning that fails says nothing about the app.
# listed <instance>: yes | no | unanswered.
listed() {
    local answer
    answer="$(running)" || { echo unanswered; return; }
    case "$answer" in
    *'"type":"aa{sv}"'*"\"$1\""*) echo yes;;
    *'"type":"aa{sv}"'*) echo no;;
    *) echo unanswered;;
    esac
}
quick_stops() {
    local i out inst delay t0 now bad_ones="" unanswered=""
    for i in $(seq 0 19); do
        delay="$(awk -v i="$i" -v s="${3:-0.02}" 'BEGIN { printf "%.3f", i * s }')"
        out="$(launch "$1" "$2")"; inst="$(echo "$out" | unit_of)"
        [ -n "$inst" ] || { bad "quick stop $((i + 1)) of 20: Launch answered $out"; return 1; }
        sleep "$delay"
        out="$(stop_app "$inst")"
        if [ "$out" != 's "ok"' ]; then
            bad "quick stop $((i + 1)) of 20, $delay s after the launch: Stop answered ${out:-nothing}"
            kill_app "$inst" >/dev/null
            wait_unit_gone "$user" "$inst" 30
            return 1
        fi
        t0="$(date +%s%N)"
        while now="$(listed "$inst")"; [ "$now" != no ] && [ "$(( ($(date +%s%N) - t0) / 1000000000 ))" -lt "${4:-8}" ]; do sleep 0.2; done
        [ "$now" != no ] || continue
        if [ "$now" = yes ]; then bad_ones="$bad_ones $delay"; else unanswered="$unanswered $delay"; fi
        kill_app "$inst" >/dev/null
        wait_unit_gone "$user" "$inst" 30
    done
    [ -z "$bad_ones" ] || bad "still listed ${4:-8} s after a Stop, by seconds from the launch to the Stop:$bad_ones"
    [ -z "$unanswered" ] || bad "ListRunning gave no answer ${4:-8} s after a Stop, by seconds from the launch to the Stop:$unanswered"
    [ -n "$bad_ones$unanswered" ] || ok "20 stops, 0 to $delay s after the launch: each app was gone within ${4:-8} s"
}
# --- quick_stops end

# --- frozen_sign begin (test-vm-checks.sh sources these lines)
# frozen_sign_out (`frozen-kill`, `frozen-adopt`): the apps of a profile that is not signed in are frozen as they
# start (RUY-568). Sets $active; when $pid is the signed-in profile the console is locked and $locked_console is yes
# (the EXIT trap signs it in again), else nothing changes.
frozen_sign_out() {
    active="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile | sed -n 's/^s "\(.*\)"$/\1/p')"
    if [ "$active" = "$pid" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null && ok "the console locked: $pid is not signed in" || { bad "Lock"; return 1; }
        locked_console=yes
    else
        echo "info: signed in: ${active:-nobody}, not $pid"
    fi
}
# frozen_sign_in: the end of `frozen_sign_out`: signs $pid in again when the console was locked, and clears
# $locked_console only when the sign-in answered ok (a failed one is left for the EXIT trap to try again).
frozen_sign_in() {
    local out
    [ "$locked_console" = yes ] || return 0
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) locked_console=no; ok "$pid signed in again";; *) bad "SwitchTo $pid at the end: $out";; esac
}
# --- frozen_sign end
# --- ensure_signed_in begin (test-vm-checks.sh sources these lines)
# ensure_signed_in (`restart`, `check`; RUY-1852): the app of a profile that is not signed in (another one, or nobody) is
# frozen as it starts (RUY-568), before flatpak has exec'd its process, so a step that looks for "sleep 3000" or kills
# it would find nothing. Signs $pid in when it is not the signed-in profile (the profile stays signed in afterwards, as
# in `kill`), and returns 1 when the sign-in is refused. `frozen-kill` and `frozen-adopt` want the opposite
# (frozen_sign_out) and keep their own way.
ensure_signed_in() {
    local active out
    active="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile | sed -n 's/^s "\(.*\)"$/\1/p')"
    if [ "$active" = "$pid" ]; then
        echo "info: $pid is signed in: its apps run"
        return 0
    fi
    echo "info: signed in: ${active:-nobody}, not $pid: signing $pid in, its apps are frozen as they start otherwise"
    out="$(sign_in "$pid")"
    case "$out" in
        'suu "ok"'*) ok "$pid signed in (its apps run as they start)" ;;
        *) bad "SwitchTo $pid: $out"; return 1 ;;
    esac
}
# --- ensure_signed_in end
# start_frozen_run [context] (the apps of $pid must be frozen as they start: frozen_sign_out): launches the sleeper as
# $pid and waits until ruya-session froze it as it started; the context (default "before the kill") ends the FAIL
# line of the unit's FreezerState. Sets $finst; returns 1 when the launch or the freeze did not happen.
start_frozen_run() {
    local out t_launch n
    t_launch="$(date +%s)"
    out="$(launch "$sleeper" "$pid")"; finst="$(echo "$out" | unit_of)"
    [ -n "$finst" ] && ok "Launch: $finst" || { bad "Launch of $sleeper: $out"; return 1; }
    n=0
    until journalctl -u ruya-session -b --no-pager -o cat --since "@$t_launch" 2>/dev/null | grep -a -q -F "froze $finst: its profile is not signed in" \
        || [ "$n" -ge 30 ]; do sleep 1; n=$((n + 1)); done
    [ "$n" -lt 30 ] && ok "ruya-session froze it as it started (after $n s)" || { bad "no 'froze $finst: its profile is not signed in' line within 30 s"; return 1; }
    assert_fstate "$user" "$finst" frozen "the app-run unit is frozen" "${1:-before the kill}"
}
# kill_frozen_run <instance> (ADR-052, RUY-1551): SIGKILLs the scopes of the sleeper's frozen run (as the OOM killer
# would) and judges how the run ends: AppExited "killed" within 10 s with no FrozenChanged(false), ListRunning
# without it, the unit gone, no scope of the app left, and ruya-session's journal since the kill saying that it
# thawed the unit because its scope went. Needs the signal monitor started before the run was launched.
kill_frozen_run() {
    local finst=$1 n scopes tk left flog
    n=0; until [ -n "$(app_scope_names "$user")" ] || [ "$n" -ge 10 ]; do sleep 1; n=$((n + 1)); done
    scopes="$(app_scope_names "$user" | tr '\n' ' ')"
    [ -n "$scopes" ] && ok "the app's scopes: $scopes" || bad "no active scope of $sleeper to kill"
    tk="$(date +%s)"
    # shellcheck disable=SC2086 # one argument per scope
    systemctl --user -M "$user@.host" kill --signal=SIGKILL --kill-whom=all $scopes </dev/null 2>&1 | cat
    wait_sig "\"member\":\"AppExited\".*$finst" 10 "AppExited of the killed frozen app"
    judge_killed_end "$work/signals.log" "$finst"
    running | grep -q "$finst" && bad "ListRunning still lists the killed app" || ok "ListRunning no longer lists it"
    wait_unit_gone "$user" "$finst" 10
    n=0
    until [ -z "$(systemctl --user -M "$user@.host" list-units --all --plain --no-legend "app-flatpak-$sleeper_glob-*.scope" </dev/null 2>&1 | grep scope)" ] \
        || [ "$n" -ge 5 ]; do sleep 1; n=$((n + 1)); done
    left="$(systemctl --user -M "$user@.host" list-units --all --plain --no-legend "app-flatpak-$sleeper_glob-*.scope" </dev/null 2>&1 | grep scope)"
    [ -z "$left" ] && ok "no scope of $sleeper is left (frozen or failed)" || bad "scopes of $sleeper left after the end: $left"
    flog="$(journalctl -u ruya-session -b --no-pager -o cat --since "@$tk" 2>/dev/null)"
    echo "$flog" | grep -a -E "$finst: scope gone|$finst \(scope gone\)" | sed 's/^/    /'
    echo "$flog" | grep -a -q -F "thawed $finst (scope gone)" && ok "the journal says the frozen run was thawed when its scope went" \
        || bad "no 'thawed $finst (scope gone)' line"
}
# --- kill_frozen_x11 begin (test-vm-checks.sh sources these lines)
# judge_manager <user> <cgroup of the killed unit> (RUY-2300): the user's manager answers within 5 s. One that waits
# for a process it started in the frozen cgroup never does again: then a FAIL with its state, and PID 1 kills that
# cgroup (it is inside user@<uid>.service), which frees the manager for the checks after this one.
judge_manager() {
    local muid mpid
    timeout 5 systemctl --user -M "$1@.host" show -p Version >/dev/null 2>&1 </dev/null \
        && { ok "the manager of $1 answers"; return 0; }
    muid="$(id -u "$1")"
    mpid="$(systemctl show "user@$muid.service" -p MainPID --value)"
    bad "the manager of $1 gives no answer within 5 s ($(ps -o stat=,wchan:20= -p "$mpid" | cat)): it waits on the frozen cgroup"
    case "$2" in
        */user@"$muid".service/?*)
            systemctl kill --signal=SIGKILL --kill-whom=cgroup --kill-subgroup="${2#*/user@"$muid".service/}" "user@$muid.service"
            echo "info: PID 1 killed what was left in $2" ;;
    esac
    return 1
}
# freeze_x11_app: launches the X11 app and freezes it, the shell held (its sweep thaws a Freeze it did not ask for).
# Sets inst, cgroup, main (its app-run) and the files of its X server, xdir and xsock.
freeze_x11_app() {
    local out muid n=0
    out="$(launch "$x11_sleeper" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch: $inst" || { bad "Launch of $x11_sleeper: $out"; return 1; }
    wait_sig "\"member\":\"AppStarted\".*$x11_sleeper" 30 "AppStarted of the X11 app" || { kill_app "$inst" >/dev/null; return 1; }
    # RUY-2311: what systemd starts at the end of a unit starts in its cgroup, and hangs in a frozen one.
    out="$(systemctl --user -M "$user@.host" show -p ExecStop -p ExecStopPost "$inst" </dev/null 2>&1 | grep .)"
    [ -z "$out" ] && ok "systemd starts nothing in its unit at the end" || bad "its unit has a process for its end: $out"
    cgroup="$(systemctl --user -M "$user@.host" show -p ControlGroup --value "$inst" </dev/null 2>&1 | cat)"
    main="$(systemctl --user -M "$user@.host" show -p MainPID --value "$inst" </dev/null 2>&1 | cat)"
    muid="$(id -u "$user")"
    xdir="$run_user/$muid/ruya-x11/$x11_sleeper"
    xsock="$x11_sockets/X$(tr -d ' \n' < "$xdir/display" 2>/dev/null)"
    [ -S "$xsock" ] && ok "its X server has $xsock" || bad "no X socket of its X server ($xsock)"
    held_shell=yes
    systemctl kill -s STOP ruya-compositor@tty1 || bad "cannot hold the shell: its sweep may thaw the app"
    out="$(freeze_app "$inst")"
    [ "$out" = 's "ok"' ] && ok "Freeze answered ok" || bad "Freeze: $out"
    assert_fstate "$user" "$inst" frozen "its unit is frozen" "${1:-before the Kill}"
}
# end_frozen_x11 <since>: Session1.Kill of the app of freeze_x11_app, its end, and what its X server leaves: nothing, by
# the time AppExited says that it has ended (ruya-session's sweep runs x11-cleanup before it tells anybody).
end_frozen_x11() {
    local out
    out="$(kill_app "$inst")"
    [ "$out" = 's "ok"' ] && ok "Kill answered ok" || bad "Kill: $out"
    wait_sig "\"member\":\"AppExited\".*$inst" 10 "AppExited of the frozen app after Kill"
    [ -e "$xdir" ] || [ -e "$xsock" ] && bad "its X server left $(ls -d "$xdir" "$xsock" 2>/dev/null | tr '\n' ' ')" \
        || ok "nothing of its X server is left"
    release_shell
    judge_manager "$user" "$cgroup" || return 1
    judge_killed_end "$work/signals.log" "$inst"
    wait_unit_gone "$user" "$inst" 10
}
# kill_frozen_x11 (RUY-2300; $pid must be signed in, the signal monitor running): Session1.Kill of a frozen X11 app.
kill_frozen_x11() {
    local inst cgroup main xdir xsock tk
    freeze_x11_app || return 1
    tk="$(date +%s)"
    end_frozen_x11 || return 1
    journalctl -u ruya-session -b --no-pager -o cat --since "@$tk" 2>/dev/null | grep -a -F "before the kill" | grep -a -q -F "thawed $inst" \
        && ok "the journal says it was thawed before the kill" || bad "no 'thawed $inst ... (before the kill)' line"
}
# die_frozen_x11 (RUY-2311; as kill_frozen_x11): the main process of a frozen X11 app is killed by hand, as the kernel's
# memory killer would. Nobody thaws the unit first, and the profile's manager must go on answering; the app can then
# still be ended.
die_frozen_x11() {
    local inst cgroup main xdir xsock
    freeze_x11_app "before its process is killed" || return 1
    [ "${main:-0}" -gt 1 ] 2>/dev/null && kill -KILL "$main" && ok "its main process $main is killed by hand" \
        || { bad "no main process of $inst to kill: '$main'"; end_frozen_x11; return 1; }
    sleep 2
    judge_manager "$user" "$cgroup" || { release_shell; return 1; }
    end_frozen_x11
}
# --- kill_frozen_x11 end
# --- stop_save begin (test-vm-checks.sh sources these lines; `stop-save`, RUY-2491)
# save_dir <app>: the app's data folder of $user, where its test game writes "started" and "saved".
save_dir() { echo "$(getent passwd "$user" | cut -d: -f6)/.var/app/$1/data"; }
# app_proxies <app>: "<pid> ignores" or "<pid> ends" (on SIGTERM: signal 15, so bit 14 of SigIgn) for each bus proxy in the scopes of
# the app, once it is the real one (its shell has exec'd it).
app_proxies() {
    local muid pid ign
    muid="$(id -u "$user")"
    for pid in $(cat "$cgroups/user.slice/user-$muid.slice/user@$muid.service/app.slice/app-flatpak-$1-"*.scope/cgroup.procs 2>/dev/null); do
        [ "$(cat "$proc/$pid/comm" 2>/dev/null)" = xdg-dbus-proxy ] || continue
        ign="$(awk '$1 == "SigIgn:" { print $2 }' "$proc/$pid/status" 2>/dev/null)"
        [ -n "$ign" ] || continue
        [ "$(( (16#$ign >> 14) & 1 ))" = 1 ] && echo "$pid ignores" || echo "$pid ends"
    done
}
# judge_proxies <app> <what>: the app has a bus proxy, and each one ignores SIGTERM.
judge_proxies() {
    local got
    got="$(app_proxies "$1")"
    [ -n "$got" ] || { bad "$2: no bus proxy in its scopes"; return 1; }
    ! echo "$got" | grep -q "ends$" && ok "$2: its bus proxy ignores SIGTERM" \
        || { bad "$2: SIGTERM ends its bus proxy ($(echo "$got" | tr '\n' ' '))"; return 1; }
}
# left_of <app> <instance>: what is left of a run that has ended, nothing when all is gone: its unit, a scope of the app
# (a failed one too), a bus proxy in one, the folder of its X server.
left_of() {
    local state xdir
    state="$(unit_state "$user" "$2")"
    case "$state" in inactive|failed) ;; *) echo "its unit is $state" ;; esac
    systemctl --user -M "$user@.host" list-units --all --plain --no-legend "app-flatpak-$1-*.scope" </dev/null 2>&1 | awk '/scope/ { print $1, $3 }'
    app_proxies "$1" | sed 's/^/bus proxy /'
    xdir="$run_user/$(id -u "$user")/ruya-x11/$1"
    [ ! -e "$xdir" ] || echo "$xdir"
}
# The proxy ends a moment after its sandbox, and its scope with it.
nothing_left() { [ -z "$(left_of "$1" "$2")" ]; }
# start_game <app>: launches the test game and waits until it says that it is up and connected. Sets $inst.
start_game() {
    local out data
    data="$(save_dir "$1")"
    rm -f "$data/saved" "$data/started"
    : > "$work/signals.log"
    out="$(launch "$1" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] || { bad "Launch of $1: $out"; return 1; }
    wait_for 30 test -s "$data/started" || { bad "$1 did not start its game within 30 s"; kill_app "$inst" >/dev/null; return 1; }
}
# freeze_game: freezes $inst with the shell held (its sweep thaws a Freeze it did not ask for).
freeze_game() {
    held_shell=yes
    systemctl kill -s STOP ruya-compositor@tty1
    [ "$(freeze_app "$inst")" = 's "ok"' ] && [ "$(fstate "$user" "$inst")" = frozen ] || { bad "$inst could not be frozen"; return 1; }
}
# stop_saves <what> <app> <times> [frozen]: starts the game and stops it <times> times (frozen before the Stop); PASS when
# it wrote its save each time and nothing was left of any run.
stop_saves() {
    local i kept=0 left="" one
    for i in $(seq "$3"); do
        start_game "$2" || return 1
        [ "$i" != 1 ] || judge_proxies "$2" "$1"
        [ "${4:-}" != frozen ] || freeze_game || { release_shell; kill_app "$inst" >/dev/null; return 1; }
        one="$(stop_app "$inst")"
        release_shell
        [ "$one" = 's "ok"' ] || { bad "$1: Stop answered ${one:-nothing}"; kill_app "$inst" >/dev/null; return 1; }
        wait_for 20 run_ended "$inst"
        [ "$(cat "$(save_dir "$2")/saved" 2>/dev/null)" = saved ] && kept=$((kept + 1))
        wait_for 5 nothing_left "$2" "$inst"
        one="$(left_of "$2" "$inst" | tr '\n' ';')"
        [ -z "$one" ] || left="$left run $i: $one"
    done
    [ "$kept" = "$3" ] && ok "$1: the save was kept $kept of $3 times" || bad "$1: the save was kept only $kept of $3 times"
    [ -z "$left" ] && ok "$1: nothing of its runs was left" || bad "$1: left after the end:$left"
}
run_ended() { grep -F '"member":"AppExited"' "$work/signals.log" | grep -q -F "\"$1\""; }
exited_killed() { grep -F '"member":"AppExited"' "$work/signals.log" | grep -F "\"$1\"" | grep -q '"killed"'; }
# stop_stubborn <what> <least s> <most s> [kill]: Stops the game that ignores SIGTERM. 3 s later it must still run (its bus
# is there: without it libdbus would have ended it); it ends "killed" between <least> and <most> s after the Stop, or
# after the Kill sent then, and nothing is left.
stop_stubborn() {
    local t0 secs="" left out
    start_game "$bus_stubborn" || return 1
    out="$(stop_app "$inst")"
    [ "$out" = 's "ok"' ] || { bad "$1: Stop answered ${out:-nothing}"; kill_app "$inst" >/dev/null; return 1; }
    t0="$(date +%s)"
    sleep 3
    [ -n "$(app_proxies "$bus_stubborn")" ] && pgrep -u "$user" -f "vm-stop-save-client.py stubborn" >/dev/null \
        && ok "$1: 3 s after the Stop it runs on, with its bus" || bad "$1: it ended on the Stop, or lost its bus"
    if [ "${4:-}" = kill ]; then
        t0="$(date +%s)"
        out="$(kill_app "$inst")"
        [ "$out" = 's "ok"' ] || bad "$1: Kill answered ${out:-nothing}"
    fi
    wait_for 45 exited_killed "$inst" && secs="$(( $(date +%s) - t0 ))"
    judge_secs "$1: AppExited killed" "$secs" "$2" "$3"
    wait_for 5 nothing_left "$bus_stubborn" "$inst"
    left="$(left_of "$bus_stubborn" "$inst" | tr '\n' ';')"
    [ -z "$left" ] && ok "$1: nothing of it was left" || bad "$1: left after the end: $left"
}
# portal_proxy <flags> <what>: the running $bus_saver starts a second sandbox through the Flatpak portal (Spawn with <flags>:
# 1 is a cleared environment), over its own session bus. Says whether that sandbox's proxy ignores SIGTERM.
portal_proxy() {
    local before out new apid addr
    before="$(app_proxies "$bus_saver")"
    apid="$(FP_PROC="$proc" fp_app_pid "$(fp_instance_dir "$run_user/$(id -u "$user")" "$bus_saver")")"
    addr="$(tr '\0' '\n' < "$proc/${apid:-0}/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=unix:path=\([^,;]*\).*/\1/p' | head -1)"
    [ -n "$addr" ] || { bad "portal, $2: no session bus of the running game"; return 1; }
    out="$(runuser -u "$user" -- python3 -I "$save_helpers/vm-platform-probe.py" spawn "$proc/$apid/root$addr" "$1" sleep 60 2>&1)"
    case "$out" in "spawn "[0-9]*) ;; *) bad "portal, $2: Spawn answered '$out'"; return 1 ;; esac
    wait_for 10 more_proxies "$(echo "$before" | grep -c .)"
    new="$(app_proxies "$bus_saver" | grep -vxF "${before:--}")"
    case "$new" in
        "") echo "RESULT: portal, $2: the second sandbox has no bus proxy of its own" ;;
        *ends*) echo "RESULT: portal, $2: SIGTERM ends the second sandbox's proxy: the variable does not arrive there" ;;
        *) echo "RESULT: portal, $2: the second sandbox's proxy ignores SIGTERM" ;;
    esac
}
more_proxies() { [ "$(app_proxies "$bus_saver" | grep -c .)" -gt "$1" ]; }
# --- stop_save end
# build_save_repo: the runtime with python3 and libdbus, and the three games on it.
build_save_repo() {
    local rt="$save_rt" spec id mode sockets
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    rt_init "$work" && rt_add_program /usr/bin/sleep && rt_add_library /usr/lib64/libdbus-1.so.3 && rt_add_python && rt_export || return 1
    for spec in "$bus_saver bus" "$x11_saver x11" "$bus_stubborn stubborn"; do
        id="${spec% *}"; mode="${spec#* }"
        mkdir -p "$work/$id/files/bin" "$work/$id/files/share" "$work/$id/var"
        cp "$here/vm-stop-save-client.py" "$here/vm-x11-client.py" "$work/$id/files/share/" || return 1
        printf '#!/bin/sh\nexec /usr/bin/python3 -I /app/share/vm-stop-save-client.py %s\n' "$mode" > "$work/$id/files/bin/run"
        chmod 755 "$work/$id/files/bin/run"
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$id" "$rt" "$rt" > "$work/$id/metadata"
        sockets=(); [ "$mode" != x11 ] || sockets=(--socket=x11)
        flatpak build-finish --command=run "${sockets[@]}" "$work/$id" >/dev/null 2>&1 || return 1
        flatpak build-export "$work/repo" "$work/$id" stable >/dev/null 2>&1 || return 1
    done
}
# restart_adopting <instance> (ADR-052, RUY-1838): restarts ruya-session while the frozen run is there, waits (60 s)
# until the new one lists it, and judges that it adopted the run as it was: listed frozen, its unit frozen still.
restart_adopting() {
    local n=0 t_restart
    t_restart="$(date +%s)"
    systemctl restart ruya-session && ok "ruya-session restarted" || { bad "restart of ruya-session failed"; return 1; }
    until running 2>/dev/null | grep -q -F "\"$1\"" || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    echo "    ListRunning answered with it after $n s"
    journalctl -u ruya-session -b --no-pager -o cat --since "@$t_restart" 2>/dev/null | grep -a -q -F "adopted $1" \
        && ok "the journal says the new ruya-session adopted $1" || bad "no 'adopted $1' line since the restart"
    running | judge_adopted_frozen "$1" "$(fstate "$user" "$1")"
}

build_repo() {
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    # The runtime's /usr: bash as sh and bash, sleep, and the libraries they load.
    rt_init "$work" && rt_add_program /usr/bin/bash /usr/bin/sleep || return 1
    # The Wayland test app (below) runs the image's own Qt: its shell binary, Qt's plugins and QML modules,
    # copied in with the libraries they load (RUY-1515: a fixture carries its own Qt).
    if [ -f /root/vm-key-client.qml ]; then
        rt_add_program /usr/bin/ruya-shell && rt_add_tree /usr/lib64/qt6/plugins /usr/lib64/qt6/qml || return 1
    fi
    rt_export || return 1
    # The sleeper burns a little CPU before it sleeps (RUY-23): the run's scope then has CPU to
    # read, which proves CPUUsageNSec works on a user scope (the journal's "scope gone, cpu N ms").
    # The stubborn app (RUY-736) ignores SIGTERM, and so does the child it forks (an ignored signal stays
    # ignored across fork and exec): a game that does not close. The saver (RUY-888) is a game that
    # saves at quit: it says it is up, and its SIGTERM trap writes "saved" and exits 0.
    for spec in "$sleeper|i=0; while [ \$i -lt 50000 ]; do i=\$((i + 1)); done; exec sleep 3000" \
                "$crasher|sleep 1; exit 3" \
                "$stubborn|trap '' TERM; sleep 3005 & exec sleep 3006" \
                "$saver|trap 'echo saved > \"\$XDG_DATA_HOME/saved\"; exit 0' TERM; echo up > \"\$XDG_DATA_HOME/started\"; sleep 3007 & wait" \
                "$x11_sleeper|exec sleep 3011" \
                "$image_app|echo ran > \"\$XDG_DATA_HOME/duplicate-id-ran\"; exec sleep 3010"; do
        id="${spec%%|*}"; body="${spec#*|}"
        mkdir -p "$work/$id/files/bin" "$work/$id/var"
        printf '#!/bin/sh\n%s\n' "$body" > "$work/$id/files/bin/run"; chmod 755 "$work/$id/files/bin/run"
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$id" "$rt" "$rt" > "$work/$id/metadata"
        sockets=(); [ "$id" = "$x11_sleeper" ] && sockets=(--socket=x11)
        flatpak build-finish --command=run "${sockets[@]}" "$work/$id" >/dev/null 2>&1 || return 1
        flatpak build-export "$work/repo" "$work/$id" stable >/dev/null 2>&1 || return 1
    done
    # The Wayland test app (T-164): the key-logging test client (vm-key-client.qml, next to this
    # script) run by the image's own Qt, copied into the test runtime above. --socket=wayland is what
    # forwards the profile's socket into the sandbox. It prints what it sees of the display first: the socket must be there, the directory of all sockets not.
    if [ -f /root/vm-key-client.qml ]; then
        id="$wclient"
        mkdir -p "$work/$id/files/bin" "$work/$id/files/share" "$work/$id/var"
        cp /root/vm-key-client.qml "$work/$id/files/share/key-client.qml" || return 1
        cat > "$work/$id/files/bin/run" <<'EOF'
#!/bin/sh
sock=no; [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ] && sock=yes
dir=no; [ -e /run/ruya-wayland ] && dir=yes
echo "test-wayland-client: uid=$UID WAYLAND_DISPLAY=$WAYLAND_DISPLAY socket=$sock socket-dir-visible=$dir"
export QT_QPA_PLATFORM=wayland QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1
export QT_PLUGIN_PATH=/usr/lib64/qt6/plugins QML_IMPORT_PATH=/usr/lib64/qt6/qml
exec /usr/bin/ruya-shell --load /app/share/key-client.qml
EOF
        chmod 755 "$work/$id/files/bin/run"
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$id" "$rt" "$rt" > "$work/$id/metadata"
        flatpak build-finish --command=run --socket=wayland "$work/$id" >/dev/null 2>&1 || return 1
        flatpak build-export "$work/repo" "$work/$id" stable >/dev/null 2>&1 || return 1
    fi
}

# Can `$1` (a user) connect to the socket `$2`? Prints "connected" or the error.
probe_connect() {
    runuser -u "$1" -- python3 -I -c 'import socket, sys
s = socket.socket(socket.AF_UNIX)
try:
    s.connect(sys.argv[1]); print("connected")
except OSError as e:
    print(type(e).__name__, e)' "$2" 2>&1 | tail -1
}
# The shell's journal since the unix second $1.
shell_log_since() { journalctl -b _UID="$uid" --since "@$1" --no-pager -o cat 2>/dev/null; }
# Waits for an extended-regex line $1 in the shell's journal since $2, up to $3 seconds; $4 is an optional label.
wait_shell() {
    n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        shell_log_since "$2" | grep -a -E -q "$1" && { wait_report ok "${4:-shell journal: $1}" "$n" "$3"; return 0; }
        sleep 1; n=$((n + 1))
    done
    wait_report bad "${4:-shell journal: $1}" "$n" "$3"
    return 1
}
# last_profile (`duplicate-id` and profile_and_test_apps): sets $pid and $user to the last profile; exits when there is none.
last_profile() {
    pid="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tail -1 | tr -d '"')"
    [ -n "$pid" ] && ok "profile $pid" || { bad "no profile: run 'check' on an empty store first"; exit 1; }
    user="ruya-$pid"
}
# profile_and_test_apps (`kill`, `shutdown`, `sleep`): sets $pid and $user to the last profile and installs
# the command-line test apps when the saver (the last of them) is missing; exits when either fails.
profile_and_test_apps() {
    last_profile
    if ! flatpak info --system "$saver" >/dev/null 2>&1; then
        build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
        flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
        flatpak install --system -y --noninteractive --or-update "$remote" "$rt" "$sleeper" "$crasher" "$stubborn" "$saver" >"${CHECK_TMP:-/tmp}/ruya-flatpak-install.log" 2>&1 \
            && ok "test apps installed" || { tail -n 5 "${CHECK_TMP:-/tmp}/ruya-flatpak-install.log"; bad "flatpak install of the test apps failed"; exit 1; }
    fi
}
# --- work_probe begin (test-vm-checks.sh sources these lines)
# wait_work <label> <regex> <seconds>: waits for a line of the shell's work probe ($work/work.log) after line $work_mark that
# matches, and moves the mark to it: what is waited for next must come later.
wait_work() {
    local n=0 at
    while :; do
        at="$(tail -n +"$((work_mark + 1))" "$work/work.log" | grep -a -n -E "work-probe: .*$2" | head -1 | cut -d: -f1)"
        [ -n "$at" ] && break
        # vmt-wait: RUY-2050 a counted poll
        [ "$n" -ge "$3" ] && { bad "$1: not within $3 s; the shell's last word: $(grep -a "work-probe: " "$work/work.log" | tail -1)"; return 1; }
        sleep 1; n=$((n + 1))
    done
    work_mark=$((work_mark + at))
    ok "$1"
}
# lost_and_back <unit> <regex while it is away> <regex once it is back>
lost_and_back() {
    work_mark="$(wc -l < "$work/work.log")"
    systemctl stop "$1" || bad "systemctl stop $1"
    wait_work "$1 is away: the shell says that it does not know" "$2" 20
    systemctl start "$1" || bad "systemctl start $1"
    wait_work "$1 is back: the shell knows again, and what it says is right" "$3" 60
}
# --- work_probe end
# --- sleep_stage begin (test-vm-checks.sh sources these lines)
# stage_sleep <cgroup dir> <yes|no> (ADR-051): lets the VM suspend and makes systemd-suspend.service run a
# stub instead of systemd-sleep. The stub logs what systemd-sleep would find of the app in <cgroup dir>
# (its own cgroup.freeze and cgroup.events' frozen) and whether it froze the user sessions: with <yes> the
# unit gets SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true (over the NVIDIA package's false, a later drop-in),
# and the stub does what systemd-sleep then does, freezing user.slice around the sleep and thawing it after.
stage_sleep() {
    staged_sleep=yes
    if [ -f "$vm_sleep_conf" ]; then mv -f "$vm_sleep_conf" "$vm_sleep_saved" || return 1; fi
    cat > "$sleep_stub" <<'EOF' || return 1
#!/bin/sh
# vm-session-check.sh sleep: systemd-sleep's place, without the suspend.
cg="$1"
users=running
if [ "${SYSTEMD_SLEEP_FREEZE_USER_SESSIONS:-}" = true ]; then
    systemctl freeze user.slice && users=frozen
fi
echo "ruya-sleep-check: stub freeze=$(cat "$cg/cgroup.freeze" 2>&1) frozen=$(sed -n 's/^frozen //p' "$cg/cgroup.events" 2>&1) users=$users"
[ "$users" = frozen ] && systemctl thaw user.slice
exit 0
EOF
    mkdir -p "$(dirname "$sleep_dropin")" || return 1
    printf '[Service]\nExecStart=\nExecStart=/usr/bin/sh %s %s\n' "$sleep_stub" "$1" > "$sleep_dropin" || return 1
    if [ "$2" = yes ]; then printf 'Environment=SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true\n' >> "$sleep_dropin"; fi
    systemctl daemon-reload
}
# judge_sleep <label> <instance> <running|frozen>: reads the journal of one sleep (-o cat) on stdin. PASS
# when ruya-session froze the instance for the sleep before the stub ran, the stub found the app's cgroup
# frozen by its own cgroup.freeze, the user sessions as expected, and the wake came after the stub.
judge_sleep() {
    local log froze stub woke line
    log="$(cat)"
    froze="$(printf '%s\n' "$log" | grep -a -n -F "ruya-session: froze $2 (sleep)" | head -1 | cut -d: -f1)"
    stub="$(printf '%s\n' "$log" | grep -a -n "ruya-sleep-check: stub " | head -1 | cut -d: -f1)"
    woke="$(printf '%s\n' "$log" | grep -a -n "ruya-session: the system woke up" | head -1 | cut -d: -f1)"
    [ -n "$froze" ] || { bad "$1: no 'froze $2 (sleep)' line"; return 1; }
    [ -n "$stub" ] || { bad "$1: systemd-suspend.service's stub never ran"; return 1; }
    [ "$froze" -lt "$stub" ] && ok "$1: ruya-session froze the app before the sleep began" || bad "$1: the app was frozen only after the sleep began"
    line="$(printf '%s\n' "$log" | sed -n "${stub}p")"
    echo "    $line"
    case "$line" in
        *"stub freeze=1 frozen=1 users=$3") ok "$1: the sleep found the app frozen by its own cgroup.freeze (user sessions $3)";;
        *) bad "$1: the sleep did not find the app frozen with user sessions $3: $line";;
    esac
    [ -n "$woke" ] && [ "$woke" -gt "$stub" ] && ok "$1: ruya-session saw the wake" || bad "$1: no 'the system woke up' line after the stub"
}
# --- sleep_stage end

# --- dup_listed begin (test-vm-checks.sh sources these lines)
# dup_listed <app id> <title>: a Library1 ListItems reply (busctl --json=short) on stdin, judged for an id that two
# installations hold (the image's and /var's, RUY-1644). Prints PASS when exactly one record holds flatpak:<app id>
# (as its id or as an installation's), that record has exactly one installation and its title is <title>, the image
# copy's name; FAIL: <why> otherwise.
dup_listed() {
    python3 -I -c '
import json, sys
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = (json.load(sys.stdin).get("data") or ["", []])[1]
except ValueError:
    recs = None
want = "flatpak:" + sys.argv[1]
why = []
if recs is None:
    why.append("no ListItems reply")
else:
    held = []
    for r in recs:
        installs = [{k: val(x) for k, x in i.items()} for i in (val(r.get("installations")) or [])]
        if val(r.get("id")) == want or any(i.get("id") == want for i in installs):
            held.append((r, installs))
    if len(held) != 1:
        why.append("%d records hold %s" % (len(held), want))
    else:
        rec, installs = held[0]
        if len(installs) != 1:
            why.append("%s holds %d installations, want 1" % (want, len(installs)))
        if val(rec.get("title")) != sys.argv[2]:
            why.append("%s is titled %r, the image copy is %r" % (want, val(rec.get("title")), sys.argv[2]))
print("FAIL: " + "; ".join(why) if why else "PASS")
' "$1" "$2"
}
# --- dup_listed end

case "${1:-check}" in
security)
    echo "unit hardening: scripts/vm-security-check.sh (one place, with a baseline)"
    ls -Zd /var/lib/ruya-session /var/lib/ruya-session/usage 2>&1
    ;;
steam-pause)
    echo "--- Steam with a game, paused through the Guide key (RUY-1054, ADR-042)"
    active="$(as_shell busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile | sed -n 's/^s "\(.*\)"/\1/p')"
    [ -n "$active" ] || { echo "STEAM PAUSE CHECK NOT RUN: nobody is signed in"; exit 2; }
    user="ruya-$active"
    pair="$(running | steam_pair)"
    [ "$pair" != none ] || { echo "STEAM PAUSE CHECK NOT RUN: no Steam instance with a game child is running for $active"; exit 2; }
    steam_inst="${pair%%|*}"; rest="${pair#*|}"; game_inst="${rest%%|*}"; appid="${rest#*|}"
    for f in vm-inject-key.py vm_walk.py vm_uinput_trust.py vm_console_state.py; do
        [ -f "$here/$f" ] || { echo "STEAM PAUSE CHECK NOT RUN: $here/$f is missing"; exit 2; }
    done
    python3 "$here/vm_console_state.py" save "${CHECK_TMP:-/tmp}/ruya-found.json" || { echo "STEAM PAUSE CHECK NOT RUN: the console's state cannot be read"; exit 2; }
    found_state="${CHECK_TMP:-/tmp}/ruya-found.json"
    echo "info: $user, Steam $steam_inst, game steam:$appid ($game_inst)"
    # The cgroup freezer state of one unit of the user's manager (the cgroup.events line "frozen <0|1>").
    cg_frozen() {
        local cg
        cg="$(systemctl --user -M "$user@.host" show -p ControlGroup --value "$1" </dev/null 2>&1 | cat)"
        awk '$1 == "frozen" { print $2 }' "/sys/fs/cgroup$cg/cgroup.events" 2>/dev/null
    }
    # Steam's active Flatpak scopes: the product's own probe (ADR-041 point 2, `ruya-session
    # steam-probe`) says which one is the game's; every other one is Steam's own.
    game_scopes=""; own_scopes=""
    for sc in $(systemctl --user -M "$user@.host" list-units --state=active --plain --no-legend --full 'app-flatpak-com.valvesoftware.Steam-*.scope' </dev/null 2>&1 | awk '{print $1}'); do
        verdict="$(steam_scope_game "$user" "$sc")"
        case "$verdict" in
            "$appid") game_scopes="$game_scopes $sc" ;;
            '?') echo "STEAM PAUSE CHECK NOT RUN: the probe of $sc stayed undecided"; exit 2 ;;
            *) own_scopes="$own_scopes $sc" ;;
        esac
    done
    [ -n "$game_scopes" ] || { echo "STEAM PAUSE CHECK NOT RUN: the probe names no scope of game $appid"; exit 2; }
    echo "info: game scopes:$game_scopes; Steam's own:${own_scopes:- none}"
    clog="$(getent passwd "$user" | cut -d: -f6)/.var/app/com.valvesoftware.Steam/.local/share/Steam/logs/connection_log.txt"
    before="$(wc -l < "$clog" 2>/dev/null || echo 0)"
    # RUY-1250: Steam and its game idle; their scopes are followed over the one connection.
    quiet_window "$user" "30 s with Steam and its game idle"
    guide_at="$(date +%s.%N)"
    python3 "$here/vm-inject-key.py" guide
    sleep 3
    for sc in $game_scopes; do [ "$(cg_frozen "$sc")" = 1 ] && ok "the game's scope $sc is frozen" || bad "the game's scope $sc is not frozen"; done
    for sc in $own_scopes; do [ "$(cg_frozen "$sc")" = 0 ] && ok "Steam's scope $sc runs" || bad "Steam's scope $sc is frozen"; done
    [ "$(cg_frozen "$steam_inst")" = 0 ] && ok "the Steam unit runs" || bad "the Steam unit is frozen"
    echo "info: the pause holds for ${STEAM_PAUSE_SECS:-120} s"
    sleep "${STEAM_PAUSE_SECS:-120}"
    for sc in $game_scopes; do [ "$(cg_frozen "$sc")" = 1 ] && ok "the game's scope is still frozen" || bad "the game's scope thawed during the pause"; done
    [ "$(cg_frozen "$steam_inst")" = 0 ] && ok "the Steam unit still runs" || bad "the Steam unit froze during the pause"
    new="$(tail -n +"$((before + 1))" "$clog" 2>/dev/null)"
    echo "info: connection_log since the pause began:"; echo "$new" | sed 's/^/    /'
    if [ -f "$clog" ]; then
        echo "$new" | grep -qiE 'disconnect|logged off|connection (lost|failed)' && bad "Steam lost its connection during the pause" || ok "Steam's connection_log shows no disconnect during the pause"
    else
        echo "info: no connection_log at $clog (not checked)"
    fi
    python3 "$here/vm-inject-key.py" --since "$guide_at" 'return@quickMenuItem_app:.*' || { bad "Resume was not pressed"; exit 1; }
    sleep 3
    for sc in $game_scopes $own_scopes; do [ "$(cg_frozen "$sc")" = 0 ] && ok "after Resume $sc runs" || bad "after Resume $sc is frozen"; done
    [ "$(cg_frozen "$steam_inst")" = 0 ] && ok "after Resume the Steam unit runs" || bad "after Resume the Steam unit is frozen"
    ;;
restart)
    echo "--- a profile and the test apps"
    pid="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tail -1 | tr -d '"')"
    [ -n "$pid" ] && ok "profile $pid" || { bad "no profile: run 'check' on an empty store first"; exit 1; }
    user="ruya-$pid"
    # RUY-1852: this mode is about a running app that a restart must not touch: the app of a profile that is not signed
    # in is frozen as it starts (RUY-568, before it has exec'd), so $pid is signed in first. (RUY-1551: the frozen
    # run's Stop and its kill from outside are covered by `frozen-kill` and `frozen-adopt`.)
    ensure_signed_in || exit 1
    if ! flatpak info --system "$sleeper" >/dev/null 2>&1; then
        build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
        flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
        flatpak install --system -y --noninteractive "$remote" "$rt" "$sleeper" "$crasher" >"${CHECK_TMP:-/tmp}/ruya-flatpak-install.log" 2>&1             && ok "test apps installed" || { tail -n 5 "${CHECK_TMP:-/tmp}/ruya-flatpak-install.log"; bad "flatpak install of the test apps failed"; exit 1; }
    fi
    mkdir -p "$work"
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    pkill -u "$user" -f "sleep 3000" 2>/dev/null
    start_monitor

    echo "--- Launch, then restart ruya-session while the app runs"
    out="$(launch "$sleeper" "$pid")"; echo "$out"
    inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch answered ok ($inst)" || { bad "Launch: $out"; exit 1; }
    wait_sig "\"member\":\"AppStarted\".*$sleeper" 30 && ok "AppStarted arrived" || bad "no AppStarted within 30 s"
    app_process "$user"
    kill "$mon" 2>/dev/null
    t_restart="$(date +%s)"
    systemctl restart ruya-session && ok "ruya-session restarted" || bad "restart failed"
    n=0
    until running >/dev/null 2>&1 || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    run="$(running)"; echo "$run"
    echo "$run" | grep -q "$inst" && echo "$run" | grep -q '"running"'         && ok "ListRunning still lists it as running (name back after about $n s)" || bad "ListRunning after the restart: $run"
    echo "$run" | grep -q "\"$pid\"" && ok "ListRunning names the profile $pid" || bad "profile missing after the restart"
    echo "$run" | grep -q "\"$sleeper\"" && ok "ListRunning names the app" || bad "app id missing after the restart"
    keys="$(printf '%s' "$run" | running_item "$inst")"
    [ "$keys" = "flatpak:$sleeper|" ] && ok "ListRunning gives it item flatpak:$sleeper and parent \"\" (RUY-1051)" || bad "item and parent of $inst: $keys"
    pgrep -u "$user" -f "sleep 3000" >/dev/null && ok "the app was not touched by the restart" || bad "the app died with the restart"
    journalctl -u ruya-session -b --no-pager | grep -a "adopted $inst" | tail -1
    journalctl -u ruya-session -b --no-pager | grep -a -q "adopted $inst" && ok "the journal says it was adopted" || bad "no 'adopted' line in the journal"
    # RUY-1495: the adoption reads the unit's StatusText and attaches the scope it names (a line since the restart).
    run_id="$(systemctl --user -M "$user@.host" show -p StatusText --value "$inst" </dev/null 2>&1 | cat | sed -n 's/^instance=//p')"
    n=0
    until journalctl -u ruya-session -b --since "@$t_restart" --no-pager -o cat 2>/dev/null | grep -a -q -F "$inst: attached " \
        || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    att="$(journalctl -u ruya-session -b --since "@$t_restart" --no-pager -o cat 2>/dev/null \
        | exact_attach "$inst" "app-flatpak-$sleeper_unit-$run_id.scope")"
    case "$att" in
        problem:*) bad "the adopted run's attach (RUY-1495): ${att#problem: }" ;;
        *) ok "the adopted run attached app-flatpak-$sleeper-$run_id, the scope its StatusText names ($att)" ;;
    esac
    case "$(launch "$sleeper" "$pid")" in 'ss "already-running" ""') ok "a relaunch: already-running";; *) bad "relaunch after the restart";; esac
    # LaunchItem (RUY-1051): a Flatpak item is Launch; a Steam game (RUY-1067) needs Steam, which
    # the VM has not: "unknown-app".
    case "$(launch_item "flatpak:$sleeper" "$pid")" in 'ss "already-running" ""') ok "LaunchItem flatpak:$sleeper answers as Launch: already-running";; *) bad "LaunchItem of the running app";; esac
    case "$(launch_item "steam:70" "$pid")" in 'ss "unknown-app" ""') ok "LaunchItem steam:70 without Steam: unknown-app";; *) bad "LaunchItem steam:70 without Steam is not unknown-app";; esac
    case "$(launch_item "play:x" "$pid")" in 'ss "invalid" ""') ok "LaunchItem of an unknown prefix: invalid";; *) bad "LaunchItem play:x is not invalid";; esac

    start_monitor
    echo "--- Stop an adopted app"
    t0="$(date +%s)"
    case "$(stop_app "$inst")" in 's "ok"') ok "Stop answered ok";; *) bad "Stop after the restart";; esac
    wait_sig "\"member\":\"AppExited\".*$sleeper" 30         && ok "AppExited arrived after $(( $(date +%s) - t0 )) s" || bad "no AppExited within 30 s"
    grep -E "\"member\":\"AppExited\".*$sleeper" "$work/signals.log" | head -1
    grep -E "\"member\":\"AppExited\".*$sleeper" "$work/signals.log" | grep -q '"quit"' && ok "reason quit" || bad "reason is not quit"
    gone "sleep 3000" && ok "the app's process is gone" || bad "the app is still running after Stop"
    running | grep -q "$inst" && bad "ListRunning still lists it" || ok "ListRunning is empty again"
    out="$(launch "$sleeper" "$pid")"; inst2="$(echo "$out" | unit_of)"
    [ -n "$inst2" ] && ok "a new Launch works again ($inst2)" || bad "Launch after the stop: $out"
    if [ -n "$inst2" ]; then
        stop_app "$inst2" >/dev/null
        wait_unit_gone "$user" "$inst2" 30
    fi
    out="$(launch_item "flatpak:$sleeper" "$pid")"; inst_item="$(echo "$out" | unit_of)"
    [ -n "$inst_item" ] && ok "LaunchItem flatpak:$sleeper launches as Launch does ($inst_item)" || {
        bad "LaunchItem after the stop: $out"
        # RUY-1551: what still held the app (an "already-running" here was a lead-71 flake).
        running | sed 's/^/    ListRunning: /'
        journalctl -u ruya-session -b --no-pager -o cat -n 15 2>/dev/null | sed 's/^/    /'
    }
    # A failed LaunchItem has no unit: nothing to stop or wait for (its FAIL above says why; "Failed to mangle name" hid it).
    if [ -n "$inst_item" ]; then
        stop_app "$inst_item" >/dev/null
        wait_unit_gone "$user" "$inst_item" 30
    fi

    echo "--- Stop, then Launch at once (T-340): no already-running, no taken unit name"
    out="$(launch "$sleeper" "$pid")"; inst4="$(echo "$out" | unit_of)"
    [ -n "$inst4" ] && ok "Launch answered ok ($inst4)" || bad "Launch before the quick relaunch: $out"
    sleep 3
    # RUY-1551: a launch that failed has no unit: nothing to stop (an empty name is "invalid").
    [ -n "$inst4" ] && stop_app "$inst4" >/dev/null
    out="$(launch "$sleeper" "$pid")"; echo "$out"
    case "$out" in
    *already-running*) bad "a launch right after Stop answered already-running"
        running | sed 's/^/    ListRunning: /'
        journalctl -u ruya-session -b --no-pager -o cat -n 15 2>/dev/null | sed 's/^/    /';;
    *'s "ok"'*|*'ss "ok"'*) ok "a launch right after Stop worked: $(echo "$out" | unit_of)";;
    *) bad "a launch right after Stop: $out";;
    esac
    inst4="$(echo "$out" | unit_of)"
    sleep 3
    if [ -n "$inst4" ]; then
        stop_app "$inst4" >/dev/null
        wait_unit_gone "$user" "$inst4" 30
    fi

    echo "--- 20 quick stops at growing delays (RUY-2097)"
    quick_stops "$sleeper" "$pid"

    echo "--- an adopted app killed from outside (real exit status, T-340)"
    out="$(launch "$sleeper" "$pid")"; inst3="$(echo "$out" | unit_of)"
    sleep 3
    if pgrep -u "$user" -f "sleep 3000" >/dev/null; then ok "the app to be adopted runs"; else
        bad "the third launch did not stay up"
        echo "$out"; journalctl -M "$user@.host" --no-pager -n 25 2>&1 | cut -c1-220; journalctl -u ruya-session -b --no-pager -n 12 | cut -c1-220
    fi
    trestart="$(date +%s)"
    systemctl restart ruya-session; n=0
    until running >/dev/null 2>&1 || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    kill "$mon" 2>/dev/null
    start_monitor
    # While the adopted app runs, the service follows it over its connection to the user manager
    # and starts no `systemctl` for it (T-340; before it was one per unit every 2 s). The follower
    # runs `systemctl show` only while that connection is down, and says so in the journal ("no
    # connection to the manager of ..." / "lost a user manager, looking at its apps every 2 s",
    # follow.rs, systemd.rs). A 0.3 s `pgrep` loop for a short-lived `systemctl` could miss one;
    # the journal cannot (RUY-23). The app's Flatpak scope is followed over the same connection
    # (RUY-1250; `systemctl show` every 5 s, scope.rs WATCH_EVERY, only while it is down).
    sleep 6
    pgrep -u "$user" -f systemd-stdio-bridge >/dev/null && ok "the bridge to the manager of $user is running" || bad "no systemd-stdio-bridge of $user: the service has no connection to the manager"
    polled="$(journalctl -u ruya-session -b --no-pager -o cat --since "@$trestart" 2>/dev/null | grep -a -E "no connection to the manager|looking at its apps every 2 s" | tail -3)"
    [ -z "$polled" ] && ok "the follower never fell back to systemctl since the restart (journal)" || bad "the follower fell back to polling with systemctl: $polled"
    systemctl --user -M "$user@.host" kill --signal=SIGKILL --kill-whom=all "app-flatpak-$sleeper_glob-*.scope" </dev/null 2>&1 | cat
    wait_sig "\"member\":\"AppExited\".*$sleeper" 30 && ok "AppExited arrived for the adopted app that was killed" || bad "no AppExited for the killed adopted app"
    grep -E "\"member\":\"AppExited\".*$sleeper" "$work/signals.log" | head -1
    # The status comes from the manager's own signals now: a killed app is no clean `quit`.
    if grep -E "\"member\":\"AppExited\".*$sleeper" "$work/signals.log" | grep -q '"quit"'; then
        bad "the killed adopted app was reported as quit (the old poll's default); look at the exit code above"
    else
        ok "the killed adopted app was not reported as a clean quit"
    fi
    running | grep -q "$inst3" && bad "ListRunning still lists the killed app" || ok "the killed app is no longer listed"

    echo "--- unit security and the label of the state directory"
    echo "unit hardening: scripts/vm-security-check.sh (one place, with a baseline)"
    ls -Zd /var/lib/ruya-session /var/lib/ruya-session/usage 2>&1
    kill "$mon" 2>/dev/null
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work"
    journalctl -u ruya-session -b --no-pager -p warning | tail -5
    ;;
display)
    # T-164 (ADR-023): per-profile Wayland sockets. Needs a profile with no PIN or PIN 1234 (the
    # first one listed signs in; vm-goto.ps1 makes "Player One", admin, PIN 1234) and leaves the
    # profile's test window open for a VM screenshot; `display-clean` ends it.
    # Also copy vm-key-client.qml and vm-inject-key.py next to this script.
    for f in /root/vm-key-client.qml /root/vm-inject-key.py; do
        [ -f "$f" ] || { bad "$f is missing: copy it next to this script"; exit 1; }
    done
    dir=/run/ruya-wayland
    # T-358: the patched linux-dmabuf plugin is loaded (v4 with a GPU render node, v3 without one,
    # as in a VM on llvmpipe); the line is logged once when the compositor starts.
    dmabuf="$(journalctl -b --no-pager -o cat | grep -a -m1 "linux-dmabuf: zwp_linux_dmabuf_v1 version")"
    [ -n "$dmabuf" ] && ok "the compositor serves linux-dmabuf: $dmabuf" || bad "no linux-dmabuf line from the compositor (T-358 plugin not loaded)"
    ids="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"')"
    me="$(echo "$ids" | head -1)"
    [ -n "$me" ] && ok "profile $me signs in" || { bad "no profile: make one with vm-goto.ps1 home"; exit 1; }
    other="$(echo "$ids" | grep -v "^$me\$" | head -1)"
    created_other=0
    if [ -z "$other" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$me" 1234 2 name s "Check Other" role s standard "" >/dev/null
        other="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tr -d '"' | grep -v "^$me\$" | head -1)"
        created_other=1
    fi
    [ -n "$other" ] && ok "second profile $other (created by the check: $created_other)" || { bad "no second profile"; exit 1; }
    echo "$other $created_other" > /root/vm-display-other
    user="ruya-$me"; ouser="ruya-$other"
    muid="$(id -u "$user")"; ouid="$(id -u "$ouser")"
    sock="$dir/$user"; osock="$dir/$ouser"

    echo "--- the sockets"
    n=0; until [ -S "$sock" ] && [ -S "$osock" ] || [ "$n" -ge 30 ]; do sleep 1; n=$((n + 1)); done
    stat -c '%A %U:%G %n' "$dir" "$sock" "$osock" 2>&1
    getfacl -p "$sock" 2>&1 | grep -v '^#'
    [ "$(stat -c '%a %U' "$dir")" = "711 ruya-shell" ] && ok "$dir: 0711, owned by ruya-shell" || bad "$dir mode/owner: $(stat -c '%a %U' "$dir")"
    [ -S "$sock" ] && [ "$(stat -c %U "$sock")" = ruya-shell ] && ok "$sock is a socket of ruya-shell" || bad "no socket $sock"
    [ -S "$osock" ] && ok "$osock exists too (a socket per profile)" || bad "no socket $osock"
    acl="$(getfacl -p "$sock" 2>/dev/null | grep -v '^#' | grep -v '^$' | tr '\n' ' ')"
    [ "$acl" = "user::rw- user:$user:rw- group::--- mask::rw- other::--- " ] && ok "ACL: only $user (and the owner) may write it" || bad "ACL of $sock: $acl"
    if runuser -u "$ouser" -- ls "$dir" >/dev/null 2>&1; then bad "$ouser can list $dir"; else ok "$ouser cannot list $dir"; fi
    out="$(probe_connect "$user" "$sock")"; [ "$out" = connected ] && ok "$user connects to its own socket" || bad "$user -> own socket: $out"
    out="$(probe_connect "$ouser" "$sock")"; echo "$ouser -> $sock: $out"
    case "$out" in PermissionError*) ok "$ouser cannot connect to $user's socket (permission denied)";; *) bad "$ouser -> $sock: $out";; esac
    out="$(probe_connect nobody "$sock")"; case "$out" in PermissionError*) ok "nobody cannot connect either";; *) bad "nobody -> $sock: $out";; esac
    out="$(probe_connect "$user" "/run/user/$uid/ruya-0")"; case "$out" in PermissionError*) ok "$user cannot reach the shell's own socket ruya-0";; *) bad "$user -> ruya-0: $out";; esac

    echo "--- the Wayland test app"
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt"
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$wclient" >/dev/null 2>&1 \
        && ok "test app $wclient installed" || { bad "flatpak install of $wclient failed"; exit 1; }
    for u in "$user" "$ouser"; do systemctl --user -M "$u@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null; done
    start_monitor

    echo "--- nobody signed in: the profile's own client is refused"
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    sleep 2
    t0="$(date +%s)"
    out="$(launch "$wclient" "$me")"; inst0="$(echo "$out" | unit_of)"
    [ -n "$inst0" ] && ok "Launch as $me while locked: $inst0" || bad "Launch while locked: $out"
    # RUY-1852: ruya-session freezes the unit of a profile that is not signed in as it starts; the compositor refuses
    # (reason nobody-signed-in) only a client that connected before the freeze.
    refused_or_frozen "$inst0" "$t0" "refused (surface|window) of uid $muid .*nobody-signed-in" 40 "the client of $user (nobody is signed in)"
    shell_log_since "$t0" | grep -a "ruya-compositor: refused" | head -2
    shell_log_since "$t0" | grep -a -q "ruya-compositor: app .* uid $muid " && bad "a window of $user was shown while nobody was signed in" || ok "no window was shown"
    refused_client_ends "$inst0" "$t0" "the refused client"
    stop_app "$inst0" >/dev/null 2>&1
    journalctl -b _UID="$muid" --since "@$t0" --no-pager -o cat | grep -a "test-wayland-client:" | head -1

    echo "--- $me signed in: its window is in the app layer"
    out="$(sign_in "$me")"
    case "$out" in 'suu "ok"'*) ok "$me signed in";; *) bad "SwitchTo $me: $out"; exit 1;; esac
    sleep 3
    : > "$work/signals.log"
    t1="$(date +%s)"
    out="$(launch "$wclient" "$me")"; inst="$(echo "$out" | unit_of)"; echo "$inst" > /root/vm-display-instance
    [ -n "$inst" ] && ok "Launch as $me: $inst" || { bad "Launch: $out"; exit 1; }
    wait_shell "ruya-compositor: app .* uid $muid pid [0-9]+ profile $me" "$t1" 60 && ok "the window of $user is in the app layer" || bad "no window of $user within 60 s"
    shell_log_since "$t1" | grep -a -E "ruya-compositor: (app|refused|socket)" | head -3
    line="$(journalctl -b _UID="$muid" --since "@$t1" --no-pager -o cat | grep -a "test-wayland-client:" | head -1)"; echo "$line"
    echo "$line" | grep -q "WAYLAND_DISPLAY=wayland-0 socket=yes" && ok "inside the sandbox: WAYLAND_DISPLAY=wayland-0, the socket is there" || bad "sandbox display: $line"
    echo "$line" | grep -q "socket-dir-visible=no" && ok "the sandbox does not see $dir (no path to the other profiles' sockets)" || bad "the sandbox sees $dir"
    echo "$line" | grep -q "uid=$muid " && ok "the app runs as $user" || bad "app uid: $line"
    systemctl --user -M "$user@.host" show -p Environment "$inst" </dev/null 2>&1 | cat | tr ' ' '\n' | grep -E "WAYLAND_DISPLAY|SDL_VIDEODRIVER|PULSE_SERVER"

    echo "--- the profile's sound server (T-365, ADR-010)"
    pdir="/run/ruya-pulse/$user"; psock="$pdir/native"
    systemctl --user -M "$user@.host" show -p Environment "$inst" </dev/null 2>&1 | cat | grep -q "PULSE_SERVER=unix:$psock" \
        && ok "the app got PULSE_SERVER=unix:$psock" || bad "the app has no PULSE_SERVER for $psock"
    [ "$(systemctl --user -M ruya-shell@.host is-active "ruya-pulse@$user.service" </dev/null 2>&1 | cat)" = active ] \
        && ok "ruya-pulse@$user runs in ruya-shell's manager" || bad "ruya-pulse@$user is not active"
    [ "$(stat -c '%a %U' /run/ruya-pulse 2>&1)" = "711 ruya-shell" ] && ok "/run/ruya-pulse: 0711, owned by ruya-shell" || bad "/run/ruya-pulse: $(stat -c '%a %U' /run/ruya-pulse 2>&1)"
    pacl="$(getfacl -p "$pdir" 2>/dev/null | grep -v '^#' | grep -v '^$' | tr '\n' ' ')"
    [ "$pacl" = "user::rwx user:$user:--x group::--- mask::--x other::--- " ] && ok "$pdir: only $user may pass" || bad "ACL of $pdir: $pacl"
    out="$(probe_connect "$user" "$psock")"; [ "$out" = connected ] && ok "$user connects to its sound server" || bad "$user -> $psock: $out"
    out="$(probe_connect "$ouser" "$psock")"; case "$out" in PermissionError*) ok "$ouser cannot reach $user's sound server";; *) bad "$ouser -> $psock: $out";; esac
    ppid="$(systemctl --user -M ruya-shell@.host show -p MainPID --value "ruya-pulse@$user.service" </dev/null 2>&1 | cat)"
    tr '\0' ' ' < "/proc/$ppid/cmdline" 2>/dev/null | grep -q -- "-c ruya-profile-pulse.conf" \
        && grep -q "pulse.allow-module-loading = false" /usr/share/pipewire/ruya-profile-pulse.conf \
        && ok "the server runs ruya-profile-pulse.conf, which refuses module loading" || bad "the sound server's config (pid $ppid)"
    grep -q "^ *pulse.idle.timeout = 5$" /usr/share/pipewire/ruya-profile-pulse.conf \
        && ok "the server pauses a stream after 5 s of underrun (pulse.idle.timeout, RUY-425)" || bad "ruya-profile-pulse.conf has no 'pulse.idle.timeout = 5'"

    echo "--- nothing of the shell sounds behind the app (T-376)"
    # The ambient bed fades out over 800 ms and then stops its players, so the PipeWire output closes; a
    # paused player left a silent stream open. A cue is a stream for at most 1.5 s, hence the wait.
    sleep 4
    sid="$(id -u ruya-shell)"
    dump="$work/pw-dump.json"
    if ! runuser -u ruya-shell -- env XDG_RUNTIME_DIR="/run/user/$sid" pw-dump > "$dump" 2>/dev/null; then
        bad "pw-dump failed as ruya-shell (is PipeWire running?)"
    elif streams="$(python3 -I -c '
import json, sys
nodes = json.load(open(sys.argv[1], encoding="utf-8"))
for n in nodes:
    p = (n.get("info") or {}).get("props") or {}
    if (n.get("type") == "PipeWire:Interface:Node" and p.get("media.class") == "Stream/Output/Audio"
            and (p.get("application.process.binary") == "ruya-shell" or p.get("application.process.user") == "ruya-shell")
            and (n.get("info") or {}).get("state") == "running"):
        print(n.get("id"), (n.get("info") or {}).get("state"))
' "$dump")"; then
        [ -z "$streams" ] && ok "no ruya-shell output stream exists with the app in front" || { echo "$streams" | sed 's/^/    /'; bad "a ruya-shell output stream still exists with the app in front"; }
    else
        bad "could not parse the pw-dump output"
    fi

    echo "--- Guide over the app"
    t2="$(date +%s)"
    python3 /root/vm-inject-key.py guide >/dev/null 2>&1
    # The overlay takes the keys from the app (the focused item's name in the "focus" line is not
    # reliable: it was empty on 0.0.57 while the list had the focus; the screenshot shows the panel).
    wait_shell "ruya-compositor: app focus app:.* false" "$t2" 15 && ok "Guide took the keys from the app (the overlay)" || bad "Guide did not take the focus from the app"
    t3="$(date +%s)"
    python3 /root/vm-inject-key.py guide >/dev/null 2>&1
    wait_shell "ruya-compositor: app focus app:.* true" "$t3" 15 && ok "closing the overlay gave the focus back to the app" || bad "the app did not get the focus back"

    echo "--- the other profile's client (not signed in) is refused"
    t4="$(date +%s)"
    out="$(launch "$wclient" "$other")"; inst2="$(echo "$out" | unit_of)"
    [ -n "$inst2" ] && ok "Launch as $other: $inst2" || bad "Launch as $other: $out"
    refused_or_frozen "$inst2" "$t4" "refused (surface|window) of uid $ouid .*other-user" 60 "$ouser's client (not the signed-in profile)"
    shell_log_since "$t4" | grep -a -q "ruya-compositor: app .* uid $ouid " && bad "a window of $ouser was shown" || ok "no window of $ouser was shown"
    refused_client_ends "$inst2" "$t4" "$ouser's client"
    stop_app "$inst2" >/dev/null 2>&1
    kill "$mon" 2>/dev/null
    echo "The window of $user stays open: take the VM screenshot now (vm-screenshot.ps1 profile-app), then run '$0 display-clean'."
    ;;
kill)
    echo "--- a profile and the test apps (RUY-736)"
    profile_and_test_apps
    mkdir -p "$work"
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    pkill -KILL -u "$user" -f "sleep 300[56]" 2>/dev/null
    # Kill is for the signed-in profile's app.
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in";; *) bad "SwitchTo $pid: $out"; exit 1;; esac
    start_monitor
    # start_stubborn: Launch the stubborn app, wait for AppStarted and its scope; sets $inst.
    start_stubborn() {
        local out n0 n
        out="$(launch "$stubborn" "$pid")"; inst="$(echo "$out" | unit_of)"
        [ -n "$inst" ] && ok "Launch: $inst" || { bad "Launch of $stubborn: $out"; return 1; }
        n0="$1"
        n=0; while [ "$(grep -c "\"member\":\"AppStarted\".*$stubborn" "$work/signals.log")" -le "$n0" ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
        [ "$n" -lt 30 ] && ok "AppStarted arrived" || { bad "no AppStarted within 30 s"; return 1; }
        n=0; until journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a -q "$inst: attached app-flatpak-$stubborn-" || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
        [ "$n" -lt 20 ] && ok "the run attached its Flatpak scope" || bad "no 'attached app-flatpak-$stubborn-N.scope' line for $inst"
        n=0; until pgrep -u "$user" -f "sleep 3006" >/dev/null 2>&1 || [ "$n" -ge 10 ]; do sleep 1; n=$((n + 1)); done
        pgrep -u "$user" -f "sleep 3005" >/dev/null 2>&1 && ok "the app and its child run" || bad "no 'sleep 3005' child of the stubborn app"
    }
    # exited_secs <t0> <limit> <n before>: waits for one more AppExited of the stubborn app, then prints
    # the seconds since t0 ("" when none came within the limit).
    exited_secs() {
        local n=0
        while [ "$(grep -c "\"member\":\"AppExited\".*$stubborn" "$work/signals.log")" -le "$3" ]; do
            [ "$n" -ge "$2" ] && return 0   # vmt-wait: RUY-2050 a counted poll
            sleep 1; n=$((n + 1))
        done
        echo "$(( $(date +%s) - $1 ))"
    }
    case "$(kill_app ruya-app-nope.service)" in 's "unknown-instance"') ok "Kill of an unknown instance: unknown-instance";; *) bad "Kill of an unknown instance";; esac

    echo "--- Stop is ignored, Force quit (Kill) ends it at once"
    start_stubborn 0 || exit 1
    t0="$(date +%s)"
    case "$(stop_app "$inst")" in 's "ok"') ok "Stop answered ok";; *) bad "Stop";; esac
    sleep 3
    if pgrep -u "$user" -f "sleep 3006" >/dev/null 2>&1 && pgrep -u "$user" -f "sleep 3005" >/dev/null 2>&1; then
        ok "3 s after the Stop the app and its child still run (they ignore the SIGTERM)"
    else
        bad "the stubborn app died of the Stop's SIGTERM: the Kill below tests nothing"
    fi
    running | grep -q "$inst" && ok "it is still listed (stopping)" || bad "it is no longer listed 3 s after the Stop"
    # Nobody signed in: Kill is refused, nothing is killed.
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    sleep 1
    case "$(kill_app "$inst")" in 's "not-allowed"') ok "Kill while nobody is signed in: not-allowed";; *) bad "Kill while locked was not refused";; esac
    pgrep -u "$user" -f "sleep 3006" >/dev/null 2>&1 && ok "the refused Kill killed nothing" || bad "the app ended after a refused Kill"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in again";; *) bad "SwitchTo $pid after the Lock: $out";; esac
    tk="$(date +%s)"
    case "$(kill_app "$inst")" in 's "ok"') ok "Kill answered ok";; *) bad "Kill";; esac
    secs="$(exited_secs "$tk" 10 0)"
    judge_secs "AppExited after the Kill" "$secs" 0 2
    line="$(grep -E "\"member\":\"AppExited\".*$stubborn" "$work/signals.log" | tail -1)"; echo "$line"
    echo "$line" | grep -q '"killed"' && ok "reason killed" || bad "the Kill's AppExited is not killed: $line"
    gone "sleep 3006" && ok "the app is gone" || bad "the app survived the Kill"
    gone "sleep 3005" && ok "its child is gone too (the scope was killed, not only the unit)" || bad "the child survived the Kill"
    listed="$(systemctl --user -M "$user@.host" list-units --all --no-legend "app-flatpak-$stubborn-*.scope" </dev/null 2>&1)"
    echo "$listed" | grep -q scope && bad "a scope of $stubborn is still listed after the Kill: $listed" || ok "no scope of $stubborn is left"
    klog="$(journalctl -u ruya-session -b --no-pager -o cat --since "@$t0" 2>/dev/null)"
    echo "$klog" | grep -a -E "Kill|kill" | tail -4 | sed 's/^/    /'
    echo "$klog" | grep -a -q "killing $inst (Kill)" && ok "the journal says the Kill was sent" || bad "no 'killing $inst (Kill)' line"
    echo "$klog" | grep -a -q "Failed to kill unit $inst" \
        && bad "the kill still named the gone unit (Failed to kill unit $inst)" || ok "no 'Failed to kill unit' line: the gone unit was not named"

    echo "--- the 30 s backstop: Stop, no Kill"
    start_stubborn 1 || exit 1
    t0="$(date +%s)"
    case "$(stop_app "$inst")" in 's "ok"') ok "Stop answered ok";; *) bad "Stop";; esac
    secs="$(exited_secs "$t0" 45 1)"
    judge_secs "AppExited after the Stop (the backstop)" "$secs" 29 33
    line="$(grep -E "\"member\":\"AppExited\".*$stubborn" "$work/signals.log" | tail -1)"; echo "$line"
    echo "$line" | grep -q '"killed"' && ok "reason killed" || bad "the backstop's AppExited is not killed: $line"
    gone "sleep 3006" && gone "sleep 3005" && ok "the app and its child are gone" || bad "the app or its child survived the backstop"
    kill "$mon" 2>/dev/null
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    ;;
lasting-sound)
    compgen -G "/sys/class/sound/card[0-9]*" >/dev/null || { echo "LASTING SOUND CHECK NOT RUN: no sound card (boot the VM with -Audio)"; exit 2; }
    echo "--- a profile and the test apps (ADR-074, RUY-2536)"
    profile_and_test_apps
    mkdir -p "$work"
    shell_units() { systemctl --user -M ruya-shell@.host "$@" </dev/null 2>&1 | cat; return "${PIPESTATUS[0]}"; }
    server="ruya-pulse@$user.service"
    # The cards leave the machine and come back. $cards_gone: "<device> <driver>" of each that is away.
    cards_gone=""
    cards_away() {
        local card dev drv
        for card in /sys/class/sound/card[0-9]*; do
            dev="$(readlink -f "$card/device")"; drv="$(readlink -f "$dev/driver")"
            [ -w "$drv/unbind" ] && cards_gone="$cards_gone${dev##*/} $drv"$'\n' && echo "${dev##*/}" > "$drv/unbind"
        done
        wait_audio "$ppid" '^cards=$' 10 "the sound card is away" && ok "the sound card is away" || bad "a sound card is still there: $(audio_probe "$ppid" | grep '^cards=')"
    }
    cards_back() {
        local dev drv
        while read -r dev drv; do [ -z "$dev" ] || echo "$dev" > "$drv/bind"; done <<< "$cards_gone"
        cards_gone=""
    }
    sound_as_it_was() {
        cards_back
        shell_units unmask --runtime wireplumber.service >/dev/null
        shell_units start wireplumber.service >/dev/null
        pkill -KILL -u "$user" -f ruya-check-tone
        restore_vm
    }
    trap sound_as_it_was EXIT
    heard() { wait_for 15 tone_heard "$1" && ok "$2 is heard" || bad "$2 is not heard: $(audio_probe "$ppid" | tr '\n' ' ')"; }
    parked='^output=[0-9]+ target=ruya-silence parked=yes links=ruya-silence$'
    is_parked() { wait_audio "$ppid" "$parked" 15 "the profile is parked" && ok "the profile is parked" || bad "the profile is not parked: $(audio_probe "$ppid" | grep '^output=')"; }
    frozen() { case "$(freeze_app "$inst")" in 's "ok"') ok "the app is frozen";; *) bad "Freeze";; esac; is_parked; }
    thawed() { case "$(thaw_app "$inst")" in 's "ok"') ok "the app is thawed";; *) bad "Thaw";; esac; }

    shell_units stop "$server" >/dev/null
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in";; *) bad "SwitchTo $pid: $out"; exit 1;; esac
    start_monitor
    shell_away
    t0="$(date +%s%3N)"
    out="$(launch "$sleeper" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch: $inst, $(( $(date +%s%3N) - t0 )) ms with the start of its sound server" || { bad "Launch: $out"; exit 1; }
    app_process "$user"
    ppid="$(shell_units show -p MainPID --value "$server")"
    audio_probe "$ppid" | grep -q '^output=[0-9]* .* links=[^,]' && ok "the sound server counts as started with its output linked" || bad "the server's output is not linked at its start: $(audio_probe "$ppid" | tr '\n' ' ')"
    tone_scope "$user" "app-flatpak-$sleeper_unit-4444.scope" 440
    heard 440 "the app"
    streams_stay "while it plays"

    echo "--- the output goes and comes back while the app runs"
    cards_away
    sleep 3
    streams_stay "without a sound card"
    cards_back
    heard 440 "the app, after the output came back,"

    echo "--- the output goes and comes back while the app is frozen"
    frozen
    cards_away
    sleep 3
    cards_back
    wait_audio "$ppid" '^cards=([^,]+:suspended,?)+$' 20 "the card is back and suspends" \
        && ok "the card is back and suspends: the frozen app does not keep it awake" || bad "the card: $(audio_probe "$ppid" | grep '^cards=')"
    is_parked
    thawed
    heard 440 "the thawed app, its output having been away,"

    echo "--- a second app beside a frozen one"
    frozen
    t0="$(date +%s%3N)"
    out="$(launch "$saver" "$pid")"; inst2="$(echo "$out" | unit_of)"
    [ -n "$inst2" ] && ok "Launch: $inst2" || bad "Launch of the second app: $out"
    # Ten times a second: how long the second app is silent is what this step measures.
    for _ in $(seq 100); do audio_probe "$ppid" | grep -q '^output=.* parked=no ' && break; sleep 0.1; done
    echo "info: the profile was unparked $(( $(date +%s%3N) - t0 )) ms after the Launch was asked for"
    tone_scope "$user" "app-flatpak-$saver-4545.scope" 660
    heard 660 "the second app"
    level="$(tone_level 440)"; [ "$level" -lt 20 ] && ok "the frozen app is silent" || bad "the frozen app is heard ($level)"
    case "$(stop_app "$inst2")" in 's "ok"') ok "the second app is stopped";; *) bad "Stop of the second app";; esac
    pkill -KILL -u "$user" -f "ruya-check-tone.* 660$"
    wait_for 20 eval '! running | grep -q "$inst2"'
    is_parked
    thawed
    heard 440 "the first app again"

    echo "--- WirePlumber restarts"
    shell_units restart wireplumber.service
    wait_audio "$ppid" '^cards=.' 20 "the card is there after WirePlumber's restart"
    heard 440 "the app, WirePlumber having restarted,"
    card="$(audio_probe "$ppid" | sed -n 's/^cards=\([^:]*\):.*/\1/p')"
    view="$(app_view "$user" "$card")"
    [ "$view" = "sinks=ruya-game-sound muted=no" ] && ok "an app sees one sink and cannot mute $card" || bad "what an app sees and can do: $view"
    as_sound_shell wpctl get-volume @DEFAULT_AUDIO_SINK@ | grep -q MUTED && bad "the app muted the console's output" || ok "the console's output is not muted"
    frozen
    shell_units restart wireplumber.service
    wait_audio "$ppid" '^cards=.' 20 "the card is there after WirePlumber's restart"
    echo "info: the parking after WirePlumber's restart: $(audio_probe "$ppid" | grep '^output=')"
    thawed
    heard 440 "the app, WirePlumber having restarted while it was frozen,"

    echo "--- without WirePlumber a sound server does not count as started"
    shell_units stop "$server" >/dev/null
    shell_units mask --runtime wireplumber.service >/dev/null
    shell_units stop wireplumber.service
    t0="$(date +%s)"
    shell_units start "$server" && bad "$server counts as started without WirePlumber" || ok "$server does not start without WirePlumber"
    judge_secs "the start was given up" "$(( $(date +%s) - t0 ))" 3 10
    journalctl -b _UID="$uid" --since "@$t0" --no-pager -o cat 2>/dev/null | grep -a "no sound for the profile's apps" | head -1 | grep . \
        && ok "the journal says why" || bad "the journal does not say why the sound server did not start"
    shell_units unmask --runtime wireplumber.service >/dev/null
    shell_units start wireplumber.service
    wait_for 20 shell_units start "$server" && ok "it starts with WirePlumber there" || bad "$server does not start again"

    stop_app "$inst" >/dev/null
    kill "$mon" 2>/dev/null
    sleep 2
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    ;;
frozen-kill)
    # ADR-052 (RUY-1551): a frozen run killed from outside ends. The app of a profile that is not signed in is
    # frozen as it starts (RUY-568); its scopes are then SIGKILLed (as the OOM killer would). Frozen, app-run
    # cannot reap the game: ruya-session sees the scope go, thaws the unit ("thawed <unit> (scope gone)") and
    # the run ends as any other: AppExited "killed" within 10 s, no FrozenChanged(false) before it, ListRunning
    # without it, the unit gone, no scope of the app left (frozen or failed).
    echo "--- a profile and the test apps (ADR-052)"
    profile_and_test_apps
    mkdir -p "$work"
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    pkill -KILL -u "$user" -f "sleep 3000" 2>/dev/null
    frozen_sign_out || exit 1
    start_monitor
    start_frozen_run || { kill "$mon" 2>/dev/null; frozen_sign_in; exit 1; }
    kill_frozen_run "$finst"
    kill "$mon" 2>/dev/null
    frozen_sign_in
    echo "--- Session1.Kill of a frozen X11 app (RUY-2300)"
    if ensure_signed_in && flatpak install --system -y --noninteractive --or-update "$remote" "$x11_sleeper" >"${CHECK_TMP:-/tmp}/ruya-flatpak-install.log" 2>&1; then
        start_monitor
        kill_frozen_x11
        kill "$mon" 2>/dev/null
        echo "--- a process of a frozen X11 app killed by hand (RUY-2311)"
        start_monitor
        die_frozen_x11
        kill "$mon" 2>/dev/null
    else
        tail -n 5 "${CHECK_TMP:-/tmp}/ruya-flatpak-install.log"; bad "no signed-in profile, or no $x11_sleeper: Kill was not checked"
    fi
    drop_test_apps "$x11_sleeper" "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    ;;
services-lost)
    [ -f "$here/vm-work-probe.qml" ] || { bad "$here/vm-work-probe.qml is missing: copy it next to this script"; exit 1; }
    echo "--- a profile, an app that runs, and a shell that says what runs"
    profile_and_test_apps
    ensure_signed_in || exit 1
    mkdir -p "$work" && chmod 755 "$work"
    cp "$here/vm-work-probe.qml" "$work/work-probe.qml" && chmod 644 "$work/work-probe.qml"
    : > "$work/work.log"; chmod 666 "$work/work.log"
    work_mark=0
    as_shell env XDG_RUNTIME_DIR="/run/user/$uid" QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 \
        timeout 600 ruya-shell --load "$work/work-probe.qml" > "$work/work.log" 2>&1 &
    wait_work "nothing runs: Restart and Sleep would act at once" "mock=false session=known update=known jobs=known apps= count=0 restart=acts sleep=acts" 60
    out="$(launch "$sleeper" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch answered ok ($inst)" || bad "Launch: $out"
    wait_work "the app is open: Restart would ask, Sleep not" "session=known update=known jobs=known apps=${sleeper//./[.]} count=0 restart=asks sleep=acts" 30

    echo "--- each service goes away and comes back under that shell"
    lost_and_back ruya-session "session=unknown .*restart=asks sleep=acts" "session=known update=known jobs=known apps=${sleeper//./[.]} count=0 restart=asks sleep=acts"
    lost_and_back ruya-update "update=unknown jobs=unknown .*restart=asks sleep=asks" "session=known update=known jobs=known apps=${sleeper//./[.]} count=0 restart=asks sleep=acts"
    if [ -n "$inst" ]; then
        work_mark="$(wc -l < "$work/work.log")"
        stop_app "$inst" >/dev/null
        wait_work "the app is closed: Restart would act at once again" "session=known update=known jobs=known apps= count=0 restart=acts sleep=acts" 30
    fi
    pkill -u ruya-shell -f "$work/work-probe.qml" 2>/dev/null
    grep -a "work-probe: " "$work/work.log" | tail -20
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    ;;
frozen-adopt)
    # ADR-052 (RUY-1838, on RUY-1551's step): a frozen run that ruya-session ADOPTED (a restart of the service does
    # not end the apps) ends like any other. Two runs of a profile that is not signed in, each frozen as it starts
    # and each restarted over (restart_adopting: listed frozen, its unit frozen still). The first is stopped: Stop of
    # a frozen unit thaws it before the stop (Session::stop_at, thaw_before_stop), so AppStopping, FrozenChanged(false), AppExited "quit"
    # come within 10 s and the unit is gone, not hung until systemd's stop timeout. The second has its scopes
    # SIGKILLed, as `frozen-kill` does (kill_frozen_run): the adopted run's scope watch thaws it and it ends "killed".
    echo "--- a profile and the test apps (ADR-052, RUY-1838)"
    profile_and_test_apps
    mkdir -p "$work"
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    pkill -KILL -u "$user" -f "sleep 3000" 2>/dev/null
    frozen_sign_out || exit 1

    echo "--- a frozen run, ruya-session restarts, then Stop"
    start_frozen_run "before the restart" || { frozen_sign_in; exit 1; }
    restart_adopting "$finst"
    start_monitor
    t0="$(date +%s)"
    case "$(stop_app "$finst")" in 's "ok"') ok "Stop of the adopted frozen run answered ok";; *) bad "Stop of the adopted frozen run";; esac
    if wait_sig "\"member\":\"AppExited\".*$finst" 10 "AppExited after the Stop of the adopted frozen run"; then
        judge_secs "AppExited after the Stop of the adopted frozen run" "$(( $(date +%s) - t0 ))" 0 10
    else
        bad "no AppExited within 10 s of the Stop: the adopted frozen run was not thawed before its stop (systemd's stop timeout is longer)"
    fi
    judge_stop_order "$work/signals.log" "$finst"
    grep -E "\"member\":\"AppExited\".*$finst" "$work/signals.log" | head -1 | grep -q '"quit"' \
        && ok "reason quit" || bad "the AppExited of the stopped adopted run is not quit"
    wait_unit_gone "$user" "$finst" 10
    running | grep -q "$finst" && bad "ListRunning still lists the stopped run" || ok "ListRunning no longer lists it"
    kill "$mon" 2>/dev/null

    echo "--- a frozen run, ruya-session restarts, then its scopes are killed"
    start_frozen_run "before the restart" || { frozen_sign_in; exit 1; }
    restart_adopting "$finst"
    start_monitor
    kill_frozen_run "$finst"
    kill "$mon" 2>/dev/null
    frozen_sign_in
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    ;;
shutdown)
    # RUY-888: a frozen game whose profile left must quit cleanly when the system goes down. This
    # half sets it up and checks the lock; vm-reboot-check.ps1 -Shutdown then reboots the VM and runs
    # `shutdown-verify` on the next boot (the queue cannot reboot).
    echo "--- a profile and the test apps (RUY-888)"
    profile_and_test_apps
    mkdir -p "$work"
    data="$(getent passwd "$user" | cut -d: -f6)/.var/app/$saver/data"
    rm -f "$data/saved" "$data/started"

    echo "--- logind holds the shutdown for ruya-session"
    inh="$(systemd-inhibit --list --no-pager 2>&1)"
    echo "$inh" | grep -a "RuyaOS session" | sed 's/^/    /'
    echo "$inh" | grep -a "RuyaOS session" | grep -q "shutdown" && echo "$inh" | grep -a "RuyaOS session" | grep -q "delay" \
        && ok "ruya-session holds a shutdown delay lock" || bad "no 'RuyaOS session' shutdown delay lock in systemd-inhibit --list"
    delay="$(busctl --system get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager InhibitDelayMaxUSec 2>&1)"
    [ "$delay" = "t 40000000" ] && ok "logind waits up to 40 s (InhibitDelayMaxSec)" || bad "InhibitDelayMaxUSec is '$delay', not 40 s (logind.conf.d/50-ruyaos-inhibit-delay.conf)"

    echo "--- a game that saves at quit, frozen, its profile signed out"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in";; *) bad "SwitchTo $pid: $out"; exit 1;; esac
    start_monitor
    out="$(launch "$saver" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch: $inst" || { bad "Launch of $saver: $out"; kill "$mon" 2>/dev/null; exit 1; }
    wait_sig "\"member\":\"AppStarted\".*$saver" 30 && ok "AppStarted arrived" || bad "no AppStarted within 30 s"
    kill "$mon" 2>/dev/null
    n=0; until [ -f "$data/started" ] || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    [ -f "$data/started" ] && ok "the game is up (its SIGTERM trap is set)" || bad "the game never wrote $data/started"
    case "$(freeze_app "$inst")" in 's "ok"') ok "Freeze answered ok";; *) bad "Freeze";; esac
    wait_fstate "$user" "$inst" frozen 5
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null && ok "the console locked (the profile left)" || bad "Lock"
    sleep 1
    wait_fstate "$user" "$inst" frozen 5
    echo "Ready: reboot now (systemctl reboot, through logind) and run '$0 shutdown-verify' on the next boot."
    ;;
shutdown-verify)
    # RUY-888, after the reboot `shutdown` prepared: the previous boot's journal and the game's file.
    pid="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | tail -1 | tr -d '"')"
    [ -n "$pid" ] && ok "profile $pid" || { bad "no profile"; exit 1; }
    user="ruya-$pid"
    puid="$(id -u "$user")"
    data="$(getent passwd "$user" | cut -d: -f6)/.var/app/$saver/data"
    prev="$(journalctl -b -1 --no-pager -o cat 2>/dev/null)"
    [ -n "$prev" ] && ok "the previous boot's journal is there" || { bad "no journal of the previous boot (journalctl -b -1)"; exit 1; }
    echo "$prev" | grep -a -E "ruya-session: (the system goes down|every app has ended|an app is still there|thawing|stopping .* before the shutdown)|PrepareForShutdown|delay lock" | tail -6 | sed 's/^/    /'
    echo "$prev" | grep -a -q "ruya-session: the system goes down, stopping every app first: 1 running" \
        && ok "ruya-session stopped the frozen game before the shutdown" || bad "no 'the system goes down, stopping every app first: 1 running' line"
    echo "$prev" | grep -a -q "ruya-session: every app has ended, the shutdown may go on" \
        && ok "every app had ended before the shutdown went on" || bad "no 'every app has ended, the shutdown may go on' line"
    [ "$(cat "$data/saved" 2>/dev/null)" = saved ] && ok "the game ran its quit path (it wrote $data/saved)" || bad "the game did not save at quit ($data/saved missing): it was killed, not stopped"
    printf '%s\n' "$prev" | judge_clean_end "the shutdown" "$puid"
    rm -f "$data/saved" "$data/started"
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work"
    ;;
sleep)
    # ADR-051 (RUY-1548): ruya-session freezes every app before the system sleeps, and the wake thaws nothing.
    # The VM does not really suspend: stage_sleep lets logind start systemd-suspend.service with a stub.
    echo "--- a profile and the test apps (ADR-051)"
    profile_and_test_apps
    mkdir -p "$work"
    data="$(getent passwd "$user" | cut -d: -f6)/.var/app/$saver/data"
    rm -f "$data/saved" "$data/started"
    inh="$(systemd-inhibit --list --no-pager 2>&1)"
    echo "$inh" | grep -a "RuyaOS session" | sed 's/^/    /'
    echo "$inh" | grep -a "RuyaOS session" | grep "sleep" | grep -q "delay" \
        && ok "ruya-session holds a sleep delay lock" || bad "no 'RuyaOS session' sleep delay lock in systemd-inhibit --list"

    echo "--- a game running, its profile signed in, the shell up"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in";; *) bad "SwitchTo $pid: $out"; exit 1;; esac
    start_monitor
    out="$(launch "$saver" "$pid")"; inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch: $inst" || { bad "Launch of $saver: $out"; kill "$mon" 2>/dev/null; exit 1; }
    wait_sig "\"member\":\"AppStarted\".*$saver" 30 && ok "AppStarted arrived" || bad "no AppStarted within 30 s"
    n=0; until [ -f "$data/started" ] || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    gpid="$(pgrep -u "$user" -f "sleep 3007" | head -1)"
    cg="/sys/fs/cgroup$(cut -d: -f3 "/proc/$gpid/cgroup" 2>/dev/null)"
    [ -n "$gpid" ] && [ -f "$cg/cgroup.freeze" ] && ok "the game runs in $cg" || { bad "no cgroup of the game's 'sleep 3007'"; kill "$mon" 2>/dev/null; exit 1; }

    # sleep_pass <label> <yes|no: user sessions frozen too> <running|frozen>: one Suspend through logind.
    sleep_pass() {
        local t0 n before
        echo "--- $1"
        before="$(grep -c -F "\"$inst\",true,\"sleep\"" "$work/signals.log")"
        stage_sleep "$cg" "$2" && ok "$1: the VM may suspend, systemd-suspend.service runs the stub" || { bad "$1: cannot stage the sleep"; return 1; }
        t0="$(date +%s)"
        busctl --system call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager Suspend b false \
            && ok "$1: Suspend asked of logind" || { bad "$1: logind refused the Suspend"; return 1; }
        n=0; until journalctl -u ruya-session -b --no-pager -o cat --since "@$t0" 2>/dev/null | grep -a -q "the system woke up" || [ "$n" -ge 45 ]; do sleep 1; n=$((n + 1)); done
        if [ "$n" -lt 45 ]; then wait_report ok "the wake" "$n" 45; else wait_report bad "the wake" "$n" 45; fi
        journalctl -b --no-pager -o cat --since "@$t0" 2>/dev/null | judge_sleep "$1" "$inst" "$3"
        sleep 5
        [ "$(cat "$cg/cgroup.freeze" 2>&1)" = 1 ] && ok "$1: 5 s after the wake the game is still frozen" || bad "$1: the wake thawed the game"
        [ "$(fstate "$user" "$inst")" = frozen ] && ok "$1: $inst is still frozen" || bad "$1: $inst is $(fstate "$user" "$inst") after the wake"
        by="$(running | running_key "$inst" frozen_by)"
        [ "$by" = sleep ] && ok "$1: ListRunning says frozen_by sleep" || bad "$1: frozen_by is '$by', not sleep"
        [ "$(grep -c -F "\"$inst\",true,\"sleep\"" "$work/signals.log")" -gt "$before" ] \
            && ok "$1: FrozenChanged(true, \"sleep\") was sent" || bad "$1: no FrozenChanged($inst, true, \"sleep\")"
        n=0; until systemd-inhibit --list --no-pager 2>&1 | grep -a "RuyaOS session" | grep "sleep" | grep -q "delay" || [ "$n" -ge 5 ]; do sleep 1; n=$((n + 1)); done
        [ "$n" -lt 5 ] && ok "$1: ruya-session holds the sleep delay lock again" || bad "$1: no sleep delay lock after the wake"
        unstage_sleep && ok "$1: the VM's no-suspend setting is back" || bad "$1: cannot restore the no-suspend setting"
        case "$(thaw_app "$inst")" in 's "ok"') ok "$1: Thaw answered ok";; *) bad "$1: Thaw after the wake";; esac
        wait_fstate "$user" "$inst" running 5
    }
    sleep_pass "a sleep" no running
    sleep_pass "a sleep that freezes the user sessions too (SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true)" yes frozen
    kill "$mon" 2>/dev/null
    stop_app "$inst" >/dev/null
    gone "sleep 3007" && ok "the game ended at its Stop" || bad "the game still runs 15 s after its Stop"
    rm -f "$data/saved" "$data/started"
    ;;
display-clean)
    inst="$(cat /root/vm-display-instance 2>/dev/null)"
    [ -n "$inst" ] && { t0="$(date +%s)"; stop_app "$inst"; wait_shell "ruya-compositor: app gone" "$t0" 20 && ok "Stop closed the window (app gone)" || bad "no 'app gone' after Stop"; }
    read -r other created_other < /root/vm-display-other 2>/dev/null
    me="$(busctl --system get-property "$psvc" "$ppath" "$psvc" ActiveProfile | sed -n 's/^s "\(.*\)"$/\1/p')"
    if [ "${created_other:-0}" = 1 ] && [ -n "$other" ]; then
        busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$me" 1234 "$other"
        sleep 3
        [ -e "/run/ruya-wayland/ruya-$other" ] && bad "the socket of the deleted profile is still there" || ok "the deleted profile's socket is gone"
    fi
    drop_test_apps "$wclient" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work" /root/vm-display-instance /root/vm-display-other
    ;;
duplicate-id)
    # RUY-1644 (ADR-048 A15.6): an id the image's installation `ruyaos` holds is also installed in /var, from a local
    # repository: Session1 runs the image's copy, and Library1 lists the id once.
    echo "--- an image app's id installed in /var as well"
    . "$here/lib/vm-flatpak-rt.sh" || { bad "lib/vm-flatpak-rt.sh must be next to this script"; exit 1; }
    image_root="$(sed -n 's/^Path=//p' "$image_conf" 2>/dev/null)"
    [ -n "$image_root" ] && flatpak info --installation=ruyaos "$image_app" >/dev/null 2>&1 \
        && ok "$image_app is installed in the image's installation ($image_root)" \
        || { bad "$image_app is not in the image's installation ($image_conf '$image_root'): an image with RUY-1368's installation is needed"; exit 1; }
    # The title Library1 shows: the Name= of the image copy's exported desktop entry (the service's own source, flatpak.rs
    # desktop_entry_in; `flatpak list --columns=name` falls back to the id's last part, the installation has no appstream data).
    image_desktop="$image_root/exports/share/applications/$image_app.desktop"
    image_title="$(sed -n 's/^Name=//p' "$image_desktop" 2>/dev/null | head -n 1)"
    [ -n "$image_title" ] && ok "the image copy's title is '$image_title' (Name= of $image_desktop)" \
        || { bad "no Name= in $image_desktop: the title Library1 shows cannot be told"; exit 1; }
    last_profile
    home="$(getent passwd "$user" | cut -d: -f6)"
    ran="$home/.var/app/$image_app/data/duplicate-id-ran"
    rundir="$run_user/$(id -u "$user")"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in";; *) bad "SwitchTo $pid: $out"; exit 1;; esac
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    mkdir -p "$work"
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$image_app" >"${CHECK_TMP:-/tmp}/ruya-flatpak-install.log" 2>&1 \
        && ok "$image_app installed in /var as well (a fixture, marker file $ran)" \
        || { tail -n 5 "${CHECK_TMP:-/tmp}/ruya-flatpak-install.log"; bad "flatpak install of the /var copy failed"; drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$image_app" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1; exit 1; }
    flatpak info --system "$image_app" >/dev/null 2>&1 && flatpak info --installation=ruyaos "$image_app" >/dev/null 2>&1 \
        && ok "both installations hold $image_app" || bad "the id is not held by both installations: nothing to decide between"
    rm -f "$ran"
    # The launch's own folder, not a dead instance's (fp_launch_dir, RUY-1722).
    before="$(fp_instance_dir "$rundir" "$image_app")"
    out="$(launch "$image_app" "$pid")"; inst="$(echo "$out" | unit_of)"
    if [ -n "$inst" ]; then
        ok "Launch $image_app: $inst"
        dir="$(fp_launch_dir "$rundir" "$image_app" "$before" 30)"
        if [ -z "$dir" ]; then
            bad "no instance record of $image_app under $rundir/.flatpak in 30 s (the app ended first? ruya-session: $(journalctl -u ruya-session -b --no-pager -o cat -n 3 | tr '\n' ' '))"
        else
            echo "info: app-path=$(fp_info_key "$dir/info" Instance app-path)"
            echo "info: runtime-path=$(fp_info_key "$dir/info" Instance runtime-path)"
            problems="$(fp_ran_from "$dir/info" "$image_app" "$image_root")"
            [ -z "$problems" ] && ok "the instance ran from the image's copy: app-path is below $image_root/app/$image_app/" \
                || bad "the instance did not run from the image's copy: $problems"
        fi
        [ ! -e "$ran" ] && ok "the /var copy never ran (no $ran)" || bad "the /var copy ran: $ran exists"
        stop_app "$inst" >/dev/null
    else
        bad "Launch of $image_app: $out"
    fi

    echo "--- Library1 lists the id once, as the image's copy"
    as_shell busctl --system call "$lsvc" "$lpath" "$lsvc" Rescan s "" >/dev/null 2>&1
    n=0; verdict=""
    while :; do
        verdict="$(as_shell busctl --system --json=short call "$lsvc" "$lpath" "$lsvc" ListItems s "" | dup_listed "$image_app" "$image_title")"
        [ "$verdict" = PASS ] || [ "$n" -ge 30 ] && break
        sleep 1; n=$((n + 1))
    done
    [ "$verdict" = PASS ] && ok "ListItems holds flatpak:$image_app once, titled '$image_title' (the image copy's name)" || bad "ListItems: ${verdict#FAIL: }"

    # A full cleanup, as every mode that removes $rt: `display` leaves its app on that runtime (RUY-1722).
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$image_app" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    flatpak info --installation=ruyaos "$image_app" >/dev/null 2>&1 && ok "the image's copy of $image_app is still there" || bad "$image_app is gone from the image's installation"
    rm -rf "$work"
    ;;
stop-save)
    for f in vm-stop-save-client.py vm-x11-client.py vm-platform-probe.py vm-roms-probe.py vm_dbus.py; do
        [ -f "$here/$f" ] || { bad "$here/$f is missing: copy it next to this script"; exit 1; }
    done
    echo "--- the bus proxy of the image (RUY-2491)"
    last_profile
    since="$(date +%s)"
    [ -x "$bus_proxy" ] && ok "$bus_proxy is there and executable" || bad "no executable $bus_proxy: this image ends the bus with the game"
    systemctl --user -M "$user@.host" show-environment </dev/null 2>&1 | grep -qxF "FLATPAK_DBUSPROXY=$bus_proxy" \
        && ok "$user's user manager gives every start FLATPAK_DBUSPROXY=$bus_proxy" || bad "$user's user manager has no FLATPAK_DBUSPROXY=$bus_proxy"
    build_save_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
    flatpak install --system -y --noninteractive --or-update "$remote" "$save_rt" "$bus_saver" "$x11_saver" "$bus_stubborn" >"$work/install.log" 2>&1 \
        && ok "test games installed" || { tail -n 5 "$work/install.log"; bad "flatpak install of the test games failed"; exit 1; }
    save_helpers="$(mktemp -d /var/tmp/ruya-stop-save.XXXXXX)" && chmod 755 "$save_helpers" \
        && install -m 644 "$here/vm-platform-probe.py" "$here/vm-roms-probe.py" "$here/vm_dbus.py" "$save_helpers/" || { bad "cannot copy the probe"; exit 1; }
    ensure_signed_in || exit 1
    start_monitor
    echo "--- a game with a libdbus connection saves on its way out"
    stop_saves "the bus game" "$bus_saver" 10
    echo "--- the same, frozen before the Stop"
    stop_saves "the frozen bus game" "$bus_saver" 3 frozen
    echo "--- a game on its private X server"
    stop_saves "the X11 game" "$x11_saver" 3
    echo "--- a game that ignores SIGTERM: the backstop, then Force quit"
    stop_stubborn "the backstop" 29 33
    stop_stubborn "Force quit" 0 2 kill
    echo "--- a sandbox started through the Flatpak portal"
    if start_game "$bus_saver"; then
        portal_proxy 0 "the caller's environment"
        portal_proxy 1 "a cleared environment"
        stop_app "$inst" >/dev/null; wait_unit_gone "$user" "$inst" 40
    fi
    kill "$mon" 2>/dev/null
    denied="$(journalctl -b --no-pager -o cat --since "@$since" 2>/dev/null | grep -a 'avc: *denied' | grep -a -F "$(basename "$bus_proxy")")"
    [ -z "$denied" ] && ok "no SELinux denial names the proxy" || bad "SELinux: $(echo "$denied" | head -2)"
    rm -rf "$save_helpers"
    drop_test_apps "$bus_saver" "$x11_saver" "$bus_stubborn" "$save_rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work"
    ;;
clean)
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$image_app" "$bus_saver" "$x11_saver" "$bus_stubborn" "$save_rt" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    rm -rf "$work"
    ;;
check)
    [ -f /root/vm-session-probe.qml ] || { bad "/root/vm-session-probe.qml is missing: copy it next to this script"; exit 1; }
    echo "--- unit and bus name"
    systemctl is-active ruya-session && ok "ruya-session is active" || bad "ruya-session not active"
    busctl --system status "$svc" | grep -E '^(UID|Comm)='
    busctl --system status "$svc" | grep -q '^UID=0$' && ok "root owns the name" || bad "the name is not owned by root"

    echo "--- bus policy"
    if out="$(runuser -u nobody -- busctl --system call "$svc" "$path" "$ifc" ListRunning 2>&1)"; then
        bad "nobody can call ListRunning: $out"
    else
        echo "$out"; ok "a caller other than ruya-shell is refused by the bus policy"
    fi
    as_shell busctl --system call "$svc" "$path" "$ifc" ListRunning >/dev/null 2>&1 && ok "ruya-shell may call it" || bad "ruya-shell cannot call ListRunning"

    echo "--- a profile to run apps as"
    created=0
    pid="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | head -1 | tr -d '"')"
    if [ -z "$pid" ]; then
        # An empty store: the first admin needs no credentials; the apps run as a standard
        # profile next to it, which the check deletes again (the last admin cannot be).
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "" "" 2 name s "Check Admin" role s admin 1234
        admin="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | head -1 | tr -d '"')"
        busctl --system call "$psvc" "$ppath" "$psvc" CreateProfile 'ssa{sv}s' "$admin" 1234 2 name s "Check Kid" role s standard ""
        pid="$(busctl --system call "$psvc" "$ppath" "$psvc" ListProfiles | grep -o '"p[0-9]*"' | grep -v "\"$admin\"" | head -1 | tr -d '"')"
        created=1
    fi
    [ -n "$pid" ] && ok "profile $pid (created by the check: $created)" || { bad "no profile"; exit 1; }
    user="ruya-$pid"
    # RUY-1852: the steps below look for the app's process: it is frozen as it starts unless $pid is signed in.
    ensure_signed_in || exit 1

    echo "--- build and install the test apps"
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || { bad "remote-add"; exit 1; }
    flatpak install --system -y --noninteractive "$remote" "$rt" "$sleeper" "$crasher" >/dev/null 2>&1 \
        && ok "test apps installed" || { bad "flatpak install of the test apps failed"; exit 1; }
    # Not as a lingering manager's guest: the first launch must work from a cold start.
    loginctl show-user "$user" -p Linger 2>/dev/null | grep -q yes && echo "(linger already on for $user)"

    # Apps left running by an earlier run (the service takes them over when it restarts, T-290, but
    # this check starts from a clean slate).
    systemctl --user -M "$user@.host" stop 'ruya-app-*.service' </dev/null 2>&1 | cat >/dev/null
    start_monitor

    echo "--- Launch"
    out="$(launch "$sleeper" "$pid")"; echo "$out"
    inst="$(echo "$out" | unit_of)"
    [ -n "$inst" ] && ok "Launch answered ok with an instance ($inst)" || { bad "Launch: $out"; exit 1; }
    wait_sig "\"member\":\"AppStarted\".*$sleeper" 30 && ok "AppStarted arrived" || bad "no AppStarted within 30 s"
    run="$(running)"; echo "$run"
    echo "$run" | grep -q "$inst" && echo "$run" | grep -q '"running"' && ok "ListRunning shows it as running" || bad "ListRunning: $run"
    echo "$run" | grep -q "\"$pid\"" && ok "ListRunning names the profile $pid" || bad "profile missing from ListRunning"
    app_process "$user"
    pgrep -u ruya-shell -f "sleep 3000" >/dev/null && bad "an app process runs as ruya-shell" || ok "no app process runs as ruya-shell"
    pgrep -u root -f "sleep 3000" >/dev/null && bad "an app process runs as root" || ok "no app process runs as root"
    # 2>&1 into a pipe: a call over -M hands its stderr to PID 1, which SELinux lets write a pipe
    # of this shell but not the log file this script's output goes to (the call would hang).
    systemctl --user -M "$user@.host" is-active "$inst" </dev/null 2>&1 | grep -q '^active$' && ok "the unit is active in $user's manager" || bad "unit not active in the user manager"
    loginctl show-user "$user" -p Linger | grep -q yes && ok "the manager of $user lingers" || bad "no linger"
    if pgrep -u "$user" 'pipewire|wireplumber' >/dev/null; then bad "$user runs PipeWire or WirePlumber (ADR-010)"; ps -u "$user" -o args | head; else ok "$user runs no PipeWire or WirePlumber"; fi

    echo "--- the shell's own Session singleton (D-Bus backend)"
    cp /root/vm-session-probe.qml "$work/probe.qml" && chmod 755 "$work" && chmod 644 "$work/probe.qml"
    : > "$work/probe.log"; chmod 666 "$work/probe.log"
    as_shell env XDG_RUNTIME_DIR="/run/user/$uid" QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 \
        timeout 600 ruya-shell --load "$work/probe.qml" > "$work/probe.log" 2>&1 &   # outlives every step; pkill ends it (100 s was too short after RUY-593's 35 s step)
    n=0
    until grep -a -q "session-probe: mock=false running=.*$sleeper/$pid/running" "$work/probe.log" || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    grep -a "session-probe" "$work/probe.log" | tail -3
    grep -a -q "session-probe: mock=false running=.*$sleeper/$pid/running" "$work/probe.log" \
        && ok "the shell's Session.running follows the Launch (after about $n s)" || bad "the shell's Session did not show the running app"

    # T-363: the run follows the app's own Flatpak scope (the service logs the attach and the end).
    n=0; while ! journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a -q "$inst: attached app-flatpak-$sleeper_re-[0-9]*[.]scope" && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    [ "$n" -lt 20 ] && ok "the run attached the app's Flatpak scope (after about $n s)" || bad "no 'attached app-flatpak-$sleeper-N.scope' line for $inst in the journal"
    # RUY-855, RUY-1376 (limits): the cap (MemoryMax=90%, TasksMax=8192, ADR-019 memory pressure) is the
    # image's drop-in on the profile user's app.slice. Flatpak puts the game in its own scope, not in the
    # ruya-app service, so the check judges the slice and that the service and the scope are below it.
    slice_show="$(systemctl --user -M "$user@.host" show -p MemoryMax -p TasksMax -p ControlGroup app.slice </dev/null 2>&1 | cat)"
    printf '%s\n' "$slice_show" | judge_limits "app.slice's limits" "$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
    slice_cg="$(printf '%s\n' "$slice_show" | sed -n 's/^ControlGroup=//p')"
    app_scope="$(app_scope_names "$user" | head -1)"
    [ -n "$app_scope" ] && ok "the app's active scope: $app_scope" || bad "no active app-flatpak-$sleeper scope listed"
    for u in "$inst" "$app_scope"; do
        [ -n "$u" ] || continue
        unit_cg="$(systemctl --user -M "$user@.host" show -p ControlGroup "$u" </dev/null 2>&1 | cat | sed -n 's/^ControlGroup=//p')"
        judge_inside "$u" "$unit_cg" "$slice_cg"
    done
    # RUY-1250: the app idles and its scope is followed over the one connection to the manager.
    echo "--- an idle app starts nothing in its manager (RUY-1250)"
    quiet_window "$user" "30 s with the app idle"
    # T-435: no X server on the console, so Electron/Chromium must be told it is a Wayland session.
    systemctl --user -M "$user@.host" show -p Environment "$inst" </dev/null 2>&1 | cat | tr ' ' '\n' | grep -q "^XDG_SESSION_TYPE=wayland$" \
        && ok "the app got XDG_SESSION_TYPE=wayland (Electron picks Wayland)" || bad "the app has no XDG_SESSION_TYPE=wayland"
    # RUY-1481 (ADR-048 A15.3): a Type=notify unit of ruya-session app-run, started at app-run's READY with the
    # run's instance id, which names the run's own scope. The run's FLATPAK_USER_DIR and no NOTIFY_SOCKET
    # (RUY-1453) are app-run's to give its child (host-tested: app_run, spawner).
    unit_show="$(systemctl --user -M "$user@.host" show -p Type -p NotifyAccess -p TimeoutStartUSec -p Environment \
        -p UnsetEnvironment -p StatusText -p ExecStart "$inst" </dev/null 2>&1 | cat)"
    problem="$(printf '%s\n' "$unit_show" | app_unit_problem)"
    run_id="$(printf '%s\n' "$unit_show" | sed -n 's/^StatusText=instance=//p')"
    [ -z "$problem" ] && ok "the app's unit is Type=notify with ruya-session app-run, started with StatusText=instance=$run_id" \
        || bad "the app's unit: $(printf '%s' "$problem" | tr '\n' ';')"
    if [ -n "$run_id" ] && app_scope_names "$user" | grep -qxF "app-flatpak-$sleeper_unit-$run_id.scope"; then
        ok "the instance id app-run reported names the app's active scope app-flatpak-$sleeper-$run_id"
    else
        bad "no active scope app-flatpak-$sleeper-${run_id:-?} for the id app-run reported (scopes: $(app_scope_names "$user" | tr '\n' ' '))"
    fi
    # RUY-1495: the run attached exactly that scope (the watch read the same StatusText), and the journal says
    # whether the scope was active already when the id came with READY.
    att="$(journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | exact_attach "$inst" "app-flatpak-$sleeper_unit-$run_id.scope")"
    case "$att" in
        problem:*) bad "the run's attach (RUY-1495): ${att#problem: }" ;;
        *) ok "the run attached app-flatpak-$sleeper-$run_id, the scope its StatusText names ($att)" ;;
    esac
    # T-435: a second scope of the same app (as the Flatpak portal makes for an Electron zygote),
    # entered after the run attached its own; Stop must reach it too.
    extra_scope "$user" "app-flatpak-$sleeper_unit-4242.scope" 3001
    pgrep -u "$user" -f "sleep 3001" >/dev/null 2>&1 && ok "a second scope of the app runs (app-flatpak-$sleeper-4242)" || bad "could not start a second app scope"

    # T-459: the compositor asks which instance a window's client process belongs to (a pygame game's
    # window calls itself "python3.12"): the app's own process, in the run's scope and in the second
    # scope, answers the instance; a process of no app and pid 0 do not.
    echo "--- InstanceOfPid (T-459)"
    of_pid() { as_shell busctl --system call "$svc" "$path" "$ifc" InstanceOfPid u "$1"; }
    apid="$(pgrep -u "$user" -f "sleep 3000" | head -1)"
    case "$(of_pid "${apid:-0}")" in "ss \"ok\" \"$inst\"") ok "InstanceOfPid of the app's process ($apid): $inst";; *) bad "InstanceOfPid $apid: $(of_pid "${apid:-0}")";; esac
    xpid="$(pgrep -u "$user" -f "sleep 3001" | head -1)"
    case "$(of_pid "${xpid:-0}")" in "ss \"ok\" \"$inst\"") ok "InstanceOfPid in the second scope ($xpid): $inst";; *) bad "InstanceOfPid $xpid: $(of_pid "${xpid:-0}")";; esac
    case "$(of_pid 1)" in 'ss "not-found" ""') ok "InstanceOfPid 1: not-found";; *) bad "InstanceOfPid 1: $(of_pid 1)";; esac
    case "$(of_pid 0)" in 'ss "invalid" ""') ok "InstanceOfPid 0: invalid";; *) bad "InstanceOfPid 0: $(of_pid 0)";; esac

    echo "--- Launch refusals"
    case "$(launch "$sleeper" "$pid")" in 'ss "already-running" ""') ok "a second Launch: already-running";; *) bad "second Launch";; esac
    case "$(launch ${fixture_ns}.NotInstalled "$pid")" in 'ss "unknown-app" ""') ok "unknown-app";; *) bad "unknown app";; esac
    case "$(launch "$sleeper" zz9)" in 'ss "unknown-profile" ""') ok "an unknown profile: unknown-profile";; *) bad "unknown profile";; esac
    case "$(launch "$sleeper" root)" in 'ss "unknown-profile" ""') ok "root is not a profile: unknown-profile";; *) bad "profile root";; esac
    case "$(launch "$sleeper" ruya-shell)" in 'ss "unknown-profile" ""') ok "ruya-shell is not a profile: unknown-profile";; *) bad "profile ruya-shell";; esac
    case "$(launch "x;y" "$pid")" in 'ss "invalid" ""') ok "a bad app id: invalid";; *) bad "invalid app id";; esac
    case "$(stop_app nope.service)" in 's "unknown-instance"') ok "Stop of an unknown instance: unknown-instance";; *) bad "unknown instance";; esac

    # T-457: the Ruya Hub pauses the game. Freeze/Thaw of a running app of the signed-in profile:
    # the cgroup freezer of its unit and of both of its scopes (the run's and the second one above).
    echo "--- Freeze / Thaw (T-457)"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in (Freeze is for the signed-in profile)";; *) bad "SwitchTo $pid: $out";; esac
    scopes="$(app_scope_names "$user")"
    [ "$(echo "$scopes" | grep -c .)" -ge 2 ] && ok "the app has two active scopes: $(echo $scopes)" || bad "expected two active scopes, found: $scopes"
    case "$(freeze_app nope.service)" in 's "not-running"') ok "Freeze of an unknown instance: not-running";; *) bad "Freeze of an unknown instance";; esac
    # The shell's sweep (HubPause.qml) thaws a frozen game of the signed-in profile that it did not
    # freeze itself: a Freeze from this check is undone by the running shell, with no Thaw from here.
    case "$(freeze_app "$inst")" in 's "ok"') ok "Freeze behind the shell's back answered ok";; *) bad "Freeze (sweep)";; esac
    wait_sig "\"member\":\"FrozenChanged\".*$inst.*false" 15 && ok "the shell's sweep thawed it (FrozenChanged(false), no Thaw from the check)" || bad "the shell's sweep did not thaw a game it had not frozen"
    for u in "$inst" $scopes; do
        wait_fstate "$user" "$u" running 10
    done
    # The rest of Freeze/Thaw and the Stop of a frozen app run without the shell, whose sweep would
    # otherwise thaw every Freeze below; it starts again after the Stop section.
    # T-470: ruya-shell does not linger, so logind stops its manager 10 s (UserStopDelaySec) after the
    # compositor's session ends, and with it PipeWire and every profile's sound server (ruya-pulse@):
    # the Thaw's park-audio then failed ("Transport endpoint is not connected") and pw-dump answered
    # nothing. The manager lingers while the shell is stopped; the linger is taken back after the start.
    # The card stays its PipeWire's without the session (the group ruya-sound, RUY-2325): what is there now
    # must be there with the shell stopped.
    shell_cards="$(audio_probe 0 | sed -n 's/^cards=//p')"
    echo "    cards with the shell running: $shell_cards"
    freeze_ran=yes
    shell_away
    sleep 1; : > "$work/signals.log"   # the sweep's FrozenChanged lines must not satisfy the waits below
    # T-466: a sound client in a third scope of the app plays (silence) through the profile's own sound
    # server, so the Freeze below has a stream to park; its anon memory is the reclaim's yardstick.
    echo "--- the sound and the memory of a frozen app (T-466)"
    audio=0
    ppid="$(systemctl --user -M ruya-shell@.host show -p MainPID --value "ruya-pulse@$user.service" </dev/null 2>&1 | cat)"
    if ! command -v pw-dump >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
        echo "UNVERIFIED: pw-dump or python3 is missing: the parking of the sound was not checked"
    elif [ -z "$(audio_probe "${ppid:-0}")" ]; then
        echo "UNVERIFIED: the shell's PipeWire did not answer pw-dump with the shell stopped: the parking of the sound was not checked"
    else
        tone_scope "$user" "app-flatpak-$sleeper_unit-4444.scope"
        if wait_audio "$ppid" '^streams=[0-9]' 15; then
            audio=1
            tpid="$(pgrep -u "$user" -f ruya-check-tone | head -1)"
            ok "the app's sound client plays through ruya-pulse@$user (pid $ppid): $(audio_probe "$ppid" | grep '^stream=' | head -1)"
            audio_probe "$ppid" | grep -E '^(cards|silence)=' | sed 's/^/    /'
            # RUY-425: the OpenAL-like client in a fourth scope, frozen with the app.
            catchup_scope "$user" "app-flatpak-$sleeper_unit-4445.scope" "$work/catchup.log"
            n=0; until grep -q '^ready' "$work/catchup.log" 2>/dev/null || [ "$n" -ge 15 ]; do sleep 1; n=$((n + 1)); done
            cpid="$(sed -n 's/^ready .*pid=\([0-9]*\)$/\1/p' "$work/catchup.log")"
            [ -n "$cpid" ] && ok "the OpenAL-like sound client plays too: $(head -1 "$work/catchup.log")" \
                || bad "the OpenAL-like sound client did not start: $(head -3 "$work/catchup.log" | tr '\n' ' ')"
        else
            pgrep -u "$user" -f ruya-check-tone >/dev/null 2>&1 \
                && bad "the sound client runs but no output stream of ruya-pulse@$user (pid $ppid) is in the graph" \
                || echo "UNVERIFIED: the sound client did not start (no libpulse-simple.so.0?): the parking of the sound was not checked"
        fi
    fi
    anon0="$( [ "$audio" = 1 ] && anon_of "$tpid")"
    tfrozen="$(date +%s)"
    case "$(freeze_app "$inst")" in 's "ok"') ok "Freeze answered ok";; *) bad "Freeze";; esac
    for u in "$inst" $scopes; do
        assert_fstate "$user" "$u" frozen "$u is frozen" "after Freeze"
    done
    wait_sig "\"member\":\"FrozenChanged\".*$inst.*true" 10 && ok "FrozenChanged(true) arrived" || bad "no FrozenChanged(true)"
    running | grep -q '"frozen":{"type":"b","data":true}' && ok "ListRunning says frozen" || bad "ListRunning does not say frozen: $(running)"
    # The kernel's own word: the cgroup of the app's process reports itself frozen.
    spid="$(pgrep -u "$user" -f "sleep 3000" | head -1)"
    [ -n "$spid" ] && grep -q '^frozen 1$' "/sys/fs/cgroup$(cut -d: -f3 "/proc/$spid/cgroup")/cgroup.events" 2>/dev/null \
        && ok "the app's process is in a frozen cgroup (cgroup.events: frozen 1)" || bad "the app's process is not in a frozen cgroup"
    case "$(freeze_app "$inst")" in 's "ok"') ok "a second Freeze is ok";; *) bad "second Freeze";; esac
    slog() { journalctl -u ruya-session -b --no-pager -o cat --since "@$tfrozen" 2>/dev/null; }
    if [ "$audio" = 1 ]; then
        # ruya-session runs `ruya-devices --park-audio` in ruya-shell's manager; the profile's lasting output
        # points at ruya-silence and is linked to it alone, so the sound card has nothing to play (ADR-074).
        n=0; until slog | grep -a -q "park-audio $user frozen=\[$sleeper\].*: done" || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
        slog | grep -a "park-audio $user" | tail -1 | sed 's/^/    /'
        [ "$n" -lt 20 ] && ok "ruya-session parked the sound of $user (journal: park-audio ... done)" || bad "no 'park-audio $user frozen=[$sleeper] ... done' line in ruya-session's journal"
        wait_audio "$ppid" '^output=[0-9]+ target=ruya-silence parked=yes links=ruya-silence$' 15 \
            && ok "the frozen app's profile is parked: its output targets ruya-silence and is linked to it alone" \
            || bad "the frozen app's profile is not parked: $(audio_probe "$ppid" | tr '\n' ' ')"
        streams_stay "while it is frozen"
        cards="$(audio_probe "$ppid" | sed -n 's/^cards=//p')"
        if [ -z "$cards" ] && [ -z "$shell_cards" ]; then
            echo "UNVERIFIED: the machine has no sound card: the card's suspend was not seen"
        elif [ -z "$cards" ]; then
            bad "the sound card is gone with the shell stopped (with it: $shell_cards)"
        else
            # WirePlumber suspends an idle sink after 5 s.
            wait_audio "$ppid" '^cards=([^,]*:suspended,?)+$' 15 \
                && ok "the sound card suspends with the frozen app's profile parked ($cards before)" \
                || bad "the sound card does not suspend: $(audio_probe "$ppid" | grep '^cards=')"
        fi
    fi
    # The memory: 30 s after the Freeze (RECLAIM_AFTER) the service asks for memory.reclaim, when swap
    # is active (T-465's zram); without swap it says so and leaves the memory.
    n=0; until slog | grep -a -q "$inst: memory reclaim\|$inst: no swap is active" || [ "$n" -ge 50 ]; do sleep 1; n=$((n + 1)); done
    line="$(slog | grep -a "$inst: memory reclaim\|$inst: no swap is active" | head -1)"; echo "    $line"
    if systemctl list-units --type=swap --state=active --plain --no-legend </dev/null 2>/dev/null | grep -q '[.]swap'; then
        case "$line" in *"memory reclaim done"*) ok "the frozen app's memory was reclaimed (swap active)";; *) bad "no 'memory reclaim done' for $inst within 50 s: $line";; esac
        # The line is logged when the reclaim ends, so its time is at least the reclaim's start.
        t_reclaim="$(journalctl -u ruya-session -b --no-pager -o short-unix --since "@$tfrozen" 2>/dev/null | grep -a "$inst: memory reclaim" | head -1 | cut -d. -f1)"
        [ -n "$t_reclaim" ] && [ "$(( t_reclaim - tfrozen ))" -ge 30 ] && ok "not before RECLAIM_AFTER: $(( t_reclaim - tfrozen )) s after the Freeze" || bad "the reclaim came ${t_reclaim:+$(( t_reclaim - tfrozen )) s }after the Freeze (expected at least 30 s)"
        if [ "$audio" = 1 ] && [ -n "$anon0" ]; then
            anon1="$(anon_of "$tpid")"
            [ -n "$anon1" ] && [ "$anon1" -lt "$anon0" ] && ok "the frozen sound client's anon memory dropped: $anon0 -> $anon1 bytes" \
                || bad "the frozen sound client's anon memory did not drop: $anon0 -> ${anon1:-?} bytes"
        fi
    else
        case "$line" in *"no swap is active"*) ok "no swap: the service leaves the memory (journal: no swap is active)";; *) bad "no swap, and no 'no swap is active' line for $inst: $line";; esac
    fi
    # The Thaw's restore runs in ruya-shell's manager: it must still be there, 30 s after the shell stopped.
    systemctl is-active --quiet "user@$uid.service" && ok "ruya-shell's manager still runs with the shell stopped (it lingers)" \
        || bad "ruya-shell's manager is gone with the shell stopped: the restore below has nowhere to run"
    case "$(thaw_app "$inst")" in 's "ok"') ok "Thaw answered ok";; *) bad "Thaw";; esac
    for u in "$inst" $scopes; do
        wait_fstate "$user" "$u" running 5
    done
    wait_sig "\"member\":\"FrozenChanged\".*$inst.*false" 10 && ok "FrozenChanged(false) arrived" || bad "no FrozenChanged(false)"
    if [ "$audio" = 1 ]; then
        # The Thaw takes the target away, so the output follows the console's default again. "No target" is the
        # key deleted (target=) or a null value (target=null): ruya-devices deletes it, yet 0.0.67 showed
        # target=null after the Thaw (who writes it is not known yet: Inbox). Without a card the default is
        # ruya-silence itself.
        wait_audio "$ppid" '^output=[0-9]+ target=(null)? parked=no links=[^,]+$' 15 \
            && ok "the thawed app's profile is unparked: its output has no target and one link" \
            || bad "the thawed app's profile was not unparked: $(audio_probe "$ppid" | tr '\n' ' ')"
        if [ -n "$cards" ]; then
            wait_audio "$ppid" "^output=[0-9]+ .* links=($(echo "$cards" | sed 's/:[^,]*//g; s/,/|/g'))\$" 15 \
                && ok "its output plays on the sound card again" || bad "its output is not linked to the card: $(audio_probe "$ppid" | grep '^output=')"
        fi
        streams_stay "after the Thaw"
        audio_probe "$ppid" | grep -qx 'silence=yes' && ok "ruya-silence is there still: it is permanent" || bad "the sink ruya-silence is gone"
        audio_probe "$ppid" | grep -E '^(stream|output)=' | sed 's/^/    /'
        # RUY-425: frozen far longer than the server's 5 s idle limit, the OpenAL-like client is asked for
        # about 5 s of sound for the freeze, and with the 3 s it counts after the thaw and some slack at most
        # 12 s; it keeps playing and libpulse does not abort. Unpaused it was asked for the whole freeze's
        # worth plus those 3 s (0.0.70 in the VM: 34 s of sound for a 31 s freeze unpaused, 8.0 s paused).
        if [ -n "${cpid:-}" ]; then
            n=0; until grep -q '^gap=' "$work/catchup.log" || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
            line="$(grep '^gap=' "$work/catchup.log" | head -1)"; echo "    $line"
            gap="$(echo "$line" | sed -n 's/^gap=\([0-9]*\).*/\1/p')"
            got="$(echo "$line" | sed -n 's/.* catchup=\([0-9]*\) .*/\1/p')"
            per="$(echo "$line" | sed -n 's/.* per_s=\([0-9]*\)$/\1/p')"
            if [ -z "$gap" ] || [ -z "$got" ] || [ -z "$per" ]; then
                bad "the OpenAL-like client reported no catch-up after the Thaw: $(tail -3 "$work/catchup.log" | tr '\n' ' ')"
            else
                [ "$gap" -ge 20 ] && ok "the OpenAL-like client was frozen for $gap s (more than the 5 s idle limit)" || bad "the OpenAL-like client's gap was only $gap s"
                [ "$got" -le $(( per * 12 )) ] \
                    && ok "in the 3 s after the thaw it was asked for $got bytes ($(( got * 10 / per / 10 )).$(( got * 10 / per % 10 )) s of sound; unpaused about $(( (gap + 3) * per )))" \
                    || bad "at the thaw it was asked for $got bytes: $(( got / per )) s of sound for a $gap s freeze (the stream was not paused)"
            fi
            sleep 7
            kill -0 "$cpid" 2>/dev/null && ok "the OpenAL-like client still runs after the thaw" \
                || bad "the OpenAL-like client is gone after the thaw: $(tail -3 "$work/catchup.log" | tr '\n' ' ')"
            grep -a -q -e "Assertion" -e "write_failed" "$work/catchup.log" \
                && bad "libpulse complained: $(grep -a -e "Assertion" -e "write_failed" "$work/catchup.log" | head -2 | tr '\n' ' ')" \
                || ok "no write failure and no libpulse assertion"
            a1="$(sed -n 's/^alive asked=//p' "$work/catchup.log" | tail -1)"; sleep 6
            a2="$(sed -n 's/^alive asked=//p' "$work/catchup.log" | tail -1)"
            [ -n "$a1" ] && [ -n "$a2" ] && [ "$a2" -gt "$a1" ] && ok "and it keeps being asked for sound (it plays): $a1 -> $a2 bytes" \
                || bad "the OpenAL-like client is not asked for sound after the thaw: ${a1:-?} -> ${a2:-?}"
            kill "$cpid" 2>/dev/null
        fi
    fi
    # RUY-593 (RUY-585): a Freeze followed at once by a Thaw never reaches RECLAIM_AFTER, so no reclaim
    # runs for it: after 35 s the journal has no 'memory reclaim' line for this freeze and the app runs on.
    # If the thaw happened to land while a reclaim thread was queued, its refusal is logged with the
    # wording of StartRefusal::Cancelled (spawner.rs); that line is shown when it is there, not required.
    echo "--- a freeze thawed at once runs no reclaim (RUY-593)"
    tquick="$(date +%s)"
    slog2() { journalctl -u ruya-session -b --no-pager -o cat --since "@$tquick" 2>/dev/null; }
    case "$(freeze_app "$inst")" in 's "ok"') ok "the quick Freeze answered ok";; *) bad "quick Freeze";; esac
    case "$(thaw_app "$inst")" in 's "ok"') ok "the quick Thaw answered ok";; *) bad "quick Thaw";; esac
    n=0; until [ "$n" -ge 35 ]; do sleep 1; n=$((n + 1)); done   # RECLAIM_AFTER (30 s) plus the tick and the thread
    slog2 | grep -a "$inst: no reclaim, the app was thawed before it started" | head -1 | sed 's/^/    /'
    # Without swap a wrong reclaim logs 'no swap is active' instead, so both lines count (review).
    slog2 | grep -a -q "$inst: memory reclaim\|$inst: no swap is active" && bad "a reclaim ran for a freeze that was thawed at once: $(slog2 | grep -a "$inst: memory reclaim\|$inst: no swap is active" | head -1)" || ok "no reclaim line for the freeze thawed at once"
    for u in "$inst" $scopes; do
        wait_fstate "$user" "$u" running 5
    done
    kill -0 "$(pgrep -u "$user" -f "sleep 3000" | head -1)" 2>/dev/null && ok "the app's process runs on" || bad "the app's process is gone after the quick Freeze and Thaw"
    # T-165 (RUY-87): a profile that leaves has its apps frozen. ruya-session follows Profiles1's
    # ActiveProfile: the Lock freezes the running app of $pid, its unit and every active scope (the
    # dashed app id of RUY-546, whose scopes are named with \x2d). Before, nothing was frozen (RUY-539).
    echo "--- a profile that leaves has its apps frozen (T-165)"
    : > "$work/signals.log"   # the FrozenChanged lines above must not satisfy the wait below
    tlock="$(date +%s)"
    lscopes="$(app_scope_names "$user")"
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    wait_sig "\"member\":\"FrozenChanged\".*$inst.*true" 15 && ok "the Lock froze the app: FrozenChanged(true), no Freeze from the check" \
        || bad "no FrozenChanged(true) within 15 s of the Lock"
    for u in "$inst" $lscopes; do
        assert_fstate "$user" "$u" frozen "$u is frozen after the Lock" "after the Lock"
    done
    [ "$(echo "$lscopes" | grep -c .)" -ge 2 ] && ok "the dashed id's scopes (named with \\x2d) were checked: $(echo $lscopes)" || bad "expected at least two active scopes of $sleeper before the Lock, found: $lscopes"
    running | grep -q '"frozen":{"type":"b","data":true}' && ok "ListRunning says frozen while locked" || bad "ListRunning does not say frozen while locked: $(running)"
    journalctl -u ruya-session -b --no-pager -o cat --since "@$tlock" 2>/dev/null | grep -a -q "froze $inst: its profile is not signed in" \
        && ok "journal: froze $inst: its profile is not signed in" || bad "no 'froze $inst' line in the journal after the Lock"
    case "$(freeze_app "$inst")" in 's "not-allowed"') ok "Freeze with nobody signed in: not-allowed";; *) bad "Freeze while locked";; esac
    case "$(thaw_app "$inst")" in 's "not-allowed"') ok "Thaw with nobody signed in: not-allowed";; *) bad "Thaw while locked";; esac
    assert_fstate "$user" "$inst" frozen "and it stays frozen" "after the refused Thaw"
    # The reply status decides, not busctl's exit code: a wrong or missing PIN is a successful call
    # (RUY-441). An empty PIN on a PIN profile answers "pin-required" (0.0.78), a stale one "wrong-pin".
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in again";; *) bad "SwitchTo $pid after the Lock: $out";; esac
    # The service thaws nothing at a sign-in: the shell's sweep does (it is stopped here), so a Thaw from
    # the check stands in for it.
    sleep 2
    assert_fstate "$user" "$inst" frozen "signed in again: still frozen until the shell's Thaw" "after the sign-in"
    case "$(thaw_app "$inst")" in 's "ok"') ok "Thaw after the sign-in: ok";; *) bad "Thaw after the sign-in";; esac
    for u in "$inst" $lscopes; do
        wait_fstate "$user" "$u" running 5
    done
    # Frozen again for the Stop below: it must thaw first, so the app quits on its SIGTERM ("quit",
    # not "killed" after the grace time).
    case "$(freeze_app "$inst")" in 's "ok"') ok "frozen again before Stop";; *) bad "Freeze before Stop";; esac

    echo "--- Stop"
    sleep 1; : > "$work/signals.log"   # the Freeze and Thaw lines above must not count for the Stop's order
    t0="$(date +%s)"
    case "$(stop_app "$inst")" in 's "ok"') ok "Stop answered ok";; *) bad "Stop";; esac
    wait_sig "\"member\":\"AppExited\".*$sleeper.*\"quit\"" 20 && ok "AppExited with reason quit after $(( $(date +%s) - t0 )) s" || bad "no AppExited quit within 20 s"
    judge_stop_order "$work/signals.log" "$inst"
    gone "sleep 3000" && ok "Stop ended the app itself, not only the unit (its scope is gone)" || bad "the app's process is still there after Stop"
    journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a -q "$inst: scope gone" \
        && ok "the run ended with its scope (journal: scope gone)" || bad "no 'scope gone' line for $inst in the journal"
    # RUY-23: the sleeper burned CPU in its scope, so a run that read nothing from the user scope
    # (CPUUsageNSec) ends with "cpu 0 ms" and fails here.
    cpu="$(journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a "$inst: scope gone, cpu" | tail -1 | sed -n 's/.* cpu \([0-9][0-9]*\) ms.*/\1/p')"
    [ "${cpu:-0}" -gt 0 ] && ok "the run read CPU from its user scope: $cpu ms (journal: scope gone, cpu)" || bad "scope gone, cpu ${cpu:-?} ms: no CPU was read from the user scope"
    gone "sleep 3001" && ok "Stop ended the app's second scope too (T-435)" || bad "the second app-flatpak-$sleeper scope survived Stop"
    no_scopes_left "$user" "no app-flatpak-$sleeper scope is left after Stop, not even a failed one" "an app-flatpak-$sleeper scope is still listed after Stop (active or failed)"
    running | grep -q "$inst" && bad "ListRunning still lists it" || ok "ListRunning is empty again"
    grep -a -q "session-probe: appExited $sleeper 0 quit\|session-probe: appExited $sleeper -\?[0-9]* quit" "$work/probe.log" && ok "the shell saw appExited quit" || bad "the shell did not see appExited quit"
    systemctl start ruya-compositor@tty1 && { stopped_compositor=no; ok "the shell is started again"; } || bad "systemctl start ruya-compositor@tty1"
    # The linger goes back once the shell's seat session holds the manager again.
    wait_seat
    [ "$enabled_linger" = no ] || loginctl disable-linger ruya-shell
    enabled_linger=no

    echo "--- an app that exits non-zero"
    out="$(launch "$crasher" "$pid")"; inst2="$(echo "$out" | unit_of)"
    [ -n "$inst2" ] && ok "Launch of the crasher: $inst2" || bad "Launch crasher: $out"
    wait_sig "\"member\":\"AppExited\".*$crasher" 30 && ok "AppExited arrived" || bad "no AppExited for the crasher"
    line="$(grep -E "\"member\":\"AppExited\".*$crasher" "$work/signals.log" | head -1)"
    echo "$line" | grep -q '"crashed"' && echo "$line" | grep -q ',3,' && ok "reason crashed, exit code 3" || bad "crasher exit: $line"

    # RUY-568: an app that reaches running after its profile left is frozen then. Launch, Lock at once
    # (before the unit reports started when the VM is slow enough), expect it frozen. When the app
    # starts before the Lock, the Lock itself freezes it (the step above): the unit tests carry the
    # starting case (`an_app_that_reaches_running_after_its_profile_left_is_frozen_then`), this step
    # proves the whole path ends frozen and says which of the two happened.
    echo "--- an app launched, then its profile leaves at once, is frozen (RUY-568)"
    : > "$work/signals.log"
    out="$(launch "$sleeper" "$pid")"; instl="$(echo "$out" | unit_of)"
    [ -n "$instl" ] && ok "Launch: $instl" || bad "Launch for the early Lock: $out"
    tlock2="$(date +%s)"
    busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
    # ListRunning tells the race: an instance still `starting` after the Lock was won by the Lock.
    if running | grep -q '"starting"'; then
        echo "note: the app was still starting after the Lock (the race was won)"
    else
        echo "note: the app was already running when the Lock came; the Lock froze it (unit tests carry the starting case)"
    fi
    wait_sig "\"member\":\"AppStarted\".*$sleeper" 30 && ok "AppStarted arrived" || bad "no AppStarted within 30 s"
    wait_sig "\"member\":\"FrozenChanged\".*$instl.*true" 15 && ok "FrozenChanged(true) for the app launched before the Lock" \
        || bad "no FrozenChanged(true) within 15 s for $instl"
    assert_fstate "$user" "$instl" frozen "$instl is frozen (FreezerState)" "after the early Lock"
    journalctl -u ruya-session -b --no-pager -o cat --since "@$tlock2" 2>/dev/null | grep -a -q "froze $instl: its profile is not signed in" \
        && ok "journal: froze $instl: its profile is not signed in" || bad "no 'froze $instl' line in the journal"
    out="$(sign_in "$pid")"
    case "$out" in 'suu "ok"'*) ok "$pid signed in again";; *) bad "SwitchTo $pid after the early Lock: $out";; esac
    case "$(stop_app "$instl")" in 's "ok"') ok "Stop of the frozen app answered ok";; *) bad "Stop of $instl";; esac
    wait_sig "\"member\":\"AppExited\".*$sleeper" 20 && ok "AppExited arrived" || bad "no AppExited after the Stop"

    echo "--- an app killed from outside (SIGKILL to its own scope; a second scope of it is left over)"
    attached() { journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a "$1: attached app-flatpak-$sleeper_re-"; }
    a0="$(attached "ruya-app-$user-$sleeper.service" | wc -l)"
    out="$(launch "$sleeper" "$pid")"; inst3="$(echo "$out" | unit_of)"
    [ -n "$inst3" ] && ok "Launch: $inst3" || bad "Launch for the kill: $out"
    n0="$(grep -c "\"member\":\"AppStarted\"" "$work/signals.log")"
    n=0; while [ "$(grep -c "\"member\":\"AppStarted\"" "$work/signals.log")" -le "$n0" ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    # The run attaches its scope (a new "attached" line for this unit name).
    n=0; until [ "$(attached "$inst3" | wc -l)" -gt "$a0" ] || [ "$n" -ge 20 ]; do sleep 1; n=$((n + 1)); done
    # The scope's name, without the " (active at READY)" the line ends with since RUY-1495.
    own="$(attached "$inst3" | tail -1 | sed 's/.*attached //; s/ .*//')"
    echo "attached: $own"
    case "$own" in "app-flatpak-$sleeper_unit-"*.scope) ok "the run attached $own";; *) bad "no new attached scope for $inst3";; esac
    extra_scope "$user" "app-flatpak-$sleeper_unit-4343.scope" 3002
    pgrep -u "$user" -f "sleep 3002" >/dev/null 2>&1 && ok "a second scope of the app runs (app-flatpak-$sleeper-4343)" || bad "could not start a second app scope"
    systemctl --user -M "$user@.host" kill --signal=SIGKILL --kill-whom=all "$own" </dev/null 2>&1 | cat
    n=0; while [ "$(grep -c "\"member\":\"AppExited\".*$sleeper" "$work/signals.log")" -lt 2 ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    line="$(grep -E "\"member\":\"AppExited\".*$sleeper" "$work/signals.log" | tail -1)"
    echo "$line" | grep -q '"killed"' && ok "a SIGKILL from the system: reason killed" || bad "killed exit: $line"
    gone "sleep 3000" && ok "its process is gone" || bad "the process survived"
    gone "sleep 3002" && ok "the end of the run stopped the app's left-over scope (T-435 sweep)" || bad "the left-over app-flatpak-$sleeper-4343 scope survived the run's end"
    no_scopes_left "$user" "no app-flatpak-$sleeper scope is listed after the run ended, not even a failed one" "an app-flatpak-$sleeper scope is still listed after the run ended"

    # T-472 (decided, 03 "Launch", Sound): ruya-shell does not linger. With the shell down past logind's
    # UserStopDelaySec (10 s) its manager ends, and with it PipeWire and every profile's ruya-pulse@
    # server; a game ends with the compositor anyway (it is a Wayland client of it), and its relaunch
    # must have its sound server again. No app runs here: the sleeper is no Wayland client and would
    # outlive the shell.
    echo "--- the shell down for 20 s: its manager ends, a relaunch gets its sound server back (T-472)"
    [ "$(loginctl show-user ruya-shell -p Linger --value 2>/dev/null)" = no ] && ok "ruya-shell does not linger" \
        || bad "ruya-shell lingers ($(loginctl show-user ruya-shell -p Linger 2>&1)): its WirePlumber would probe the card while logind writes its ACL"
    t0="$(date +%s)"
    stopped_compositor=yes
    systemctl stop ruya-compositor@tty1 && ok "the shell is stopped" || bad "systemctl stop ruya-compositor@tty1"
    n=0; while systemctl is-active --quiet "user@$uid.service" && [ "$n" -lt 25 ]; do sleep 1; n=$((n + 1)); done
    systemctl is-active --quiet "user@$uid.service" && bad "ruya-shell's manager still runs 25 s after the shell stopped" \
        || ok "ruya-shell's manager ended $(( $(date +%s) - t0 )) s after the shell stopped (UserStopDelaySec)"
    [ -e "/run/ruya-pulse/$user/native" ] && bad "ruya-pulse@$user's socket outlived the manager" || ok "ruya-pulse@$user ended with the manager"
    n="$(( $(date +%s) - t0 ))"; [ "$n" -lt 20 ] && sleep "$(( 20 - n ))"
    systemctl start ruya-compositor@tty1 && { stopped_compositor=no; ok "the shell is started again after $(( $(date +%s) - t0 )) s"; } || bad "systemctl start ruya-compositor@tty1"
    wait_seat
    systemctl is-active --quiet "user@$uid.service" && ok "ruya-shell's manager is back with the shell's seat session" || bad "ruya-shell's manager did not come back with the shell"

    echo "--- Launch while the unit of an earlier run is gone: a fresh launch works again"
    out="$(launch "$sleeper" "$pid")"; inst4="$(echo "$out" | unit_of)"
    [ -n "$inst4" ] && ok "Launch again: $inst4" || bad "Launch again: $out"
    wait_sig "\"member\":\"AppStarted\".*$sleeper.*" 30 >/dev/null
    # T-472: the Launch after the manager came back started the profile's sound server again.
    n=0; until [ "$(systemctl --user -M ruya-shell@.host is-active "ruya-pulse@$user.service" </dev/null 2>&1 | cat)" = active ] \
        && [ -S "/run/ruya-pulse/$user/native" ] || [ "$n" -ge 10 ]; do sleep 1; n=$((n + 1)); done
    [ "$n" -lt 10 ] && ok "the relaunch started ruya-pulse@$user again and its socket listens" \
        || bad "no ruya-pulse@$user after the relaunch: $(systemctl --user -M ruya-shell@.host is-active "ruya-pulse@$user.service" </dev/null 2>&1 | cat)"
    systemctl --user -M "$user@.host" show -p Environment "$inst4" </dev/null 2>&1 | cat | grep -q "PULSE_SERVER=unix:/run/ruya-pulse/$user/native" \
        && ok "the relaunched app got PULSE_SERVER for it" || bad "the relaunched app has no PULSE_SERVER"

    echo "--- deleting a profile whose manager lingers and whose app runs"
    if [ "$created" = 1 ]; then
        # The Freeze section signed this profile in; the active profile cannot be deleted.
        busctl --system call "$psvc" "$ppath" "$psvc" Lock >/dev/null
        out="$(busctl --system call "$psvc" "$ppath" "$psvc" DeleteProfile sss "$admin" 1234 "$pid")"
        echo "$out"
        case "$out" in 'suu "ok"'*) ok "DeleteProfile answered ok";; *) bad "DeleteProfile: $out";; esac
        id "$user" >/dev/null 2>&1 && bad "the Unix user $user still exists" || ok "the Unix user $user is gone"
        [ -e "/var/lib/systemd/linger/$user" ] && bad "the linger file is still there" || ok "the linger file is gone"
    else
        echo "(the profile was there before the check: not deleted)"
        stop_app "$inst4" >/dev/null
    fi
    kill "$mon" 2>/dev/null
    pkill -f "probe[.]qml" 2>/dev/null
    drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" "$rt" && flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    echo "--- journal of the service (warnings)"
    journalctl -u ruya-session -b --no-pager -p warning | tail -5
    ;;
esac
# RUY-404: after a failure in the Freeze part, the last park-audio line of ruya-session's journal once more.
if [ "$fail" != 0 ] && [ "${freeze_ran:-no}" = yes ]; then
    echo "--- last park-audio line of ruya-session (a check of the Freeze part failed)"
    journalctl -u ruya-session -b --no-pager -o cat 2>/dev/null | grep -a "park-audio" | tail -1 | sed 's/^/    /'
fi
[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$fail"
