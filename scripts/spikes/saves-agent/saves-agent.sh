#!/usr/bin/env bash
# The RUY-136 spike (08-saves.md section 3.5 and 4.1, ADR-067): what the saves agent's unit may touch, measured
# on the Dell or a VM, as root, with profile p1 signed in and an app of it running (for three of the attempts).
# Copy this folder there and run: bash saves-agent.sh <mode>.... Results: RESULTS.md.
# modes:
#   try      every property set against every target of probe.py; what the unit was told and what is on the disk
#   traps    paths that do not exist, a planted link, the /home spelling
#   sandbox  whether a Flatpak app that asks to read the store's folder gets it
#   folder   who makes the store folder: StateDirectory= against a run of its own
#   move     reflink, rename and exchange between and inside the two mounts
#   version  time and space of a version, warm and cold, for four sizes
#   restore  the same for a restore: version, staging, check, exchange
#   hold     the cost of a unit, of a cancel, and what Session1 does meanwhile
#   launch   Session1 while a launch waits: launch=<installed app> bash saves-agent.sh launch
#   clean    removes everything; every mode starts with it, and all ends with it
set -u
exec </dev/null
here="$(cd "$(dirname "$0")" && pwd)"
user=ruya-p1
home=/var/home/$user
app=org.ruyaspike.Saves
other=org.ruyaspike.Other
data=$home/.var/app/$app
state=.local/state/ruyaspike # what StateDirectory=ruyaspike is in a user manager
stores=$home/$state/saves
store=$stores/$app
bin=/var/lib/ruyaspike-saves # /tmp and /var/tmp are private in the units
# In a unit with the call filter use sh, never bash: bash calls getpeername() at its start and is killed, which
# systemd-run over --machine reports as a bare exit 1.
probe=(/usr/bin/python3 -I "$bin/probe.py")

# PROFILE_SCAN_PROPERTIES of ruya-session's spawner.rs, without its ProtectHome=.
base=(MemoryMax=512M TasksMax=16 NoNewPrivileges=yes PrivateNetwork=yes ProtectSystem=strict PrivateTmp=yes
    SystemCallFilter=@system-service "SystemCallFilter=~@network-io" MemoryDenyWriteExecute=yes
    LockPersonality=yes RestrictNamespaces=yes CapabilityBoundingSet=)

# unit <property>... -- <command>...: one run in the profile's manager, as ruya-session's helper_command does it.
unit() {
    local props=()
    while [ "$1" != -- ]; do props+=("--property=$1"); shift; done
    shift
    systemd-run --user "--machine=$user@.host" --wait --pipe --quiet --collect --no-ask-password \
        --property=RuntimeMaxSec=120 "${props[@]}" -- "$@"
}
plain() { unit Description=ruyaspike -- "$@"; }
now() { date +%s%N; }
ms() { echo "$(((($2) - ($1)) / 10000))" | sed 's/..$/.&/'; }

clean() {
    rm -rf "$bin" /var/home/ruyaspike-other "$home/.var/app/$app" "$home/.var/app/$other" \
        "$home/.var/app/org.ruyaspike.Reader" "$home/.local/share/ruyaspike" "$home/.local/state/ruyaspike" \
        /dev/shm/wrote-* /run/user/1000/wrote-*
    rm -f "$home"/wrote-* "$home/.var/app"/wrote-*
    # What uninstalling the throwaway app of mode sandbox leaves behind.
    rm -rf /var/lib/flatpak/repo/refs/{heads/deploy/app,remotes/reader-origin/app}/org.ruyaspike.Reader \
        /run/user/1000/{app,.flatpak}/org.ruyaspike.Reader
    rmdir /var/lib/flatpak/repo/refs/remotes/reader-origin{/app,} 2>/dev/null
    rmdir "$home/.local/state" 2>/dev/null
    return 0
}

