#!/usr/bin/env bash
# modes: check unit bus life versions uninstall door cut after
# needs: profile versions uninstall door cut after
# Checks ruya-saves, org.ruyaos.Saves1 (ADR-067, 08-saves.md section 4.1, RUY-2243), and the runs ruya-session makes for it
# (RUY-146) inside a running VM or on the Dell, as root; `cut` in the QEMU VM alone. The last five modes need a
# signed-in profile and install two test apps of their own, whose data and versions they remove; no other save is
# written. Modes:
#   check  (default) unit, bus and life
#   unit   the unit as systemd reads it: User=ruya-saves, which is in no other group, no capability, NoNewPrivileges,
#          PrivateNetwork, AF_UNIX alone, ProtectSystem=strict with no ReadWritePaths, MemoryMax=512M; it is not enabled;
#          its exposure is at most 1.6
#   bus    ruya-shell reads and may not call what is ruya-session's; ruya-platform (the saves door, RUY-2208) calls the
#          seven methods it forwards, not DeleteVersion and nothing of ruya-session's; ruya-library and nobody call nothing
#   life   a call starts it; with another profile it answers `again`, ends, and the call after that finds a new process;
#          with nobody signed in it ends; 60 switches in a row on a busy machine are no fault and lose no answer.
#          ruya-session is stopped meanwhile (it would sign the real profile in again); it adopts the apps that run
#          when it starts
#   versions  a game that ends gets a version (played, crashed), one that runs or is paused gets none; a launch stops the
#          version run of its own app, by its unit; what that run can write; a restarted ruya-saves is told who is
#          signed in; Steam's folder is not opened
#   uninstall  "Also delete saved data" (RUY-2244): ruya-store's uninstall without it leaves an app's data and versions; with
#          it, right after the game ended, they are gone in two homes, one of them without a folder of the app, and none
#          comes back; another app's versions stay. The second home is a folder that this mode makes and removes
#   door   who is refused at the saves door, Platform1.SavesManage (RUY-2208): the ROM Manager and a third-party app, both
#          launched by the console and called on their own connections, get `not-allowed` from every member, whatever the
#          arguments; when ruya-saves starts again (the door then tells its app to read everything again) neither hears a
#          signal of it. The admitted side needs the Saves app in the image (RUY-2214): host tests until then. It sources
#          vm-platform-check.sh, which must be next to it with its helpers, as the queue copies them
#   cut    a power cut during a game, first half: a game with one version is started again and saves, then THE MACHINE GOES
#          OFF without a sync (sysrq o), 3 s after the result. QEMU ends; boot the same disk again, without a snapshot,
#          and run the second half. On any other machine (its DMI vendor is not QEMU) it changes nothing and exits 2:
#              .\scripts\vm-queue.ps1 -Checks "vm-saves-check.sh cut"
#              .\scripts\vm-queue.ps1 -NoFresh -Checks "vm-saves-check.sh after"
#   after  the second half: the sign-in made a `found` version of what the game saved, and the `played` one is still there
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-saves-check.sh root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-saves-check.sh
set -u
mode="${1:-check}"
# Overridable for the host tests (test-vm-checks.sh).
wait_s="${SAVES_WAIT:-10}"
switches="${SAVES_SWITCHES:-60}"
load="${SAVES_LOAD:-$(($(nproc) + 2))}"  # busy loops beside the switches
run_s="${SAVES_RUN_WAIT:-60}"
big="${SAVES_BIG:-209715200}"
unit=ruya-saves.service
user=ruya-saves
dest=org.ruyaos.Saves1
opath=/org/ruyaos/Saves1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"   # lib/ is under it (the queue copies it there)
. "$here/lib/vm-wait.sh"
fixture_ns=test.ruyaos.fixture
game=${fixture_ns}.TestSavesGame    # saves at every start, and again when it is asked to quit
other=${fixture_ns}.TestSavesOther  # the same, for "another app"
rt=${fixture_ns}.TestSavesRuntime
remote=ruyaos-saves-test
second=ruya-saves-check  # the second home of `uninstall`, of a user id that nobody has
second_uid=61999
work="${SAVES_WORK:-/var/lib/ruya-saves-test}"
homes="${SAVES_HOMES:-/var/home}"
cgroups="${SAVES_CGROUPS:-/sys/fs/cgroup}"
shm="${SAVES_SHM:-/dev/shm}"
proc="${SAVES_PROC:-/proc}"
sysrq="${SAVES_SYSRQ:-/proc/sysrq-trigger}"
vendor="${SAVES_VENDOR:-/sys/class/dmi/id/sys_vendor}"
steam=com.valvesoftware.Steam
no_id=ffffffffffffffffffffffffffffffff  # of the form of a game's and a version's id, and nobody's
stores=.local/state/ruyaos/saves
deploys="${SAVES_DEPLOYS:-/var/lib/flatpak/app}"
fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# expect <label> <output> <extended regex>
expect() { if echo "$2" | grep -qE "$3"; then pass "$1"; else bad "$1: '$(echo "$2" | head -3 | tr '\n' ' ')' has no '$3'"; fi; }
# call <user> <method> [signature arguments...]: the reply or the error, as that user
call() {
    local who="$1"
    shift
    setpriv --reuid="$who" --regid="$who" --init-groups -- busctl --system call "$dest" "$opath" "$dest" "$@" 2>&1 | tr -d '\r'
}
# sign_in <profile>: SignedIn with no app running and none skipped
sign_in() { call root SignedIn sasas "$1" 0 0; }
pid() { systemctl show "$unit" -p MainPID --value 2>&1 | tr -d '\r'; }
# ended <pid>: whether that process is the unit's no longer, within $wait_s
ended() {
    local i=0
    while [ "$i" -lt "$((wait_s * 5))" ]; do
        [ "$(pid)" != "$1" ] && return 0
        sleep 0.2
        i=$((i + 1))
    done
    return 1
}