setup() {
    clean
    install -d -m 0755 "$bin" && install -m 0644 "$here/probe.py" "$bin/probe.py"
    install -d -m 0777 "$bin/open"
    install -d -m 0777 /var/home/ruyaspike-other && echo c >/var/home/ruyaspike-other/canary
    plain /usr/bin/bash -c "umask 077; cd $home && for a in $app $other; do
        mkdir -p .var/app/\$a/{data,config,cache} $state/saves/\$a/folder .local/share/ruyaspike &&
        echo c >.var/app/\$a/data/canary && echo c >$state/saves/\$a/canary; echo c >.local/share/ruyaspike/canary; done"
}

declare -A sets
order=(strict-only read-only read-only-paths list writer version-reader tmpfs-writer tmpfs-version-reader final-writer final-version final-list)
[ -z "${SPIKE_SETS:-}" ] || read -ra order <<<"$SPIKE_SETS" # only these, for one more look
sets[strict-only]=""
sets[read-only]="ProtectHome=read-only"
sets[read-only-paths]="ReadOnlyPaths=$home ReadWritePaths=$data ReadWritePaths=$store"
sets[list]="ProtectHome=tmpfs BindReadOnlyPaths=$home/.var/app BindReadOnlyPaths=$stores"
sets[writer]="ProtectHome=read-only ReadWritePaths=$data ReadWritePaths=$store"
sets[version-reader]="ProtectHome=read-only ReadWritePaths=$store"
sets[tmpfs-writer]="ProtectHome=tmpfs BindPaths=$data BindPaths=$store"
sets[tmpfs-version-reader]="ProtectHome=tmpfs BindReadOnlyPaths=$data BindPaths=$store"
closed="PrivatePIDs=yes ProtectControlGroups=yes TemporaryFileSystem=/dev/shm InaccessiblePaths=/var/lib/ruyaos"
own="ProtectHome=tmpfs StateDirectory=ruyaspike/saves/$app StateDirectoryMode=0700"
sets[final-writer]="$own BindPaths=$data $closed"
sets[final-version]="$own BindReadOnlyPaths=$data $closed"
sets[final-list]="ProtectHome=tmpfs BindReadOnlyPaths=-$home/.var/app BindReadOnlyPaths=-$stores $closed"

do_try() {
    for name in "${order[@]}"; do
        echo "== $name: base ${sets[$name]}"
        # shellcheck disable=SC2086 # one word per property
        unit "${base[@]}" ${sets[$name]} -- "${probe[@]}" try "$name"
        echo "exit $?; on the disk:"
        find "$home" /var/home/ruyaspike-other "$bin" /run/user/1000 /dev/shm -xdev -name "wrote-$name" 2>/dev/null |
            sed 's/^/    /'
    done
}

do_traps() {
    echo "== ReadWritePaths= of a path that does not exist"
    unit "${base[@]}" ProtectHome=read-only "ReadWritePaths=$stores/absent" -- /usr/bin/true; echo "exit $?"
    echo "== the same with -"
    unit "${base[@]}" ProtectHome=read-only "ReadWritePaths=-$stores/absent" -- /usr/bin/true; echo "exit $?"
    echo "== BindPaths= of a path that does not exist"
    unit "${base[@]}" ProtectHome=tmpfs "BindPaths=$stores/absent" -- /usr/bin/true; echo "exit $?"
    echo "== the same with -, and a write there"
    unit "${base[@]}" ProtectHome=tmpfs "BindPaths=-$stores/absent" -- /usr/bin/mkdir -p "$stores/absent"; echo "exit $?"
    for how in "ProtectHome=read-only ReadWritePaths" "ProtectHome=tmpfs BindPaths"; do
        echo "== $how=, spelled /home"
        # shellcheck disable=SC2086
        unit "${base[@]}" $how=/home/$user/.var/app/$app -- /usr/bin/sh -c \
            "touch $data/slash-home && echo written"; echo "exit $?"
        ls "$data/slash-home" && rm -f "$data/slash-home"
        echo "== $how= of a planted link to the other app"
        plain /usr/bin/ln -sfn "$home/.var/app/$other" "$home/.var/app/$app/link"
        # shellcheck disable=SC2086
        unit "${base[@]}" $how="$data/link" -- /usr/bin/sh -c \
            "touch $home/.var/app/$other/through && echo written by its own path; touch $data/link/through && echo written by the link"; echo "exit $?"
        rm -f "$home/.var/app/$other/through" "$data/link"
    done
}

do_folder() {
    local how t0 mine=$store
    for how in tmpfs read-only; do
        rm -rf "$home/$state"
        echo "== StateDirectory= under $how, nothing there before: this folder, its parent"
        unit "${base[@]}" "ProtectHome=$how" "StateDirectory=ruyaspike/saves/$app" StateDirectoryMode=0700 -- /usr/bin/sh -c \
            "echo \$STATE_DIRECTORY; touch $mine/one && echo written; touch $stores/two && echo parent written"
        echo "exit $?"; stat -c '%a %U %n' "$home/.local/state" "$home/$state" "$stores" "$mine" "$mine/one"
    done
    echo "== a mode someone widened is set again"
    plain /usr/bin/chmod 0755 "$mine"
    unit "${base[@]}" ProtectHome=tmpfs "StateDirectory=ruyaspike/saves/$app" StateDirectoryMode=0700 -- /usr/bin/true
    stat -c '%a %n' "$mine"
    echo "== over a planted link to the other app"
    plain /usr/bin/sh -c "rm -rf $mine && ln -s $home/.var/app/$other $mine"
    unit "${base[@]}" ProtectHome=tmpfs "StateDirectory=ruyaspike/saves/$app" -- \
        /usr/bin/sh -c "touch $mine/through && echo written; stat -c %F $mine"
    echo "exit $?"; ls "$home/.var/app/$other/through"; rm -rf "$home/.var/app/$other/through" "$mine"
    echo "== nothing there, but ~/.config has a folder of that name (systemd's upgrade path from old versions)"
    plain /usr/bin/mkdir -p "$home/.config/ruyaspike/saves/$app"
    unit "${base[@]}" ProtectHome=tmpfs "StateDirectory=ruyaspike/saves/$app" -- /usr/bin/true
    echo "exit $?"; ls -ld "$mine"; rm -rf "$home/.config/ruyaspike" "$mine"; rmdir "$home/.config" 2>/dev/null
    echo "== the other way, a run of its own that may write the folder of the stores"
    t0=$(now)
    unit "${base[@]}" ProtectHome=tmpfs "BindPaths=$stores" -- /usr/bin/mkdir -m 0700 "$mine"
    echo "exit $?, $(ms "$t0" "$(now)") ms"
}

do_move() {
    for name in writer tmpfs-writer; do
        setup
        echo "== $name"
        # shellcheck disable=SC2086
        unit "${base[@]}" ${sets[$name]} -- "${probe[@]}" move "$data" "$store"
        ls "$store"
    done
}

# shape <files> <bytes each>: this app's data, made by the profile
shape() {
    plain /usr/bin/python3 -I -c "
import os, shutil
shutil.rmtree('$data/data', ignore_errors=True); shutil.rmtree('$store/versions', ignore_errors=True)
for i in range($1):
    os.makedirs(f'$data/data/d{i // 500}', exist_ok=True)
    with open(f'$data/data/d{i // 500}/f{i}', 'wb') as f:
        left = $2
        while left: left -= f.write(os.urandom(min(left, 1 << 22)))"
    sync -f "$data"
}

do_restore() {
    local size t
    for size in "4 65536" "1 1048576000" "2000 524288"; do
        # shellcheck disable=SC2086
        shape $size; t=$(now)
        # shellcheck disable=SC2086
        unit "${base[@]}" ${sets[final-writer]} -- "${probe[@]}" restore "$data" "$store"
        echo "files and bytes $size: whole run $(ms "$t" "$(now)") ms"
    done
}