check_unit() {
    local out props want
    echo "--- unit: ruya-saves as systemd reads it"
    out="$(id -nG "$user" 2>&1 | tr -d '\r')"
    if [ "$out" = "$user" ]; then pass "$user exists and is in no other group"; else bad "$user's groups are '$out', want only $user"; fi
    props="$(systemctl show "$unit" -p User -p CapabilityBoundingSet -p AmbientCapabilities -p NoNewPrivileges -p PrivateNetwork \
        -p RestrictAddressFamilies -p MemoryMax -p ProtectSystem -p ReadWritePaths -p StateDirectory -p UnitFileState 2>&1 | tr -d '\r')"
    for want in "User=$user" "CapabilityBoundingSet=" "AmbientCapabilities=" "NoNewPrivileges=yes" "PrivateNetwork=yes" \
        "RestrictAddressFamilies=AF_UNIX" "MemoryMax=536870912" "ProtectSystem=strict" "ReadWritePaths=" "StateDirectory=" "UnitFileState=static"; do
        if echo "$props" | grep -qxF "$want"; then pass "the unit has $want"; else bad "the unit lacks $want: '$(echo "$props" | grep "^${want%%=*}=")'"; fi
    done
    out="$(systemd-analyze security "$unit" --no-pager 2>&1 | tr -d '\r' | grep -i 'overall exposure')"
    echo "    $out"
    if echo "$out" | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+$/) { found = 1; exit !($i <= 1.6) } } END { if (!found) exit 1 }'; then
        pass "its exposure is at most 1.6"
    else bad "its exposure is over 1.6, or not known: '$out'"; fi
}

check_bus() {
    local who what
    echo "--- bus: who may call"
    expect "ruya-shell may read" "$(call ruya-shell ListGames suu vm-saves-check 0 1)" '^suaa\{sv\}aa\{sv\}a\{sv\} "no-profile" 0 0 0 0$'
    for what in "SignedIn sasas x 0 0" "AppStarted ss x org.example.A" "AppEnded ssb x org.example.A true" "TakeRun s x" \
        "PutResult ssay x failed 0" "Forget s org.example.A"; do
        # shellcheck disable=SC2086  # the words of one call
        expect "ruya-shell may not call ${what%% *}" "$(call ruya-shell $what)" 'Access denied|AccessDenied|not permitted|not-allowed'
    done
    # The saves door (RUY-2208): exactly what it forwards.
    for what in "ListGames suu x 0 1" "ListSlots ssuu x $no_id 0 1" "ListVersions ssuu x $no_id 0 1" "ListDamaged ssuu x org.example.A 0 1" \
        "ListJobs s x" "Keep ss x $no_id" "SetKept ssb x $no_id true"; do
        # shellcheck disable=SC2086  # the words of one call
        expect "ruya-platform may call ${what%% *}" "$(call ruya-platform $what)" '"no-profile"'
    done
    for what in "DeleteVersion ss x $no_id" "SignedIn sasas x 0 0" "Forget s org.example.A"; do
        # shellcheck disable=SC2086  # the words of one call
        expect "ruya-platform may not call ${what%% *}" "$(call ruya-platform $what)" 'Access denied|AccessDenied|not permitted'
    done
    for who in ruya-library nobody; do
        expect "$who may not call it" "$(call "$who" ListGames suu vm-saves-check 0 1)" 'Access denied|AccessDenied|not permitted'
    done
}