do_sandbox() {
    local id=org.ruyaspike.Reader work=$bin/flatpak grant
    for grant in "" "xdg-data:ro;" "xdg-state:ro;" "~/.local/state:ro;" "xdg-data/ruyaspike:ro;" "~/.var/app:ro;"; do
        rm -rf "$work"; mkdir -p "$work/app/files" "$work/app/export"
        printf '[Application]\nname=%s\nruntime=org.freedesktop.Platform/x86_64/26.08\nsdk=org.freedesktop.Platform/x86_64/26.08\ncommand=sh\n[Context]\nfilesystems=%s\n' \
            $id "$grant" >"$work/app/metadata"
        flatpak build-export "$work/repo" "$work/app" >/dev/null 2>&1 &&
            flatpak install --system -y --noninteractive --no-related "$work/repo" $id >/dev/null 2>&1 || echo "install failed"
        echo "== a manifest with filesystems=$grant"
        plain /usr/bin/flatpak run --system --command=sh $id -c "for f in $store/canary $home/.local/share/ruyaspike/canary \
            $home/.var/app/$other/data/canary; do cat \$f >/dev/null 2>&1 && echo read \$f || echo no \$f; done" 2>&1 | grep -v '^F: '
        flatpak uninstall --system -y --noninteractive $id >/dev/null 2>&1
    done
}

do_version() {
    local shape count size out cache run free0 free1
    for shape in "small 4 65536" "supertuxkart 14 93383" "one-block 1 1048576000" "many 2000 524288" "limit 20000 4096"; do
        read -r _ count size <<<"$shape"
        shape "$count" "$size"
        for cache in warm warm cold cold; do
            [ $cache = cold ] && { sync; echo 3 >/proc/sys/vm/drop_caches; }
            free0=$(stat -f -c '%f*%S' "$data"); run=$(now)
            # shellcheck disable=SC2086
            out=$(unit "${base[@]}" ${sets[tmpfs-version-reader]} -- "${probe[@]}" version "$data" "$store")
            run=$(ms "$run" "$(now)"); sync -f "$data"; free1=$(stat -f -c '%f*%S' "$data")
            echo "${shape%% *} $cache: $out; whole run $run ms; disk used $(((free0 - free1) / 1024)) KiB"
        done
        # What it costs to remove the four again.
        run=$(now); plain /usr/bin/rm -rf "$store/versions"; echo "  remove four versions: $(ms "$run" "$(now)") ms"
    done
}

session() { busctl --timeout=30 call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 "$@"; }

repeat() { # <label> <command>...: 20 runs, min / median / max
    local label=$1 i t; shift
    for ((i = 0; i < 20; i++)); do t=$(now); "$@" >/dev/null 2>&1; echo "$(ms "$t" "$(now)")"; done | sort -n |
        awk -v l="$label" '{v[NR]=$1} END {printf "%s: min %.1f, median %.1f, max %.1f ms\n", l, v[1], v[int((NR+1)/2)], v[NR]}'
}

do_hold() {
    repeat "a bare unit" plain /usr/bin/true
    # shellcheck disable=SC2086
    repeat "the writer, ReadWritePaths" unit "${base[@]}" ${sets[writer]} -- /usr/bin/true
    # shellcheck disable=SC2086
    repeat "the writer, tmpfs and BindPaths" unit "${base[@]}" ${sets[tmpfs-writer]} -- /usr/bin/true
    # shellcheck disable=SC2086
    repeat "the final writer" unit "${base[@]}" ${sets[final-writer]} -- /usr/bin/true
    repeat "with ExecStartPre=true" unit ExecStartPre=/usr/bin/true -- /usr/bin/true
    echo "== a failing ExecStartPre="
    unit ExecStartPre=/usr/bin/false -- /usr/bin/echo the app started; echo "exit $?"
    echo "== its words without --quiet: a failing ExecStartPre=, then a main process that fails the same way"
    systemd-run --user "--machine=$user@.host" --wait --collect --property=ExecStartPre=/usr/bin/false -- /usr/bin/true
    systemd-run --user "--machine=$user@.host" --wait --collect -- /usr/bin/false
    echo "== what ExecStartPre= of a unit without a sandbox (the app's unit) may write"
    unit "ExecStartPre=/usr/bin/touch $home/.var/app/$other/pre" -- /usr/bin/true
    ls "$home/.var/app/$other/pre"

    echo "== cancel: the systemd-run client killed, or the unit stopped"
    local pid t out
    for how in client unit; do
        # shellcheck disable=SC2086
        systemd-run --user "--machine=$user@.host" --wait --pipe --quiet --collect --unit=ruyaspike-run \
            $(printf -- '--property=%s ' "${base[@]}" ${sets[writer]}) -- "${probe[@]}" sleep 20 "$store/slept-$how" </dev/null &
        pid=$!
        until [ -e "$store/slept-$how.part" ]; do sleep 0.05; done
        t=$(now)
        if [ $how = client ]; then kill "$pid"; else systemctl --user "--machine=$user@.host" stop ruyaspike-run.service; fi
        wait "$pid"; out=$?; echo "$how: client gone after $(ms "$t" "$(now)") ms, exit $out"
        sleep 0.2; echo "unit now: $(systemctl --user "--machine=$user@.host" is-active ruyaspike-run.service)"
        systemctl --user "--machine=$user@.host" stop ruyaspike-run.service 2>/dev/null
        ls "$store" | grep slept
    done

    echo "== Session1 while the 1000 MiB block is copied"
    repeat "ListRunning, idle" session ListRunning
    plain /usr/bin/bash -c "rm -rf $data/data; mkdir $data/data; head -c 1048576000 /dev/urandom >$data/data/block"
    # shellcheck disable=SC2086
    (while [ -d "$bin" ] && [ ! -e "$bin/stop" ]; do
        unit "${base[@]}" ${sets[tmpfs-version-reader]} -- "${probe[@]}" version "$data" "$store" >/dev/null; done) &
    sleep 0.5; repeat "ListRunning, a version is made" session ListRunning
    touch "$bin/stop"; wait
}

# While a Launch waits (Session1 already waits up to 8 s for an app that is stopping), does it answer others?
# launch=<an installed app that may be started> names it; it stays out of "all", for it shows on the TV.
do_launch() {
    local unit=ruya-app-$user-$launch.service t pid
    session LaunchItem ss "flatpak:$launch" p1; sleep 4
    systemctl --user "--machine=$user@.host" kill --kill-whom=all --signal=STOP "$unit" # its stop now takes long
    pkill -STOP -u $user -f "bwrap.*$launch"
    session Stop s "$unit"
    t=$(now); (session LaunchItem ss "flatpak:$launch" p1; echo "the waiting launch took $(ms "$t" "$(now)") ms") &
    pid=$!
    sleep 0.3; repeat "ListRunning, a launch waits" session ListRunning
    t=$(now); session LaunchItem ss "flatpak:$other" p1; echo "a launch of another id: $(ms "$t" "$(now)") ms"
    kill -0 $pid && echo "the first launch still waits"
    wait $pid; sleep 3; session Stop s "$unit"
}

for mode in "$@"; do
    case $mode in
    try | traps | sandbox | folder | move | version | restore | hold | launch) setup; "do_$mode" ;;
    all) for m in try traps sandbox folder move version restore hold; do echo "#### $m"; setup; "do_$m"; done; clean ;;
    clean) clean ;;
    *) echo "unknown mode: $mode" >&2; exit 2 ;;
    esac
done