check_life() {
    local out old new i pids
    echo "--- life: a call starts it, and it ends with its profile"
    # It tells every new ruya-saves who is really signed in.
    systemctl stop ruya-session.service || { bad "cannot stop ruya-session"; return; }
    trap 'systemctl start ruya-session.service' EXIT
    # Whoever is signed in: out of the way.
    old="$(pid)"
    expect "nobody signs in" "$(sign_in "")" '^s "ok"$'
    if [ "$old" = 0 ] || ended "$old"; then pass "with nobody signed in it ends"; else bad "with nobody signed in it still runs"; fi
    expect "a call starts it" "$(sign_in vm-saves-a)" '^s "ok"$'
    old="$(pid)"
    if [ "$old" -gt 0 ] 2>/dev/null; then pass "it runs as $old"; else bad "it has no process: '$old'"; fi
    expect "the same profile again is no switch" "$(sign_in vm-saves-a)" '^s "ok"$'
    if [ "$(pid)" = "$old" ]; then pass "and the process is the same"; else bad "the same profile ended the process"; fi
    expect "it holds that profile" "$(call ruya-shell ListGames suu vm-saves-a 0 1)" '"ok"'
    expect "another profile is answered again" "$(sign_in vm-saves-b)" '^s "again"$'
    expect "and the next call signs it in" "$(sign_in vm-saves-b)" '^s "ok"$'
    new="$(pid)"
    if [ "$new" != "$old" ] && [ "$new" -gt 0 ] 2>/dev/null; then pass "in a new process"; else bad "the process is '$new', was '$old'"; fi
    expect "which knows nothing of the first" "$(call ruya-shell ListGames suu vm-saves-a 0 1)" '"no-profile"'
    # Two faults are looked for: an answer cut off by the end of the process (about one in five, before RUY-2243's fix),
    # and the call that starts the process lost before it listens (RUY-2309: about 1 in 10 with this load, 1 in 400 without).
    pids=()
    for ((i = 0; i < load; i++)); do
        while kill -0 "$$" 2>/dev/null; do :; done &
        pids+=("$!")
    done
    i=0
    out=ok
    while [ "$i" -lt "$switches" ]; do
        out="$(sign_in "vm-saves-$i")"
        [ "$out" = 's "again"' ] && out="$(sign_in "vm-saves-$i")" && [ "$out" = 's "ok"' ] || { out="switch $((i + 1)): $out"; break; }
        out=ok
        i=$((i + 1))
    done
    kill "${pids[@]}"
    wait "${pids[@]}" 2>/dev/null
    if [ "$out" = ok ]; then pass "$switches switches in a row beside $load busy loops are no fault"; else bad "$out was not taken"; fi
    old="$(pid)"
    expect "signing out is taken" "$(sign_in "")" '^s "ok"$'
    if ended "$old"; then pass "and ends it"; else bad "it still runs as $old after signing out"; fi
    out="$(systemctl show "$unit" -p Result --value 2>&1 | tr -d '\r')"
    if [ "$out" = success ]; then pass "each end was a clean one"; else bad "the unit's result is '$out'"; fi
    trap - EXIT
    systemctl start ruya-session.service && pass "ruya-session runs again" || bad "ruya-session does not start"
}

# ---- versions, cut and after: ruya-session's runs (RUY-146)
as_shell() { runuser -u ruya-shell -- "$@"; }
session() { as_shell busctl --system call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 "$@" 2>&1 | tr -d '\r'; }
userctl() { systemctl --user -M "$puser@.host" "$@" </dev/null 2>&1 | tr -d '\r'; }
# launch <app>: the instance; nothing when it did not start
launch() { session Launch ss "$1" "$pid1" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p'; }
runs() { session ListRunning | grep -qF "\"$1\""; }
runs_not() { ! runs "$1"; }
# reasons <app>: its versions, "<number> <reason>" a line, the oldest first, from the manifests on the disk
reasons() {
    python3 -I - "$home/.local/state/ruyaos/saves/$1/versions" <<'EOF'
import json, pathlib, sys
found = []
for m in pathlib.Path(sys.argv[1]).glob("*/manifest.json"):
    v = json.loads(m.read_text(encoding="utf-8"))
    found.append((v["n"], v["reason"]))
for n, reason in sorted(found):
    print(n, reason)
EOF
}
count() { reasons "$1" | grep -c .; }
has_versions() { [ "$(count "$1")" -ge "$2" ]; }
last_reason() { reasons "$1" | tail -1 | cut -d' ' -f2; }
saved() { [ -s "$home/.var/app/$1/data/save.dat" ] && [ "$(cat "$home/.var/app/$1/data/save.dat")" != "${2:-}" ]; }
# known: ruya-saves was told who is signed in, and its list is read
known() { call ruya-shell ListGames suu "$pid1" 0 40 | grep -qF '"known" b true'; }
# start_game <app>: launches it and waits until it saved; $inst is its instance
start_game() {
    local was
    was="$(cat "$home/.var/app/$1/data/save.dat" 2>/dev/null)"
    inst="$(launch "$1")"
    [ -n "$inst" ] && wait_for "$run_s" saved "$1" "$was"
}
stop_game() { session Stop s "$inst" >/dev/null; wait_for "$run_s" runs_not "$inst"; }

signed_in() {
    pid1="$(as_shell busctl --system get-property org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ActiveProfile 2>&1 | tr -d '\r' | sed -n 's/^s "\(.*\)"$/\1/p')"
    [ -n "$pid1" ] || { echo "SAVES CHECK NOT RUN: nobody is signed in"; exit 2; }
    puser="ruya-$pid1"
    home="$homes/$puser"
    echo "    signed in: $pid1"
}
install_games() {
    local id
    . "$here/lib/vm-flatpak-rt.sh" || return 1
    rt_init "$work" && rt_add_program /usr/bin/bash /usr/bin/sleep && rt_export || return 1
    for id in "$game" "$other"; do
        mkdir -p "$work/$id/files/bin" "$work/$id/var"
        cat > "$work/$id/files/bin/run" <<'EOF'
#!/bin/sh
read -r n < "$XDG_DATA_HOME/save.dat" 2>/dev/null || n=0
echo $((n + 1)) > "$XDG_DATA_HOME/save.dat"
trap 'echo $((n + 2)) > "$XDG_DATA_HOME/save.dat"; exit 0' TERM
sleep 3000 & wait
EOF
        chmod 755 "$work/$id/files/bin/run"
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=run\n' "$id" "$rt" "$rt" > "$work/$id/metadata"
        flatpak build-finish --command=run "$work/$id" >/dev/null 2>&1 || return 1
        flatpak build-export "$work/repo" "$work/$id" stable >/dev/null 2>&1 || return 1
    done
    flatpak remote-add --system --if-not-exists --no-gpg-verify "$remote" "file://$work/repo" || return 1
    add_games "$rt" "$game" "$other"
}
add_games() { # <ref...>: from the check's own remote
    flatpak install --system -y --noninteractive --or-update "$remote" "$@" > "$work/install.log" 2>&1 \
        || { tail -n 5 "$work/install.log"; return 1; }
}
forget_games() { # their data and versions, of the signed-in profile
    local id
    for id in "$game" "$other"; do rm -rf "${home:?}/.var/app/$id" "${home:?}/.local/state/ruyaos/saves/$id"; done
}
remove_games() {
    local id
    [ -z "${watcher:-}" ] || kill "$watcher" 2>/dev/null
    for id in "$game" "$other"; do
        session ListRunning | grep -oE "\"ruya-app-[^\"]*${id##*.}[^\"]*\"" | tr -d '"' | sort -u | while read -r inst; do
            session Kill s "$inst" >/dev/null
            wait_for "$run_s" runs_not "$inst"
        done
    done
    flatpak uninstall --system -y --noninteractive "$game" "$other" "$rt" >/dev/null 2>&1 || bad "the test apps are still installed"
    flatpak remote-delete --system --force "$remote" >/dev/null 2>&1
    [ -z "${made_steam:-}" ] || rm -rf "${home:?}/.var/app/$steam"
    [ -z "${made_second:-}" ] || rm -rf "${homes:?}/$second"
    forget_games
    rm -rf "${work:?}"
}
prepare() {
    signed_in
    trap remove_games EXIT
    forget_games
    if install_games; then pass "the test apps are installed"; else bad "cannot install the test apps"; return 1; fi
}

# hold_run <app>: catches the app's version run at work and freezes its unit; $held is the agent's process
hold_run() {
    local uid cg p comm end=$((SECONDS + run_s))
    uid="$(id -u "$puser")"
    held=""
    while [ "$SECONDS" -le "$end" ]; do
        # No process is started in here: the run lasts a second or less.
        for cg in "$cgroups/user.slice/user-$uid.slice/user@$uid.service"/*/ruya-saves-app-"$1".service; do
            [ -e "$cg/cgroup.procs" ] || continue
            while read -r p; do
                comm=""
                read -r comm < "$proc/$p/comm" 2>/dev/null
                if [ "$comm" = ruya-saves-agen ]; then
                    echo 1 > "$cg/cgroup.freeze"
                    held="$p"
                    return 0
                fi
            done < "$cg/cgroup.procs" 2>/dev/null
        done
    done
    return 1
}
# held_write <file>: writes one byte there as the agent could: its user, in its view of the files
held_write() {
    # shellcheck disable=SC2016  # $1 is the inner shell's
    nsenter --target "$held" --mount -- setpriv --reuid="$puser" --regid="$puser" --init-groups --bounding-set=-all \
        /bin/sh -c 'printf 0 > "$1"' sh "$1" 2>/dev/null
}
# plain_write <file>: the same as the profile's user, outside of the run
plain_write() {
    # shellcheck disable=SC2016
    setpriv --reuid="$puser" --regid="$puser" --init-groups /bin/sh -c 'printf 0 > "$1"' sh "$1" 2>/dev/null
}
unit_gone() { [ -z "$(userctl list-units --all --plain --no-legend "ruya-saves-app-$1.service")" ]; }

check_versions() {
    local first second n before after what file live probe=vm-saves-probe began took
    echo "--- versions: what ruya-session does for ruya-saves"
    prepare || return
    if start_game "$game"; then pass "the game runs and saved"; else bad "the game did not start: '$inst'"; return; fi
    stop_game
    if wait_for "$run_s" has_versions "$game" 1; then pass "its end made a version"; else bad "no version after the end"; return; fi
    if [ "$(last_reason "$game")" = played ]; then pass "a played one"; else bad "the version is '$(reasons "$game")'"; fi

    echo "--- versions: none while the app runs or is paused; a new ruya-saves is told who is signed in"
    start_game "$game"
    n="$(count "$game")"
    for what in runs "is paused"; do
        [ "$what" = runs ] || session Freeze s "$inst" >/dev/null
        systemctl stop "$unit"
        # The first call starts it; ruya-session hears of the new process.
        if wait_for "$run_s" known; then pass "a restarted ruya-saves knows the profile while the game $what"; else bad "a restarted ruya-saves was not told who is signed in while the game $what"; fi
        sleep 2
        if [ "$(count "$game")" = "$n" ]; then pass "no version while the game $what"; else bad "a version was made while the game $what"; fi
    done
    session Thaw s "$inst" >/dev/null
    session Kill s "$inst" >/dev/null
    wait_for "$run_s" runs_not "$inst"
    if wait_for "$run_s" has_versions "$game" $((n + 1)) && [ "$(last_reason "$game")" = crashed ]; then pass "an end by a kill makes a crashed one"; else bad "after a kill: '$(reasons "$game" | tr '\n' ' ')'"; fi

    echo "--- versions: what a version run can write, and a launch in the middle of it"
    start_game "$other" || bad "the other app did not start"
    first="$inst"
    live="$cgroups$(userctl show -p ControlGroup --value "$first")/cgroup.freeze"
    start_game "$game"
    # Big enough that the run is seen at work.
    setpriv --reuid="$puser" --regid="$puser" --init-groups head -c "$big" /dev/urandom > "$home/.var/app/$game/data/big.dat"
    n="$(count "$game")"
    session Stop s "$inst" >/dev/null
    if hold_run "$game"; then pass "the version run is held at work"; else bad "no version run was seen"; return; fi
    mkdir -p "$home/.local/state/ruyaos/saves/$other"
    chown "$puser:$puser" "$home/.local/state/ruyaos/saves/$other"
    while IFS='|' read -r what file; do
        # What nobody can write says nothing about the run.
        plain_write "$file" || bad "$what: the profile itself cannot write it, so this shows nothing"
        case "$file" in "$live") ;; *) rm -f "$file" ;; esac
        if held_write "$file" && { [ "$file" = "$live" ] || [ -e "$file" ]; }; then bad "the run can write $what"; rm -f "$file"; else pass "the run cannot write $what"; fi
    done <<EOF
the app's own folder|$home/.var/app/$game/data/$probe
another app's folder|$home/.var/app/$other/data/$probe
another app's store|$home/.local/state/ruyaos/saves/$other/$probe
the profile's /dev/shm|$shm/$probe
the cgroup of an app that runs|$live
EOF
    file="$home/.local/state/ruyaos/saves/$game/$probe"
    if held_write "$file" && [ -e "$file" ]; then pass "it can write its own store"; else bad "the run cannot write its own store: the tries above show nothing"; fi
    rm -f "$file"
    began="$(date +%s%N)"
    second="$(launch "$game")"
    took=$((($(date +%s%N) - began) / 1000000))
    if [ -n "$second" ] && [ "$took" -lt 4000 ]; then pass "a launch in the middle of it is taken ($took ms)"; else bad "the launch took $took ms and gave '$second'"; fi
    if unit_gone "$game" && [ ! -e "$proc/$held/comm" ]; then pass "the run's unit and its agent are gone"; else bad "the run is still there after the launch"; fi
    if [ "$(count "$game")" = "$n" ]; then pass "it left no version"; else bad "the stopped run left a version"; fi
    inst="$second"
    wait_for "$run_s" runs "$inst"
    stop_game
    if wait_for "$run_s" has_versions "$game" $((n + 1)); then pass "the next end makes the version"; else bad "no version after the next end"; fi
    inst="$first"
    stop_game

    echo "--- versions: Steam's folder is left alone"
    if [ ! -d "$home/.var/app/$steam" ]; then
        made_steam=yes
        mkdir -p "$home/.var/app/$steam/data"
        chown -R "$puser:$puser" "$home/.var/app/$steam"
    fi
    opened "$home/.var/app/$steam" "$home/.var/app/$steam/data" "$home/.var/app/$game/data" > "$work/opened" &
    watcher=$!
    wait_for "$run_s" grep -qx watching "$work/opened" || bad "the folders are not watched"
    systemctl stop "$unit"
    wait_for "$run_s" known || bad "ruya-saves was not started again"
    kill "$watcher"
    watcher=""
    if grep -qxF "$home/.var/app/$game/data" "$work/opened"; then pass "a list opens the game's folder"; else bad "no list was seen: the watch shows nothing"; fi
    if grep -qF "$steam" "$work/opened"; then bad "Steam's folder was opened"; else pass "Steam's folder is not opened"; fi
}
# opened <folder...>: "watching", then each of the folders as it is opened, until it is killed (inotify, so it sees an
# open through any mount)
opened() {
    exec python3 -I -u - "$@" <<'EOF'
import ctypes, os, struct, sys
libc = ctypes.CDLL(None, use_errno=True)
fd = libc.inotify_init1(os.O_CLOEXEC)
names = {}
for folder in sys.argv[1:]:
    wd = libc.inotify_add_watch(fd, os.fsencode(folder), 0x20)  # IN_OPEN
    if wd < 0:
        sys.exit("cannot watch %s: %s" % (folder, os.strerror(ctypes.get_errno())))
    names[wd] = folder
print("watching")
while True:
    data = os.read(fd, 65536)
    at = 0
    while at < len(data):
        wd, mask, cookie, size = struct.unpack_from("iIII", data, at)
        at += 16 + size
        if size == 0:
            print(names[wd])  # the folder itself, not a file in it
EOF
}

store() { as_shell busctl --system --json=short call org.ruyaos.Store1 /org/ruyaos/Store1 org.ruyaos.Store1 "$@" 2>&1 | tr -d '\r'; }
installed() { [ -d "$deploys/$1" ]; }
# job_ended <job>: whether the Store is done with it
job_ended() {
    store ListJobs | python3 -I -c 'import json, sys
jobs = json.load(sys.stdin)["data"][0]
sys.exit(not any(j["id"]["data"] == sys.argv[1] and j["state"]["data"] == "finished" for j in jobs))' "$1" 2>/dev/null
}
# uninstall <app> <true|false>: by ruya-store, with or without its data, to the end of the job
uninstall() {
    local job
    # The Store learns of an app that flatpak installed from this call.
    store ListInstalled >/dev/null
    job="$(store Uninstall sb "$1" "$2" | sed -n 's/.*"data":\["ok","\([^"]*\)"\].*/\1/p')"
    [ -n "$job" ] && wait_for "$run_s" job_ended "$job" && ! installed "$1"
}
# left <app>: what of it is in the two homes, a word each
left() {
    [ ! -e "$home/.var/app/$1" ] || echo data
    [ ! -e "$home/$stores/$1" ] || echo versions
    [ ! -e "$homes/$second/$stores/$1" ] || echo second
}
all_left() { [ "$(left "$1" | tr '\n' ' ')" = "data versions second " ]; }
none_left() { [ -z "$(left "$1")" ]; }

check_uninstall() {
    local id before
    echo "--- uninstall: without the switch all stays"
    prepare || return
    [ ! -e "$homes/$second" ] || { bad "$homes/$second is there already"; return; }
    made_second=yes
    for id in "$game" "$other"; do
        start_game "$id" || { bad "$id did not start"; return; }
        stop_game
        wait_for "$run_s" has_versions "$id" 1 || { bad "$id has no version after its end"; return; }
        mkdir -p "$homes/$second/$stores/$id/versions"
        cp -r "$home/$stores/$id/versions/." "$homes/$second/$stores/$id/versions/"
    done
    chown -R "$second_uid:$second_uid" "$homes/$second"
    chmod 700 "$homes/$second"
    if all_left "$game" && all_left "$other"; then pass "two homes have versions, one of them no folder of the app"; else bad "before the uninstall there is only '$(left "$game" | tr '\n' ' ')'"; return; fi
    before="$(reasons "$game")"
    if uninstall "$game" false; then pass "the game is uninstalled"; else bad "the game was not uninstalled"; return; fi
    if all_left "$game" && [ "$(reasons "$game")" = "$before" ]; then pass "its data and its versions stay"; else bad "without the switch only '$(left "$game" | tr '\n' ' ')' is left"; fi

    echo "--- uninstall: with the switch, right after the game ended"
    add_games "$game" || { bad "cannot install the game again"; return; }
    start_game "$game" || { bad "the game did not start again"; return; }
    # Big enough that its version is still being made when its data goes.
    setpriv --reuid="$puser" --regid="$puser" --init-groups head -c "$big" /dev/urandom > "$home/.var/app/$game/data/big.dat"
    session Stop s "$inst" >/dev/null
    wait_for "$run_s" runs_not "$inst"
    if unit_gone "$game"; then echo "info: no version was being made at the uninstall"; else echo "info: its version is being made at the uninstall"; fi
    if uninstall "$game" true; then pass "the game is uninstalled again"; else bad "the game was not uninstalled the second time"; return; fi
    if none_left "$game"; then pass "no data and no version is left in either home"; else bad "with the switch this is left: '$(left "$game" | tr '\n' ' ')'"; fi
    if wait_for "$run_s" known && ! call ruya-shell ListGames suu "$pid1" 0 40 | grep -qF "$game"; then pass "ruya-saves does not list it"; else bad "ruya-saves still lists it"; fi
    # A run that came late would have made its version by now.
    sleep 3
    if none_left "$game"; then pass "and nothing of it comes back"; else bad "it came back: '$(left "$game" | tr '\n' ' ')'"; fi
    if all_left "$other" && has_versions "$other" 1; then pass "the other app's data and versions stay"; else bad "of the other app only '$(left "$other" | tr '\n' ' ')' is left"; fi
}

check_cut() {
    local maker
    maker="$(cat "$vendor" 2>/dev/null)"
    [ "$maker" = QEMU ] || { echo "SAVES CHECK NOT RUN: 'cut' powers the machine off, and this one is not the QEMU VM (its vendor is '$maker')"; exit 2; }
    echo "--- cut: a game with a version is started again and saves; then the power goes"
    prepare || return
    cat "$proc/sys/kernel/random/boot_id" > "$work/boot"
    # The apps and the boot, before there is a version: from here on nothing but the agent's own flush may keep that.
    sync
    start_game "$game" || { bad "the game did not start"; return; }
    stop_game
    if wait_for "$run_s" has_versions "$game" 1 && [ "$(last_reason "$game")" = played ]; then pass "its end made a played version"; else bad "no played version: '$(reasons "$game")'"; return; fi
    start_game "$game" || { bad "the game did not start again"; return; }
    cp "$home/.var/app/$game/data/save.dat" "$work/saved"
    reasons "$game" > "$work/before"
    # What a game that saves as the chapter says has done by itself, and this check's notes. Never a plain sync.
    sync "$home/.var/app/$game/data/save.dat" "$work/saved" "$work/before"
    pass "it saved '$(cat "$work/saved")' and runs"
    trap - EXIT
    echo "    THE MACHINE GOES OFF in 3 s; boot the same disk again and run: $0 after"
    (sleep 3; echo o > "$sysrq") </dev/null >/dev/null 2>&1 &
}

check_after() {
    echo "--- after: the sign-in after the power cut"
    [ -s "$work/boot" ] || { echo "SAVES CHECK NOT RUN: run 'cut' first, and boot the same disk again"; exit 2; }
    signed_in
    trap remove_games EXIT
    if [ "$(cat "$work/boot")" != "$(cat "$proc/sys/kernel/random/boot_id")" ]; then pass "the machine was off"; else bad "it is still the same boot"; return; fi
    if cmp -s "$work/saved" "$home/.var/app/$game/data/save.dat"; then pass "the game's save is the one before the cut"; else bad "the game's save is not the one before the cut"; fi
    if wait_for "$run_s" has_versions "$game" 2 && [ "$(last_reason "$game")" = found ]; then pass "the sign-in made a found version"; else bad "no found version: '$(reasons "$game" | tr '\n' ' ')'"; fi
    if [ "$(reasons "$game" | head -1)" = "$(head -1 "$work/before")" ]; then pass "the played one is still there"; else bad "the played version is gone: '$(reasons "$game" | tr '\n' ' ')'"; fi
}

# door: the helpers are vm-platform-check.sh's (its manager door's, `mg_*`, `rm_launch`; its test apps A and B).
door_refused() { # <label> <its probe's lines>: every member not-allowed, with both kinds of arguments
    local got others
    got="$(echo "$2" | grep '^manage ' | grep -v '^manage Register ')"
    others="$(echo "$got" | grep -v ' not-allowed$')"
    if [ "$(echo "$got" | grep -c .)" = 14 ] && [ -z "$others" ]; then ok "$1: each of the 7 members is not-allowed, twice"
    else bad "$1: '$(echo $got)', want 7 members not-allowed, twice"; fi
}
door_clean() { stop_all "$image_app"; drop_apps; }
check_door() {
    local out mdir adir before stop_ms=2208 listener
    echo "--- door: the ROM Manager and a third-party app at the saves door"
    uid="$(id -u "$user")"
    grep -qxF "$image_app roms.manage" "$manager_apps" && ok "manager-apps lists $image_app for its own door" || bad "$manager_apps does not list '$image_app roms.manage'"
    setup_apps || return
    runuser -u "$user" -- sh -c 'mkdir -p "$1" && printf "%s\n" "$2" > "$1/match"' _ "$(dirname "$(log_of "$appb")")" "type='signal',interface='$dest.SavesManage'"
    rm_launch || return
    mdir="$dir"
    before="$(fp_instance_dir "$run_user/$uid" "$appa")"
    out="$(launch "$appa")"; echo "$out" | grep -q '"ok"' && ok "Launch $appa" || { bad "Launch $appa: $out"; return; }
    adir="$(mg_instance "$uid" "$appa" "$before")"
    [ -n "$adir" ] || { bad "no instance of $appa"; return; }
    out="$(launch "$appb")"; echo "$out" | grep -q '"ok"' && ok "Launch $appb" || bad "Launch $appb: $out"
    mg_wait_out "$(log_of "$appb")" '^listening' && grep -q '^match ok ' "$(log_of "$appb")" && ok "B has a match rule for the door's signals" \
        || bad "B does not listen: '$(tr '\n' ' ' < "$(log_of "$appb")" 2>&1)'"
    mg_admitted "the ROM Manager is admitted at its own door" "$user" "$mdir" ok
    mg_ask "$user" "$mdir" register "heard=$mg_wait" > "$work/heard.out" & listener=$!
    mg_wait_out "$work/heard.out" '^manage Register ok$' && ok "the ROM Manager listens" || bad "the ROM Manager's Register: '$(tr '\n' ' ' < "$work/heard.out")'"
    systemctl restart ruya-saves.service && ok "ruya-saves started again" || bad "cannot restart ruya-saves"
    # These calls take the door longer than its signal to the apps it admits, so the fence behind them is after that signal.
    door_refused "the ROM Manager" "$(mg_ask "$user" "$mdir" saves saves-invalid)"
    door_refused "a third-party app" "$(mg_ask "$user" "$adir" saves saves-invalid)"
    for out in "$(mg_scope "$mdir")" "$(scope_of "$appb")"; do
        out="$(notify "$out" resume "$stop_ms")"; [ "$out" = 's "ok"' ] || bad "NotifyLifecycle resume: $out"
    done
    wait "$listener"
    if grep -qx "resume $stop_ms" "$work/heard.out" && ! grep -qF SavesManage "$work/heard.out"; then ok "the ROM Manager heard no signal of the saves door"
    else bad "the ROM Manager heard '$(tr '\n' ' ' < "$work/heard.out")', want the fence (resume $stop_ms) and no SavesManage"; fi
    if mg_wait_out "$(log_of "$appb")" "^signal org[.]ruyaos[.]Platform1[.]Lifecycle[.]Resume $stop_ms\$" && ! grep '^signal ' "$(log_of "$appb")" | grep -qF SavesManage; then
        ok "a third-party app with a match rule heard no signal of the saves door"
    else bad "B heard '$(grep '^signal ' "$(log_of "$appb")" | tr '\n' ' ')', want the fence and no SavesManage"; fi
    echo "info: the admitted side needs org.ruyaos.Saves in the image (RUY-2214); until then host tests and the conformance run show it"
}

case "$mode" in
door)
    # shellcheck source=vm-platform-check.sh
    . "$here/vm-platform-check.sh" || { echo "FAIL: vm-platform-check.sh must be next to this script"; exit 1; }
    signed_in || exit 1
    stop_all "$image_app"; drop_apps
    trap door_clean EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
    check_door
    door_clean; trap - EXIT TERM INT
    left="$(mg_left | tr '\n' ' ')"
    [ -z "$left" ] && ok "the VM is clean: no test app, no remote, no instance runs" || bad "left on the VM after the mode: $left" ;;
check|unit|bus|life|versions|uninstall|cut|after) ;;
*) echo "usage: $0 [check|unit|bus|life|versions|uninstall|door|cut|after]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = unit ] && check_unit
[ "$mode" = check ] || [ "$mode" = bus ] && check_bus
[ "$mode" = check ] || [ "$mode" = life ] && check_life
[ "$mode" = versions ] && check_versions
[ "$mode" = uninstall ] && check_uninstall
[ "$mode" = cut ] && check_cut
[ "$mode" = after ] && check_after
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
