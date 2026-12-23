#!/usr/bin/env bash
# Host tests of the VM check scripts (T-296): the parts of scripts/vm-*-check.sh that can run without a
# VM, on canned data and with fake tools in front of PATH. Run by scripts/lint-vm-checks.ps1 (dev.ps1 test,
# CI); also directly:  bash scripts/test-vm-checks.sh   (its sections run in parallel: see "the runner" below)
# It proves that a check FAILS when the thing it checks is broken, not only that it passes when fine:
#   - vm-devices-check.sh  picks the volume by its keys, whatever the order of the keys
#   - vm-storage-check.sh  a refused action is pkcheck exit 1 (not any non-zero); an error reply from
#                          ListVolumes is not "the volume left the list"
#   - vm-security-check.sh each step (exposure, port, SELinux, setuid, world-writable, account) can FAIL; a port
#                          is keyed with its scope (loopback or any), so a loopback listener on every address FAILs
#   - vm-sample-check.sh   an early failure still cleans up (trap on EXIT)
#   - vm-x11-check.sh      only a real refusal passes a negative probe; vm-x11-client.py against a fake X server
#                          (test-vm-x11-client.py); vm-security-check.sh's x11 step (abstract listener, socket
#                          mode and owner, Xwayland's -auth, -nolisten local and SELinux domain)
#   - vm-security-check.sh the busrecv step (a service's signals go to root and ruya-shell only: RUY-594) and the
#                          `signals` mode; vm-input-probe.py's signal listener (test-vm-input-probe.py)
#   - vm-profiles-check.sh the `guests` mode (RUY-125) and the guest role of `create` (RUY-728) against a fake Profiles1: each assertion can FAIL;
#                          `private` (RUY-1130, ADR-049): an unhidden root unit or alias, an unlisted exception, a
#                          unit that sees the store or its /sysroot copy, a dumpable ruya-profiles (also to its own uid taken
#                          with CAP_SETUID), vacuous probes, the modes and owner; `helper` (ADR-049): ruya-profiles' uids and
#                          capability sets, the helper socket's mode, each refusal of the helper, ruya-shell kept, its journal;
#                          `follow` (RUY-1275): a switch or a guest's removal that ruya-notifications or ruya-platform
#                          does not see each FAIL
#   - vm-input-check.sh    the `players` mode (RUY-121): no probe or a refused CreateProfile fails, the probe gets the
#                          second profile, which is removed afterwards (also after a FAIL); the probe's JoinPlayer
#                          reply and ListPlayers parsing (test-vm-input-probe.py); the `seathold` mode (RUY-627): the
#                          RUYA_SEAT_HOLD_SECS drop-in is there for the probe and gone afterwards (also after a FAIL), a
#                          missing journal line fails; the probe's udevadm-monitor and ListPlayers helpers; the
#                          `coop` mode (RUY-681): seathold's set-up for the probe's coop command; the `twopads`
#                          journal order (RUY-541, RUY-681): pad2 ready before pad1, or never, FAILs; the
#                          `join` mode (RUY-628): VerifyPin wrong then right before JoinPlayer, a wrong PIN that
#                          answers ok, a VerifyPin that signs in, a refused join and a missing seat each FAIL; the
#                          `forget` step of `profiles` (RUY-468): a directory left after ForgetConsoleProfile, a
#                          hostile id that is followed, a listed non-id and a stale listed id each FAIL
#   - vm-boot-check.sh     the `watchdog` mode (RUY-483): the unit's three settings, a restart or trip before the
#                          test, a missing start line, no restart, a second restart and a restart without systemd's
#                          trip line each FAIL; a shell that stays stopped is continued at exit
#   - vm-play-check.sh     (RUY-829) the `parse` mode reads busctl JSON by key (job state and status, statuses,
#                          ListSources paths, Library1 ids); the check never turns signature checks off, cleans
#                          up on exit and mounts its drive nosuid,nodev,noexec; `parse perms` (RUY-851) reads
#                          Flatpak permission sections in any order as the perms mode compares them, and an
#                          extra filesystem or bus name makes them differ from the mapped set
#   - vm-platform-check.sh (RUY-1129) the `identity` and `deputy` modes against fakes: the door's capability sets,
#                          the helper's socket (active, 0600 root), its configured and live bounding set, its answer
#                          to root, a profile user's refused connect, and the confused deputy's three verdicts each
#                          can FAIL; (RUY-1154) the `perms` mode: the five families, set/list/clear as the shell,
#                          bios.psx refused, roms.manage by role and as root, GrantLaunch root only, the launch
#                          record (RUY-1455) sent, bound, never swapped, never another instance's, dropped at the
#                          end of the run, each can FAIL; (RUY-1414) the `romlaunch` mode: no-app with no candidate
#                          and with the only one, one record with the ROM after the choice, the held ROM (at once or
#                          after HeldChanged), the record's bind, the record's and the ledger's item,
#                          already-running, the grant dropped, each can FAIL; (RUY-1640) the restarts: the record
#                          sent again to ruya-platform, held at A's late first call and bound again, the adopted
#                          run's rom: item and its identical record kept, each can FAIL;
#                          (RUY-1307) the `roms` mode: a refused key, no answer to the hash request, a wrong member
#                          sha1, a set of 127, a reopen for writing, a missing id unlike an ungranted one, an fd left
#                          in the door, a refused clear, an open after the withdrawal and a held fd that no longer
#                          reads each can FAIL; (RUY-2140) a batch of box art with a record too many, a short one of the
#                          32, and beside an app that never reads an fd left in either service, a refused second app and a
#                          restarted service each can FAIL; (RUY-1456) the `sandbox` mode: the global override's link and file, the empty no-user
#                          folder, FLATPAK_USER_DIR in the user manager, each withdrawal the fixture's probe reports,
#                          a re-grant by a user override and Steam's start each can FAIL; the fixture asks for
#                          every deny of security-baseline.json; (RUY-1482) its per-app half: the Store1 install of
#                          a second fixture, a class left unnegated, a kept entry negated, the talk wildcard not
#                          none and a class granted in the sandbox each can FAIL; that fixture holds one entry of
#                          each per-app class and the kept ones; (RUY-1512, amendment (i)) another Flatpak version,
#                          an id Flatpak refuses, a token answered otherwise than flatpak_tokens records (refused,
#                          stored in another form, its negation refused), a scratch override left behind, a changed
#                          global file, /run/host/root or a baseline token in the fixture's sandbox, host-root
#                          negated by the Store and a kept entry lost under the global each can FAIL
#   - vm-roms-check.sh     (RUY-1817, RUY-1820: a ROM only a port plays, and vm-play-check.sh romport) the `default-app` mode against a fake door and Library1: a refused PlayWithCandidates, a
#                          SetPlayWith or PlayWith the bus lets through as ruya-platform, a HasApp unlike Library1's word, an
#                          unknown entry that is not not-found, a wrong chosen, installed or name (an app id too) and a
#                          fixture left behind each can FAIL
#   - vm-rom-manager-check.sh (RUY-1662) `play` against a fake door and shell: the fixture is an emulator of chip8 that plays
#                          its held ROM, Library1 lists it, the choice is stored, the real RomManager's launch record, the
#                          manager's Play (refused, `failed` asked again up to the tries and then final, any other answer
#                          final, none), the shell's ok, ListRunning's rom:<id> and the door's launch record with that ROM, the
#                          game stopped through Session1, and a clean VM (also after a TERM) each can FAIL; SKIPPED (exit 2)
#                          without the sample or its ROM text; `clean` with and without a profile signed in
#   - vm-kit-check.sh (RUY-1785) against a fake console and a played RomManager: A's ui.json folder before the first app
#                          (owner, mode, both ACLs, version), no socket, the app's read and theme lines, profile B's refresh
#                          (B's folder, A's folder the same, B refused), the pad read, two pad1 nodes read none with one log
#                          line, the pad read again, the cue's stream in the app's scope on ui.json's pad1Confirm, uiSoundGain
#                          0, and what the check undoes (also after a FAIL) each can FAIL; the `ui`, `pad`, `sound` and `clean` modes
#   - vm-notifications-check.sh (RUY-730) against a fake Notifications1: each step (unit, exposure, Post and
#                          Added, MarkRead, a restart that loses items, ids or the setting, the shell's journal
#                          line and GetAll, the shell's Post, keyed replace, Withdraw, a switched-off source,
#                          nobody's Post) can FAIL; the exit trap locks again and puts the setting back
#   - vm-store-check.sh    the `perms` mode (RUY-744): the sandbox probe counts the interfaces other than lo, so
#                          lo alone reads as no network; the test app asks for all devices and not dri; the
#                          probe looks at /dev/bus/usb; the override's devices entries are read in any order
#   - vm-input-check.sh    the `uinput` mode (RUY-1063): no probe or no vm_uinput_trust.py fails, the probe gets both
#                          profiles with the module next to it, a probe FAIL fails
#   - (RUY-1342) vm-platform-probe.py's `helper` reads the queued refusal after a send that got EPIPE or
#                          ECONNRESET (test-vm-platform-probe.py); vm-session-check.sh restart waits for the unit to be
#                          inactive (wait_unit_gone), not for ListRunning; vm-play-check.sh launch-windows asks
#                          Input1.PreparePads before its first launch (prepare_pads); vm-roms-check.sh judges the top
#                          mount of the view only, and its fd step prints the entry's own OpenEntry journal lines
#   - the input udev rules (RUY-1063, test-udev-input-rules.py): /dev/uinput, ruya-inputd's marked devices, foreign
#                          ones (a phys ruya-input/pad1 included), foreign at add and own after the marker, root's
#                          vouched-for stand-ins and hardware, each with its origin, owner, mode, tags and RUN
# Needs bash and python3 (python on Windows). Exit 0 = all pass.
set -u
self="${BASH_SOURCE[0]}"
here="${VMT_HERE:-$(cd "$(dirname "$self")" && pwd)}"
# The prefix of the VM checks' fixture app ids (RUY-1642): the same as every check's fixture_ns and vm-*-probe.py FIXTURE_NS, and not
# org.ruyaos.*, the image's namespace (lint-vm-checks.ps1 refuses a fixture id there). The fake Python tools take it as @FIXTURE_NS@.
fixture_ns=test.ruyaos.fixture

# --- the runner (RUY-1393) ---------------------------------------------------------------------------
# The file is the prelude below (the helpers and fake tools), then SECTIONS, each starting at a
# `#@@ section <name> [slow] [uses <shared>...]` line, then the summary after `#@@ end`. A section is independent: it
# defines the functions and files it uses and reads nothing another section made; what two of them need is in the
# prelude, or is a `#@@ shared <name>` block (set-up that prints nothing, put before the section's own lines by every
# section that `uses` it). The runner builds prelude + shared blocks + section + summary into one script per section,
# runs them $VMT_JOBS at a time (default 4: the lanes share the machine; 1 = one after the other), the slow ones first and
# then the biggest first (the size heuristic of dev.ps1's Invoke-QmlShards, whose pattern this is), each in its own process
# with its own temp directory and log, and prints the logs in the order of the file, so the output is the same on every
# run and the same as when the sections ran one after the other. A section that dies before its summary (a `set -u`
# stop, a crash, a hang past $VMT_TIMEOUT seconds, default 1800: `timeout` ends it, with a KILL 10 s after the TERM it may survive, RUY-1992;
# each section is a session of its own, ended when it is over or the runner is killed, so no process a section started outlives
# it, unless it made a session of its own) is one FAIL line naming it and its last `ok` case (RUY-1949: the case after it is the one that hung). `VMT_TIMES=1` prints every section's seconds; `slow` goes on a section
# that took a large part of the run alone (it would otherwise start last and the run would wait for it).
# `VMT_SECTION=<name> bash test-vm-checks.sh` is what each job runs (internal: on the whole file it runs everything).
# `VMT_ONLY="<name> [<name>...]"` runs only those sections, with their shared blocks, for work on one of them: an unknown
# name is a FAIL that lists the names, the last line says PARTIAL and the run never ends with 0 (3 when what ran passed,
# 1 when it failed), so no gate and no lint can take it for green.
if [ -z "${VMT_SECTION:-}" ]; then
    # A job is told which section it is by the environment. A setsid of another MSYS runtime (devkitPro's, first in Git
    # Bash's PATH on a Windows host) drops it: every job would run the whole runner again, without end (RUY-1820).
    if [ "$(VMT_PROBE=1 setsid bash -c 'echo "${VMT_PROBE:-}"' 2>/dev/null)" != 1 ]; then
        echo "    FAIL $self: no setsid here that keeps the environment ($(command -v setsid || echo none)): run it in Linux (WSL, docs/dev-setup.md)"
        exit 1
    fi
    jobs="${VMT_JOBS:-4}"
    work="$(mktemp -d)"
    # A killed runner leaves no section running: each section's session gets TERM (its own traps run), then KILL.
    end_sessions() { # <signal>
        local f
        for f in "$work"/*.sid; do [ ! -f "$f" ] || pkill "-$1" -s "$(cat "$f")" 2>/dev/null; done
    }
    trap 'kill $(jobs -p) 2>/dev/null; if compgen -G "$work/*.sid" >/dev/null; then end_sessions TERM; sleep 1; end_sessions KILL; fi; rm -rf "$work"' EXIT
    declare -A shared_from=() shared_to=()
    names=(); starts=(); ends=(); uses=(); slows=(); endmark=0; prelude_end=0; cur=""; curkind=""
    close_block() { # <last line of the block that is open>
        case "$curkind" in
            section) ends+=("$1") ;;
            shared) shared_to[$cur]="$1" ;;
        esac
    }
    while IFS=: read -r no text; do
        spec="${text#"#@@ "}"; kind="${spec%% *}"
        case "$kind" in
            end) [ -z "$curkind" ] || close_block "$((no - 1))"; endmark="$no"; continue ;;
            section|shared) ;;
            *) echo "    FAIL $self line $no: '#@@ $kind' is not section, shared or end"; exit 1 ;;
        esac
        [ "$prelude_end" != 0 ] || prelude_end=$((no - 1))
        [ -z "$curkind" ] || close_block "$((no - 1))"
        spec="${spec#* }"; cur="${spec%% *}"; curkind="$kind"
        rest="${spec#"$cur"}"; rest="${rest# }"
        isslow=0; case "$rest" in slow|"slow "*) isslow=1; rest="${rest#slow}"; rest="${rest# }" ;; esac
        if [ "$kind" = section ]; then names+=("$cur"); starts+=("$no"); slows+=("$isslow"); uses+=("${rest#uses }")
        else shared_from[$cur]="$no"; fi
    done < <(grep -n '^#@@ ' "$self")
    if [ "${#names[@]}" = 0 ] || [ "$endmark" = 0 ]; then echo "    FAIL $self has no '#@@ section' lines or no '#@@ end' line"; exit 1; fi
    read -r -a only <<< "${VMT_ONLY:-}"
    for n in "${only[@]}"; do
        case " ${names[*]} " in *" $n "*) ;; *) echo "    FAIL VMT_ONLY: there is no section '$n'; the sections: ${names[*]}"; exit 1 ;; esac
    done
    if [ "${#only[@]}" != 0 ]; then
        for i in "${!names[@]}"; do
            case " ${only[*]} " in *" ${names[$i]} "*) ;; *) unset "names[$i]" "starts[$i]" "ends[$i]" "slows[$i]" "uses[$i]" ;; esac
        done
    fi
    order=()
    for i in "${!names[@]}"; do
        n="${names[$i]}"
        for s in ${uses[$i]}; do
            [ -n "${shared_from[$s]:-}" ] || { echo "    FAIL section '$n' uses '$s', which is no '#@@ shared' block"; exit 1; }
        done
        {
            sed -n "1,${prelude_end}p" "$self"
            for s in ${uses[$i]}; do sed -n "${shared_from[$s]},${shared_to[$s]}p" "$self"; done
            sed -n "${starts[$i]},${ends[$i]}p" "$self"
            sed -n "${endmark},\$p" "$self"
        } > "$work/$n.sh"
        order+=("$((1 - slows[i])) $((ends[i] - starts[i])) $i")
    done
    mapfile -t order < <(printf '%s\n' "${order[@]}" | sort -k1,1n -k2,2nr -k3,3n)
    run_section() { # <name>
        local began=$SECONDS session rc
        # RUY-1992: setsid makes timeout the leader of a session of its own (its pid). -k ends a section that survives the
        # TERM; the kill of the session then ends whatever the section left running (a fake that lost or trapped the TERM, a
        # process started after it), which timeout does not: it returns as soon as the section's own bash has ended. A session,
        # not a process group: every timeout inside the section makes a group of its own.
        VMT_SECTION="$1" VMT_HERE="$here" VMT_RESULT="$work/$1.fails" setsid timeout -k 10 "${VMT_TIMEOUT:-1800}" bash "$work/$1.sh" > "$work/$1.out" 2>&1 &
        session=$!
        echo "$session" > "$work/$1.sid"
        wait "$session"; rc=$?
        pkill -KILL -s "$session" 2>/dev/null
        rm "$work/$1.sid"
        # 137: the -k kill, after the whole time (a section killed by something else ends sooner).
        [ "$rc" != 137 ] || [ $((SECONDS - began)) -lt "${VMT_TIMEOUT:-1800}" ] || rc=124
        echo "$rc" > "$work/$1.rc"
        echo $((SECONDS - began)) > "$work/$1.secs"
    }
    started=$SECONDS; running=0
    for o in "${order[@]}"; do
        while [ "$running" -ge "$jobs" ]; do wait -n; running=$((running - 1)); done
        run_section "${names[${o##* }]}" &
        running=$((running + 1))
    done
    wait
    total=0; slow=()
    for n in "${names[@]}"; do
        cat "$work/$n.out"
        if [ -s "$work/$n.fails" ]; then read -r f < "$work/$n.fails"; total=$((total + f))
        else
            # RUY-1949: the stop names the section's last ok case, so a hang or a crash points at the case after it.
            read -r rc < "$work/$n.rc"; last="$(grep '^    ok   ' "$work/$n.out" | tail -1)"; last="${last#    ok   }"
            echo "    FAIL section '$n' stopped before its summary (exit code $rc$([ "$rc" != 124 ] || echo ", it hung: killed after ${VMT_TIMEOUT:-1800} s"); $([ -n "$last" ] && echo "its last ok: $last" || echo "no ok line before it"))"
            total=$((total + 1))
        fi
        read -r s < "$work/$n.secs"; slow+=("$s $n")
    done
    echo "    ${#names[@]} sections, $jobs at a time, $((SECONDS - started)) s; slowest: $(printf '%s\n' "${slow[@]}" | sort -nr | head -3 | sed 's/^\([0-9]*\) \(.*\)$/\2 \1 s/' | paste -sd, - | sed 's/,/, /g')"
    [ -z "${VMT_TIMES:-}" ] || printf '    %s\n' "${slow[@]}"   # every section's seconds, in the file's order
    echo
    if [ "${#only[@]}" != 0 ]; then
        echo "vm-check tests: PARTIAL run, only ${names[*]} (VMT_ONLY): $([ "$total" = 0 ] && echo "all passed" || echo "$total failed"); not a test of the checks"
        exit $(( total > 0 ? 1 : 3 ))
    fi
    if [ "$total" = 0 ]; then echo "vm-check tests: all passed"; else echo "vm-check tests: $total failed"; fi
    exit $(( total > 0 ))
fi

tmp="$(mktemp -d)"
# RUY-1968: a check's own scratch files (`${CHECK_TMP:-/tmp}/...` in a vm-*.sh) go under this section's directory, so two
# runs at once (two worktrees in the one WSL distribution) never share a fixed /tmp or /var/tmp name. A fixture that
# gives its check a CHECK_TMP of its own still may.
export CHECK_TMP="$tmp"
# The PIDs of the servers a fixture started: the exit trap ends them however the section ends (bash runs it when an
# INT or the runner's TERM kills the section too), so an interrupted run leaves nothing holding a port.
fixture_pids=""
cleanup_section() { [ -z "$fixture_pids" ] || kill $fixture_pids 2>/dev/null; rm -rf "$tmp"; }
trap cleanup_section EXIT
fails=0
# ADR-058: a fixture that makes this file and passes it to its check as VMT_DEADLINES has every wait of the check that ran
# to its deadline written there (wait_for of vm-roms-check.sh and vm-platform-check.sh); the summary fails on any line,
# since a pass ends on its event and a bug variant on the sentinel its fake writes, never on a deadline.
vmt_deadlines="$tmp/wait-deadlines"
pass() { echo "    ok   $*"; }
fail() { echo "    FAIL $*"; fails=$((fails + 1)); }
expect_contains() { # <name> <text> <needle>
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: no '$3' in: $2" ;; esac
}
expect_lacks() { # <name> <text> <needle>
    case "$2" in *"$3"*) fail "$1: found '$3' in: $2" ;; *) pass "$1" ;; esac
}

# The guest has python3; a Windows host may only have python.
shims="$tmp/shims"; mkdir -p "$shims"
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import json' >/dev/null 2>&1; then
    py="$(command -v python)" || { echo "    FAIL no python3 or python on PATH"; exit 1; }
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$py" > "$shims/python3"; chmod +x "$shims/python3"
fi

# --- fake tools ---------------------------------------------------------------------------------
# busctl: prints $FAKE_BUSCTL_OUT and exits $FAKE_BUSCTL_RC. With $FAKE_STATE set it is a service that
# lists $FAKE_BEFORE until Eject has been called and answers with $FAKE_AFTER_OUT / $FAKE_AFTER_RC afterwards.
# sleep: does not wait. lsblk: no disk.
cat > "$shims/busctl" <<'SHIMEOF'
#!/bin/sh
if [ -n "${FAKE_STATE:-}" ]; then
    case "$*" in *Eject*) echo 's "ok"'; touch "$FAKE_STATE/ejected"; exit 0 ;; esac
    if [ -e "$FAKE_STATE/ejected" ]; then
        echo "${FAKE_AFTER_OUT:-}"; exit "${FAKE_AFTER_RC:-0}"
    fi
    cat "$FAKE_BEFORE"; exit 0
fi
printf '%s\n' "${FAKE_BUSCTL_OUT:-}"
exit "${FAKE_BUSCTL_RC:-0}"
SHIMEOF
# runuser -u <user> -- cmd: just runs cmd. systemctl, pkill: succeed. findmnt: nothing is mounted.
cat > "$shims/runuser" <<'SHIMEOF'
#!/bin/sh
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done
shift
exec "$@"
SHIMEOF
printf '#!/bin/sh\nexit 0\n' > "$shims/systemctl"
printf '#!/bin/sh\nexit 0\n' > "$shims/pkill"
printf '#!/bin/sh\nexit 1\n' > "$shims/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$shims/sleep"
printf '#!/bin/sh\nexit 0\n' > "$shims/lsblk"
printf '#!/bin/sh\nexit 0\n' > "$shims/pkaction"
printf '#!/bin/sh\nexit "${FAKE_PKCHECK_RC:-0}"\n' > "$shims/pkcheck"
# id: the scripts ask for the uid of the guest's ruya-shell user, which a host does not have.
printf '#!/bin/sh\nif [ "$2" = ruya-shell ]; then echo 1000; else exec /usr/bin/id "$@"; fi\n' > "$shims/id"
chmod +x "$shims"/*
export PATH="$shims:$PATH"
# The real sleep, for a fixture whose check waits on a fake process (the `sleep` shim above does not wait).
real_sleep="$(PATH="${PATH//"$shims:"/}" command -v sleep)"
# Used by more than one section (a section reads nothing another one made, so what two share lives here):
# the real python the fakes run under, the play check's `parse` mode and the installations list of a ListItems reply.
realpy="$(command -v python3 2>/dev/null)"; [ -x "$shims/python3" ] && realpy="$shims/python3"
pc() { PATH="$shims:$PATH" bash "$here/vm-play-check.sh" parse "$@"; }
# A fake guest /usr for scripts/lib/vm-flatpak-rt.sh (RT_SRC_ROOT): bash, a python3 with a standard library and a
# lib-dynload, and a python3 shim that answers the library's two sysconfig questions (RUY-1515) as Fedora's python does
# (RUY-1549): stdlib /usr/lib64/python3.99 with lib-dynload inside it, DESTSHARED the lib-dynload folder (FAKE_DESTSHARED
# moves it outside the stdlib), and no /usr/local, where Fedora's posix_prefix points the platform paths.
# The fixtures that run vm-platform-check.sh's build_repo with fake flatpak and ldd put $rtroot/bin first in PATH and set
# RT_SRC_ROOT=$rtroot/src.
rtroot="$tmp/rtroot"; mkdir -p "$rtroot/bin" "$rtroot/src/usr/bin" "$rtroot/src/usr/lib64/python3.99/lib-dynload" "$rtroot/src/usr/lib64/pydyn"
echo bash > "$rtroot/src/usr/bin/bash"; echo py > "$rtroot/src/usr/bin/python3.99"; ln -sf python3.99 "$rtroot/src/usr/bin/python3"
echo x > "$rtroot/src/usr/lib64/python3.99/os.py"; echo x > "$rtroot/src/usr/lib64/python3.99/lib-dynload/_x.so"; echo x > "$rtroot/src/usr/lib64/pydyn/_y.so"
printf '#!/bin/sh
case "$*" in *DESTSHARED*) echo "${FAKE_DESTSHARED:-/usr/lib64/python3.99/lib-dynload}" ;; *platstdlib*) echo /usr/local/lib64/python3.99 ;; *stdlib*) echo /usr/lib64/python3.99 ;; *) exec "%s" "$@" ;; esac
' "$realpy" > "$rtroot/bin/python3"; chmod +x "$rtroot/bin/python3"
ij_list() { local IFS=,; printf '{"type":"saa{sv}","data":["ok",[%s]]}' "$*"; }

#@@ section devices
# --- vm-devices-check.sh: volumes are picked by key, not by position in the text --------------------
echo "vm-devices-check.sh: pick_removable_volume"
python3 -I - "$tmp" <<'PYEOF'
import json, sys
tmp = sys.argv[1]
def val(t, d):
    return {"type": t, "data": d}
def vol(**kw):
    kinds = {"drive": "o", "filesystem": "s", "free_bytes": "t", "id": "s", "label": "s", "mount_point": "s",
             "mounted": "b", "read_only": "b", "removable": "b", "size_bytes": "t"}
    # sorted keys, the order the service sends them (a BTreeMap): "drive" first
    return {k: val(kinds[k], kw[k]) for k in sorted(kw)}
volumes = [
    vol(drive="/d/int", filesystem="ext4", free_bytes=1, id="/org/internal", label="OS", mount_point="/var",
        mounted=True, read_only=False, removable=False, size_bytes=9),
    vol(drive="/d/ro", filesystem="exfat", free_bytes=1, id="/org/readonly", label="RO", mount_point="/run/media/ro",
        mounted=True, read_only=True, removable=True, size_bytes=9),
    vol(drive="/d/off", filesystem="exfat", free_bytes=1, id="/org/unmounted", label="OFF", mount_point="",
        mounted=False, read_only=False, removable=True, size_bytes=9),
    vol(drive="/d/usb", filesystem="exfat", free_bytes=1, id="/org/usb1", label="STICK", mount_point="/run/media/x/STICK",
        mounted=True, read_only=False, removable=True, size_bytes=9),
]
def doc(vs):
    return json.dumps({"type": "aa{sv}", "data": [vs]})
def reverse(vs):
    return [{k: v[k] for k in reversed(list(v))} for v in vs]
open(tmp + "/vols-sorted.json", "w").write(doc(volumes))
open(tmp + "/vols-reversed.json", "w").write(doc(reverse(volumes)))
open(tmp + "/vols-shuffled.json", "w").write(doc(reverse(volumes)[::-1]))
open(tmp + "/vols-none.json", "w").write(doc(volumes[:3]))
open(tmp + "/vols-empty.json", "w").write(doc([]))
PYEOF
(
    export VM_CHECK_LIB_ONLY=1
    # shellcheck disable=SC1090
    . "$here/vm-devices-check.sh"
    want=$'/org/usb1\n/run/media/x/STICK'
    for f in sorted reversed shuffled; do
        got="$(pick_removable_volume < "$tmp/vols-$f.json" | tr -d '\r')"   # Windows python prints CRLF
        [ "$got" = "$want" ] && pass "keys in $f order: the writable mounted removable volume" || fail "keys in $f order: got '$got'"
    done
    got="$(pick_removable_volume < "$tmp/vols-none.json")"
    [ -z "$got" ] && pass "no eligible volume: nothing picked" || fail "no eligible volume, got '$got'"
    got="$(pick_removable_volume < "$tmp/vols-empty.json")"
    [ -z "$got" ] && pass "empty list: nothing picked" || fail "empty list, got '$got'"
    if echo 'a{sv} 1 "x" s "y"' | pick_removable_volume >/dev/null 2>&1; then fail "text output (not JSON) was accepted"; else pass "not JSON: exit non-zero"; fi
) > "$tmp/devices.out" 2>&1
cat "$tmp/devices.out"
fails=$((fails + $(grep -c '^    FAIL' "$tmp/devices.out")))

#@@ section storage
# --- vm-storage-check.sh -------------------------------------------------------------------------
echo "vm-storage-check.sh: polkit_expect refuses only on exit 1"
(
    export VM_CHECK_LIB_ONLY=1
    # shellcheck disable=SC1090
    . "$here/vm-storage-check.sh"
    for rc in 1 0 2 127; do
        export FAKE_PKCHECK_RC=$rc
        out="$(fail=0; polkit_expect org.example.x 1 deny "refused" 2>&1; echo "fail=$fail")"
        case "$rc" in
        1) expect_contains "pkcheck exit 1 is a refusal" "$out" "PASS: refused (exit 1)" ;;
        *) expect_contains "pkcheck exit $rc is not a refusal" "$out" "FAIL:" ;;
        esac
    done
) > "$tmp/storage1.out" 2>&1
cat "$tmp/storage1.out"
fails=$((fails + $(grep -c '^    FAIL' "$tmp/storage1.out")))

echo "vm-storage-check.sh: a failed ListVolumes is not 'the volume left the list'"
# gone: the host detached the stick, wait until the service lists nothing. With busctl failing
# (service down, call refused) the old check printed PASS.
out="$(FAKE_BUSCTL_RC=1 FAKE_BUSCTL_OUT='Failed to call method: Access denied' bash "$here/vm-storage-check.sh" gone 2>&1)"
expect_contains "busctl error: FAIL" "$out" "FAIL: ListVolumes failed"
expect_lacks "busctl error: no PASS for an empty list" "$out" "PASS: the service lists no volume"
out="$(FAKE_BUSCTL_OUT='{"type":"aa{sv}","data":[[]]}' bash "$here/vm-storage-check.sh" gone 2>&1)"
expect_contains "an empty list: PASS" "$out" "PASS: the service lists no volume"
expect_lacks "an empty list: no FAIL" "$out" "FAIL"
out="$(FAKE_BUSCTL_OUT='{"type":"aa{sv}","data":[[{"label":{"type":"s","data":"RUYASTICK"}}]]}' bash "$here/vm-storage-check.sh" gone 2>&1)"
expect_contains "a listed volume: FAIL" "$out" "FAIL: the service still lists volumes"

echo "vm-storage-check.sh: eject and meject need a successful ListVolumes to call a volume gone"
printf '%s' '{"type":"aa{sv}","data":[[{"label":{"type":"s","data":"RUYASTICK"},"id":{"type":"s","data":"/org/stick"},"mount_point":{"type":"s","data":"/nonexistent-mnt"}},{"label":{"type":"s","data":"RUYAPART1"},"id":{"type":"s","data":"/org/p1"},"mount_point":{"type":"s","data":"/nonexistent-p1"}}]]}' > "$tmp/before.json"
for step in eject meject; do
    rm -rf "$tmp/state"; mkdir -p "$tmp/state"
    out="$(FAKE_STATE="$tmp/state" FAKE_BEFORE="$tmp/before.json" FAKE_AFTER_RC=1 FAKE_AFTER_OUT='Failed to call method: Access denied' bash "$here/vm-storage-check.sh" $step 2>&1)"
    expect_contains "$step: an error reply after the Eject is a FAIL" "$out" "FAIL: ListVolumes failed"
    expect_lacks "$step: an error reply is not 'left the list'" "$out" "PASS: the volume left the list"
    expect_lacks "$step: an error reply is not 'all three left'" "$out" "PASS: all three partitions left the list"
    rm -rf "$tmp/state"; mkdir -p "$tmp/state"
    out="$(FAKE_STATE="$tmp/state" FAKE_BEFORE="$tmp/before.json" FAKE_AFTER_OUT='{"type":"aa{sv}","data":[[]]}' bash "$here/vm-storage-check.sh" $step 2>&1)"
    case "$step" in
    eject) expect_contains "eject: an empty list after the Eject is a PASS" "$out" "PASS: the volume left the list" ;;
    meject) expect_contains "meject: an empty list after the Eject is a PASS" "$out" "PASS: all three partitions left the list" ;;
    esac
    expect_lacks "$step: an empty list is not 'ListVolumes failed'" "$out" "ListVolumes failed"
done

#@@ section storage-mounted
# --- vm-storage-check.sh mounted (RUY-1762): the wait before a check that declares `# needs: stick` -------------------
# The stick counts when Devices1 lists the volume labelled RUYASTICK, mounted, with its mount point one name inside
# /run/media/ruya-shell. Each fixture below breaks one of those and must FAIL; the sleep shim does not wait and the
# bound is two tries.
echo "vm-storage-check.sh mounted: only a mounted stick inside the media folder passes"
sm_vol() { # <label> <mounted true|false> <mount point>
    printf '{"type":"aa{sv}","data":[[{"label":{"type":"s","data":"%s"},"mounted":{"type":"b","data":%s},"mount_point":{"type":"s","data":"%s"}}]]}' "$1" "$2" "$3"
}
sm_run() { # <ListVolumes reply> [busctl exit code]
    STORAGE_MOUNTED_TRIES=2 FAKE_BUSCTL_OUT="$1" FAKE_BUSCTL_RC="${2:-0}" bash "$here/vm-storage-check.sh" mounted 2>&1; echo "rc=$?"
}
out="$(sm_run "$(sm_vol RUYASTICK true /run/media/ruya-shell/RUYASTICK)")"
expect_contains "the stick mounted in the media folder: PASS" "$out" "PASS: ListVolumes lists RUYASTICK mounted at /run/media/ruya-shell/RUYASTICK"
expect_contains "the stick mounted in the media folder: exit 0" "$out" "rc=0"
expect_lacks "the stick mounted in the media folder: no FAIL" "$out" "FAIL"
declare -A sm_bug=(
    [not-listed]="$(sm_vol OTHER true /run/media/ruya-shell/OTHER)"
    [not-mounted]="$(sm_vol RUYASTICK false "")"
    [mount-outside-media]="$(sm_vol RUYASTICK true /mnt/RUYASTICK)"
    [mount-is-the-media-folder]="$(sm_vol RUYASTICK true /run/media/ruya-shell)"
    [mount-in-a-sibling-folder]="$(sm_vol RUYASTICK true /run/media/ruya-shell-other/RUYASTICK)"
    [no-volumes]='{"type":"aa{sv}","data":[[]]}'
)
for bug in "${!sm_bug[@]}"; do
    out="$(sm_run "${sm_bug[$bug]}")"
    expect_contains "$bug: FAIL" "$out" "FAIL: ListVolumes never listed RUYASTICK mounted in /run/media/ruya-shell"
    expect_contains "$bug: exit 1" "$out" "rc=1"
    expect_lacks "$bug: no PASS" "$out" "PASS:"
done
out="$(sm_run 'Failed to call method: Access denied' 1)"
expect_contains "a failed ListVolumes: FAIL" "$out" "FAIL: ListVolumes never listed RUYASTICK mounted"
expect_contains "a failed ListVolumes: exit 1" "$out" "rc=1"

#@@ section security
# --- vm-security-check.sh: every step can fail (T-424) ----------------------------------------------
echo "vm-security-check.sh: each step fails on a worse fixture"
sec="$tmp/sec"; mkdir -p "$sec/bin" "$sec/units"
touch "$sec/units/ruya-aaa.service" "$sec/units/ruya-bbb@.service"
# The door as its own user (RUY-1137, ADR-047): the units step holds it to its User=, busrecv lets it hear what it follows.
printf '[Unit]\nDescription=t\n\n[Service]\nUser=ruya-platform\nExecStart=/x\n' > "$sec/units/ruya-platform.service"
# RUY-1310: ruya-library, a follower as its own user, hears GameData1's EntriesChanged (the shipped GameData1.conf);
# RUY-1677: so does ruya-platform, with JobChanged and ImportAvailableChanged (the manager door's follower).
printf '[Unit]\nDescription=t\n\n[Service]\nUser=ruya-library\nExecStart=/x\n' > "$sec/units/ruya-library.service"
# RUY-1384, RUY-2196: ruya-gamedata, a follower as its own user, hears Devices1's VolumesChanged and Connected (the shipped Devices1.conf).
printf '[Unit]\nDescription=t\n\n[Service]\nUser=ruya-gamedata\nExecStart=/x\n' > "$sec/units/ruya-gamedata.service"
cat > "$sec/baseline.json" <<'JSONEOF'
{"units": {"ruya-aaa.service": {"max_exposure": 1.1, "reason": "t"}, "ruya-bbb@.service": {"max_exposure": 2.0, "reason": "t"},
           "ruya-platform.service": {"max_exposure": 1.5, "user": "ruya-platform", "reason": "t"},
           "ruya-library.service": {"max_exposure": 1.5, "user": "ruya-library", "reason": "t"},
           "ruya-gamedata.service": {"max_exposure": 1.5, "user": "ruya-gamedata", "reason": "t"}},
 "signal_followers": {"followers": [
   {"sender": "ruya-profiles.service", "name": "org.ruyaos.Profiles1", "path": "/org/ruyaos/Profiles1", "interface": "org.ruyaos.Profiles1", "member": "ProfilesChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-profiles.service", "name": "org.ruyaos.Profiles1", "path": "/org/ruyaos/Profiles1", "interface": "org.freedesktop.DBus.Properties", "member": "PropertiesChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-profiles.service", "name": "org.ruyaos.Profiles1", "path": "/org/ruyaos/Profiles1", "interface": "org.ruyaos.Profiles1", "member": "ProfilesChanged", "follower": "ruya-library", "follower_name": "org.ruyaos.Library1", "reason": "t"},
   {"sender": "ruya-gamedata.service", "name": "org.ruyaos.GameData1", "path": "/org/ruyaos/GameData1", "interface": "org.ruyaos.GameData1", "member": "EntriesChanged", "follower": "ruya-library", "follower_name": "org.ruyaos.Library1", "reason": "t"},
   {"sender": "ruya-gamedata.service", "name": "org.ruyaos.GameData1", "path": "/org/ruyaos/GameData1", "interface": "org.ruyaos.GameData1", "member": "EntriesChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-gamedata.service", "name": "org.ruyaos.GameData1", "path": "/org/ruyaos/GameData1", "interface": "org.ruyaos.GameData1", "member": "JobChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-gamedata.service", "name": "org.ruyaos.GameData1", "path": "/org/ruyaos/GameData1", "interface": "org.ruyaos.GameData1", "member": "ImportAvailableChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-library.service", "name": "org.ruyaos.Library1", "path": "/org/ruyaos/Library1", "interface": "org.ruyaos.Library1", "member": "InstalledAppsChanged", "follower": "ruya-platform", "follower_name": "org.ruyaos.Platform1", "reason": "t"},
   {"sender": "ruya-devices.service", "name": "org.ruyaos.Devices1", "path": "/org/ruyaos/Devices1", "interface": "org.ruyaos.Devices1.Storage", "member": "VolumesChanged", "follower": "ruya-gamedata", "follower_name": "org.ruyaos.GameData1", "reason": "t"},
   {"sender": "ruya-devices.service", "name": "org.ruyaos.Devices1", "path": "/org/ruyaos/Devices1", "interface": "org.ruyaos.Devices1.Network", "member": "Connected", "follower": "ruya-gamedata", "follower_name": "org.ruyaos.GameData1", "reason": "t"}]},
 "ports": [{"port": "tcp:any:22", "reason": "sshd"}, {"port": "udp:any:68", "reason": "dhcp"}, {"port": "tcp:loopback:53", "reason": "stub"}, {"port": "udp:loopback:323", "reason": "chronyd"}],
 "unconfined": [{"process": "ruya-odd", "reason": "t"}, {"process": "ruya-notifications", "reason": "t"}],
 "setid": [{"path": "/usr/bin/passwd", "reason": "t"}],
 "accounts": [{"name": "root", "reason": "t"}],
 "xwayland_domains": [{"domain": "xserver_t", "reason": "t"}],
 "public_bus_doors": {"_comment": "t", "org.ruyaos.Platform1": ["org.ruyaos.Platform1.Lifecycle", "org.ruyaos.Platform1.Roms", "org.ruyaos.Platform1.RomsManage"]}}
JSONEOF
cat > "$sec/bin/systemd-analyze" <<'SHIMEOF'
#!/bin/sh
for a in "$@"; do u="$a"; done
case "$u" in
ruya-aaa.service) v="${FAKE_EXP_AAA:-1.1}" ;;
*) v=1.5 ;;
esac
echo "  NAME  DESCRIPTION  EXPOSURE"
echo "-> Overall exposure level for $u: $v OK"
SHIMEOF
cat > "$sec/bin/ss" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*-xln*)
    echo "u_str LISTEN 0 4096 /run/dbus/system_bus_socket 100 * 0"
    [ -n "${FAKE_ABSTRACT:-}" ] && echo "u_str LISTEN 0 4096 @/tmp/.X11-unix/X0 101 * 0"
    exit 0 ;;
esac
echo "tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*"
echo "tcp LISTEN 0 128 [::]:22 [::]:*"
echo "udp UNCONN 0 0 192.168.1.5:68 0.0.0.0:*"
echo "udp UNCONN 0 0 [::1]:323 [::]:*"
echo "udp UNCONN 0 0 127.0.0.1:323 0.0.0.0:*"
# the resolved stub: on loopback (127.0.0.53, bound to lo), or (FAKE_STUB_ANY) on every address
if [ -n "${FAKE_STUB_ANY:-}" ]; then echo "tcp LISTEN 0 4096 0.0.0.0:53 0.0.0.0:*"
else echo "tcp LISTEN 0 4096 127.0.0.53%lo:53 0.0.0.0:*"; echo "tcp LISTEN 0 4096 [::ffff:127.0.0.54]:53 [::]:*"; fi
[ -n "${FAKE_EXTRA_PORT:-}" ] && echo "tcp LISTEN 0 5 0.0.0.0:$FAKE_EXTRA_PORT 0.0.0.0:*"
exit 0
SHIMEOF
printf '#!/bin/sh\necho "${FAKE_ENFORCE:-Enforcing}"\n' > "$sec/bin/getenforce"
cat > "$sec/bin/ps" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*pid=*)     # ps -e -o pid= -o label= -o comm= -o args=
    echo "1 system_u:system_r:init_t:s0 systemd /usr/lib/systemd/systemd"
    [ -n "${FAKE_XWL:-}" ] && echo "4242 system_u:system_r:${FAKE_XWL_DOMAIN:-xserver_t}:s0 Xwayland Xwayland :0 ${FAKE_XWL_ARGS--auth /run/user/1001/ruya-x11/a/Xauthority -nolisten local -terminate -rootless}"
    exit 0 ;;
esac
echo "system_u:system_r:init_t:s0 systemd"
echo "system_u:system_r:ruya_t:s0 ruya-aaa"
[ -n "${FAKE_UNCONFINED:-}" ] && echo "system_u:system_r:unconfined_service_t:s0 $FAKE_UNCONFINED"
exit 0
SHIMEOF
cat > "$sec/bin/find" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*-maxdepth*) [ -n "${FAKE_X11:-}" ] && echo "$FAKE_X11" ;;
*-4000*) echo /usr/bin/passwd; [ -n "${FAKE_SETUID:-}" ] && echo "$FAKE_SETUID" ;;
*-0002*) [ -n "${FAKE_WW:-}" ] && echo "$FAKE_WW" ;;
esac
exit 0
SHIMEOF
chmod +x "$sec"/bin/*
mkdir -p "$sec/x11"
printf 'root:x:0:0:root:/root:/bin/bash\nruya-shell:x:990:990::/var/lib/ruya-shell:/usr/sbin/nologin\n' > "$sec/passwd"
printf 'root:!locked:19000::::::\nruya-shell:!*:19000::::::\n' > "$sec/shadow"
busgood="$here/../image/rootfs/usr/share/dbus-1/system.d"   # the policies we ship are the good fixture
runsec() { # env assignments are inherited from the caller's prefix
    SEC_BUSPOLICY="${BUS:-$busgood}" SEC_BASELINE="$sec/baseline.json" SEC_X11DIR="$sec/x11" SEC_UNITDIRS="${UNITS:-$sec/units}" SEC_PASSWD="${PW:-$sec/passwd}" SEC_SHADOW="${SH:-$sec/shadow}" \
        PATH="${EXTRA_BIN:+$EXTRA_BIN:}$sec/bin:$PATH" bash "$here/vm-security-check.sh" "$@" 2>&1
}
out="$(runsec)"; rc=$?
expect_contains "a matching fixture: all pass" "$out" "ALL CHECKS PASSED"
expect_lacks "a matching fixture: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "exit 0 when all pass" || fail "exit $rc on a matching fixture"
out="$(FAKE_EXP_AAA=1.2 runsec)"; rc=$?
expect_contains "a higher exposure: FAIL" "$out" "FAIL: unit ruya-aaa.service: exposure 1.2 is above the baseline 1.1"
[ "$rc" = 1 ] && pass "a higher exposure: exit 1" || fail "a higher exposure: exit $rc"
out="$(FAKE_EXTRA_PORT=8080 runsec)"
expect_contains "an extra port: FAIL" "$out" "FAIL: unexpected listening sockets: tcp:any:8080"
# RUY-18: the scope is part of the key, so a loopback listener that moves to every address fails
out="$(runsec)"
expect_contains "loopback and any ports are keyed by scope" "$out" "PASS: listening sockets equal the baseline: tcp:any:22, tcp:loopback:53, udp:any:68, udp:loopback:323"
out="$(FAKE_STUB_ANY=1 runsec)"; rc=$?
expect_contains "a loopback port on every address: FAIL" "$out" "FAIL: unexpected listening sockets: tcp:any:53"
expect_contains "a loopback port on every address: the loopback one is missing" "$out" "FAIL: baseline sockets not listening: tcp:loopback:53"
[ "$rc" = 1 ] && pass "a loopback port on every address: exit 1" || fail "a loopback port on every address: exit $rc"
sed 's/"tcp:any:22"/"tcp:22"/' "$sec/baseline.json" > "$sec/baseline-oldports.json"
out="$(SEC_BASELINE="$sec/baseline-oldports.json" SEC_BUSPOLICY="$busgood" SEC_X11DIR="$sec/x11" SEC_UNITDIRS="$sec/units" SEC_PASSWD="$sec/passwd" SEC_SHADOW="$sec/shadow" PATH="$sec/bin:$PATH" bash "$here/vm-security-check.sh" 2>&1)"
expect_contains "a baseline port without a scope: FAIL" "$out" "FAIL: baseline ports not written as proto:scope:port (scope loopback or any): tcp:22"
out="$(SEC_BASELINE="$here/../image/security-baseline.json" SEC_BUSPOLICY="$busgood" SEC_X11DIR="$sec/x11" SEC_UNITDIRS="$sec/units" SEC_PASSWD="$sec/passwd" SEC_SHADOW="$sec/shadow" PATH="$sec/bin:$PATH" bash "$here/vm-security-check.sh" 2>&1)"
expect_lacks "the shipped baseline writes every port as proto:scope:port" "$out" "baseline ports not written"
expect_lacks "the shipped baseline has no LLMNR port (RUY-18)" "$out" ":5355"
out="$(runsec measure)"
expect_contains "measure keys ports by scope" "$out" '"port": "tcp:loopback:53"'
out="$(FAKE_ENFORCE=Permissive runsec)"
expect_contains "Permissive: FAIL" "$out" "FAIL: SELinux is 'Permissive'"
out="$(FAKE_UNCONFINED=ruya-evil runsec)"
expect_contains "an unconfined ruya process: FAIL" "$out" "ruya-evil"
out="$(FAKE_UNCONFINED=ruya-odd runsec)"
expect_lacks "a named unconfined process passes" "$out" "FAIL"
out="$(FAKE_UNCONFINED=ruya-notificati runsec)"
expect_lacks "a named process cut to 15 characters by ps passes" "$out" "FAIL"
out="$(FAKE_SETUID=/usr/bin/evil runsec)"
expect_contains "an extra setuid file: FAIL" "$out" "FAIL: setuid/setgid files not in the baseline: /usr/bin/evil"
out="$(FAKE_WW=/etc/evil.conf runsec)"
expect_contains "a world-writable file: FAIL" "$out" "FAIL: world-writable under /usr or /etc: /etc/evil.conf"
printf 'root:x:0:0:root:/root:/bin/bash\nmallory:x:1001:1001::/home/m:/bin/bash\n' > "$sec/passwd2"
out="$(PW="$sec/passwd2" runsec)"
expect_contains "an extra login shell: FAIL" "$out" "FAIL: accounts with a login shell or usable password not in the baseline: mallory"
printf 'root:!locked:19000::::::\nruya-shell:$6$abc:19000::::::\n' > "$sec/shadow2"
out="$(SH="$sec/shadow2" runsec)"
expect_contains "a usable password on a nologin account: FAIL" "$out" "ruya-shell"
mkdir -p "$sec/bin2"; printf '#!/bin/sh
exit 127
' > "$sec/bin2/ss"; chmod +x "$sec/bin2/ss"
out="$(EXTRA_BIN="$sec/bin2" runsec)"
expect_contains "a failing tool is a FAIL, not a skip" "$out" "FAIL: measuring: ss -H -tuln failed"
mkdir -p "$sec/bin3"; printf '#!/bin/sh
echo "Failed to connect"
exit 1
' > "$sec/bin3/systemd-analyze"; chmod +x "$sec/bin3/systemd-analyze"
out="$(EXTRA_BIN="$sec/bin3" runsec)"
expect_contains "systemd-analyze failing: FAIL, not a skip" "$out" "FAIL: measuring: systemd-analyze security ruya-aaa.service failed"
touch "$sec/units/ruya-new.service"
out="$(runsec)"
expect_contains "a unit missing from the baseline: FAIL" "$out" "FAIL: unit ruya-new.service is not in the baseline"
rm -f "$sec/units/ruya-new.service"
out="$(runsec measure)"
expect_contains "measure prints a draft baseline" "$out" '"max_exposure": 1.1'

# --- the bus receive rules (RUY-594) ---
echo "vm-security-check.sh: the bus policy's receive rules"
out="$(runsec)"
for n in org.ruyaos.Input1 org.ruyaos.Session1 org.ruyaos.Store1 org.ruyaos.Update1; do
    expect_contains "the shipped $n policy: its signals go to root and ruya-shell only" "$out" "PASS: busrecv: $n signals go to root and ruya-shell only"
done
# RUY-1384, RUY-2196: ruya-gamedata, a follower that is not root, hears exactly Devices1's VolumesChanged and Connected.
expect_contains "the shipped Devices1 policy: root, ruya-shell and the two signals ruya-gamedata follows" "$out" \
    "PASS: busrecv: org.ruyaos.Devices1 signals go to root and ruya-shell; followers hear only ruya-gamedata org.ruyaos.Devices1.Network.Connected, ruya-gamedata org.ruyaos.Devices1.Storage.VolumesChanged"
# RUY-2146 (ADR-064): of Library1 ruya-platform hears InstalledAppsChanged only.
expect_contains "the shipped Library1 policy: root, ruya-shell and the one signal ruya-platform follows" "$out" \
    "PASS: busrecv: org.ruyaos.Library1 signals go to root and ruya-shell; followers hear only ruya-platform org.ruyaos.Library1.InstalledAppsChanged"
# RUY-1137 (ADR-047): ruya-platform, a follower that is not root, hears exactly the two Profiles1 signals it follows;
# ruya-library the one it follows (ADR-062).
expect_contains "the shipped Profiles1 policy: root, ruya-shell and the signals ruya-library and ruya-platform follow" "$out" \
    "PASS: busrecv: org.ruyaos.Profiles1 signals go to root and ruya-shell; followers hear only ruya-library org.ruyaos.Profiles1.ProfilesChanged, ruya-platform org.freedesktop.DBus.Properties.PropertiesChanged, ruya-platform org.ruyaos.Profiles1.ProfilesChanged"
expect_contains "the door's unit runs as its baseline user" "$out" "PASS: unit ruya-platform.service runs as ruya-platform"
# RUY-1310, RUY-1677: ruya-library hears exactly GameData1's EntriesChanged, ruya-platform exactly the three it follows.
expect_contains "the shipped GameData1 policy: root, ruya-shell and the signals ruya-library and ruya-platform follow" "$out" \
    "PASS: busrecv: org.ruyaos.GameData1 signals go to root and ruya-shell; followers hear only ruya-library org.ruyaos.GameData1.EntriesChanged, ruya-platform org.ruyaos.GameData1.EntriesChanged, ruya-platform org.ruyaos.GameData1.ImportAvailableChanged, ruya-platform org.ruyaos.GameData1.JobChanged"
mkdir -p "$sec/bus"
mutate_bus() { # name, file, sed script: a copy of the shipped policies with one file changed
    rm -rf "$sec/bus/$1"; mkdir -p "$sec/bus/$1"; cp "$busgood"/org.ruyaos.*.conf "$sec/bus/$1/"
    sed -i -e "$3" "$sec/bus/$1/$2"
    grep -q "" "$sec/bus/$1/$2"
}
mutate_bus nodeny org.ruyaos.Input1.conf '/<deny receive_sender=/d'
out="$(BUS="$sec/bus/nodeny" runsec)"; rc=$?
expect_contains "no default deny receive_sender: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Input1.conf: no default-context deny receive_sender for org.ruyaos.Input1"
[ "$rc" = 1 ] && pass "no default deny receive_sender: exit 1" || fail "no default deny receive_sender: exit $rc"
mutate_bus noroot org.ruyaos.Session1.conf '/<policy user="root">/,/<\/policy>/{/receive_sender/d}'
out="$(BUS="$sec/bus/noroot" runsec)"
expect_contains "no receive allow for root: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Session1.conf: signals of org.ruyaos.Session1 are allowed to ruya-shell, want root and ruya-shell"
mutate_bus noshell org.ruyaos.Store1.conf '/<policy user="ruya-shell">/,/<\/policy>/{/receive_sender/d}'
out="$(BUS="$sec/bus/noshell" runsec)"
expect_contains "no receive allow for ruya-shell: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Store1.conf: signals of org.ruyaos.Store1 are allowed to root, want root and ruya-shell"
mutate_bus other org.ruyaos.Profiles1.conf 's|^</busconfig>|  <policy user="nobody"><allow receive_sender="org.ruyaos.Profiles1" receive_type="signal"/></policy></busconfig>|'
out="$(BUS="$sec/bus/other" runsec)"
expect_contains "a receive allow for another user: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Profiles1.conf: unexpected receive rule allow for org.ruyaos.Profiles1 in policy nobody"
mutate_bus notype org.ruyaos.Update1.conf 's| receive_type="signal"||'
out="$(BUS="$sec/bus/notype" runsec)"
expect_contains "a receive rule without receive_type: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Update1.conf: a receive rule for org.ruyaos.Update1 without receive_type=signal"
# RUY-616: a narrowed default deny closes nothing; a receive deny for root or ruya-shell cuts them off
for attr in 'receive_member="Nothing"' 'receive_interface="org.x.Nothing"' 'receive_path="/nothing"' 'receive_error="org.x.Nothing"' 'receive_requested_reply="true"' 'eavesdrop="true"'; do
    name="narrow_${attr%%=*}"
    mutate_bus "$name" org.ruyaos.Library1.conf "s|<deny receive_sender=\"org.ruyaos.Library1\" receive_type=\"signal\"|& $attr|"
    out="$(BUS="$sec/bus/$name" runsec)"; rc=$?
    expect_contains "a default receive deny narrowed by ${attr%%=*}: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Library1.conf: a narrowed receive deny does not close the default for org.ruyaos.Library1 (it also names ${attr%%=*})"
    expect_contains "... and the default is then missing (${attr%%=*})" "$out" "FAIL: busrecv: org.ruyaos.Library1.conf: no default-context deny receive_sender for org.ruyaos.Library1"
    [ "$rc" = 1 ] && pass "narrowed by ${attr%%=*}: exit 1" || fail "narrowed by ${attr%%=*}: exit $rc"
done
mutate_bus rootdeny org.ruyaos.Session1.conf 's|\(<policy user="root">\)|\1<deny receive_sender="org.ruyaos.Session1" receive_type="signal"/>|'
out="$(BUS="$sec/bus/rootdeny" runsec)"
expect_contains "a receive deny in the root policy: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Session1.conf: unexpected receive rule deny for org.ruyaos.Session1 in policy root (it would cut the shell or root off"
mutate_bus shelldeny org.ruyaos.Store1.conf 's|\(<policy user="ruya-shell">\)|\1<deny receive_sender="org.ruyaos.Store1" receive_type="signal"/>|'
out="$(BUS="$sec/bus/shelldeny" runsec)"
expect_contains "a receive deny in the ruya-shell policy: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Store1.conf: unexpected receive rule deny for org.ruyaos.Store1 in policy ruya-shell (it would cut the shell or root off"
# RUY-1137: a follower's receive allow is exactly a followed signal; widened, another signal, or a root follower FAILs.
mutate_bus followwide org.ruyaos.Profiles1.conf 's| receive_member="ProfilesChanged"||'
out="$(BUS="$sec/bus/followwide" runsec)"
expect_contains "a follower's receive allow widened to every member: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Profiles1.conf: unexpected receive rule allow for org.ruyaos.Profiles1 in policy ruya-platform"
mutate_bus followother org.ruyaos.Profiles1.conf 's|receive_member="ProfilesChanged"|receive_member="Other"|'
out="$(BUS="$sec/bus/followother" runsec)"
expect_contains "a follower's receive allow of a signal it does not follow: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Profiles1.conf: unexpected receive rule allow for org.ruyaos.Profiles1 in policy ruya-platform"
mkdir -p "$sec/units-root"; cp "$sec/units/"* "$sec/units-root/"; printf '[Service]\nExecStart=/x\n' > "$sec/units-root/ruya-platform.service"
out="$(UNITS="$sec/units-root" runsec)"
expect_contains "the door's unit without its User=: FAIL" "$out" "FAIL: unit ruya-platform.service runs as root, the baseline says ruya-platform"
expect_contains "a root follower's receive allows are unexpected: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Profiles1.conf: unexpected receive rule allow for org.ruyaos.Profiles1 in policy ruya-platform"
mkdir -p "$sec/units-dropin/ruya-platform.service.d"; cp "$sec/units/"* "$sec/units-dropin/" 2>/dev/null; printf '[Service]\nUser=root\n' > "$sec/units-dropin/ruya-platform.service.d/50-root.conf"
out="$(UNITS="$sec/units-dropin" runsec)"
expect_contains "a drop-in that makes the door root: FAIL" "$out" "FAIL: unit ruya-platform.service runs as root, the baseline says ruya-platform"
# RUY-157, RUY-1357, RUY-1390: the one public door (ADR-022): every user hears the signals of Platform1.Lifecycle,
# Platform1.Roms and Platform1.RomsManage, nothing else of it (Manage's AccessRequested, AccessClosed,
# ManageRequested and ManageClosed reach root and ruya-shell only)
out="$(runsec)"
expect_contains "the shipped Platform1 policy: a door for Lifecycle, Roms and RomsManage only" "$out" "PASS: busrecv: org.ruyaos.Platform1 signals go to root and ruya-shell; every user hears only org.ruyaos.Platform1 org.ruyaos.Platform1.Lifecycle, org.ruyaos.Platform1 org.ruyaos.Platform1.Roms, org.ruyaos.Platform1 org.ruyaos.Platform1.RomsManage"
sed 's/"public_bus_doors": {[^}]*}/"public_bus_doors": {}/' "$sec/baseline.json" > "$sec/baseline-nodoor.json"
out="$(SEC_BASELINE="$sec/baseline-nodoor.json" SEC_BUSPOLICY="$busgood" SEC_X11DIR="$sec/x11" SEC_UNITDIRS="$sec/units" SEC_PASSWD="$sec/passwd" SEC_SHADOW="$sec/shadow" PATH="$sec/bin:$PATH" bash "$here/vm-security-check.sh" 2>&1)"
expect_contains "a default receive allow for a name that is no door: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Platform1.conf: unexpected receive rule allow for org.ruyaos.Platform1 in policy default"
# RUY-1390: the manager door's receive allow is an interface the baseline must list (the door before it opened)
sed 's/, "org.ruyaos.Platform1.RomsManage"\]/]/' "$sec/baseline.json" > "$sec/baseline-nomanage.json"
out="$(SEC_BASELINE="$sec/baseline-nomanage.json" SEC_BUSPOLICY="$busgood" SEC_X11DIR="$sec/x11" SEC_UNITDIRS="$sec/units" SEC_PASSWD="$sec/passwd" SEC_SHADOW="$sec/shadow" PATH="$sec/bin:$PATH" bash "$here/vm-security-check.sh" 2>&1)"
expect_contains "a RomsManage receive allow the door list lacks: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Platform1.conf: unexpected receive rule allow for org.ruyaos.Platform1 in policy default"
mutate_bus doormanage org.ruyaos.Platform1.conf 's|receive_interface="org.ruyaos.Platform1.Lifecycle"|receive_interface="org.ruyaos.Platform1.Manage"|'
out="$(BUS="$sec/bus/doormanage" runsec)"
expect_contains "a door opening a non-public interface: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Platform1.conf: unexpected receive rule allow for org.ruyaos.Platform1 in policy default"
mutate_bus doorfirst org.ruyaos.Platform1.conf '/<policy context="default">/,/<\/policy>/{/<deny receive_sender=/d}'
out="$(BUS="$sec/bus/doorfirst" runsec)"
expect_contains "a door's receive allow without the default deny before it: FAIL" "$out" "FAIL: busrecv: org.ruyaos.Platform1.conf: unexpected receive rule allow for org.ruyaos.Platform1 in policy default"
mkdir -p "$sec/bus/empty"
out="$(BUS="$sec/bus/empty" runsec)"
expect_contains "no policy files: FAIL, not a skip" "$out" "FAIL: busrecv: no org.ruyaos.*.conf to check"
# `signals` runs vm-input-check.sh from the same directory; its absence is a FAIL
out="$(SEC_INPUT_CHECK="$sec/nowhere/vm-input-check.sh" bash "$here/vm-security-check.sh" signals 2>&1)"; rc=$?
expect_contains "signals without vm-input-check.sh: FAIL" "$out" "FAIL: signals: vm-input-check.sh and vm-input-probe.py must be next to this script"
[ "$rc" = 1 ] && pass "signals without the scripts: exit 1" || fail "signals without the scripts: exit $rc"
mkdir -p "$sec/sig"; touch "$sec/sig/vm-input-probe.py"
printf '#!/bin/sh
echo "ran signals step: $*"
exit 3
' > "$sec/sig/vm-input-check.sh"
out="$(SEC_INPUT_CHECK="$sec/sig/vm-input-check.sh" bash "$here/vm-security-check.sh" signals 2>&1)"; rc=$?
expect_contains "signals runs vm-input-check.sh signals" "$out" "ran signals step: signals"
[ "$rc" = 3 ] && pass "signals passes the step's exit status on" || fail "signals: exit $rc, wanted 3"

# --- the X11 assertions (RUY-436, ADR-034 point 5) ---
echo "vm-security-check.sh: the X11 isolation assertions"
out="$(runsec)"
expect_contains "no Xwayland, no X socket: the abstract check passes" "$out" "PASS: no abstract @/tmp/.X11-unix listener"
expect_contains "no X socket: said so" "$out" "PASS: no X socket (X11 apps start one on demand)"
expect_contains "no Xwayland: said so" "$out" "PASS: no Xwayland is running"
out="$(FAKE_ABSTRACT=1 runsec)"; rc=$?
expect_contains "an abstract X11 listener: FAIL" "$out" "FAIL: abstract X11 listener(s) (any sandbox with network could connect): @/tmp/.X11-unix/X0"
[ "$rc" = 1 ] && pass "an abstract listener: exit 1" || fail "an abstract listener: exit $rc"
out="$(FAKE_X11='700 ruya-p1 s /tmp/.X11-unix/X0' runsec)"
expect_contains "a 0700 socket of a profile user passes" "$out" "PASS: 1 X socket(s), each 0700 and owned by a profile user"
expect_lacks "a 0700 socket of a profile user: no FAIL" "$out" "FAIL"
out="$(FAKE_X11='777 ruya-p1 s /tmp/.X11-unix/X0' runsec)"
expect_contains "a world-accessible X socket: FAIL" "$out" "FAIL: X socket /tmp/.X11-unix/X0 is mode 777 owned by ruya-p1"
out="$(FAKE_X11='700 root s /tmp/.X11-unix/X1' runsec)"
expect_contains "an X socket of root: FAIL" "$out" "FAIL: X socket /tmp/.X11-unix/X1 is mode 700 owned by root"
out="$(FAKE_X11='700 ruya-shell s /tmp/.X11-unix/X1' runsec)"
expect_contains "an X socket of ruya-shell is not a profile user's: FAIL" "$out" "FAIL: X socket /tmp/.X11-unix/X1 is mode 700 owned by ruya-shell"
out="$(FAKE_XWL=1 runsec)"
expect_contains "Xwayland with -auth and -nolisten local passes" "$out" "PASS: Xwayland 4242 has -auth and -nolisten local"
expect_contains "Xwayland in xserver_t passes" "$out" "PASS: Xwayland 4242 runs in xserver_t (named in the baseline)"
expect_lacks "a good Xwayland: no FAIL" "$out" "FAIL"
out="$(FAKE_XWL=1 FAKE_XWL_ARGS='-nolisten local -terminate' runsec)"
expect_contains "Xwayland without -auth: FAIL" "$out" "FAIL: Xwayland 4242 runs without -auth"
out="$(FAKE_XWL=1 FAKE_XWL_ARGS='-auth /x/Xauthority -terminate' runsec)"
expect_contains "Xwayland without -nolisten local: FAIL" "$out" "FAIL: Xwayland 4242 runs without -nolisten local"
out="$(FAKE_XWL=1 FAKE_XWL_ARGS='-auth /x/Xauthority -nolisten tcp' runsec)"
expect_contains "-nolisten tcp is not -nolisten local: FAIL" "$out" "FAIL: Xwayland 4242 runs without -nolisten local"
out="$(FAKE_XWL=1 FAKE_XWL_DOMAIN=unconfined_service_t runsec)"
expect_contains "Xwayland in an unnamed domain: FAIL" "$out" "FAIL: Xwayland 4242 runs in SELinux domain unconfined_service_t, not in the baseline (xserver_t)"
out="$(FAKE_XWL=1 runsec measure)"
expect_contains "measure lists the Xwayland domain" "$out" '"domain": "xserver_t"'

# --- vm-x11-check.sh (RUY-436): only a real refusal passes a negative probe; the probe client itself ----------
echo "vm-x11-check.sh: verdicts on the probe client's answers"
out="$(
    export VM_CHECK_LIB_ONLY=1
    # shellcheck disable=SC1090
    . "$here/vm-x11-check.sh"
    expect_refused "r1" "refused: ECONNREFUSED"
    expect_refused "r2" "refused: EACCES"
    expect_refused "r3" "refused: setup status 0 Authorization required"
    expect_refused "r4" "accepted"
    expect_refused "r5" "error: ENOENT No such file or directory"
    expect_refused "r6" ""
    expect_refused "r7" "Traceback (most recent call last):"
    expect_accepted "a1" "accepted"
    expect_accepted "a2" "refused: EACCES"
    expect_accepted "a3" "error: no answer to the setup request"
    expect_accepted "a4" ""
    expect_prefix "p1" "error: ENOENT No such file" "error: ENOENT"
    expect_prefix "p2" "refused: EACCES" "error: ENOENT"
)"
for t in r1 r2 r3 a1 p1; do expect_contains "$t passes" "$out" "PASS: $t"; done
for t in r4 r5 r6 r7 a2 a3 a4 p2; do expect_contains "$t fails" "$out" "FAIL: $t"; done
for t in r1 r2 r3 a1 p1; do expect_lacks "$t does not fail" "$out" "FAIL: $t"; done
printf '%s
'     'ruya-compositor: app  RuyaOS X11 test uid 1001 pid 4321 profile p1'     'ruya-compositor: app org.x.Y title uid 1002 pid 99 profile p2'     'ruya-compositor: refused window of uid 1001 pid 77 (other-user)'     'ruya-compositor: app x uid 1001 pid 555 profile (shell)'     'ruya-compositor: app org.a.B Some game uid 1001 pid 4400 profile p1'     'ruya-compositor: app gone app:x' > "$tmp/shell.log"
got="$( (export VM_CHECK_LIB_ONLY=1; . "$here/vm-x11-check.sh"; window_pids 1001 p1 < "$tmp/shell.log") | tr '\n' ' ')"
[ "$got" = "4321 4400 " ] && pass "window_pids: the windows of one uid and profile, an empty title included" || fail "window_pids gave '$got'"
out="$(
    export VM_CHECK_LIB_ONLY=1
    # shellcheck disable=SC1090
    . "$here/vm-x11-check.sh"
    printf '%s\n' 'INFO xwayland_satellite: ready' '-> wl_shm@4.create_pool(wl_shm_pool@26, fd 12, 4096)' | satellite_faults | sed 's/^/clean:/'
    printf '%s\n' 'Protocol error 1 on object wl_shm_pool@26: invalid width, height or stride (1920x25, 7680)' \
        "thread 'main' panicked at src/server/mod.rs:803:21: Failed flushing clientside events: Protocol(...)" | satellite_faults
)"
expect_lacks "satellite_faults passes an ordinary log, a debug create_pool line included" "$out" "clean:"
expect_contains "satellite_faults finds the wl_shm_pool protocol error" "$out" "wl_shm_pool@26: invalid width"
expect_contains "satellite_faults finds the satellite's panic" "$out" "Failed flushing clientside events"
# The bridge step (RUY-1028) waits for the exact journal line the helper writes, and for the reason "crashed".
if grep -q 'the X11 bridge stopped: {which}' "$here/../services/ruya-session/src/x11.rs" \
    && grep -q '"the X11 bridge stopped: xwayland-satellite was killed by signal 9"' "$here/vm-x11-check.sh" \
    && grep -q 'is not .crashed.: ' "$here/vm-x11-check.sh" \
    && grep -q 'was killed by signal {sig}' "$here/../services/ruya-session/src/x11.rs"; then
    pass "vm-x11-check.sh bridge step: the line it waits for is the one x11.rs writes"
else
    fail "vm-x11-check.sh bridge step: its line differs from x11.rs's"
fi
echo "vm-x11-client.py: against a fake X server"
out="$(python3 "$here/test-vm-x11-client.py" 2>&1)"; rc=$?
echo "$out"
fails=$((fails + $(echo "$out" | grep -c '^    FAIL')))
[ "$rc" = 0 ] && pass "test-vm-x11-client.py exit 0" || fail "test-vm-x11-client.py exit $rc"
echo "vm-input-probe.py: the signal listener (RUY-594)"
out="$(python3 "$here/test-vm-input-probe.py" 2>&1)"; rc=$?
echo "$out"
fails=$((fails + $(echo "$out" | grep -c '^    FAIL')))
[ "$rc" = 0 ] && pass "test-vm-input-probe.py exit 0" || fail "test-vm-input-probe.py exit $rc"
echo "vm-platform-probe.py: the helper command reads a refusal after a failed send (RUY-1342)"
out="$(python3 "$here/test-vm-platform-probe.py" 2>&1)"; rc=$?
echo "$out"
fails=$((fails + $(echo "$out" | grep -c '^    FAIL')))
[ "$rc" = 0 ] && pass "test-vm-platform-probe.py exit 0" || fail "test-vm-platform-probe.py exit $rc"
echo "the input udev rules: own, foreign and trusted devices (RUY-1063)"
out="$(python3 "$here/test-udev-input-rules.py" 2>&1)"; rc=$?
echo "$out" | sed 's/^/    /'
[ "$rc" = 0 ] && pass "test-udev-input-rules.py exit 0" || fail "test-udev-input-rules.py exit $rc"

echo "dell-perf-bench.sh: the numbers, the JSON and --compare (RUY-842)"
out="$(python3 "$here/test-dell-perf-stats.py" 2>&1)"; rc=$?
echo "$out"
fails=$((fails + $(echo "$out" | grep -c '^    FAIL')))
[ "$rc" = 0 ] && pass "test-dell-perf-stats.py exit 0" || fail "test-dell-perf-stats.py exit $rc"
for s in dell-hub-check.sh dell-epp-bench.sh dell-perf-bench.sh lib/dell-common.sh lib/dell-cost.sh; do
    bash -n "$here/$s" 2>/dev/null && pass "$s parses" || fail "$s does not parse"
done
for s in dell-hub-check.sh dell-epp-bench.sh dell-perf-bench.sh; do
    grep -q 'lib/dell-common.sh' "$here/$s" && ! grep -q '^r() {' "$here/$s" && pass "$s uses lib/dell-common.sh, not its own ssh helper"         || fail "$s has its own ssh helper or does not source lib/dell-common.sh"
done
out="$(bash "$here/dell-perf-bench.sh" --compare 2>&1)"
expect_contains "dell-perf-bench.sh --compare wants two files" "$out" "usage:"

#@@ section sample
# --- vm-sample-check.sh: an early failure still cleans -----------------------------------------------
echo "vm-sample-check.sh: cleanup runs when a step fails early"
printf '#!/bin/sh\nexit 3\n' > "$shims/systemctl"
printf '#!/bin/sh\necho "$@" >> "$FAKE_LOG"\nexit 0\n' > "$shims/flatpak"
chmod +x "$shims/systemctl" "$shims/flatpak"
: > "$tmp/flatpak.log"
out="$(FAKE_LOG="$tmp/flatpak.log" bash "$here/vm-sample-check.sh" check 2>&1)"; rc=$?
expect_contains "the early failure is reported" "$out" "FAIL: ruya-session is not active"
[ "$rc" = 1 ] && pass "exit status 1 is kept" || fail "exit status $rc"
log="$(cat "$tmp/flatpak.log")"
expect_contains "the override is reset" "$log" "override --system --reset org.example.HelloGame"
expect_contains "the app is uninstalled" "$log" "uninstall --system -y --noninteractive org.example.HelloGame"
expect_contains "the remote is deleted" "$log" "remote-delete --system --force ruyaos-hello-test"

#@@ section gaming
# --- vm-gaming-check.sh (RUY-525, RUY-527): each assertion can fail ---------------------------------
echo "vm-gaming-check.sh: ntsync and the two sysctls, each can fail"
gm="$tmp/gaming/bin"; mkdir -p "$gm"
cat > "$gm/lsmod" <<'SHIMEOF'
#!/bin/sh
echo "Module Size Used by"
[ -z "${FAKE_NO_NTSYNC:-}" ] && echo "ntsync 24576 0"
[ -z "${FAKE_NO_DRIVETEMP:-}" ] && echo "drivetemp 16384 0"
exit 0
SHIMEOF
cat > "$gm/sysctl" <<'SHIMEOF'
#!/bin/sh
case "$2" in
vm.max_map_count) echo "${FAKE_MAP_COUNT:-2147483642}" ;;
kernel.split_lock_mitigate) echo "${FAKE_SPLIT_LOCK:-0}" ;;
esac
SHIMEOF
printf '#!/bin/sh\ncase "$*" in *%%a*) echo "${FAKE_MODE:-666}" ;; *%%U*) echo root:root ;; *) echo system_u:object_r:device_t:s0 ;; esac\n' > "$gm/stat"
printf '#!/bin/sh\nexit 0\n' > "$gm/getent"
printf '#!/bin/sh\n[ -n "${FAKE_OPEN_FAIL:-}" ] && exit 1\nexit 0\n' > "$gm/python3"
chmod +x "$gm"/*
rungame() { NTSYNC_DEV="${DEVPATH:-/dev/null}" PATH="$gm:$PATH" bash "$here/vm-gaming-check.sh" "$@" 2>&1; }
out="$(rungame)"; rc=$?
expect_contains "all good: passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "all good: exit 0" || fail "all good: exit $rc"
out="$(FAKE_NO_NTSYNC=1 rungame)"; rc=$?
expect_contains "module not loaded fails" "$out" "FAIL: module ntsync is not loaded"
[ "$rc" = 1 ] && pass "module not loaded: exit 1" || fail "module not loaded: exit $rc"
out="$(FAKE_NO_DRIVETEMP=1 rungame)"; rc=$?
expect_contains "drivetemp not loaded fails" "$out" "FAIL: module drivetemp is not loaded"
[ "$rc" = 1 ] && pass "drivetemp not loaded: exit 1" || fail "drivetemp not loaded: exit $rc"
out="$(DEVPATH="$tmp/no-such-dev" rungame)"
expect_contains "no device fails" "$out" "FAIL: $tmp/no-such-dev is not a character device"
out="$(FAKE_MODE=660 rungame)"
expect_contains "mode 0660 fails" "$out" "FAIL: /dev/null mode is 660"
out="$(FAKE_OPEN_FAIL=1 rungame)"
expect_contains "a user who cannot open the device fails" "$out" "cannot open /dev/null read-write"
out="$(FAKE_MAP_COUNT=1048576 rungame)"
expect_contains "Fedora's max_map_count fails" "$out" "FAIL: vm.max_map_count = 1048576"
out="$(FAKE_SPLIT_LOCK=1 rungame)"
expect_contains "split_lock_mitigate 1 fails" "$out" "FAIL: kernel.split_lock_mitigate = 1"
# RUY-531: a fake /sys/block (vda none, sda flash, sdb rotational bfq)
sb="$tmp/sysblock"
mkblk() { mkdir -p "$sb/$1/queue"; echo "$2" > "$sb/$1/queue/scheduler"; echo "$3" > "$sb/$1/queue/rotational"; }
mkblk vda "[none] mq-deadline kyber bfq" 0
mkblk sda "none [mq-deadline] kyber bfq" 0
mkblk sdb "none mq-deadline kyber [bfq]" 1
out="$(SYS_BLOCK="$sb" rungame)"; rc=$?
expect_contains "scheduler: vda none passes" "$out" "PASS: vda keeps none"
expect_contains "scheduler: flash sda mq-deadline passes" "$out" "PASS: sda (flash) is mq-deadline"
case "$out" in *"sdb (rotational 0)"*) fail "a rotational disk must not be asserted" ;; *) pass "scheduler: rotational sdb is not asserted" ;; esac
[ "$rc" = 0 ] && pass "scheduler: all good exit 0" || fail "scheduler: all good exit $rc"
mkblk sda "none mq-deadline kyber [bfq]" 0
out="$(SYS_BLOCK="$sb" rungame)"; rc=$?
expect_contains "scheduler: flash disk still on bfq fails" "$out" "FAIL: sda (rotational 0) scheduler is none mq-deadline kyber [bfq]"
[ "$rc" = 1 ] && pass "scheduler: bfq on flash exit 1" || fail "scheduler: exit $rc"
mkblk sda "none [mq-deadline] kyber bfq" 0
mkblk vda "none [mq-deadline] kyber bfq" 0
out="$(SYS_BLOCK="$sb" rungame)"
expect_contains "scheduler: vda changed fails" "$out" "FAIL: vda scheduler is none [mq-deadline] kyber bfq"
out="$(rungame flatpak)"; rc=$?
expect_contains "flatpak without an app id is a usage error" "$out" "usage: vm-gaming-check.sh flatpak <app-id>"
[ "$rc" = 2 ] && pass "flatpak without an app id: exit 2" || fail "flatpak without an app id: exit $rc"

#@@ section session
# --- vm-session-check.sh: the EXIT trap (RUY-404) -------------------------------------------------
# The trap logic is the block between the "restore trap" markers; a child bash runs it with fake
# systemctl/loginctl that log their calls, sets the flags the way the Freeze part does and exits.
trapsrc="$tmp/restore-trap.sh"
sed -n '/^# --- restore trap begin/,/^# --- restore trap end/p' "$here/vm-session-check.sh" > "$trapsrc"
[ -s "$trapsrc" ] && pass "vm-session-check.sh has the restore trap block" || fail "no restore trap block in vm-session-check.sh"
mkdir -p "$tmp/sess-bin"
for t in systemctl loginctl; do
    printf '#!/bin/sh\necho "%s $*" >> "$SESS_LOG"\nexit 0\n' "$t" >"$tmp/sess-bin/$t"; chmod +x "$tmp/sess-bin/$t"
done
runtrap() { # <flag setup commands>: runs them, then `exit 1` as an aborted run; prints the stub call log
    SESS_LOG="$tmp/sess.log"; : > "$SESS_LOG"
    SESS_LOG="$SESS_LOG" PATH="$tmp/sess-bin:$PATH" bash -c ". '$trapsrc'; $1" >/dev/null 2>&1
    cat "$SESS_LOG"
}
out="$(runtrap 'stopped_compositor=yes; enabled_linger=yes; exit 1')"
expect_contains "abort in the Freeze part starts the compositor" "$out" "systemctl start ruya-compositor@tty1"
expect_contains "abort in the Freeze part takes back the linger it enabled" "$out" "loginctl disable-linger ruya-shell"
out="$(runtrap 'stopped_compositor=yes; enabled_linger=no; exit 1')"
expect_contains "abort in the shell-restart step starts the compositor" "$out" "systemctl start ruya-compositor@tty1"
expect_lacks "a linger that was there before is left alone" "$out" "disable-linger"
out="$(runtrap 'stopped_compositor=yes; enabled_linger=yes; stopped_compositor=no; enabled_linger=no; exit 0')"
[ -z "$out" ] && pass "a clean run (flags cleared) calls neither systemctl nor loginctl" || fail "a clean run called: $out"
# RUY-404 round 2: with stdout closed (ssh with piped output that went away) the trap's echo raises
# SIGPIPE; the restore must still happen. The child's stdout is a pipe whose reader is already gone.
SESS_LOG="$tmp/sess.log"; : > "$SESS_LOG"
( SESS_LOG="$SESS_LOG" PATH="$tmp/sess-bin:$PATH" bash -c ". '$trapsrc'; stopped_compositor=yes; enabled_linger=yes; sleep 0.3; echo go; exit 1" 2>/dev/null | true ) 2>/dev/null
out="$(cat "$SESS_LOG")"
expect_contains "closed stdout: the compositor is still started" "$out" "systemctl start ruya-compositor@tty1"
expect_contains "closed stdout: the linger is still taken back" "$out" "loginctl disable-linger ruya-shell"
# RUY-1838 (ADR-052): frozen-kill and frozen-adopt lock the console; a run that aborts in between (Ctrl-C, an ssh drop,
# a failed step) must sign the profile in again. sign_in is the script's own, defined after the block, so a fake stands in.
signfake='sign_in() { echo "sign_in $1" >> "$SESS_LOG"; echo "suu \"ok\" 0 0"; }'
out="$(runtrap "$signfake"'; pid=p1; locked_console=yes; exit 1')"
expect_contains "abort with the console locked: the profile is signed in again" "$out" "sign_in p1"
out="$(runtrap "$signfake"'; pid=p1; locked_console=yes; locked_console=no; exit 1')"
expect_lacks "abort after the sign-in: nothing is signed in twice" "$out" "sign_in"
out="$(runtrap "$signfake"'; pid=p1; exit 1')"
expect_lacks "abort without a lock: nobody is signed in" "$out" "sign_in"
grep -q '^locked_console=no$' "$trapsrc" && grep -q 'case "$(sign_in "$pid")" in' "$trapsrc" \
    && pass "the restore trap block starts with the console unlocked and signs the profile in" || fail "the restore trap block does not sign the profile in"
# frozen_sign_out / frozen_sign_in (the block between their markers), with a fake busctl that logs and answers ActiveProfile.
fsrc="$tmp/frozen-sign.sh"
{ sed -n '/^# --- frozen_sign begin/,/^# --- frozen_sign end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- ensure_signed_in begin/,/^# --- ensure_signed_in end/p' "$here/vm-session-check.sh"; } > "$fsrc"
[ -s "$fsrc" ] && pass "vm-session-check.sh has the frozen_sign block" || fail "no frozen_sign block in vm-session-check.sh"
grep -q '^ensure_signed_in() {$' "$fsrc" && pass "vm-session-check.sh has the ensure_signed_in block" || fail "no ensure_signed_in block in vm-session-check.sh"
printf '#!/bin/sh\necho "busctl $*" >> "$SESS_LOG"\ncase "$*" in *get-property*) echo "s \\"$FAKE_ACTIVE\\"" ;; esac\nexit 0\n' > "$tmp/sess-bin/busctl"; chmod +x "$tmp/sess-bin/busctl"
runfs() { # <script text>: the block sourced with a fake sign_in (FAKE_SIGN_REPLY), the busctl above; prints the output, then the call log
    SESS_LOG="$tmp/sess.log"; : > "$SESS_LOG"
    SESS_LOG="$SESS_LOG" PATH="$tmp/sess-bin:$PATH" bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; psvc=P; ppath=/p; pid=p1; locked_console=no
        sign_in() { echo \"sign_in \$1\" >> \"\$SESS_LOG\"; echo \"\${FAKE_SIGN_REPLY:-suu \\\"ok\\\" 0 0}\"; }; . '$fsrc'; $1" 2>&1
    cat "$SESS_LOG"
}
out="$(FAKE_ACTIVE=p1 runfs 'frozen_sign_out; echo "locked=$locked_console"')"
expect_contains "frozen_sign_out: the signed-in profile's console is locked" "$out" "busctl --system call P /p P Lock"
expect_contains "frozen_sign_out: the lock is remembered for the trap" "$out" "locked=yes"
out="$(FAKE_ACTIVE=p2 runfs 'frozen_sign_out; echo "locked=$locked_console"')"
expect_lacks "frozen_sign_out: another profile's console is not locked" "$out" "Lock"
expect_contains "frozen_sign_out: nothing is remembered then" "$out" "locked=no"
out="$(runfs 'locked_console=yes; frozen_sign_in; echo "locked=$locked_console"')"
expect_contains "frozen_sign_in: the locked console signs the profile in" "$out" "sign_in p1"
expect_contains "frozen_sign_in: and says so" "$out" "PASS: p1 signed in again"
expect_contains "frozen_sign_in: and forgets the lock" "$out" "locked=no"
out="$(runfs 'frozen_sign_in; echo "locked=$locked_console"')"
expect_lacks "frozen_sign_in: an unlocked console signs nobody in" "$out" "sign_in"
out="$(FAKE_SIGN_REPLY='s "wrong-pin"' runfs 'locked_console=yes; frozen_sign_in; echo "locked=$locked_console"')"
expect_contains "frozen_sign_in: a refused sign-in is a FAIL" "$out" "FAIL: SwitchTo p1 at the end"
expect_contains "frozen_sign_in: a refused sign-in keeps the lock for the trap" "$out" "locked=yes"
# quick_stops (`restart`, RUY-2097), with a console in files: a Stop ends the app, but for the launch numbers in $STUCK.
# FAKE_STOP is what Stop answers; from launch $MUTE on ListRunning fails, or with
# FAKE_LIST ends well with that text.
qsrc="$tmp/quick-stops.sh"
sed -n '/^# --- quick_stops begin/,/^# --- quick_stops end/p' "$here/vm-session-check.sh" > "$qsrc"
[ -s "$qsrc" ] && pass "vm-session-check.sh has the quick_stops block" || fail "no quick_stops block in vm-session-check.sh"
runqs() { # <launch numbers whose Stop is lost>; FAKE_STOP, MUTE and FAKE_LIST from the environment
    rm -rf "$tmp/qs"; mkdir "$tmp/qs"
    STUCK=" $1 " QS="$tmp/qs" bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; user=u
        launch() { echo x >> \"\$QS/launches\"; echo unit > \"\$QS/running\"; echo unit; }; unit_of() { cat; }
        stop_app() { case \"\$STUCK\" in *\" \$(wc -l < \"\$QS/launches\" | tr -d ' ') \"*) ;; *) rm -f \"\$QS/running\" ;; esac; echo \"\${FAKE_STOP-s \\\"ok\\\"}\"; }
        kill_app() { echo x >> \"\$QS/kills\"; rm -f \"\$QS/running\"; }; wait_unit_gone() { :; }
        running() { [ \"\$(wc -l < \"\$QS/launches\")\" -lt \"\${MUTE:-99}\" ] || { [ -n \"\${FAKE_LIST+x}\" ] && echo \"\$FAKE_LIST\" || { echo 'Call failed' >&2; return 1; }; return; }
            echo \"{\\\"type\\\":\\\"aa{sv}\\\",\\\"data\\\":[[\$([ -f \"\$QS/running\" ] && echo '{\"instance\":{\"type\":\"s\",\"data\":\"unit\"}}')]]}\"; }; . '$qsrc'; quick_stops app p1 0.001 1" 2>&1
    echo "launches $(wc -l < "$tmp/qs/launches" | tr -d ' ') kills $(cat "$tmp/qs/kills" 2>/dev/null | wc -l | tr -d ' ')"
}
out="$(runqs "")"
expect_contains "quick_stops: 20 apps that end pass" "$out" "PASS: 20 stops, 0 to 0.019 s"
expect_contains "quick_stops: 20 launches, nothing killed" "$out" "launches 20 kills 0"
out="$(runqs "3 20")"
expect_contains "quick_stops: apps that live on are a FAIL with their delays" "$out" "FAIL: still listed 1 s after a Stop, by seconds from the launch to the Stop: 0.002 0.019"
expect_contains "quick_stops: they are killed and the rest still runs" "$out" "launches 20 kills 2"
expect_lacks "quick_stops: and no PASS beside it" "$out" "PASS"
# RUY-2173: neither a failed Stop nor a failed ListRunning is an app that has gone.
out="$(MUTE=19 runqs "")"
expect_contains "quick_stops: a ListRunning that fails is a FAIL with its delays" "$out" "FAIL: ListRunning gave no answer 1 s after a Stop, by seconds from the launch to the Stop: 0.018 0.019"
expect_lacks "quick_stops: and no PASS beside it either" "$out" "PASS"
out="$(MUTE=20 FAKE_LIST= runqs "")"
expect_contains "quick_stops: an empty ListRunning is no answer" "$out" "FAIL: ListRunning gave no answer 1 s after a Stop, by seconds from the launch to the Stop: 0.019"
out="$(FAKE_STOP= runqs "1")"
expect_contains "quick_stops: a Stop without an answer is a FAIL" "$out" "FAIL: quick stop 1 of 20, 0.000 s after the launch: Stop answered nothing"
expect_contains "quick_stops: it kills that app and ends there" "$out" "launches 1 kills 1"
out="$(FAKE_STOP='s "not-allowed"' MUTE=1 runqs "")"
expect_contains "quick_stops: a refused Stop is a FAIL although ListRunning fails too" "$out" 'FAIL: quick stop 1 of 20, 0.000 s after the launch: Stop answered s "not-allowed"'
expect_lacks "quick_stops: both failing is no PASS" "$out" "PASS"
sed -n '/^restart)$/,/^[a-z-]*)$/p' "$here/vm-session-check.sh" | grep -q '^ *quick_stops "$sleeper" "$pid"$' \
    && pass "vm-session-check.sh restart runs the quick stops" || fail "vm-session-check.sh restart does not run quick_stops"
# ensure_signed_in (`restart`, `check`; RUY-1852): the app of a profile that is not signed in is frozen before its process
# exists, so the profile is signed in first (the same fake busctl and sign_in as above).
out="$(FAKE_ACTIVE=p1 runfs 'ensure_signed_in; echo "rc=$?"')"
expect_lacks "ensure_signed_in: the signed-in profile is left alone" "$out" "sign_in"
expect_contains "ensure_signed_in: the signed-in profile returns 0" "$out" "rc=0"
out="$(FAKE_ACTIVE=p2 runfs 'ensure_signed_in; echo "rc=$?"')"
expect_contains "ensure_signed_in: another profile's console is signed over to the profile" "$out" "sign_in p1"
expect_contains "ensure_signed_in: and says so" "$out" "PASS: p1 signed in"
expect_contains "ensure_signed_in: and returns 0" "$out" "rc=0"
out="$(FAKE_ACTIVE= runfs 'ensure_signed_in; echo "rc=$?"')"
expect_contains "ensure_signed_in: nobody signed in: the profile signs in" "$out" "sign_in p1"
out="$(FAKE_ACTIVE=p2 FAKE_SIGN_REPLY='s "wrong-pin"' runfs 'ensure_signed_in; echo "rc=$?"')"
expect_contains "ensure_signed_in: a refused sign-in is a FAIL" "$out" "FAIL: SwitchTo p1"
expect_contains "ensure_signed_in: a refused sign-in returns 1" "$out" "rc=1"
for mode in restart check; do
    ms="$(sed -n "/^$mode)\$/,/^[a-z-]*)\$/p" "$here/vm-session-check.sh")"
    printf '%s\n' "$ms" | grep -q -F 'ensure_signed_in || exit 1' \
        && pass "vm-session-check.sh $mode signs its profile in before it launches" || fail "vm-session-check.sh $mode does not call ensure_signed_in"
done

# --- vm-session-check.sh sleep: the staged suspend and its verdict (ADR-051, RUY-1548) --------------
# stage_sleep moves the VM's no-suspend file aside and gives systemd-suspend.service a stub; an aborted
# run puts everything back. Paths under $tmp stand in for /run.
sleepsrc="$tmp/sleep-stage.sh"
{ cat "$trapsrc"; sed -n '/^# --- sleep_stage begin/,/^# --- sleep_stage end/p' "$here/vm-session-check.sh"; } > "$sleepsrc"
grep -q '^stage_sleep()' "$sleepsrc" && grep -q '^judge_sleep()' "$sleepsrc" \
    && pass "vm-session-check.sh has the sleep_stage block" || fail "no sleep_stage block in vm-session-check.sh"
sl="$tmp/sleep-run"
runsleep() { # <script text>: runs it with the trap and sleep blocks sourced and the paths under $sl; prints output and the call log
    rm -rf "$sl"; mkdir -p "$sl/conf.d" "$sl/cg"; echo "[Sleep] AllowSuspend=no" > "$sl/conf.d/ruya-vm.conf"
    SESS_LOG="$tmp/sess.log"; : > "$SESS_LOG"
    SESS_LOG="$SESS_LOG" PATH="$tmp/sess-bin:$PATH" VM_SLEEP_CONF="$sl/conf.d/ruya-vm.conf" VM_SLEEP_SAVED="$sl/saved.conf" \
        SLEEP_DROPIN="$sl/suspend.d/zz.conf" SLEEP_STUB="$sl/stub.sh" \
        bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$sleepsrc'; $1" 2>&1
    cat "$SESS_LOG"
}
out="$(runsleep 'stage_sleep /cg/app.scope yes; echo "rc=$?"; [ -f "$vm_sleep_conf" ] && echo conf-there || echo conf-aside; cat "$sleep_dropin"')"
expect_contains "stage_sleep: it succeeds" "$out" "rc=0"
expect_contains "stage_sleep: the no-suspend file is moved aside" "$out" "conf-aside"
expect_contains "stage_sleep: the drop-in clears systemd-sleep's ExecStart" "$out" "ExecStart=
ExecStart=/usr/bin/sh $sl/stub.sh /cg/app.scope"
expect_contains "stage_sleep: yes gives the unit the user-session freeze" "$out" "Environment=SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true"
expect_contains "stage_sleep: systemd reads the drop-in" "$out" "systemctl daemon-reload"
out="$(runsleep 'stage_sleep /cg/app.scope no; cat "$sleep_dropin"')"
expect_lacks "stage_sleep: no keeps the image's user-session setting" "$out" "SYSTEMD_SLEEP_FREEZE_USER_SESSIONS"
out="$(runsleep 'stage_sleep /cg/app.scope yes; exit 1'; ls "$sl" "$sl/conf.d" 2>&1)"
expect_contains "an aborted sleep run reloads systemd after the restore" "$out" "systemctl daemon-reload
systemctl daemon-reload"
expect_contains "an aborted sleep run puts the no-suspend file back" "$out" "ruya-vm.conf"
expect_lacks "an aborted sleep run removes the stub's drop-in" "$(ls "$sl/suspend.d" 2>&1)" "zz.conf"
expect_lacks "an aborted sleep run removes the stub" "$(ls "$sl" 2>&1)" "stub.sh"
out="$(runsleep 'stage_sleep /cg/app.scope yes; unstage_sleep; exit 1')"
[ "$(printf '%s\n' "$out" | grep -c 'daemon-reload')" = 2 ] \
    && pass "a run that restored the sleep itself leaves the trap nothing to do" || fail "the trap restored the sleep twice: $out"
# The stub, run as systemd-suspend.service would run it: what it finds of the app, and user.slice frozen
# and thawed around it with the override.
out="$(runsleep 'stage_sleep "$PWD/cg" no >/dev/null; cd "'"$sl"'"; echo 1 > cg/cgroup.freeze; printf "populated 1\nfrozen 1\n" > cg/cgroup.events; sh "$sleep_stub" "$PWD/cg"; SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=true sh "$sleep_stub" "$PWD/cg"')"
expect_contains "the stub logs the app's freeze" "$out" "ruya-sleep-check: stub freeze=1 frozen=1 users=running"
expect_contains "the stub with the override freezes the user sessions" "$out" "ruya-sleep-check: stub freeze=1 frozen=1 users=frozen"
expect_contains "the stub freezes user.slice, then thaws it" "$out" "systemctl freeze user.slice
systemctl thaw user.slice"
judge() { printf '%s\n' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$sleepsrc'; judge_sleep 'a sleep' ruya-app-1 '$2'; echo \"rc=\$?\"" 2>&1; }
good='ruya-session: the system sleeps, every app is frozen first: 1 running
ruya-session: froze ruya-app-1 (sleep)
ruya-sleep-check: stub freeze=1 frozen=1 users=running
ruya-session: the system woke up, what the sleep froze stays frozen until it is resumed'
out="$(judge "$good" running)"
expect_contains "judge_sleep: the freeze before the stub passes" "$out" "PASS: a sleep: ruya-session froze the app before the sleep began"
expect_contains "judge_sleep: the stub's frozen app passes" "$out" "PASS: a sleep: the sleep found the app frozen"
expect_contains "judge_sleep: the wake after the stub passes" "$out" "PASS: a sleep: ruya-session saw the wake"
expect_lacks "judge_sleep: a good sleep has no FAIL" "$out" "FAIL"
out="$(judge "$good" frozen)"
expect_contains "judge_sleep: the user sessions not as expected fail" "$out" "FAIL: a sleep: the sleep did not find the app frozen with user sessions frozen"
out="$(judge 'ruya-sleep-check: stub freeze=1 frozen=1 users=running
ruya-session: froze ruya-app-1 (sleep)
ruya-session: the system woke up' running)"
expect_contains "judge_sleep: a freeze after the sleep began fails" "$out" "FAIL: a sleep: the app was frozen only after the sleep began"
out="$(judge 'ruya-session: froze ruya-app-1 (sleep)
ruya-sleep-check: stub freeze=0 frozen=0 users=running
ruya-session: the system woke up' running)"
expect_contains "judge_sleep: an app the sleep found running fails" "$out" "FAIL: a sleep: the sleep did not find the app frozen"
out="$(judge 'ruya-session: froze ruya-app-2 (sleep)
ruya-session: froze ruya-app-1 (Freeze)
ruya-sleep-check: stub freeze=1 frozen=1 users=running
ruya-session: the system woke up' running)"
expect_contains "judge_sleep: another app's or the Hub's freeze does not count" "$out" "FAIL: a sleep: no 'froze ruya-app-1 (sleep)' line"
out="$(judge 'ruya-session: froze ruya-app-1 (sleep)
ruya-sleep-check: stub freeze=1 frozen=1 users=running' running)"
expect_contains "judge_sleep: no wake line fails" "$out" "FAIL: a sleep: no 'the system woke up' line after the stub"
# The mode runs both passes, with the shell up, and thaws through Session1 after each wake.
grep -q '^sleep)' "$here/vm-session-check.sh" && grep -q '^# modes:.* sleep ' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh has the sleep mode" || fail "vm-session-check.sh: no sleep mode"
[ "$(grep -c '^    sleep_pass "' "$here/vm-session-check.sh")" = 2 ] && grep -q '^    sleep_pass ".*" yes frozen$' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh sleep: a plain pass and one with the user-session freeze" || fail "vm-session-check.sh sleep: the two passes are not both there"
grep -q 'org.freedesktop.login1.Manager Suspend b false' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh sleep: the suspend goes through logind" || fail "vm-session-check.sh sleep: not logind's Suspend"

# --- vm-session-check.sh: drop_test_apps (RUY-679) -------------------------------------------------
# The cleanup removes what is installed with its output visible; a failed uninstall is a FAIL line and
# returns 1, so `drop_test_apps ... && flatpak remote-delete` keeps the remote (RUY-679: a number in
# $rt made the uninstall fail silently, and the remote-delete then orphaned the runtime).
dropsrc="$tmp/drop.sh"
{ sed -n '/^# --- drop_test_apps begin/,/^# --- drop_test_apps end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- wait_fstate begin/,/^# --- wait_fstate end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- wait_unit_gone begin/,/^# --- wait_unit_gone end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- refused_client_ends begin/,/^# --- refused_client_ends end/p' "$here/vm-session-check.sh"; } > "$dropsrc"
[ -s "$dropsrc" ] && pass "vm-session-check.sh has the drop_test_apps and refused_client_ends blocks" || fail "no drop_test_apps block"
mkdir -p "$tmp/drop-bin"
cat > "$tmp/drop-bin/flatpak" <<'SHIMEOF'
#!/bin/sh
echo "flatpak $*" >> "$DROP_LOG"
case "$1" in
    info) case " $DROP_INSTALLED " in *" $3 "*) exit 0;; *) exit 1;; esac;;
    uninstall) echo "error: uninstall output"; exit "${DROP_RC:-0}";;
    remote-delete) exit 0;;
    list) printf '%s
' "$DROP_LIST" | grep -v '^$'; exit 0;;
esac
exit 0
SHIMEOF
printf '#!/bin/sh\nexec grep -a "froze" "$DROP_JOURNAL" 2>/dev/null\n' > "$tmp/drop-bin/journalctl"
chmod +x "$tmp/drop-bin/flatpak" "$tmp/drop-bin/journalctl"
rundrop() { # <script text> (DROP_* env set by the caller): runs it with the blocks sourced; prints the output and the log
    DROP_LOG="$tmp/drop.log"; : > "$DROP_LOG"
    # vmt-wait: RUY-2050 session drop: "neither defence within 2 s" is a quiet period, not a fence
    DROP_LOG="$DROP_LOG" PATH="$tmp/drop-bin:$PATH" bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; wclient=${fixture_ns}.TestWaylandClient; work='$tmp/drop-work'; REFUSED_WAIT=2; . '$dropsrc'; $1" 2>&1
    cat "$DROP_LOG"
}
mkdir -p "$tmp/drop-work"
out="$(DROP_INSTALLED="org.a org.rt" DROP_RC=1 rundrop 'drop_test_apps org.a org.b org.rt && flatpak remote-delete --system --force r; echo "rc=$?"')"
expect_contains "a failed uninstall is a FAIL line" "$out" "FAIL: flatpak uninstall org.a org.rt failed"
expect_contains "a failed uninstall shows flatpak's own output" "$out" "error: uninstall output"
expect_lacks "a failed uninstall does not delete the remote" "$out" "flatpak remote-delete"
expect_lacks "only installed ids are uninstalled" "$out" "uninstall --system -y org.a org.b"
out="$(DROP_INSTALLED="org.a org.rt" DROP_RC=0 rundrop 'drop_test_apps org.a org.b org.rt && flatpak remote-delete --system --force r; echo "rc=$?"')"
expect_contains "a good uninstall removes the installed ids" "$out" "flatpak uninstall --system -y org.a org.rt"
expect_contains "a good uninstall is followed by the remote-delete" "$out" "flatpak remote-delete --system --force r"
expect_lacks "a good uninstall is not a FAIL" "$out" "FAIL"
# The 0.0.84 orphan: a garbage id ("1794744702") is "not installed" for flatpak info, but the runtime from
# the remote is still there: the function must fail and the remote must stay.
out="$(DROP_INSTALLED="" DROP_LIST="org.rt r" rundrop 'remote=r; drop_test_apps 1794744702 && flatpak remote-delete --system --force r; echo "rc=$?"')"
expect_contains "a garbage id with the runtime still installed is a FAIL line" "$out" "FAIL: still installed from r: org.rt"
expect_lacks "a garbage id does not let the remote be deleted" "$out" "flatpak remote-delete"
out="$(DROP_INSTALLED="" DROP_LIST="org.other flathub" rundrop 'remote=r; drop_test_apps 1794744702; echo "rc=$?"')"
expect_contains "an app of another remote is not ours" "$out" "rc=0"
out="$(DROP_INSTALLED="" rundrop 'drop_test_apps org.a; echo "rc=$?"')"
expect_contains "nothing installed: nothing to do, success" "$out" "rc=0"
expect_lacks "nothing installed: no uninstall call" "$out" "flatpak uninstall"

# --- vm-session-check.sh: running_item, the ListRunning keys of ADR-041 (RUY-1051) -------------------
itemsrc="$tmp/running-item.sh"
sed -n '/^# --- running_item begin/,/^# --- running_item end/p' "$here/vm-session-check.sh" > "$itemsrc"
[ -s "$itemsrc" ] && pass "vm-session-check.sh has the running_item block" || fail "no running_item block in vm-session-check.sh"
listed='{"type":"aa{sv}","data":[[{"instance":{"type":"s","data":"u1"},"app_id":{"type":"s","data":"org.a.B"},"item":{"type":"s","data":"flatpak:org.a.B"},"parent":{"type":"s","data":""}},{"instance":{"type":"s","data":"u2"},"app_id":{"type":"s","data":"org.a.C"}}]]}'
out="$(printf '%s' "$listed" | bash -c ". '$itemsrc'; running_item u1" 2>&1)"
expect_contains "a record with both keys gives item and parent" "$out" "flatpak:org.a.B|"
out="$(printf '%s' "$listed" | bash -c ". '$itemsrc'; running_item u2" 2>&1)"
expect_contains "a record without item and parent is missing" "$out" "missing"
out="$(printf '%s' "$listed" | bash -c ". '$itemsrc'; running_item u9" 2>&1)"
expect_contains "an instance not listed is missing" "$out" "missing"
# ADR-051 (RUY-1548): running_key reads one key of the record (frozen_by).
listed='{"type":"aa{sv}","data":[[{"instance":{"type":"s","data":"u1"},"frozen":{"type":"b","data":true},"frozen_by":{"type":"s","data":"sleep"}},{"instance":{"type":"s","data":"u2"}}]]}'
out="$(printf '%s' "$listed" | bash -c ". '$itemsrc'; running_key u1 frozen_by" 2>&1)"
expect_contains "running_key: the record's frozen_by" "$out" "sleep"
out="$(printf '%s' "$listed" | bash -c ". '$itemsrc'; running_key u2 frozen_by" 2>&1)"
expect_contains "running_key: a record without the key is missing" "$out" "missing"

# --- vm-session-check.sh: app_unit_problem, the launch unit of app-run (RUY-1481) --------------------
unitsrc="$tmp/app-unit.sh"
sed -n '/^# --- app_unit begin/,/^# --- app_unit end/p' "$here/vm-session-check.sh" > "$unitsrc"
[ -s "$unitsrc" ] && pass "vm-session-check.sh has the app_unit block" || fail "no app_unit block in vm-session-check.sh"
# `systemctl show` of a Wayland launch unit as spawner::launch_command_in makes it, once app-run said READY.
unit_good='Type=notify
NotifyAccess=main
TimeoutStartUSec=1min 30s
Environment=SDL_VIDEODRIVER=wayland WAYLAND_DISPLAY=/run/ruya-wayland/ruya-p1
UnsetEnvironment=
StatusText=instance=2468
ExecStart={ path=/usr/bin/ruya-session ; argv[]=/usr/bin/ruya-session app-run '"${fixture_ns}"'.Test-Sleeper ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }'
aup() { printf '%s\n' "$1" | bash -c ". '$unitsrc'; app_unit_problem" 2>&1; }
out="$(aup "$unit_good")"
[ -z "$out" ] && pass "a launch unit of app-run, started with its instance: no problem" || fail "a good launch unit was judged: $out"
# Each line of the good unit changed the way the unit of before (Type=exec, flatpak run, RUY-1453's env) had it.
out="$(aup "$(printf '%s\n' "$unit_good" | sed 's/^Type=notify/Type=exec/')")"
expect_contains "a Type=exec unit is a problem" "$out" "Type is 'exec', not notify"
out="$(aup "$(printf '%s\n' "$unit_good" | sed 's/^NotifyAccess=main/NotifyAccess=none/')")"
expect_contains "NotifyAccess other than main is a problem" "$out" "NotifyAccess is 'none', not main"
out="$(aup "$(printf '%s\n' "$unit_good" | sed 's/^TimeoutStartUSec=.*/TimeoutStartUSec=infinity/')")"
expect_contains "an unbounded start is a problem" "$out" "TimeoutStartUSec is 'infinity', not 1min 30s"
out="$(aup "$(printf '%s\n' "$unit_good" | sed 's#ruya-session app-run #flatpak run --system #; s#path=/usr/bin/ruya-session#path=/usr/bin/flatpak#')")"
expect_contains "a unit that runs flatpak itself is a problem" "$out" "the main process is not ruya-session app-run"
out="$(aup "$(printf '%s\n' "$unit_good" | sed 's#^Environment=.*#Environment=FLATPAK_USER_DIR=/usr/share/ruyaos/flatpak/no-user NOTIFY_SOCKET=/run/x#; s#^UnsetEnvironment=#UnsetEnvironment=NOTIFY_SOCKET#')")"
expect_contains "a set NOTIFY_SOCKET is a problem" "$out" "NOTIFY_SOCKET is set"
expect_contains "an unset NOTIFY_SOCKET is a problem (app-run could not say READY)" "$out" "NOTIFY_SOCKET is in UnsetEnvironment"
expect_contains "a user dir on the unit is a problem (it is the run's)" "$out" "the unit sets FLATPAK_USER_DIR"
for st in "" "instance=" "instance=24x" "instance=2468 more" "ready"; do
    out="$(aup "$(printf '%s\n' "$unit_good" | sed "s/^StatusText=.*/StatusText=$st/")")"
    expect_contains "StatusText '$st' is a problem" "$out" "not instance=<id>"
done
grep -q 'app_scope_names "$user" | grep -qxF "app-flatpak-$sleeper_unit-$run_id.scope"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh checks that the reported instance names the app's active scope" \
    || fail "vm-session-check.sh does not match the reported instance id with the app's scope"

# --- vm-session-check.sh / vm-x11-check.sh: exact_attach, the run attaches its StatusText's scope (RUY-1495) ---
attsrc="$tmp/exact-attach.sh"
sed -n '/^# --- exact_attach begin/,/^# --- exact_attach end/p' "$here/vm-session-check.sh" > "$attsrc"
[ -s "$attsrc" ] && pass "vm-session-check.sh has the exact_attach block" || fail "no exact_attach block in vm-session-check.sh"
att_unit='ruya-app-ruya-p1-'"${fixture_ns}"'.Test-Sleeper.service'
att_scope='app-flatpak-'"${fixture_ns}"'.Test\x2dSleeper-2468.scope'
# ruya-session's journal (-o cat) as scope.rs writes it: an earlier run's attach, other units, then this run's.
att_journal="ruya-session: $att_unit: attached app-flatpak-${fixture_ns}.Test\\x2dSleeper-17.scope (active at READY)
ruya-session: ruya-app-ruya-p1-${fixture_ns}.Other.service: attached app-flatpak-${fixture_ns}.Other-2468.scope (active at READY)
ruya-session: $att_unit: attached $att_scope (not yet active at READY)"
ea() { printf '%s\n' "$1" | bash -c ". '$attsrc'; exact_attach \"\$1\" \"\$2\"" _ "$2" "$3" 2>&1; }
out="$(ea "$att_journal" "$att_unit" "$att_scope")"
[ "$out" = "not yet active at READY" ] && pass "exact_attach: the last attach of the unit names the scope, not yet active at READY" \
    || fail "exact_attach on the run's own attach: $out"
out="$(ea "$(printf '%s\n' "$att_journal" | sed 's/(not yet active at READY)$/(active at READY)/')" "$att_unit" "$att_scope")"
[ "$out" = "active at READY" ] && pass "exact_attach: active at READY" || fail "exact_attach, active at READY: $out"
# The run attached another scope of its app (the fuzzy attach of before RUY-1495, or an Electron zygote).
out="$(ea "$att_journal" "$att_unit" 'app-flatpak-'"${fixture_ns}"'.Test\x2dSleeper-17.scope')"
expect_contains "exact_attach: a scope other than the StatusText's is a problem" "$out" "problem: attached $att_scope, not"
# No id read (run_id empty): the expected name has no instance.
out="$(ea "$att_journal" "$att_unit" 'app-flatpak-'"${fixture_ns}"'.Test\x2dSleeper-.scope')"
expect_contains "exact_attach: an empty instance id is a problem" "$out" "problem:"
out="$(ea "$(printf '%s\n' "$att_journal" | head -2)" "ruya-app-ruya-p1-${fixture_ns}.Missing.service" "$att_scope")"
expect_contains "exact_attach: no attach line is a problem" "$out" "problem: no 'ruya-app-ruya-p1-${fixture_ns}.Missing.service: attached' line"
# The line of before RUY-1495 says nothing of READY.
out="$(ea "ruya-session: $att_unit: attached $att_scope" "$att_unit" "$att_scope")"
expect_contains "exact_attach: an attach line without its READY state is a problem" "$out" "does not say whether the scope was active at READY"
grep -q 'exact_attach "$inst" "app-flatpak-$sleeper_unit-$run_id.scope"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh judges the run's attach with exact_attach" || fail "vm-session-check.sh does not use exact_attach"
grep -q 'the adopted run attached' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh restart judges the adopted run's attach" || fail "vm-session-check.sh restart does not judge the adopted run's attach"
grep -q 'exact_attach "$inst" "app-flatpak-$xapp-$run_id.scope"' "$here/vm-x11-check.sh" \
    && pass "vm-x11-check.sh judges the X11 run's attach with exact_attach" || fail "vm-x11-check.sh does not use exact_attach"

# --- vm-session-check.sh steam-pause: steam_pair finds Steam and its game (RUY-1054) -----------------
pairsrc="$tmp/steam-pair.sh"
sed -n '/^# --- steam_pair begin/,/^# --- steam_pair end/p' "$here/vm-session-check.sh" > "$pairsrc"
[ -s "$pairsrc" ] && pass "vm-session-check.sh has the steam_pair block" || fail "no steam_pair block in vm-session-check.sh"
listed='{"type":"aa{sv}","data":[[{"instance":{"type":"s","data":"st"},"item":{"type":"s","data":"flatpak:com.valvesoftware.Steam"},"parent":{"type":"s","data":""}},{"instance":{"type":"s","data":"st:steam-70"},"item":{"type":"s","data":"steam:70"},"parent":{"type":"s","data":"st"}}]]}'
out="$(printf '%s' "$listed" | bash -c ". '$pairsrc'; steam_pair" 2>&1)"
expect_contains "steam_pair names Steam, its game and the game's appid" "$out" "st|st:steam-70|70"
listed='{"type":"aa{sv}","data":[[{"instance":{"type":"s","data":"st"},"item":{"type":"s","data":"flatpak:com.valvesoftware.Steam"},"parent":{"type":"s","data":""}}]]}'
out="$(printf '%s' "$listed" | bash -c ". '$pairsrc'; steam_pair" 2>&1)"
expect_contains "steam_pair without a game is none" "$out" "none"

# steam_scope_game asks the product's probe (a stub here) and never reads the processes itself: a
# reaper that carries the game's id inside the client's scope (ADR-041 point 2) is the probe's call.
scopesrc="$tmp/steam-scope-game.sh"
sed -n '/^# --- steam_scope_game begin/,/^# --- steam_scope_game end/p' "$here/vm-session-check.sh" > "$scopesrc"
[ -s "$scopesrc" ] && pass "vm-session-check.sh has the steam_scope_game block" || fail "no steam_scope_game block in vm-session-check.sh"
stub='steam_probe() { case "$2" in game.scope) echo 70;; reaper.scope) ;; late.scope) n=$(cat "$tmp/n" 2>/dev/null || echo 0); echo $((n+1)) > "$tmp/n"; [ "$n" -ge 2 ] && echo 70 || return 3;; *) return 3;; esac; }'
sg() { bash -c "tmp='$tmp'; . '$scopesrc'; $stub; PROBE_RETRY_SLEEP=0 steam_scope_game ruya-p1 $1" 2>&1; }
expect_contains "steam_scope_game: the probe's appid is the game's scope" "$(sg game.scope)" "70"
expect_contains "steam_scope_game: an empty probe (a reaper in the client's scope) is Steam's own" "$(sg reaper.scope)" "-"
rm -f "$tmp/n"
expect_contains "steam_scope_game: exit 3 is retried until decided" "$(sg late.scope)" "70"
expect_contains "steam_scope_game: always undecided is ?" "$(sg stuck.scope)" "?"

# --- vm-session-check.sh display: the refused client (RUY-679) -------------------------------------
# Passes on AppExited, or on the unit frozen with "its profile is not signed in"; fails on neither.
echo '{"member":"AppExited","x":"'"${fixture_ns}"'.TestWaylandClient"}' > "$tmp/drop-work/signals.log"
out="$(DROP_JOURNAL=/dev/null rundrop 'refused_client_ends ruya-app-1 0 "the client"; echo "rc=$?"')"
expect_contains "refused client: AppExited passes" "$out" "PASS: the client ended (AppExited)"
: > "$tmp/drop-work/signals.log"
echo "froze ruya-app-1: its profile is not signed in" > "$tmp/drop.journal"
out="$(DROP_JOURNAL="$tmp/drop.journal" rundrop 'refused_client_ends ruya-app-1 0 "the client"; echo "rc=$?"')"
expect_contains "refused client: the frozen unit passes" "$out" "PASS: the client is frozen by ruya-session"
expect_contains "refused client: the frozen unit returns 0" "$out" "rc=0"
out="$(DROP_JOURNAL="$tmp/drop.journal" rundrop 'refused_client_ends ruya-app-2 0 "the client"; echo "rc=$?"')"
expect_contains "refused client: another unit's frozen line does not count" "$out" "FAIL: the client neither ended nor was frozen"
# RUY-1852: refused_or_frozen: the compositor's refusal or ruya-session's freeze of the unit; neither is a FAIL.
echo "ruya-compositor: refused window of uid 1001 pid 5 profile - reason nobody-signed-in" > "$tmp/shell.log"
rof='shell_log_since() { cat "$SHELL_LOG"; }; refused_or_frozen ruya-app-1 0 "refused (surface|window) of uid 1001 .*nobody-signed-in" 2 "the client"; echo "rc=$?"'
out="$(SHELL_LOG="$tmp/shell.log" DROP_JOURNAL=/dev/null rundrop "$rof")"
expect_contains "refused or frozen: the compositor's refusal passes" "$out" "PASS: the compositor refused the client"
expect_contains "refused or frozen: the refusal returns 0" "$out" "rc=0"
echo "ruya-compositor: refused window of uid 1002 pid 5 profile - reason other-user" > "$tmp/shell.log"
out="$(SHELL_LOG="$tmp/shell.log" DROP_JOURNAL=/dev/null rundrop "$rof")"
expect_contains "refused or frozen: a refusal of another uid or reason does not count" "$out" "FAIL: neither the compositor refused the client nor ruya-session froze it within 2 s"
: > "$tmp/shell.log"
echo "froze ruya-app-1: its profile is not signed in" > "$tmp/drop.journal"
out="$(SHELL_LOG="$tmp/shell.log" DROP_JOURNAL="$tmp/drop.journal" rundrop "$rof")"
expect_contains "refused or frozen: the freeze alone passes (no refusal is logged)" "$out" "PASS: ruya-session froze the client as it started"
expect_contains "refused or frozen: the freeze returns 0" "$out" "rc=0"
out="$(SHELL_LOG="$tmp/shell.log" DROP_JOURNAL=/dev/null rundrop "$rof")"
expect_contains "refused or frozen: neither defence is a FAIL" "$out" "FAIL: neither the compositor refused the client nor ruya-session froze it within 2 s"
expect_contains "refused or frozen: neither defence returns 1" "$out" "rc=1"
out="$(SHELL_LOG="$tmp/shell.log" DROP_JOURNAL="$tmp/drop.journal" rundrop "${rof//ruya-app-1/ruya-app-2}")"
expect_contains "refused or frozen: another unit's freeze does not count" "$out" "FAIL: neither the compositor refused the client"
display_src="$(sed -n '/^display)$/,/^[a-z-]*)$/p' "$here/vm-session-check.sh")"
for want in 'refused_or_frozen "$inst0" "$t0"' 'refused_or_frozen "$inst2" "$t4"' 'refused_client_ends "$inst0" "$t0"' 'refused_client_ends "$inst2" "$t4"'; do
    printf '%s\n' "$display_src" | grep -q -F "$want" && pass "display checks: $want" || fail "display does not check: $want"
done

# --- vm-session-check.sh check: the sweep's FreezerState wait (RUY-708) ----------------------------
# The first read caught the unit mid-thaw; the FAIL then printed `running`. wait_fstate waits, and
# prints the value it tested.
out="$(rundrop 'n=0; fstate() { n=$((n + 1)); [ "$n" -ge 2 ] && echo running || echo thawing; }; wait_fstate u unit running 5; echo "rc=$?"')"
expect_contains "wait_fstate: thawing, then running passes" "$out" "PASS: unit is running"
expect_contains "wait_fstate: thawing, then running returns 0" "$out" "rc=0"
out="$(rundrop 'fstate() { echo frozen; }; wait_fstate u unit running 1; echo "rc=$?"')"
expect_contains "wait_fstate: a stuck frozen unit fails, naming the value tested" "$out" "FAIL: unit: FreezerState frozen, not running"
expect_contains "wait_fstate: a stuck frozen unit returns 1" "$out" "rc=1"
# RUY-711: assert_fstate reads once. The fake answers `frozen` the first time and `running` after, so a
# FAIL that re-read for its message would print `running`, a value the test never judged.
out="$(rundrop 'reads="$work/fstate-reads"; : > "$reads"; fstate() { echo x >> "$reads"; [ "$(wc -l < "$reads")" -ge 2 ] && echo running || echo frozen; }; assert_fstate u unit running "unit runs" "after Thaw"; echo "rc=$? reads=$(wc -l < "$reads")"')"
expect_contains "assert_fstate: a FAIL names the value it judged" "$out" "FAIL: unit: FreezerState frozen after Thaw"
expect_contains "assert_fstate: a FAIL returns 1 after one read" "$out" "rc=1 reads=1"
out="$(rundrop 'reads="$work/fstate-reads"; : > "$reads"; fstate() { echo x >> "$reads"; [ "$(wc -l < "$reads")" -ge 2 ] && echo thawing || echo frozen; }; assert_fstate u unit frozen "unit stays frozen" "after Thaw"; echo "rc=$? reads=$(wc -l < "$reads")"')"
expect_contains "assert_fstate: a PASS prints the ok text" "$out" "PASS: unit stays frozen"
expect_contains "assert_fstate: a PASS returns 0 after one read" "$out" "rc=0 reads=1"
# RUY-1342: after a Stop the unit is "deactivating" for a while (ListRunning no longer lists it), and a Launch
# then answers already-running: the restart mode waits for the unit to be inactive, not for ListRunning.
# The fake manager answers deactivating twice, then inactive; asks with the user's manager (-M user@.host).
SYSTEMCTL_FAKE='systemctl() { echo "systemctl $*" >> "$work/sc.log"; case "$*" in "--user -M ruya-p1@.host is-active u.service") echo x >> "$work/sc.n"; [ "$(wc -l < "$work/sc.n")" -ge 3 ] && echo "${FAKE_END:-inactive}" || echo deactivating;; *) echo "unexpected: $*";; esac; }; sleep() { :; }; : > "$work/sc.n"; : > "$work/sc.log"'
scrun() { rundrop "$SYSTEMCTL_FAKE"'; wait_unit_gone ruya-p1 u.service '"$1"'; echo "rc=$?"; cat "$work/sc.log"'; } # <seconds>; FAKE_END in the environment
out="$(scrun 5)"
expect_contains "wait_unit_gone: deactivating, then inactive passes after the third read" "$out" "PASS: u.service is gone (inactive, after 2 s)"
expect_contains "wait_unit_gone: it asks the user's manager about the unit" "$out" "systemctl --user -M ruya-p1@.host is-active u.service"
expect_contains "wait_unit_gone: a gone unit returns 0" "$out" "rc=0"
out="$(FAKE_END=failed scrun 5)"
expect_contains "wait_unit_gone: a failed unit is gone too" "$out" "PASS: u.service is gone (failed, after 2 s)"
out="$(FAKE_END=deactivating scrun 3)"
expect_contains "wait_unit_gone: a unit that stays deactivating fails, naming the state read" "$out" "FAIL: u.service is still 'deactivating' after 3 s"
expect_contains "wait_unit_gone: a unit that stays deactivating returns 1" "$out" "rc=1"
out="$(FAKE_END=active scrun 3)"
expect_contains "wait_unit_gone: an active unit is not gone" "$out" "FAIL: u.service is still 'active' after 3 s"
# RUY-1551: an empty name (a launch that failed) fails at once and asks the manager nothing ("Failed to mangle name").
out="$(rundrop "$SYSTEMCTL_FAKE"'; wait_unit_gone ruya-p1 "" 30; echo "rc=$?"; echo "asked=$(wc -l < "$work/sc.log")"')"
expect_contains "wait_unit_gone: an empty unit name fails" "$out" "FAIL: wait_unit_gone: no unit name to wait for"
expect_contains "wait_unit_gone: an empty unit name returns 1" "$out" "rc=1"
expect_contains "wait_unit_gone: an empty unit name asks the manager nothing" "$out" "asked=0"
# Every wait after a Stop in the restart mode goes through it (not through ListRunning, which hides Stopping).
restart_src="$(sed -n '/^restart)$/,/^[a-z-]*)$/p' "$here/vm-session-check.sh")"
[ "$(printf '%s\n' "$restart_src" | grep -c 'wait_unit_gone "$user" "\$inst')" -eq 3 ] \
    && pass "vm-session-check.sh restart: the three waits after a Stop ask the unit" || fail "vm-session-check.sh restart: a wait after a Stop does not use wait_unit_gone"
# RUY-1551: no Stop in the restart mode names an instance a failed launch left empty (each sits under its guard).
# A guarded Stop is `[ -n "$v" ] && stop_app "$v"` on its line, or the line after `if [ -n "$v" ]; then`.
for v in inst2 inst4; do
    counts="$(printf '%s\n' "$restart_src" | awk -v v="$v" '
        index($0, "stop_app \"$" v "\"") { n++; if (!index($0, "[ -n \"$" v "\" ] && stop_app") && !index(prev, "if [ -n \"$" v "\" ]; then")) bad++ }
        { prev = $0 }
        END { print n + 0, bad + 0 }')"
    case "$counts" in
        "0 "*) fail "vm-session-check.sh restart: no Stop of \$$v found" ;;
        *" 0") pass "vm-session-check.sh restart: every Stop of \$$v is guarded against an empty name ($counts)" ;;
        *) fail "vm-session-check.sh restart: a Stop of \$$v is not guarded against an empty name ($counts)" ;;
    esac
done
# ADR-052 (RUY-1551): the frozen-kill mode is listed and judges what the ticket asks. RUY-1838: its kill and judgement
# are kill_frozen_run and judge_killed_end, which `frozen-adopt` uses too (one copy).
grep -q '^# modes:.* frozen-kill ' "$here/vm-session-check.sh" && grep -q '^frozen-kill)$' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh has the frozen-kill mode" || fail "vm-session-check.sh: no frozen-kill mode"
fk_src="$(sed -n '/^frozen-kill)$/,/^[a-z-]*)$/p' "$here/vm-session-check.sh")"
for want in 'frozen_sign_out || exit 1' 'start_frozen_run || { kill "$mon" 2>/dev/null; frozen_sign_in; exit 1; }' 'kill_frozen_run "$finst"'; do
    printf '%s\n' "$fk_src" | grep -q -F "$want" && pass "frozen-kill runs: $want" || fail "frozen-kill does not run: $want"
done
# The profile is signed in again on the failure branch (above) and at the end: two calls (RUY-1838 review).
[ "$(printf '%s\n' "$fk_src" | grep -c -F 'frozen_sign_in')" -eq 2 ] \
    && pass "frozen-kill signs the profile in again on both paths" || fail "frozen-kill: frozen_sign_in is not called on both the failure branch and the end"
kfr_src="$(sed -n '/^kill_frozen_run() {$/,/^}$/p' "$here/vm-session-check.sh")"
for want in 'wait_sig "\"member\":\"AppExited\".*$finst" 10' 'judge_killed_end "$work/signals.log" "$finst"' 'thawed $finst (scope gone)' 'wait_unit_gone "$user" "$finst" 10' "kill --signal=SIGKILL" 'running | grep -q "$finst"'; do
    printf '%s\n' "$kfr_src" | grep -q -F "$want" && pass "kill_frozen_run checks: $want" || fail "kill_frozen_run does not check: $want"
done
# judge_killed_end: the signal log of a killed frozen run (lines of `busctl --json=short monitor`).
killsrc="$tmp/killed-end.sh"
{ sed -n '/^# --- judge_killed_end begin/,/^# --- judge_killed_end end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- judge_adopted_frozen begin/,/^# --- judge_adopted_frozen end/p' "$here/vm-session-check.sh"
  sed -n '/^# --- running_item begin/,/^# --- running_item end/p' "$here/vm-session-check.sh"; } > "$killsrc"
[ -s "$killsrc" ] && pass "vm-session-check.sh has the judge_killed_end and judge_adopted_frozen blocks" || fail "no judge_killed_end block in vm-session-check.sh"
runkill() { bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$killsrc'; judge_killed_end '$tmp/killed.log' ruya-app-ruya-p1-a.service; echo \"rc=\$?\"" 2>&1; }
k_exit='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-a.service","a",137,"killed"]}}'
k_crash='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-a.service","a",1,"crashed"]}}'
k_other='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-b.service","b",137,"killed"]}}'
k_thaw='{"type":"signal","interface":"org.ruyaos.Session1","member":"FrozenChanged","payload":{"signature":"sb","data":["ruya-app-ruya-p1-a.service",false]}}'
k_thaw_b='{"type":"signal","interface":"org.ruyaos.Session1","member":"FrozenChanged","payload":{"signature":"sb","data":["ruya-app-ruya-p1-b.service",false]}}'
printf '%s\n' "$k_exit" > "$tmp/killed.log"
out="$(runkill)"
expect_contains "judge_killed_end: AppExited killed alone passes the reason" "$out" "PASS: reason killed"
expect_contains "judge_killed_end: no thaw announced passes" "$out" "PASS: no FrozenChanged(false) for it: AppExited alone"
expect_lacks "judge_killed_end: a good run has no FAIL" "$out" "FAIL"
printf '%s\n' "$k_thaw_b" "$k_exit" > "$tmp/killed.log"
out="$(runkill)"
expect_contains "judge_killed_end: another instance's thaw does not count" "$out" "PASS: no FrozenChanged(false) for it: AppExited alone"
printf '%s\n' "$k_crash" > "$tmp/killed.log"
out="$(runkill)"
expect_contains "judge_killed_end: a reason other than killed fails" "$out" "FAIL: the AppExited of the killed frozen app is not killed"
printf '%s\n' "$k_thaw" "$k_exit" > "$tmp/killed.log"
out="$(runkill)"
expect_contains "judge_killed_end: a FrozenChanged(false) fails" "$out" "FAIL: a FrozenChanged(false) was sent for it"
printf '%s\n' "$k_other" "$k_thaw" > "$tmp/killed.log"
out="$(runkill)"
expect_contains "judge_killed_end: another instance's AppExited does not count" "$out" "FAIL: no AppExited for ruya-app-ruya-p1-a.service in the signals"
expect_contains "judge_killed_end: no AppExited returns 1" "$out" "rc=1"
# judge_adopted_frozen: what the restarted ruya-session lists of an adopted frozen run, and its unit's FreezerState.
runadopt() { printf '%s' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$killsrc'; judge_adopted_frozen ruya-app-ruya-p1-a.service $2; echo \"rc=\$?\"" 2>&1; }
a_json() { printf '{"type":"aa{sv}","data":[[{"instance":{"type":"s","data":"ruya-app-ruya-p1-a.service"},"frozen":{"type":"b","data":%s}}]]}' "$1"; }
out="$(runadopt "$(a_json true)" frozen)"
expect_contains "judge_adopted_frozen: listed frozen, unit frozen passes" "$out" "PASS: the adopted ruya-app-ruya-p1-a.service is listed frozen and its unit is still frozen"
expect_contains "judge_adopted_frozen: the good case returns 0" "$out" "rc=0"
out="$(runadopt '{"type":"aa{sv}","data":[[]]}' frozen)"
expect_contains "judge_adopted_frozen: a run the restart lost fails" "$out" "FAIL: ListRunning after the restart does not list ruya-app-ruya-p1-a.service"
expect_contains "judge_adopted_frozen: a run the restart lost returns 1" "$out" "rc=1"
out="$(runadopt "$(a_json false)" frozen)"
expect_contains "judge_adopted_frozen: listed as running fails" "$out" "FAIL: ListRunning lists ruya-app-ruya-p1-a.service with frozen 'False', not True"
out="$(runadopt "$(a_json true)" running)"
expect_contains "judge_adopted_frozen: a thawed unit fails" "$out" "FAIL: the unit of ruya-app-ruya-p1-a.service has FreezerState 'running' after the restart, not frozen"
out="$(runadopt "$(a_json true)" '')"
expect_contains "judge_adopted_frozen: an unread FreezerState fails" "$out" "FAIL: the unit of ruya-app-ruya-p1-a.service has FreezerState '' after the restart, not frozen"
# RUY-1838: the frozen-adopt mode is listed (header, usage, queue) and runs what the ticket asks, in order.
grep -q '^# modes:.* frozen-adopt ' "$here/vm-session-check.sh" && grep -q '^frozen-adopt)$' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh has the frozen-adopt mode" || fail "vm-session-check.sh: no frozen-adopt mode"
grep -q 'frozen-kill|frozen-adopt|shutdown' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh's usage line names frozen-adopt" || fail "vm-session-check.sh's usage line does not name frozen-adopt"
grep -q '"vm-session-check.sh frozen-adopt"' "$here/vm-queue.ps1" \
    && pass "vm-queue.ps1's default list has vm-session-check.sh frozen-adopt" || fail "vm-queue.ps1's default list lacks vm-session-check.sh frozen-adopt"
fa_src="$(sed -n '/^frozen-adopt)$/,/^[a-z-]*)$/p' "$here/vm-session-check.sh")"
fa_want() { # <text of the mode, in order, one per line>: each must be found after the one before it
    local at=0 line got
    while IFS= read -r line; do
        got="$(printf '%s\n' "$fa_src" | grep -n -F -- "$line" | cut -d: -f1 | awk -v at="$at" '$1 > at { print; exit }')"
        if [ -n "$got" ]; then pass "frozen-adopt runs, in order: $line"; at="$got"; else fail "frozen-adopt does not run (after line $at): $line"; return 1; fi
    done
}
fa_want <<'EOF'
frozen_sign_out || exit 1
start_frozen_run "before the restart"
restart_adopting "$finst"
stop_app "$finst"
judge_secs "AppExited after the Stop of the adopted frozen run"
judge_stop_order "$work/signals.log" "$finst"
'"quit"'
wait_unit_gone "$user" "$finst" 10
start_frozen_run "before the restart"
restart_adopting "$finst"
kill_frozen_run "$finst"
frozen_sign_in
EOF
fa_judge="$(printf '%s\n' "$fa_src" | grep -F 'judge_secs "AppExited after the Stop of the adopted frozen run"')"
case "$fa_judge" in *'" 0 10') pass "frozen-adopt judges the Stop's end within 0-10 s";; *) fail "frozen-adopt: the Stop's window is not 0-10 s: $fa_judge";; esac
ra_src="$(sed -n '/^restart_adopting() {$/,/^}$/p' "$here/vm-session-check.sh")"
for want in 'systemctl restart ruya-session' 'adopted $1' 'running | judge_adopted_frozen "$1" "$(fstate "$user" "$1")"'; do
    printf '%s\n' "$ra_src" | grep -q -F "$want" && pass "restart_adopting checks: $want" || fail "restart_adopting does not check: $want"
done
# RUY-1667: a failed LaunchItem has no unit: its stop and wait sit inside `if [ -n "$inst_item" ]` (no "Failed to mangle name").
[ "$(grep -B1 'stop_app "\$inst_item"' "$here/vm-session-check.sh" | head -n 1)" = '    if [ -n "$inst_item" ]; then' ] \
    && [ "$(grep -A1 'stop_app "\$inst_item"' "$here/vm-session-check.sh" | tail -n 1 | tr -d ' ')" = 'wait_unit_gone"$user""$inst_item"30' ] \
    && pass "vm-session-check.sh restart: no stop or wait on an empty LaunchItem unit" || fail "vm-session-check.sh restart: the LaunchItem unit is stopped without a guard"
grep -q 'until ! running | grep -q' "$here/vm-session-check.sh" \
    && fail "vm-session-check.sh: a wait on ListRunning (which hides Stopping instances) is back" || pass "vm-session-check.sh: no wait on ListRunning (RUY-1342)"
# restart/check/kill clean up the display check's app too: it needs the runtime they remove. RUY-736:
# and the stubborn app of `kill` (installed from the same remote). RUY-888: and the saver of `shutdown`.
for c in 'vm-session-check.sh'; do
    [ "$(grep -c 'drop_test_apps "$wclient" "$sleeper" "$crasher" "$stubborn" "$saver" \("$image_app" \)\?"$rt"' "$here/$c")" -ge 6 ]         && pass "$c: every full cleanup also removes the display check's app, the stubborn app and the saver (RUY-708, RUY-736, RUY-888)" || fail "$c: a cleanup leaves $wclient, $stubborn or $saver, which keeps the runtime installed"
done
[ "$(grep -c 'drop_test_apps "$wclient" "$sleeper" "$crasher" "$rt"' "$here/vm-session-check.sh")" -eq 0 ] \
    && pass "vm-session-check.sh: no cleanup without the stubborn app (RUY-736)" || fail "vm-session-check.sh: a cleanup leaves the stubborn app installed"
[ "$(grep -c 'drop_test_apps .*"$stubborn" "$rt"' "$here/vm-session-check.sh")" -eq 0 ] \
    && pass "vm-session-check.sh: no cleanup without the saver (RUY-888)" || fail "vm-session-check.sh: a cleanup leaves the saver installed"

# --- vm-session-check.sh shutdown: a clean end (RUY-888) -------------------------------------------
# The verdict on the journal after StopAll and the user manager's stop: the Dell's two kill lines FAIL.
cleansrc="$tmp/clean.sh"
sed -n '/^# --- judge_clean_end begin/,/^# --- judge_clean_end end/p' "$here/vm-session-check.sh" > "$cleansrc"
[ -s "$cleansrc" ] && pass "vm-session-check.sh has the judge_clean_end block" || fail "no judge_clean_end block in vm-session-check.sh"
runclean() { # <journal text> <uid>
    printf '%s\n' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$cleansrc'; judge_clean_end 'the stops' '$2'; echo \"rc=\$?\"" 2>&1
}
out="$(runclean 'ruya-session: every app has ended (StopAll)
Stopped user@1001.service - User Manager for UID 1001.' 1001)"
expect_contains "judge_clean_end: a clean end passes" "$out" "PASS: the stops: no SIGKILL"
expect_contains "judge_clean_end: a clean end returns 0" "$out" "rc=0"
out="$(runclean 'user@1001.service: Killing process 4242 (ironwail) with signal SIGKILL.' 1001)"
expect_contains "judge_clean_end: the manager's SIGKILL fails" "$out" "FAIL: the stops: the journal shows a kill: user@1001.service: Killing process 4242"
expect_contains "judge_clean_end: the manager's SIGKILL returns 1" "$out" "rc=1"
out="$(runclean 'Cannot stop frozen unit ruya-app-ruya-p1-io.github.lavenderdotpet.LibreQuake.service.' 1001)"
expect_contains "judge_clean_end: a frozen unit that cannot stop fails" "$out" "FAIL: the stops: the journal shows a kill: Cannot stop frozen unit"
out="$(runclean 'user@1002.service: Killing process 7 (sleep) with signal SIGKILL.' 1001)"
expect_contains "judge_clean_end: another user's manager does not count" "$out" "rc=0"
grep -q 'printf .%s\\n. "$prev" | judge_clean_end "the shutdown" "$puid"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh shutdown-verify judges the previous boot's journal" || fail "vm-session-check.sh shutdown-verify: the journal is not judged"
grep -q 'prev="$(journalctl -b -1 ' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh shutdown-verify reads the boot that went down" || fail "vm-session-check.sh shutdown-verify: not the previous boot"
grep -q 'bash /root/$($halves.script) shutdown"' "$here/vm-reboot-check.ps1" \
    && grep -q 'bash /root/$($halves.script) shutdown-verify"' "$here/vm-reboot-check.ps1" \
    && grep -q 'if ($Shutdown) { $halves = @{ script = "vm-session-check.sh"' "$here/vm-reboot-check.ps1" \
    && pass "vm-reboot-check.ps1 -Shutdown runs both halves around the reboot" || fail "vm-reboot-check.ps1: the shutdown halves are not run"

# --- vm-input-check.sh shutdown: a frozen game keeps its pads while the system goes down (RUY-1238) ------------
# The verdict on the previous boot's journal: after "the system goes down", no pad destroyed and no route shell or
# locked before the game's unit ended; what came before the shutdown or after the end does not count.
padsrc="$tmp/shutdownpads.sh"
sed -n '/^# --- judge_shutdown_pads begin/,/^# --- judge_shutdown_pads end/p' "$here/vm-input-check.sh" > "$padsrc"
[ -s "$padsrc" ] && pass "vm-input-check.sh has the judge_shutdown_pads block" || fail "no judge_shutdown_pads block in vm-input-check.sh"
runpads() { # <journal text, -o short-unix> <unit end>
    printf '%s\n' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$padsrc'; judge_shutdown_pads '$2'; echo \"rc=\$?\"" 2>&1
}
pads_down='100.000000 ruya ruya-session[9]: ruya-session: the system goes down, stopping every app first: 1 running'
out="$(runpads "90.000000 ruya ruya-inputd[7]: ruya-inputd: virtual pad ruya-input/pad1 destroyed
$pads_down
101.000000 ruya ruya-inputd[7]: ruya-inputd: route overlay instance 'ruya-app-x.service' app '${fixture_ns}.TestWaylandClient' profile 'p1'
105.500000 ruya ruya-inputd[7]: ruya-inputd: route shell instance '' app '' profile 'p1'
105.600000 ruya ruya-inputd[7]: ruya-inputd: virtual pad ruya-input/pad1 destroyed" 104.250000)"
expect_contains "judge_shutdown_pads: the pads going after the unit's end pass" "$out" "PASS: journal: no virtual pad destroyed and no route away from the game"
expect_contains "judge_shutdown_pads: a pass returns 0 (a destroy before the shutdown does not count)" "$out" "rc=0"
out="$(runpads "$pads_down
102.000000 ruya ruya-inputd[7]: ruya-inputd: virtual pad ruya-input/pad1 destroyed" 104.250000)"
expect_contains "judge_shutdown_pads: a pad destroyed before the unit's end fails" "$out" "FAIL: journal: the game lost its pads while it quit"
expect_contains "judge_shutdown_pads: that FAIL returns 1" "$out" "rc=1"
out="$(runpads "$pads_down
100.500000 ruya ruya-inputd[7]: ruya-inputd: route shell instance '' app '' profile 'p1'" 104.250000)"
expect_contains "judge_shutdown_pads: the route shell before the unit's end fails" "$out" "FAIL: journal: the game lost its pads while it quit"
out="$(runpads "$pads_down
100.500000 ruya ruya-inputd[7]: ruya-inputd: route locked instance '' app '' profile ''" 104.250000)"
expect_contains "judge_shutdown_pads: the route locked before the unit's end fails" "$out" "FAIL: journal: the game lost its pads while it quit"
out="$(runpads "103.000000 ruya ruya-inputd[7]: ruya-inputd: virtual pad ruya-input/pad1 destroyed" 104.250000)"
expect_contains "judge_shutdown_pads: no 'the system goes down' line fails" "$out" "FAIL: journal: no 'the system goes down' line"
expect_contains "judge_shutdown_pads: that FAIL returns 1" "$out" "rc=1"
out="$(runpads "$pads_down" "")"
expect_contains "judge_shutdown_pads: no line of the game's unit fails" "$out" "FAIL: journal: no line of the game's unit"
out="$(runpads "$pads_down" 99.000000)"
expect_contains "judge_shutdown_pads: a unit that ended before the shutdown fails" "$out" "FAIL: journal: the game's unit ended at 99.000000, before the system went down"
grep -q 'journalctl -b -1 --no-pager -o short-unix 2>/dev/null | judge_shutdown_pads "$unit_ts"' "$here/vm-input-check.sh" \
    && grep -q 'unit_ts="$(journalctl -b -1 _SYSTEMD_USER_UNIT="$inst" + USER_UNIT="$inst" ' "$here/vm-input-check.sh" \
    && pass "vm-input-check.sh shutdown-verify judges the previous boot's journal against the game's unit" || fail "vm-input-check.sh shutdown-verify: not the previous boot or not the game's unit"
grep -q 'if ($PadShutdown) {' "$here/vm-reboot-check.ps1" && grep -q 'script = "vm-input-check.sh"; files = @("vm-input-check.sh", "vm-input-probe.py"' "$here/vm-reboot-check.ps1" \
    && pass "vm-reboot-check.ps1 -PadShutdown runs vm-input-check.sh's halves with the probe" || fail "vm-reboot-check.ps1: -PadShutdown does not run vm-input-check.sh's halves"

# --- vm-session-check.sh check: the app unit's limits (RUY-855) ------------------------------------
limsrc="$tmp/limits.sh"
sed -n '/^# --- judge_limits begin/,/^# --- judge_limits end/p' "$here/vm-session-check.sh" > "$limsrc"
[ -s "$limsrc" ] && pass "vm-session-check.sh has the judge_limits block" || fail "no judge_limits block in vm-session-check.sh"
runlimits() { # <show output> <MemTotal kB> <cgroup root>
    printf '%s\n' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$limsrc'; judge_limits 'limits' $2 '$3'; echo \"rc=\$?\"" 2>&1
}
cgroot="$tmp/cgroot"
mkdir -p "$cgroot/u/a" "$cgroot/u/b" "$cgroot/u/c"
printf '15461882265\n' > "$cgroot/u/a/memory.max"; printf '8192\n' > "$cgroot/u/a/pids.max"
printf 'max\n' > "$cgroot/u/b/memory.max"; printf '8192\n' > "$cgroot/u/b/pids.max"
printf '15461882265\n' > "$cgroot/u/c/memory.max"
showfor() { printf 'MemoryMax=%s\nTasksMax=%s\nControlGroup=/u/%s\n' "$1" "$2" "$3"; }
out="$(runlimits "$(showfor 15461882265 8192 a)" 16777216 "$cgroot")"
expect_contains "judge_limits: 90% of 16 GiB, 8192 and the kernel's files pass" "$out" "PASS: limits: memory.max=15461882265 bytes and pids.max=8192 in the kernel"
expect_contains "judge_limits: a good unit returns 0" "$out" "rc=0"
out="$(runlimits "$(showfor infinity 8192 a)" 16777216 "$cgroot")"
expect_contains "judge_limits: no memory limit fails" "$out" "FAIL: limits: MemoryMax is 'infinity'"
out="$(runlimits "$(showfor 15461882265 15000 a)" 16777216 "$cgroot")"
expect_contains "judge_limits: another TasksMax fails" "$out" "FAIL: limits: TasksMax is '15000'"
expect_contains "judge_limits: another TasksMax returns 1" "$out" "rc=1"
out="$(runlimits "$(showfor 1000 8192 a)" 16777216 "$cgroot")"
expect_contains "judge_limits: a value far from 90% of RAM fails" "$out" "FAIL: limits: MemoryMax=1000 is not about 90%"
out="$(runlimits "$(showfor 15461882265 8192 b)" 16777216 "$cgroot")"
expect_contains "judge_limits: memory.max 'max' in the kernel (not delegated) fails" "$out" "the kernel's memory.max is 'max'"
out="$(runlimits "$(showfor 15461882265 8192 c)" 16777216 "$cgroot")"
expect_contains "judge_limits: a missing pids.max (not delegated) fails" "$out" "the kernel's pids.max is 'missing'"
out="$(runlimits "$(showfor 15461882265 8192 gone)" 16777216 "$cgroot")"
expect_contains "judge_limits: no cgroup directory fails" "$out" "FAIL: limits: no cgroup directory"
# RUY-1376: the cap is on app.slice (the 0.0.112 state had infinity there: the check must fail on it),
# and the service and Flatpak's scope must sit below it.
out="$(runlimits "$(showfor infinity infinity a)" 16777216 "$cgroot")"
expect_contains "judge_limits: an app.slice without the drop-in (infinity, as on 0.0.112) fails" "$out" "FAIL: limits: MemoryMax is 'infinity'"
expect_contains "judge_limits: an app.slice without the drop-in returns 1" "$out" "rc=1"
runinside() { # <unit cgroup> <slice cgroup>
    bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$limsrc'; judge_inside 'inside' '$1' '$2'; echo \"rc=\$?\"" 2>&1
}
slicecg='/user.slice/user-1001.slice/user@1001.service/app.slice'
out="$(runinside "$slicecg/app-flatpak-${fixture_ns}.Test\\x2dSleeper-77.scope" "$slicecg")"
expect_contains "judge_inside: a scope below app.slice passes" "$out" "PASS: inside: $slicecg/app-flatpak-${fixture_ns}.Test"
expect_contains "judge_inside: a scope below app.slice returns 0" "$out" "rc=0"
out="$(runinside "/user.slice/user-1001.slice/user@1001.service/background.slice/x.scope" "$slicecg")"
expect_contains "judge_inside: a scope outside app.slice fails" "$out" "FAIL: inside: /user.slice/user-1001.slice/user@1001.service/background.slice/x.scope is not below the capped slice"
expect_contains "judge_inside: a scope outside app.slice returns 1" "$out" "rc=1"
out="$(runinside "${slicecg}2/x.scope" "$slicecg")"
expect_contains "judge_inside: a sibling that only shares the slice's prefix fails" "$out" "FAIL: inside: "
out="$(runinside "" "$slicecg")"
expect_contains "judge_inside: a unit without a cgroup fails" "$out" "FAIL: inside: the unit has no cgroup"
out="$(runinside "$slicecg/x.scope" "")"
expect_contains "judge_inside: a slice without a cgroup fails" "$out" "FAIL: inside: the slice has no cgroup"
grep -q "judge_limits \"app.slice's limits\"" "$here/vm-session-check.sh" && grep -q 'judge_inside "$u" "$unit_cg" "$slice_cg"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh check judges app.slice's limits and that the service and the scope are below it" || fail "vm-session-check.sh: app.slice limits or containment not judged"

# --- vm-session-check.sh check / steam-pause: an idle app starts nothing in its manager (RUY-1250) -----
quietsrc="$tmp/quiet.sh"
sed -n '/^# --- judge_quiet_link begin/,/^# --- judge_quiet_link end/p' "$here/vm-session-check.sh" > "$quietsrc"
[ -s "$quietsrc" ] && pass "vm-session-check.sh has the judge_quiet_link block" || fail "no judge_quiet_link block in vm-session-check.sh"
runquiet() { # <journal text> <user>
    printf '%s\n' "$1" | bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$quietsrc'; judge_quiet_link 'idle' '$2'; echo \"rc=\$?\"" 2>&1
}
q_pam='pam_unix(systemd-user:session): session opened for user ruya-p1(uid=1001) by ruya-p1(uid=0)'
q_pam10='pam_unix(systemd-user:session): session opened for user ruya-p10(uid=1010) by ruya-p10(uid=0)'
q_run='Started run-p48211-i48512.service - [systemd-run] /usr/bin/systemd-stdio-bridge --user.'
q_runu='Started run-u77.service - /usr/bin/systemctl --user show.'
q_idle='ruya-session: ruya-app-ruya-p1-'"${fixture_ns}"'.Test-Sleeper.service: attached app-flatpak-'"${fixture_ns}"'.Test\x2dSleeper-12.scope'
out="$(runquiet "$q_idle" ruya-p1)"
expect_contains "judge_quiet_link: an idle journal passes" "$out" "PASS: idle: no PAM session of ruya-p1 and no run-p unit started"
expect_contains "judge_quiet_link: an idle journal returns 0" "$out" "rc=0"
out="$(runquiet "$q_idle"$'\n'"$q_pam"$'\n'"$q_run" ruya-p1)"
expect_contains "judge_quiet_link: the old poll's PAM session and run-p unit fail" "$out" "FAIL: idle: 2 PAM sessions of ruya-p1 or run-p units started"
expect_contains "judge_quiet_link: a poll returns 1" "$out" "rc=1"
out="$(runquiet "$q_runu" ruya-p1)"
expect_contains "judge_quiet_link: a run-u unit (older systemd-run) fails too" "$out" "FAIL: idle: 1 PAM sessions"
out="$(runquiet "$q_pam10" ruya-p1)"
expect_contains "judge_quiet_link: another profile's session (ruya-p10) is not ruya-p1's" "$out" "PASS: idle"
out="$(runquiet "" ruya-p1)"
expect_contains "judge_quiet_link: an empty window passes" "$out" "rc=0"
grep -q 'quiet_window "$user" "30 s with the app idle"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh check judges an idle window" || fail "vm-session-check.sh check: no idle window judged"
grep -q 'quiet_window "$user" "30 s with Steam and its game idle"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh steam-pause judges an idle window" || fail "vm-session-check.sh steam-pause: no idle window judged"
grep -q 'following the manager of {} over one connection' "$here/../services/ruya-session/src/follow.rs" \
    && pass "the connection's journal line quiet_window waits for is the service's" || fail "follow.rs no longer logs 'following the manager of ... over one connection'"

# --- vm-session-check.sh kill: the timing windows (RUY-736) ---------------------------------------
# Kill must end the app within 2 s, the backstop 29-33 s after the Stop; judge_secs is the verdict.
judgesrc="$tmp/judge.sh"
sed -n '/^# --- judge_secs begin/,/^# --- judge_secs end/p' "$here/vm-session-check.sh" > "$judgesrc"
[ -s "$judgesrc" ] && pass "vm-session-check.sh has the judge_secs block" || fail "no judge_secs block in vm-session-check.sh"
runjudge() { bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$judgesrc'; $1; echo \"rc=\$?\"" 2>&1; }
out="$(runjudge 'judge_secs "the kill" 1 0 2')"
expect_contains "judge_secs: inside the window passes" "$out" "PASS: the kill after 1 s (window 0-2 s)"
expect_contains "judge_secs: inside the window returns 0" "$out" "rc=0"
out="$(runjudge 'judge_secs "the kill" 3 0 2')"
expect_contains "judge_secs: a slow kill fails" "$out" "FAIL: the kill after 3 s, outside the window 0-2 s"
expect_contains "judge_secs: a slow kill returns 1" "$out" "rc=1"
out="$(runjudge 'judge_secs "the backstop" 5 29 33')"
expect_contains "judge_secs: the old 5 s grace fails the backstop" "$out" "FAIL: the backstop after 5 s, outside the window 29-33 s"
out="$(runjudge 'judge_secs "the backstop" 31 29 33')"
expect_contains "judge_secs: 31 s passes the backstop" "$out" "PASS: the backstop after 31 s"
out="$(runjudge 'judge_secs "the kill" "" 0 2')"
expect_contains "judge_secs: no AppExited at all fails" "$out" "FAIL: the kill: no time measured"
expect_contains "judge_secs: no AppExited at all returns 1" "$out" "rc=1"
# RUY-1235: the Stop of a frozen app sends AppStopping, then FrozenChanged(false), then AppExited.
ordersrc="$tmp/stop-order.sh"
sed -n '/^# --- judge_stop_order begin/,/^# --- judge_stop_order end/p' "$here/vm-session-check.sh" > "$ordersrc"
[ -s "$ordersrc" ] && pass "vm-session-check.sh has the judge_stop_order block" || fail "no judge_stop_order block in vm-session-check.sh"
runorder() { bash -c "ok() { echo \"PASS: \$*\"; }; bad() { echo \"FAIL: \$*\"; }; . '$ordersrc'; judge_stop_order '$tmp/stop-order.log' ruya-app-ruya-p1-a.service; echo \"rc=\$?\"" 2>&1; }
o_stop='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppStopping","payload":{"signature":"ss","data":["ruya-app-ruya-p1-a.service","a"]}}'
o_thaw='{"type":"signal","interface":"org.ruyaos.Session1","member":"FrozenChanged","payload":{"signature":"sb","data":["ruya-app-ruya-p1-a.service",false]}}'
o_exit='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-a.service","a",0,"quit"]}}'
o_other='{"type":"signal","interface":"org.ruyaos.Session1","member":"AppStopping","payload":{"signature":"ss","data":["ruya-app-ruya-p1-b.service","b"]}}'
printf '%s\n' "$o_other" "$o_stop" "$o_thaw" "$o_exit" > "$tmp/stop-order.log"
out="$(runorder)"
expect_contains "judge_stop_order: AppStopping, thaw, exit passes" "$out" "PASS: the Stop of ruya-app-ruya-p1-a.service sent AppStopping, then FrozenChanged(false), then AppExited"
expect_contains "judge_stop_order: the right order returns 0" "$out" "rc=0"
printf '%s\n' "$o_thaw" "$o_stop" "$o_exit" > "$tmp/stop-order.log"
out="$(runorder)"
expect_contains "judge_stop_order: the thaw before AppStopping fails" "$out" "FAIL: the Stop of ruya-app-ruya-p1-a.service sent its signals out of order (lines: AppStopping 2, FrozenChanged(false) 1, AppExited 3)"
expect_contains "judge_stop_order: the wrong order returns 1" "$out" "rc=1"
printf '%s\n' "$o_other" "$o_thaw" "$o_exit" > "$tmp/stop-order.log"
out="$(runorder)"
expect_contains "judge_stop_order: another instance's AppStopping does not count" "$out" "FAIL: no AppStopping for ruya-app-ruya-p1-a.service after its Stop"
grep -q 'judge_stop_order "$work/signals.log" "$inst"' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh check judges the Stop's signal order (RUY-1235)" || fail "vm-session-check.sh check: the Stop's signal order is not judged"
# The kill mode is wired: a Kill call, the stubborn app in the repository, both windows judged.
grep -q 'kill_app() { as_shell busctl --system call "$svc" "$path" "$ifc" Kill s "$1"; }' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh calls Session1.Kill (RUY-736)" || fail "vm-session-check.sh: no Kill call"
grep -q '"$stubborn|trap '"''"' TERM;' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh builds an app that ignores SIGTERM (RUY-736)" || fail "vm-session-check.sh: no SIGTERM-ignoring test app"
grep -q 'judge_secs "AppExited after the Kill" "$secs" 0 2' "$here/vm-session-check.sh" \
    && grep -q 'judge_secs "AppExited after the Stop (the backstop)" "$secs" 29 33' "$here/vm-session-check.sh" \
    && pass "vm-session-check.sh kill judges the Kill (0-2 s) and the backstop (29-33 s)" || fail "vm-session-check.sh kill: a window is not judged"
# vm-store-check.sh holds the install over a throttled local remote (RUY-708, RUY-28: the transaction runs in
# libflatpak inside the service, so there is no command to hold); no timing-dependent SIGSTOP.
grep -q 'hold_server="$(serve_throttled "$work" "$dport" 1000000 "$hold/served")"' "$here/vm-store-check.sh" \
    && ! grep -q 'pkill -STOP' "$here/vm-store-check.sh" && ! grep -q 'zz-hold-install.conf' "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh holds the install with a throttled remote, not a shim or a race against SIGSTOP" \
    || fail "vm-store-check.sh: the install is not held deterministically"
grep -q 'trap unhold EXIT' "$here/vm-store-check.sh" \
    && sed -n '/^    unhold() {$/,/^    }$/p' "$here/vm-store-check.sh" | grep -q 'remote-modify --system --url="file://$work/repo"' \
    && pass "vm-store-check.sh: an EXIT trap puts the remote back on its file: URL (RUY-708)" || fail "vm-store-check.sh: a FAIL leaves the slow remote"
# RUY-28 downloads: the helpers run here on canned data and a real local server.
eval "$(sed -n '/^job_records() {$/,/^}$/p; /^never_decreasing() /p; /^serve_throttled() {$/,/^}$/p; /^listed_job() {$/,/^}$/p' "$here/vm-store-check.sh")"
cat > "$tmp/monitor.log" <<'LOGEOF'
{"type":"signal","member":"JobChanged","payload":{"type":"a{sv}","data":[{"state":{"type":"s","data":"queued"},"id":{"type":"s","data":"job-4"},"percent":{"type":"u","data":0},"bytes_done":{"type":"t","data":0},"rate_bps":{"type":"t","data":0},"bytes_total":{"type":"t","data":0},"status":{"type":"s","data":""},"reason":{"type":"s","data":""}}]}}
not json at all
{"type":"signal","member":"JobChanged","payload":{"type":"a{sv}","data":[{"id":{"type":"s","data":"job-5"},"state":{"type":"s","data":"running"},"percent":{"type":"u","data":50}}]}}
{"type":"signal","member":"JobChanged","payload":{"type":"a{sv}","data":[{"bytes_total":{"type":"t","data":9000},"rate_bps":{"type":"t","data":300},"id":{"type":"s","data":"job-4"},"state":{"type":"s","data":"running"},"percent":{"type":"u","data":12},"bytes_done":{"type":"t","data":1200},"status":{"type":"s","data":""},"reason":{"type":"s","data":""}}]}}
{"type":"signal","member":"JobFinished","payload":{"type":"ss","data":["job-4","ok"]}}
{"type":"signal","member":"JobChanged","payload":{"type":"a{sv}","data":[{"id":{"type":"s","data":"job-4"},"state":{"type":"s","data":"finished"},"percent":{"type":"u","data":100},"bytes_done":{"type":"t","data":9100},"rate_bps":{"type":"t","data":0},"bytes_total":{"type":"t","data":9000},"status":{"type":"s","data":"ok"},"reason":{"type":"s","data":""}}]}}
LOGEOF
out="$(job_records job-4 "$tmp/monitor.log" | tr -d '\r' | tr '\n' ';')"   # a Windows python writes CRLF
[ "$out" = "queued 0 0 0 0 - -;running 12 1200 300 9000 - -;finished 100 9100 0 9000 ok -;" ] \
    && pass "vm-store-check.sh: job_records picks one job's JobChanged by key name, whatever the key order" \
    || fail "vm-store-check.sh: job_records gave '$out'"
printf '1\n5\n5\n9\n' | never_decreasing 1 && pass "vm-store-check.sh: never_decreasing passes a rising column" || fail "vm-store-check.sh: never_decreasing refused a rising column"
printf '1\n5\n4\n9\n' | never_decreasing 1 && fail "vm-store-check.sh: never_decreasing passed a drop" || pass "vm-store-check.sh: never_decreasing fails a drop"
mkdir -p "$tmp/served/repo/objects/ab"
head -c 600000 /dev/zero > "$tmp/served/repo/objects/ab/cd.file"
# A free port per run (two lints at once must not clash): bound and released, the server takes it a moment later.
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])' | tr -d '\r')"
srv="$(serve_throttled "$tmp/served" "$port" 1000000 "$tmp/served-marker" "$tmp/served-count")"
fixture_pids="$srv"
got="$(python3 -c '
import sys, time, urllib.request
t = time.monotonic()
n = len(urllib.request.urlopen("http://127.0.0.1:%s/repo/objects/ab/cd.file" % sys.argv[1], timeout=20).read())
print(n, round(time.monotonic() - t, 2))
' "$port" 2>&1)"
kill "$srv" 2>/dev/null; fixture_pids=""
case "$got" in
    "600000 "*) secs="${got#* }"
        python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) >= 0.4 else 1)" "$secs" \
            && pass "vm-store-check.sh: serve_throttled sends 600 KB at 1 MB/s in ${secs} s" || fail "vm-store-check.sh: serve_throttled is not throttled (${secs} s)" ;;
    *) fail "vm-store-check.sh: serve_throttled did not serve the file: $got" ;;
esac
[ -e "$tmp/served-marker" ] && pass "vm-store-check.sh: serve_throttled marks the first object asked for" || fail "vm-store-check.sh: serve_throttled left no marker"
[ "$(cat "$tmp/served-count" 2>/dev/null)" = 600000 ] && pass "vm-store-check.sh: serve_throttled counts the object bytes it sent" \
    || fail "vm-store-check.sh: serve_throttled counted '$(cat "$tmp/served-count" 2>/dev/null)' bytes, not 600000"
# A port somebody else holds (a plain listener, no SO_REUSEADDR: the server would otherwise share it on Windows) is
# a failure that names the port and the holder, not a dead server and a later 404. ss is faked: the host has none.
exec {holder_fd}< <(python3 -c '
import socket, time
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(1)
print(s.getsockname()[1], flush=True)
time.sleep(120)
')
fixture_pids="$!"
read -r -t 30 -u "$holder_fd" busy_port; busy_port="${busy_port//[^0-9]/}"
mkdir -p "$tmp/ss-shim"
printf '#!/bin/sh\necho "LISTEN 0 1 127.0.0.1:%s 0.0.0.0:* users:((\\"python3\\",pid=4242,fd=3))"\n' "$busy_port" > "$tmp/ss-shim/ss"; chmod +x "$tmp/ss-shim/ss"
busy_rc=0; busy_out="$(PATH="$tmp/ss-shim:$PATH" serve_throttled "$tmp/served" "$busy_port" 1000000 "$tmp/busy-marker" 2>"$tmp/busy.err")" || busy_rc=$?
busy_err="$(cat "$tmp/busy.err")"
[ "$busy_rc" = 1 ] && [ -z "$busy_out" ] && pass "vm-store-check.sh: serve_throttled on a port in use returns 1 and prints no PID" || fail "vm-store-check.sh: serve_throttled on a busy port gave rc $busy_rc and '$busy_out'"
expect_contains "vm-store-check.sh: serve_throttled names the busy port and why" "$busy_err" "cannot serve $tmp/served on 127.0.0.1:$busy_port: "
expect_contains "vm-store-check.sh: serve_throttled passes on the server's own error" "$busy_err" "Error: ["
expect_contains "vm-store-check.sh: serve_throttled says which process holds the port" "$busy_err" "(port in use by PID 4242)"
kill $fixture_pids 2>/dev/null; fixture_pids=""; exec {holder_fd}<&-
# The section's exit trap (the real lines of this file) ends a server the fixture never killed, when the section is
# TERMed (the runner's timeout) or interrupted: no port stays taken.
trapsrc="$tmp/trap-srv.sh"
{ sed -n '/^# The PIDs of the servers a fixture started/,/^trap cleanup_section EXIT$/p' "$here/test-vm-checks.sh"
  sed -n '/^serve_throttled() {$/,/^}$/p' "$here/vm-store-check.sh"
  echo 'tmp=$(mktemp -d); fixture_pids="$(serve_throttled "$1" "$2" 1000000 "$3")"; echo "$fixture_pids"; kill -TERM $$'; } > "$trapsrc"
trap_port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])' | tr -d '\r')"
trap_pid="$(bash "$trapsrc" "$tmp/served" "$trap_port" "$tmp/trap-marker" 2>/dev/null | head -n 1 | tr -d '\r')"
python3 -c '
import socket, sys, time
for _ in range(50):
    s = socket.socket()
    if s.connect_ex(("127.0.0.1", int(sys.argv[1]))) != 0:
        sys.exit(0)
    s.close()
    time.sleep(0.1)
sys.exit(1)
' "$trap_port" && pass "vm-store-check.sh: a TERM to the section ends the server through the exit trap" \
    || { fail "vm-store-check.sh: a TERMed section left its server running on port $trap_port (PID $trap_pid)"; kill "$trap_pid" 2>/dev/null; }
# listed_job reads one job of a `busctl --json=short` ListJobs answer, by key name.
answer='{"type":"aa{sv}","data":[[{"id":{"type":"s","data":"job-2"},"state":{"type":"s","data":"running"}},{"reason":{"type":"s","data":"interrupted"},"status":{"type":"s","data":"failed"},"state":{"type":"s","data":"finished"},"id":{"type":"s","data":"job-3"}}]]}'
out="$(printf '%s' "$answer" | listed_job job-3 | tr -d '\r')"
[ "$out" = "finished failed interrupted" ] && pass "vm-store-check.sh: listed_job reads a job of ListJobs by key name" || fail "vm-store-check.sh: listed_job gave '$out'"
out="$(printf '%s' "$answer" | listed_job job-9; printf 'garbage' | listed_job job-3)"
[ -z "$out" ] && pass "vm-store-check.sh: listed_job prints nothing for a job not listed or an answer that is not JSON" || fail "vm-store-check.sh: listed_job gave '$out' for nothing"
# RUY-1316: a FAIL line names the job's detail (listed_job with a key), and the cleanups show flatpak's errors.
answer='{"type":"aa{sv}","data":[[{"id":{"type":"s","data":"job-2"},"status":{"type":"s","data":"failed"},"detail":{"type":"s","data":"Ref app/org.x.Y/x86_64/master not installed"}}]]}'
out="$(printf '%s' "$answer" | listed_job job-2 detail | tr -d '\r')"
[ "$out" = "Ref app/org.x.Y/x86_64/master not installed" ] && pass "vm-store-check.sh: listed_job reads the detail a key names" || fail "vm-store-check.sh: listed_job detail gave '$out'"
eval "$(sed -n '/^uninstall_present() {$/,/^}$/p; /^remote_delete_present() {$/,/^}$/p' "$here/vm-store-check.sh")"
flatpak() { # a stand-in: org.x.In is installed, remote r1 is there; uninstall fails with an error on stderr when asked to
    case "$1 $2" in
        "info --system") [ "$3" = org.x.In ] ;;
        "remotes --system") echo r1 ;;
        "uninstall --system") echo "$*" >> "$tmp/fp-calls"; [ -z "${fp_fail:-}" ] || { echo "error: it broke" >&2; return 1; } ;;
        "remote-delete --system") echo "remote-delete $4" >> "$tmp/fp-calls" ;;
    esac
}
rm -f "$tmp/fp-calls"
uninstall_present org.x.Gone org.x.In && remote_delete_present r0 && remote_delete_present r1 \
    && [ "$(cat "$tmp/fp-calls")" = "$(printf 'uninstall --system -y --noninteractive org.x.In\nremote-delete r1')" ] \
    && pass "vm-store-check.sh: the cleanup removes only what is there" || fail "vm-store-check.sh: the cleanup ran '$(cat "$tmp/fp-calls" 2>/dev/null)'"
out="$(fp_fail=1 uninstall_present org.x.In 2>&1)" && fail "vm-store-check.sh: a failed cleanup uninstall passed" \
    || { case "$out" in *"error: it broke"*"failed"*) pass "vm-store-check.sh: a failed cleanup uninstall shows flatpak's error";; *) fail "vm-store-check.sh: a failed cleanup said '$out'";; esac; }
unset -f flatpak
for want in 'bad "uninstall did not finish ok: $(job_said "$job")"' '[ "$branch" = stable ]' \
    'flatpak install --system -y --noninteractive "$play_remote" "$papp" >/dev/null \'; do
    grep -qF "$want" "$here/vm-store-check.sh" && pass "vm-store-check.sh RUY-1316: $want" || fail "vm-store-check.sh RUY-1316 lacks: $want"
done
grep -E '^(perms|playmanaged|dl)_clean\(\) \{' -A4 "$here/vm-store-check.sh" | grep -q '2>&1' \
    && fail "vm-store-check.sh: a cleanup still sends flatpak's errors to /dev/null" || pass "vm-store-check.sh: the cleanups keep flatpak's errors"
# The downloads mode: each step it claims, and a FAIL path for each.
for want in 'case "$(dl_call PauseJob s "$job")"' 'case "$(dl_call ResumeJob s "$job")"' 'case "$(dl_call CancelJob s "$job2")"' \
    'kill -KILL "$pid"' '[ "$listed" = "finished failed interrupted" ]' '[ "$sent_again" -lt "$total3" ]' \
    'ostree fsck --repo=/var/lib/flatpak/repo' 'flatpak info --system --show-commit "$dapp3"' 'echo "INFO: ruya-store RSS' \
    'sha256sum -c --quiet "$dwork/$dapp.sha256"' 'never_decreasing 3' 'GetDownloadStats u 1'; do
    grep -qF "$want" "$here/vm-store-check.sh" && pass "vm-store-check.sh downloads: $want" || fail "vm-store-check.sh downloads lacks: $want"
done
# RUY-744 perms: the sandbox probe counts the interfaces other than lo in /proc/net/dev. It runs here on a
# canned file in its place: lo alone is no network (a withdrawal shows), lo and one more is one.
sed -n '/cat > "\$pwork\/app\/files\/bin\/probe" <<.EOF./,/^EOF$/p' "$here/vm-store-check.sh" | sed '1d;$d' > "$tmp/perms-probe.sh"
grep -q '/proc/net/dev' "$tmp/perms-probe.sh" && pass "vm-store-check.sh perms: the probe is found and reads /proc/net/dev" || fail "vm-store-check.sh perms: no probe found"
printf 'Inter-|   Receive\n face |bytes packets\n    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0\n' > "$tmp/netdev-lo"
printf 'Inter-|   Receive\n face |bytes packets\n    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0\n  eth0: 900 9 0 0 0 0 0 0 900 9 0 0 0 0 0 0\n' > "$tmp/netdev-eth"
sed "s#/proc/net/dev#$tmp/netdev-lo#" "$tmp/perms-probe.sh" > "$tmp/perms-probe-lo.sh"
sed "s#/proc/net/dev#$tmp/netdev-eth#" "$tmp/perms-probe.sh" > "$tmp/perms-probe-eth.sh"
expect_contains "vm-store-check.sh perms: lo alone is no network" "$(bash "$tmp/perms-probe-lo.sh")" "net=0"
expect_contains "vm-store-check.sh perms: lo and eth0 is one interface" "$(bash "$tmp/perms-probe-eth.sh")" "net=1"
grep -q 'flatpak build-finish --command=probe --share=network --device=all --socket=pulseaudio --socket=session-bus' "$here/vm-store-check.sh" \
    && ! grep -q 'build-finish.*device=dri' "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh perms: the test app asks for all devices and not dri (so /dev/dri stays only through the override)" \
    || fail "vm-store-check.sh perms: the test app's devices do not test the withdrawal"
grep -qF "WithdrawPermission ss \"\$papp\" session-bus)\" in 's \"console-withdrawn\"'" "$here/vm-store-check.sh" \
    && grep -qF "RestorePermission ss \"\$papp\" session-bus)\" in 's \"console-withdrawn\"'" "$here/vm-store-check.sh" \
    && grep -qF "0 2 \"network\" \"all-devices\" 1 \"session-bus\"'" "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh perms: the session bus is the console's in GetPermissions and refused both ways (RUY-1504)" \
    || fail "vm-store-check.sh perms: no check of the console's withdrawal of the session bus"
grep -q 'usb=yes' "$tmp/perms-probe.sh" && pass "vm-store-check.sh perms: the probe reports /dev/bus/usb (the node a device withdrawal takes)" || fail "vm-store-check.sh perms: the probe does not look at /dev/bus/usb"
# The override's devices entries in whatever order Flatpak writes them: one sorted line.
eval "$(grep '^perms_devices_of()' "$here/vm-store-check.sh")"
expect_contains "vm-store-check.sh perms: Flatpak's order of the devices entries does not matter" \
    "[$(printf '[Context]\nshared=!network;\ndevices=dri;!all;input;\n' | perms_devices_of)]" '[!all dri input]'
# RUY-1190: GetWithdrawnCounts. The check reads the test app's count out of busctl's `sa{su}` line (the app among
# others, alone, absent, or the call failed), and times reads with the wall clock.
papp=${fixture_ns}.TestPerms
eval "$(grep '^perms_count_of()' "$here/vm-store-check.sh")"
eval "$(grep '^perms_ms()' "$here/vm-store-check.sh")"
expect_contains "vm-store-check.sh perms: the test app's count among others" \
    "[$(echo 'sa{su} "ok" 3 "org.a.B" 1 "'"${fixture_ns}"'.TestPerms" 2 "org.c.D" 7' | perms_count_of)]" '[2]'
expect_contains "vm-store-check.sh perms: the test app's count alone" \
    "[$(echo 'sa{su} "ok" 1 "'"${fixture_ns}"'.TestPerms" 1' | perms_count_of)]" '[1]'
expect_contains "vm-store-check.sh perms: an app that is not listed has no count" \
    "[$(echo 'sa{su} "ok" 1 "org.a.B" 4' | perms_count_of)]" '[]'
expect_contains "vm-store-check.sh perms: a failed call has no count" \
    "[$(echo 'sa{su} "failed" 0' | perms_count_of)]" '[]'
# (the real sleep: the section's shim `sleep` does not wait)
# (never more than the whole call took, by bash's own clock: a loaded PC makes both longer, RUY-2048)
began="${EPOCHREALTIME/[.,]/}"; ms="$(perms_ms /usr/bin/sleep 0.3)"; whole=$(((${EPOCHREALTIME/[.,]/} - began) / 1000 + 1))
{ [ "$ms" -ge 250 ] && [ "$ms" -le "$whole" ]; } && pass "vm-store-check.sh perms: perms_ms measures the wall clock of a command ($ms ms for 0.3 s)" || fail "vm-store-check.sh perms: perms_ms says $ms ms for a 0.3 s command, the call took $whole ms"
# RUY-1244 playmanaged: the status out of a job call's busctl line, and the remote the check stands in for is the
# one ruya-play installs from.
eval "$(grep '^store_status_of()' "$here/vm-store-check.sh")"
expect_contains "vm-store-check.sh playmanaged: the refusal is read from busctl's reply" \
    "[$(echo 'ss "play-managed" ""' | store_status_of)]" '[play-managed]'
expect_contains "vm-store-check.sh playmanaged: a queued job is not a refusal" \
    "[$(echo 'ss "ok" "job-3"' | store_status_of)]" '[ok]'
expect_contains "vm-store-check.sh playmanaged: a failed call has no status" \
    "[$(echo 'Call failed: Access denied' | store_status_of)]" '[]'
grep -q '^play_remote=ruyaos-play-local$' "$here/vm-store-check.sh" \
    && grep -q 'pub const PLAY_REMOTE: &str = "ruyaos-play-local";' "$here/../services/ruya-flatpak/src/lib.rs" \
    && pass "vm-store-check.sh playmanaged: the stand-in remote is ruya_flatpak::PLAY_REMOTE" \
    || fail "vm-store-check.sh playmanaged: play_remote differs from ruya_flatpak::PLAY_REMOTE"
# The clean-up removes only the stand-in this check made (by its URL), never the console's real remote, and the
# check traps EXIT so a killed run leaves none.
play_remote=ruyaos-play-local; pwork=/var/lib/ruya-store-perms-test
eval "$(grep '^playmanaged_remote_is_ours()' "$here/vm-store-check.sh")"
flatpak() { printf 'flathub\thttps://dl.flathub.org/repo/\nruyaos-play-local\t%s\n' "$FAKE_PLAY_URL"; }
FAKE_PLAY_URL="file://$pwork/repo"
playmanaged_remote_is_ours && pass "vm-store-check.sh playmanaged: the stand-in remote is recognised by its URL" || fail "vm-store-check.sh playmanaged: the stand-in is not recognised"
FAKE_PLAY_URL="file:///var/lib/ruya-play/repo"
playmanaged_remote_is_ours && fail "vm-store-check.sh playmanaged: the console's real remote would be removed" || pass "vm-store-check.sh playmanaged: the console's real remote is not the stand-in"
unset -f flatpak
grep -q '^    trap playmanaged_clean EXIT$' "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh playmanaged: an EXIT trap removes the stand-in remote and the app" || fail "vm-store-check.sh playmanaged: no EXIT trap"
storexml1190="$here/../api/dbus/org.ruyaos.Store1.xml"
grep -A3 'name="GetWithdrawnCounts"' "$storexml1190" | grep -q 'name="status" type="s" direction="out"' \
    && grep -A3 'name="GetWithdrawnCounts"' "$storexml1190" | grep -q 'name="counts" type="a{su}" direction="out"' \
    && grep -q 'perms_call GetWithdrawnCounts)' "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh perms calls GetWithdrawnCounts as Store1.xml declares it (no argument, status and a{su})" \
    || fail "vm-store-check.sh perms: GetWithdrawnCounts is not the contract's"
grep -q 'for _ in \$(seq 36); do perms_call GetPermissions s "\$papp" >/dev/null & done' "$here/vm-store-check.sh" \
    && grep -q 'perms_ms perms_call GetWithdrawnCounts' "$here/vm-store-check.sh" \
    && grep -q 'perms_ms perms_call GetPermissions s "\$papp"' "$here/vm-store-check.sh" \
    && grep -q '\[ "\$t_all" -lt "\$limit_all" \]' "$here/vm-store-check.sh" \
    && pass "vm-store-check.sh perms times a GetPermissions and the batch among 36 parallel reads, and all of them (RUY-1190)" \
    || fail "vm-store-check.sh perms: the timing assertion of the reads is gone"

#@@ section profiles-guests
# --- vm-profiles-check.sh guests (RUY-125): each assertion can fail ---------------------------------
# A fake Profiles1 (busctl --json=short) and getent over one JSON state file; FAKE_BUG breaks one rule.
# The paths go in as arguments (a Windows python reads converted arguments, not MSYS paths in env).
echo "vm-profiles-check.sh guests: each assertion can fail"
cat > "$tmp/fake-profiles.py" <<'PYEOF'
import json, os, sys
state_path, homes, tool = sys.argv[1], sys.argv[2], sys.argv[3]
args = sys.argv[4:]
bug = os.environ.get("FAKE_BUG", "")
try:
    with open(state_path) as f:
        st = json.load(f)
except FileNotFoundError:
    st = {"active": "", "next_id": 2, "next_uid": 50000, "guests": [], "users": {},
          "profiles": [["p1", "Check Admin", "#3a5bd9", "admin", True]], "profile_users": {}}

def save():
    with open(state_path, "w") as f:
        json.dump(st, f)

def reply(sig, *data):
    print(json.dumps({"type": sig, "data": list(data)}))

def remove(gid):
    st["guests"] = [g for g in st["guests"] if g["id"] != gid]
    if bug != "keep_user":
        st["users"].pop(gid, None)
        try:
            os.rmdir(os.path.join(homes, "ruya-" + gid))
        except OSError:
            pass
    if bug == "reuse":
        st["next_uid"] = 50000

def wipe():
    for g in list(st["guests"]):
        remove(g["id"])

if tool == "getent":
    db, key = args[0], (args[1] if len(args) > 1 else "")
    if db == "passwd" and not key:  # every user, as `getent passwd` does
        for n in list(st["users"]) + list(st["profile_users"]):
            print("ruya-%s:x:1:1::/var/home/ruya-%s:/usr/sbin/nologin" % (n, n))
        sys.exit(0)
    name = key[5:] if key.startswith("ruya-") else ""
    if db == "passwd" and name in st["users"]:
        uid = st["users"][name]
        gid = uid + 1 if bug == "gid" else uid
        print("ruya-%s:x:%d:%d:RuyaOS profile (guest):/var/home/ruya-%s:/usr/sbin/nologin" % (name, uid, gid, name))
        sys.exit(0)
    if db == "passwd" and name in st.get("leftover", {}):
        print(st["leftover"][name])
        sys.exit(0)
    if db == "passwd" and name in st["profile_users"]:
        uid = st["profile_users"][name]
        print("ruya-%s:x:%d:%d:RuyaOS profile:/var/home/ruya-%s:/usr/sbin/nologin" % (name, uid, uid, name))
        sys.exit(0)
    sys.exit(2)

# useradd / userdel by hand (the check's leftover user, RUY-1347): the user name is the last argument.
if tool in ("useradd", "userdel"):
    name = args[-1][5:]
    left = st.setdefault("leftover", {})
    if tool == "useradd":
        left[name] = "ruya-%s:x:1500:1500:RuyaOS profile:/var/home/ruya-%s:/usr/sbin/nologin" % (name, name)
    else:
        left.pop(name, None)
    save()
    sys.exit(0)

a = [x for x in args if not x.startswith("--")]
if a[0] == "get-property":
    print(json.dumps({"type": "s", "data": st["active"]}))
    sys.exit(0)
method, rest = a[4], a[6:]
if method == "Lock":
    if bug != "no_wipe":
        wipe()
    st["active"] = ""
elif method == "SwitchTo":
    if rest == ["p1", "1234"]:
        if st["active"] != "p1":
            wipe()
        st["active"] = "p1"
        reply("suu", "ok", 0, 0)
    else:
        reply("suu", "wrong-pin", 4, 0)
elif method == "VerifyPin":
    if bug == "verify_switches":
        st["active"] = "p2"  # a VerifyPin that signs another profile in
    reply("suu", "ok" if rest == ["p1", "1234"] else "wrong-pin", 0, 0)
elif method == "CreateGuest":
    if not st["active"] or (len(st["guests"]) >= 3 and bug != "cap"):
        reply("ssu", "not-allowed", "", 0)
    else:
        number = 1
        while any(g["number"] == number for g in st["guests"]):
            number += 1
        st["next_id"] += 1
        gid = "p%d" % st["next_id"]
        uid = 1000 + st["next_id"] if bug == "range" else st["next_uid"]
        st["next_uid"] += 1
        st["users"][gid] = uid
        os.makedirs(os.path.join(homes, "ruya-" + gid), exist_ok=True)
        st["guests"].append({"id": gid, "number": number})
        if bug == "subuid":  # a guest that got a subordinate id range
            etc = os.path.join(os.path.dirname(homes), "etc")
            os.makedirs(etc, exist_ok=True)
            with open(os.path.join(etc, "subuid"), "a") as f:
                f.write("ruya-%s:100000:65536\n" % gid)
        reply("ssu", "ok", gid, number)
elif method == "RemoveGuest":
    if any(g["id"] == rest[0] for g in st["guests"]):
        remove(rest[0])
        reply("s", "ok")
    else:
        reply("s", "unknown-profile")
elif method == "CreateProfile":
    # rest = admin_id, admin_pin, name, role, pin. A guest role is refused; the bugs make it
    # answer ok (guest_ok) or make the Unix user while still answering not-allowed (guest_user).
    role = rest[3]
    if role == "guest" and bug not in ("guest_ok", "guest_user"):
        reply("ssuu", "not-allowed", "", 0, 0)
    else:
        # RUY-1347: an id whose user exists is skipped; no_skip answers failed as useradd refused
        # it, adopt hands out the leftover's id, touch_leftover rewrites the leftover user.
        left = st.get("leftover", {})
        while "p%d" % (st["next_id"] + 1) in left and bug not in ("no_skip", "adopt"):
            st["next_id"] += 1
        if "p%d" % (st["next_id"] + 1) in left and bug == "no_skip":
            reply("ssuu", "failed", "", 0, 0)
            save()
            sys.exit(0)
        if bug == "touch_leftover":
            for n in left:
                left[n] = left[n].replace("RuyaOS profile", "changed")
        st["next_id"] += 1
        pid = "p%d" % st["next_id"]
        if role == "guest" and bug == "guest_user":
            st["profile_users"][pid] = 1000 + st["next_id"]
            reply("ssuu", "not-allowed", "", 0, 0)
        else:
            st["profile_users"][pid] = 1000 + st["next_id"]
            st["profiles"].append([pid, rest[2], "#3a5bd9", role, False])
            reply("ssuu", "ok", pid, 0, 0)
elif method == "DeleteProfile":
    # rest = admin_id, admin_pin, id
    st["profiles"] = [p for p in st["profiles"] if p[0] != rest[2]]
    st["profile_users"].pop(rest[2], None)
    reply("s", "ok")
elif method == "ListProfiles":
    rows = list(st["profiles"])
    if bug == "listed":
        rows += [[g["id"], "Guest", "#d9483a", "guest", False] for g in st["guests"]]
    reply("a(ssssb)", rows)
elif method == "ListGuests":
    reply("a(ssu)", [[g["id"], "#d9483a", g["number"]] for g in st["guests"]])
save()
PYEOF
mkdir -p "$tmp/prof-bin"
for t in busctl getent useradd userdel; do
    printf '#!/bin/sh\nexec python3 "$PROF_PY" "$PROF_STATE" "$PROF_HOMES" %s "$@"\n' "$t" > "$tmp/prof-bin/$t"
    chmod +x "$tmp/prof-bin/$t"
done
runprof() { # [mode, default guests]; FAKE_BUG comes from the caller's prefix
    rm -rf "$tmp/prof"; mkdir -p "$tmp/prof/home"
    PROF_PY="$tmp/fake-profiles.py" PROF_STATE="$tmp/prof/state.json" PROF_HOMES="$tmp/prof/home" \
        RUYA_HOME_ROOT="$tmp/prof/home" RUYA_ETC_ROOT="$tmp/prof/etc" PATH="$tmp/prof-bin:$PATH" bash "$here/vm-profiles-check.sh" "${1:-guests}" 2>&1
}
out="$(runprof)"; rc=$?
expect_contains "a good service passes" "$out" "ALL CHECKS PASSED"
expect_lacks "a good service: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "a good service: exit 0" || fail "a good service: exit $rc"
for case in \
    "cap|FAIL: a fourth CreateGuest" \
    "range|is no guest user in 50000-59999" \
    "listed|FAIL: ListProfiles lists the guest(s)" \
    "keep_user|FAIL: RemoveGuest left the user" \
    "no_wipe|FAIL: Lock left the guests" \
    "verify_switches|FAIL: VerifyPin changed ActiveProfile" \
    "gid|is not its uid"     "subuid|has a line in"     "reuse|is not greater than"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runprof)"; rc=$?
    expect_contains "guests, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "guests, bug $bug: exit 1" || fail "guests, bug $bug: exit $rc"
done
# create (RUY-728): a profile with role guest must answer not-allowed and make no user
echo "vm-profiles-check.sh create: the guest role is refused and makes no user"
out="$(runprof create)"; rc=$?
expect_contains "create, a good service: the guest is not-allowed" "$out" "PASS: CreateProfile role guest: not-allowed"
expect_contains "create, a good service: no user made" "$out" "PASS: CreateProfile role guest made no user"
expect_contains "create, a good service: the leftover's id is skipped" "$out" "PASS: CreateProfile over the leftover ruya-p5: ok as p6"
expect_contains "create, a good service: the leftover stays" "$out" "PASS: the leftover ruya-p5 is untouched"
expect_lacks "create, a good service: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "create, a good service: exit 0" || fail "create, a good service: exit $rc"
for case in \
    "guest_ok|FAIL: CreateProfile role guest answered 'ok'" \
    "guest_user|FAIL: CreateProfile role guest made the user(s)" \
    "no_skip|FAIL: CreateProfile over the leftover ruya-p5 answered 'failed'" \
    "adopt|FAIL: CreateProfile over the leftover ruya-p5 answered 'ok' 'p5'" \
    "touch_leftover|FAIL: the leftover ruya-p5 changed or is gone"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runprof create)"; rc=$?
    expect_contains "create, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "create, bug $bug: exit 1" || fail "create, bug $bug: exit $rc"
done
#@@ section profiles-follow
# follow (RUY-1275, ADR-045 amendment 2026-11-28): a fake Profiles1 whose broadcasts reach a fake
# Notifications1 and a fake Platform1 (each re-reads both values on any signal it gets, as
# ruya_profiles_client::follow does), and a fake journal of ruya-platform. FAKE_BUG drops one signal at
# one follower (n_props, n_profiles, p_props, p_profiles, l_profiles). ruya-library's folder is
# $RUYA_LIBRARY_STATE; library_no_file makes it answer ok and keep nothing.
echo "vm-profiles-check.sh follow: each follower's missed signal fails"
cat > "$tmp/fake-follow.py" <<'PYEOF'
import json, os, sys
state_path, tool = sys.argv[1], sys.argv[2]
args = sys.argv[3:]
bug = os.environ.get("FAKE_BUG", "")
try:
    with open(state_path) as f:
        st = json.load(f)
except FileNotFoundError:
    st = {"active": "", "next": 10, "guests": [], "journal": [], "kept": [],
          "profiles": [["p1", "Check Admin", "#3a5bd9", "admin", True], ["p2", "Check Kid", "#3a5bd9", "standard", False]],
          "n": {"active": "", "known": ["p1", "p2"], "items": {}, "quiet": {}},
          "p": {"active": "", "known": ["p1", "p2"], "perms": {}}}

def save():
    with open(state_path, "w") as f:
        json.dump(st, f)

def reply(sig, *data):
    print(json.dumps({"type": sig, "data": list(data)}))

def ids():
    return [p[0] for p in st["profiles"]] + st["guests"]

def is_guest(pid):
    return pid in st["guests"]

def library_file(pid):
    return os.path.join(os.environ["RUYA_LIBRARY_STATE"], pid + ".json")

def emit(kind):  # kind: props | profiles; a follower that gets it reads both values again
    if kind == "profiles" and bug != "l_profiles":  # ruya-library follows ProfilesChanged alone
        for name in os.listdir(os.environ["RUYA_LIBRARY_STATE"]):
            if name[:-len(".json")] not in ids():
                os.remove(os.path.join(os.environ["RUYA_LIBRARY_STATE"], name))
    for who in ("n", "p"):
        if bug == "%s_%s" % (who, kind):
            continue
        f = st[who]
        if who == "p" and f["active"] != st["active"]:
            st["journal"].append('ruya-platform: the active profile is now "%s"' % st["active"])
        f["active"], f["known"] = st["active"], ids()
        for gone in [k for k in list(f.get("items", {})) + list(f.get("perms", {})) if k not in f["known"]]:
            if who == "n":
                f["items"].pop(gone, None)
            if who == "p" and gone in f["perms"] and bug != "p_sweep":
                f["perms"].pop(gone)
                st["journal"].append("ruya-platform: permissions of %s removed with the profile" % gone)

if tool == "systemctl":
    print("active")
    sys.exit(0)
if tool == "journalctl":
    if "--show-cursor" in args:
        print("-- cursor: %d" % len(st["journal"]))
        sys.exit(0)
    after = [a for a in args if a.startswith("--after-cursor=")]
    for line in st["journal"][int(after[0].split("=", 1)[1]) if after else 0:]:
        print(line)
    sys.exit(0)
a = [x for x in args if not x.startswith("--")]
n = st["n"]
if a[0] == "get-property" and a[1] == "org.ruyaos.Notifications1":
    print(json.dumps({"type": "b", "data": n["quiet"].get(n["active"], False)}))
elif a[0] == "set-property" and a[1] == "org.ruyaos.Notifications1":
    if not n["active"]:
        sys.stderr.write("Failed to set property Quiet on interface org.ruyaos.Notifications1: nobody is signed in: there are no settings to write\n")
        sys.exit(1)
    n["quiet"][n["active"]] = a[-1] == "true"
elif a[0] == "call" and a[1] == "org.ruyaos.Profiles1":
    method, rest = a[4], a[6:]
    if method == "ListProfiles":
        reply("a(ssssb)", st["profiles"])
    elif method == "Lock":
        was, had = st["active"], list(st["guests"])
        st["active"], st["guests"] = "", []
        if was:
            emit("props")
        if had:
            emit("profiles")
    elif method == "SwitchTo":
        pins = {"p1": "1234", "p2": ""}
        if rest[0] in pins and pins[rest[0]] == (rest[1] if len(rest) > 1 else ""):
            was, had = st["active"], list(st["guests"])
            st["active"] = rest[0]
            if was != rest[0]:
                st["guests"] = []
                emit("props")
                if had:
                    emit("profiles")
            reply("suu", "ok", 0, 0)
        else:
            reply("suu", "wrong-pin", 4, 0)
    elif method == "CreateGuest":
        st["next"] += 1
        gid = "p%d" % st["next"]
        st["guests"].append(gid)
        emit("profiles")
        reply("ssu", "ok", gid, 1)
    elif method == "RemoveGuest":
        st["guests"] = [g for g in st["guests"] if g != rest[0]]
        emit("profiles")
        reply("s", "ok")
    elif method == "CreateProfile":
        st["next"] += 1
        kid = "p%d" % st["next"]
        st["profiles"].append([kid, rest[2], "#3a5bd9", rest[3], False])
        emit("profiles")
        reply("ssuu", "ok", kid, 0, 0)
    elif method == "DeleteProfile":
        st["profiles"] = [p for p in st["profiles"] if p[0] != rest[2]]
        emit("profiles")
        reply("suu", "ok", 0, 0)
elif a[0] == "call" and a[1] == "org.ruyaos.Notifications1":
    method, rest = a[4], a[6:]
    if method == "Post":
        if rest[0] not in n["known"] and rest[0] in ids():  # Post asks Profiles1 once more for a new guest
            n["known"] = ids()
        if rest[0] in n["known"]:
            n["items"].setdefault(rest[0], []).append([1, rest[2]])
            reply("su", "ok", 1)
        else:
            reply("su", "invalid", 0)
    elif method == "List":
        reply("a(ussssssa(ss)sbbx)", n["items"].get(rest[0], []))
elif a[0] == "call" and a[1] == "org.ruyaos.Library1" and a[4] == "SetHomeRowHidden":
    if bug != "library_no_file":
        with open(library_file(a[6]), "w") as f:
            f.write("{}")
    reply("s", "ok")
elif a[0] == "call" and a[1] == "org.ruyaos.Platform1":
    method, rest, p = a[4], a[6:], st["p"]
    if method == "ListPermissions":
        if rest[0] in p["known"]:
            reply("sa(ssb)", "ok", [[x, "lifecycle", False] for x in p["perms"].get(rest[0], [])])
        else:
            reply("sa(ssb)", "invalid-argument", [])
    elif method == "SetPermission":
        if rest[0] not in p["known"]:
            reply("s", "invalid-argument")
        elif is_guest(rest[0]) and bug != "guest_perm_ok":  # door.rs may_change: a temporary guest keeps nothing
            reply("s", "not-allowed")
        else:
            p["perms"].setdefault(rest[0], []).append(rest[1])
            reply("s", "ok")
save()
PYEOF
mkdir -p "$tmp/follow-bin"
for t in busctl journalctl systemctl; do
    printf '#!/bin/sh\nexec python3 "$FOLLOW_PY" "$FOLLOW_STATE" %s "$@"\n' "$t" > "$tmp/follow-bin/$t"
    chmod +x "$tmp/follow-bin/$t"
done
runfollow() { # FAKE_BUG comes from the caller's prefix
    rm -rf "$tmp/follow"; mkdir -p "$tmp/follow/library"
    FOLLOW_PY="$tmp/fake-follow.py" FOLLOW_STATE="$tmp/follow/state.json" FOLLOW_TRIES=1 RUYA_LIBRARY_STATE="$tmp/follow/library" \
        PATH="$tmp/follow-bin:$PATH" bash "$here/vm-profiles-check.sh" follow 2>&1
}
out="$(runfollow)"; rc=$?
expect_contains "follow, good followers: passes" "$out" "ALL CHECKS PASSED"
expect_lacks "follow, good followers: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "follow, good followers: exit 0" || fail "follow, good followers: exit $rc"
for case in \
    "n_props|FAIL: Notifications1 saw the switch to p2" \
    "n_profiles|FAIL: Notifications1 saw p11 removed: its items are gone" \
    "p_props|FAIL: ruya-platform saw the switch to p2" \
    "p_profiles|FAIL: ruya-platform saw the new guest p11" \
    "guest_perm_ok|FAIL: SetPermission for the temporary guest p11: " \
    "p_sweep|FAIL: ruya-platform dropped p12's permissions" \
    "library_no_file|FAIL: ruya-library keeps no " \
    "l_profiles|FAIL: ruya-library removed p12's data"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runfollow)"; rc=$?
    expect_contains "follow, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "follow, bug $bug: exit 1" || fail "follow, bug $bug: exit $rc"
done
#@@ section profiles-private
# private (RUY-1130, ADR-049): fake systemctl (units from a table: unit|User|InaccessiblePaths|MainPID|
# CapabilityBoundingSet|SystemCallFilter), nsenter (a pid sees the store when $PRIV_NS/<pid> exists, its
# /sysroot copy when $PRIV_NS/<pid>.sysroot does), systemd-run (the /proc/<pid>/root probe: answers DENIED
# with ruya-play's capabilities, READ for FAKE_BUG=dumpable, SELFCHECK-FAILED for selfcheck, and fails to
# start without them or for runfails; the setpriv probe as ruya-profiles with ruya-store's capabilities the
# same for setuid_read, setuid_selfcheck and setuid_runfails), stat (a path's "<mode> <owner>" from
# <path>.mode).
echo "vm-profiles-check.sh private: each assertion can fail"
mkdir -p "$tmp/priv-bin"
cat > "$tmp/priv-bin/systemctl" <<'SHIMEOF'
#!/bin/sh
case "$1" in
list-unit-files) cut -d'|' -f1 "$PRIV_UNITS" | sed 's/$/ enabled enabled/' ;;
show)
    unit="$(echo "$2" | sed 's/@[^.]*\.service$/@.service/')"
    grep "^$unit|" "$PRIV_UNITS" | awk -F'|' '{ print "User=" $2; print "DynamicUser=no"; print "InaccessiblePaths=" $3; print "MainPID=" $4; print "CapabilityBoundingSet=" $5; print "SystemCallFilter=" $6 }'
    ;;
esac
exit 0
SHIMEOF
cat > "$tmp/priv-bin/nsenter" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*sysroot*) [ -e "$PRIV_NS/$3.sysroot" ] ;;
*) [ -e "$PRIV_NS/$3" ] ;;
esac
SHIMEOF
cat > "$tmp/priv-bin/systemd-run" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*"CapabilityBoundingSet=cap_chown cap_setgid cap_setuid "*"setpriv --reuid=ruya-profiles "*)
    case "${FAKE_BUG:-}" in
    setuid_runfails) echo "Failed to start transient service unit: Invalid argument" >&2; exit 1 ;;
    setuid_selfcheck) echo SELFCHECK-FAILED ;;
    setuid_read) echo READ ;;
    *) echo DENIED ;;
    esac ;;
*"CapabilityBoundingSet=cap_chown cap_dac_override "*)
    case "${FAKE_BUG:-}" in
    runfails) echo "Failed to start transient service unit: Invalid argument" >&2; exit 1 ;;
    selfcheck) echo SELFCHECK-FAILED ;;
    dumpable) echo READ ;;
    *) echo DENIED ;;
    esac ;;
*) echo "fake systemd-run: not ruya-play's capabilities: $*" >&2; exit 1 ;;
esac
SHIMEOF
cat > "$tmp/priv-bin/stat" <<'SHIMEOF'
#!/bin/sh
for last in "$@"; do :; done
if [ -e "$last.mode" ] && [ -e "$last" ]; then cat "$last.mode"; else exec /usr/bin/stat "$@"; fi
SHIMEOF
chmod +x "$tmp/priv-bin"/*
runpriv() { # <mode>; FAKE_BUG picks the broken fixture
    local p="$tmp/priv" bug="${FAKE_BUG:-}"
    rm -rf "$p" "$tmp/prof"; mkdir -p "$p/state/profiles" "$p/ns" "$tmp/prof/home"
    echo 'next_id = 1' > "$p/state/profiles/profiles.toml"
    echo "700 ruya-profiles:ruya-profiles" > "$p/state/profiles.mode"
    echo "600 ruya-profiles:ruya-profiles" > "$p/state/profiles/profiles.toml.mode"
    [ "$bug" = no_alias_copy ] || mkdir -p "$p/sysroot/ostree/deploy/default/var/lib/ruyaos/profiles"
    [ "$bug" = proc_blind ] || { mkdir -p "$p/proc/100/root/var/lib/ruyaos/profiles"; touch "$p/proc/100/root/var/lib/ruyaos/profiles/profiles.toml"; }
    [ "$bug" = dirmode ] && echo "755 ruya-profiles:ruya-profiles" > "$p/state/profiles.mode"
    [ "$bug" = rootowned ] && echo "600 root:root" > "$p/state/profiles/profiles.toml.mode"
    [ "$bug" = owner_blind ] || touch "$p/ns/100"
    [ "$bug" = sees ] && touch "$p/ns/200"
    [ "$bug" = alias_sees ] && touch "$p/ns/200.sysroot"
    local session_hides="/run/x /var/lib/ruyaos/profiles /sysroot" thing_hides="/var/lib/ruyaos/profiles /sysroot" exceptions='[{"unit": "ruya-update.service", "reason": "fixture"}]'
    [ "$bug" = unhidden ] && session_hides="/run/x /sysroot"
    [ "$bug" = alias_unhidden ] && session_hides="/run/x /var/lib/ruyaos/profiles"
    [ "$bug" = template ] && thing_hides="/sysroot"
    [ "$bug" = noexception ] && exceptions='[]'
    local play_filter="accept openat read write"
    [ "$bug" = obh ] && play_filter="accept open_by_handle_at openat read"
    [ "$bug" = denylist ] && play_filter="~@privileged"
    printf '{"private_state": [{"path": "/var/lib/ruyaos/profiles", "aliases": ["/sysroot"], "owner": "ruya-profiles.service", "exceptions": %s}]}\n' "$exceptions" > "$p/baseline.json"
    printf '%s\n' "ruya-profiles.service|||100|cap_chown cap_dac_override cap_dac_read_search|" \
        "ruya-session.service||$session_hides|200||" \
        "ruya-play.service||/var/lib/ruyaos/profiles /sysroot|400|cap_chown cap_dac_override cap_dac_read_search|$play_filter" \
        "ruya-store.service||/var/lib/ruyaos/profiles /sysroot|0|cap_chown cap_setgid cap_setuid|" \
        "ruya-thing@.service||$thing_hides|0||" "ruya-update.service||/run/x|0|cap_sys_admin|" \
        "ruya-library.service|ruya-library||300||" > "$p/units"
    PRIV_UNITS="$p/units" PRIV_NS="$p/ns" RUYA_STATE_ROOT="$p/state" RUYA_PROC_ROOT="$p/proc" RUYA_SYSROOT="$p/sysroot" \
        PROFILES_BASELINE="$p/baseline.json" \
        PROF_PY="$tmp/fake-profiles.py" PROF_STATE="$tmp/prof/state.json" PROF_HOMES="$tmp/prof/home" \
        PATH="$tmp/priv-bin:$tmp/prof-bin:$PATH" bash "$here/vm-profiles-check.sh" "$1" 2>&1
}
out="$(runpriv private)"; rc=$?
expect_contains "private, a good image passes" "$out" "ALL CHECKS PASSED"
expect_contains "private: the template unit is checked" "$out" "PASS: ruya-thing@.service hides /var/lib/ruyaos/profiles"
expect_contains "private: the alias is checked" "$out" "PASS: ruya-session.service hides /sysroot"
expect_contains "private: a running unit is looked into" "$out" "PASS: ruya-session.service (pid 200) cannot see"
expect_contains "private: and through /sysroot" "$out" "PASS: ruya-session.service (pid 200) cannot see it under /sysroot"
expect_contains "private: the /proc/<pid>/root probe" "$out" "PASS: a root process with ruya-play's capabilities: DENIED"
expect_contains "private: the CAP_SETUID probe as ruya-profiles (ADR-049)" "$out" "PASS: a process with ruya-store's capabilities that took the ruya-profiles uid: DENIED"
expect_contains "private: the filter of a cap_dac_read_search unit" "$out" "PASS: ruya-play.service holds cap_dac_read_search; its SystemCallFilter has no open_by_handle_at"
expect_contains "private: a unit of its own user is skipped" "$out" "skip: ruya-library.service runs as ruya-library"
expect_contains "private: a listed exception is skipped" "$out" "skip: ruya-update.service is a private_state exception"
expect_lacks "private, a good image: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "private, a good image: exit 0" || fail "private, a good image: exit $rc"
for case in \
    "unhidden|FAIL: ruya-session.service runs as root and does not hide /var/lib/ruyaos/profiles" \
    "alias_unhidden|FAIL: ruya-session.service runs as root and does not hide /sysroot" \
    "template|FAIL: ruya-thing@.service runs as root and does not hide /var/lib/ruyaos/profiles" \
    "noexception|FAIL: ruya-update.service runs as root and does not hide" \
    "sees|FAIL: ruya-session.service (pid 200) sees" \
    "alias_sees|FAIL: ruya-session.service (pid 200) sees the store's directory under /sysroot" \
    "dumpable|FAIL: a root process with ruya-play's capabilities (cap_chown cap_dac_override cap_dac_read_search): READ" \
    "runfails|FAIL: the /proc/100/root probe with ruya-play's capabilities did not answer DENIED or READ (exit 1)" \
    "selfcheck|did not answer DENIED or READ (exit 0): 'SELFCHECK-FAILED'" \
    "obh|FAIL: ruya-play.service holds cap_dac_read_search and its SystemCallFilter allows open_by_handle_at" \
    "denylist|FAIL: ruya-play.service holds cap_dac_read_search and its SystemCallFilter is no allow list" \
    "no_alias_copy|the alias probe below would prove nothing" \
    "proc_blind|the ruya-play probe would prove nothing" \
    "dirmode|profiles is '755 ruya-profiles:ruya-profiles', want 700 ruya-profiles:ruya-profiles" \
    "rootowned|profiles.toml is '600 root:root', want 600 ruya-profiles:ruya-profiles" \
    "setuid_read|FAIL: a process with ruya-store's capabilities (cap_chown cap_setgid cap_setuid) as ruya-profiles READ the store" \
    "setuid_runfails|FAIL: the /proc/100/root probe as ruya-profiles with ruya-store's capabilities did not answer DENIED or READ (exit 1)" \
    "setuid_selfcheck|as ruya-profiles with ruya-store's capabilities did not answer DENIED or READ (exit 0): 'SELFCHECK-FAILED'" \
    "owner_blind|FAIL: ruya-profiles (pid 100) does not see"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runpriv private)"; rc=$?
    expect_contains "private, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "private, bug $bug: exit 1" || fail "private, bug $bug: exit $rc"
done
# helper (ADR-049, RUY-1264): fake getent (ruya-profiles and ruya-shell), systemctl (MainPID 100 or 0), stat (the
# .mode files), journalctl (the helper's create line) and setpriv (the helper's reply per user and request line, as
# the real helper answers; FAKE_BUG makes one answer wrong); /proc/100/status is a file of the fixture.
echo "vm-profiles-check.sh helper: each assertion can fail"
hb="$tmp/helper-bin"; mkdir -p "$hb"
cat > "$hb/getent" <<'SHIMEOF'
#!/bin/sh
case "$2|${FAKE_BUG:-}" in
"ruya-profiles|no_user" | "ruya-shell|shell_gone") exit 2 ;;
"ruya-profiles|"*) echo "ruya-profiles:x:977:977:RuyaOS profiles service:/:/usr/sbin/nologin" ;;
"ruya-shell|"*) echo "ruya-shell:x:989:989:RuyaOS shell:/var/lib/ruya-shell:/usr/sbin/nologin" ;;
*) exit 2 ;;
esac
SHIMEOF
cat > "$hb/systemctl" <<'SHIMEOF'
#!/bin/sh
if [ "${FAKE_BUG:-}" = not_running ]; then echo MainPID=0; else echo MainPID=100; fi
SHIMEOF
cat > "$hb/journalctl" <<'SHIMEOF'
#!/bin/sh
echo "ruya-accounts: refused the peer uid 0: not-allowed"
[ "${FAKE_BUG:-}" = no_journal ] || echo "ruya-accounts: create p1 regular: ok"
SHIMEOF
cat > "$hb/setpriv" <<'SHIMEOF'
#!/bin/sh
for a in "$@"; do case "$a" in --reuid=*) user="${a#--reuid=}" ;; esac; line="$a"; done
bug="${FAKE_BUG:-}"
case "$user" in
root) if [ "$bug" = root_ok ]; then echo ok; else echo "error not-allowed"; fi ;;
nobody) if [ "$bug" = nobody_connects ]; then echo "error not-allowed"; else echo CONNECT-DENIED; fi ;;
ruya-profiles)
    case "$line|$bug" in
    "delete ../../etc|path_ok" | "delete p1 --force|extra_ok" | "delete shell|shell_ok") echo ok ;;
    "delete p99999|peer_refused") echo "error not-allowed" ;;
    "delete ../../etc|"* | "delete p1 --force|"*) echo "error bad-request" ;;
    "delete shell|"*) echo "error not-a-profile-user" ;;
    "delete p99999|"*) echo ok ;;
    *) echo "fake setpriv: unexpected line '$line'" >&2; exit 1 ;;
    esac ;;
*) echo "fake setpriv: unexpected user '$user'" >&2; exit 1 ;;
esac
SHIMEOF
cp "$tmp/priv-bin/stat" "$hb/stat"
chmod +x "$hb"/*
runhelper() { # FAKE_BUG picks the broken fixture
    local h="$tmp/helper" bug="${FAKE_BUG:-}" uids="977 977 977 977" bnd=0000000000000000
    rm -rf "$h"; mkdir -p "$h/proc/100"
    [ "$bug" = root_uid ] && uids="0 0 0 0"
    [ "$bug" = caps ] && bnd=000001ffffffffff
    {
        echo "Name: ruya-profiles"
        echo "Uid: $uids"
        for set in CapInh CapPrm CapEff; do echo "$set: 0000000000000000"; done
        echo "CapBnd: $bnd"
        echo "CapAmb: 0000000000000000"
    } > "$h/proc/100/status"
    touch "$h/ruya-accounts.sock"
    if [ "$bug" = sockmode ]; then echo "666 root:root" > "$h/ruya-accounts.sock.mode"; else echo "660 root:ruya-profiles" > "$h/ruya-accounts.sock.mode"; fi
    ACCOUNTS_SOCKET="$h/ruya-accounts.sock" RUYA_PROC_ROOT="$h/proc" PATH="$hb:$PATH" bash "$here/vm-profiles-check.sh" helper 2>&1
}
out="$(runhelper)"; rc=$?
expect_contains "helper, a good image passes" "$out" "ALL CHECKS PASSED"
expect_contains "helper: the uids are read" "$out" "PASS: ruya-profiles (pid 100) runs as uid 977"
expect_contains "helper: the bounding set is read" "$out" "PASS: ruya-profiles CapBnd is 0"
expect_contains "helper: root is refused" "$out" "PASS: 'delete p99999' as root: error not-allowed"
expect_contains "helper: the ruya-profiles uid gets through" "$out" "PASS: 'delete p99999' as ruya-profiles: ok"
expect_lacks "helper, a good image: no FAIL" "$out" "FAIL"
[ "$rc" = 0 ] && pass "helper, a good image: exit 0" || fail "helper, a good image: exit $rc"
for case in \
    "no_user|FAIL: no user ruya-profiles" \
    "root_uid|runs as the uids '0 0 0 0', want 977" \
    "caps|FAIL: ruya-profiles CapBnd is '000001ffffffffff'" \
    "not_running|FAIL: ruya-profiles is not running (MainPID '0')" \
    "sockmode|ruya-accounts.sock is '666 root:root', want 660 root:ruya-profiles" \
    "root_ok|FAIL: 'delete p99999' as root answered 'ok'" \
    "nobody_connects|FAIL: 'delete p99999' as nobody answered 'error not-allowed'" \
    "path_ok|FAIL: 'delete ../../etc' as ruya-profiles answered 'ok'" \
    "extra_ok|FAIL: 'delete p1 --force' as ruya-profiles answered 'ok'" \
    "shell_ok|FAIL: 'delete shell' as ruya-profiles answered 'ok'" \
    "shell_gone|FAIL: ruya-shell is gone" \
    "peer_refused|FAIL: 'delete p99999' as ruya-profiles answered 'error not-allowed'" \
    "no_journal|FAIL: no 'ruya-accounts: create p<n> regular: ok' line"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runhelper)"; rc=$?
    expect_contains "helper, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "helper, bug $bug: exit 1" || fail "helper, bug $bug: exit $rc"
done
#@@ section input
# --- vm-input-check.sh uinput (RUY-1063): the probe and its module, the two profiles, a probe FAIL fails ----------
echo "vm-input-check.sh uinput: the probe gets both profiles and vm_uinput_trust.py next to it"
ui="$tmp/uinput"; mkdir -p "$ui/bin" "$ui/alone" "$ui/nomod" "$ui/with" "$ui/tmp"
cat > "$ui/bin/busctl" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*ListProfiles*) echo 'aa{sv} 2 2 "id" s "p1" "name" s "A" 2 "id" s "p2" "name" s "B"' ;;
esac
exit 0
SHIMEOF
printf '#!/bin/sh\nexit 0\n' > "$ui/bin/systemctl"
chmod +x "$ui/bin"/*
cp "$here/vm-input-check.sh" "$ui/alone/"
cp "$here/vm-input-check.sh" "$here/vm_uinput_trust.py" "$ui/with/"
cp "$here/vm-input-check.sh" "$ui/nomod/"
# A stand-in probe: logs its arguments and whether the module sits next to it; FAKE_PROBE_FAIL makes it fail.
cat > "$ui/with/vm-input-probe.py" <<'SHIMEOF'
import os, sys
here = os.path.dirname(os.path.abspath(__file__))
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write("probe " + " ".join(sys.argv[1:]) + (" module" if os.path.isfile(os.path.join(here, "vm_uinput_trust.py")) else "") + "\n")
print("FAIL: stand-in probe" if os.environ.get("FAKE_PROBE_FAIL") else "PASS: stand-in probe")
SHIMEOF
cp "$ui/with/vm-input-probe.py" "$ui/nomod/"
runuinput() { # <dir>
    : > "$tmp/uinput.log"
    FAKE_LOG="$tmp/uinput.log" CHECK_TMP="$ui/tmp" PATH="$ui/bin:$PATH" bash "$1/vm-input-check.sh" uinput 2>&1
}
out="$(runuinput "$ui/alone")"; rc=$?
expect_contains "uinput without the probe: FAIL" "$out" "vm-input-probe.py is missing: copy it next to this script"
[ "$rc" = 1 ] && pass "uinput without the probe: exit 1" || fail "uinput without the probe: exit $rc"
out="$(runuinput "$ui/nomod")"; rc=$?
expect_contains "uinput without vm_uinput_trust.py: FAIL" "$out" "vm_uinput_trust.py is missing: copy it next to this script"
[ "$rc" = 1 ] && pass "uinput without the module: exit 1" || fail "uinput without the module: exit $rc"
out="$(runuinput "$ui/with")"; rc=$?
[ "$rc" = 0 ] && pass "uinput with a passing probe: exit 0" || fail "uinput with a passing probe: exit $rc ($out)"
expect_contains "uinput runs the probe as p1 with p2 as the other, the module next to it" "$(cat "$tmp/uinput.log")" \
    "probe uinput --user ruya-p1 --profile p1 --other ruya-p2 module"
out="$(FAKE_PROBE_FAIL=1 runuinput "$ui/with")"; rc=$?
[ "$rc" = 1 ] && pass "uinput with a failing probe: exit 1" || fail "uinput with a failing probe: exit $rc"
# --- vm-input-check.sh players (RUY-121): the second profile is made and removed, the probe gets it ---------
echo "vm-input-check.sh players: the probe, the second profile and its removal"
pl="$tmp/players"; mkdir -p "$pl/bin" "$pl/alone" "$pl/with" "$pl/tmp"
# busctl as Profiles1 and Input1: ListProfiles has p1; CreateProfile answers $FAKE_CREATE; every call is logged.
cat > "$pl/bin/busctl" <<'SHIMEOF'
#!/bin/sh
echo "busctl $*" >> "$FAKE_LOG"
case "$*" in
*ListProfiles*) echo 'aa{sv} 1 2 "id" s "p1" "name" s "Check Admin"' ;;
*CreateProfile*) if [ -n "${FAKE_CREATE:-}" ]; then echo "$FAKE_CREATE"; else echo 'ssuu "ok" "p7" 0 0'; fi ;;
*DeleteProfile*) echo 'suu "ok" 0 0' ;;
*) echo '' ;;
esac
exit 0
SHIMEOF
cat > "$pl/bin/systemctl" <<'SHIMEOF'
#!/bin/sh
exit 0
SHIMEOF
# stat: the owners file (RUY-124) is 0600 ruya-input unless FAKE_STAT says otherwise.
cat > "$pl/bin/stat" <<'SHIMEOF'
#!/bin/sh
echo "${FAKE_STAT:-600 ruya-input}"
SHIMEOF
# pgrep: the shell is not running (stopped_shell_probe stops it).
cat > "$pl/bin/pgrep" <<'SHIMEOF'
#!/bin/sh
exit 1
SHIMEOF
chmod +x "$pl/bin"/*
cp "$here/vm-input-check.sh" "$pl/alone/"
cp "$here/vm-input-check.sh" "$pl/with/"
# A stand-in probe: logs its arguments, passes, or fails with FAKE_PROBE_FAIL.
cat > "$pl/with/vm-input-probe.py" <<'SHIMEOF'
import os, sys
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write("probe " + " ".join(sys.argv[1:]) + "\n")
print("FAIL: stand-in probe" if os.environ.get("FAKE_PROBE_FAIL") else "PASS: stand-in probe")
SHIMEOF
runplayers() { # <dir>
    : > "$tmp/players.log"
    FAKE_LOG="$tmp/players.log" CHECK_TMP="$pl/tmp" PATH="$pl/bin:$PATH" bash "$1/vm-input-check.sh" players 2>&1
}
out="$(runplayers "$pl/alone")"; rc=$?
expect_contains "players without the probe: FAIL" "$out" "vm-input-probe.py is missing: copy it next to this script"
[ "$rc" = 1 ] && pass "players without the probe: exit 1" || fail "players without the probe: exit $rc"
expect_lacks "players without the probe: no profile is made" "$(cat "$tmp/players.log")" "CreateProfile"
out="$(FAKE_CREATE='ssuu "not-allowed" "" 0 0' runplayers "$pl/with")"; rc=$?
expect_contains "a refused CreateProfile: FAIL" "$out" 'FAIL: CreateProfile Check Player: ssuu "not-allowed"'
[ "$rc" = 1 ] && pass "a refused CreateProfile: exit 1" || fail "a refused CreateProfile: exit $rc"
expect_lacks "a refused CreateProfile: the probe does not run" "$(cat "$tmp/players.log")" "probe players"
out="$(runplayers "$pl/with")"; rc=$?
log="$(cat "$tmp/players.log")"
expect_contains "players: the probe gets the second profile" "$log" "probe players --user ruya-p1 --other p7 --profile p1"
expect_contains "players: the profile is made as the admin" "$log" 'CreateProfile sssss p1 1234 Check Player standard'
expect_contains "players: the second profile is removed" "$log" "DeleteProfile sss p1 1234 p7"
expect_contains "players: owners.json is checked 0600 ruya-input" "$out" "PASS: owners.json is 0600 ruya-input"
expect_contains "players: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "players: exit 0" || fail "players: exit $rc"
out="$(FAKE_STAT='644 root' runplayers "$pl/with")"; rc=$?
expect_contains "players: a wrong owners.json mode fails" "$out" "FAIL: owners.json: 644 root (want 600 ruya-input)"
[ "$rc" = 1 ] && pass "players: a wrong owners.json mode: exit 1" || fail "players: a wrong owners.json mode: exit $rc"
out="$(FAKE_PROBE_FAIL=1 runplayers "$pl/with")"; rc=$?
expect_contains "players: a FAIL of the probe fails the check" "$out" "SOME CHECKS FAILED"
[ "$rc" = 1 ] && pass "players: a FAIL of the probe: exit 1" || fail "players: a FAIL of the probe: exit $rc"
expect_contains "players: the profile is removed after a FAIL too" "$(cat "$tmp/players.log")" "DeleteProfile sss p1 1234 p7"
# --- vm-input-check.sh forget (RUY-468, the last step of `profiles`): each assertion can fail -----------------------
echo "vm-input-check.sh forget: the directory goes, ../x is invalid and changes nothing, StoredConsoleProfiles ids only"
fg="$tmp/forget"; mkdir -p "$fg/bin"
# busctl as Profiles1 and Input1 over a state directory: SaveProfile makes <state>/profiles/<id>/, ForgetConsoleProfile
# removes it for a valid id ("invalid" otherwise), StoredConsoleProfiles lists the directories. FAKE_BUG breaks one:
# keep (Forget leaves the directory), follow (an id with "/" or "." is removed too), list_name (a name that is no id is
# listed), list_stale (the forgotten id is still listed).
cat > "$fg/bin/busctl" <<'SHIMEOF'
#!/bin/bash
echo "busctl $*" >> "$FAKE_LOG"
root="$FAKE_STATE/profiles"
case "$6" in
ListProfiles) echo 'aa{sv} 1 2 "id" s "p1" "name" s "Check Admin"' ;;
CreateProfile) echo 'ssuu "ok" "p7" 0 0' ;;
DeleteProfile) echo 'suu "ok" 0 0' ;;
SaveProfile) mkdir -p "$root/$8" && echo "$9" > "$root/$8/vm-check-forget.json" && echo 'sas "ok" "vm-check-forget" 0' ;;
StoredConsoleProfiles)
    ids="$(ls "$root" 2>/dev/null)"
    [ "${FAKE_BUG:-}" = list_name ] && ids="$(printf '%s\nbad name' "$ids")"
    [ "${FAKE_BUG:-}" = list_stale ] && ids="$(printf '%s\np7' "$ids")"
    ids="$(printf '%s\n' "$ids" | grep . | sort -u)"
    printf 'sas "ok" %s' "$(printf '%s\n' "$ids" | grep -c .)"
    printf '%s\n' "$ids" | grep . | while read -r id; do printf ' "%s"' "$id"; done
    echo ;;
ForgetConsoleProfile)
    case "$8" in
    ""|*[!A-Za-z0-9_-]*)
        if [ "${FAKE_BUG:-}" = follow ]; then rm -rf "${root:?}/$8"; echo 's "ok"'; else echo 's "invalid"'; fi ;;
    *) [ "${FAKE_BUG:-}" = keep ] || rm -rf "${root:?}/$8"; echo 's "ok"' ;;
    esac ;;
*) echo '' ;;
esac
exit 0
SHIMEOF
chmod +x "$fg/bin/busctl"
runforget() {
    rm -rf "$fg/state"; mkdir -p "$fg/state/profiles/p1"
    : > "$tmp/forget.log"
    FAKE_LOG="$tmp/forget.log" FAKE_STATE="$fg/state" INPUT_STATE_DIR="$fg/state" PATH="$fg/bin:$PATH" \
        bash "$here/vm-input-check.sh" forget 2>&1
}
out="$(runforget)"; rc=$?
expect_contains "forget: says what it checks" "$out" "--- a console profile's controller profiles go with it (RUY-468)"
expect_contains "forget: the saved profile's directory is there first" "$out" "PASS: StoredConsoleProfiles lists p7"
expect_contains "forget: the directory is gone" "$out" "/profiles/p7 is gone"
expect_contains "forget: ../x is invalid" "$out" "PASS: ForgetConsoleProfile ../x: invalid"
expect_contains "forget: the profile is made as the admin" "$(cat "$tmp/forget.log")" 'CreateProfile sssss p1 1234 Check Forget standard'
expect_contains "forget: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "forget: exit 0" || fail "forget: exit $rc"
[ -e "$fg/state/x" ] && fail "forget: the sentinel is left behind" || pass "forget: the sentinel is removed"
[ -d "$fg/state/profiles/p1" ] && pass "forget: another profile's directory stays" || fail "forget: p1's directory went"
for case in "keep|/profiles/p7 is still there" \
    "follow|FAIL: ForgetConsoleProfile ../x: s \"ok\"" \
    "list_name|FAIL: StoredConsoleProfiles lists a name that is no profile id" \
    "list_stale|FAIL: StoredConsoleProfiles still lists p7"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runforget)"; rc=$?
    expect_contains "forget, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "forget, bug $bug: exit 1" || fail "forget, bug $bug: exit $rc"
done
out="$(FAKE_BUG=follow runforget)"
expect_contains "forget, bug follow: the change in the state directory is named" "$out" "FAIL: ForgetConsoleProfile ../x changed"
# --- vm-input-check.sh seathold (RUY-627): the drop-in, the restarts, the profile, the probe ------------------
echo "vm-input-check.sh seathold: RUYA_SEAT_HOLD_SECS=5 as a drop-in, removed again, the probe gets the profiles"
sh_dir="$tmp/seathold"; mkdir -p "$sh_dir/bin" "$sh_dir/dropin"
cp "$pl/bin/busctl" "$pl/bin/pgrep" "$sh_dir/bin/"
# systemctl logs its arguments and what the drop-in says at each call.
cat > "$sh_dir/bin/systemctl" <<'SHIMEOF'
#!/bin/sh
echo "systemctl $* [$(cat "$FAKE_DROPIN/50-ruya-check-seat-hold.conf" 2>/dev/null | tr '\n' ' ')]" >> "$FAKE_LOG"
exit 0
SHIMEOF
# journalctl: the service's line about the shortened hold, unless FAKE_NO_HOLD_LINE.
cat > "$sh_dir/bin/journalctl" <<'SHIMEOF'
#!/bin/sh
[ -n "${FAKE_NO_HOLD_LINE:-}" ] || echo "ruya-inputd: RUYA_SEAT_HOLD_SECS: a seat is held 5 s, not 60 (a test setting)"
exit 0
SHIMEOF
chmod +x "$sh_dir/bin"/*
runseathold() { # <dir> [mode: seathold | coop]
    : > "$tmp/seathold.log"
    FAKE_LOG="$tmp/seathold.log" FAKE_DROPIN="$sh_dir/dropin" SEATHOLD_DROPIN_DIR="$sh_dir/dropin" CHECK_TMP="$pl/tmp" \
        PATH="$sh_dir/bin:$PATH" bash "$1/vm-input-check.sh" "${2:-seathold}" 2>&1
}
out="$(runseathold "$pl/alone")"; rc=$?
expect_contains "seathold without the probe: FAIL" "$out" "vm-input-probe.py is missing: copy it next to this script"
[ "$rc" = 1 ] && pass "seathold without the probe: exit 1" || fail "seathold without the probe: exit $rc"
expect_lacks "seathold without the probe: no drop-in" "$(cat "$tmp/seathold.log")" "RUYA_SEAT_HOLD_SECS"
out="$(runseathold "$pl/with")"; rc=$?
log="$(cat "$tmp/seathold.log")"
expect_contains "seathold: the restart runs with the drop-in" "$log" "systemctl restart ruya-inputd [[Service] Environment=RUYA_SEAT_HOLD_SECS=5 ]"
expect_contains "seathold: the probe gets the second profile" "$log" "probe seathold --user ruya-p1 --other p7 --profile p1"
expect_contains "seathold: the service is restarted without the drop-in" "$log" "systemctl restart ruya-inputd []"
[ -e "$sh_dir/dropin/50-ruya-check-seat-hold.conf" ] && fail "seathold: the drop-in is left behind" || pass "seathold: the drop-in is removed"
expect_contains "seathold: the second profile is removed" "$log" "DeleteProfile sss p1 1234 p7"
expect_contains "seathold: the journal line passes" "$out" "PASS: ruya-inputd journals the shortened hold"
expect_contains "seathold: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "seathold: exit 0" || fail "seathold: exit $rc"
out="$(FAKE_NO_HOLD_LINE=1 runseathold "$pl/with")"; rc=$?
expect_contains "seathold: no journal line about the hold: FAIL" "$out" "FAIL: no 'RUYA_SEAT_HOLD_SECS: a seat is held 5 s' line"
[ "$rc" = 1 ] && pass "seathold: no journal line: exit 1" || fail "seathold: no journal line: exit $rc"
out="$(FAKE_PROBE_FAIL=1 runseathold "$pl/with")"; rc=$?
expect_contains "seathold: a FAIL of the probe fails the check" "$out" "SOME CHECKS FAILED"
[ "$rc" = 1 ] && pass "seathold: a FAIL of the probe: exit 1" || fail "seathold: a FAIL of the probe: exit $rc"
[ -e "$sh_dir/dropin/50-ruya-check-seat-hold.conf" ] && fail "seathold: the drop-in is left after a FAIL" || pass "seathold: the drop-in is removed after a FAIL too"
expect_contains "seathold: the profile is removed after a FAIL too" "$(cat "$tmp/seathold.log")" "DeleteProfile sss p1 1234 p7"
# --- vm-input-check.sh coop (RUY-681): seathold's set-up (drop-in, profile, stopped shell), its own probe command -----
echo "vm-input-check.sh coop: RUYA_SEAT_HOLD_SECS=5 and the second profile for the probe's coop, removed again"
out="$(runseathold "$pl/with" coop)"; rc=$?
log="$(cat "$tmp/seathold.log")"
expect_contains "coop: says what it checks" "$out" "--- split-screen co-op (RUY-681)"
expect_contains "coop: the restart runs with the drop-in" "$log" "systemctl restart ruya-inputd [[Service] Environment=RUYA_SEAT_HOLD_SECS=5 ]"
expect_contains "coop: the probe runs coop with the second profile" "$log" "probe coop --user ruya-p1 --other p7 --profile p1"
expect_lacks "coop: the probe does not run seathold" "$log" "probe seathold"
expect_contains "coop: the service is restarted without the drop-in" "$log" "systemctl restart ruya-inputd []"
[ -e "$sh_dir/dropin/50-ruya-check-seat-hold.conf" ] && fail "coop: the drop-in is left behind" || pass "coop: the drop-in is removed"
expect_contains "coop: the second profile is removed" "$log" "DeleteProfile sss p1 1234 p7"
expect_contains "coop: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "coop: exit 0" || fail "coop: exit $rc"
out="$(FAKE_PROBE_FAIL=1 runseathold "$pl/with" coop)"; rc=$?
expect_contains "coop: a FAIL of the probe fails the check" "$out" "SOME CHECKS FAILED"
[ "$rc" = 1 ] && pass "coop: a FAIL of the probe: exit 1" || fail "coop: a FAIL of the probe: exit $rc"
[ -e "$sh_dir/dropin/50-ruya-check-seat-hold.conf" ] && fail "coop: the drop-in is left after a FAIL" || pass "coop: the drop-in is removed after a FAIL too"
# --- vm-input-check.sh twopads (RUY-541, RUY-681): on every entry to `app` pad2 is ready only after pad1 ----------
echo "vm-input-check.sh twopads: the journal's pad1/pad2 order (made at once since RUY-681, pad2 ready after pad1)"
tp="$tmp/twopads"; mkdir -p "$tp/bin"
cp "$pl/bin/busctl" "$pl/bin/pgrep" "$pl/bin/systemctl" "$tp/bin/"
cat > "$tp/bin/journalctl" <<'SHIMEOF'
#!/bin/sh
cat "$FAKE_JOURNAL"
SHIMEOF
chmod +x "$tp/bin"/*
runtwopads() { # <journal lines>
    printf '%s\n' "$1" > "$tmp/twopads.journal"
    : > "$tmp/twopads.log"
    FAKE_LOG="$tmp/twopads.log" FAKE_JOURNAL="$tmp/twopads.journal" CHECK_TMP="$pl/tmp" PATH="$tp/bin:$PATH" \
        bash "$pl/with/vm-input-check.sh" twopads 2>&1
}
c1='ruya-inputd: virtual pad ruya-input/pad1 created for ruya-p1 (vm-check-pad0)'
c2='ruya-inputd: virtual pad ruya-input/pad2 created for ruya-p1 (vm-check-pad1)'
r1='ruya-inputd: virtual pad ruya-input/pad1 ready for ruya-p1 (/dev/input/event20, udev add)'
r2='ruya-inputd: virtual pad ruya-input/pad2 ready for ruya-p1 (/dev/input/event21, udev add)'
out="$(runtwopads "$c1
$c2
$r1
$r2
$c1
$c2
$r1
$r2")"; rc=$?
expect_contains "twopads: both made at once, pad2 ready after pad1: PASS" "$out" "PASS: journal: pad2 was ready after pad1 was ready, 2 times"
expect_contains "twopads: the probe runs twopads" "$(cat "$tmp/twopads.log")" "probe twopads --user ruya-p1"
[ "$rc" = 0 ] && pass "twopads: exit 0" || fail "twopads: exit $rc"
out="$(runtwopads "$c1
$c2
$r1
$r2
$c1
$c2
$r2
$r1")"; rc=$?
expect_contains "twopads: pad2 ready before pad1 on the second entry: FAIL" "$out" "FAIL: journal: pad2 was ready before pad1 was ready (entries, early: 2 1)"
[ "$rc" = 1 ] && pass "twopads: pad2 ready first: exit 1" || fail "twopads: pad2 ready first: exit $rc"
out="$(runtwopads "$c1
$c2
$r1")"; rc=$?
expect_contains "twopads: pad2 never ready: FAIL" "$out" "FAIL: journal: pad2 was never ready during twopads"
[ "$rc" = 1 ] && pass "twopads: pad2 never ready: exit 1" || fail "twopads: pad2 never ready: exit $rc"
# --- vm-input-check.sh startpad (RUY-837): the prepared pad is ready before the game's route binds it ------------
echo "vm-input-check.sh startpad: the probe runs, and the journal has the pad ready before it is bound"
runstartpad() { # <journal lines>
    printf '%s\n' "$1" > "$tmp/startpad.journal"
    : > "$tmp/startpad.log"
    FAKE_LOG="$tmp/startpad.log" FAKE_JOURNAL="$tmp/startpad.journal" CHECK_TMP="$pl/tmp" PATH="$tp/bin:$PATH" \
        bash "$pl/with/vm-input-check.sh" startpad 2>&1
}
sp1='ruya-inputd: pads prepared for '"${fixture_ns}"'.VmCheck (ruya-p1)'
sp2="ruya-inputd: prepared pads for ${fixture_ns}.VmCheck bound to instance 'vm-check-startpad'"
out="$(runstartpad "$sp1
$c1
$r1
$sp2")"; rc=$?
expect_contains "startpad: ready before bound: PASS" "$out" "PASS: journal: pads prepared, pad1 ready, then bound to the game's instance"
expect_contains "startpad: the probe runs startpad" "$(cat "$tmp/startpad.log")" "probe startpad --user ruya-p1 --profile p1"
[ "$rc" = 0 ] && pass "startpad: exit 0" || fail "startpad: exit $rc"
out="$(runstartpad "$sp1
$c1
$sp2
$r1")"; rc=$?
expect_contains "startpad: ready only after bound: FAIL" "$out" "FAIL: journal: prepared, ready before bound, bound: 1 0 1"
[ "$rc" = 1 ] && pass "startpad: ready after bound: exit 1" || fail "startpad: ready after bound: exit $rc"
out="$(FAKE_PROBE_FAIL=1 runstartpad "$sp1
$c1
$r1
$sp2")"; rc=$?
[ "$rc" = 1 ] && pass "startpad: a FAIL of the probe: exit 1" || fail "startpad: a FAIL of the probe: exit $rc"
out="$(FAKE_LOG="$tmp/startpad.log" CHECK_TMP="$pl/tmp" PATH="$tp/bin:$PATH" bash "$pl/alone/vm-input-check.sh" startpad 2>&1)"; rc=$?
expect_contains "startpad without the probe: FAIL" "$out" "vm-input-probe.py is missing: copy it next to this script"
# --- vm-input-check.sh join (RUY-628): VerifyPin wrong then right, ActiveProfile stays, JoinPlayer, ListPlayers -------
echo "vm-input-check.sh join: the PIN is checked without a sign-in, then the pad joins and ListPlayers has the seat"
jn="$tmp/join"; mkdir -p "$jn/bin" "$jn/state"
# busctl as Profiles1 and Input1 with the test pad; FAKE_BUG breaks one answer: wrong-ok (a wrong PIN answers ok),
# signs-in (VerifyPin changes ActiveProfile), join-refused, no-seat (ListPlayers lacks the joiner's seat).
cat > "$jn/bin/busctl" <<'SHIMEOF'
#!/bin/sh
echo "busctl $*" >> "$FAKE_LOG"
pad='usb-1234-5678-0a0b0c0d0e0f'
case "$*" in
*ListProfiles*) echo 'aa{sv} 1 2 "id" s "p1" "name" s "Check Admin"' ;;
*ActiveProfile*)
    if [ "${FAKE_BUG:-}" = signs-in ] && [ -e "$FAKE_STATE/verified" ]; then echo 's "p7"'; else echo 's "p1"'; fi ;;
*Route*) echo 's "shell"' ;;
*CreateProfile*) echo 'ssuu "ok" "p7" 0 0' ;;
*DeleteProfile*) echo 'suu "ok" 0 0' ;;
*ListDevices*) echo '{"type":"aa{sv}","data":[[{"id":{"type":"s","data":"'"$pad"'"},"name":{"type":"s","data":"Ruya VM Check Pad"}}]]}' ;;
*"VerifyPin ss p7 0000"*)
    touch "$FAKE_STATE/verified"
    if [ "${FAKE_BUG:-}" = wrong-ok ]; then echo 'suu "ok" 0 0'; else echo 'suu "wrong-pin" 4 0'; fi ;;
*"VerifyPin ss p7 1234"*) touch "$FAKE_STATE/verified"; echo 'suu "ok" 0 0' ;;
*JoinPlayer*) if [ "${FAKE_BUG:-}" = join-refused ]; then echo 'su "full" 0'; else echo 'su "ok" 2'; fi ;;
*ListPlayers*)
    if [ "${FAKE_BUG:-}" = no-seat ]; then
        echo '{"type":"aa{sv}","data":[[{"slot":{"type":"u","data":1},"profile":{"type":"s","data":"p1"},"device_id":{"type":"s","data":""}}]]}'
    else
        echo '{"type":"aa{sv}","data":[[{"slot":{"type":"u","data":1},"profile":{"type":"s","data":"p1"},"device_id":{"type":"s","data":""}},{"slot":{"type":"u","data":2},"profile":{"type":"s","data":"p7"},"device_id":{"type":"s","data":"'"$pad"'"}}]]}'
    fi ;;
*LeavePlayer*) echo 's "ok"' ;;
*) echo '' ;;
esac
exit 0
SHIMEOF
# pgrep: the shell runs. sleep: a short one (the stand-in pad starts in the background).
printf '#!/bin/sh\nexit 0\n' > "$jn/bin/pgrep"
printf '#!/bin/sh\nexec %s 0.05\n' "$(command -v sleep)" > "$jn/bin/sleep"
chmod +x "$jn/bin"/*
mkdir -p "$jn/with/lib"
cp "$here/vm-input-check.sh" "$jn/with/"
cp "$here/lib/vm-wait.sh" "$jn/with/lib/"
# A stand-in probe: `pad` says the pad is ready, later than 50 polls of the shimmed sleep, as on a loaded host: the check
# waits for the line by the clock (RUY-1979: CI run 50760626070 got no FAIL line for no-seat).
cat > "$jn/with/vm-input-probe.py" <<'SHIMEOF'
import sys, time
time.sleep(4 if sys.argv[1:2] == ["pad"] else 0)
print("pad ready /dev/input/event9" if sys.argv[1:2] == ["pad"] else "PASS: stand-in probe", flush=True)
SHIMEOF
runjoin() { # <dir>
    : > "$tmp/join.log"
    rm -f "$jn/state/verified"
    FAKE_LOG="$tmp/join.log" FAKE_STATE="$jn/state" CHECK_TMP="$jn/state" PATH="$jn/bin:$PATH" bash "$1/vm-input-check.sh" join 2>&1
}
out="$(runjoin "$pl/alone")"; rc=$?
expect_contains "join without the probe: FAIL" "$out" "vm-input-probe.py is missing: copy it next to this script"
[ "$rc" = 1 ] && pass "join without the probe: exit 1" || fail "join without the probe: exit $rc"
out="$(runjoin "$jn/with")"; rc=$?
log="$(cat "$tmp/join.log")"
expect_contains "join: the joiner is made with a PIN" "$log" "CreateProfile sssss p1 1234 Check Joiner standard 1234"
expect_contains "join: the pad joins as the joiner" "$log" "JoinPlayer ss usb-1234-5678-0a0b0c0d0e0f p7"
expect_contains "join: the seat is given back" "$log" "LeavePlayer u 2"
expect_contains "join: the joiner is removed" "$log" "DeleteProfile sss p1 1234 p7"
expect_contains "join: ListPlayers has the seat" "$out" "PASS: ListPlayers (JSON): seat 2 is p7 on the test pad"
expect_contains "join: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "join: exit 0" || fail "join: exit $rc"
# A log of an earlier run is still there and the probe's job is scheduled late (a copy of the check that starts it 0.5 s
# later, as a loaded host does): the check empties the log before the job, so it waits for this run's line (RUY-1979).
mkdir -p "$jn/late/lib"
cp "$jn/with/vm-input-probe.py" "$jn/late/"
cp "$here/lib/vm-wait.sh" "$jn/late/lib/"
sed 's|^    python3 "$probe" pad 120 > "$padlog" 2>&1 &$|    ( "$(type -P sleep)" 0.5; exec python3 "$probe" pad 120 > "$padlog" 2>\&1 ) \&|' "$here/vm-input-check.sh" > "$jn/late/vm-input-check.sh"
grep -q 'exec python3 "$probe" pad 120' "$jn/late/vm-input-check.sh" && pass "join: the late copy delays the probe's job" || fail "join: the probe's job line is not the one the late copy replaces"
echo "pad stale: an earlier run's line" > "$jn/state/ruya-input-join-pad.log"
out="$(runjoin "$jn/late")"; rc=$?
expect_lacks "join: an earlier run's log is not read" "$out" "FAIL: no test pad"
expect_contains "join: ... and the run passes" "$out" "ALL CHECKS PASSED"
# The order the shell uses: the wrong PIN, the right PIN, then the join.
order="$(grep -oE 'VerifyPin ss p7 [0-9]+|JoinPlayer' "$tmp/join.log" | tr '\n' ',')"
[ "$order" = "VerifyPin ss p7 0000,VerifyPin ss p7 1234,JoinPlayer," ] && pass "join: VerifyPin wrong, right, then JoinPlayer" \
    || fail "join: the calls ran as $order"
for case in "wrong-ok|FAIL: VerifyPin p7 0000" "signs-in|FAIL: after a wrong VerifyPin ActiveProfile reads 'p7'" \
            "join-refused|FAIL: JoinPlayer usb-1234-5678-0a0b0c0d0e0f p7: su \"full\" 0" "no-seat|FAIL: ListPlayers has no seat 2 for p7"; do
    bug="${case%%|*}"; needle="${case#*|}"
    out="$(FAKE_BUG="$bug" runjoin "$jn/with")"; rc=$?
    expect_contains "join, bug $bug: caught" "$out" "$needle"
    [ "$rc" = 1 ] && pass "join, bug $bug: exit 1" || fail "join, bug $bug: exit $rc"
    expect_contains "join, bug $bug: the joiner is removed after a FAIL too" "$(cat "$tmp/join.log")" "DeleteProfile sss p1 1234 p7"
done

#@@ section devices-bluetooth-smart
# --- vm-devices-check.sh bluetooth, two adapters (RUY-648): both adapters on, the two properties read "" ---------
echo "vm-devices-check.sh: bluetooth_two_adapters_check, PrimaryAdapterOff and AdapterInUse"
cat > "$tmp/bt2.canned" <<'BTEOF'
START {"type":"u","data":["ok"]}
STOP {"type":"s","data":["ok"]}
LIST {"type":"aa{sv}","data":[[{"id":{"type":"s","data":"AA:00:00:00:00:01"},"adapter":{"type":"s","data":"hci0"}},{"id":{"type":"s","data":"AA:00:00:00:00:11"},"adapter":{"type":"s","data":"hci1"}}]]}
CONNECT {"type":"s","data":["ok"]}
FORGET {"type":"s","data":["ok"]}
LIST2 {"type":"aa{sv}","data":[[{"id":{"type":"s","data":"AA:00:00:00:00:01"},"adapter":{"type":"s","data":"hci0"}}]]}
OFF {"type":"s","data":"@OFF@"}
INUSE {"type":"s","data":"@INUSE@"}
BTEOF
btrun() { # <PrimaryAdapterOff> <AdapterInUse>: the check on a canned run of the two-adapter fake
    (
        export VM_CHECK_LIB_ONLY=1
        # shellcheck disable=SC1090
        . "$here/vm-devices-check.sh"
        as_shell() {
            case "$*" in *"status org.ruyaos.Devices1") return 1;; esac   # the name is free; the long call mentions it mid-text
            sed -e "s/@OFF@/$BT_OFF/" -e "s/@INUSE@/$BT_INUSE/" "$tmp/bt2.canned"
        }
        BT_OFF="$1" BT_INUSE="$2" bluetooth_two_adapters_check
    ) 2>&1
}
out="$(btrun "" "")"
expect_contains "both adapters on, both properties empty: PASS" "$out" "PrimaryAdapterOff and AdapterInUse are empty with both adapters on"
out="$(btrun "usb" "")"
expect_contains "PrimaryAdapterOff set with both adapters on: FAIL" "$out" "should be empty with both adapters on, not 'usb' / ''"
out="$(btrun "" "hci0")"
expect_contains "AdapterInUse set with both adapters on: FAIL" "$out" "not '' / 'hci0'"

# --- vm-devices-check.sh mute_restart_check (RUY-2101): Devices1 against wpctl after a restart -------------------
echo "vm-devices-check.sh: mute_restart_check, a mute that a restart hides"
mrd="$tmp/mute-restart"; mkdir -p "$mrd"
# $1 = the bug, $2 = the speaker as found, $3 = the microphone ("": none). The files, "<volume> <muted>": route (what
# PipeWire has), own (what the service holds) and mic.
muterun() {
    (
        export VM_CHECK_LIB_ONLY=1
        # shellcheck disable=SC1090
        . "$here/vm-devices-check.sh"
        bug="${1:-}"; SOUND_SAVE_S=0; echo "${2:-70 false}" > "$mrd/route"; cp "$mrd/route" "$mrd/own"; echo "${3:-}" > "$mrd/mic"
        sleep() { :; }
        busctl() {
            read -r v m < "$mrd/own"
            case "$2 $6" in
            "get-property MasterVolume") echo "u $v" ;;
            "get-property Muted") echo "b $m" ;;
            "set-property MasterVolume") echo "$8 $m" | tee "$mrd/own" > "$mrd/route" ;;
            "set-property Muted") echo "$v $8" | tee "$mrd/own" > "$mrd/route" ;;
            esac
        }
        as_shell() {
            f="$mrd/route"; case "$*" in *SOURCE*) f="$mrd/mic" ;; esac
            read -r v m < "$f"
            case "$*" in
            "wpctl set-"*" @DEFAULT_AUDIO_SOURCE@ "*) [ "$bug" = stuck ] && return
                case "$2" in set-volume) echo "${4%\%} $m" ;; *) echo "$v $([ "$4" = 1 ] && echo true || echo false)" ;; esac > "$f" ;;
            "wpctl set-volume"*) echo "${4%\%} $m" | tee "$f" > "$mrd/own" ;;
            "wpctl set-mute"*) echo "$v $([ "$4" = 1 ] && echo true || echo false)" | tee "$f" > "$mrd/own" ;;
            "wpctl get-volume"*) [ -z "$v" ] || echo "Volume: $(awk -v v="$v" 'BEGIN { printf "%.2f", v / 100 }')$([ "$m" = true ] && echo ' [MUTED]')" ;;
            *"restart wireplumber.service")
                [ -z "$(cat "$mrd/mic")" ] || echo "100 false" > "$mrd/mic"
                [ "$bug" != lost ] || echo "40 false" > "$mrd/route" ;;
            *"restart ruya-devices.service")
                [ "$bug" != dies ] || exit 1
                case "$bug" in props) echo "100 false" ;; mute) echo "$v false" ;; *) echo "$v $m" ;; esac > "$mrd/own" ;;
            esac
        }
        mute_restart_check
        echo "fail=$fail"
    ) 2>&1
    echo "left: $(cat "$mrd/route"), microphone: $(cat "$mrd/mic")"
}
out="$(muterun)"
expect_contains "muted, restarted: PASS" "$out" "PASS: Devices1 says what wpctl says after a restart: 45 true"
expect_contains "unmuted, restarted: PASS" "$out" "PASS: Devices1 says what wpctl says after a restart: 45 false"
expect_contains "all passed" "$out" "fail=0"
expect_contains "the speaker as found, no microphone" "$out" "left: 70 false, microphone: "
expect_lacks "no microphone: nothing said of one" "$out" "the microphone is"
out="$(muterun "" "33 true" "61 true")"
expect_contains "a muted speaker and microphone as found" "$out" "left: 33 true, microphone: 61 true"
expect_contains "put back: PASS" "$out" "fail=0"
out="$(muterun dies "33 true" "61 true")"
expect_lacks "it stopped half way" "$out" "fail="
expect_contains "stopped half way: put back all the same" "$out" "left: 33 true, microphone: 61 true"
out="$(muterun stuck "33 true" "61 true")"
expect_contains "a microphone that stays changed: FAIL" "$out" "FAIL: the microphone is left at '100 false', it was '61 true'"
out="$(muterun props)"
expect_contains "the node's Props read: FAIL, muted" "$out" "FAIL: Devices1 says '100 false' after a restart, wpctl '45 true'"
expect_contains "the node's Props read: FAIL, unmuted" "$out" "FAIL: Devices1 says '100 false' after a restart, wpctl '45 false'"
out="$(muterun mute)"
expect_contains "only the mute lost: FAIL" "$out" "FAIL: Devices1 says '45 false' after a restart, wpctl '45 true'"
out="$(muterun lost)"
expect_contains "WirePlumber lost it: FAIL" "$out" "FAIL: WirePlumber restored '40 false', set was '45 true'"

# --- vm-devices-check.sh smart_check (RUY-737): the virtio disk is "unsupported" and has no numbers --------------
echo "vm-devices-check.sh: smart_check, the virtio disk and a failing drive"
smd="$tmp/smart/bin"; mkdir -p "$smd"
cat > "$smd/busctl" <<'SHIMEOF'
#!/bin/sh
echo "a{sv} 1 \"storage.drives\" aa{sv} 1 2 \"model\" s \"QEMU\" \"size_bytes\" t 100 ${FAKE_SMART_KEYS-\"smart\" s \"unsupported\"}"
SHIMEOF
cat > "$smd/lsblk" <<'SHIMEOF'
#!/bin/sh
echo "${FAKE_DISK-vda} disk"
SHIMEOF
chmod +x "$smd"/*
smartrun() {
    (
        export VM_CHECK_LIB_ONLY=1
        # shellcheck disable=SC1090
        . "$here/vm-devices-check.sh"
        PATH="$smd:$PATH" smart_check
    ) 2>&1
}
out="$(smartrun)"
expect_contains "virtio disk unsupported: PASS" "$out" "PASS: the virtio disk's record says smart unsupported"
expect_contains "virtio disk without numbers: PASS" "$out" "PASS: no hours, wear or temperature for the virtio disk"
out="$(FAKE_SMART_KEYS='"smart" s "ok"' smartrun)"
expect_contains "virtio disk reading ok: FAIL" "$out" "FAIL: the virtio disk's record has no"
out="$(FAKE_SMART_KEYS='"smart" s "unsupported" "power_on_hours" t 5' smartrun)"
expect_contains "virtio disk with hours: FAIL" "$out" "FAIL: a virtio disk carries power_on_hours"
out="$(FAKE_DISK=sda FAKE_SMART_KEYS='"smart" s "failing"' smartrun)"
expect_contains "a failing drive: FAIL" "$out" "FAIL: a drive reports smart failing"
expect_contains "a real disk: info only" "$out" "info: no virtio disk here"

#@@ section boot-watchdog
# --- vm-boot-check.sh watchdog (RUY-483): the unit's settings, no early trip, the SIGSTOP restart ------------------
echo "vm-boot-check.sh watchdog: WatchdogSec=30s, no trip since boot, a stopped shell is restarted by the watchdog"
wdd="$tmp/watchdog"; mkdir -p "$wdd/bin" "$wdd/state"
# systemctl: the unit's properties; MainPID and NRestarts from the state (1001 and FAKE_N0 until the kill).
cat > "$wdd/bin/systemctl" <<'SHIMEOF'
#!/bin/sh
case "$1" in
is-active) exit 0 ;;
show)
    case "$3" in
    WatchdogUSec) echo "${FAKE_WDUSEC-30s}" ;;
    NotifyAccess) echo "${FAKE_NOTIFY-main}" ;;
    TimeoutAbortUSec) echo "${FAKE_ABORT-10s}" ;;
    MainPID) cat "$FAKE_WD/pid" ;;
    NRestarts) cat "$FAKE_WD/restarts" ;;
    esac ;;
esac
exit 0
SHIMEOF
# The kill: logs its arguments; a -STOP is "restarted by the watchdog" (new MainPID, NRestarts + 1, the
# trip line), unless FAKE_NO_RESTART; FAKE_OTHER_RESTART restarts without a trip line.
cat > "$wdd/bin/fakekill" <<'SHIMEOF'
#!/bin/sh
echo "kill $*" >> "$FAKE_WD/log"
if [ "$1" = -STOP ] && [ -z "${FAKE_NO_RESTART:-}" ]; then
    echo 2002 > "$FAKE_WD/pid"
    echo $(( $(cat "$FAKE_WD/restarts") + 1 + ${FAKE_EXTRA_RESTART:-0} )) > "$FAKE_WD/restarts"
    [ -n "${FAKE_OTHER_RESTART:-}" ] || touch "$FAKE_WD/tripped"
fi
exit 0
SHIMEOF
# journalctl: each shell's start line by _PID (FAKE_NO_START1 / FAKE_NO_START2 drop one), systemd's trip
# line by -u once tripped, or before the kill too with FAKE_EARLY_TRIP.
cat > "$wdd/bin/journalctl" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*_PID=1001*) [ -n "${FAKE_NO_START1:-}" ] || echo "ruya-shell: systemd watchdog every 15000 ms" ;;
*_PID=2002*) [ -n "${FAKE_NO_START2:-}" ] || echo "ruya-shell: systemd watchdog every 15000 ms" ;;
*" -u "*)
    if [ -e "$FAKE_WD/tripped" ] || [ -n "${FAKE_EARLY_TRIP:-}" ]; then
        echo "systemd[1]: ruya-compositor@tty1.service: Watchdog timeout (limit 30s)!"
    fi ;;
esac
exit 0
SHIMEOF
chmod +x "$wdd/bin"/*
runwd() { # env assignments come from the caller's prefix
    rm -f "$wdd/state/tripped"; : > "$wdd/state/log"
    echo 1001 > "$wdd/state/pid"; echo "${FAKE_N0:-0}" > "$wdd/state/restarts"
    FAKE_WD="$wdd/state" WATCHDOG_KILL="$wdd/bin/fakekill" PATH="$wdd/bin:$PATH" bash "$here/vm-boot-check.sh" watchdog 2>&1
}
out="$(runwd)"; rc=$?
expect_contains "watchdog: all good passes" "$out" "ALL CHECKS PASSED"
[ "$rc" = 0 ] && pass "watchdog: exit 0" || fail "watchdog: exit $rc"
expect_contains "watchdog: the shell is stopped, not killed" "$(cat "$wdd/state/log")" "kill -STOP 1001"
expect_contains "watchdog: the restart is seen" "$out" "PASS: the stopped shell was restarted after about 1 s (new MainPID 2002)"
expect_contains "watchdog: the new shell's start line" "$out" "PASS: the new shell (pid 2002) logged"
expect_lacks "watchdog: a restarted shell is not continued" "$(cat "$wdd/state/log")" "kill -CONT"
expect_lacks "watchdog: the plain boot checks do not run" "$out" "kernel argument"
out="$(FAKE_WDUSEC=0 runwd)"; rc=$?
expect_contains "watchdog: no WatchdogSec: FAIL" "$out" "FAIL: ruya-compositor@tty1.service: WatchdogUSec is '0', not 30s"
[ "$rc" = 1 ] && pass "watchdog: no WatchdogSec: exit 1" || fail "watchdog: no WatchdogSec: exit $rc"
out="$(FAKE_NOTIFY=none runwd)"
expect_contains "watchdog: NotifyAccess=none: FAIL" "$out" "FAIL: ruya-compositor@tty1.service: NotifyAccess is 'none', not main"
out="$(FAKE_ABORT="1min 30s" runwd)"
expect_contains "watchdog: the default abort timeout: FAIL" "$out" "FAIL: ruya-compositor@tty1.service: TimeoutAbortUSec is '1min 30s', not 10s"
out="$(FAKE_N0=1 runwd)"
expect_contains "watchdog: a restart before the test: FAIL" "$out" "FAIL: NRestarts is 1 before the test"
out="$(FAKE_EARLY_TRIP=1 runwd)"
expect_contains "watchdog: a trip before the test: FAIL" "$out" "FAIL: the watchdog already tripped in this boot"
out="$(FAKE_NO_START1=1 runwd)"
expect_contains "watchdog: no start line from the boot's shell: FAIL" "$out" "FAIL: no 'ruya-shell: systemd watchdog every 15000 ms' from the shell (pid 1001)"
out="$(RUYA_WD_RESTART_S=1 FAKE_NO_RESTART=1 runwd)"; rc=$?
expect_contains "watchdog: not restarted: FAIL" "$out" "FAIL: the stopped shell was not restarted within 1 s"
[ "$rc" = 1 ] && pass "watchdog: not restarted: exit 1" || fail "watchdog: not restarted: exit $rc"
expect_contains "watchdog: a shell left stopped is continued at exit" "$(cat "$wdd/state/log")" "kill -CONT 1001"
out="$(FAKE_EXTRA_RESTART=1 runwd)"
expect_contains "watchdog: two restarts for one stop: FAIL" "$out" "FAIL: NRestarts went from 0 to 2, not 1"
out="$(FAKE_OTHER_RESTART=1 runwd)"
expect_contains "watchdog: a restart without the trip line: FAIL" "$out" "FAIL: no 'Watchdog timeout' line from systemd since the stop"
out="$(RUYA_WD_START_S=1 FAKE_NO_START2=1 runwd)"
expect_contains "watchdog: no start line from the new shell: FAIL" "$out" "FAIL: the new shell (pid 2002) did not log"

#@@ section notifications
# --- vm-notifications-check.sh (RUY-730): each assertion can fail -------------------------------
# A fake Notifications1 and Profiles1 behind busctl, systemctl, systemd-analyze, journalctl, runuser, id,
# stdbuf and sleep, over a few state files; the signals and calls a real busctl monitor would see go to a
# bus log that the fake monitor follows. FAKE_BUG breaks one rule.
# The fakes are bash functions exported into the check's bash (export -f), not PATH shims: a shim is a
# process per call (two with python behind it, ~90 ms on a Windows host) and the check makes hundreds.
echo "vm-notifications-check.sh: each assertion can fail"
nt="$tmp/notif"; mkdir -p "$nt"
cat > "$nt/fake.sh" <<'FAKEEOF'
# State, under $NOTIF_ST (a missing file is a fresh service): next (the next id), toast, active (the signed-in
# profile), journal, sources ("name true|false" lines) and items.<profile> ("id|key|source|title|unread" lines).
fk_bug() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
fk_rd() { # <file> <default>: REPLY is the file's first line
    REPLY="$2"; [ -f "$NOTIF_ST/$1" ] && IFS= read -r REPLY < "$NOTIF_ST/$1"; return 0
}
fk_wr() { printf '%s\n' "$2" > "$NOTIF_ST/$1"; }
fk_out() { printf '{"type":"%s","data":%s}\n' "$1" "$2"; }
fk_bus() { # <member> <data as JSON> [sender]: a signal on the bus log
    printf '{"type":"signal","sender":"%s","member":"%s","payload":{"data":%s}}\n' "${3:-:1.9}" "$1" "$2" >> "$NOTIF_BUSLOG"
}
# fk_withhold <member> [<what of it>]: a bug variant sends no such signal; says so instead, which ends the check's wait.
fk_withhold() { fk_bus withheld "[\"$1\",\"${2:-}\"]"; }
# fk_drop <id|key> <value> <reason> [profile]: takes the matching items out of the profile (of all when none is
# named); a reason also puts Removed on the bus.
fk_drop() {
    local f name id key rest keep m
    for f in "$NOTIF_ST"/items.*; do
        [ -f "$f" ] || continue
        name="${f##*/items.}"
        [ -z "${4:-}" ] || [ "$name" = "$4" ] || continue
        keep=""
        while IFS='|' read -r id key rest; do
            [ -n "$id" ] || continue
            if [ "$1" = id ]; then m="$id"; else m="$key"; fi
            if [ "$m" = "$2" ]; then
                [ -z "$3" ] || fk_bus Removed "[\"$name\",[$id],\"$3\"]"
            else
                keep="$keep$id|$key|$rest"$'\n'
            fi
        done < "$f"
        printf '%s' "$keep" > "$f"
    done
}
fk_off() { # <source>: is it switched off?
    local k v
    [ -f "$NOTIF_ST/sources" ] || return 1
    while read -r k v; do [ "$k" = "$1" ] && [ "$v" = false ] && return 0; done < "$NOTIF_ST/sources"
    return 1
}
fk_restart() {
    fk_bug no_persist && rm -f "$NOTIF_ST"/items.*
    fk_bug id_reuse && fk_wr next 1
    fk_bug setting_lost && fk_wr toast 4
    fk_bug shell_silent || echo "ruya-shell: Notifications1 is not on the bus; notifications are not kept" >> "$NOTIF_ST/journal"
    if fk_bug no_reread; then fk_withhold GetAll; else fk_bus GetAll '["org.ruyaos.Notifications1"]' :1.7; fi
    return 0
}
systemctl() {
    case "$1" in
        is-active) if fk_bug inactive; then echo inactive; else echo active; fi ;;
        restart) fk_restart ;;
    esac
    return 0
}
systemd-analyze() {
    local level=1.1
    fk_bug exposure && level=5.0
    echo "-> Overall exposure level for ruya-notifications.service: $level OK"
}
journalctl() { [ -f "$NOTIF_ST/journal" ] && while IFS= read -r line; do echo "$line"; done < "$NOTIF_ST/journal"; return 0; }
runuser() { local user="$2"; shift 3; FAKE_CALLER="$user" "$@"; } # runuser -u <user> -- <command...>
id() { echo 990; }
stdbuf() { shift; "$@"; }
# sleep: short; while the check's monitor ($mon) has not opened the bus log yet, until it has, so no signal of what
# follows is missed (the real check sleeps 1 s after it starts the monitor).
sleep() {
    while [ -n "${mon:-}" ] && [ ! -e "$NOTIF_ST/monitor-ready.$mon" ] && kill -0 "$mon" 2>/dev/null; do "$NOTIF_SLEEP" 0.05; done
    "$NOTIF_SLEEP" 0.05
}
# monitor: prints what is added to the bus log from now on, until it is killed or the check is gone.
fk_monitor() {
    local line i=0
    exec 8< "$NOTIF_BUSLOG"
    while IFS= read -r line <&8; do :; done
    : > "$NOTIF_ST/monitor-ready.$BASHPID"
    while kill -0 $$ 2>/dev/null && [ "$i" -lt 600 ]; do
        while IFS= read -r line <&8; do printf '%s\n' "$line"; done
        i=$((i + 1)); "$NOTIF_SLEEP" 0.1 > /dev/null 2>&1
    done
}
# the call of a Notifications1 method: post, list and the rest; $1 is the method, the others its values
fk_notif() {
    local profile key source title f id k s t u keep j sep
    case "$1" in
    Post)
        shift; profile="$1"; key="$2"; source="$3"; title="$6"
        if [ "${FAKE_CALLER:-root}" = nobody ] && ! fk_bug nobody_allowed; then echo "Call failed: Access denied" >&2; return 1; fi
        if [ "${FAKE_CALLER:-root}" = ruya-shell ] && fk_bug shell_forbidden; then fk_out su '["forbidden",0]'; return 0; fi
        if fk_off "$source" && ! fk_bug source_kept; then fk_out su '["ok",0]'; return 0; fi
        if [ -n "$key" ] && fk_bug no_replace; then fk_withhold Removed replaced
        elif [ -n "$key" ]; then fk_drop key "$key" replaced "$profile"; fi
        fk_rd next 1; id="$REPLY"; fk_wr next $((id + 1))
        echo "$id|$key|$source|$title|true" >> "$NOTIF_ST/items.$profile"
        if fk_bug no_added; then fk_withhold Added; else fk_bus Added "[\"$profile\",[$id,\"$source\",\"\",\"info\",\"$title\",\"\",\"\",[],\"normal\",false,true,0]]"; fi
        fk_out su "[\"ok\",$id]" ;;
    List)
        f="$NOTIF_ST/items.$2"; j=""; sep=""
        if [ -f "$f" ]; then
            while IFS='|' read -r id k s t u; do
                [ -n "$id" ] || continue
                j="$j$sep[$id,\"$s\",\"\",\"info\",\"$t\",\"\",\"\",[],\"normal\",false,$u,0]"; sep=,
            done < "$f"
        fi
        fk_out 'a(ussssssa(ss)sbbx)' "[[$j]]" ;;
    MarkRead)
        f="$NOTIF_ST/items.$2"
        if ! fk_bug unread_stays && [ -f "$f" ]; then
            keep=""
            while IFS='|' read -r id k s t u; do [ -n "$id" ] && keep="$keep$id|$k|$s|$t|false"$'\n'; done < "$f"
            printf '%s' "$keep" > "$f"
        fi
        fk_bus Changed "[\"$2\"]"
        fk_out s '["ok"]' ;;
    Withdraw)
        if fk_bug no_withdraw; then fk_withhold Removed withdrawn; else fk_drop key "$2" withdrawn; fi
        fk_out s '["ok"]' ;;
    Dismiss)
        fk_drop id "$2" ""
        fk_out s '["ok"]' ;;
    esac
}
# busctl: the verbs and shapes the check uses, as the real busctl takes and prints them (--json=short)
busctl() {
    local a=() x k v i n
    case " $* " in *" monitor "*) fk_monitor; return 0 ;; esac
    for x in "$@"; do case "$x" in --*) ;; *) a+=("$x") ;; esac; done
    case "${a[0]}" in
    status) return 0 ;;
    list)
        echo ":1.7 1200 ruya-shell ruya-shell :1.7 ruya-compositor@tty1.service - -"
        echo ":1.9 1300 ruya-notifica root :1.9 ruya-notifications.service - -"
        return 0 ;;
    get-property)  # "data" is the value itself
        case "${a[4]}" in
            ActiveProfile) fk_rd active ""; fk_out s "\"$REPLY\"" ;;
            ToastSeconds) fk_rd toast 4; fk_out u "$REPLY" ;;
            SourcesEnabled)
                v=""; i=""
                if [ -f "$NOTIF_ST/sources" ]; then
                    while read -r k x; do v="$v$i\"$k\":$x"; i=,; done < "$NOTIF_ST/sources"
                fi
                fk_out 'a{sb}' "{$v}" ;;
        esac
        return 0 ;;
    set-property)  # name, signature, then the values
        case "${a[4]}" in
            ToastSeconds) fk_wr toast "${a[6]}" ;;
            SourcesEnabled)
                n="${a[6]}"; v=""
                for ((i = 0; i < n; i++)); do v="$v${a[7 + 2 * i]} ${a[8 + 2 * i]}"$'\n'; done
                printf '%s' "$v" > "$NOTIF_ST/sources" ;;
        esac
        return 0 ;;
    esac
    # call <service> <path> <interface> <method> <signature> <values...>
    if [ "${a[1]}" = org.ruyaos.Profiles1 ]; then
        case "${a[4]}" in
            ListProfiles) fk_out 'a(ssssb)' '[[["p1","Check Admin","#3a5bd9","admin",true]]]' ;;
            SwitchTo) fk_wr active "${a[6]}"; fk_out suu '["ok",0,0]' ;;
            Lock) fk_wr active "" ;;
        esac
        return 0
    fi
    if [ "${a[4]}" = Post ]; then
        # Like busctl: the signature must be the contract's (8 strings, a(ss), s, b).
        if [ "${a[5]:-}" != 'ssssssssa(ss)sb' ] || [ "${#a[@]}" -ne 17 ]; then
            echo "Failed to parse '' number of array entries: Invalid argument" >&2
            return 1
        fi
    fi
    fk_notif "${a[4]}" "${a[@]:6}"
}
FAKEEOF
# The fake monitor's pause is the real sleep (real_sleep, the prelude's). FAKE_BUG comes from the caller's prefix. Every
# wait ends on its signal or on the fake's "withheld", never on its deadline (VMT_DEADLINES).
runnotif() {
    rm -rf "$nt/st"; mkdir -p "$nt/st"; : > "$nt/bus.log"
    NOTIF_ST="$nt/st" NOTIF_BUSLOG="$nt/bus.log" NOTIF_SLEEP="$real_sleep" VMT_DEADLINES="$vmt_deadlines" \
        NOTIF_BASELINE="$here/../image/security-baseline.json" \
        bash -c '. "$1"; export -f $(compgen -A function); exec bash "$2" check' \
        _ "$nt/fake.sh" "$here/vm-notifications-check.sh" 2>&1
}
# What the fake service holds after a run, one line: the signed-in profile, ToastSeconds, the source switches.
notif_state() {
    local active="" toast=4 sources="" k v
    [ -f "$nt/st/active" ] && read -r active < "$nt/st/active"
    [ -f "$nt/st/toast" ] && read -r toast < "$nt/st/toast"
    [ -f "$nt/st/sources" ] && while read -r k v; do sources="$sources$k=$v;"; done < "$nt/st/sources"
    echo "active=[$active] toast=[$toast] sources=[$sources]"
}
out="$(runnotif)"; rc=$?
expect_contains "notifications: a good service passes" "$out" "ALL CHECKS PASSED"
expect_lacks "notifications: a good service: no FAIL" "$out" "FAIL"
expect_contains "notifications: it signs a profile in when nobody is" "$out" "PASS: signed p1 in for the check"
[ "$rc" = 0 ] && pass "notifications: a good service: exit 0" || fail "notifications: a good service: exit $rc"
expect_lacks "notifications: the exit trap locks again" "$(notif_state)" 'active=[p1]'
expect_contains "notifications: the exit trap puts ToastSeconds back" "$(notif_state)" 'toast=[4]'
expect_contains "notifications: the exit trap puts the sources back" "$(notif_state)" 'sources=[]'
# Every bug at once: none gets in another's way (each case's FAIL line is its own), and a run costs seconds.
# The bugs to switch on are the cases' own names.
bugcases=(
    "inactive|FAIL: ruya-notifications.service is not active"
    "exposure|FAIL: exposure 5.0 is above the baseline"
    "no_added|FAIL: no Added for item"
    "unread_stays|FAIL: MarkRead left item"
    "no_persist|FAIL: item 1 is gone after the restart"
    "id_reuse|is not above 1"
    "shell_silent|FAIL: no 'Notifications1 is not on the bus; notifications are not kept'"
    "no_reread|FAIL: no GetAll from the shell"
    "shell_forbidden|FAIL: a Post from ruya-shell"
    "no_replace|FAIL: the keyed Post did not replace"
    "no_withdraw|FAIL: Withdraw"
    "source_kept|FAIL: a switched-off source"
    "nobody_allowed|FAIL: a Post as nobody was not refused"
    "setting_lost|FAIL: ToastSeconds is '4' after the restart"
)
bugs=""
for c in "${bugcases[@]}"; do bugs="$bugs${bugs:+,}${c%%|*}"; done
out="$(FAKE_BUG="$bugs" runnotif)"; rc=$?
[ "$rc" = 1 ] && pass "notifications, every bug: exit 1" || fail "notifications, every bug: exit $rc"
for c in "${bugcases[@]}"; do
    expect_contains "notifications, bug ${c%%|*}: caught" "$out" "${c#*|}"
done

#@@ section play-json
echo "== vm-play-check.sh: JSON by key (RUY-829) =="
jobs_a='{"type":"aa{sv}","data":[[{"id":{"type":"s","data":"job-1"},"state":{"type":"s","data":"finished"},"status":{"type":"s","data":"bad-signature"}},{"status":{"type":"s","data":""},"state":{"type":"s","data":"running"},"id":{"type":"s","data":"job-2"}}]]}'
got="$(echo "$jobs_a" | pc job job-1)"
[ "$got" = "finished bad-signature" ] && pass "play: a finished job's state and status" || fail "play: job-1 read as '$got'"
got="$(echo "$jobs_a" | pc job job-2)"
[ "$got" = "running " ] && pass "play: keys in another order read the same" || fail "play: job-2 read as '$got'"
got="$(echo "$jobs_a" | pc job job-3)"
[ -z "$got" ] && pass "play: an unknown job reads as nothing" || fail "play: job-3 read as '$got'"
got="$(echo '{"type":"ss","data":["ok","job-7"]}' | pc status)"
[ "$got" = ok ] && pass "play: a call's status" || fail "play: status read as '$got'"
got="$(echo '{"type":"ss","data":["ok","job-7"]}' | pc second)"
[ "$got" = job-7 ] && pass "play: a call's job" || fail "play: job read as '$got'"
srcs='{"type":"aa{sv}","data":[[{"size":{"type":"t","data":5},"path":{"type":"s","data":"/run/media/ruya-shell/A/x.play.zip"},"kind":{"type":"s","data":"zip"}},{"path":{"type":"s","data":"/run/media/ruya-shell/A/Game"}}]]}'
got="$(echo "$srcs" | pc sources | tr -d '\r' | tr '\n' ' ')"
[ "$got" = "/run/media/ruya-shell/A/x.play.zip /run/media/ruya-shell/A/Game " ] && pass "play: ListSources paths by key" || fail "play: sources read as '$got'"
got="$(echo '{"type":"saa{sv}","data":["ok",[{"name":{"type":"s","data":"Hello"},"id":{"type":"s","data":"flatpak:play.com.example.hello"}}]]}' | pc items)"
[ "$got" = flatpak:play.com.example.hello ] && pass "play: Library1 ids by key" || fail "play: items read as '$got'"
# RUY-876: Library1 item ids are flatpak:<id>; the check's greps must match that form.
appid=com.example.hello
echo "$got" | grep -qx "flatpak:play.$appid" && [ "$(grep -c 'grep -qx "flatpak:play.\$appid"' "$here/vm-play-check.sh")" = 2 ] && ! grep -q 'listed" | grep -qx "play\.' "$here/vm-play-check.sh" && pass "vm-play-check.sh matches Library1's flatpak:play.<id> item ids (RUY-876)" || fail "vm-play-check.sh: the Library1 greps do not match flatpak:play.<id>"
# RUY-914: the Inspect assertions read signer_name, developer and signer_key_id by key (absent = empty).
insp='{"type":"sa{sv}","data":["ok",{"developer":{"type":"s","data":"Example Games"},"signer_name":{"type":"s","data":"Example Games"},"signer_key_id":{"type":"s","data":"3f9a41c07be2d6058e21b4a9d0c7f312"}}]}'
got="$(echo "$insp" | pc key signer_name)|$(echo "$insp" | pc key developer)|$(echo "$insp" | pc key signer_key_id)"
[ "$got" = "Example Games|Example Games|3f9a41c07be2d6058e21b4a9d0c7f312" ] && pass "play: Inspect's signer_name, developer and key by key (RUY-914)" || fail "play: Inspect keys read as '$got'"
got="$(echo '{"type":"sa{sv}","data":["ok",{"developer":{"type":"s","data":"Example Games"}}]}' | pc key signer_name)"
[ -z "$got" ] && pass "play: an Inspect record without signer_name reads as nothing (RUY-914)" || fail "play: absent signer_name read as '$got'"
[ "$(grep -c 'parse key signer_name' "$here/vm-play-check.sh")" = 2 ] && pass "vm-play-check.sh asserts Inspect's signer_name, signed and unsigned (RUY-914)" || fail "vm-play-check.sh lacks a signer_name assertion (signed or unsigned)"
# RUY-1038: an Inspect record's art paths (the roles' values, then the screenshots), one per line.
insp='{"type":"sa{sv}","data":["ok",{"art":{"type":"a{ss}","data":{"icon":"/run/ruya-play/inspect/inspect-1/icon-512.webp","hero":"/run/ruya-play/inspect/inspect-1/hero-2160.webp"}},"screenshots":{"type":"as","data":["/run/ruya-play/inspect/inspect-1/screenshot-0-1080.webp"]}}]}'
got="$(echo "$insp" | pc artpaths | tr -d '\r' | tr '\n' ' ')"
[ "$got" = "/run/ruya-play/inspect/inspect-1/icon-512.webp /run/ruya-play/inspect/inspect-1/hero-2160.webp /run/ruya-play/inspect/inspect-1/screenshot-0-1080.webp " ] && pass "play: an Inspect record's art paths (RUY-1038)" || fail "play: art paths read as '$got'"
got="$(echo '{"type":"sa{sv}","data":["ok",{"verdict":{"type":"s","data":"ok"}}]}' | pc artpaths)"
[ -z "$got" ] && pass "play: a record without art has no art paths (RUY-1038)" || fail "play: art paths of a bare record read as '$got'"
# RUY-2009: the ROM a port needs, as Inspect says it before an install.
got="$(echo '{"type":"sa{sv}","data":["ok",{"verdict":{"type":"s","data":"ok"}}]}' | pc romneed)"
[ "$got" = none ] && pass "parse romneed: a package that needs no ROM" || fail "parse romneed without the keys: '$got'"
need='"play_rom_system":{"type":"s","data":"chip8"},"play_rom_system_name":{"type":"s","data":"CHIP-8"},"play_rom_size":{"type":"t","data":246},"play_rom_sha1s":{"type":"as","data":["aa","bb"]}'
got="$(echo '{"type":"sa{sv}","data":["ok",{'"$need"',"play_rom_name":{"type":"s","data":"Test"}}]}' | pc romneed)"
[ "$got" = "chip8 246 aa bb" ] && pass "parse romneed: the system, the size and the dumps in order" || fail "parse romneed: '$got'"
got="$(echo '{"type":"sa{sv}","data":["ok",{'"$need"'}]}' | pc romneed)"
[ "$got" = "a need without the name of its game or its system" ] && pass "parse romneed: a need without its game's name is told" || fail "parse romneed without the name: '$got'"
# RUY-866: an Inspect record's problem codes, one per line (inspect_clean looks for staging.*/helper.*).
insp='{"type":"sa{sv}","data":["ok",{"problems":{"type":"a(sss)","data":[["trust.unsigned","","x"],["staging.io","","Not a directory"]]},"verdict":{"type":"s","data":"needs-developer-mode"}}]}'
got="$(echo "$insp" | pc codes | tr -d '\r' | tr '\n' ' ')"
[ "$got" = "trust.unsigned staging.io " ] && pass "play: an Inspect record's problem codes" || fail "play: codes read as '$got'"
got="$(echo "$insp" | pc key verdict)"
[ "$got" = needs-developer-mode ] && pass "play: an Inspect record's verdict" || fail "play: verdict read as '$got'"
got="$(echo '{"type":"sa{sv}","data":["ok",{"verdict":{"type":"s","data":"ok"}}]}' | pc codes)"
[ -z "$got" ] && pass "play: a record without problems has no codes" || fail "play: codes of a clean record read as '$got'"
# RUY-1001: the one way a check removes a .play app is `removeapp`: Play1.Remove as an admin, then the job's end.
# busctl is a fake Play1: Remove answers $FAKE_REMOVE (default: ok, job-9), ListJobs says job-9 finished with $FAKE_JOB.
rm="$tmp/removeapp"; mkdir -p "$rm"
printf '#!/bin/sh\necho 0\n' > "$rm/id"
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$rm/runuser"
cat > "$rm/busctl" <<'SHIMEOF'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$*" in
    *" Remove "*) if [ -n "$FAKE_REMOVE" ]; then echo "$FAKE_REMOVE"; else echo '{"type":"ss","data":["ok","job-9"]}'; fi ;;
    *" ListJobs"*) echo "{\"type\":\"aa{sv}\",\"data\":[[{\"id\":{\"type\":\"s\",\"data\":\"job-9\"},\"state\":{\"type\":\"s\",\"data\":\"finished\"},\"status\":{\"type\":\"s\",\"data\":\"${FAKE_JOB:-ok}\"}}]]}" ;;
esac
SHIMEOF
chmod +x "$rm/id" "$rm/runuser" "$rm/busctl"
rmrun() { FAKE_LOG="$tmp/removeapp.log" PATH="$rm:$PATH" bash "$here/vm-play-check.sh" removeapp play.com.example.hello 2>&1; }
: > "$tmp/removeapp.log"
out="$(rmrun)"; rc=$?
[ "$rc" = 0 ] && ! echo "$out" | grep -q FAIL && pass "play: removeapp is silent and exit 0 when the Remove job finishes ok" || fail "play: removeapp of a finished job: exit $rc, '$out'"
grep -q 'Remove sa{sv} play.com.example.hello 1 admin_approved b true' "$tmp/removeapp.log" && pass "play: removeapp calls Play1.Remove for the app as an admin" || fail "play: removeapp called '$(cat "$tmp/removeapp.log")'"
grep -q ' ListJobs' "$tmp/removeapp.log" && pass "play: removeapp waits for the job (ListJobs)" || fail "play: removeapp never looked at the job"
out="$(FAKE_JOB=failed rmrun)"; rc=$?
[ "$rc" != 0 ] && expect_contains "play: a Remove job that ends failed is a FAIL line" "$out" "FAIL: Play1.Remove of play.com.example.hello: ok failed" || fail "play: a failed Remove job exited 0"
out="$(FAKE_REMOVE='{"type":"ss","data":["busy",""]}' rmrun)"; rc=$?
[ "$rc" != 0 ] && expect_contains "play: a refused Remove is a FAIL line" "$out" "FAIL: Play1.Remove of play.com.example.hello: busy -" || fail "play: a refused Remove exited 0"
out="$(FAKE_REMOVE='{"type":"ss","data":["unknown-app",""]}' rmrun)"; rc=$?
[ "$rc" = 0 ] && ! echo "$out" | grep -q FAIL && pass "play: removeapp of an app that is not installed is nothing to remove" || fail "play: removeapp of an unknown app: exit $rc, '$out'"
# RUY-1820: an install job still on the way (the check interrupted, or past install_wait) has the app not installed yet:
# Remove would answer unknown-app and the app arrive afterwards. The job is cancelled and waited for first. This fake's job
# runs for $FAKE_POLLS answers of ListJobs (its app "" until the manifest is read), then it is finished; Remove answers
# unknown-app until then. Beside it, always running, the player's own install from a drive. `sleep` moves the clock on.
rml="$tmp/removelate"; mkdir -p "$rml"
cp "$rm/id" "$rm/runuser" "$rml/"
cat > "$rml/busctl" <<'SHIMEOF'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
polls=$(cat "$FAKE_LOG.polls" 2>/dev/null || echo 0)
job() { # <id> <state> <app> <path>
    printf '{"id":{"type":"s","data":"%s"},"kind":{"type":"s","data":"install"},"state":{"type":"s","data":"%s"},"status":{"type":"s","data":"ok"},"app":{"type":"s","data":"%s"},"path":{"type":"s","data":"%s"}}' "$@"
}
case "$*" in
    *" ListJobs"*)
        state=running; [ "$polls" -lt "$FAKE_POLLS" ] || state=finished
        echo $((polls + 1)) > "$FAKE_LOG.polls"
        echo "{\"type\":\"aa{sv}\",\"data\":[[$(job job-7 $state "$FAKE_APP" /var/lib/ruya-play/incoming/vm-play-check.play.zip),$(job job-8 running "" /run/media/ruya-shell/PLAYSTATION/game.play.zip),$(job job-9 finished play.com.example.hello "")]]}" ;;
    *" Cancel s "*) echo '{"type":"s","data":["ok"]}' ;;
    *" Remove "*) if [ "$polls" -gt "$FAKE_POLLS" ]; then echo '{"type":"ss","data":["ok","job-9"]}'; else echo '{"type":"ss","data":["unknown-app",""]}'; fi ;;
esac
SHIMEOF
chmod +x "$rml/busctl"
rmlate() { # <polls the job runs> <the app its record names>
    rm -f "$tmp/removelate.log" "$tmp/removelate.log.polls"
    (
        sleep() { SECONDS=$((SECONDS + 100)); }
        export -f sleep
        FAKE_LOG="$tmp/removelate.log" FAKE_POLLS="$1" FAKE_APP="$2" PATH="$rml:$PATH" bash "$here/vm-play-check.sh" removeapp play.com.example.hello 2>&1
    )
}
for named in play.com.example.hello ""; do
    out="$(rmlate 2 "$named")"; rc=$?
    what="its app '$named'"
    [ "$rc" = 0 ] && ! echo "$out" | grep -q FAIL && pass "play: removeapp of a job that ends late is exit 0 ($what)" || fail "play: removeapp of a late job ($what): exit $rc, '$out'"
    got="$(grep -oE ' (Cancel s job-[0-9]+|Remove sa\{sv\} play[^ ]*|ListJobs)' "$tmp/removelate.log" | sed 's/^ //; s/ sa{sv}//' | tr '\n' ',')"
    [ "$got" = "ListJobs,Cancel s job-7,ListJobs,Cancel s job-7,ListJobs,Remove play.com.example.hello,ListJobs," ] \
        && pass "play: removeapp cancels the job, waits for its end, then removes; the player's install is not touched ($what)" \
        || fail "play: removeapp of a late job ($what) called: $got"
done
out="$(rmlate 1000 play.com.example.hello)"; rc=$?
[ "$rc" != 0 ] && expect_contains "play: a job that never ends is a FAIL line saying the app may stay" "$out" "FAIL: the job job-7 of play.com.example.hello did not end: the app may stay installed" \
    || fail "play: removeapp of a job that never ends exited 0: $out"
grep -q ' Remove ' "$tmp/removelate.log" && fail "play: removeapp removed while the job was still running" || pass "play: removeapp calls no Remove while the job runs"
! grep -v '^ *#' "$here/vm-play-check.sh" | grep -q 'flatpak uninstall' && pass "vm-play-check.sh removes no .play app with flatpak uninstall" || fail "vm-play-check.sh: a flatpak uninstall"
grep -q 'remove_app "play.$appid"' "$here/vm-play-check.sh" && pass "vm-play-check.sh: the cleanup removes the app through remove_app" || fail "vm-play-check.sh: the cleanup does not use remove_app"
! sed -n '/^play_clean() {/,/^}/p' "$here/vm-library-check.sh" | grep -q 'flatpak uninstall' && sed -n '/^play_clean() {/,/^}/p' "$here/vm-library-check.sh" | grep -q 'vm-play-check.sh" removeapp' && pass "vm-library-check.sh play_clean removes the sample through vm-play-check.sh removeapp" || fail "vm-library-check.sh play_clean: not through removeapp"
# RUY-1001: GetRunnerChoice returns status and choice (two strings, `ss`).
cj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" choicejudge "$2" 2>&1; }
# RUY-2145 (ADR-064): InstalledApps as busctl --json=short prints it.
inj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" installedjudge "${@:2}" 2>&1; }
in_app="${fixture_ns}.TestGame"
in_ok='{"type":"sa(ssss)","data":["ok",[["org.ruyaos.RomManager","image","c0","image"],["'"$in_app"'","system","ab12","remote:libtest"]]]}'
expect_contains "vm-library-check.sh installedjudge: the build and the maker" "$(inj "$in_ok" "$in_app" ab12 remote:libtest)" "PASS: InstalledApps has $in_app in ab12 build"
expect_contains "vm-library-check.sh installedjudge: another commit fails" "$(inj "$in_ok" "$in_app" ab13 remote:libtest)" "FAIL: InstalledApps: status ok, $in_app is [['system', 'ab12', 'remote:libtest']]"
expect_contains "vm-library-check.sh installedjudge: another maker fails" "$(inj "$in_ok" "$in_app" ab12 "")" "FAIL: InstalledApps:"
expect_contains "vm-library-check.sh installedjudge: an app that should be gone fails" "$(inj "$in_ok" "$in_app")" "FAIL: InstalledApps:"
expect_contains "vm-library-check.sh installedjudge: an app that is gone" "$(inj "$in_ok" org.example.Gone)" "PASS: InstalledApps has org.example.Gone in no build"
expect_contains "vm-library-check.sh installedjudge: gone from an answer that is not ok fails" "$(inj '{"type":"sa(ssss)","data":["failed",[]]}' org.example.Gone)" "FAIL: InstalledApps: status failed"
expect_contains "vm-library-check.sh installedjudge: an error is no reply" "$(inj 'Call failed: Access denied' org.example.Gone)" "FAIL: InstalledApps: status no reply"
expect_contains "vm-library-check.sh choicejudge: ss \"ok\" \"system\" is the system choice" "$(cj 'ss "ok" "system"' system)" "PASS: the reply is ok with the choice system"
expect_contains "vm-library-check.sh choicejudge: ss \"ok\" \"package\" is the package choice" "$(cj 'ss "ok" "package"' package)" "PASS: the reply is ok with the choice package"
expect_contains "vm-library-check.sh choicejudge: the one-string form is not the reply" "$(cj 's "ok" "system"' system)" "FAIL: the reply is not ok with the choice system"
expect_contains "vm-library-check.sh choicejudge: another choice is refused" "$(cj 'ss "ok" "package"' system)" "FAIL: the reply is not ok with the choice system"
expect_contains "vm-library-check.sh choicejudge: a status that is not ok is refused" "$(cj 'ss "unknown" ""' system)" "FAIL: the reply is not ok with the choice system"
# RUY-1413: PlayWith returns status, app and origin (three strings, `sss`, Library1's underscore statuses).
pwj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" pwjudge "${@:2}" 2>&1; }
expect_contains "vm-library-check.sh pwjudge: the system choice" "$(pwj 'sss "ok" "'"${fixture_ns}"'.TestEmu" "system"' ok ${fixture_ns}.TestEmu system)" "PASS: pw_judge"
expect_contains "vm-library-check.sh pwjudge: no_app with nothing" "$(pwj 'sss "no_app" "" ""' no_app "" "")" "PASS: pw_judge"
expect_contains "vm-library-check.sh pwjudge: another origin fails" "$(pwj 'sss "ok" "'"${fixture_ns}"'.TestEmu" "system_all"' ok ${fixture_ns}.TestEmu system)" "FAIL: pw_judge"
expect_contains "vm-library-check.sh pwjudge: Session1's dashed status is not Library1's" "$(pwj 'sss "no-app" "" ""' no_app "" "")" "FAIL: pw_judge"
expect_contains "vm-library-check.sh pwjudge: another app fails" "$(pwj 'sss "ok" "'"${fixture_ns}"'.TestEmu2" "item_all"' ok ${fixture_ns}.TestEmu item_all)" "FAIL: pw_judge"
# RUY-1413 round 2: the playwith mode's temporary guest is the id of an "ok" CreateGuest reply, nothing otherwise.
gid() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" guestid 2>&1; }
[ "$(gid 'ssu "ok" "p11" 1')" = "p11" ] && pass "vm-library-check.sh guestid: the id of an ok CreateGuest" || fail "vm-library-check.sh guestid ok: '$(gid 'ssu "ok" "p11" 1')'"
[ -z "$(gid 'ssu "not-allowed" "" 0')" ] && pass "vm-library-check.sh guestid: nothing for a refused CreateGuest" || fail "vm-library-check.sh guestid refused: '$(gid 'ssu "not-allowed" "" 0')'"
[ -z "$(gid 'ssu "ok" "../p1" 1')" ] && pass "vm-library-check.sh guestid: nothing for an id that is no profile id" || fail "vm-library-check.sh guestid: a bad id gave '$(gid 'ssu "ok" "../p1" 1')'"
# RUY-1056: the steam mode reads the steam: ids of ListItems (busctl's text), each once and sorted.
sids="$(printf '%s\n' 'saa{sv} "ok" 3 7 "id" s "steam:70" "kind" s "game" 7 "id" s "flatpak:org.x.A" 7 "id" s "steam:220" "launch" s "steam://rungameid/220" "x" s "steam:220"' | bash "$here/vm-library-check.sh" steamids 2>&1 | tr '\n' ' ')"
[ "$sids" = "steam:220 steam:70 " ] && pass "vm-library-check.sh steamids: the two steam: ids, once each" || fail "vm-library-check.sh steamids: '$sids'"
sids="$(printf '%s\n' 'saa{sv} "ok" 1 7 "id" s "flatpak:org.x.A" "launch" s "flatpak:org.x.A"' | bash "$here/vm-library-check.sh" steamids 2>&1)"
[ -z "$sids" ] && pass "vm-library-check.sh steamids: none in a Flatpak-only list" || fail "vm-library-check.sh steamids: '$sids'"
# RUY-137: a game's installations are nested in its record; steamids still reads each id once.
sids="$(printf '%s\n' 'saa{sv} "ok" 1 9 "id" s "steam:220" "installations" aa{sv} 1 5 "id" s "steam:220" "launch" s "steam://rungameid/220"' | bash "$here/vm-library-check.sh" steamids 2>&1 | tr '\n' ' ')"
[ "$sids" = "steam:220 " ] && pass "vm-library-check.sh steamids: a nested installation's id once" || fail "vm-library-check.sh steamids nested: '$sids'"
# RUY-2091: readsjudge reads the statuses a restarted Library1 answers, one a line: reading first, then ok.
rds() { printf '%s\n' "$@" | bash "$here/vm-library-check.sh" readsjudge 2>&1; }
expect_contains "vm-library-check.sh readsjudge: reading, then ok passes" "$(rds reading reading ok)" "PASS"
expect_contains "vm-library-check.sh readsjudge: ok at once fails" "$(rds ok)" "FAIL: ListItems said 'ok'"
expect_contains "vm-library-check.sh readsjudge: reading without an end fails" "$(rds reading reading)" "FAIL: ListItems said 'reading'"
expect_contains "vm-library-check.sh readsjudge: reading that comes back fails" "$(rds reading ok reading ok)" "FAIL: ListItems said 'reading ok reading ok'"
expect_contains "vm-library-check.sh readsjudge: no answer fails" "$(rds "")" "FAIL: ListItems said ''"
rdms() { printf 'ok\nok\n' | bash "$here/vm-library-check.sh" readsjudge "$1" 2>&1; }
expect_contains "vm-library-check.sh readsjudge: ok at once passes when the reader was over in 150 ms" "$(rdms 150)" "PASS"
expect_contains "vm-library-check.sh readsjudge: ok at once fails when the reader took 3 s" "$(rdms 3150)" "FAIL: ListItems said 'ok' and the reader took '3150' ms"
# The reader's drop-in: it is the user's, and nothing of it stays but what was there before.
rdi="$tmp/readerdropin"; mkdir -p "$rdi/run/7/systemd" "$rdi/run/8/systemd/user/run-.service.d"; touch "$rdi/run/8/systemd/user/run-.service.d/own.conf"
sed -n '/^# --- reader drop-in begin/,/^# --- reader drop-in end/p' "$here/vm-library-check.sh" > "$rdi/block.sh"
[ -s "$rdi/block.sh" ] && pass "vm-library-check.sh has the reader drop-in block" || fail "no reader drop-in block in vm-library-check.sh"
rdrun() { # <uid> <after the drop-in is made>
    READER_RUN="$rdi/run" RDI="$rdi" RD_UID="$1" bash -c 'id() { echo "$RD_UID"; }; systemctl() { echo "$*" >> "$RDI/systemctl"; }
        runuser() { echo "$2 $4" >> "$RDI/runuser"; shift 3; "$@"; }
        . "$RDI/block.sh"; reader_slow ruya-p1 0; reader_slow ruya-p1 1; eval "$1"; reader_mend' _ "$2"
}
out="$(rdrun 7 'cat "$READER_RUN/7/systemd/user/run-.service.d/ruya-check.conf"')"
expect_contains "vm-library-check.sh reader drop-in: the reader waits and then fails" "$out" "ExecStartPre=/usr/bin/sh -c 'sleep 3; exit 1'"
[ -d "$rdi/run/7/systemd" ] && [ ! -e "$rdi/run/7/systemd/user" ] && pass "vm-library-check.sh reader drop-in: the folders it made are gone, the one it found stays" || fail "vm-library-check.sh reader drop-in left: $(find "$rdi/run/7")"
[ "$(sort -u "$rdi/runuser" | tr '\n' ' ')" = "ruya-p1 mkdir ruya-p1 tee " ] && pass "vm-library-check.sh reader drop-in: made as the user" || fail "vm-library-check.sh reader drop-in was made by: $(cat "$rdi/runuser")"
rdrun 8 ''
[ "$(ls -A "$rdi/run/8/systemd/user/run-.service.d")" = own.conf ] && pass "vm-library-check.sh reader drop-in: another drop-in stays" || fail "vm-library-check.sh reader drop-in: $(find "$rdi/run/8")"
# RUY-137: installjudge reads ListItems (busctl --json=short): one game of two installations, or two games.
ij_inst() { # <id> <preferred true|false>
    printf '{"id":{"type":"s","data":"%s"},"source":{"type":"s","data":"flatpak"},"launch":{"type":"s","data":"flatpak:%s"},"available":{"type":"b","data":true},"preferred":{"type":"b","data":%s}}' "$1" "${1#flatpak:}" "$2"
}
ij_rec() { # <id> <launch id> <confidence> <installation json>...
    local id="$1" launch="$2" conf="$3"; shift 3
    local IFS=,
    printf '{"id":{"type":"s","data":"%s"},"launch":{"type":"s","data":"%s"},"confidence":{"type":"s","data":"%s"},"installations":{"type":"aa{sv}","data":[%s]}}' "$id" "$launch" "$conf" "$*"
}
ij() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" installjudge "${@:2}" 2>&1; }
A=flatpak:${fixture_ns}.TestGame; B=flatpak:play.org.example.hello_library
linked="$(ij_list "$(ij_rec "$A" "$A" confirmed "$(ij_inst "$B" false)" "$(ij_inst "$A" true)")")"
apart="$(ij_list "$(ij_rec "$A" "$A" single "$(ij_inst "$A" true)")" "$(ij_rec "$B" "$B" single "$(ij_inst "$B" true)")")"
expect_contains "vm-library-check.sh installjudge linked: one game, the Flatpak preferred and launched" "$(ij "$linked" linked "$A" "$B" "$A")" "PASS: install_judge linked"
expect_contains "vm-library-check.sh installjudge linked: another preferred installation fails" "$(ij "$linked" linked "$A" "$B" "$B")" "FAIL: install_judge linked: preferred"
expect_contains "vm-library-check.sh installjudge linked: the game under the other id fails" "$(ij "$linked" linked "$B" "$A" "$A")" "the game is $A, not $B"
wrong_launch="$(ij_list "$(ij_rec "$A" "$B" confirmed "$(ij_inst "$B" false)" "$(ij_inst "$A" true)")")"
expect_contains "vm-library-check.sh installjudge linked: a launch that is not the preferred one's fails" "$(ij "$wrong_launch" linked "$A" "$B" "$A")" "is not the launch of $A"
unsure="$(ij_list "$(ij_rec "$A" "$A" id "$(ij_inst "$B" false)" "$(ij_inst "$A" true)")")"
expect_contains "vm-library-check.sh installjudge linked: confidence id is not the player's link" "$(ij "$unsure" linked "$A" "$B" "$A")" "confidence id"
expect_contains "vm-library-check.sh installjudge linked: two games are not linked" "$(ij "$apart" linked "$A" "$B" "$A")" "0 records hold both"
expect_contains "vm-library-check.sh installjudge apart: two games pass" "$(ij "$apart" apart "$A" "$B")" "PASS: install_judge apart"
expect_contains "vm-library-check.sh installjudge apart: one game fails" "$(ij "$linked" apart "$A" "$B")" "$B is not a game of its own"
expect_contains "vm-library-check.sh installjudge: no reply fails" "$(ij "" apart "$A" "$B")" "no ListItems reply"
# RUY-1879: homejudge reads a GetHome reply (busctl --json=short): the rows in order (a hidden one with "-"), the pins and
# the hidden items.
hj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" homejudge "${@:2}" 2>&1; }
hj_home='{"type":"sa{sv}","data":["ok",{"hidden":{"type":"as","data":["steam:70"]},"rows":{"type":"a(sb)","data":[["added",false],["continue",true],["pinned",false]]},"pinned":{"type":"as","data":["steam:220","steam:70"]}}]}'
expect_contains "vm-library-check.sh homejudge: the rows, pins and hidden items in order" "$(hj "$hj_home" added,-continue,pinned steam:220,steam:70 steam:70)" "PASS: home_judge"
expect_contains "vm-library-check.sh homejudge: another row order fails" "$(hj "$hj_home" -continue,added,pinned steam:220,steam:70 steam:70)" "FAIL: home_judge"
expect_contains "vm-library-check.sh homejudge: a row that is not hidden fails" "$(hj "$hj_home" added,continue,pinned steam:220,steam:70 steam:70)" "FAIL: home_judge"
expect_contains "vm-library-check.sh homejudge: another pin order fails" "$(hj "$hj_home" added,-continue,pinned steam:70,steam:220 steam:70)" "FAIL: home_judge"
expect_contains "vm-library-check.sh homejudge: a missing hidden item fails" "$(hj "$hj_home" added,-continue,pinned steam:220,steam:70 "")" "FAIL: home_judge"
expect_contains "vm-library-check.sh homejudge: a status that is not ok fails" "$(hj '{"type":"sa{sv}","data":["failed",{}]}' "" "" "")" "FAIL: home_judge"
expect_contains "vm-library-check.sh homejudge: no reply fails" "$(hj "" "" "" "")" "no GetHome reply"
# RUY-1879: homesteps runs the setters against a fake Library1 (runuser and busctl on the PATH) that writes the monitor's log
# before it answers; where it sends no signal it writes "withheld", so no wait runs to its deadline (VMT_DEADLINES).
hs="$tmp/homesteps"; mkdir -p "$hs/bin"
printf '#!/usr/bin/env bash\nshift 3; exec "$@"\n' > "$hs/bin/runuser"
printf '#!/usr/bin/env bash\nexec python3 "$HS_DIR/fake.py" "$@"\n' > "$hs/bin/busctl"
chmod +x "$hs/bin/"*
cat > "$hs/fake.py" <<'FAKEEOF'
import json, os, sys
bug, where = os.environ.get("FAKE_BUG", ""), os.environ["HS_DIR"]
args = sys.argv[sys.argv.index("call") + 4:]
method, args = args[0], args[2:]
state = os.path.join(where, "state.json")
home = {"rows": [["continue", False], ["pinned", False], ["added", False]], "pinned": [], "hidden": []}
if os.path.exists(state):
    home = json.load(open(state))
if method == "GetHome":
    kinds = {"rows": "a(sb)", "pinned": "as", "hidden": "as"}
    print(json.dumps({"type": "sa{sv}", "data": ["ok", {k: {"type": kinds[k], "data": v} for k, v in home.items()}]}))
    sys.exit()
before, key, value = json.dumps(home), args[1], args[-1]
rows, pins = home["rows"], home["pinned"]
if method == "PinItem" and key not in pins:
    pins.append(key)
elif method == "UnpinItem" and key in pins:
    pins.remove(key)
elif method == "MovePin" and bug != "stuck":
    pins.remove(key)
    pins.insert(int(value), key)
elif method == "SetItemHidden":
    hide = (value == "true") != (bug == "inverted")
    home["hidden"] = [i for i in home["hidden"] if i != key] + ([key] if hide else [])
elif method == "SetHomeRowHidden":
    next(r for r in rows if r[0] == key)[1] = value == "true"
elif method == "MoveHomeRow":
    row = next(r for r in rows if r[0] == key)
    rows.remove(row)
    rows.insert(int(value), row)
json.dump(home, open(state, "w"))
sent = (json.dumps(home) != before or bug == "chatty") and bug != "silent"
signal = {"type": "signal", "member": "HomeChanged" if sent else "withheld",
          "payload": {"type": "s", "data": ["other" if bug == "stranger" else args[0]]}}
if bug == "stranger":
    signal = [signal, {"type": "signal", "member": "withheld"}]
with open(os.path.join(where, "signals.log"), "a") as log:
    for s in signal if isinstance(signal, list) else [signal]:
        log.write(json.dumps(s, separators=(",", ":")) + "\n")
print('s "ok"')
FAKEEOF
hsrun() { # [bug]
    rm -f "$hs/state.json" "$hs/signals.log"; : > "$hs/signals.log"
    HS_DIR="$hs" FAKE_BUG="${1:-}" VMT_DEADLINES="$vmt_deadlines" PATH="$hs/bin:$PATH" \
        bash "$here/vm-library-check.sh" homesteps steam:70 steam:220 "$hs/signals.log" 2>&1
}
out="$(hsrun)"; rc=$?
expect_lacks "vm-library-check.sh homesteps: a good service: no FAIL" "$out" "FAIL"
expect_contains "vm-library-check.sh homesteps: a good service: the last Home" "$out" "PASS: GetHome: the rows, the pin and the hidden item"
[ "$rc" = 0 ] && pass "vm-library-check.sh homesteps: a good service: exit 0" || fail "vm-library-check.sh homesteps: a good service: exit $rc"
hs_undone="$(HS_DIR="$hs" python3 "$hs/fake.py" call s p i GetHome s x | bash "$here/vm-library-check.sh" homejudge continue,pinned,added "" "" 2>&1)"
expect_contains "vm-library-check.sh homesteps: home_clean undoes everything" "$hs_undone" "PASS: home_judge"
for c in "silent|FAIL: PinItem steam:70: 0 HomeChanged" "stranger|FAIL: PinItem steam:70: 0 HomeChanged" \
    "chatty|FAIL: PinItem steam:70: 2 HomeChanged" "inverted|FAIL: GetHome: the hidden item" "stuck|FAIL: GetHome: the moved pin first"; do
    out="$(hsrun "${c%%|*}")"; rc=$?
    expect_contains "vm-library-check.sh homesteps, bug ${c%%|*}: caught" "$out" "${c#*|}"
    [ "$rc" = 1 ] && pass "vm-library-check.sh homesteps, bug ${c%%|*}: exit 1" || fail "vm-library-check.sh homesteps, bug ${c%%|*}: exit $rc"
done
# RUY-971 (ADR-062): home and runners keep state across a restart of ruya-library for a profile that exists: madeprofile
# makes it and removes it against a fake Profiles1 whose log names each call; the admin signs in only when it is active.
mp="$tmp/madeprofile"; mkdir -p "$mp/bin"
cat > "$mp/bin/busctl" <<'FAKEEOF'
#!/usr/bin/env bash
case "$*" in
*ListProfiles) [ "$FAKE_BUG" = nobody ] && echo 'a(ssssb) 0' || echo 'a(ssssb) 1 "p1" "Check Admin" "#3a5bd9" "admin" true';;
*ActiveProfile) [ "$FAKE_BUG" = active ] && echo 's "p7"' || echo 's "p1"';;
*CreateProfile*) echo "create ${*: -5}" >> "$MP_LOG"; [ "$FAKE_BUG" = refused ] && echo 'ssuu "not-allowed" "" 0 0' || echo 'ssuu "ok" "p7" 0 0';;
*SwitchTo*) echo "switch ${*: -2}" >> "$MP_LOG"; echo 'suu "ok" 0 0';;
*DeleteProfile*) echo "delete ${*: -3}" >> "$MP_LOG"; [ "$FAKE_BUG" = stays ] && echo 'suu "failed" 0 0' || echo 'suu "ok" 0 0';;
*GetHome*) echo '{"type":"sa{sv}","data":["ok",{"hidden":{"type":"as","data":[]},"rows":{"type":"a(sb)","data":[["continue",false],["pinned",false],["added",false]]},"pinned":{"type":"as","data":[]}}]}';;
esac
FAKEEOF
printf '#!/usr/bin/env bash\nshift 3; exec "$@"\n' > "$mp/bin/runuser"
printf '#!/usr/bin/env bash\nexit 0\n' > "$mp/bin/systemctl"
printf '#!/usr/bin/env bash\nexit 1\n' | tee "$mp/bin/gpg" > "$mp/bin/flatpak"
chmod +x "$mp/bin/"*
mprun() { # [bug [mode]]
    : > "$mp/log"
    MP_LOG="$mp/log" FAKE_BUG="${1:-}" PATH="$mp/bin:$PATH" bash "$here/vm-library-check.sh" "${2:-madeprofile}" 2>&1
}
out="$(mprun)"; rc=$?
[ "$rc" = 0 ] && pass "vm-library-check.sh madeprofile: exit 0" || fail "vm-library-check.sh madeprofile: exit $rc: $out"
[ "$(cat "$mp/log")" = "create p1 1234 Check Profile standard 
delete p1 1234 p7" ] && pass "vm-library-check.sh madeprofile: made, then removed, nobody signed in" || fail "vm-library-check.sh madeprofile: calls: $(cat "$mp/log")"
mprun active >/dev/null
grep -q '^switch p1' "$mp/log" && pass "vm-library-check.sh madeprofile: the admin signs in when the made profile is active" || fail "vm-library-check.sh madeprofile, active: $(cat "$mp/log")"
for c in "nobody|FAIL: a profile is needed" "refused|FAIL: CreateProfile Check Profile" "stays|FAIL: DeleteProfile p7"; do
    out="$(mprun "${c%%|*}")"; rc=$?
    expect_contains "vm-library-check.sh madeprofile, ${c%%|*}: caught" "$out" "${c#*|}"
    [ "$rc" = 1 ] && pass "vm-library-check.sh madeprofile, ${c%%|*}: exit 1" || fail "vm-library-check.sh madeprofile, ${c%%|*}: exit $rc"
done
# home stops half way (gpg fails, so there is no test repository): the exit trap removes the profile it made.
out="$(mprun "" home)"; rc=$?
[ "$rc" = 1 ] && expect_contains "vm-library-check.sh home, stopped half way: it says why" "$out" "FAIL: cannot build the test repository" || fail "vm-library-check.sh home, stopped half way: exit $rc: $out"
[ "$(cat "$mp/log")" = "create p1 1234 Check Home standard 
delete p1 1234 p7" ] && pass "vm-library-check.sh home, stopped half way: the made profile is removed" || fail "vm-library-check.sh home, stopped half way: calls: $(cat "$mp/log")"
for c in home runners; do
    body="$(sed -n "/^${c}_check() {/,/^}/p" "$here/vm-library-check.sh")"
    made="$(echo "$body" | grep -n '="$made_profile"' | cut -d: -f1 | head -1)"; again="$(echo "$body" | grep -n 'systemctl restart ruya-library' | cut -d: -f1 | head -1)"
    [ -n "$made" ] && [ -n "$again" ] && [ "$made" -lt "$again" ] && pass "vm-library-check.sh $c: what a restart must keep is a real profile's" \
        || fail "vm-library-check.sh $c: state across a restart for an id the check did not make"
done
# RUY-1454: imagejudge reads ListItems (busctl --json=short): an app in the image's installation and in --system is
# ONE record of one installation; the image-only app is one record; a repeated record, a second installation or
# another source fails.
im_rec() { # <flatpak id> <source> <installations: 1 or 2>
    local id="flatpak:$1" insts; insts="$(ij_inst "$id" true)"
    [ "$3" = 2 ] && insts="$insts,$(ij_inst "$id" false)"
    printf '{"id":{"type":"s","data":"%s"},"source":{"type":"s","data":"%s"},"installations":{"type":"aa{sv}","data":[%s]}}' "$id" "$2" "$insts"
}
imj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" imagejudge "${@:2}" 2>&1; }
imok="$(ij_list "$(im_rec ${fixture_ns}.TestGame flatpak 1)" "$(im_rec ${fixture_ns}.TestNotes flatpak 1)")"
expect_contains "vm-library-check.sh imagejudge: each id once passes" "$(imj "$imok" ${fixture_ns}.TestGame ${fixture_ns}.TestNotes)" "PASS: image_judge: each of ${fixture_ns}.TestGame ${fixture_ns}.TestNotes is listed once"
expect_contains "vm-library-check.sh imagejudge: an id listed twice (once per installation) fails" "$(imj "$(ij_list "$(im_rec ${fixture_ns}.TestGame flatpak 1)" "$(im_rec ${fixture_ns}.TestGame flatpak 1)")" ${fixture_ns}.TestGame)" "2 records hold flatpak:${fixture_ns}.TestGame"
expect_contains "vm-library-check.sh imagejudge: an id with two installations fails" "$(imj "$(ij_list "$(im_rec ${fixture_ns}.TestGame flatpak 2)")" ${fixture_ns}.TestGame)" "holds 2 installations, want 1"
expect_contains "vm-library-check.sh imagejudge: a missing id fails" "$(imj "$(ij_list "$(im_rec ${fixture_ns}.TestGame flatpak 1)")" ${fixture_ns}.TestGame ${fixture_ns}.TestNotes)" "0 records hold flatpak:${fixture_ns}.TestNotes"
expect_contains "vm-library-check.sh imagejudge: another source fails" "$(imj "$(ij_list "$(im_rec ${fixture_ns}.TestGame steam 1)")" ${fixture_ns}.TestGame)" "has the source steam"
expect_contains "vm-library-check.sh imagejudge: no reply fails" "$(imj "" ${fixture_ns}.TestGame)" "no ListItems reply"
expect_contains "vm-library-check.sh imagejudge: no id to judge fails (nothing vacuous)" "$(imj "$imok")" "no app id to judge"
# RUY-458: iconjudge reads ListItems too: the icon's path is a checked picture's, folder and file have the modes the shell
# reads them by, it is a WebP, and neither nobody nor the profile user reads it.
ic="$tmp/libicon"; mkdir -p "$ic/bin" "$ic/art"
ic_file="$ic/art/flatpak-$(printf 'a%.0s' $(seq 64)).webp"
printf 'RIFF\x04\0\0\0WEBP' > "$ic_file"
printf '#!/usr/bin/env bash\necho "ruya-p1:x:1001:1001::/home/p1:/bin/sh"\n' > "$ic/bin/getent"
cat > "$ic/bin/stat" <<'FAKEEOF'
#!/usr/bin/env bash
case "${*: -1}" in
*.webp) [ "$FAKE_BUG" = file_open ] && echo "644 ruya-library ruya-shell" || echo "640 ruya-library ruya-shell";;
*) [ "$FAKE_BUG" = folder_group ] && echo "2750 ruya-library ruya-library" || echo "2750 ruya-library ruya-shell";;
esac
FAKEEOF
cat > "$ic/bin/runuser" <<'FAKEEOF'
#!/usr/bin/env bash
user="$2"; shift 3
case "$user:$FAKE_BUG" in ruya-shell:shell_blind) exit 1;; ruya-shell:*|nobody:nobody_reads|ruya-p1:player_reads) exec "$@";; *) exit 1;; esac
FAKEEOF
chmod +x "$ic/bin/"*
icj() { # <path> [bug]
    printf '{"type":"saa{sv}","data":["ok",[{"id":{"type":"s","data":"flatpak:%s.TestGame"},"art":{"type":"a{ss}","data":{%s}}}]]}' \
        "$fixture_ns" "${1:+\"icon\":\"$1\"}" \
        | LIBRARY_ART_DIR="$ic/art" FAKE_BUG="${2:-}" PATH="$ic/bin:$PATH" bash "$here/vm-library-check.sh" iconjudge "${fixture_ns}.TestGame" 2>&1
}
out="$(icj "$ic_file")"
expect_lacks "vm-library-check.sh iconjudge: a good icon: no FAIL" "$out" "FAIL"
for want in "is a checked picture's path" "the icon is 640 ruya-library ruya-shell" "ruya-shell reads it, a WebP" "nobody cannot read the icon" "ruya-p1 cannot read the icon"; do
    expect_contains "vm-library-check.sh iconjudge: a good icon: $want" "$out" "$want"
done
expect_contains "vm-library-check.sh iconjudge: no icon fails" "$(icj "")" "FAIL: art.icon of ${fixture_ns}.TestGame is ''"
expect_contains "vm-library-check.sh iconjudge: the raw export fails" "$(icj /var/lib/flatpak/exports/x.png)" "FAIL: art.icon of"
for c in "file_open|FAIL: the icon is '644" "folder_group|FAIL: $ic/art is '2750 ruya-library ruya-library'" "shell_blind|FAIL: ruya-shell reads no WebP" \
    "nobody_reads|FAIL: nobody can read" "player_reads|FAIL: ruya-p1 can read"; do
    expect_contains "vm-library-check.sh iconjudge, ${c%%|*}: caught" "$(icj "$ic_file" "${c%%|*}")" "${c#*|}"
done
printf 'PNG' > "$ic_file"
expect_contains "vm-library-check.sh iconjudge: a file that is no WebP fails" "$(icj "$ic_file")" "FAIL: ruya-shell reads no WebP"
# RUY-2119: iconfolder: without the picture folder the library runs, lists the app without an icon and says so; then the
# folder is made again, also when a step failed.
cat > "$ic/bin/systemctl" <<'FAKEEOF'
#!/usr/bin/env bash
echo "$*" >> "$IC/log"
[ "$FAKE_BUG" = refused ] && [ ! -d "$LIBRARY_ART_DIR" ] && exit 1
exit 0
FAKEEOF
cat > "$ic/bin/systemd-tmpfiles" <<'FAKEEOF'
#!/usr/bin/env bash
[ "$*" = "--create --prefix=$LIBRARY_ART_DIR" ] && mkdir "$LIBRARY_ART_DIR"
FAKEEOF
cat > "$ic/bin/journalctl" <<'FAKEEOF'
#!/usr/bin/env bash
[ "$FAKE_BUG" = silent ] || echo "ruya-library: no icons, $LIBRARY_ART_DIR does not open: No such file or directory (os error 2)"
FAKEEOF
cat > "$ic/bin/busctl" <<'FAKEEOF'
#!/usr/bin/env bash
icon="\"icon\":\"$LIBRARY_ART_DIR/x.webp\""; id="flatpak:$IC_APP"
[ -d "$LIBRARY_ART_DIR" ] || [ "$FAKE_BUG" = stale ] || icon=""
[ -d "$LIBRARY_ART_DIR" ] && [ "$FAKE_BUG" = lost ] && icon=""
[ "$FAKE_BUG" = unlisted ] && id="flatpak:x"
printf '{"type":"saa{sv}","data":["ok",[{"id":{"type":"s","data":"%s"},"art":{"type":"a{ss}","data":{%s}}}]]}\n' "$id" "$icon"
FAKEEOF
chmod +x "$ic/bin/"*
icf() ( # [bug]; the check's waits run on a clock of their own: a sleep is over at once and took two minutes
    sleep() { SECONDS=$((SECONDS + 120)); }; export -f sleep
    mkdir -p "$ic/art"
    IC="$ic" IC_APP="${fixture_ns}.TestNotes" LIBRARY_ART_DIR="$ic/art" FAKE_BUG="${1:-}" PATH="$ic/bin:$PATH" \
        bash "$here/vm-library-check.sh" iconfolder "${fixture_ns}.TestNotes" 2>&1
)
out="$(icf)"
expect_lacks "vm-library-check.sh iconfolder: a good library: no FAIL" "$out" "FAIL"
expect_contains "vm-library-check.sh iconfolder: a good library: the icon is back" "$out" "PASS: with the folder the icon is back"
for c in "refused|FAIL: ruya-library does not start without" "silent|FAIL: no line about the missing" "unlisted|TestNotes is not listed without" \
    "stale|TestNotes has the icon" "lost|FAIL: no icon after"; do
    expect_contains "vm-library-check.sh iconfolder, ${c%%|*}: caught" "$(icf "${c%%|*}")" "${c#*|}"
    [ -d "$ic/art" ] && pass "vm-library-check.sh iconfolder, ${c%%|*}: the folder is there again" || fail "vm-library-check.sh iconfolder, ${c%%|*}: the folder is gone"
done
# RUY-1855: `<id>=<title>` also judges the title the shell's Apps section shows (the real image's first-party app).
im_titled() { # <flatpak id> <title>
    local id="flatpak:$1"
    printf '{"id":{"type":"s","data":"%s"},"title":{"type":"s","data":"%s"},"source":{"type":"s","data":"flatpak"},"installations":{"type":"aa{sv}","data":[%s]}}' "$id" "$2" "$(ij_inst "$id" true)"
}
expect_contains "vm-library-check.sh imagejudge: the first-party app with its title passes" "$(imj "$(ij_list "$(im_titled org.ruyaos.RomManager 'ROM Manager')")" 'org.ruyaos.RomManager=ROM Manager')" "PASS: image_judge: each of org.ruyaos.RomManager=ROM Manager is listed once"
expect_contains "vm-library-check.sh imagejudge: another title fails" "$(imj "$(ij_list "$(im_titled org.ruyaos.RomManager 'RomManager')")" 'org.ruyaos.RomManager=ROM Manager')" "is titled 'RomManager', want 'ROM Manager'"
expect_contains "vm-library-check.sh imagejudge: the first-party app missing from ListItems fails" "$(imj "$imok" 'org.ruyaos.RomManager=ROM Manager')" "0 records hold flatpak:org.ruyaos.RomManager"
# The firstparty mode is in the queue, and the link it expects is the one tmpfiles makes (one source: the repo's two files).
fp_target="$(sed -n 's/^first_party_target=//p' "$here/vm-library-check.sh")"
grep -qF "L+ /etc/flatpak/installations.d/ruyaos.conf - - - - $fp_target" "$here/../image/rootfs/usr/lib/tmpfiles.d/ruyaos.conf" && [ -f "$here/../image/rootfs$fp_target" ] \
    && pass "vm-library-check.sh firstparty: its link target is the one tmpfiles.d makes, and the file is in the image" || fail "vm-library-check.sh firstparty: '$fp_target' is not the target of the tmpfiles.d link"
# RUY-1855 review: the repair is `systemd-tmpfiles --create` of the one file, never a restart of the boot unit (it would run the --remove --boot lines on a live system).
grep -q '^    systemd-tmpfiles --create /usr/lib/tmpfiles.d/ruyaos.conf$' "$here/vm-library-check.sh" && ! grep -q '^[^#]*systemctl restart systemd-tmpfiles' "$here/vm-library-check.sh" \
    && pass "vm-library-check.sh firstparty: the repair is systemd-tmpfiles --create of ruyaos.conf, no restart of the boot unit" || fail "vm-library-check.sh firstparty: the repair is not systemd-tmpfiles --create of ruyaos.conf"
grep -q '"vm-library-check.sh firstparty"' "$here/vm-queue.ps1" && pass "vm-queue.ps1 runs vm-library-check.sh firstparty" || fail "vm-queue.ps1 does not run vm-library-check.sh firstparty"
# The steam mode's unit properties are the reader's (spawner::PROFILE_SCAN_PROPERTIES), in order.
code_props="$(sed -n '/^pub const PROFILE_SCAN_PROPERTIES/,/^];/p' "$here/../services/ruya-session/src/spawner.rs" | grep -o '"[^"]*"' | tr -d '"' | tr '\n' ' ')"
check_props="$(sed -n 's/^scan_properties="\(.*\)"$/\1/p' "$here/vm-library-check.sh") "
[ -n "$code_props" ] && [ "$code_props" = "$check_props" ] && pass "vm-library-check.sh steam: the reader's properties, as ruya-session runs it" || fail "vm-library-check.sh scan_properties '$check_props' are not spawner.rs's '$code_props'"
code_rt="$(sed -n 's/^pub const PROFILE_SCAN_RUNTIME_SECS: u32 = \([0-9]*\);$/\1/p' "$here/../services/ruya-session/src/spawner.rs")"
check_rt="$(sed -n 's/^scan_runtime=\([0-9]*\)$/\1/p' "$here/vm-library-check.sh")"
[ -n "$code_rt" ] && [ "$code_rt" = "$check_rt" ] && pass "vm-library-check.sh steam: the reader's RuntimeMaxSec, as ruya-session runs it" || fail "vm-library-check.sh scan_runtime '$check_rt' is not spawner.rs's '$code_rt'"
# RUY-1102: the steam mode's sandbox probe, judged (scanjudge) as the Dell printed it under the reader's
# properties; a writable home or /run/user, a socket that opens or is only refused, or no python fails.
sj() { printf '%s\n' "$@" | bash "$here/vm-library-check.sh" scanjudge 2>&1; }
sj_good=("write home: read-only" "write runuser: read-only" "read home: ok" "python: rc0" "socket AF_UNIX: rc159" "socket AF_INET: rc159" "socket AF_INET6: rc159" "socket AF_NETLINK: rc159")
expect_contains "vm-library-check.sh scanjudge: the sandbox the Dell measured passes" "$(sj "${sj_good[@]}")" "ALL CHECKS PASSED"
expect_contains "vm-library-check.sh scanjudge: a writable home fails" "$(sj "write home: written" "${sj_good[@]:1}")" "FAIL: a write to the home as the reader's unit"
expect_contains "vm-library-check.sh scanjudge: a writable /run/user fails" "$(sj "${sj_good[0]}" "write runuser: written" "${sj_good[@]:2}")" "FAIL: a write to the runuser as the reader's unit"
expect_contains "vm-library-check.sh scanjudge: an unreadable home fails" "$(sj "${sj_good[@]:0:2}" "read home: failed" "${sj_good[@]:3}")" "FAIL: the reader's unit cannot read the home"
expect_contains "vm-library-check.sh scanjudge: an AF_INET6 socket that opens fails" "$(sj "${sj_good[@]:0:6}" "socket AF_INET6: rc0" "${sj_good[7]}")" "FAIL: socket(AF_INET6) in the reader's unit: socket AF_INET6: rc0"
expect_contains "vm-library-check.sh scanjudge: a socket only refused (not the filter's kill) fails" "$(sj "${sj_good[@]:0:4}" "socket AF_UNIX: rc1" "${sj_good[@]:5}")" "FAIL: socket(AF_UNIX)"
expect_contains "vm-library-check.sh scanjudge: no python3 fails" "$(sj "${sj_good[@]:0:3}" "python: rc127" "${sj_good[@]:4}")" "FAIL: python3 does not run"
expect_contains "vm-library-check.sh scanjudge: an empty probe fails" "$(sj "")" "SOME CHECKS FAILED"
grep -q 'no-gpg-verify' "$here/vm-play-check.sh" && fail "vm-play-check.sh mentions --no-gpg-verify" || pass "vm-play-check.sh never turns signature checks off"
# RUY-900: the metadata generation in installed.json, read and set as the service writes the file.
gj="$tmp/installed.json"
printf '{\n  "format": 1,\n  "installed": [\n    {\n      "id": "com.example.old",\n      "build": 3\n    },\n    {\n      "id": "com.example.new",\n      "build": 1,\n      "generation": 1\n    }\n  ]\n}\n' > "$gj"
gen() { bash "$here/vm-play-check.sh" generation "$@"; }
[ "$(gen "$gj" com.example.old)" = 0 ] && pass "play: an entry without a generation reads 0" || fail "play: an entry without a generation reads '$(gen "$gj" com.example.old)'"
[ "$(gen "$gj" COM.Example.New)" = 1 ] && pass "play: a generation is read by the id in any case" || fail "play: the generation of com.example.new reads '$(gen "$gj" COM.Example.New)'"
[ "$(gen "$gj" com.example.none)" = none ] && pass "play: an id without an entry is none" || fail "play: an id without an entry reads '$(gen "$gj" com.example.none)'"
gen "$gj" com.example.new 0 >/dev/null
[ "$(gen "$gj" com.example.new)" = 0 ] && [ "$(gen "$gj" com.example.old)" = 0 ] && grep -q '"build": 3' "$gj" && pass "play: setting a generation keeps the other entries" || fail "play: setting a generation: $(cat "$gj")"
# RUY-1265: the newest finished job of a kind in state/jobs, which the running mode reads after each guarded job.
jl="$tmp/jobs"
printf '%s\n' '{"format":1,"counter":4}' \
    '{"job":"job-1","kind":"install","state":"finished","status":"ok","error":""}' \
    '{"job":"job-2","kind":"remove","state":"finished","status":"app-running","error":"app.running"}' \
    '{"job":"job-3","kind":"install","state":"finished","status":"app-running","error":"app.running"}' \
    '{"job":"job-4","kind":"install","state":"running","status":"","error":""}' > "$jl"
lj() { bash "$here/vm-play-check.sh" lastjob "$@" | tr -d '\r'; }
[ "$(lj "$jl" install)" = "app-running app.running" ] && pass "play: lastjob reads the newest finished job of the kind, not a running one" || fail "play: lastjob install reads '$(lj "$jl" install)'"
[ "$(lj "$jl" remove)" = "app-running app.running" ] && pass "play: lastjob reads each kind apart" || fail "play: lastjob remove reads '$(lj "$jl" remove)'"
printf '%s\n' '{"format":1,"counter":1}' '{"job":"job-1","kind":"rollback","state":"finished","status":"ok","error":""}' > "$jl"
[ "$(lj "$jl" rollback)" = "ok -" ] && pass "play: lastjob writes - for an empty error" || fail "play: lastjob rollback reads '$(lj "$jl" rollback)'"
[ "$(lj "$jl" verify)" = none ] && pass "play: lastjob of a kind without a job is none" || fail "play: lastjob verify reads '$(lj "$jl" verify)'"
# RUY-1330: the job table's header is the one ruya_jobs::table writes, and the VM checks its mode.
grep -qF 'format!("{{\"format\":{format},\"counter\":{counter}}}\n")' "$here/../services/ruya-jobs/src/table.rs" \
    && pass "play: the job table header the checks write is the table module's" || fail "play: ruya_jobs::table writes another header than {\"format\":N,\"counter\":N}"
grep -q 'jmode="$(stat -c %a "$state/state/jobs")"' "$here/vm-play-check.sh" && grep -q '\[ "$jmode" = 600 \]' "$here/vm-play-check.sh" \
    && pass "play: vm-play-check checks the job table is 0600" || fail "play: vm-play-check does not check the job table's mode"
# The words the running mode waits for are the service's own.
grep -q 'JobStatus::AppRunning => "app-running"' "$here/../services/ruya-play/src/core/status.rs" \
    && grep -q 'pub const APP_RUNNING: &str = "app.running";' "$here/../services/ruya-play/src/core/codes.rs" \
    && grep -q '"app-running app.running"' "$here/vm-play-check.sh" \
    && pass "play: the running mode waits for the service's own status and code" || fail "play: vm-play-check.sh and ruya-play disagree on app-running / app.running"
# The log lines the recommit check waits for are the service's own.
main_rs="$here/../services/ruya-play/src/main.rs"
grep -q 'eprintln!("ruya-play: recommitted play.{id}")' "$main_rs" && grep -q 'wait_play_log "$t" "^ruya-play: recommitted play.$id\\$" 120' "$here/vm-play-check.sh" && pass "play: the recommit check waits for the service's own log line" || fail "play: vm-play-check.sh and main.rs disagree on the recommit log line"
# RUY-1286: the line the running mode waits for when the re-commit is skipped is the service's own.
grep -q '"ruya-play: play.{id} not recommitted: it is running ({instance}); it stays as it is until the next start"' "$main_rs" && grep -q 'wait_play_log "$t" "^ruya-play: play.$appid not recommitted: it is running" 120' "$here/vm-play-check.sh" && pass "play: the running mode waits for the service's own skipped re-commit line" || fail "play: vm-play-check.sh and main.rs disagree on the skipped re-commit log line"
# RUY-1286: the start-up re-commit asks Session1, so the unit starts after it, ordering only (a failed
# ruya-session must not keep the importer from starting).
play_unit="$here/../image/rootfs/usr/lib/systemd/system/ruya-play.service"
grep -q '^After=ruya-session.service$' "$play_unit" && ! grep -qE '^(Wants|Requires|BindsTo|PartOf)=.*ruya-session' "$play_unit" && pass "play: ruya-play.service starts after ruya-session.service, ordering only (RUY-1286)" || fail "play: ruya-play.service lacks After=ruya-session.service, or requires it"
# wait_play_log polls the journal for a pattern and gives up after the seconds it was given.
wp="$tmp/wait-play-log"; mkdir -p "$wp"
printf '#!/bin/sh\nprintf "%%s\\n" "ruya-play: serving org.ruyaos.Play1" "ruya-play: play.com.x not recommitted: it is running (i)"\n' > "$wp/journalctl"; chmod +x "$wp/journalctl"
wpl() { PATH="$wp:$PATH" bash -c "$(sed -n '/^wait_play_log() {/,/^}/p' "$here/vm-play-check.sh"); wait_play_log \"\$@\"; echo rc=\$?" _ "$@"; }
[ "$(wpl t '^ruya-play: play.com.x not recommitted: it is running' 3)" = "rc=0" ] && pass "play: wait_play_log finds a line of the journal" || fail "play: wait_play_log did not find the line"
[ "$(wpl t '^ruya-play: recommitted play.com.x$' 1)" = "rc=1" ] && pass "play: wait_play_log gives up when the line never comes" || fail "play: wait_play_log did not give up"
# RUY-1373: the check drives' mount points. A root `mkdir -p` that makes /run/media/ruya-shell leaves it 0755 and udisks keeps
# it, so the storage check's scan fails: the run removes the parent when it made it, and only then.
md="$tmp/media-dirs"; mkdir -p "$md/shims"
printf '#!/bin/sh\nexit 0\n' > "$md/shims/umount"; chmod +x "$md/shims/umount"
mdrun() { # mdrun <parent exists: 0|1> [leftover file in a drive's mount point]: prints "parent=<present|gone> usb=<present|gone>"
    rm -rf "$md/run" "$md/work"; [ "$1" = 1 ] && mkdir -p "$md/run/media/ruya-shell"
    PATH="$md/shims:$PATH" bash -c "work='$md/work'; usb='$md/run/media/ruya-shell/PLAYCHECK'; loose='$md/run/media/ruya-shell/PLAYLOOSE'
        $(sed -n '/^made_media=/p; /^make_media_dirs() {/,/^}/p; /^drop_media_dirs() {/,/^}/p' "$here/vm-play-check.sh")
        make_media_dirs; [ -n '${2:-}' ] && touch \"\$usb/left-over\"; drop_media_dirs
        [ -d '$md/run/media/ruya-shell' ] && echo -n parent=present || echo -n parent=gone; [ -d \"\$usb\" ] && echo ' usb=present' || echo ' usb=gone'"
}
[ "$(mdrun 0)" = "parent=gone usb=gone" ] && pass "play: the run removes /run/media/ruya-shell when it made it (udisks makes it 0750 with an ACL)" || fail "play: the run left the 0755 mount-point parent behind: $(mdrun 0)"
[ "$(mdrun 1)" = "parent=present usb=gone" ] && pass "play: the run keeps a /run/media/ruya-shell that was there before it" || fail "play: the run removed a mount-point parent it did not make: $(mdrun 1)"
[ "$(mdrun 0 left)" = "parent=present usb=present" ] && pass "play: a mount point that is not empty (still mounted) stays, with its parent" || fail "play: the run removed a non-empty mount point or its parent: $(mdrun 0 left)"
# RUY-1373: launch-windows prints the virtual pads and inputd's journal when no winebus process held one.
pd="$tmp/pad-diag"; mkdir -p "$pd/shims" "$pd/sys/event3/device" "$pd/sys/event4/device"
echo ruya-input/pad0 > "$pd/sys/event3/device/phys"; echo "Ruya Virtual Pad" > "$pd/sys/event3/device/name"; echo usb-0000:00:14.0-1/input0 > "$pd/sys/event4/device/phys"
printf '#!/bin/sh\necho "getfacl $*"\n' > "$pd/shims/getfacl"; printf '#!/bin/sh\necho "journalctl $*"\n' > "$pd/shims/journalctl"; chmod +x "$pd/shims/getfacl" "$pd/shims/journalctl"
pdrun() { PATH="$pd/shims:$PATH" bash -c "$(sed -n '/^sysinput=/p; /^pad_diagnostics() {/,/^}/p' "$here/vm-play-check.sh"); sysinput='$1'; pad_diagnostics '2026-11-29 10:00:00'" 2>&1; }
got="$(pdrun "$pd/sys")"
echo "$got" | grep -q '^event3: phys ruya-input/pad0 name Ruya Virtual Pad$' && echo "$got" | grep -q '^getfacl -p /dev/input/event3$' && ! echo "$got" | grep -q 'event4' \
    && pass "play: pad_diagnostics lists the virtual pad's node with its ACL, not a physical one" || fail "play: pad_diagnostics printed: $got"
echo "$got" | grep -q '^journalctl -u ruya-inputd --since 2026-11-29 10:00:00 --no-pager$' && pass "play: pad_diagnostics prints ruya-inputd's journal since the launch" || fail "play: pad_diagnostics lacks the journal: $got"
pdrun "$pd/none" | grep -q '^no ruya-input/pad\* node$' && pass "play: pad_diagnostics says so when no virtual pad exists" || fail "play: pad_diagnostics is silent without a virtual pad"
grep -q 'pad_diagnostics "\$lsince"' "$here/vm-play-check.sh" && pass "play: launch-windows calls pad_diagnostics when no winebus process held a virtual pad" || fail "play: launch-windows never calls pad_diagnostics"
grep -q 'eprintln!("ruya-play: serving {BUS_NAME}")' "$main_rs" && grep -q 'eprintln!("ruya-play: reconcile: {a:?}")' "$main_rs" && grep -q 'Recommit { id: \\"$id\\" }' "$here/vm-play-check.sh" && pass "play: the second start's check reads the reconcile's own log lines" || fail "play: vm-play-check.sh and main.rs disagree on the reconcile log lines"
grep -q 'trap cleanup EXIT' "$here/vm-play-check.sh" && pass "vm-play-check.sh cleans up on exit" || fail "vm-play-check.sh: no EXIT trap"
grep -q 'mount -o loop,nosuid,nodev,noexec' "$here/vm-play-check.sh" && pass "vm-play-check.sh mounts its drive as ruya-devices does" || fail "vm-play-check.sh: the check drive is not mounted nosuid,nodev,noexec"
# RUY-839: the probe is the product's own way (files the manager opens), and the script's old slips.
grep -v '^ *#' "$here/vm-play-check.sh" | grep -q -- '--pipe' && fail "vm-play-check.sh uses --pipe (SELinux wedges PID 1's bus)" || pass "vm-play-check.sh never uses systemd-run --pipe"
grep -q 'StandardOutput=file:\$pout' "$here/vm-play-check.sh" && pass "vm-play-check.sh: the probe's output is a file the manager opens" || fail "vm-play-check.sh: the probe has no StandardOutput=file:"
grep -q '/var/tmp/x' "$here/vm-play-check.sh" && fail "vm-play-check.sh probes /var/tmp/x (PrivateTmp makes it succeed)" || pass "vm-play-check.sh: no /var/tmp/x write probe"
grep -q 'chmod +x "\$pack"' "$here/vm-play-check.sh" && pass "vm-play-check.sh makes ruya-pack executable" || fail "vm-play-check.sh: ruya-pack keeps the mode scp gave it"
# RUY-834: the verify mode installs the sample, damages one deployed file and expects the job to say so.
grep -q 'if \[ "\$mode" = verify \]' "$here/vm-play-check.sh" && pass "vm-play-check.sh has a verify mode" || fail "vm-play-check.sh: no verify mode"
grep -q 'call Verify s' "$here/vm-play-check.sh" && pass "vm-play-check.sh calls Play1.Verify" || fail "vm-play-check.sh never calls Verify"
# RUY-816: the remove mode calls Play1.Remove with and without admin_approved, waits for the job and expects the
# records and the deployment gone; its busctl call has the contract's signature (s, a{sv}).
grep -q 'if \[ "\$mode" = remove \]' "$here/vm-play-check.sh" && pass "vm-play-check.sh has a remove mode" || fail "vm-play-check.sh: no remove mode"
grep -c "call Remove 'sa{sv}'" "$here/vm-play-check.sh" | grep -qx 3 && grep -A4 'name="Remove"' "$here/../api/dbus/org.ruyaos.Play1.xml" | grep -q 'name="options" type="a{sv}"' && pass "vm-play-check.sh calls Play1.Remove as (s, a{sv}), the signature of Play1.xml" || fail "vm-play-check.sh: its Remove calls do not match Play1.xml"
grep -q '"remove", "removing", "ok"' "$here/vm-play-check.sh" && pass "vm-play-check.sh expects kind remove, phase removing in the job table" || fail "vm-play-check.sh: the remove job is not checked in state/jobs"
# RUY-1245: the rollback mode calls Play1 as the XML declares and looks for the refs the commit makes.
grep -q 'if \[ "\$mode" = rollback \]' "$here/vm-play-check.sh" && pass "vm-play-check.sh has a rollback mode" || fail "vm-play-check.sh: no rollback mode"
grep -q "call Rollback 'sa{sv}'" "$here/vm-play-check.sh" && grep -A4 'name="Rollback"' "$here/../api/dbus/org.ruyaos.Play1.xml" | grep -q 'name="options" type="a{sv}"' && pass "vm-play-check.sh calls Play1.Rollback as (s, a{sv}), the signature of Play1.xml" || fail "vm-play-check.sh: its Rollback calls do not match Play1.xml"
grep -q 'call GetPrevious s ' "$here/vm-play-check.sh" && grep -A6 'name="GetPrevious"' "$here/../api/dbus/org.ruyaos.Play1.xml" | sed -n '5p' | grep -q 'name="build" type="u"' && pass "vm-play-check.sh calls Play1.GetPrevious (s) and reads its build as the third answer, as Play1.xml has it" || fail "vm-play-check.sh: GetPrevious does not match Play1.xml"
got="$(echo '{"type":"ssua(sss)a(sss)","data":["ok","1.0.0",3,[],[]]}' | pc nth 2)"
[ "$got" = 3 ] && pass "play: parse nth reads a reply's argument by position" || fail "play: nth 2 read as '$got'"
commit_rs="$here/../services/ruya-play/src/service/commit.rs"
grep -q 'pub const PREVIOUS_REFS: &str = "ruyaos/previous";' "$commit_rs" && grep -q 'format!("{PREVIOUS_REFS}/{}", app_id(id))' "$commit_rs" && grep -q 'x86_64/stable ruyaos/previous/play.\$appid"' "$here/vm-play-check.sh" && grep -q 'rev-parse --repo="\$repo" "ruyaos/previous/play.\$appid"' "$here/vm-play-check.sh" && pass "play: the rollback check looks for the kept-build ref commit.rs makes (ruyaos/previous/play.<id>)" || fail "play: vm-play-check.sh and commit.rs disagree on the kept-build ref"
# The refs_of filter keeps the app's own app/ refs and its kept build only (another app's never).
rrun() { printf '%s\n' app/play.a.b/x86_64/stable ruyaos/previous/play.a.b ruyaos/previous/play.a.bc app/play.a.bc/x86_64/stable appstream/x86_64 > "$tmp/refs.txt"; PATH="$tmp/refshim:$PATH" bash -c "$(sed -n '/^refs_of() {/p' "$here/vm-play-check.sh"); repo=x; refs_of a.b"; }
mkdir -p "$tmp/refshim"; printf '#!/bin/sh\ncat "%s"\n' "$tmp/refs.txt" > "$tmp/refshim/ostree"; chmod +x "$tmp/refshim/ostree"
got="$(rrun)"
[ "$got" = "app/play.a.b/x86_64/stable ruyaos/previous/play.a.b" ] && pass "play: refs_of lists one app's stable and kept refs" || fail "play: refs_of read '$got'"
grep -q '("rollback", "ok")' "$here/vm-play-check.sh" && grep -q 'JobKind::Rollback => "rollback"' "$here/../services/ruya-play/src/core/jobs.rs" && pass "vm-play-check.sh expects kind rollback in the job table, the word jobs.rs writes" || fail "vm-play-check.sh: the rollback job is not checked in state/jobs"
grep -q 'printf x >> "\$app/\$victim"' "$here/vm-play-check.sh" && pass "vm-play-check.sh damages a deployed file as root" || fail "vm-play-check.sh: no damaged file"
grep -q '"ok invalid-package"' "$here/vm-play-check.sh" && grep -q 'package.hash_mismatch' "$here/vm-play-check.sh" && pass "vm-play-check.sh expects invalid-package with package.hash_mismatch" || fail "vm-play-check.sh: the damaged file is not expected to be reported"
grep -q 'truncate -s "\$size"' "$here/vm-play-check.sh" && pass "vm-play-check.sh undoes the damage" || fail "vm-play-check.sh leaves the damaged file"
# RUY-851: the perms mode compares flatpak info --show-permissions with 05 section 8's mapping.
want="$(sed -n "/^PERMS_WANT='/,/'\$/p" "$here/vm-play-check.sh" | sed "s/^PERMS_WANT='//; s/'\$//")"
shown='[Context]
shared=network;ipc;
sockets=pulseaudio;wayland;
devices=dri;
features=multiarch;

[Session Bus Policy]
com.feralinteractive.GameMode=talk
'
pp() { PATH="$shims:$PATH" bash "$here/vm-play-check.sh" parse perms | tr -d '\r'; }
got="$(printf '%s' "$shown" | pp)"
[ -n "$want" ] && [ "$got" = "$want" ] && pass "play perms: the mapped set in another order matches" || fail "play perms: '$got' is not '$want'"
extra="$(printf '%s\n[Context]\nfilesystems=host;\n' "$shown" | pp)"
[ "$extra" != "$want" ] && echo "$extra" | grep -qx '\[Context\] filesystems=host' && pass "play perms: an extra filesystem differs" || fail "play perms: filesystems=host went unseen"
bus="$(printf '%s%s\n' "$shown" 'org.freedesktop.Flatpak=talk' | pp)"
[ "$bus" != "$want" ] && pass "play perms: another bus name differs" || fail "play perms: an extra bus name went unseen"
grep -q 'if \[ "\$mode" = perms \]' "$here/vm-play-check.sh" && grep -q -- '--show-permissions' "$here/vm-play-check.sh" && pass "vm-play-check.sh has a perms mode that reads --show-permissions" || fail "vm-play-check.sh: no perms mode"
# RUY-854: the perms mode asks Store1 (as root, an admin) for the .play app's permission list, withdraws the
# network and tests it from inside the app's sandbox with a connection attempt.
store_json='{"type":"sasasasas","data":["ok",["network","audio"],["gamepad","all-devices"],["network"],["session-bus"]]}'
[ "$(echo "$store_json" | pc status)" = ok ] && pass "play perms: a GetPermissions status" || fail "play perms: status of '$store_json'"
[ "$(echo "$store_json" | pc keys effective)" = "network audio" ] && [ "$(echo "$store_json" | pc keys withdrawn)" = "gamepad all-devices" ] && [ "$(echo "$store_json" | pc keys withdrawable)" = network ] && [ "$(echo "$store_json" | pc keys console)" = session-bus ] && pass "play perms: the four lists of a GetPermissions answer" || fail "play perms: the lists read as '$(echo "$store_json" | pc keys effective)' '$(echo "$store_json" | pc keys withdrawn)' '$(echo "$store_json" | pc keys withdrawable)' '$(echo "$store_json" | pc keys console)'"
[ -z "$(echo '{"type":"sasasasas","data":["unknown-app",[],[],[],[]]}' | pc keys effective)" ] && pass "play perms: an unknown app has no keys" || fail "play perms: unknown-app read with keys"
np="$tmp/netprobe"; mkdir -p "$np"
probe="$(sed -n "/^NET_PROBE='/,/connect=no\"; fi'\$/p" "$here/vm-play-check.sh" | sed "1s/^NET_PROBE='//; \$s/'\$//")"
printf 'Inter-|   Receive\n face |bytes\n    lo: 1 2\n  eth0: 3 4\n' > "$np/shared"
printf 'Inter-|   Receive\n face |bytes\n    lo: 1 2\n' > "$np/unshared"
python3 -c '
import socket, time
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(4)
print(s.getsockname()[1], flush=True)
time.sleep(600)
' > "$np/port" &
lpid=$!
while [ ! -s "$np/port" ] && kill -0 "$lpid" 2>/dev/null; do sleep 0.1; done   # the port, or a listener that died
lport="$(cat "$np/port")"
got="$(PROC_NET_DEV="$np/shared" bash -c "$probe" probe "$lport" | tr -d '\r' | tr '\n' ' ')"
[ "$got" = "net=1 connect=yes " ] && pass "play perms: the sandbox probe sees an interface and reaches a listener" || fail "play perms: the probe says '$got'"
got="$(PROC_NET_DEV="$np/unshared" bash -c "$probe" probe 1 | tr -d '\r' | tr '\n' ' ')"
[ "$got" = "net=0 connect=no " ] && pass "play perms: the probe sees no interface and no listener" || fail "play perms: the probe says '$got'"
kill "$lpid" 2>/dev/null; wait "$lpid" 2>/dev/null
# The calls the mode makes are the signatures of Store1.xml.
storexml="$here/../api/dbus/org.ruyaos.Store1.xml"
grep -A2 'name="GetPermissions"' "$storexml" | grep -q 'name="app_id" type="s"' && grep -A3 'name="WithdrawPermission"' "$storexml" | grep -q 'name="key" type="s"' && grep -q 'store_call GetPermissions s ' "$here/vm-play-check.sh" && grep -q 'store_call WithdrawPermission ss ' "$here/vm-play-check.sh" && grep -q 'store_call ResetPermissions s ' "$here/vm-play-check.sh" && pass "vm-play-check.sh calls Store1's permission methods with the signatures of Store1.xml" || fail "vm-play-check.sh: its Store1 calls do not match Store1.xml"
grep -q 'permission_list_checks "play.\$appid"' "$here/vm-play-check.sh" && grep -q 'flatpak override --system --reset "play.\$appid"' "$here/vm-play-check.sh" && pass "vm-play-check.sh perms runs the permission list checks and drops the override at exit" || fail "vm-play-check.sh perms: no permission list checks or no override cleanup"
grep -q 'connect=no' "$here/vm-play-check.sh" && grep -q 'WithdrawPermission ss "\$papp" network' "$here/vm-play-check.sh" && pass "vm-play-check.sh perms withdraws the network and expects a refused connection" || fail "vm-play-check.sh perms: the network-off case is gone"
# RUY-923: Play1.Remove drops the app's permission override. The remove mode installs a copy of the sample that
# asks for the network (the perms mode's copy), has an admin withdraw it, expects `flatpak override --system
# --show` to be empty after the removal and nothing withdrawn after the reinstall.
an="$tmp/asknet"; mkdir -p "$an"
python3 - "$an/in.zip" <<'PY'
import json, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("play.json", json.dumps({"id": "org.example.hello", "title": "Hello", "permissions": {"network": False}}))
    z.writestr("art/icon.png", b"png")
PY
bash "$here/vm-play-check.sh" asknet "$an/in.zip" "$an/out.zip"
got="$(python3 -c '
import json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
m = json.loads(b.read("play.json"))
print(m["id"], m["permissions"]["network"], m["permissions"]["multiarch"], m["permissions"]["gamemode"], a.read("art/icon.png") == b.read("art/icon.png"), a.namelist() == b.namelist())
' "$an/in.zip" "$an/out.zip")"
[ "$got" = "org.example.hello True True True True True" ] && pass "vm-play-check.sh asknet asks for network, multiarch and gamemode and changes nothing else" || fail "vm-play-check.sh asknet: '$got'"
grep -c 'asks_network "\$work/id.play.zip"' "$here/vm-play-check.sh" | grep -qx 3 && pass "vm-play-check.sh: perms, remove and rollback build the network-asking package with one function" || fail "vm-play-check.sh: perms, remove and rollback do not all use asks_network"
rm_block="$(sed -n '/^remove_checks() {/,/^}/p' "$here/vm-play-check.sh")"
echo "$rm_block" | grep -q 'WithdrawPermission ss "play.\$appid" network' && echo "$rm_block" | grep -q 'the removal left no override' && echo "$rm_block" | grep -q 'flatpak override --system --show "play.\$appid"' && echo "$rm_block" | grep -q 'the reinstall starts with nothing withdrawn' && pass "vm-play-check.sh remove withdraws the network, expects no override after Play1.Remove and nothing withdrawn after the reinstall (RUY-923)" || fail "vm-play-check.sh remove: the override is not checked after Play1.Remove"
grep -A5 '^permission_list_checks() {' "$here/vm-play-check.sh" | grep -q 'override --system --reset' && fail "vm-play-check.sh perms resets an earlier run's override at the start again" || pass "vm-play-check.sh perms needs no reset of an earlier run's override (Play1.Remove drops it)"
# RUY-877: each installing mode has its own id, so no mode meets another's trust record.
wi="$tmp/withid"; mkdir -p "$wi"
python3 - "$wi/in.zip" <<'PY'
import json, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("play.json", json.dumps({"id": "org.example.hello", "title": "Hello"}))
    z.writestr("art/icon.png", b"png")
PY
bash "$here/vm-play-check.sh" withid "$wi/in.zip" "$wi/out.zip" org.example.hello_verify
got="$(python3 -c '
import json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
print(json.loads(b.read("play.json"))["id"], json.loads(b.read("play.json"))["title"], a.read("art/icon.png") == b.read("art/icon.png"), a.namelist() == b.namelist())
' "$wi/in.zip" "$wi/out.zip")"
[ "$got" = "org.example.hello_verify Hello True True" ] && pass "vm-play-check.sh withid changes only the id" || fail "vm-play-check.sh withid: '$got'"
# RUY-879: check takes a new id each run (key A's trust record for an id outlives an uninstall).
r1="$(bash "$here/vm-play-check.sh" runid org.example.hello)"; r2="$(bash "$here/vm-play-check.sh" runid org.example.hello)"
[ "$r1" != "$r2" ] && pass "vm-play-check.sh check: two runs get two ids (RUY-879)" || fail "vm-play-check.sh runid: '$r1' twice"
# The limit is the format's own (MAX_ID_BYTES), written once in the script and asserted here.
rust_max="$(sed -n 's/^pub const MAX_ID_BYTES: usize = \([0-9]*\);/\1/p' "$here/../services/ruya-play-format/src/limits.rs")"
script_max="$(sed -n 's/^PLAY_MAX_ID_BYTES=\([0-9]*\)$/\1/p' "$here/vm-play-check.sh")"
[ -n "$rust_max" ] && [ "$rust_max" = "$script_max" ] && pass "vm-play-check.sh PLAY_MAX_ID_BYTES is the format's MAX_ID_BYTES ($rust_max)" || fail "vm-play-check.sh PLAY_MAX_ID_BYTES '$script_max' differs from MAX_ID_BYTES '$rust_max'"
for r in "$r1" "$r2"; do
    echo "$r" | grep -Eq '^org\.example\.hello_c[0-9]+x[0-9]+$' && [ "${#r}" -le "$rust_max" ] && [ "$(( ${#r} + 5 ))" -le 255 ] || fail "vm-play-check.sh runid: '$r' breaks the id rules (letter-led part, length)"
done
# A last part with '-' stays valid (Flatpak allows '-' only there): the run part joins it with '_'.
r3="$(bash "$here/vm-play-check.sh" runid org.example.hello-game)"
echo "$r3" | grep -Eq '^org\.example\.hello-game_c[0-9]+x[0-9]+$' && pass "vm-play-check.sh runid: a last part with '-' keeps no '-' outside the last part" || fail "vm-play-check.sh runid: '$r3' for a last part with '-'"
# An id that would pass the limit is refused with a FAIL line, no id printed (the limit, not 255).
long="org.example.$(printf 'a%.0s' $(seq 1 $(( rust_max - 12 ))))"
out="$(bash "$here/vm-play-check.sh" runid "$long" 2>&1)"; rc=$?
[ "$rc" != 0 ] && expect_contains "vm-play-check.sh runid: an id that would pass $rust_max bytes FAILs" "$out" "FAIL: the package id" || fail "vm-play-check.sh runid: a $(( ${#long} + 20 ))-byte id passed (rc $rc)"
short="org.example.$(printf 'a%.0s' $(seq 1 $(( rust_max - 12 - 25 ))))"
out="$(bash "$here/vm-play-check.sh" runid "$short" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ "${#out}" -le "$rust_max" ] && pass "vm-play-check.sh runid: an id that fits the limit passes" || fail "vm-play-check.sh runid: '$out' (rc $rc)"
grep -q 'appid="\$(run_id "\$appid")"' "$here/vm-play-check.sh" && grep -q 'with_id "\$zip" "\$work/run.play.zip"' "$here/vm-play-check.sh" && pass "vm-play-check.sh check builds every package from the run-id copy (RUY-879)" || fail "vm-play-check.sh check: not built from the run-id copy"
ids="$(grep -o 'appid="\$(pkg_id "\$appid" [a-z]*)"' "$here/vm-play-check.sh" | sort | tr '\n' ' ')"
[ "$ids" = 'appid="$(pkg_id "$appid" perms)" appid="$(pkg_id "$appid" remove)" appid="$(pkg_id "$appid" rollback)" appid="$(pkg_id "$appid" running)" appid="$(pkg_id "$appid" verify)" ' ] && pass "vm-play-check.sh: remove, rollback, running, verify and perms install under their own ids, through pkg_id (RUY-877, RUY-887, RUY-1245, RUY-1265)" || fail "vm-play-check.sh: mode ids '$ids'"
# rom-door, rom-tile and rom-build share rom_door_ready, which installs under the part it is given (RUY-1994). rom-build
# signs with a key of its run, so its part is the run's, as run_id's (RUY-2146).
grep -qF '    rom_door_ready "c$(date +%s)x$$" ' "$here/vm-play-check.sh" && grep -qF 'run_id() { pkg_id "$1" "c$(date +%s)x$$"; }' "$here/vm-play-check.sh" \
    && pass "vm-play-check.sh: rom-build installs under an id of its run, as check does" || fail "vm-play-check.sh: rom-build's part is not run_id's"
parts="$(grep -o '^    rom_door_ready [a-z][a-z]*' "$here/vm-play-check.sh" | tr -s ' \n' ' ')"
[ "$parts" = " rom_door_ready romdoor rom_door_ready romtile " ] && sed -n '/^rom_door_ready() {$/,/^}$/p' "$here/vm-play-check.sh" | grep -qF 'part="$1"' \
    && sed -n '/^rom_door_ready() {$/,/^}$/p' "$here/vm-play-check.sh" | grep -qF 'appid="$(pkg_id "$appid" "$part")"' \
    && pass "vm-play-check.sh: rom-door and rom-tile install under their own ids, through pkg_id" || fail "vm-play-check.sh: the ROM modes' parts are '$parts'"
! grep -Eq 'appid="\$appid\.|run_id\(\) \{ echo' "$here/vm-play-check.sh" && pass "vm-play-check.sh: no id is made by appending a dotted part (RUY-887)" || fail "vm-play-check.sh: an id with an appended dotted part"
# RUY-887: every mode's id keeps a last part with '-' valid (verify, perms, the library check, check).
for part in verify perms library; do
    got="$(bash "$here/vm-play-check.sh" pkgid org.example.hello-game "$part")"
    [ "$got" = "org.example.hello-game_$part" ] && pass "vm-play-check.sh pkgid: a last part with '-' stays valid for $part" || fail "vm-play-check.sh pkgid $part: '$got'"
done
got="$(bash "$here/vm-library-check.sh" playid org.example.hello-game | head -n 1)"
[ "$got" = "org.example.hello-game_library" ] && pass "vm-library-check.sh play: its id for a last part with '-' is valid (RUY-887)" || fail "vm-library-check.sh playid: '$got'"
grep -q 'vm-play-check.sh" pkgid' "$here/vm-library-check.sh" && ! grep -Eq 'echo "\$1[._]library"' "$here/vm-library-check.sh" && pass "vm-library-check.sh has no id suffix rule of its own, it asks vm-play-check.sh pkgid" || fail "vm-library-check.sh: its own id suffix"
! grep -q 'systemctl restart ruya-play.service' <(sed -n '/^if \[ "\$mode" = perms \]/,/^fi$/p' "$here/vm-play-check.sh") && pass "vm-play-check.sh perms no longer uninstalls the check's id and restarts (RUY-865 workaround gone)" || fail "vm-play-check.sh perms still restarts the service"
pc="$here/../image/rootfs/usr/lib/tmpfiles.d/ruya-play.conf"
if grep -qx 'R /var/lib/ruya-play/staging - - - -' "$pc" && grep -qx 'R /var/lib/ruya-play/inspect - - - -' "$pc"     && ! grep -Eq '^[dDfFwzZ] +/var/lib/ruya-play/(staging|inspect)' "$pc"; then
    pass "ruya-play.conf removes the old staging/ and inspect/ and creates neither (RUY-867)"
else
    fail "ruya-play.conf: R lines for the old staging/ and inspect/ missing, or a line creates them"
fi
grep -q 'the old \$state/\$old is gone' "$here/vm-play-check.sh" && pass "vm-play-check.sh checks the old folders are gone (RUY-867)" || fail "vm-play-check.sh: no old-folder step"
grep -q 'SKIP: no profile on this VM' "$here/vm-play-check.sh" && ! grep -q 'bad "no profile' "$here/vm-play-check.sh" && pass "vm-play-check.sh: no profile is a SKIP, not a FAIL (RUY-877)" || fail "vm-play-check.sh: no profile is not a SKIP"
grep -q 'share/ruyaos/play/trust.json' "$here/vm-play-check.sh" && grep -q '"1 unverified None None False"' "$here/vm-play-check.sh" && pass "vm-play-check.sh checks the trust record" || fail "vm-play-check.sh: the trust record is not checked"
[ "$(grep -c '^zin = zipfile.ZipFile(src)' "$here/vm-play-check.sh")" = 2 ] && pass "vm-play-check.sh re-opens the source before the bomb" || fail "vm-play-check.sh: the bomb reuses the tampered zip's ZipInfo objects"

#@@ section library-play
echo "== vm-library-check.sh: a .play app in Library1 (RUY-852) =="
plroot="$tmp/plroot"; mkdir -p "$plroot"; : > "$plroot/icon-512.webp"; : > "$plroot/card-540.webp"
for i in 0 1; do : > "$plroot/screenshot-$i-1080.webp"; done
play_rec() { # <play value> <tier json fragment> <icon path>
    printf '{"type":"saa{sv}","data":["ok",[{"id":{"type":"s","data":"flatpak:org.example.Tux"}},{"play":{"type":"b","data":%s},"id":{"type":"s","data":"flatpak:play.com.example.hello"},"title":{"type":"s","data":"Hello"},"genres":{"type":"as","data":["platformer"]},"players":{"type":"(uu)","data":[1,2]}%s,"art":{"type":"a{ss}","data":{"card":"%s/card-540.webp","icon":"%s"}}}]]}' "$1" "$2" "$plroot" "$3"
}
pj() { PLAY_FIXTURE_ROOT="$plroot" PATH="$shims:$PATH" bash "$here/vm-library-check.sh" playjudge com.example.hello "$@"; }
tier=',"play_tier":{"type":"s","data":"developer"}'
out="$(play_rec true "$tier" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" = 0 ] && expect_contains "library play: a full record passes" "$out" "ruya-shell can read the icon art" || fail "library play: a full record failed: $out"
out="$(play_rec true "" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" = 0 ] && pass "library play: no tier is fine (trust.json may be absent)" || fail "library play: no tier failed: $out"
out="$(play_rec true ',"play_tier":{"type":"s","data":"godlike"}' "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: an unknown tier FAILs" || fail "library play: an unknown tier passed"
out="$(play_rec false "$tier" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: play false FAILs" || fail "library play: play false passed"
out="$(play_rec true "$tier" "$plroot/gone.webp" | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: an art path that cannot be read FAILs" || fail "library play: a missing art file passed"
out="$(play_rec true "$tier" "/etc/passwd" | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: an art path outside the deployment FAILs" || fail "library play: an outside path passed"
out="$(echo '{"type":"saa{sv}","data":["ok",[{"id":{"type":"s","data":"flatpak:org.example.Tux"}}]]}' | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: an app that is not listed FAILs" || fail "library play: a missing item passed"
out="$(printf '{"type":"saa{sv}","data":["ok",[{"id":{"type":"s","data":"flatpak:play.com.example.hello"},"play":{"type":"b","data":true},"title":{"type":"s","data":"Hello"},"genres":{"type":"as","data":[]},"art":{"type":"a{ss}","data":{}}}]]}' | pj)"; rc=$?
[ "$rc" != 0 ] && pass "library play: an item without art FAILs" || fail "library play: an item without icon passed"
# RUY-886: play_signer_key_id and play_screenshots. The sample installs unsigned and declares n shots.
shots() { printf ',"play_screenshots":{"type":"as","data":[%s]}' "$1"; }
two="\"$plroot/screenshot-0-1080.webp\",\"$plroot/screenshot-1-1080.webp\""
kid=0123456789abcdef0123456789abcdef
out="$(play_rec true "$tier$(shots "$two")" "$plroot/icon-512.webp" | pj 2)"; rc=$?
[ "$rc" = 0 ] && expect_contains "library play: the screenshots in order as readable paths pass" "$out" "play_screenshots lists 2 screenshot(s)" || fail "library play: good screenshots failed: $out"
out="$(play_rec true "$tier" "$plroot/icon-512.webp" | pj 2)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: a missing play_screenshots key FAILs when the sample has shots" "$out" "play_screenshots lists 0, the sample has 2" || fail "library play: missing shots passed"
out="$(play_rec true "$tier$(shots "$two")" "$plroot/icon-512.webp" | pj 0)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: shots the sample does not have FAIL" "$out" "play_screenshots lists 2, the sample has 0" || fail "library play: extra shots passed"
out="$(play_rec true "$tier$(shots "\"$plroot/screenshot-1-1080.webp\",\"$plroot/screenshot-0-1080.webp\"")" "$plroot/icon-512.webp" | pj 2)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: screenshots out of order FAIL" "$out" "not screenshot-<n>-1080 files in rising order" || fail "library play: shots out of order passed"
out="$(play_rec true "$tier$(shots "\"$plroot/screenshot-0-1080.webp\",\"$plroot/screenshot-9-1080.webp\"")" "$plroot/icon-512.webp" | pj 2)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: an unreadable screenshot FAILs" "$out" "ruya-shell cannot read screenshot shot.1" || fail "library play: an unreadable shot passed"
out="$(play_rec true "$tier$(shots "\"/etc/passwd\"")" "$plroot/icon-512.webp" | pj 1)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: a screenshot outside the deployment FAILs" "$out" "screenshot shot.0 is outside the deployment" || fail "library play: an outside shot passed"
out="$(play_rec true "$tier,\"play_signer_key_id\":{\"type\":\"s\",\"data\":\"$kid\"}" "$plroot/icon-512.webp" | pj 0)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: a key id on an unsigned sample FAILs" "$out" "play_signer_key_id is '$kid' for an unsigned sample" || fail "library play: a key id on an unsigned sample passed"
out="$(play_rec true "$tier,\"play_signer_key_id\":{\"type\":\"s\",\"data\":\"$kid\"}" "$plroot/icon-512.webp" | pj 0 "$kid")"; rc=$?
[ "$rc" = 0 ] && expect_contains "library play: a signed run's key id passes" "$out" "play_signer_key_id is the signer's key id" || fail "library play: the expected key id failed: $out"
out="$(play_rec true "$tier" "$plroot/icon-512.webp" | pj 0 "$kid")"; rc=$?
[ "$rc" != 0 ] && pass "library play: a missing key id FAILs when the run signs" || fail "library play: a missing key id passed"
# RUY-903: the native sample has no play_runner keys and the launcher's resolution does not refuse it.
out="$(play_rec true "$tier" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" = 0 ] && expect_contains "library play: a native sample with no runner keys passes" "$out" "a native sample has no play_runner keys" || fail "library play: no runner keys failed: $out"
out="$(play_rec true "$tier,\"play_resolve_error\":{\"type\":\"s\",\"data\":\"This game's files are damaged\"}" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: a refusal the sample should not have FAILs" "$out" "play_resolve_error for the sample: This game's files are damaged" || fail "library play: a resolve error passed"
out="$(play_rec true "$tier,\"play_runner\":{\"type\":\"s\",\"data\":\"wine 10.2\"}" "$plroot/icon-512.webp" | pj)"; rc=$?
[ "$rc" != 0 ] && expect_contains "library play: a runner on a native sample FAILs" "$out" "a native sample has a play_runner key" || fail "library play: a runner on a native sample passed"
grep -q 'judge_screenshots "\$1" "\$f" "\${2:-0}"' "$here/vm-library-check.sh" && grep -q 'play_judge "\$play_id" "\$shots" ""' "$here/vm-library-check.sh" && pass "vm-library-check.sh play judges the screenshots and the key id of the sample it installs (RUY-886)" || fail "vm-library-check.sh play: play_judge is not given the sample's screenshots"
# The missing-script FAIL names the full path it looked for (RUY-887).
nopc="$tmp/nopc"; mkdir -p "$nopc"; cp "$here/vm-library-check.sh" "$nopc/"; : > "$nopc/sample.zip"
out="$(PATH="$shims:$PATH" bash "$nopc/vm-library-check.sh" play "$nopc/sample.zip" 2>&1)"
expect_contains "library play: a missing vm-play-check.sh FAIL names its path" "$out" "FAIL: no $nopc/vm-play-check.sh: copy vm-play-check.sh next to this script"
[ "$(bash "$here/vm-library-check.sh" playid com.example.hello | head -n 1)" = com.example.hello_library ] && pass "vm-library-check.sh play installs under its own id <id>_library (RUY-877)" || fail "vm-library-check.sh playid: not <id>.library"
! grep -q 'm\["id"\] = ' "$here/vm-library-check.sh" && grep -q '"\$playcheck" withid' "$here/vm-library-check.sh" && pass "vm-library-check.sh has no copy of the id rewrite, it calls vm-play-check.sh withid (RUY-878)" || fail "vm-library-check.sh: its own id rewrite"
grep -q 'play_pkg_id "\$play_id"' "$here/vm-library-check.sh" && pass "vm-library-check.sh play installs under the id playid prints" || fail "vm-library-check.sh play does not use play_pkg_id"
n="$(grep -c 'with_id "\$zip"' "$here/vm-play-check.sh")"; m="$(grep 'with_id "\$zip"' "$here/vm-play-check.sh" | grep -c 'bad "with_id.*exit 1')"
[ "$n" = 6 ] && [ "$m" = 6 ] && pass "vm-play-check.sh: a failed with_id ends the mode with one FAIL (RUY-878)" || fail "vm-play-check.sh: with_id calls $n, ending the mode $m"
grep -q 'play_clean$' "$here/vm-library-check.sh" && grep -q 'rm -f "$play_state/incoming/vm-library-check.play.zip"' "$here/vm-library-check.sh" && pass "vm-library-check.sh play removes the sample and the incoming file" || fail "vm-library-check.sh play: no clean-up"

#@@ section play-launch
echo "== vm-play-check.sh: launch and launch-windows (RUY-902) =="
lp="$tmp/launch"; mkdir -p "$lp"
# RUY-1039: the sandbox probe of the library loads: LD_LIBRARY_PATH starts with the runner's library
# folder, each soname is tried in a child process, an abort or an error is a FAIL line and the others are
# still tried. The python3 shim fails libbad.so.1 (a non-zero exit, as an abort is) and records the path.
lps="$tmp/libprobe-shims"; mkdir -p "$lps"
cat > "$lps/python3" <<'SHIMEOF'
#!/bin/sh
echo "$LD_LIBRARY_PATH" > "$LP_SEEN"
[ "$4" = libbad.so.1 ] && { echo "OSError: version V_1.10.0 not found" >&2; kill -ABRT $$; }
exit 0
SHIMEOF
chmod +x "$lps/python3"
out="$(LP_SEEN="$lp/seen" LD_LIBRARY_PATH=/runtime PATH="$lps:$PATH" bash "$here/vm-play-check.sh" libprobe /app/runners/R "libgood.so.0 libbad.so.1 libother.so.2" 2>&1)"
[ "$out" = "ok libgood.so.0
FAIL libbad.so.1: OSError: version V_1.10.0 not found
ok libother.so.2" ] && pass "vm-play-check.sh libprobe: each library in its own child, an abort is a FAIL line and the next one is still tried" || fail "libprobe: '$out'"
[ "$(cat "$lp/seen")" = "/app/runners/R/files/lib/x86_64-linux-gnu:/runtime" ] && pass "vm-play-check.sh libprobe: the runner's x86_64-linux-gnu folder comes first in LD_LIBRARY_PATH" || fail "libprobe: LD_LIBRARY_PATH is '$(cat "$lp/seen")'"
# The signals of Session1 as `busctl --json=short monitor` prints them: one object per line, the arguments in
# payload.data. Two apps, two exits of the first, a line that is no JSON and a signal of another member.
cat > "$lp/signals.log" <<'EOF'
{"type":"signal","interface":"org.ruyaos.Session1","member":"AppStarted","payload":{"signature":"ss","data":["ruya-app-ruya-p1-play.a.service","play.a"]}}
Monitoring bus message stream.
{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-play.b.service","play.b",7,"crashed"]}}
{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-play.a.service","play.a",0,"quit"]}}
{"type":"signal","interface":"org.ruyaos.Session1","member":"FrozenChanged","payload":{"signature":"sb","data":["ruya-app-ruya-p1-play.a.service",true]}}
{"type":"signal","interface":"org.ruyaos.Session1","member":"AppExited","payload":{"signature":"ssis","data":["ruya-app-ruya-p1-play.a.service","play.a",139,"crashed"]}}
EOF
sg() { bash "$here/vm-play-check.sh" signals "$lp/signals.log" "$@" | tr -d '\r' | tr '\n' '|'; }
got="$(sg AppExited play.a)"
[ "$got" = "ruya-app-ruya-p1-play.a.service 0 quit|ruya-app-ruya-p1-play.a.service 139 crashed|" ] && pass "play launch: signals lists an app's exits in order with code and reason" || fail "play launch: signals read '$got'"
got="$(sg AppStarted play.a)"
[ "$got" = "ruya-app-ruya-p1-play.a.service|" ] && pass "play launch: signals reads AppStarted as the instance alone" || fail "play launch: AppStarted read '$got'"
got="$(sg AppExited play.c)"
[ -z "$got" ] && pass "play launch: another app's exits do not count" || fail "play launch: play.c read '$got'"
got="$(sg AppExited play.b)"
[ "$got" = "ruya-app-ruya-p1-play.b.service 7 crashed|" ] && pass "play launch: a crash reads as its code and reason" || fail "play launch: play.b read '$got'"

# winpkg: the Windows sample's copy changes the id, the command and multiarch, nothing else.
python3 - "$lp/in.zip" <<'PY'
import json, sys, zipfile
m = {"id": "org.example.helloplaywine", "name": {"en": "Hello"}, "components": [{"id": "proton", "type": "proton"}],
     "run": {"runner": "proton", "component": "proton", "command": ["${game}/Program/hello.exe"], "cwd": "${game}/Program",
             "writable": ["Program"], "setup": [{"id": "first-run", "command": ["${game}/Program/setup.exe"], "once": True}]},
     "permissions": {"network": False, "input": "controllers+keyboard-mouse"}}
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("play.json", json.dumps(m))
    z.writestr("payload/Program/check.exe", b"MZ")
PY
bash "$here/vm-play-check.sh" winpkg "$lp/in.zip" "$lp/out.zip" org.example.helloplaywine_launchwindows
got="$(python3 -c '
import json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
m = json.loads(b.read("play.json"))
print(m["id"], m["run"]["command"], m["run"]["cwd"], m["run"]["runner"], m["run"]["setup"][0]["id"], m["permissions"],
      a.read("payload/Program/check.exe") == b.read("payload/Program/check.exe"), a.namelist() == b.namelist())
' "$lp/in.zip" "$lp/out.zip")"
[ "$got" = "org.example.helloplaywine_launchwindows ['\${game}/Program/check.exe'] \${game}/Program proton first-run {'network': False, 'input': 'controllers+keyboard-mouse', 'multiarch': True} True True" ] \
    && pass "vm-play-check.sh winpkg: the id, the command and multiarch change, the rest of the manifest and the files stay" || fail "vm-play-check.sh winpkg: '$got'"
# The sample the copy is made from: a Proton component from the OS, and check.exe is what its build produces.
sw="$here/../samples/hello-play-wine"
got="$(python3 -c '
import json, sys
m = json.load(open(sys.argv[1], encoding="utf-8"))
c = m["components"][0]
print(c["type"], c["source"], m["run"]["runner"], m["run"]["component"] == c["id"], m["permissions"].get("network"), "multiarch" in m["permissions"])
' "$sw/package/play.json")"
[ "$got" = "proton system proton True False False" ] && pass "samples/hello-play-wine: type proton, source system, no network and no multiarch of its own (RUY-902)" || fail "samples/hello-play-wine/package/play.json: '$got'"
grep -q '^bin="\$payload/Program"$' "$sw/build.sh" && grep -q '"\$bin/check.exe"' "$sw/build.sh" && grep -q '"\${game}/Program/check.exe"' "$here/vm-play-check.sh" && pass "vm-play-check.sh launch-windows runs the check.exe that build.sh compiles into Program/" || fail "launch-windows and build.sh disagree on check.exe"
# RUY-1019: the sample's programs are in its writable folder, check.exe reads check.ini and writes beside.txt there.
got="$(python3 -c '
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))["run"]
print(r["writable"], r["command"][0], r["cwd"])
' "$sw/package/play.json")"
[ "$got" = "['Program'] \${game}/Program/hello.exe \${game}/Program" ] && grep -q "echo 'edition=1' > \"\$bin/check.ini\"" "$sw/build.sh" && grep -q 'L"check.ini"' "$sw/src/check.c" && grep -q 'L"beside.txt"' "$sw/src/check.c" && grep -q 'Program/check.ini' "$here/vm-play-check.sh" && grep -q 'game/Program/beside.txt' "$here/vm-play-check.sh" \
    && pass "samples/hello-play-wine: Program/ is writable, build.sh ships check.ini there, check.c reads it and writes beside.txt, launch-windows looks there (RUY-1019)" || fail "samples/hello-play-wine writable layout: '$got'"
# check.txt: the keys the check reads are the ones check.c writes, in the folder data.saves keeps.
keys_ok=1
for key in launches pointer_bits wow64 network module edition beside; do
    grep -q "$key=" "$sw/src/check.c" && grep -q "$key=" "$here/vm-play-check.sh" || keys_ok=0
done
[ "$keys_ok" = 1 ] && pass "check.c writes the keys launch-windows reads from check.txt (launches, pointer_bits, wow64, network, module, edition, beside)" || fail "check.c and vm-play-check.sh disagree on the keys of check.txt"
grep -q 'Hello Play' "$sw/src/check.c" && grep -q 'check.txt' "$sw/src/check.c" && grep -q 'Documents/Hello Play/check.txt' "$here/vm-play-check.sh" && grep -q 'prefix:drive_c/users/steamuser/Documents/Hello Play' "$sw/package/play.json" && pass "check.txt is in the folder data.saves keeps, where launch-windows looks (RUY-902)" || fail "check.txt: the path of check.c, play.json and vm-play-check.sh differ"
grep -q 'drive_c/users/steamuser/Documents/Hello Play/check.txt' "$here/vm-play-check.sh" && grep -q 'proton/pfx' "$here/vm-play-check.sh" && pass "launch-windows reads check.txt in the Proton prefix (<data>/proton/pfx, 05 section 6.2.1)" || fail "launch-windows looks outside the Proton prefix"
# kv on a check.txt as check.exe writes it, CR LF (RUY-999): the values without the CR. The script's own kv,
# with sed in binary mode: Git Bash's sed drops CR itself (text mode), Linux's keeps it, as on the VM. Its bytes
# are compared through od, because Git Bash's $(...) drops a trailing CR too.
eval "$(grep '^kv() {' "$here/vm-play-check.sh")"
sed() { command sed -b "$@"; }
kv_bytes() { kv "$@" | od -An -c | tr -d ' \n'; }
printf 'launches=1\r\npointer_bits=32\r\nwow64=1\r\n' > "$tmp/check-crlf.txt"
[ "$(kv_bytes "$tmp/check-crlf.txt" launches)" = '1\n' ] && [ "$(kv_bytes "$tmp/check-crlf.txt" pointer_bits)" = '32\n' ] && [ -z "$(kv_bytes "$tmp/check-crlf.txt" network)" ] && pass "vm-play-check.sh kv reads a CR LF check.txt (launches=1, pointer_bits=32, no network key)" || fail "vm-play-check.sh kv on CR LF: launches is '$(kv_bytes "$tmp/check-crlf.txt" launches)', want '1\n'"
unset -f kv sed kv_bytes

# modpath (RUY-1019): check.exe's module= line as the Unix path Wine maps Z: to.
printf 'launches=1\r\nmodule=Z:\\var\\home\\ruya-p1\\.var\\app\\play.a\\data\\.ruya-play\\game\\Program\\check.exe\r\nedition=1\r\n' > "$tmp/check-mod.txt"
got="$(bash "$here/vm-play-check.sh" modpath "$tmp/check-mod.txt" | tr -d '\r')"
[ "$got" = "/var/home/ruya-p1/.var/app/play.a/data/.ruya-play/game/Program/check.exe" ] && pass "vm-play-check.sh modpath: Z:\\a\\b is /a/b (CR LF dropped)" || fail "vm-play-check.sh modpath: '$got'"
printf 'module=z:\\x\\y.exe\n' > "$tmp/check-mod-lower.txt"
[ "$(bash "$here/vm-play-check.sh" modpath "$tmp/check-mod-lower.txt" | tr -d '\r')" = "/x/y.exe" ] && pass "vm-play-check.sh modpath: a lower-case z: too" || fail "vm-play-check.sh modpath: lower-case z: '$(bash "$here/vm-play-check.sh" modpath "$tmp/check-mod-lower.txt")'"
printf 'module=C:\\Program Files\\x.exe\n' > "$tmp/check-mod-c.txt"
printf 'launches=1\n' > "$tmp/check-mod-none.txt"
for f in check-mod-c check-mod-none missing; do
    if out="$(bash "$here/vm-play-check.sh" modpath "$tmp/$f.txt")" || [ -n "$out" ]; then fail "vm-play-check.sh modpath $f: '$out', want nothing and status 1"; else pass "vm-play-check.sh modpath: $f is no path in the tree (status 1)"; fi
done
# The pattern launch-windows matches the path against: the tree's Program/check.exe of this app only.
eval "$(sed -n '/^launch_windows_checks() {/,/^}/p' "$here/vm-play-check.sh" | grep -m1 -A3 'case "\$module" in' | sed -n '2s/^ *\([^)]*\)).*/mp_pat() { case "$1" in \1) return 0 ;; esac; return 1; }/p')"
app=play.a
mp_pat "/var/home/ruya-p1/.var/app/play.a/data/.ruya-play/game/Program/check.exe" && pass "launch-windows takes a module path in \${game}/Program" || fail "launch-windows refuses the module path in \${game}/Program"
mp_pat "/var/home/ruya-p1/.var/app/play.a/data/.ruya-play/game.new/Program/check.exe" && fail "launch-windows takes a path outside the tree" || pass "launch-windows refuses a path outside \${game} (game.new)"
mp_pat "/app/payload/Program/check.exe" && fail "launch-windows takes the read-only original" || pass "launch-windows refuses /app/payload (the original, not the tree)"
mp_pat "/var/home/ruya-p1/.var/app/play.b/data/.ruya-play/game/Program/check.exe" && fail "launch-windows takes another app's tree" || pass "launch-windows refuses another app's tree"
unset -f mp_pat; unset app

# bumpbuild (RUY-1019): the next build of a package with one payload file changed and its table line updated.
python3 - "$lp/bb-in.zip" <<'PY'
import hashlib, json, sys, zipfile
files = {"payload/Program/check.exe": b"MZ", "payload/Program/check.ini": b"edition=1\n", "payload/x\u00e9.txt": b"e"}
table = "".join(json.dumps({"h": hashlib.sha256(d).hexdigest(), "p": p, "s": len(d), "t": "f"}, separators=(",", ":"), ensure_ascii=False) + "\n" for p, d in sorted(files.items()))
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("play.json", json.dumps({"id": "a.b", "build": 4}))
    z.writestr("play.files", table)
    for p, d in files.items():
        z.writestr(p, d)
PY
got="$(bash "$here/vm-play-check.sh" bumpbuild "$lp/bb-in.zip" "$lp/bb-out.zip" Program/check.ini 'edition=2' | tr -d '\r')"
[ "$got" = 5 ] && pass "vm-play-check.sh bumpbuild prints the next build (5)" || fail "vm-play-check.sh bumpbuild printed '$got'"
got="$(python3 -c '
import hashlib, json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
lines = {json.loads(l)["p"]: json.loads(l) for l in b.read("play.files").decode("utf-8").splitlines()}
ini = b.read("payload/Program/check.ini")
e = lines["payload/Program/check.ini"]
same = [p for p in ("payload/Program/check.exe", "payload/x\u00e9.txt") if b.read(p) == a.read(p) and lines[p]["h"] == hashlib.sha256(a.read(p)).hexdigest()]
print(json.loads(b.read("play.json"))["build"], ini.decode(), e["s"] == len(ini), e["h"] == hashlib.sha256(ini).hexdigest(), len(same), a.namelist() == b.namelist(), "\\u" not in b.read("play.files").decode("utf-8"))
' "$lp/bb-in.zip" "$lp/bb-out.zip")"
[ "$got" = "5 edition=2 True True 2 True True" ] && pass "vm-play-check.sh bumpbuild: build+1, the file and its table line (size, SHA-256) changed, the other files and lines as they were" || fail "vm-play-check.sh bumpbuild: '$got'"
bash "$here/vm-play-check.sh" bumpbuild "$lp/bb-in.zip" "$lp/bb-none.zip" Program/none.ini x >/dev/null 2>&1 && fail "vm-play-check.sh bumpbuild accepts a file the package lacks" || pass "vm-play-check.sh bumpbuild refuses a file the package lacks"

# lstate: the launcher's status file (05 section 6.3).
echo '{"format":1,"epoch":1,"backup_of":null,"setup_done":["first-run"],"setup_failed":null,"runner":{"component":"proton","family":"proton-ge","version":"GE-Proton11-13","source":"system","hash":null}}' > "$lp/state-win.json"
echo '{"format":1,"epoch":0,"backup_of":null,"setup_done":[],"setup_failed":null,"runner":null}' > "$lp/state-native.json"
echo 'not json' > "$lp/state-bad.json"
echo '{"format":1,"epoch":1,"backup_of":null,"setup_done":["first-run"],"setup_failed":null,"runner":{"component":"proton","family":"proton-ge","version":"GE-Proton11-13","source":"system","hash":null},"game_build":2}' > "$lp/state-game.json"
ls_() { bash "$here/vm-play-check.sh" lstate "$1" | tr -d '\r'; }
[ "$(ls_ "$lp/state-game.json")" = "epoch=1 setup_done=first-run runner=system/proton-ge/GE-Proton11-13 game=2" ] && pass "vm-play-check.sh lstate: the build of the game tree (game_build, RUY-1019)" || fail "lstate (game tree): '$(ls_ "$lp/state-game.json")'"
[ "$(ls_ "$lp/state-win.json")" = "epoch=1 setup_done=first-run runner=system/proton-ge/GE-Proton11-13" ] && pass "vm-play-check.sh lstate: a system-runner launch" || fail "lstate (windows): '$(ls_ "$lp/state-win.json")'"
[ "$(ls_ "$lp/state-native.json")" = "epoch=0 setup_done= runner=none" ] && pass "vm-play-check.sh lstate: a native game has no runner" || fail "lstate (native): '$(ls_ "$lp/state-native.json")'"
case "$(ls_ "$lp/state-bad.json")" in unreadable:*) pass "vm-play-check.sh lstate: a damaged file is unreadable, not empty" ;; *) fail "lstate (bad): '$(ls_ "$lp/state-bad.json")'" ;; esac
case "$(ls_ "$lp/missing.json")" in unreadable:*) pass "vm-play-check.sh lstate: a missing file is unreadable" ;; *) fail "lstate (missing): '$(ls_ "$lp/missing.json")'" ;; esac

# newest (vm-runner-check.sh): the newest runner of a kind or family by the numbers in the version
# (GE-Proton10-9 is below GE-Proton11-13), the one rule steam and vm-play-check.sh's sysrunner share.
mkdir -p "$lp/runners/ProtonGE10" "$lp/runners/ProtonGE11" "$lp/runners/WineStable" "$lp/runners/Broken"
echo '{"family":"proton-ge","kind":"proton","version":"GE-Proton10-9"}' > "$lp/runners/ProtonGE10/runner.json"
echo '{"family":"proton-ge","kind":"proton","version":"GE-Proton11-13"}' > "$lp/runners/ProtonGE11/runner.json"
echo '{"family":"wine","kind":"wine","version":"99.0"}' > "$lp/runners/WineStable/runner.json"
echo '{' > "$lp/runners/Broken/runner.json"
nw() { bash "$here/vm-runner-check.sh" newest "$@" | tr -d '\r'; }
[ "$(nw "$lp/runners" family=proton-ge)" = ProtonGE11 ] && pass "vm-runner-check.sh newest family=proton-ge: the highest version, not a wine runner or a broken file" || fail "newest family=proton-ge: '$(nw "$lp/runners" family=proton-ge)'"
[ "$(nw "$lp/runners" kind=wine)" = WineStable ] && pass "vm-runner-check.sh newest kind=wine picks by the key it is given" || fail "newest kind=wine: '$(nw "$lp/runners" kind=wine)'"
[ "$(nw "$lp/runners" kind=proton)" = ProtonGE11 ] && pass "vm-runner-check.sh newest kind=proton is the runner steam wants" || fail "newest kind=proton: '$(nw "$lp/runners" kind=proton)'"
bash "$here/vm-runner-check.sh" newest "$lp/runners" family=nobody >/dev/null 2>&1 && fail "newest: a family without a runner passed" || pass "vm-runner-check.sh newest: no runner of the family is a failure"
! grep -q 'findall' "$here/vm-play-check.sh" && grep -q 'newest "\$1" family=proton-ge' "$here/vm-play-check.sh" && [ "$(grep -c 'findall' "$here/vm-runner-check.sh")" = 1 ] && pass "the newest-runner rule is in vm-runner-check.sh only; vm-play-check.sh and steam ask for it" || fail "the newest-runner rule is written twice"
grep -q 'newest_runner "\$play/runners" kind=proton' "$here/vm-runner-check.sh" && pass "vm-runner-check.sh steam asks newest_runner for its runner" || fail "vm-runner-check.sh steam has its own newest block"

# sysrunner: "<family>/<version>" of that newest proton-ge, through vm-runner-check.sh next to the script.
got="$(bash "$here/vm-play-check.sh" sysrunner "$lp/runners" | tr -d '\r')"
[ "$got" = "proton-ge/GE-Proton11-13" ] && pass "vm-play-check.sh sysrunner: the newest proton-ge as <family>/<version>" || fail "sysrunner: '$got'"
mkdir -p "$lp/none/WineStable"; echo '{"family":"wine","version":"9.0"}' > "$lp/none/WineStable/runner.json"
bash "$here/vm-play-check.sh" sysrunner "$lp/none" >/dev/null 2>&1 && fail "sysrunner: a tree without proton-ge passed" || pass "vm-play-check.sh sysrunner: no proton-ge runner is a failure"
# compat32 (RUY-1006): the Compat.i386 ref of the app's runtime, asked of flatpak; a missing one fails and is named.
cs="$lp/cshim"; mkdir -p "$cs"
cat > "$cs/flatpak" <<'SHIMEOF'
#!/bin/sh
# flatpak info --system --show-runtime <app> | flatpak info --system <ref>
[ "$3" = --show-runtime ] && { echo org.freedesktop.Platform/x86_64/24.08; exit 0; }
[ "$3" = "org.freedesktop.Platform.Compat.i386/x86_64/24.08" ] && [ -z "${FAKE_NO_COMPAT:-}" ] && exit 0
exit 1
SHIMEOF
chmod +x "$cs/flatpak"
got="$(PATH="$cs:$PATH" bash "$here/vm-play-check.sh" compat32 play.x)"; rc=$?
[ "$rc" = 0 ] && [ "$got" = "org.freedesktop.Platform.Compat.i386/x86_64/24.08" ] && pass "vm-play-check.sh compat32: the runtime's Compat.i386 ref, installed" || fail "compat32: rc $rc, '$got'"
got="$(FAKE_NO_COMPAT=1 PATH="$cs:$PATH" bash "$here/vm-play-check.sh" compat32 play.x)"; rc=$?
[ "$rc" = 1 ] && [ "$got" = "org.freedesktop.Platform.Compat.i386/x86_64/24.08" ] && pass "vm-play-check.sh compat32: a missing Compat.i386 fails and names the ref" || fail "compat32 missing: rc $rc, '$got'"
lw="$(sed -n '/^launch_windows_checks() {/,/^}/p' "$here/vm-play-check.sh")"
echo "$lw" | grep -q '^    module_check ruya_play_runners$' && echo "$lw" | grep -q "has no 32-bit loader: .*(Compat.i386)" && pass "vm-play-check.sh launch-windows checks ruya_play_runners and the 32-bit loader" || fail "vm-play-check.sh launch-windows: no ruya_play_runners or Compat.i386 check"
grep -q '^    module_check ruya_play_openfile$' "$here/vm-play-check.sh" && pass "vm-play-check.sh: avc_checks still needs ruya_play_openfile" || fail "vm-play-check.sh: avc_checks lost ruya_play_openfile"
mkdir -p "$lp/alone"; cp "$here/vm-play-check.sh" "$lp/alone/"
out="$(bash "$lp/alone/vm-play-check.sh" sysrunner "$lp/runners" 2>&1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "vm-play-check.sh sysrunner without vm-runner-check.sh next to it says so" "$out" "copy vm-runner-check.sh next to this script" || fail "sysrunner alone: exit $rc, $out"

# bundled (RUY-1248): the version of the bundled copy, the package it is in, the script it runs and the modes.
got="$(bash "$here/vm-play-check.sh" bundledver "$lp/runners" | tr -d '\r')"
[ "$got" = "GE-Proton11-14" ] && pass "vm-play-check.sh bundledver: the newest proton-ge's version with its last number raised (GE-Proton11-13 is GE-Proton11-14, above the image's)" || fail "bundledver: '$got'"
bash "$here/vm-play-check.sh" bundledver "$lp/none" >/dev/null 2>&1 && fail "bundledver: a tree without proton-ge passed" || pass "vm-play-check.sh bundledver: no proton-ge runner is a failure"
# A package as the Windows sample's build leaves it: one folder around it, play.files sorted and without play.json.
python3 - "$lp/bw-in.zip" <<'PY'
import hashlib, json, sys, zipfile
m = {"id": "org.example.helloplaywine", "name": {"en": "Hello"}, "build": 3,
     "components": [{"id": "proton", "type": "proton", "source": "system", "min": "GE-Proton11-1", "tested": "GE-Proton11-13"}],
     "run": {"runner": "proton", "component": "proton", "command": ["${game}/Program/hello.exe"], "cwd": "${game}/Program", "writable": ["Program"]},
     "permissions": {"network": False}}
files = {"art/icon.png": b"png", "payload/Program/check.exe": b"MZ"}
table = "".join(json.dumps({"h": hashlib.sha256(d).hexdigest(), "p": p, "s": len(d), "t": "f"}, separators=(",", ":")) + "\n" for p, d in sorted(files.items()))
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr("hello/play.json", json.dumps(m))
    z.writestr("hello/play.files", table)
    for p, d in files.items():
        z.writestr("hello/" + p, d)
PY
bash "$here/vm-play-check.sh" bundledpkg "$lp/bw-in.zip" "$lp/bw-out.zip" org.example.helloplaywine_bundled newest 0 "$lp/runners"; rc=$?
got="$(python3 -c '
import hashlib, json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
m = json.loads(b.read("hello/play.json"))
c = m["components"][0]
print(m["id"], m["build"], c["source"], c["min"], c["bundled"]["path"], c["bundled"]["version"], c["bundled"]["licence"], m["run"]["command"], m["permissions"].get("multiarch"))
' "$lp/bw-in.zip" "$lp/bw-out.zip")"
[ "$rc" = 0 ] && [ "$got" = "org.example.helloplaywine_bundled 3 newest GE-Proton11-1 components/proton GE-Proton11-14 CC0-1.0 ['\${game}/Program/check.exe'] True" ] \
    && pass "vm-play-check.sh bundledpkg: source newest with a bundled copy of GE-Proton11-14 under components/proton, the id, the command and multiarch of winpkg, the same build" || fail "bundledpkg manifest: rc $rc, '$got'"
got="$(python3 -c '
import hashlib, json, sys, zipfile
a, b = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])
lines = [json.loads(l) for l in b.read("hello/play.files").decode("utf-8").splitlines()]
paths = [e["p"] for e in lines]
by = {e["p"]: e for e in lines}
r = json.loads(b.read("hello/components/proton/runner.json"))
new = ["components/proton/proton", "components/proton/runner.json", "licences/proton-CC0-1.0.txt"]
ok = all(by[p]["s"] == len(b.read("hello/" + p)) and by[p]["h"] == hashlib.sha256(b.read("hello/" + p)).hexdigest() and by[p]["t"] == "f" for p in new)
same = all(a.read(n) == b.read(n) for n in a.namelist() if not n.endswith(("play.json", "play.files")))
print(paths == sorted(paths, key=lambda p: p.encode()), len(paths), ok, by[new[0]].get("x"), by[new[1]].get("x"), same, sorted(set(b.namelist()) - set(a.namelist())) == sorted("hello/" + p for p in new),
      r["format"], r["family"], r["kind"], r["version"], r["arch"], r["entry"], by["components/proton/proton"]["p"] in paths)
' "$lp/bw-in.zip" "$lp/bw-out.zip")"
[ "$got" = "True 5 True 1 None True True 1 proton-ge proton GE-Proton11-14 x86_64 {'proton': 'proton'} True" ] \
    && pass "vm-play-check.sh bundledpkg: runner.json (the OS's family and kind, version above it), the proton script and the licence text (ruya-pack validate wants one) are in play.files (sorted, size and SHA-256 right, the script executable), the other files untouched" || fail "bundledpkg files: '$got'"
[ ! -e "$lp/bw-out.zip.win" ] && pass "vm-play-check.sh bundledpkg leaves no temporary copy" || fail "bundledpkg left $lp/bw-out.zip.win"
bash "$here/vm-play-check.sh" bundledpkg "$lp/bw-in.zip" "$lp/bw-only.zip" org.example.x bundled 1 "$lp/runners" >/dev/null; rc=$?
got="$(python3 -c '
import json, sys, zipfile
m = json.loads(zipfile.ZipFile(sys.argv[1]).read("hello/play.json"))
print(m["build"], m["components"][0]["source"], m["components"][0]["bundled"]["version"])
' "$lp/bw-only.zip")"
[ "$rc" = 0 ] && [ "$got" = "4 bundled GE-Proton11-14" ] && pass "vm-play-check.sh bundledpkg: bump 1 and source bundled make the next build that ignores the System choice" || fail "bundledpkg bundled: rc $rc, '$got'"
bash "$here/vm-play-check.sh" bundledpkg "$lp/bw-in.zip" "$lp/bw-none.zip" org.example.x newest 0 "$lp/none" >/dev/null 2>&1 && fail "bundledpkg: a tree without proton-ge passed" || pass "vm-play-check.sh bundledpkg: no proton-ge runner is a failure"
[ ! -e "$lp/bw-none.zip" ] && pass "vm-play-check.sh bundledpkg: no package when the image has no GE-Proton" || fail "bundledpkg wrote a package without a runner"
# The script of the bundled copy, run: it records its version and first argument in the data folder, then
# runs the image's GE-Proton (here absent: exit 127 at the exec) with its arguments; without a data folder it stops before.
python3 -c '
import sys, zipfile
open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("hello/components/proton/proton"))
' "$lp/bw-out.zip" "$lp/bw-proton.sh"
mkdir -p "$lp/xdg"
XDG_DATA_HOME="$lp/xdg" sh "$lp/bw-proton.sh" waitforexitandrun /x.exe >/dev/null 2>&1; rc=$?
[ "$rc" = 127 ] && [ "$(cat "$lp/xdg/bundled-runner-ran")" = "GE-Proton11-14 waitforexitandrun" ] && pass "the bundled proton script writes '<version> <verb>' to \$XDG_DATA_HOME/bundled-runner-ran, then execs the image's runner (127: none here)" || fail "bundled proton script: rc $rc, marker '$(cat "$lp/xdg/bundled-runner-ran" 2>&1)'"
grep -qx 'exec /app/runners/ProtonGE11/proton "\$@"' "$lp/bw-proton.sh" && pass "the bundled proton script runs /app/runners/<the image's newest proton-ge folder>/proton with all its arguments" || fail "bundled proton script: $(grep exec "$lp/bw-proton.sh")"
( unset XDG_DATA_HOME; sh "$lp/bw-proton.sh" run >/dev/null 2>&1 ); rc=$?
[ "$rc" != 0 ] && [ "$rc" != 127 ] && pass "the bundled proton script stops (not at the exec) without a data folder" || fail "bundled proton script without XDG_DATA_HOME: rc $rc"
# The marker the checks count, and what the launcher passes to a proton runner's entry (plan.rs: [proton, "waitforexitandrun", ...]).
grep -q '"waitforexitandrun"' "$here/../services/ruya-play-launch/src/plan.rs" && grep -q "' waitforexitandrun\$'" "$here/vm-play-check.sh" && grep -q 'marker="\$data/bundled-runner-ran"' "$here/vm-play-check.sh" && grep -q '>> "\${XDG_DATA_HOME:?}/bundled-runner-ran"' "$here/vm-play-check.sh" \
    && pass "the checks count the launcher's waitforexitandrun calls in the marker file the script writes" || fail "bundled: the marker or the verb differs between plan.rs, the script and the check"

# parse resolution: Library1 ResolveRunner as the check reads it.
pr() { printf '%s' "$1" | bash "$here/vm-play-check.sh" parse resolution | tr -d '\r'; }
rec='"play_runner":{"type":"s","data":"proton-ge GE-Proton11-14"},"play_runner_source":{"type":"s","data":"bundled"}'
[ "$(pr '{"type":"sa{sv}","data":["ok",{'"$rec"'}]}')" = "bundled/proton-ge/GE-Proton11-14" ] && pass "parse resolution: <source>/<family>/<version>, as the launcher's status file names a runner" || fail "parse resolution (bundled): '$(pr '{"type":"sa{sv}","data":["ok",{'"$rec"'}]}')'"
[ "$(pr '{"type":"sa{sv}","data":["ok",{'"$rec"',"play_fallback":{"type":"b","data":true}}]}')" = "bundled/proton-ge/GE-Proton11-14 fallback" ] && pass "parse resolution: a choice that could not be honoured ends in ' fallback'" || fail "parse resolution (fallback)"
[ "$(pr '{"type":"sa{sv}","data":["ok",{"play_runner":{"type":"s","data":"proton-ge GE-Proton11-13"},"play_runner_source":{"type":"s","data":"system"},"play_fallback":{"type":"b","data":false}}]}')" = "system/proton-ge/GE-Proton11-13" ] && pass "parse resolution: play_fallback false is no fallback" || fail "parse resolution (system)"
[ "$(pr '{"type":"sa{sv}","data":["ok",{"play_resolve_error":{"type":"s","data":"x"},"play_resolve_code":{"type":"s","data":"resolve.no_system_runner"}}]}')" = "refused resolve.no_system_runner" ] && pass "parse resolution: a refusal is 'refused <code>'" || fail "parse resolution (refused)"
[ "$(pr '{"type":"sa{sv}","data":["unknown",{}]}')" = "unknown" ] && [ "$(pr '{"type":"sa{sv}","data":["ok",{}]}')" = "no runner" ] && pass "parse resolution: a status that is not ok is the answer; ok with no runner (a native game) is 'no runner'" || fail "parse resolution (unknown, native)"
unset -f pr

# The mode: its own id, the contract it calls, what the cleanup puts back.
grep -q '^    launch_run bundled bundled_newest_pkg bundled_checks$' "$here/vm-play-check.sh" && pass "vm-play-check.sh bundled is its own mode, installed under the id part 'bundled'" || fail "vm-play-check.sh: no bundled mode"
lib="$here/../api/dbus/org.ruyaos.Library1.xml"
ins() { sed -n "/<method name=\"$1\">/,/<\/method>/p" "$lib" | grep -c 'direction="in"'; }
[ "$(ins SetRunnerChoice)" = 3 ] && [ "$(ins ResolveRunner)" = 2 ] && [ "$(ins GetRunnerChoice)" = 2 ] \
    && grep -q 'SetRunnerChoice sss "\$lprof" "flatpak:\$1" "\$2"' "$here/vm-play-check.sh" && grep -q 'ResolveRunner ss "flatpak:\$1" "\$2"' "$here/vm-play-check.sh" && grep -q 'GetRunnerChoice ss "\$lprof" "flatpak:\$app"' "$here/vm-play-check.sh" \
    && pass "vm-play-check.sh bundled calls SetRunnerChoice (sss), ResolveRunner (ss) and GetRunnerChoice (ss) as Library1.xml has them" || fail "vm-play-check.sh bundled: its Library1 calls differ from Library1.xml"
grep -q '^lsvc=org.ruyaos.Library1$' "$here/vm-play-check.sh" && grep -q '^lpath=/org/ruyaos/Library1$' "$here/vm-play-check.sh" && grep -q '^svc=org.ruyaos.Library1$' "$here/vm-library-check.sh" && grep -q '^path=/org/ruyaos/Library1$' "$here/vm-library-check.sh" && pass "vm-play-check.sh bundled talks to the service and object path vm-library-check.sh does" || fail "vm-play-check.sh: Library1's name or path differs from vm-library-check.sh's"
lc="$(sed -n '/^launch_cleanup() {/,/^}/p' "$here/vm-play-check.sh")"
echo "$lc" | grep -q 'SetRunnerChoice sss "\$lprof" "flatpak:\$lchoice" package' && pass "vm-play-check.sh: the cleanup puts the profile's runner choice back to package (a real profile's file otherwise keeps System)" || fail "vm-play-check.sh: the cleanup leaves the runner choice"
[ "$(grep -c 'lchoice="\$app"$' "$here/vm-play-check.sh")" = 1 ] && [ "$(sed -n '/^set_choice() {/,/^}/p' "$here/vm-play-check.sh" | grep -c lchoice)" = 0 ] && pass "vm-play-check.sh bundled sets lchoice in the shell it runs in, not in the command substitution of set_choice (a subshell would lose it)" || fail "vm-play-check.sh: lchoice is set in a subshell"
bc="$(sed -n '/^bundled_checks() {/,/^}/p' "$here/vm-play-check.sh")"
[ "$(echo "$bc" | grep -c '^    expect_runner ')" = 3 ] && echo "$bc" | grep -q 'expect_runner "system/\$sys"' && [ "$(echo "$bc" | grep -c '^    expect_runner "\$bundled"')" = 2 ] && pass "vm-play-check.sh bundled names the runner of each of the three launches: bundled, system, bundled" || fail "vm-play-check.sh bundled: the launches do not each name their runner"
[ "$(echo "$bc" | grep -c '^    sigsys_checks$')" = 1 ] && [ "$(echo "$bc" | grep -c '^    avc_checks$')" = 1 ] && pass "vm-play-check.sh bundled ends with the init_t AVC and the SIGSYS journal checks" || fail "vm-play-check.sh bundled skips the journal checks"

# offline: a fake `ip` with a route table per family. on takes every default route away and keeps it; off puts
# the same routes back. The fake fails on request: FAKE_DEL_FAIL="<families>" refuses `route del` for them,
# FAKE_REPLACE_FAIL=<text> refuses a `route replace` whose route contains the text. replace is idempotent.
ipsh="$tmp/ip-shims"; mkdir -p "$ipsh" "$lp/off"
cat > "$ipsh/ip" <<'IPEOF'
#!/bin/sh
fam=$1; shift
[ "$1" = route ] || exit 2
shift
t="$IP_TABLE$fam"; touch "$t"
case "$1" in
    show) cat "$t" ;;
    del) case " ${FAKE_DEL_FAIL:-} " in *" $fam "*) exit 2 ;; esac; sed -i '1d' "$t" ;;
    replace)
        shift
        case "$*" in *"${FAKE_REPLACE_FAIL:-@none@}"*) exit 2 ;; esac
        { grep -vxF -- "$*" "$t" || true; } > "$t.new"; mv "$t.new" "$t"; echo "$*" >> "$t" ;;
esac
IPEOF
chmod +x "$ipsh/ip"
off() { IP_TABLE="$lp/table" PATH="$ipsh:$PATH" bash "$here/vm-play-check.sh" offline "$@"; }
reset_routes() {
    printf 'default via 10.0.2.2 dev eth0 proto dhcp metric 100\ndefault via 10.0.2.3 dev eth0 proto dhcp metric 200\n' > "$lp/table-4"
    printf 'default via fe80::2 dev eth0 proto ra metric 1024\n' > "$lp/table-6"
    rm -f "$lp/off"/routes-*
}
reset_routes
cp "$lp/table-4" "$lp/want-4"; cp "$lp/table-6" "$lp/want-6"
off on "$lp/off"; rc=$?
[ "$rc" = 0 ] && [ ! -s "$lp/table-4" ] && [ ! -s "$lp/table-6" ] && pass "vm-play-check.sh offline on: every default route, IPv4 and IPv6, is gone" || fail "offline on: rc $rc, left: $(cat "$lp/table-4" "$lp/table-6")"
off off "$lp/off"; rc=$?
[ "$rc" = 0 ] && cmp -s "$lp/table-4" "$lp/want-4" && cmp -s "$lp/table-6" "$lp/want-6" && pass "vm-play-check.sh offline off: the routes are back as they were" || fail "offline off: rc $rc, have: $(cat "$lp/table-4" "$lp/table-6")"
[ ! -e "$lp/off/routes-4" ] && [ ! -e "$lp/off/routes-6" ] && pass "vm-play-check.sh offline off: the saved routes are removed, a second off adds nothing" || fail "offline off kept its saved routes"
# A step the caller must be able to undo: IPv6 cannot be deleted while IPv4 is gone already.
reset_routes
FAKE_DEL_FAIL="-6" off on "$lp/off" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -s "$lp/table-4" ] && pass "vm-play-check.sh offline on: a route that cannot be deleted fails the step after IPv4 is gone" || fail "offline on (IPv6 fails): rc $rc, IPv4 left: $(cat "$lp/table-4")"
off off "$lp/off"; rc=$?
[ "$rc" = 0 ] && cmp -s "$lp/table-4" "$lp/want-4" && cmp -s "$lp/table-6" "$lp/want-6" && pass "vm-play-check.sh offline off after a half-done on: both families are back, no route twice" || fail "offline off after a half-done on: rc $rc, have: $(cat "$lp/table-4" "$lp/table-6")"
# A restore line that fails does not stop the others, and the retry finishes it.
reset_routes
off on "$lp/off"
FAKE_REPLACE_FAIL=10.0.2.2 off off "$lp/off" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$(cat "$lp/table-4")" = "$(sed -n 2p "$lp/want-4")" ] && cmp -s "$lp/table-6" "$lp/want-6" && pass "vm-play-check.sh offline off: a route that fails does not stop the others, IPv6 is back, rc 1" || fail "offline off (one route fails): rc $rc, have: $(cat "$lp/table-4" "$lp/table-6")"
[ -s "$lp/off/routes-4" ] && [ ! -e "$lp/off/routes-6" ] && pass "vm-play-check.sh offline off: a family with a route left keeps its saved file, a restored one loses it" || fail "offline off (one route fails): saved files $(ls "$lp/off")"
off off "$lp/off"; rc=$?
[ "$rc" = 0 ] && [ "$(sort "$lp/table-4")" = "$(sort "$lp/want-4")" ] && [ ! -e "$lp/off/routes-4" ] && pass "vm-play-check.sh offline off: the retry (the cleanup's) puts the last route back without an error for the one already there" || fail "offline off retry: rc $rc, have: $(cat "$lp/table-4")"
rm -f "$lp/off"/routes-*

# The modes in the script: own ids through pkg_id (they differ from every other mode's), the cleanup, the calls
# against Session1.xml and the profile code the other checks use.
ids="$(grep -o 'launch_run [a-z]* [a-z_]* [a-z_]*' "$here/vm-play-check.sh" | LC_ALL=C sort | tr '\n' ',')"
[ "$ids" = "launch_run bundled bundled_newest_pkg bundled_checks,launch_run exitcodes exit_pkg exit_codes_checks,launch_run exitcodeswindows exit_windows_pkg exit_codes_windows_checks,launch_run launch with_id launch_checks,launch_run launchwindows windows_pkg launch_windows_checks," ] && pass "vm-play-check.sh: launch, launch-windows, bundled and the exit-codes modes install under their own ids" || fail "vm-play-check.sh launch ids: '$ids'"
grep -q 'appid="\$(pkg_id "\$appid" "\$part")"' "$here/vm-play-check.sh" && pass "vm-play-check.sh: launch_run takes its id through pkg_id (RUY-887)" || fail "vm-play-check.sh: launch_run builds its id without pkg_id"
[ "$(grep -c '^    launch_cleanup$' "$here/vm-play-check.sh")" = 1 ] && [ "$(sed -n '/^cleanup() {/{n;p}' "$here/vm-play-check.sh")" = "    launch_cleanup" ] && pass "vm-play-check.sh: the cleanup stops the launch and gives the routes back before it uninstalls" || fail "vm-play-check.sh: cleanup does not start with launch_cleanup"
grep -A4 'name="Launch"' "$here/../api/dbus/org.ruyaos.Session1.xml" | grep -c 'type="s" direction="in"' | grep -qx 2 && grep -q 'Launch ss "\$1" "\$lprof"' "$here/vm-play-check.sh" && grep -q 'Stop s "\$linst"' "$here/vm-play-check.sh" && pass "vm-play-check.sh calls Session1.Launch as (ss) and Stop as (s), the signatures of Session1.xml" || fail "vm-play-check.sh: its Launch/Stop calls do not match Session1.xml"
grep -A5 'signal name="AppExited"' "$here/../api/dbus/org.ruyaos.Session1.xml" | tr -d '\n' | grep -q 'instance.*app_id.*exit_code.*reason' && pass "vm-play-check.sh signals: AppExited carries instance, app id, exit code, reason in that order (Session1.xml)" || fail "Session1.xml: AppExited arguments changed; signals reads data[2:] as code and reason"
grep -q 'CreateProfile sssss "" "" "Check Admin" admin 1234' "$here/vm-play-check.sh" && grep -q 'DeleteProfile sss "\$ladmin" 1234 "\$lcreated"' "$here/vm-play-check.sh" && grep -q 'SwitchTo ss' "$here/vm-play-check.sh" && pass "vm-play-check.sh makes, signs in and deletes a profile with the calls vm-sample-check.sh and vm-x11-check.sh use" || fail "vm-play-check.sh: the profile calls differ from the other checks'"
# sign_in (RUY-1017): no PIN, then RUYA_PIN, then 1234. A busctl shim accepts one PIN (SI_OK) and logs its calls.
si="$tmp/signin"; mkdir -p "$si"
cat > "$si/busctl" <<'EOF'
#!/usr/bin/env bash
echo "${*: -1}" >> "$SI_LOG"
if [ "${*: -1}" = "$SI_OK" ]; then echo 'suu "ok" 0 0'; else echo 'suu "wrong-pin" 0 0'; fi
EOF
chmod +x "$si/busctl"
si_run() {  # <accepted pin> <RUYA_PIN or "-">; prints the PINs tried, comma separated, then the exit code
    : > "$si/log"
    ( [ "$2" = "-" ] || export RUYA_PIN="$2"
      export SI_LOG="$si/log" SI_OK="$1" PATH="$si:$PATH"
      eval "psvc=s ppath=/p; $(sed -n '/^sign_in() {/,/^}/p' "$here/vm-play-check.sh")"
      sign_in p1 >"$si/out" 2>&1; echo "rc=$?" >>"$si/out" )
    echo "$(tr '\n' ',' < "$si/log")$(tail -1 "$si/out")"
}
[ "$(si_run "" -)" = ",rc=0" ] && pass "sign_in: a profile without a PIN signs in with no PIN, nothing else tried" || fail "sign_in no PIN: '$(si_run "" -)'"
[ "$(si_run 4321 4321)" = ",4321,rc=0" ] && pass "sign_in: RUYA_PIN is tried second" || fail "sign_in RUYA_PIN: '$(si_run 4321 4321)'"
[ "$(si_run 1234 4321)" = ",4321,1234,rc=0" ] && pass "sign_in: 1234 is the last fallback, after RUYA_PIN" || fail "sign_in 1234 after RUYA_PIN: '$(si_run 1234 4321)'"
[ "$(si_run 1234 -)" = ",1234,rc=0" ] && pass "sign_in: 1234 without RUYA_PIN" || fail "sign_in 1234: '$(si_run 1234 -)'"
si_run 9999 4321 >/dev/null; ! grep -q 4321 "$si/out" && grep -q 'wrong-pin' "$si/out" && pass "sign_in: a failure prints busctl's reply, never the PIN" || fail "sign_in: failure output '$(cat "$si/out")'"
lr="$(sed -n '/^launch_checks() {/,/^launch_run() {/p' "$here/vm-play-check.sh")"
[ "$(echo "$lr" | grep -c '^    sigsys_checks$')" = 2 ] && [ "$(echo "$lr" | grep -c '^    avc_checks$')" = 2 ] && pass "vm-play-check.sh: both launch modes end with the init_t AVC and the SIGSYS journal checks" || fail "vm-play-check.sh: a launch mode skips the journal checks"
[ "$(grep -c 'offline on "\$work"' "$here/vm-play-check.sh")" = 1 ] && [ "$(grep -B2 'offline on "\$work"' "$here/vm-play-check.sh" | grep -c '^    lrouted=1$')" = 1 ] && [ "$(grep -c 'offline off "\$work"' "$here/vm-play-check.sh")" = 2 ] && pass "vm-play-check.sh launch-windows sets its routes flag before it takes the routes away, once, and gives them back (after the launches and in the cleanup)" || fail "vm-play-check.sh: the offline calls changed"
out="$(sed -n '/^if \[ "\$mode" = launch-windows \]/,/^fi$/p' "$here/vm-play-check.sh")"; expect_contains "vm-play-check.sh launch-windows is its own mode" "$out" "launch_run launchwindows windows_pkg launch_windows_checks"
grep -q 'zip=/root/hello-play-wine.play.zip' "$here/vm-play-check.sh" && pass "vm-play-check.sh launch-windows defaults to the Windows sample's zip" || fail "vm-play-check.sh: launch-windows has no default zip"
# RUY-1247: the rollback step of launch-windows, run against a stubbed world (build 5 deployed, the game
# tree and the prefix save at launch 3): the rolled-back launch is edition=1 and counts on, the reinstalled
# build is edition=2 and counts on. A rollback that changes nothing, or a save that restarts, FAILs.
# The step is called once, after the update's checks and before the routes come back, as a function of its own.
lwr_run() { # <good|norollback|lostsave>: the step's output, then its exit code
    local w="$tmp/lwr" m="$1"
    rm -rf "$w"; mkdir -p "$w/data/.ruya-play" "$w/game/Program" "$w/state/incoming"
    echo 5 > "$w/build"; printf 'launches=3\nedition=2\nbeside=3\n' > "$w/report"; printf 'launches=3\n' > "$w/game/Program/beside.txt"
    (
        fail=0; state="$w/state"; report="$w/report"
        ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; fail=1; }
        parse() { pc "$@"; }
        call() { printf '{"type":"ssua(sss)a(sss)","data":["ok","1.0.0",4,[],[]]}\n'; }
        rollback_wait() { echo "rollback" >> "$w/log"; [ "$m" = norollback ] || echo 4 > "$w/build"; [ "$m" = lostsave ] && : > "$w/reset"; echo "ok ok job1"; }
        install_wait() { echo "install" >> "$w/log"; echo 5 > "$w/build"; echo ok; }
        build_in() { cat "$w/build"; }
        launcher_state() { echo "epoch=1 setup_done=first-run runner=system/r1 game=$(cat "$w/build")"; }
        expect_exit() { echo "exit $2" >> "$w/log"; }
        start_app() {
            local n=$(( $(kv "$report" launches) + 1 )) e=1
            [ -e "$w/reset" ] && { n=1; rm -f "$w/reset"; }
            [ "$(cat "$w/build")" = 5 ] && e=2
            printf 'launches=%s\nedition=%s\nbeside=%s\n' "$n" "$e" "$n" > "$report"; printf 'launches=%s\n' "$n" > "$w/game/Program/beside.txt"
            echo "start $2" >> "$w/log"
        }
        eval "$(sed -n '/^kv() {/p' "$here/vm-play-check.sh")"
        eval "$(sed -n '/^launch_windows_rollback() {/,/^}/p' "$here/vm-play-check.sh")"
        launch_windows_rollback play.x "$report" "$w/game" "$w/data" 5 r1
        echo "rc=$? fail=$fail"
    ) 2>&1
}
got="$(lwr_run good)"
if echo "$got" | grep -q '^FAIL'; then fail "launch-windows rollback step: a good world FAILs: $(echo "$got" | grep '^FAIL' | head -2)"; else pass "launch-windows rollback step: a good world has no FAIL line"; fi
[ "$(echo "$got" | tail -1)" = "rc=0 fail=0" ] && [ "$(tr '\n' ' ' < "$tmp/lwr/log")" = "rollback start 4 exit 4 install start 5 exit 5 " ] && pass "launch-windows rollback step: Rollback, a launch (4), the reinstall, a launch (5), in that order" || fail "launch-windows rollback step: '$(echo "$got" | tail -1)', calls '$(tr '\n' ' ' < "$tmp/lwr/log")'"
echo "$got" | grep -q 'PASS: edition=1: ' && echo "$got" | grep -q 'PASS: beside.txt and the prefix save kept counting (launches=5)' && pass "launch-windows rollback step: the first build's edition after the rollback, the counters at 5 after the reinstall" || fail "launch-windows rollback step: the proofs are missing: $got"
got="$(lwr_run norollback)"
echo "$got" | grep -q 'FAIL: check.txt says edition=2 after the rollback, want 1' && pass "launch-windows rollback step: a rollback that left build 5 in place FAILs" || fail "launch-windows rollback step: a no-op rollback was not caught: $got"
got="$(lwr_run lostsave)"
echo "$got" | grep -q 'FAIL: launches is 1 after the rollback, not 4' && echo "$got" | grep -q 'FAIL: beside.txt after the rollback' && pass "launch-windows rollback step: a save that restarted at 1 FAILs (prefix and game tree)" || fail "launch-windows rollback step: a lost save was not caught: $got"
grep -c 'launch_windows_rollback "\$app"' "$here/vm-play-check.sh" | grep -qx 1 && [ "$(sed -n '/^launch_windows_checks() {/,/^}/p' "$here/vm-play-check.sh" | grep -A1 'launch_windows_rollback' | tail -1 | sed 's/^ *//')" = 'offline off "$work" && lrouted=0 || bad "the default routes could not be restored"' ] && pass "vm-play-check.sh launch-windows runs the rollback step inside its offline window, no new mode" || fail "vm-play-check.sh: the rollback step is not called once before the routes come back"
# RUY-1342: check.exe has no window, so SetRoute "app" never makes the profile's virtual pad: launch-windows
# asks for it with Input1.PreparePads(app, profile) as the shell does, once the held pad is seated, and
# asserts the answer. The fake as_shell prints the call and answers PP_REPLY.
pp_run() { # <pad.log text, or - for no pad probe>: the function's output, then its exit code
    local w="$tmp/pp"; rm -rf "$w"; mkdir -p "$w"
    [ "$1" = - ] || printf '%s\n' "$1" > "$w/pad.log"
    (
        work="$w"; lprof=p7; lpad=""; [ "$1" = - ] || lpad=123
        ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; }
        sleep() { :; }
        eval "$(sed -n '/^# --- prepare_pads begin/,/^# --- prepare_pads end/p' "$here/vm-play-check.sh")"
        as_shell() { echo "call $*" >&2; echo "$PP_REPLY"; }
        prepare_pads play.x; echo "rc=$?"
    ) 2>&1
}
got="$(PP_REPLY='s "ok"' pp_run "$(printf 'pad ready /dev/input/event9\njoined ok 1')")"
expect_contains "launch-windows: PreparePads goes to Input1 as ss with the app and the profile" "$got" "call busctl --system call org.ruyaos.Input1 /org/ruyaos/Input1 org.ruyaos.Input1 PreparePads ss play.x p7"
expect_contains "launch-windows: an ok answer passes" "$got" "PASS: Input1.PreparePads of play.x answered ok"
expect_contains "launch-windows: an ok answer returns 0" "$got" "rc=0"
got="$(PP_REPLY='s "not-allowed"' pp_run "$(printf 'pad ready /dev/input/event9\njoined ok 1')")"
expect_contains "launch-windows: a refused PreparePads FAILs with the reply" "$got" 'FAIL: Input1.PreparePads of play.x: s "not-allowed"'
expect_contains "launch-windows: a refused PreparePads returns 1" "$got" "rc=1"
got="$(PP_REPLY='s "ok"' pp_run "pad ready /dev/input/event9")"
expect_contains "launch-windows: a pad that was never seated FAILs, quoting the probe's log" "$got" "FAIL: the held pad was not seated within 15 s (pad ready /dev/input/event9 )"
expect_lacks "launch-windows: nothing asks Input before the pad is seated" "$got" "PreparePads ss"
got="$(PP_REPLY='s "ok"' pp_run -)"
expect_contains "launch-windows: without the pad probe PreparePads is still asked" "$got" "PASS: Input1.PreparePads of play.x answered ok"
lwc="$(sed -n '/^launch_windows_checks() {/,/^}/p' "$here/vm-play-check.sh")"
[ "$(echo "$lwc" | grep -A1 '^    prepare_pads "\$app"$' | tail -1 | sed 's/^ *//')" = 'start_app "$app" 1 || return' ] \
    && pass "vm-play-check.sh launch-windows prepares the pads right before its first launch (the 60 s of the prepared pads)" || fail "vm-play-check.sh launch-windows: PreparePads is not the call right before the first start_app"
grep -A3 'name="PreparePads"' "$here/../api/dbus/org.ruyaos.Input1.xml" | grep -q 'name="app_id" type="s"' && grep -A3 'name="PreparePads"' "$here/../api/dbus/org.ruyaos.Input1.xml" | grep -q 'name="profile" type="s"' \
    && pass "vm-play-check.sh calls Input1.PreparePads as (s, s), the signature of Input1.xml" || fail "vm-play-check.sh: PreparePads does not match Input1.xml"

#@@ section play-exit-codes
echo "== vm-play-check.sh exit-codes and exit-codes-windows: the exit codes a package declares (RUY-2022) =="
ec="$tmp/exitcodes"; mkdir -p "$ec"
# The packages: the declaration, the program and check.ini, and play.files that names what is in them.
python3 - "$ec" "$here/../samples/hello-play-wine/package/play.json" <<'PY'
import hashlib, json, sys, zipfile
out, wine = sys.argv[1], json.load(open(sys.argv[2], encoding="utf-8"))
native = {"id": "org.example.hello", "build": 1, "run": {"runner": "native", "command": ["${payload}/hello-game"]}}
for name, m, path in (("native", native, "payload/hello-game"), ("wine", wine, "payload/Program/check.ini")):
    with zipfile.ZipFile("%s/%s.zip" % (out, name), "w") as z:
        z.writestr("play.json", json.dumps(m))
        z.writestr("play.files", json.dumps({"p": path, "s": 1, "h": "0" * 64, "x": True}) + "\n")
        z.writestr(path, b"?")
PY
ec_read() { # <zip> <path>: id, exit_codes, does play.files name the file's bytes, then the file
    python3 -c '
import hashlib, json, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
m, b, e = json.loads(z.read("play.json")), z.read(sys.argv[2]), json.loads(z.read("play.files"))
print(m["id"], json.dumps(m["run"].get("exit_codes"), sort_keys=True), (e["s"], e["h"]) == (len(b), hashlib.sha256(b).hexdigest()))
sys.stdout.write(b.decode())
' "$1" "$2" | tr -d '\r'
}
bash "$here/vm-play-check.sh" exitpkg "$ec/native.zip" "$ec/native-out.zip" org.example.hello_exitcodes
got="$(ec_read "$ec/native-out.zip" payload/hello-game)"
[ "$(echo "$got" | head -1)" = 'org.example.hello_exitcodes {"1": "ok", "42": "ok"} True' ] && pass "exit-codes: the copy declares 1 and 42 and lists its program's own bytes" || fail "exitpkg: '$got'"
echo "$got" | sed '1d; /^sleep /d' > "$ec/program"
echo 1 > "$ec/setup-code"; XDG_DATA_HOME="$ec" sh "$ec/program" setup; rc=$?
[ "$rc" = 1 ] && pass "exit-codes: the setup step ends with the code in <data>/setup-code" || fail "exit-codes: the setup step ended with $rc, want 1"
rm -f "$ec/setup-code"; XDG_DATA_HOME="$ec" sh "$ec/program" setup; rc=$?
[ "$rc" = 0 ] && pass "exit-codes: without one the setup step passes" || fail "exit-codes: the setup step ended with $rc, want 0"
echo 7 > "$ec/exit-code"; XDG_DATA_HOME="$ec" sh "$ec/program"; rc=$?
[ "$rc" = 7 ] && pass "exit-codes: the program ends with the code in <data>/exit-code" || fail "exit-codes: the program ended with $rc, want 7"
bash "$here/vm-play-check.sh" exitwinpkg "$ec/wine.zip" "$ec/wine-out.zip" org.example.helloplaywine_exitcodeswindows
got="$(ec_read "$ec/wine-out.zip" payload/Program/check.ini | tr '\n' '|')"
[ "$got" = 'org.example.helloplaywine_exitcodeswindows {"42": "ok"} True|edition=1|exit=42|' ] && pass "exit-codes-windows: the sample declares 42 and check.ini tells check.exe to end with it" || fail "exitwinpkg: '$got'"
grep -q 'number_in(_wfopen(ini, L"r"), "exit")' "$here/../samples/hello-play-wine/src/check.c" && pass "check.c ends with the exit= of check.ini" || fail "check.c does not read exit= from check.ini"
# The journal line is app-run's own.
grep -q 'ended with exit code {exit_code}, which its package declares a normal end' "$here/../services/ruya-session/src/app_run.rs" && pass "exit-codes: the line looked for in the journal is the one app-run logs" || fail "app_run.rs and vm-play-check.sh disagree on the line of a declared exit code"
# The two modes against a stubbed console. EC_BUG: silent (no journal line), deaf (a declared code is still a crash),
# greedy (every code is a normal end), one (the launcher still ends its own failures with 1, which the package declares),
# early (AppExited is right, but app-run also logs an undeclared code as a normal end). The journal keeps every start's
# lines: starts of one second are all in --since.
ec_run() { # <function> <bug>: the mode's output, then its verdict
    (
        fail=0; lprof=p1; appid=x; w="$ec/run"; work="$w"; state="$w/state"; lzip="$w/l.zip"; log="$w/journal"
        rm -rf "$w"; mkdir -p "$w/state/incoming"; : > "$log"; echo 42 > "$w/win"
        ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; fail=1; }
        start_monitor() { :; }; avc_checks() { :; }; sign_in() { :; }
        install() { :; }; install_wait() { echo ok; }; journalctl() { cat "$log"; }
        bump_build() { : > "$2"; echo 3; echo "$4" | sed -n 's/^exit=//p' > "$w/win"; }
        # the profile's data folder is under $w here
        rm() { :; }
        runuser() {
            shift 3
            case "$1:${3:-}" in
                sh:*setup-code*) : ;;
                sh:*) echo "$6" > "$w/code" ;;
                mkdir:*) : > "$w/broken" ;;
            esac
        }
        start_app() { linst="i$2"; }
        expect_exit() {
            local code declared="1 42" got
            if [ "$4" = "-1 launch-failed" ]; then
                got="-1 launch-failed"; [ "$ec_bug" = nocode ] && got="125 crashed"
                [ "$ec_bug" != unsaid ] && echo "{\"member\":\"LaunchFailed\",\"payload\":{\"data\":[\"$linst\",\"$1\",\"launch.setup_failed\"]}}" >> "$w/signals.log"
                echo "{\"member\":\"AppExited\",\"payload\":{\"data\":[\"$linst\",\"$1\",-1,\"launch-failed\"]}}" >> "$w/signals.log"
                [ "$got" = "$4" ] && { ok "$5: AppExited $got"; return 0; }
                bad "$5: AppExited '$got', want '$4'"; return 1
            fi
            if [ "$ec_fn" = exit_codes_windows_checks ]; then code="$(cat "$w/win")"; declared=42; else code="$(cat "$w/code")"; fi
            [ -e "$w/broken" ] && { code=125; [ "$ec_bug" = one ] && code=1; }
            got="$code crashed"
            case " $declared " in *" $code "*) [ "$ec_bug" = deaf ] || got="0 quit" ;; *) [ "$ec_bug" = greedy ] && got="0 quit" ;; esac
            { [ "$got" = "0 quit" ] || [ "$ec_bug" = early ]; } && [ "$ec_bug" != silent ] && echo "ruya-session app-run: $1 ended with exit code $code, which its package declares a normal end" >> "$log"
            [ "$got" = "$4" ] && ok "$5: AppExited $got" || { bad "$5: AppExited '$got', want '$4'"; return 1; }
        }
        ec_fn="$1"; ec_bug="$2"
        eval "$(sed -n '/^exit_case() {/,/^}/p; /^exit_codes_checks() {/,/^}/p; /^exit_codes_windows_checks() {/,/^}/p; /^setup_case() {/,/^}/p; /^launch_failed_judge() {/,/^}/p' "$here/vm-play-check.sh")"
        "$1"
        echo "fail=$fail"
    ) 2>&1
}
out="$(ec_run exit_codes_checks none)"
expect_lacks "exit-codes: a good console has no FAIL" "$out" "FAIL"
for want in "the game ends with 42 (declared ok): AppExited 0 quit" "the journal names the real code: 42" "the game ends with 1 (declared ok): AppExited 0 quit" \
    "the game ends with 4 (not declared): AppExited 4 crashed" "the launcher fails before the game: AppExited 125 crashed" "exit code 125 is not taken for a normal end" \
    "Session1 said LaunchFailed launch.setup_failed directly before AppExited launch-failed" "fail=0"; do
    expect_contains "exit-codes: $want" "$out" "$want"
done
out="$(ec_run exit_codes_windows_checks none)"
expect_lacks "exit-codes-windows: a good console has no FAIL" "$out" "FAIL"
for want in "check.exe ends with 42 (declared ok): AppExited 0 quit" "the journal names the real code: 42" "check.exe ends with 4 (not declared): AppExited 4 crashed" "fail=0"; do
    expect_contains "exit-codes-windows: $want" "$out" "$want"
done
for case in "exit_codes_checks:silent:FAIL: the journal does not say that play.x ended with the declared exit code 42" \
    "exit_codes_checks:deaf:FAIL: the game ends with 42 (declared ok): AppExited '42 crashed', want '0 quit'" \
    "exit_codes_checks:greedy:FAIL: the game ends with 4 (not declared): AppExited '0 quit', want '4 crashed'" \
    "exit_codes_checks:early:FAIL: app-run took exit code 4 for a normal end" \
    "exit_codes_checks:nocode:FAIL: a setup step ends with 1: AppExited '125 crashed', want '-1 launch-failed'" \
    "exit_codes_checks:unsaid:FAIL: after the failed setup step: want LaunchFailed launch.setup_failed" \
    "exit_codes_checks:one:FAIL: the launcher fails before the game: AppExited '0 quit', want '125 crashed'" \
    "exit_codes_windows_checks:deaf:FAIL: check.exe ends with 42 (declared ok): AppExited '42 crashed', want '0 quit'" \
    "exit_codes_windows_checks:greedy:FAIL: check.exe ends with 4 (not declared): AppExited '0 quit', want '4 crashed'"; do
    fn="${case%%:*}"; rest="${case#*:}"; bug="${rest%%:*}"
    out="$(ec_run "$fn" "$bug")"
    expect_contains "$fn: $bug FAILs" "$out" "${rest#*:}"
    expect_contains "$fn: $bug ends failed" "$out" "fail=1"
done

#@@ section library-runners
echo "== vm-library-check.sh runners: Library1 ListRunners and the runner choice (RUY-959) =="
rj() { printf '%s' "$1" | bash "$here/vm-library-check.sh" runnersjudge 2>&1; }
ge='{"type":"s","data":"proton-ge"}'
good='{"type":"aa{sv}","data":[[{"family":'"$ge"',"kind":{"type":"s","data":"proton"},"version":{"type":"s","data":"GE-Proton11-13"},"licence":{"type":"s","data":"BSD-3-Clause"}},{"family":{"type":"s","data":"wine"},"kind":{"type":"s","data":"wine"},"version":{"type":"s","data":"10.0"}}]]}'
out="$(rj "$good")"; rc=$?
[ "$rc" = 0 ] && expect_contains "runners: GE-Proton and Wine pass" "$out" "PASS: the image's GE-Proton is listed" || fail "runners: a good listing: exit $rc, $out"
expect_contains "runners: the count is printed" "$out" "ListRunners lists 2 runner(s)"
out="$(rj '{"type":"aa{sv}","data":[[{"family":{"type":"s","data":"wine"},"kind":{"type":"s","data":"wine"},"version":{"type":"s","data":"10.0"}}]]}')"; rc=$?
[ "$rc" = 1 ] && expect_contains "runners: no GE-Proton FAILs" "$out" "FAIL: no proton-ge runner" || fail "runners: no GE-Proton: exit $rc, $out"
out="$(rj '{"type":"aa{sv}","data":[[]]}')"; rc=$?
[ "$rc" = 1 ] && expect_contains "runners: an empty list FAILs" "$out" "FAIL: ListRunners lists no runner" || fail "runners: empty: exit $rc, $out"
out="$(rj '{"type":"aa{sv}","data":[[{"family":'"$ge"',"kind":{"type":"s","data":"proton"},"version":{"type":"s","data":"GE-Proton11-13"}},{"family":{"type":"s","data":"wine"},"kind":{"type":"s","data":"wine"}}]]}')"; rc=$?
[ "$rc" = 1 ] && expect_contains "runners: a runner without a version FAILs" "$out" "FAIL: a runner without a family, kind or version" || fail "runners: no version: exit $rc, $out"
grep -q 'systemctl restart ruya-library' "$here/vm-library-check.sh" && grep -q 'set_choice "$prof" "$id" system' "$here/vm-library-check.sh" && grep -q 'play_install "$1" || return' "$here/vm-library-check.sh" && pass "vm-library-check.sh runners stores a choice for the installed sample and restarts the service" || fail "vm-library-check.sh runners: no choice across a restart"
grep -q 'StateDirectory=ruyaos/library' "$here/../image/rootfs/usr/lib/systemd/system/ruya-library.service" && grep -q 'file=/var/lib/ruyaos/library/' "$here/vm-library-check.sh" && pass "the choice file the check looks at is the unit's StateDirectory" || fail "ruya-library.service StateDirectory and vm-library-check.sh runners disagree"

#@@ section library-store-wait
# vm-library-check.sh add_remote: AddRemote answers at once and Store1 reads the catalogue again in the background, while an
# earlier mode's apps of the same ids are still in it (0.0.129: "in the catalogue after 0 s", then unknown-app). A fake store
# that knows the stale TestGame at once and the emulator only from the third ask; Install answers as Store1 does.
echo "== vm-library-check.sh: AddRemote waits for the apps that are installed next (0.0.129) =="
lsw="$tmp/storewait"; mkdir -p "$lsw"
{
    cat <<'FAKEEOF'
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; }
sleep() { :; }
as_shell() { "$@"; }
asks() { cat "$work/asks" 2>/dev/null || echo 0; }
known() { case "$1" in *TestGame) return 0 ;; esac; [ "$(asks)" -ge 3 ] && ! { [ "${FAKE_BUG:-}" = never ] && [ "$1" = "$ns.TestEmu2" ]; }; }
busctl() {
    case "$6" in
    AddRemote) echo 's "ok"' ;;
    Search) echo "aa{sv} 1 1 \"id\" s \"$ns.TestGame\"" ;;
    GetApp) echo $(($(asks) + 1)) > "$work/asks"; if known "$8"; then echo 'sa{sv} "ok" 1 "id" s "x"'; else echo 'sa{sv} "unknown-app" 0'; fi ;;
    Install) if known "$8"; then echo 'ss "ok" "job-1"'; else echo 'ss "unknown-app" ""'; fi ;;
    esac
}
FAKEEOF
    sed -n '/^add_remote() {$/,/^}$/p; /^install_app() {$/,/^}$/p' "$here/vm-library-check.sh"
    echo "ns=$fixture_ns game=$fixture_ns.TestGame store=org.ruyaos.Store1 spath=/s remote=r"
    echo "add_remote $fixture_ns.TestEmu $fixture_ns.TestEmu2 || exit 1"
    echo "install_app $fixture_ns.TestEmu; install_app $fixture_ns.TestEmu2"
} > "$lsw/run.sh"
storewait() { rm -f "$lsw/asks"; work="$lsw" bash "$lsw/run.sh" 2>&1; }
out="$(storewait)"
expect_contains "store wait: the first app is installed once the catalogue has it" "$out" "PASS: Install $fixture_ns.TestEmu queued"
expect_contains "store wait: and the second" "$out" "PASS: Install $fixture_ns.TestEmu2 queued"
expect_lacks "store wait: a stale catalogue does not end the wait" "$out" "FAIL"
out="$(FAKE_BUG=never storewait)"
expect_contains "store wait: an app that never arrives FAILs by name" "$out" "FAIL: $fixture_ns.TestEmu2 is not in the store catalogue 90 s after AddRemote"
expect_lacks "store wait: and nothing is installed after that" "$out" "Install"
[ "$(grep -cE '^ +add_remote( "\$[a-z0-9]+")+ \|\|' "$here/vm-library-check.sh")" = "$(grep -cE '^ +add_remote\b' "$here/vm-library-check.sh")" ] \
    && pass "store wait: every caller names the apps it installs" || fail "vm-library-check.sh: an add_remote without the apps to wait for"

#@@ section usage-judge
# vm-usage-check.sh fg_judge: the counted seconds against every report on the bus. The live shell reports beside the check
# (every 20 s, nothing in front), so what the service was told is read, not assumed (0.0.129: 34 s of about 42).
echo "== vm-usage-check.sh: foreground seconds against the reports on the bus =="
uj="$tmp/usagejudge"; mkdir -p "$uj"
usage_log() { # <file> <seconds the check's next report takes after a report of the shell>: own reports at 0..42, the shell's at 10 and 30, Stop at 42
    python3 - "$1" "$2" <<'PY'
import json, sys
path, gap = sys.argv[1], int(sys.argv[2])
def call(t, member, data):
    return json.dumps({"type": "method_call", "member": member, "timestamp-realtime": int((1000 + t) * 1e6), "payload": {"data": data}})
events = [(t, ["p2", "unit", "active"]) for t in range(43) if not any(s < t < s + gap for s in (10, 30))]
events += [(s + 0.5, ["p2", "", "active"]) for s in (10, 30)]
lines = [call(t, "ReportPresence", d) for t, d in sorted(events)] + [call(42.5, "Stop", ["other"]), call(42.5, "Stop", ["unit"])]
open(path, "w", newline="\n").write("\n".join(lines) + "\n")
PY
}
usage_log "$uj/quick.log" 1; usage_log "$uj/slow.log" 5; usage_log "$uj/blocked.log" 9
{ head -n 20 "$uj/quick.log"; tail -n 1 "$uj/quick.log" | sed 's/1042500000/1019500000/'; } > "$uj/short.log"
grep -v '"Stop"' "$uj/quick.log" > "$uj/nostop.log"
fj() { PATH="$shims:$PATH" bash "$here/vm-usage-check.sh" fgjudge "$uj/$1.log" unit 1043 "$2"; }
expect_contains "usage: what was told is counted" "$(fj quick 41)" "PASS: 41 s counted; the bus told 42 s in front until the Stop, 1 s something else (2 such report(s))"
expect_contains "usage: seconds the shell's reports took are explained by them" "$(fj slow 34)" "PASS: 34 s counted; the bus told 34 s in front"
expect_contains "usage: seconds no report explains FAIL (a player would lose them)" "$(fj quick 34)" "FAIL: 34 s counted; the bus told 42 s in front"
expect_contains "usage: more than was told FAILs" "$(fj slow 40)" "FAIL: 40 s counted"
expect_contains "usage: a run the shell mostly held proves nothing" "$(fj blocked 26)" "FAIL: this run proves nothing, under 30 s told"
expect_contains "usage: a short log proves nothing" "$(fj short 19)" "FAIL: this run proves nothing"
expect_contains "usage: a log without the Stop FAILs" "$(fj nostop 41)" "no Stop on the bus"
expect_contains "usage: no counted seconds FAIL" "$(fj quick "")" "FAIL: counted ''"
grep -q 'judged="$(fg_judge "$work/presence.log" "$inst" "$ended" "$n")"' "$here/vm-usage-check.sh" && grep -q 'monitor "$svc" > "$work/presence.log"' "$here/vm-usage-check.sh" \
    && pass "usage: the check judges its own run by the bus" || fail "vm-usage-check.sh: check does not judge by the monitor's log"

#@@ section play-vm-files
echo "== .play VM files (RUY-860) =="
# lib-samples.sh's clean-up removes the build outputs of the named samples only, and
# scripts/ci-samples-linux.sh and scripts/play-vm-files.sh both use it (no second copy).
source "$here/lib-samples.sh"
root="$tmp/samples-root"
for s in hello-play-native hello-play-wine; do
    mkdir -p "$root/samples/$s/package/payload"
    touch "$root/samples/$s/package/play.json" "$root/samples/$s/package/play.files" "$root/samples/$s/package/play.sig" "$root/samples/$s/$s.play.zip" "$root/samples/$s/package/payload/game"
done
samples_clean_outputs "$root" hello-play-native
left="$(cd "$root" && find samples -type f | sort | tr '\n' ' ')"
expect_contains "samples_clean_outputs: the named sample keeps its sources" "$left" "samples/hello-play-native/package/play.json"
[ "$(cd "$root" && find samples/hello-play-native -type f | wc -l)" = 1 ] && pass "samples_clean_outputs: payload, play.files, play.sig and the zip of the named sample are gone" || fail "samples_clean_outputs: left $left"
# The stamps (RUY-2168): what a file was built from, as sha256sum reads it back; ruya-pack's sources are cargo's own list.
mkdir -p "$root/services/ruya-pack/src" "$root/services/ruya-ids/src" "$root/image" "$root/rel" "$root/out"
(cd "$root" && for f in rust-toolchain.toml services/Cargo.toml services/Cargo.lock services/ruya-pack/Cargo.toml services/ruya-pack/src/main.rs services/ruya-ids/Cargo.toml services/ruya-ids/src/lib.rs image/systems.toml; do echo "$f" > "$f"; done)
echo "$root/rel/ruya-pack: $root/services/ruya-ids/src/lib.rs $root/services/ruya-pack/src/../../../image/systems.toml $root/services/ruya-pack/src/main.rs" > "$root/rel/ruya-pack.d"
got="$(RUYA_PACK="$root/rel/ruya-pack" samples_pack_sources "$root" | sort | tr '\n' ' ')"
[ "$got" = "image/systems.toml rust-toolchain.toml services/Cargo.lock services/Cargo.toml services/ruya-ids/Cargo.toml services/ruya-ids/src/lib.rs services/ruya-pack/Cargo.toml services/ruya-pack/src/main.rs " ] \
    && pass "samples_pack_sources: cargo's list, the crates' manifests, the lock file and the toolchain" || fail "samples_pack_sources: $got"
RUYA_PACK="$root/rel/none" samples_pack_sources "$root" >/dev/null 2>&1 && fail "samples_pack_sources: no list of cargo's was accepted" || pass "samples_pack_sources: without cargo's list it fails"
samples_stamp "$root" "$root/out/zip" samples/hello-play-native image/systems.toml
[ "$(cut -c67- "$root/out/zip.sources" | tr '\n' ' ')" = "image/systems.toml samples/hello-play-native/package/play.json " ] && (cd "$root" && sha256sum -c --quiet "$root/out/zip.sources") \
    && pass "samples_stamp: every source with its hash" || fail "samples_stamp: $(cat "$root/out/zip.sources")"
samples_stamp "$root" "$root/out/none" samples/no-such image/systems.toml 2>/dev/null; [ ! -e "$root/out/none.sources" ] && pass "samples_stamp: a source that is not there, no stamp" || fail "samples_stamp: wrote $(cat "$root/out/none.sources")"
expect_contains "samples_clean_outputs: another sample is untouched" "$left" "samples/hello-play-wine/hello-play-wine.play.zip"
[ "$(grep -l 'samples_clean_outputs' "$here/ci-samples-linux.sh" "$here/play-vm-files.sh" | wc -l)" = 2 ] && pass "ci-samples-linux.sh and play-vm-files.sh share samples_clean_outputs" || fail "the sample clean-up is not shared"
! grep -q 'rm -rf "\$p/package' "$here/ci-samples-linux.sh" "$here/play-vm-files.sh" && pass "no copy of the sample clean-up outside lib-samples.sh" || fail "a copy of the sample clean-up"
grep -q 'trap .samples_clean_outputs' "$here/play-vm-files.sh" && grep -q 'output/play-vm' "$here/play-vm-files.sh" && pass "play-vm-files.sh cleans up on exit and writes output/play-vm" || fail "play-vm-files.sh: no clean-up trap or wrong folder"

# The whole script in a fake repo, with a fake cargo and fake sample builds: each file's list names what it was built from.
pv="$tmp/pv-root"; mkdir -p "$pv/bin" "$pv/scripts" "$pv/services/ruya-pack/src" "$pv/samples/hello-game/src"
cp "$here/play-vm-files.sh" "$here/lib-samples.sh" "$pv/scripts/"
for s in hello-play-native hello-play-wine; do
    mkdir -p "$pv/samples/$s/package"; echo "$s" > "$pv/samples/$s/package/play.json"
    printf 'cd "$(dirname "$0")" && mkdir -p package/payload && echo built > package/payload/game && echo zip > %s.play.zip\n' "$s" > "$pv/samples/$s/build.sh"
done
(cd "$pv" && for f in rust-toolchain.toml services/Cargo.toml services/Cargo.lock services/ruya-pack/Cargo.toml services/ruya-pack/src/main.rs samples/hello-game/src/main.c; do echo "$f" > "$f"; done)
cat > "$pv/bin/cargo" <<'EOF'
#!/bin/bash
mkdir -p "$CARGO_TARGET_DIR/release"; printf '#!/bin/sh\n' > "$CARGO_TARGET_DIR/release/ruya-pack"; chmod +x "$CARGO_TARGET_DIR/release/ruya-pack"
echo "$CARGO_TARGET_DIR/release/ruya-pack: $PWD/ruya-pack/src/main.rs" > "$CARGO_TARGET_DIR/release/ruya-pack.d"
EOF
chmod +x "$pv/bin/cargo"
out="$(env -u CARGO_TARGET_DIR PATH="$pv/bin:$PATH" MINGW_CC=true MINGW_CC32=true bash "$pv/scripts/play-vm-files.sh" 2>&1)"; rc=$?
pvlist() { (cd "$pv" && sha256sum -c --quiet "output/play-vm/$1.sources" 2>&1 && cut -c67- "output/play-vm/$1.sources" | tr '\n' ' '); }
pvwant() { printf '%s\n' rust-toolchain.toml scripts/lib-samples.sh scripts/play-vm-files.sh services/Cargo.lock services/Cargo.toml services/ruya-pack/Cargo.toml services/ruya-pack/src/main.rs "$@" | sort | tr '\n' ' '; }
[ "$rc" = 0 ] && [ "$(pvlist ruya-pack)" = "$(pvwant)" ] && pass "play-vm-files: ruya-pack.sources lists its sources, the toolchain and the build scripts" || fail "play-vm-files: exit $rc, ruya-pack.sources: $(pvlist ruya-pack), out: $out"
got="$(pvlist hello-play-native.play.zip)"
[ "$got" = "$(pvwant samples/hello-game/src/main.c samples/hello-play-native/build.sh samples/hello-play-native/package/play.json)" ] && pass "play-vm-files: the native package's list adds the sample and its game, not what the build left" || fail "play-vm-files: hello-play-native.play.zip.sources: $got"
got="$(pvlist hello-play-wine.play.zip)"
[ "$got" = "$(pvwant samples/hello-play-wine/build.sh samples/hello-play-wine/package/play.json)" ] && pass "play-vm-files: the Windows package's list adds its sample" || fail "play-vm-files: hello-play-wine.play.zip.sources: $got"

#@@ section sample-vm-files
echo "== C sample VM files (RUY-1531) =="
# scripts/sample-vm-files.sh in a fake repo (a copy of the script, two sample folders) with a fake make that writes the
# target and a fake cc and pkg-config: the files it writes, what it leaves behind, and the one-line reasons.
sv="$tmp/sv-root"; svb="$tmp/sv-bin"
mkdir -p "$sv/scripts" "$sv/samples/rom-reader" "$sv/samples/chip8" "$svb"
cp "$here/sample-vm-files.sh" "$here/lib-samples.sh" "$sv/scripts/"
echo source > "$sv/samples/rom-reader/Makefile"; echo source > "$sv/samples/chip8/Makefile"
cat > "$svb/make" <<'EOF'
#!/bin/bash
[ "$1" = -C ] || exit 2
dir=$2; target=$3
case "$target" in
    clean) rm -f "$dir/rom-reader" "$dir/chip8" ;;
    "${FAKE_MAKE_FAIL:-none}") echo "make: *** $target failed"; exit 2 ;;
    *) printf '#!/bin/sh\n' > "$dir/$target"; chmod +x "$dir/$target" ;;   # a shebang: a Windows host sees no other file as executable
esac
EOF
cat > "$svb/pkg-config" <<'EOF'
#!/bin/bash
[ "$1" = --exists ] && [ "$2" != "${FAKE_PKG_MISSING:-none}" ]
EOF
printf '#!/bin/bash\nexit 0\n' > "$svb/cc"
chmod +x "$svb/make" "$svb/pkg-config" "$svb/cc"
svrun() { (cd "$sv" && PATH="$svb:$PATH" "$@" bash "$sv/scripts/sample-vm-files.sh" 2>&1); }
svleft() { (cd "$sv" && find samples -type f ! -name Makefile | tr '\n' ' '); }
out="$(svrun env)"; rc=$?
[ "$rc" = 0 ] && [ -s "$sv/output/sample-vm/rom-reader" ] && [ -s "$sv/output/sample-vm/chip8" ] && pass "sample-vm-files: writes output/sample-vm/rom-reader and chip8" || fail "sample-vm-files: exit $rc, files: $(ls "$sv/output/sample-vm" 2>&1), out: $out"
for s in rom-reader chip8; do
    [ "$(cut -c67- "$sv/output/sample-vm/$s.sources" | tr '\n' ' ')" = "samples/$s/Makefile scripts/lib-samples.sh scripts/sample-vm-files.sh " ] && (cd "$sv" && sha256sum -c --quiet "output/sample-vm/$s.sources") \
        && pass "sample-vm-files: $s.sources lists its sources and the build scripts, not what the build left" || fail "sample-vm-files: $s.sources: $(cat "$sv/output/sample-vm/$s.sources" 2>&1)"
done
[ -x "$sv/output/sample-vm/rom-reader" ] && pass "sample-vm-files: the copies keep the exec bit" || fail "sample-vm-files: rom-reader is not executable"
[ -z "$(svleft)" ] && ! ls "$sv/output/sample-vm" | grep -q log && pass "sample-vm-files: make clean ran in both sample folders, no build log is left" || fail "sample-vm-files: left $(svleft)"
rm -rf "$sv/output"
out="$(svrun env CC=no-such-cc-ruya)"; rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && pass "sample-vm-files: no compiler exits 1 with one line" || fail "sample-vm-files: no compiler: exit $rc, out: $out"
expect_contains "sample-vm-files: the line names the compiler" "$out" "no no-such-cc-ruya"
[ ! -e "$sv/output/sample-vm/rom-reader" ] && pass "sample-vm-files: no compiler builds nothing" || fail "sample-vm-files: no compiler wrote a binary"
out="$(svrun env FAKE_PKG_MISSING=sdl3)"; rc=$?
[ "$rc" = 1 ] && [ "$(printf '%s\n' "$out" | wc -l)" = 1 ] && pass "sample-vm-files: no SDL3 exits 1 with one line" || fail "sample-vm-files: no sdl3: exit $rc, out: $out"
expect_contains "sample-vm-files: the line names the module" "$out" "finds no sdl3"
# chip8 fails after rom-reader was built: rom-reader stays usable, a stale chip8 is gone, the sample folders are clean.
mkdir -p "$sv/output/sample-vm"; printf 'old' > "$sv/output/sample-vm/chip8"; printf 'old' > "$sv/output/sample-vm/chip8.sources"
out="$(svrun env FAKE_MAKE_FAIL=chip8)"; rc=$?
[ "$rc" = 1 ] && [ -s "$sv/output/sample-vm/rom-reader" ] && [ ! -e "$sv/output/sample-vm/chip8" ] && [ ! -e "$sv/output/sample-vm/chip8.sources" ] && pass "sample-vm-files: a failed chip8 build keeps rom-reader and removes a stale chip8" || fail "sample-vm-files: chip8 failure: exit $rc, files: $(ls "$sv/output/sample-vm" 2>&1)"
expect_contains "sample-vm-files: the failure names the sample" "$out" "samples/chip8 chip8 failed"
[ -z "$(svleft)" ] && pass "sample-vm-files: a failed build still cleans the sample folders" || fail "sample-vm-files: after a failure left $(svleft)"
# the one place that builds them is the one the queue names
grep -q 'trap clean EXIT' "$here/sample-vm-files.sh" && grep -q 'output/sample-vm' "$here/sample-vm-files.sh" && pass "sample-vm-files.sh cleans up on exit and writes output/sample-vm" || fail "sample-vm-files.sh: no clean-up trap or wrong folder"

#@@ section runner-play
echo "== vm-runner-check.sh: the Play platform on /usr (RUY-34) =="
# A fake image under $rr: the real tmpfiles file, a launcher, one Proton and one Wine runner, ruya-pack and
# readlink fakes.
rr="$tmp/runner-root"; rsh="$tmp/runner-shims"; mkdir -p "$rsh" "$rr/usr/lib/tmpfiles.d" "$rr/var/tmp"
cp "$here/../image/rootfs/usr/lib/tmpfiles.d/ruya-play-platform.conf" "$rr/usr/lib/tmpfiles.d/"
rp="$rr/usr/lib/ruyaos/play"; rt="$rp/runners/ProtonGE11"
mkdir -p "$rp/launcher/bin" "$rt/files/lib/wine/x86_64-windows"
cat > "$rp/launcher/bin/ruya-play-launch" <<'SHIMEOF'
#!/bin/sh
echo "ruya-play-launch: ${FAKE_LAUNCH_SAYS:-This game's play.files cannot be read (no file); reinstall it. [package.read_failed]}" >&2
exit "${FAKE_LAUNCH_STATUS:-125}"
SHIMEOF
chmod +x "$rp/launcher/bin/ruya-play-launch"
hash_ok="$(printf 'ab%.0s' $(seq 32))"
printf '%s\n' "$hash_ok" > "$rt/.ruya-runner-hash"
# The Wine runner (RUY-37): its runner.json names the loader; bin/wine prints the words after /c echo
# (CR LF) of a 64- or 32-bit cmd.exe that is there when WINEPREFIX is set, nothing when "silent" is in
# the runner's folder.
rw="$rp/runners/Wine11"
mkdir -p "$rw/bin" "$rw/lib/wine/x86_64-windows" "$rw/lib/wine/i386-windows"
: > "$rw/lib/wine/x86_64-windows/cmd.exe"; : > "$rw/lib/wine/i386-windows/cmd.exe"
printf '{"format": 1, "family": "wine", "kind": "wine", "version": "wine-11.0", "arch": "x86_64",\n "entry": {"wine": "bin/wine", "wineserver": "bin/wineserver"}}\n' > "$rw/runner.json"
printf '%s\n' "$hash_ok" > "$rw/.ruya-runner-hash"
cat > "$rw/bin/wine" <<'SHIMEOF'
#!/bin/sh
[ -e "$(dirname "$0")/../silent" ] && exit 0
[ -n "$WINEPREFIX" ] && [ -f "$1" ] || exit 3
case "$1" in */x86_64-windows/cmd.exe | */i386-windows/cmd.exe) ;; *) exit 4 ;; esac
[ "$2" = /c ] && [ "$3" = echo ] || exit 5
shift 3
printf '%s\r\n' "$*"
SHIMEOF
printf '#!/bin/sh\nexit 0\n' > "$rw/bin/wineserver"
chmod +x "$rw/bin/wine" "$rw/bin/wineserver"
# ruya-session app-run --x11 <app id> (RUY-980, RUY-1481): what app-run does for the check, without an X server:
# it refuses without NOTIFY_SOCKET, needs a runtime directory it may use and the profile's Wayland socket name,
# and with the file "no-display" next to it it fails as the real one does when the satellite does not start (log
# line, exit 203). Otherwise it runs `flatpak run --device=input --instance-id-fd=3 <app id>` (the check's own
# `flatpak` in front of PATH) with DISPLAY and XAUTHORITY and without WAYLAND_DISPLAY, takes the id the run wrote
# on descriptor 3 (none or not digits: the start fails, exit 203) and says READY with it: here into the file
# $NOTIFY_SOCKET, which the python3 shim below hands on as notify_wrap_py would (this host's python has no
# AF_UNIX). With the file "abs-flatpak" it starts the X server (logs "runs on display") but runs something else
# than the PATH's flatpak, as an app-run that called /usr/bin/flatpak would.
mkdir -p "$rr/usr/bin"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$rr/usr/bin/ruya-session" <<'SHIMEOF'
#!/bin/sh
[ "$1" = app-run ] && [ "$2" = --x11 ] && [ "$3" = @FIXTURE_NS@.RunnerCheck ] && [ "$#" = 3 ] || { echo "ruya-session: usage: app-run [--x11] <app id>" >&2; exit 2; }
[ -n "${NOTIFY_SOCKET:-}" ] || { echo "ruya-session app-run: NOTIFY_SOCKET is not set: app-run runs only as the main process of a Type=notify launch unit" >&2; exit 2; }
[ -d "${XDG_RUNTIME_DIR:-/nonexistent}" ] && [ -n "${WAYLAND_DISPLAY:-}" ] || { echo "ruya-session app-run: $3: launch failed, no runtime dir or Wayland display" >&2; exit 203; }
[ -e "$(dirname "$0")/no-display" ] && { echo "ruya-session app-run: $3: launch failed, no X server" >&2; exit 203; }
unset WAYLAND_DISPLAY
DISPLAY=:77; XAUTHORITY="$XDG_RUNTIME_DIR/Xauthority"; export DISPLAY XAUTHORITY
echo "ruya-session app-run: $3 runs on display $DISPLAY" >&2
[ -e "$(dirname "$0")/abs-flatpak" ] && exec true
flatpak run --device=input --instance-id-fd=3 "$3" 3>"$XDG_RUNTIME_DIR/instance-id"; rc=$?
id="$(cat "$XDG_RUNTIME_DIR/instance-id")"
case "$id" in '' | *[!0-9]*) echo "ruya-session app-run: $3: flatpak gave no instance id; the start fails" >&2; exit 203 ;; esac
# With the file "no-ready" next to it, it says nothing (as an app-run that never told its manager).
[ -e "$(dirname "$0")/no-ready" ] || printf 'READY=1\nSTATUS=instance=%s' "$id" > "$NOTIFY_SOCKET"
exit "$rc"
SHIMEOF
chmod +x "$rr/usr/bin/ruya-session"
# busctl get-property ... ActiveProfile: the signed-in profile $FAKE_ACTIVE (default p1; empty = nobody), as
# `s "p1"`; every other call is the shared fake busctl.
cat > "$rsh/busctl" <<'SHIMEOF'
#!/bin/sh
case "$*" in *get-property*ActiveProfile*) printf 's "%s"\n' "${FAKE_ACTIVE-p1}"; exit 0 ;; esac
exec "$FAKE_SHARED_SHIMS/busctl" "$@"
SHIMEOF
chmod +x "$rsh/busctl"
# proton: with a display (DISPLAY, no WAYLAND_DISPLAY: Wine's Wayland driver is refused by the compositor) and
# both STEAM_COMPAT_* folders, SteamAppId, SteamGameId and PWD set, it does what Proton does with CREATE_NEW_CONSOLE:
# cmd.exe's `echo <words>>Z:\path` writes the words and CR LF to the file, and nothing reaches stdout. Without
# a display it waits (here: exits 124 as `timeout` does). The file "silent" next to it writes nothing; "stdout"
# prints the words to stdout instead of the file (what the check used to read).
cat > "$rt/proton" <<'PYEOF'
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
if os.path.exists(os.path.join(here, "silent")):
    sys.exit(0)
# (Git Bash hands a native python the argument /c as C:/)
assert sys.argv[1] == "waitforexitandrun" and sys.argv[2].endswith("cmd.exe") and sys.argv[3] in ("/c", "C:/"), sys.argv
assert os.environ.get("STEAM_COMPAT_DATA_PATH"), os.environ
assert os.path.isdir(os.environ.get("STEAM_COMPAT_CLIENT_INSTALL_PATH", "")), os.environ
# What protonfixes needs outside Steam (RUY-969): it reads PWD without a fallback and fails on a game id
# parsed from a compat path without digits. A real run checks it for real (vm-runner-check.sh check).
assert os.environ.get("SteamAppId") == "0" and os.environ.get("SteamGameId") == "0", os.environ
assert os.path.samefile(os.environ.get("PWD", "/nonexistent"), os.getcwd()), (os.environ.get("PWD"), os.getcwd())
# What Wine needs and a console window too (RUY-980): a display, a runtime directory, no Wayland socket.
if not os.environ.get("DISPLAY") or not os.path.isdir(os.environ.get("XDG_RUNTIME_DIR", "")) or "WAYLAND_DISPLAY" in os.environ:
    sys.stderr.write("fake proton: no usable display, waiting for ever\n")
    sys.exit(124)
words, _, target = sys.argv[4].partition(">")
assert words.startswith("echo ") and target.startswith("Z:"), sys.argv
if os.path.exists(os.path.join(here, "stdout")):
    sys.stdout.write(words[5:] + "\r\n")
else:
    # Z:\<path> is <path> with / for \ (the shell's path, which `sh` resolves on every host).
    subprocess.run(["sh", "-c", 'printf "%s\\r\\n" "$1" > "$2"', "sh", words[5:], target[2:].replace("\\", "/")], check=True)
PYEOF
# readlink: the links of $FAKE_LINKS ("<path> <target>" lines).
cat > "$rsh/readlink" <<'SHIMEOF'
#!/bin/sh
while read -r p t; do [ "$p" = "$1" ] && { echo "$t"; exit 0; }; done < "$FAKE_LINKS"
exit 1
SHIMEOF
# ruya-pack runner-check: ok with $FAKE_PACK_HASH (the kind and version of a runner.json there, else
# GE-Proton's), or refused.
cat > "$rsh/ruya-pack" <<'SHIMEOF'
#!/bin/sh
if [ -n "${FAKE_PACK_REFUSE:-}" ]; then echo '{"ok": false, "problems": [{"code": "runner.unknown_key"}]}'; exit 1; fi
kind=proton; version=GE-Proton11-13
if [ -f "$2/runner.json" ]; then
    kind="$(sed -n 's/.*"kind": *"\([a-z]*\)".*/\1/p' "$2/runner.json")"
    version="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$2/runner.json")"
fi
echo "{\"hash\": \"$FAKE_PACK_HASH\", \"runner\": {\"version\": \"$version\", \"kind\": \"$kind\"}, \"ok\": true}"
SHIMEOF
# python3: the check's notify_wrap_py (`-I -c <script> <socket> <out> <command...>`) runs the command and hands on
# what the fake app-run wrote to its "socket" (a plain file: AF_UNIX datagrams are not on every host); anything
# else is the real python.
cat > "$rsh/python3" <<SHIMEOF
#!/bin/sh
case "\$*" in *SOCK_DGRAM*)
    shift 3; sock="\$1"; out="\$2"; shift 2
    "\$@"; rc=\$?
    if [ -f "\$sock" ]; then cp "\$sock" "\$out"; else : > "\$out"; fi
    exit "\$rc" ;;
esac
exec "$realpy" "\$@"
SHIMEOF
printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@"\n' > "$rsh/unshare"
printf '#!/bin/sh\nexit 0\n' > "$rsh/chown"
# ls -Z <file>: the SELinux label the image's policy gives the runners (RUY-999); $FAKE_LABEL changes it.
cat > "$rsh/ls" <<'SHIMEOF'
#!/bin/sh
[ "$1" = -Z ] && { printf '%s %s\n' "${FAKE_LABEL-system_u:object_r:textrel_shlib_t:s0}" "$2"; exit 0; }
exec /usr/bin/ls "$@"
SHIMEOF
chmod +x "$rsh"/*
mkdir -p "$rt/files/lib/wine/i386-windows"
: > "$rt/files/lib/wine/i386-windows/ntdll.dll"; : > "$rw/lib/wine/i386-windows/ntdll.dll"
printf '%s %s\n' "$rr/var/lib/flatpak/extension/org.ruyaos.Play.Launcher/x86_64/1" /usr/lib/ruyaos/play/launcher \
    "$rr/var/lib/flatpak/extension/org.ruyaos.Play.Runner.ProtonGE11/x86_64/1" /usr/lib/ruyaos/play/runners/ProtonGE11     "$rr/var/lib/flatpak/extension/com.valvesoftware.Steam.CompatibilityTool.ProtonGE11/x86_64/stable" /usr/lib/ruyaos/play/runners/ProtonGE11 > "$tmp/links.good"
printf '%s %s\n' "$rr/var/lib/flatpak/extension/org.ruyaos.Play.Runner.Wine11/x86_64/1" /usr/lib/ruyaos/play/runners/Wine11 >> "$tmp/links.good"
grep -v Launcher "$tmp/links.good" > "$tmp/links.nolauncher"
sed 's#/usr/lib/ruyaos/play/runners/ProtonGE11$#/usr/lib/ruyaos/play/runners/Other#' "$tmp/links.good" > "$tmp/links.elsewhere"
rc_() { # <links file> [VAR=value ...]: the check against the fake image
    local links="$1"; shift
    env FAKE_LINKS="$links" FAKE_PACK_HASH="$hash_ok" FAKE_SHARED_SHIMS="$shims" RUYA_ROOT="$rr" "$@" \
        PATH="$rsh:$PATH" bash "$here/vm-runner-check.sh" check "$rsh/ruya-pack" 2>&1
}
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner: a good image passes" "$out" "vm-runner-check: all passed" || fail "runner: a good image: exit $rc, $out"
expect_contains "runner: the Windows program ran as the profile user" "$out" "ProtonGE11: cmd.exe printed RUYA_RUNNER_OK as ruya-p1 without network"
expect_contains "runner: it ran on the display ruya-session app-run --x11 made" "$out" "on display :77"
expect_contains "runner: app-run said READY with the id the check's flatpak gave on descriptor 3" "$out" "ok   app-run said READY=1 and STATUS=instance=4242"
expect_contains "runner: the hash is compared" "$out" "hash $hash_ok as recorded"
expect_contains "runner: the Wine runner's 64-bit program ran" "$out" "Wine11: x86_64 cmd.exe printed RUYA_RUNNER_OK as ruya-p1 without network"
expect_contains "runner: the Wine runner's 32-bit program ran" "$out" "Wine11: i386 cmd.exe printed RUYA_RUNNER_OK as ruya-p1 without network"
expect_contains "runner: GE-Proton's i386 ntdll.dll is textrel_shlib_t" "$out" "ok   ProtonGE11: files/lib/wine/i386-windows/ntdll.dll is labelled system_u:object_r:textrel_shlib_t:s0"
expect_contains "runner: Wine's i386 ntdll.dll is textrel_shlib_t" "$out" "ok   Wine11: lib/wine/i386-windows/ntdll.dll is labelled"
out="$(rc_ "$tmp/links.good" FAKE_LABEL=system_u:object_r:lib_t:s0)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a runner DLL labelled lib_t FAILs (RUY-999)" "$out" "FAIL ProtonGE11: files/lib/wine/i386-windows/ntdll.dll is labelled 'system_u:object_r:lib_t:s0', not textrel_shlib_t" || fail "runner: lib_t label: exit $rc, $out"
# A wine or proton runner without an i386 ntdll.dll is a FAIL naming it, never a silent skip (RUY-1005); other kinds are not checked.
mv "$rw/lib/wine/i386-windows/ntdll.dll" "$tmp/ntdll.keep"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a Wine runner with no i386 ntdll.dll FAILs" "$out" "FAIL Wine11: a wine runner with no i386-windows/ntdll.dll" || fail "runner: no ntdll.dll: exit $rc, $out"
mv "$tmp/ntdll.keep" "$rw/lib/wine/i386-windows/ntdll.dll"
mv "$rt/files/lib/wine/i386-windows/ntdll.dll" "$tmp/ntdll.keep"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a Proton runner with no i386 ntdll.dll FAILs" "$out" "FAIL ProtonGE11: a proton runner with no i386-windows/ntdll.dll" || fail "runner: no ntdll.dll (proton): exit $rc, $out"
mv "$tmp/ntdll.keep" "$rt/files/lib/wine/i386-windows/ntdll.dll"
ro="$rp/runners/Tool"; mkdir -p "$ro"
printf '{"kind": "tool", "version": "1"}
' > "$ro/runner.json"; printf '%s
' "$hash_ok" > "$ro/.ruya-runner-hash"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 0 ] && ! printf '%s' "$out" | grep -q 'Tool: a ' && pass "runner: a runner of another kind needs no ntdll.dll" || fail "runner: another kind: exit $rc, $out"
rm -rf "$ro"
out="$(rc_ "$tmp/links.nolauncher")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a missing launcher link FAILs" "$out" "FAIL /var/lib/flatpak/extension/org.ruyaos.Play.Launcher/x86_64/1 is 'no link'" || fail "runner: a missing link: exit $rc"
out="$(rc_ "$tmp/links.elsewhere")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a link to another folder FAILs" "$out" "is '/usr/lib/ruyaos/play/runners/Other', not a link to the folder" || fail "runner: a wrong link: exit $rc"
out="$(rc_ "$tmp/links.good" FAKE_PACK_HASH="$(printf 'cd%.0s' $(seq 32))")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a hash that is not the recorded one FAILs" "$out" "FAIL ProtonGE11: runner-check ok=yes" || fail "runner: a hash mismatch: exit $rc"
out="$(rc_ "$tmp/links.good" FAKE_PACK_REFUSE=1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a refused runner.json FAILs" "$out" "FAIL ProtonGE11: runner-check ok=no" || fail "runner: a refused runner: exit $rc"
out="$(rc_ "$tmp/links.good" FAKE_LAUNCH_SAYS="something else")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a launcher that does not refuse in its own words FAILs" "$out" "FAIL the launcher outside a sandbox" || fail "runner: the launcher's answer: exit $rc"
out="$(rc_ "$tmp/links.good" FAKE_LAUNCH_STATUS=1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a launcher that ends its own failure with 1, which a package may declare, FAILs (ADR-060)" "$out" "FAIL the launcher outside a sandbox: exit 1" || fail "runner: the launcher's status: exit $rc"
# The label comes from the image's policy (RUY-999): the module has the file context and the Containerfile loads it.
grep -qF '(filecon "/usr/lib/ruyaos/play/runners(/.*)?" file (system_u object_r textrel_shlib_t ((s0) (s0))))' "$here/../image/rootfs/usr/share/selinux/packages/ruyaos/ruya_play_runners.cil" && pass "ruya_play_runners.cil labels the runner trees textrel_shlib_t" || fail "ruya_play_runners.cil has no textrel_shlib_t file context for /usr/lib/ruyaos/play/runners"
grep -Eq '^[[:space:]]*&& semodule -i .* -i /usr/share/selinux/packages/ruyaos/ruya_play_runners\.cil' "$here/../image/Containerfile" && pass "the Containerfile loads ruya_play_runners.cil with semodule -i" || fail "the Containerfile does not load ruya_play_runners.cil"
! grep -q 'runners.list' "$here/vm-runner-check.sh" && pass "vm-runner-check.sh reads no runners.list (RUY-959: Library1 ListRunners)" || fail "vm-runner-check.sh still reads runners.list"
: > "$rt/silent"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: no marker from the Windows program FAILs" "$out" "FAIL ProtonGE11: cmd.exe through proton as ruya-p1" || fail "runner: the marker: exit $rc"
rm -f "$rt/silent"
# Proton's console window gets what cmd.exe echoes, not stdout (RUY-980): a marker on stdout only does not pass.
: > "$rt/stdout"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a marker on stdout and not in the file FAILs" "$out" "FAIL ProtonGE11: cmd.exe through proton as ruya-p1: exit 0, marker file ''" || fail "runner: the marker on stdout: exit $rc, $out"
rm -f "$rt/stdout"
# The signed-in profile gets no X server: a FAIL with the helper's words (never a SKIP, never the wait for Proton).
: > "$rr/usr/bin/no-display"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: no X server for the signed-in profile FAILs" "$out" "FAIL the signed-in profile ruya-p1 got no X server from ruya-session app-run --x11, so ProtonGE11's cmd.exe was not run" || fail "runner: no display: exit $rc, $out"
expect_contains "runner: the FAIL quotes the helper" "$out" "launch failed, no X server"
expect_lacks "runner: no display is not a SKIP" "$out" "SKIP"
expect_contains "runner: the Wine runner's check still ran without a display" "$out" "Wine11: x86_64 cmd.exe printed RUYA_RUNNER_OK as ruya-p1 without network"
rm -f "$rr/usr/bin/no-display"
# The helper started the X server but did not run flatpak from the PATH: not "no X server".
: > "$rr/usr/bin/abs-flatpak"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a helper that does not run flatpak from PATH FAILs" "$out" "FAIL app-run --x11 started an X server for ruya-p1 but did not run flatpak from PATH, so ProtonGE11's cmd.exe was not run" || fail "runner: abs flatpak: exit $rc, $out"
rm -f "$rr/usr/bin/abs-flatpak"
# app-run ran the program but never said READY with the instance id (RUY-1481): a FAIL, though the program ran.
: > "$rr/usr/bin/no-ready"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: an app-run that says no READY FAILs" "$out" "FAIL app-run did not say READY=1 and STATUS=instance=4242 to its notify socket" || fail "runner: no READY: exit $rc, $out"
expect_contains "runner: the program still ran without the READY" "$out" "ProtonGE11: cmd.exe printed RUYA_RUNNER_OK as ruya-p1 without network"
rm -f "$rr/usr/bin/no-ready"
grep -q 'NOTIFY_SOCKET="$data/notify"' "$here/vm-runner-check.sh" && grep -q 'python3 -I -c "$notify_wrap_py" "$data/notify" "$data/ready"' "$here/vm-runner-check.sh" \
    && pass "vm-runner-check.sh gives app-run a notify socket and keeps what it said" || fail "vm-runner-check.sh: app-run gets no notify socket from run_on_display"
# A missing helper is a broken image.
mv "$rr/usr/bin/ruya-session" "$rr/usr/bin/ruya-session.keep"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a missing helper FAILs" "$out" "FAIL $rr/usr/bin/ruya-session is missing: the image has no ruya-session app-run" || fail "runner: no helper: exit $rc, $out"
mv "$rr/usr/bin/ruya-session.keep" "$rr/usr/bin/ruya-session"
# The program runs as the signed-in profile, not the first one listed.
out="$(rc_ "$tmp/links.good" FAKE_ACTIVE=p2)"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner: the program runs as the signed-in profile" "$out" "ProtonGE11: cmd.exe printed RUYA_RUNNER_OK as ruya-p2 without network" || fail "runner: active profile: exit $rc, $out"
: > "$rw/silent"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: no marker through the Wine runner FAILs" "$out" "FAIL Wine11: x86_64 cmd.exe through bin/wine as ruya-p1" || fail "runner: the Wine marker: exit $rc"
rm -f "$rw/silent"
mv "$rw/lib/wine/i386-windows/cmd.exe" "$tmp/cmd32.keep"
out="$(rc_ "$tmp/links.good")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a Wine runner that cannot run a 32-bit program FAILs" "$out" "FAIL Wine11: i386 cmd.exe through bin/wine as ruya-p1" || fail "runner: the 32-bit program: exit $rc"
mv "$tmp/cmd32.keep" "$rw/lib/wine/i386-windows/cmd.exe"
out="$(rc_ "$tmp/links.good" FAKE_ACTIVE=)"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner: with nobody signed in the program step is a SKIP" "$out" "SKIP: no profile is signed in" || fail "runner: no profile: exit $rc, $out"
[ "$(grep -c 'run_on_display "\$user"' "$here/vm-runner-check.sh")" = 2 ] && grep -qF 'app-run --x11 ${fixture_ns}.RunnerCheck' "$here/vm-runner-check.sh" && pass "vm-runner-check.sh runs the Proton program and the sample through run_on_display (ruya-session app-run --x11), one copy" || fail "vm-runner-check.sh: the Proton program and the sample do not both go through run_on_display"
grep -q 'unshare -n runuser -u "$user"' "$here/vm-runner-check.sh" && pass "vm-runner-check.sh runs the program offline as the profile user" || fail "vm-runner-check.sh: the program does not run under unshare -n as the profile user"

echo "== vm-runner-check.sh steam: GE-Proton in Steam (RUY-35) =="
# Two Proton runners (the older is the newer folder name on purpose: the version in runner.json
# decides). Each carries GE-Proton's own compatibilitytool.vdf; Steam's extension point links to it.
steam_runner() { # <folder> <version> <tool>
    local t="$rp/runners/$1"
    mkdir -p "$t" "$rr/var/lib/flatpak/extension/com.valvesoftware.Steam.CompatibilityTool.$1/x86_64"
    printf '{"kind": "proton", "version": "%s"}\n' "$2" > "$t/runner.json"
    printf '"compatibilitytools"\n{\n  "compat_tools"\n  {\n    "%s"\n    {\n      "install_path" "."\n    }\n  }\n}\n' "$3" > "$t/compatibilitytool.vdf"
    ln -s "$t" "$rr/var/lib/flatpak/extension/com.valvesoftware.Steam.CompatibilityTool.$1/x86_64/stable"
}
steam_runner ProtonGE11 GE-Proton10-34 GE-Proton10-34
steam_runner ProtonGE12 GE-Proton11-13 GE-Proton11-13
sx="$rr/var/lib/flatpak/extension/com.valvesoftware.Steam.CompatibilityTool.ProtonGE12/x86_64"
steam_dir="$rr/home/ruya-p1/.var/app/com.valvesoftware.Steam/.local/share/Steam"
mkdir -p "$rr/var/lib/flatpak/app/com.valvesoftware.Steam" "$steam_dir/config"
touch "$steam_dir/steam.sh"
printf '#!/bin/sh\necho "ruya-p1:x:1001:1001::/home/ruya-p1:/bin/sh"\n' > "$rsh/getent"; chmod +x "$rsh/getent"
steam_cfg="$steam_dir/config/config.vdf"
steam_config() { # <tool name>: a config.vdf whose default is that tool, a "0" elsewhere after it
    printf '"InstallConfigStore"\n{\n\t"Software"\n\t{\n\t\t"Valve"\n\t\t{\n\t\t\t"Steam"\n\t\t\t{\n\t\t\t\t"CompatToolMapping"\n\t\t\t\t{\n\t\t\t\t\t"0"\n\t\t\t\t\t{\n\t\t\t\t\t\t"name"\t\t"%s"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t\t"Other"\n\t\t\t\t{\n\t\t\t\t\t"0"\n\t\t\t\t\t{\n\t\t\t\t\t\t"name"\t\t"not-this"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n' "$1" > "$steam_cfg"
}
sc_() { env RUYA_ROOT="$rr" PATH="$rsh:$PATH" bash "$here/vm-runner-check.sh" steam 2>&1; }
steam_config GE-Proton11-13
out="$(sc_)"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner steam: a good image passes" "$out" "vm-runner-check: all passed" || fail "runner steam: a good image: exit $rc, $out"
expect_contains "runner steam: the tool is listed" "$out" "ProtonGE12: Steam's extension point has the tool GE-Proton11-13"
expect_contains "runner steam: the newest runner is the one by version" "$out" "the newest Proton runner is ProtonGE12, tool GE-Proton11-13"
expect_contains "runner steam: the default is the newest tool" "$out" "ruya-p1: the default is GE-Proton11-13, the newest runner's tool"
expect_contains "runner steam: Steam's own files are required" "$out" "ruya-p1: Steam's own files are in"
steam_config GE-Proton10-34
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: an older tool as the default FAILs" "$out" "FAIL ruya-p1: the default is 'GE-Proton10-34', not GE-Proton11-13" || fail "runner steam: an older default: exit $rc"
steam_config proton_9
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: a tool the player chose FAILs too" "$out" "FAIL ruya-p1: the default is 'proton_9'" || fail "runner steam: a player's choice: exit $rc"
printf '"InstallConfigStore"\n{\n\t"Software"\n\t{\n\t\t"Valve"\n\t\t{\n\t\t\t"Steam"\n\t\t\t{\n\t\t\t\t"CompatToolMapping"\n\t\t\t\t{\n\t\t\t\t}\n\t\t\t\t"Other"\n\t\t\t\t{\n\t\t\t\t\t"0"\n\t\t\t\t\t{\n\t\t\t\t\t\t"name"\t\t"GE-Proton11-13"\n\t\t\t\t\t}\n\t\t\t\t}\n\t\t\t}\n\t\t}\n\t}\n}\n' > "$steam_cfg"
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: a 0 outside the mapping block is not read" "$out" "FAIL ruya-p1: the default is 'none'" || fail "runner steam: a 0 elsewhere: exit $rc"
: > "$steam_cfg"
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: no default FAILs" "$out" "FAIL ruya-p1: the default is 'none'" || fail "runner steam: no default: exit $rc"
steam_config GE-Proton11-13
rm "$steam_dir/steam.sh"
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: a config without Steam's own files FAILs" "$out" "FAIL ruya-p1: no steam.sh or ubuntu12_32" || fail "runner steam: no Steam files: exit $rc"
mkdir "$steam_dir/ubuntu12_32"
out="$(sc_)"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner steam: ubuntu12_32 does as well" "$out" "Steam's own files are in" || fail "runner steam: ubuntu12_32: exit $rc"
rm -f "$steam_cfg"
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: no profile that started Steam FAILs" "$out" "FAIL no profile has started Steam yet" || fail "runner steam: no config: exit $rc"
steam_config GE-Proton11-13
rm -rf "$sx/stable"
out="$(sc_)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner steam: a runner not linked for Steam FAILs" "$out" "FAIL ProtonGE12: no compatibilitytool.vdf" || fail "runner steam: no link: exit $rc"

echo "== vm-runner-check.sh sample: the developer guide's sample on the image (RUY-36) =="
# A stand-in for samples/hello-runner/run-windows.py (the real script execs the runner's shebang script,
# which a Windows host cannot do; its logic is samples/hello-runner/test_run_windows.py, run below). The
# check copies the script, runs it under `env -i` as the profile user and reads only what it prints and
# leaves, so the stand-in is told what to do by the file `sample-mode` next to the runners.
sample_py="$tmp/fake-run-windows.py"
cat > "$sample_py" <<'PYEOF'
import os, sys
mode = ""
try:
    with open(os.path.join(os.path.dirname(sys.argv[2]), "sample-mode"), encoding="utf-8") as f:
        mode = f.read().strip()
except OSError:
    pass
assert sys.argv[1] == "--runners" and sys.argv[3] == "--self-test", sys.argv
# Run on the display ruya-session app-run --x11 made (RUY-980): the real script refuses to start without one.
assert os.environ.get("DISPLAY") and "WAYLAND_DISPLAY" not in os.environ, os.environ
# The check starts the copy from the scratch folder it copied it to (RUY-969): the script sets PWD from
# its working folder, and that must be one the profile user can use.
assert os.path.samefile(os.getcwd(), os.path.dirname(os.path.abspath(__file__))), (os.getcwd(), __file__)
if mode != "norunner":
    print("hello-runner: using ProtonGE11 (GE-Proton11-13)")
if mode != "noprefix":
    os.makedirs(os.path.join(os.environ["XDG_DATA_HOME"], "proton", "pfx"), exist_ok=True)
if mode != "silent":
    print("RUYA_HELLO_RUNNER_OK")
sys.exit(1 if mode == "fail" else 0)
PYEOF
sm_() { # <script> [VAR=value ...]: the sample mode against the fake image
    local script="$1"; shift
    env FAKE_SHARED_SHIMS="$shims" RUYA_ROOT="$rr" "$@" PATH="$rsh:$PATH" bash "$here/vm-runner-check.sh" sample "$script" 2>&1
}
out="$(sm_ "$sample_py")"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner sample: a good run passes" "$out" "vm-runner-check: all passed" || fail "runner sample: a good run: exit $rc, $out"
expect_contains "runner sample: the runner is one of the image's" "$out" "the script took the runner ProtonGE11 from"
expect_contains "runner sample: the marker came from the runner as the profile user" "$out" "ProtonGE11: cmd.exe printed RUYA_HELLO_RUNNER_OK as ruya-p1 without network"
expect_contains "runner sample: the prefix is in the data folder" "$out" "the Proton prefix is in the app's data folder"
expect_contains "runner sample: app-run said READY with the instance id" "$out" "ok   app-run said READY=1 and STATUS=instance=4242"
for m in silent noprefix norunner fail; do
    echo "$m" > "$rp/sample-mode"
    out="$(sm_ "$sample_py")"; rc=$?
    case "$m" in
    silent) want="FAIL the sample as ruya-p1: exit 0" ;;
    noprefix) want="FAIL no Proton prefix at" ;;
    norunner) want="FAIL the script named no runner of the image" ;;
    fail) want="FAIL the sample as ruya-p1: exit 1" ;;
    esac
    [ "$rc" = 1 ] && expect_contains "runner sample: '$m' FAILs" "$out" "$want" || fail "runner sample: $m: exit $rc, $out"
done
rm -f "$rp/sample-mode"
out="$(sm_ "$tmp/no-such-script.py")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner sample: a missing script FAILs" "$out" "is not on the guest" || fail "runner sample: no script: exit $rc"
: > "$rr/usr/bin/no-display"
out="$(sm_ "$sample_py")"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner sample: no X server for the signed-in profile FAILs" "$out" "FAIL the signed-in profile ruya-p1 got no X server from ruya-session app-run --x11, so the sample was not run" || fail "runner sample: no display: exit $rc, $out"
expect_lacks "runner sample: no display is not a SKIP" "$out" "SKIP"
rm -f "$rr/usr/bin/no-display"
out="$(sm_ "$sample_py" FAKE_ACTIVE=)"; rc=$?
[ "$rc" = 0 ] && expect_contains "runner sample: with nobody signed in it is a SKIP" "$out" "SKIP: no profile is signed in: the sample was not run" || fail "runner sample: no profile: exit $rc, $out"
grep -q 'unshare -n runuser -u "$user" -- env -i' "$here/vm-runner-check.sh" && pass "vm-runner-check.sh runs the sample offline as the profile user" || fail "vm-runner-check.sh: the sample does not run under unshare -n as the profile user"
# The real script's own logic (the runner choice and the Proton argv and environment) on the host.
python3 -I "$here/../samples/hello-runner/test_run_windows.py" > "$tmp/sample-unit.log" 2>&1 && pass "samples/hello-runner/test_run_windows.py passes" || { cat "$tmp/sample-unit.log"; fail "samples/hello-runner/test_run_windows.py failed"; }

#@@ section install-runners
echo "== install-runners.sh: the image build's runner step (RUY-34) =="
ir="$tmp/install-runners"; ish="$tmp/install-shims"; mkdir -p "$ir/runners/ProtonGE11" "$ir/rel/GE-X/files" "$ish"
printf '#!/bin/sh\necho proton\n' > "$ir/rel/GE-X/proton"; chmod 0755 "$ir/rel/GE-X/proton"
echo data > "$ir/rel/GE-X/files/open.dll"; chmod 0666 "$ir/rel/GE-X/files/open.dll"
# A release without a licence text (as Kron4ek's Wine) first, then the same with its LICENSE (as GE-Proton).
(cd "$ir/rel" && tar -czf "$ir/release-nolicence.tar.gz" GE-X)
echo "the release's licence" > "$ir/rel/GE-X/LICENSE"
(cd "$ir/rel" && tar -czf "$ir/release.tar.gz" GE-X)
rsha="$(sha256sum "$ir/release.tar.gz" | cut -d' ' -f1)"
printf '# a comment\nurl=https://example.org/release.tar.gz\nsha256=%s\nroot=GE-X\n' "$rsha" > "$ir/runners/ProtonGE11/pin"
echo '{"format": 1}' > "$ir/runners/ProtonGE11/runner.json"
# curl -o <file> <url>: copies $FAKE_RELEASE. ruya-pack runner-check <dir> --write-hash.
cat > "$ish/curl" <<'SHIMEOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do [ "$1" = -o ] && { cp "$FAKE_RELEASE" "$2"; exit 0; }; shift; done
exit 1
SHIMEOF
cat > "$ish/ruya-pack" <<'SHIMEOF'
#!/bin/sh
[ "$1" = runner-check ] && [ "$3" = --write-hash ] && [ "$#" = 3 ] || exit 2
[ -f "$2/runner.json" ] || exit 1
printf 'ab\n' > "$2/.ruya-runner-hash"
SHIMEOF
chmod +x "$ish"/*
ir_() { env FAKE_RELEASE="$ir/release.tar.gz" PATH="$ish:$PATH" bash "$here/../image/play/install-runners.sh" "$@" 2>&1; }
out="$(ir_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" = 0 ] && [ -f "$ir/play/runners/ProtonGE11/proton" ] && [ -f "$ir/play/runners/ProtonGE11/runner.json" ] && pass "install-runners: fetch unpacks the pinned release with its runner.json" || fail "install-runners: fetch: exit $rc, $out"
[ -z "$(find "$ir/play/runners/ProtonGE11" ! -type l -perm /022)" ] && pass "install-runners: nothing it unpacks is group- or world-writable" || fail "install-runners: writable files left: $(find "$ir/play/runners/ProtonGE11" ! -type l -perm /022)"
out="$(ir_ check "$ish/ruya-pack" "$ir/play" "$ir/meta")"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$ir/meta/runners/ProtonGE11/.ruya-runner-hash")" = ab ] && pass "install-runners: check puts each runner's hash into the meta tree" || fail "install-runners: check: exit $rc, $out"
[ ! -e "$ir/meta/runners.list" ] && expect_contains "install-runners: check writes no runners.list and counts the runners (RUY-959)" "$out" "1 runner(s) checked" || fail "install-runners: check: $out"
mkdir -p "$ir/empty/runners"
out="$(ir_ check "$ish/ruya-pack" "$ir/empty" "$ir/meta-empty")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: check without a runner fails the build" "$out" "no runner in" || fail "install-runners: check of no runner: exit $rc, $out"
rm -rf "$ir/play"
printf 'url=https://example.org/r\nsha256=%s\nroot=GE-X\n' "$(printf '0%.0s' $(seq 64))" > "$ir/runners/ProtonGE11/pin"
out="$(ir_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: another SHA-256 fails the build" "$out" "is not the pinned release" || fail "install-runners: a wrong hash: exit $rc"
[ ! -e "$ir/play/runners/ProtonGE11" ] && pass "install-runners: nothing is unpacked from a release that is not the pinned one" || fail "install-runners: a wrong release was unpacked"
printf 'url=https://example.org/r\nsha256=%s\nroot=GE-X\nmirror=x\n' "$rsha" > "$ir/runners/ProtonGE11/pin"
out="$(ir_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: an unknown pin line fails the build" "$out" "unknown line: mirror=x" || fail "install-runners: an unknown pin line: exit $rc"
printf 'url=http://example.org/r\nsha256=%s\nroot=GE-X\n' "$rsha" > "$ir/runners/ProtonGE11/pin"
out="$(ir_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: a URL that is not https fails the build" "$out" "url is not https" || fail "install-runners: an http URL: exit $rc"
# RUY-920: the pin grammar is written once in Rust (Pin::parse); check_pin gives the same verdict on
# every shared fixture (good* accepted, bad* refused), the ones Rust tests read too.
pins="$here/../services/ruya-play-format/tests/fixtures/pins"
npins=0
for f in "$pins"/*.pin; do
    b="$(basename "$f")"; npins=$((npins + 1))
    out="$(bash "$here/../image/play/install-runners.sh" check-pin "$f" 2>&1)"; rc=$?
    case "$b" in
    good*) [ "$rc" = 0 ] && pass "install-runners: check_pin accepts $b" || fail "install-runners: check_pin refused $b: $out" ;;
    bad*) [ "$rc" != 0 ] && pass "install-runners: check_pin refuses $b" || fail "install-runners: check_pin accepted $b" ;;
    *) fail "install-runners: pin fixture $b is neither good* nor bad*" ;;
    esac
done
[ "$npins" -ge 12 ] || fail "install-runners: only $npins pin fixtures"
# RUY-1045: a pin is LF only; Pin::parse refuses any CR (Rust test a_crlf_pin_is_refused) and so does
# check_pin, counting the CR with tr (Git Bash drops it in grep, sed and $(...)). A CR byte cannot be a
# tracked fixture (lint-text.ps1), so the copies of good.pin with a CR are built here: on every line
# (CRLF), and on the url= or the root= line only (those pass the https:// and root tests, so only the CR refusal sees them).
for cr_on in '' 'url=' 'root='; do
    crlf="$ir/crlf.pin"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
        "$cr_on"*) printf '%s\r\n' "$line" ;;
        *) printf '%s\n' "$line" ;;
        esac
    done < "$pins/good.pin" > "$crlf"
    want="$(wc -l < "$pins/good.pin")"; [ -z "$cr_on" ] || want=1
    [ "$(tr -cd '\r' < "$crlf" | wc -c)" = "$want" ] || fail "install-runners: the CR fixture (${cr_on:-every line}) has $(tr -cd '\r' < "$crlf" | wc -c) CR, want $want"
    out="$(bash "$here/../image/play/install-runners.sh" check-pin "$crlf" 2>&1)"; rc=$?
    [ "$rc" != 0 ] && expect_contains "install-runners: check_pin refuses a pin with a CR (${cr_on:-every line})" "$out" "carriage return: the pin file is LF only" || fail "install-runners: check_pin accepted a pin with a CR (${cr_on:-every line}): $out"
done
# RUY-37: the pin folder's own files (licence texts) are laid over the release; none replaces a release
# file; a tree without a licence text fails the build.
nsha="$(sha256sum "$ir/release-nolicence.tar.gz" | cut -d' ' -f1)"
irn_() { env FAKE_RELEASE="$ir/release-nolicence.tar.gz" PATH="$ish:$PATH" bash "$here/../image/play/install-runners.sh" "$@" 2>&1; }
printf 'url=https://example.org/r\nsha256=%s\nroot=GE-X\n' "$nsha" > "$ir/runners/ProtonGE11/pin"
out="$(irn_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: a runner without a licence text fails the build" "$out" "ProtonGE11: no licence text at the runner's root" || fail "install-runners: no licence: exit $rc, $out"
rm -rf "$ir/play"
mkdir -p "$ir/runners/ProtonGE11/licences/zlib"
echo "LGPL text" > "$ir/runners/ProtonGE11/licences/COPYING.LIB"
echo "zlib text" > "$ir/runners/ProtonGE11/licences/zlib/LICENSE"
out="$(irn_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$ir/play/runners/ProtonGE11/licences/zlib/LICENSE")" = "zlib text" ] && [ -f "$ir/play/runners/ProtonGE11/licences/COPYING.LIB" ] && pass "install-runners: the pin folder's licences/ is installed into the runner's tree" || fail "install-runners: licences/: exit $rc, $out"
[ ! -e "$ir/play/runners/ProtonGE11/pin" ] && pass "install-runners: the pin file itself is not installed" || fail "install-runners: the pin was installed"
rm -rf "$ir/play"
echo "ours" > "$ir/runners/ProtonGE11/proton"
out="$(irn_ fetch "$ir/runners" "$ir/play")"; rc=$?
[ "$rc" != 0 ] && expect_contains "install-runners: a pin-folder file the release already has fails the build" "$out" "ProtonGE11: the release already has proton" || fail "install-runners: an overwrite: exit $rc, $out"
[ "$(cat "$ir/play/runners/ProtonGE11/proton" 2>/dev/null | tail -n 1)" = "echo proton" ] && pass "install-runners: the release's file is left as it was" || fail "install-runners: the release's proton was replaced"
rm -rf "$ir/play" "$ir/runners/ProtonGE11/proton" "$ir/runners/ProtonGE11/licences"
# RUY-1039: the pin folder's prune file deletes the release's files that shadow the runtime's libraries,
# before the runner hash is computed. A bad line, a glob that matches nothing and a glob that matches a
# folder fail the build; the prune file is not installed.
mkdir -p "$ir/rel/GE-X/files/lib/x86_64-linux-gnu" "$ir/rel/GE-X/files/lib/dir.so"
echo xk > "$ir/rel/GE-X/files/lib/x86_64-linux-gnu/libxk.so.0.0.9"
ln -s libxk.so.0.0.9 "$ir/rel/GE-X/files/lib/x86_64-linux-gnu/libxk.so.0"
echo keep > "$ir/rel/GE-X/files/lib/x86_64-linux-gnu/libkeep.so.1"
(cd "$ir/rel" && tar -czf "$ir/release-prune.tar.gz" GE-X)
psha="$(sha256sum "$ir/release-prune.tar.gz" | cut -d' ' -f1)"
irp_() { env FAKE_RELEASE="$ir/release-prune.tar.gz" PATH="$ish:$PATH" bash "$here/../image/play/install-runners.sh" "$@" 2>&1; }
printf 'url=https://example.org/r\nsha256=%s\nroot=GE-X\n' "$psha" > "$ir/runners/ProtonGE11/pin"
printf '# why\nfiles/lib/x86_64-linux-gnu/libxk.so*\n' > "$ir/runners/ProtonGE11/prune"
rm -rf "$ir/play"
out="$(irp_ fetch "$ir/runners" "$ir/play")"; rc=$?
pt="$ir/play/runners/ProtonGE11/files/lib/x86_64-linux-gnu"
[ "$rc" = 0 ] && [ ! -e "$pt/libxk.so.0.0.9" ] && [ ! -L "$pt/libxk.so.0" ] && pass "install-runners: the prune file's files are gone from the tree (a file and its link)" || fail "install-runners: prune: exit $rc, $out; left: $(ls "$pt" 2>&1)"
[ -f "$pt/libkeep.so.1" ] && [ -f "$ir/play/runners/ProtonGE11/proton" ] && pass "install-runners: a file no prune glob names stays" || fail "install-runners: prune removed a file it should keep"
expect_contains "install-runners: fetch says how many files it pruned" "$out" "pruned 2 file(s)"
[ ! -e "$ir/play/runners/ProtonGE11/prune" ] && pass "install-runners: the prune file itself is not installed" || fail "install-runners: the prune file was installed"
# The hash is computed after the prune: `check` hands ruya-pack the pruned tree.
cat > "$ish/ruya-pack" <<'SHIMEOF'
#!/bin/sh
[ "$1" = runner-check ] && [ "$3" = --write-hash ] && [ "$#" = 3 ] || exit 2
(cd "$2" && find . -name 'libxk*' | sort > "$FAKE_SEEN")
printf 'ab\n' > "$2/.ruya-runner-hash"
SHIMEOF
out="$(env FAKE_SEEN="$ir/seen.txt" PATH="$ish:$PATH" bash "$here/../image/play/install-runners.sh" check "$ish/ruya-pack" "$ir/play" "$ir/meta2" 2>&1)"; rc=$?
[ "$rc" = 0 ] && [ ! -s "$ir/seen.txt" ] && pass "install-runners: runner-check (the hash) sees the pruned tree" || fail "install-runners: check after the prune: exit $rc, $out; saw $(cat "$ir/seen.txt" 2>&1)"
for bad in 'files/../x' '/etc/passwd' 'files/nothing-here*' 'files/lib/*'; do
    rm -rf "$ir/play"
    printf '# why\n%s\n' "$bad" > "$ir/runners/ProtonGE11/prune"
    out="$(irp_ fetch "$ir/runners" "$ir/play")"; rc=$?
    case "$bad" in
    files/nothing-here*) want="matches nothing in the release" ;;
    files/lib/\*) want="matches the folder" ;;
    *) want="not a plain relative glob" ;;
    esac
    [ "$rc" != 0 ] && expect_contains "install-runners: the prune line '$bad' fails the build" "$out" "$want" || fail "install-runners: prune '$bad': exit $rc, $out"
done
# RUY-1039: check_prune gives the same verdict as Prune::parse on every shared fixture.
prunes="$here/../services/ruya-play-format/tests/fixtures/prunes"
nprunes=0
for f in "$prunes"/*.prune; do
    b="$(basename "$f")"; nprunes=$((nprunes + 1))
    out="$(bash "$here/../image/play/install-runners.sh" check-prune "$f" 2>&1)"; rc=$?
    case "$b" in
    good*) [ "$rc" = 0 ] && pass "install-runners: check_prune accepts $b" || fail "install-runners: check_prune refused $b: $out" ;;
    bad*) [ "$rc" != 0 ] && pass "install-runners: check_prune refuses $b" || fail "install-runners: check_prune accepted $b" ;;
    *) fail "install-runners: prune fixture $b is neither good* nor bad*" ;;
    esac
done
[ "$nprunes" -ge 12 ] || fail "install-runners: only $nprunes prune fixtures"
# A folder link in the release that leads out of the tree: the prune must not follow it (the file outside
# survives and the build fails).
mkdir -p "$ir/outside/lib" "$ir/rel2/GE-X"
echo outside > "$ir/outside/lib/libxk.so.0"
echo "the release's licence" > "$ir/rel2/GE-X/LICENSE"
printf '#!/bin/sh\n' > "$ir/rel2/GE-X/proton"
# MSYS: a real link on Windows too (Git Bash otherwise copies the folder); no effect on Linux.
MSYS=winsymlinks:nativestrict ln -s "$ir/outside" "$ir/rel2/GE-X/files"
(cd "$ir/rel2" && tar -czf "$ir/release-link.tar.gz" GE-X)
lsha="$(sha256sum "$ir/release-link.tar.gz" | cut -d' ' -f1)"
printf 'url=https://example.org/r\nsha256=%s\nroot=GE-X\n' "$lsha" > "$ir/runners/ProtonGE11/pin"
printf '# why\nfiles/lib/libxk.so*\n' > "$ir/runners/ProtonGE11/prune"
rm -rf "$ir/play"
out="$(env MSYS=winsymlinks:nativestrict FAKE_RELEASE="$ir/release-link.tar.gz" PATH="$ish:$PATH" bash "$here/../image/play/install-runners.sh" fetch "$ir/runners" "$ir/play" 2>&1)"; rc=$?
[ -L "$ir/rel2/GE-X/files" ] || fail "install-runners: the fixture could not make a folder link"
[ "$rc" != 0 ] && expect_contains "install-runners: a prune through a folder link that leaves the tree fails the build" "$out" "is outside the runner's tree" || fail "install-runners: prune through a link: exit $rc, $out"
[ -f "$ir/outside/lib/libxk.so.0" ] && pass "install-runners: the file outside the runner's tree survives the prune" || fail "install-runners: the prune deleted a file outside the tree"
rm -rf "$ir/play" "$ir/runners/ProtonGE11/prune"

#@@ section image-misc
echo "== check-image-manifest.sh: the Play platform's files have rows (RUY-34) =="
msh="$tmp/manifest-shims"; mkdir -p "$msh"
# podman run --rm <image> bash -c <script>: a documented leaf for dnf leaves, $FAKE_PLATFORM for the platform.
cat > "$msh/podman" <<'SHIMEOF'
#!/bin/sh
case "$*" in
*"dnf leaves"*) echo bootc ;;
*ruyaos/play*) printf '%b' "$FAKE_PLATFORM" ;;
*) exit 1 ;;
esac
SHIMEOF
chmod +x "$msh/podman"
out="$(FAKE_PLATFORM='ruya-play-launch\nProtonGE11\n' PATH="$msh:$PATH" bash "$here/check-image-manifest.sh" 2>&1)"; rc=$?
[ "$rc" = 0 ] && expect_contains "manifest: the launcher and ProtonGE11 are documented" "$out" "1 runner(s) and the launcher" || fail "manifest: a documented platform: exit $rc, $out"
out="$(FAKE_PLATFORM='ruya-play-launch\nProtonGE11\nWine99\n' PATH="$msh:$PATH" bash "$here/check-image-manifest.sh" 2>&1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "manifest: a runner without a row FAILs" "$out" "not in docs/image-packages.md: Wine99" || fail "manifest: an undocumented runner: exit $rc, $out"
out="$(FAKE_PLATFORM='ProtonGE11\n' PATH="$msh:$PATH" bash "$here/check-image-manifest.sh" 2>&1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "manifest: an image without the launcher FAILs" "$out" "has no /usr/lib/ruyaos/play/launcher/bin/ruya-play-launch" || fail "manifest: no launcher: exit $rc, $out"

echo "== build stage names (RUY-771) =="
source "$here/lib-stages.sh"
printf '%s\n' 'ARG X=1' 'FROM a/b:${X} AS one' 'RUN true' 'FROM c as Two' 'FROM d AS three-3' 'FROM quay.io/final:${X}' > "$tmp/Containerfile.stages"
got="$(ruya_stage_names "$tmp/Containerfile.stages" | tr '\n' ' ')"
[ "$got" = "one Two three-3 " ] && pass "stage names: 3 named, the final FROM skipped" || fail "stage names: '$got'"
real="$(ruya_stage_names "$here/../image/Containerfile" | tr '\n' ' ')"
expect_contains "stage names: real Containerfile" "$real" "shell-build services-build qt-dmabuf xwayland-satellite play-runners play-runners-check flatpak-platform first-party-tools first-party"
expect_lacks "stage names: no first-party-build stage (flatpak-builder runs in build.sh's pre-stage, RUY-1643)" "$real" "first-party-build"

# RUY-1014: webp_checks wants the plugin file and a journal without "Unsupported image format".
echo "== vm-play-check.sh: the WebP plugin (RUY-1014) =="
wp="$tmp/webp"; mkdir -p "$wp/bin"; : > "$wp/libqwebp.so"
printf '#!/bin/sh
printf "%%s" "$FAKE_JOURNAL"
' > "$wp/bin/journalctl"; chmod +x "$wp/bin/journalctl"
webp_run() { # <plugin path>
    ( fail=0; ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; }
      eval "$(sed -n '/^webp_checks() {/,/^}/p' "$here/vm-play-check.sh")"
      PATH="$wp/bin:$PATH" WEBP_PLUGIN="$1" webp_checks )
}
out="$(FAKE_JOURNAL='shell started' webp_run "$wp/libqwebp.so")"
expect_contains "webp: plugin and a clean journal" "$out" "PASS: the Qt WebP image plugin is installed"
expect_contains "webp: clean journal passes" "$out" "PASS: no Unsupported image format"
expect_lacks "webp: no FAIL when all is well" "$out" "FAIL"
out="$(FAKE_JOURNAL='qt.gui: card-540.webp: Unsupported image format' webp_run "$wp/libqwebp.so")"
expect_contains "webp: the journal line fails" "$out" "FAIL: the shell could not decode an image"
out="$(FAKE_JOURNAL='' webp_run "$wp/missing.so")"
expect_contains "webp: a missing plugin fails" "$out" "FAIL: the Qt WebP image plugin is missing"
[ "$(grep -c '^webp_checks$' "$here/vm-play-check.sh")" = 1 ] && pass "vm-play-check.sh check mode runs webp_checks" || fail "vm-play-check.sh check mode does not run webp_checks"
grep -q 'qt6-qtimageformats' "$here/../image/build/20-base.sh" && pass "20-base.sh installs qt6-qtimageformats" || fail "20-base.sh lacks qt6-qtimageformats"

# RUY-29: vm-update-check.sh `download` reads GetDownloadJob's record by key and the cached layers of each run
# from ruya-update's journal line, which must still be the line the service writes.
#@@ section update-state
echo "== vm-update-check.sh: the download job's record and journal lines (RUY-29) =="
uc() { bash "$here/vm-update-check.sh" parse "$@" | tr -d '\r'; }
rec='{"type":"sa{sv}","data":["ok",{"resumable":{"type":"b","data":false},"state":{"type":"s","data":"paused"},"bytes_done":{"type":"t","data":209715200},"id":{"type":"s","data":"os-1795435200"}}]}'
[ "$(echo "$rec" | uc job state)" = paused ] && pass "update parse: a key in any order" || fail "update parse: state is '$(echo "$rec" | uc job state)'"
[ "$(echo "$rec" | uc job resumable)" = false ] && pass "update parse: a boolean reads true/false" || fail "update parse: resumable is '$(echo "$rec" | uc job resumable)'"
[ "$(echo "$rec" | uc job bytes_done)" = 209715200 ] && pass "update parse: a number" || fail "update parse: bytes_done"
[ -z "$(echo '{"type":"sa{sv}","data":["ok",{}]}' | uc job state)" ] && pass "update parse: no job reads empty" || fail "update parse: an empty record gave a state"
journal='ruya-update: download os-1795435200: 59 layers (1067414334 bytes) here, 19 layers (2581035309 bytes) to fetch
ruya-update: download os-1795435100: 50 layers (1 bytes) here, 1 layers (1 bytes) to fetch
ruya-update: ignoring a progress line: bootc progress: EOF
ruya-update: download os-1795435200: 68 layers (1267414334 bytes) here, 10 layers (2381035309 bytes) to fetch'
[ "$(echo "$journal" | uc cached os-1795435200 | tr '\n' ' ')" = "59 68 " ] && pass "update parse: the cached layers of each run of one job" || fail "update parse: cached is '$(echo "$journal" | uc cached os-1795435200 | tr '\n' ' ')'"
grep -q '"ruya-update: download {}: {steps_cached} layers ({bytes_cached} bytes) here, {steps_total} layers ({bytes_total} bytes) to fetch"' "$here/../services/ruya-update/src/service.rs" \
    && pass "ruya-update still writes the journal line the download mode reads" || fail "ruya-update's download journal line changed: update cached_layers in vm-update-check.sh"

# RUY-1356: Store and Update check that their state files are 0600, with one function kept the same in
# both scripts; it runs here over a fake stat (the host's modes say nothing), and each call is there.
echo "== vm-store-check.sh / vm-update-check.sh: the state files are 0600 (RUY-1356) =="
pf_store="$(sed -n '/^private_files() {$/,/^}$/p' "$here/vm-store-check.sh")"
pf_update="$(sed -n '/^private_files() {$/,/^}$/p' "$here/vm-update-check.sh")"
[ -n "$pf_store" ] && [ "$pf_store" = "$pf_update" ] && grep -q 'stat -c %a "$f"' <<< "$pf_store" \
    && pass "private_files is the same stat -c %a check in vm-store-check.sh and vm-update-check.sh" \
    || fail "private_files differs between vm-store-check.sh and vm-update-check.sh (or is missing)"
for script in vm-store-check.sh vm-update-check.sh; do
    out="$(
        eval "$(sed -n '/^private_files() {$/,/^}$/p' "$here/$script")"
        ok() { echo "PASS: $*"; }
        bad() { echo "FAIL: $*"; }
        stat() { case "$3" in */private) echo 600 ;; */open) echo 644 ;; *) return 1 ;; esac; }
        private_files /s/private /s/open /s/missing
    )"
    [ "$out" = "PASS: /s/private is mode 0600
FAIL: /s/open is mode 644, not 600
FAIL: /s/missing is mode missing, not 600" ] && pass "$script: private_files passes 0600 and fails 644 and a missing file" \
        || fail "$script: private_files gave '$out'"
done
for want in 'private_files /var/lib/ruya-store/jobs' 'private_files /var/lib/ruya-store/downloads.json'; do
    grep -qxF "    $want" "$here/vm-store-check.sh" && pass "vm-store-check.sh checks: $want" || fail "vm-store-check.sh lacks: $want"
done
for want in 'private_files /var/lib/ruya-update/download_job' 'private_files /var/lib/ruya-update/downloads.json' \
    'private_files /var/lib/ruya-update/auto_restart /var/lib/ruya-update/last_check'; do
    grep -qxF "    $want" "$here/vm-update-check.sh" && pass "vm-update-check.sh checks: $want" || fail "vm-update-check.sh lacks: $want"
done
# The files those lines name are the services' own.
grep -q 'const JOB_FILE: &str = "download_job";' "$here/../services/ruya-update/src/service.rs" \
    && grep -q 'const LEDGER_FILE: &str = "downloads.json";' "$here/../services/ruya-update/src/service.rs" \
    && grep -q 'Some(dir.join("jobs"))' "$here/../services/ruya-store/src/main.rs" \
    && pass "the checked file names are the ones ruya-store and ruya-update write" \
    || fail "ruya-store or ruya-update renamed a state file: update private_files in the VM checks"

# RUY-1129: vm-platform-check.sh identity and deputy (ADR-022 decision 4): the door's capabilities, the
# helper's socket and bounding set (configured and live), its answer to the door's user and its refusal of
# root and of a profile user, the door's own user (RUY-1137, ADR-047: its uids, its state, its allow-list,
# the PIN store), and the confused deputy's verdicts; each can FAIL. One fake over systemctl, stat,
# journalctl, systemd-run, runuser, setpriv, busctl, getent, ls and the probe's helper command; FAKE_BUG
# breaks one fact.
#@@ section platform-identity
echo "== vm-platform-check.sh identity and deputy: the identity helper (RUY-1129) =="
pt="$tmp/platform"; mkdir -p "$pt/bin" "$pt/proc/100" "$pt/proc/200" "$pt/work"
cat > "$pt/fake.py" <<'PYEOF'
import os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
line = " ".join(args)
if tool == "systemctl":
    if args[0] == "is-active":
        print("inactive" if "socket_down" in bugs else "active")
    elif args[0] == "list-units":
        if "no_live" not in bugs:
            print("ruya-platform-identify@0-1-9011_41661-0.service loaded active running RuyaOS platform identity helper")
    elif "CapabilityBoundingSet" in line:
        print("cap_dac_read_search cap_sys_ptrace" + (" cap_sys_admin" if "config_caps" in bugs else ""))
    elif "LimitNOFILE" in line:  # --value prints the soft limit, then the hard one (RUY-1372)
        print("1024" if ("gamedata_limit" if "ruya-gamedata.service" in line else "limit_soft") in bugs else "4096")
        print("4096")
    elif "MainPID" in line:
        print("200" if "ruya-platform-identify@" in line else "100")
    sys.exit(0)
if tool == "stat":
    if args[-1].endswith("sock"):
        print("666 ruya-platform socket" if "socket_mode" in bugs else "600 root socket" if "socket_root" in bugs else "600 ruya-platform socket")
    else:  # the door's StateDirectory
        print("700 root directory" if "state_root" in bugs else "700 ruya-platform directory")
    sys.exit(0)
if tool == "busctl":
    # As root: the signed-in profile. As the door's user (setpriv): its allow-list answers, the rest is denied.
    if not os.environ.get("FAKE_AS_DOOR"):
        print('s "p1"')
    elif "ListProfiles" in args:
        print("Call failed: Access denied" if "door_noread" in bugs else 'a(ssssb) 1 "p1" "Player One" "#aabbcc" "admin" true')
    elif "get-property" in args:
        print('s "p1"')
    elif "door_admin" in bugs and "Uninstall" in args:
        print("Call failed: Invalid arguments")
    else:
        print("Call failed: Access denied")
        sys.exit(1)
    sys.exit(0)
if tool == "getent":
    if "ruya-platform" in args:
        if "no_door_user" not in bugs:
            print("ruya-platform:x:985:985:RuyaOS platform service:/:/usr/sbin/nologin")
    else:
        print("ruya-p1:x:1001:1001:RuyaOS profile:/var/home/ruya-p1:/usr/sbin/nologin")
    sys.exit(0)
if tool == "ls":
    # As the door's user, the PIN store (0700 ruya-profiles) cannot be opened.
    if "store_readable" in bugs:
        print("profiles.toml")
        sys.exit(0)
    print("ls: cannot open directory '%s': Permission denied" % args[-1])
    sys.exit(2)
if tool == "systemd-run":
    print("register ok" if "deputy_ok" in bugs else "register not-an-app")
    sys.exit(0)
if tool == "journalctl":
    if "ruya-platform-identify" in args:
        if "helper_read" in bugs:
            print("ruya-platform-identify: pid 4711: .flatpak-info 1200 bytes; cgroup 110 bytes")
        else:
            print("ruya-platform-identify: pid 4711: .flatpak-info not-owned, nothing read; cgroup 110 bytes")
    else:
        if "door_bytes" in bugs:
            print("ruya-platform: :1.532 is not an app: bad flatpak-info")
        elif "door_silent" not in bugs:
            print("ruya-platform: :1.532 is not an app: flatpak-info not-owned")
    sys.exit(0)
if tool == "helper":
    # The probe's helper command: the door's user (setpriv) gets an answer, root is refused, a profile user
    # (runuser) cannot connect.
    if os.environ.get("FAKE_AS_USER"):
        print("helper files pid 1 info missing" if "user_connects" in bugs else "helper error PermissionError")
    elif not os.environ.get("FAKE_AS_DOOR"):
        print("helper files pid 1 info missing" if "root_answered" in bugs else "helper refused not-the-door")
    elif args[-1] == "0":
        print("helper files pid 1 info missing" if "root_uid" in bugs else "helper refused bad-request")
    else:
        print("helper files pid %s info %s" % (args[0], "bytes" if "door_info" in bugs else "missing"))
    sys.exit(0)
PYEOF
for t in systemctl stat busctl getent systemd-run journalctl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$pt/fake.py" "$t" > "$pt/bin/$t"; chmod +x "$pt/bin/$t"
done
# python3: the probe's helper command is faked (with the pid the check holds, $$ of the backgrounded
# shim), anything else runs the real one.
cat > "$pt/bin/python3" <<SHIMEOF
#!/bin/sh
case "\$*" in *vm-platform-probe.py\ helper*) exec "$realpy" "$pt/fake.py" helper "\${FAKE_PID:-\$\$}" "\$@" ;; esac
exec "$realpy" "\$@"
SHIMEOF
chmod +x "$pt/bin/python3"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS_USER=1 exec "$@"\n' > "$pt/bin/runuser"; chmod +x "$pt/bin/runuser"
# setpriv as the door's user (RUY-1137). The real one execs, so the pid stays the one the check holds; an
# MSYS exec of another script is a new process, so the shim hands its own pid on (FAKE_PID).
printf '#!/bin/sh\ncase "$*" in *--reuid=ruya-platform*) ;; *) echo "setpriv: not the door user: $*" >&2; exit 1 ;; esac\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS_DOOR=1 FAKE_PID=$$ exec "$@"\n' > "$pt/bin/setpriv"; chmod +x "$pt/bin/setpriv"
# ls of the fake PIN store goes to the fake, anything else to the real ls.
printf '#!/bin/sh\ncase "$*" in *"%s"*) exec "%s" "%s" ls "$@" ;; esac\nexec "%s" "$@"\n' "$pt/pstore" "$realpy" "$pt/fake.py" "$(command -v ls)" > "$pt/bin/ls"; chmod +x "$pt/bin/ls"
# A /proc/<pid>/status: the capability sets (CapPrm, CapEff, CapBnd) and the uids ($4, default the door's 985).
status() { printf 'Name:\tx\nUid:\t%s\t%s\t%s\t%s\nCapInh:\t0000000000000000\nCapPrm:\t%s\nCapEff:\t%s\nCapBnd:\t%s\nCapAmb:\t0000000000000000\n' "${4:-985}" "${4:-985}" "${4:-985}" "${4:-985}" "$1" "$2" "$3"; }
# readlink of a fake /proc/<pid>/exe (a file holding the link's target; MSYS cannot make a dangling symlink).
# A link with a .late file (the exec still to come) becomes right, caps included, on its third read.
cat > "$pt/bin/readlink" <<SHIMEOF
#!/bin/sh
case "\$1" in
"$pt/proc/"*)
    if [ -f "\$1.late" ]; then
        n=\$(( \$(cat "\$1.n" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "\$1.n"
        if [ "\$n" -ge 3 ]; then cp "\$1.late" "\$1"; cp "\$(dirname "\$1")/status.late" "\$(dirname "\$1")/status"; fi
    fi
    cat "\$1" 2>/dev/null ;;
*) exec "$(command -v readlink)" "\$@" ;;
esac
SHIMEOF
chmod +x "$pt/bin/readlink"
plat() { # <mode>; FAKE_BUG in the environment
    local rc
    status 0000000000000000 0000000000000000 "${DOOR_BND:-0000000000000000}" "${DOOR_UID:-985}" > "$pt/proc/100/status"
    # The helper right after systemd's fork (exe is systemd, caps still systemd's), and at its exec: exe_late
    # at the third look at exe, no_exec never. Its caps are final only at exec.
    rm -f "$pt/proc/200/exe.late" "$pt/proc/200/exe.n"
    if [ "${FAKE_BUG:-}" = exe_late ] || [ "${FAKE_BUG:-}" = no_exec ]; then
        status 000001ffffffffff 000001ffffffffff 000001ffffffffff > "$pt/proc/200/status"
        echo /usr/lib/systemd/systemd > "$pt/proc/200/exe"
        if [ "$FAKE_BUG" = exe_late ]; then
            status 0000000000080004 0000000000080004 0000000000080004 > "$pt/proc/200/status.late"
            echo /usr/libexec/ruya-platform-identify > "$pt/proc/200/exe.late"
        fi
    else
        status 0000000000080004 0000000000080004 "${HELPER_BND:-0000000000080004}" > "$pt/proc/200/status"
        echo /usr/libexec/ruya-platform-identify > "$pt/proc/200/exe"
    fi
    PLAT_PROC="$pt/proc" PLAT_SOCK="$pt/sock" PLAT_STATE="$pt/state" PLAT_PSTORE="$pt/pstore" PLAT_WORK="$pt/work" PATH="$pt/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" "$1" 2>&1
    return $?
}
out="$(plat identity)"
for want in "the door's CapBnd is 0" "the door's CapEff is 0" "the door's open-file limit is 4096, soft and hard" \
    "ruya-gamedata's open-file limit is 4096, soft and hard" "ruya-platform-identify.socket is active" "is 0600 ruya-platform" \
    "bounds it to CAP_DAC_READ_SEARCH and CAP_SYS_PTRACE" "a live helper's CapBnd is exactly the two" "a request of ruya-platform is answered" \
    "ruya-p1 cannot connect to the helper" "a request for uid 0 is refused" "root is refused by the helper (not-the-door)" \
    "the door runs as ruya-platform (every uid 985)" "$pt/state is 0700 ruya-platform" "as ruya-platform, Profiles1.ListProfiles answers" \
    "as ruya-platform, Profiles1.ActiveProfile answers" "as ruya-platform, DeleteProfile of org.ruyaos.Profiles1 is AccessDenied" \
    "as ruya-platform, SwitchTo of org.ruyaos.Profiles1 is AccessDenied" "as ruya-platform, Uninstall of org.ruyaos.Store1 is AccessDenied" \
    "as ruya-platform, SetChannel of org.ruyaos.Update1 is AccessDenied" "as ruya-platform, $pt/pstore cannot be read" "ALL CHECKS PASSED"; do
    expect_contains "platform identity: $want" "$out" "$want"
done
expect_lacks "platform identity: no FAIL when all is well" "$out" "FAIL"
[ -r "$pt/work.helpers/vm-platform-probe.py" ] && [ -r "$pt/work.helpers/vm_dbus.py" ] && pass "platform identity: the helpers are copied to the work folder" \
    || fail "platform identity: the helpers are not in $pt/work.helpers"
out="$(DOOR_BND=0000000000080000 plat identity)"
expect_contains "platform identity: a door with CAP_SYS_PTRACE FAILs" "$out" "FAIL: the door's CapBnd is '0000000000080000'"
out="$(HELPER_BND=00000000002c0004 plat identity)"
expect_contains "platform identity: a live helper with more caps FAILs" "$out" "FAIL: a live helper's CapBnd is '00000000002c0004'"
# RUY-1137 (ADR-047): the door as its own user; each fact can FAIL.
# RUY-1372: the door's open-file limit is 4096, soft and hard.
out="$(FAKE_BUG=limit_soft plat identity)"
expect_contains "platform identity: a soft limit of 1024 FAILs" "$out" "FAIL: the door's LimitNOFILESoft and LimitNOFILE are '1024 4096 '"
out="$(FAKE_BUG=gamedata_limit plat identity)"
expect_contains "platform identity: ruya-gamedata with a soft limit of 1024 FAILs" "$out" "FAIL: ruya-gamedata's LimitNOFILESoft and LimitNOFILE are '1024 4096 '"
out="$(DOOR_UID=0 plat identity)"
expect_contains "platform identity: a door running as root FAILs" "$out" "FAIL: the door's uids are '0 0 0 0', want ruya-platform's 985"
for case in "socket_down:FAIL: ruya-platform-identify.socket is not active" "socket_mode:want '600 ruya-platform socket'" \
    "socket_root:FAIL: $pt/sock: '600 root socket'" "state_root:FAIL: $pt/state: '700 root directory'" \
    "config_caps:FAIL: the helper's configured bounding set is" "no_live:FAIL: no live ruya-platform-identify@ instance" \
    "door_info:FAIL: the helper's answer to ruya-platform" "root_uid:FAIL: a request for uid 0" "user_connects:FAIL: ruya-p1 and the helper's socket" \
    "root_answered:FAIL: the helper's answer to root: 'helper files pid 1 info missing'" \
    "door_noread:FAIL: as ruya-platform, ListProfiles: 'Call failed: Access denied'" \
    "door_admin:FAIL: as ruya-platform, org.ruyaos.Store1 Uninstall: 'Call failed: Invalid arguments', want AccessDenied" \
    "store_readable:FAIL: as ruya-platform, ls $pt/pstore: exit 0" "no_door_user:FAIL: there is no user ruya-platform"; do
    out="$(FAKE_BUG="${case%%:*}" plat identity)"
    expect_contains "platform identity: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform identity: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
# RUY-1164: the helper's caps are read once its exe is the helper, not at the fork.
out="$(FAKE_BUG=exe_late plat identity)"
expect_contains "platform identity: caps are read after the helper execs (late exec)" "$out" "PASS: a live helper's CapBnd is exactly the two"
expect_lacks "platform identity: a late exec is no FAIL" "$out" "FAIL"
out="$(FAKE_BUG=no_exec plat identity)"
expect_contains "platform identity: a helper that never execs FAILs" "$out" "FAIL: the helper ruya-platform-identify@0-1-9011_41661-0.service (pid 200) did not exec"
expect_lacks "platform identity: a helper that never execs is not judged on its caps from before the exec" "$out" "a live helper's CapBnd is '"
out="$(plat deputy)"
for want in ": not-an-app" "the helper read nothing of it (not-owned)" "the door logged flatpak-info not-owned" "the door was given no bytes of it" "ALL CHECKS PASSED"; do
    expect_contains "platform deputy: $want" "$out" "$want"
done
expect_lacks "platform deputy: no FAIL when all is well" "$out" "FAIL"
for case in "deputy_ok:FAIL: Register with /etc/shadow on /.flatpak-info: 'register ok'" "helper_read:FAIL: no 'not-owned, nothing read'" \
    "door_silent:FAIL: no 'flatpak-info not-owned' in the door's journal" "door_bytes:FAIL: the door was given bytes of the bound file"; do
    out="$(FAKE_BUG="${case%%:*}" plat deputy)"
    expect_contains "platform deputy: ${case%%:*} FAILs" "$out" "${case#*:}"
done

# RUY-1153: vm-roms-check.sh service, policy, fd and inplace (ADR-048 A5, A10) against fakes: the unit's
# uids, capabilities, network, dumpability, modes and read-only view; who may call GameData1; what OpenEntry
# hands out and refuses (the fd rule, the 128-member cap); a drive mounted after the start. One fake over
# systemctl, busctl, setpriv, id, stat, nsenter, journalctl, mount, umount, chown, mkfifo, ln,
# systemd-analyze, xdg-dbus-proxy, ls of the fake /proc/<pid>/root and the probe's GameData1 roles; the
# planting and the index (python3) run for real in a temporary collection. FAKE_BUG breaks one fact.
#@@ shared roms-fake
rt="$tmp/roms"; mkdir -p "$rt/bin" "$rt/proc/100/net" "$rt/coll" "$rt/state" "$rt/work"
cat > "$rt/fake.py" <<'PYEOF'
import os, shutil, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
who = os.environ.get("FAKE_AS", "root")
rt = os.environ["FAKE_RT"]
line = " ".join(args)
def index_flush():
    # RUY-1824: a running service writes what it loaded at its start when it stops, over a plant made beside it.
    if os.path.exists(os.path.join(rt, "stopped")):
        return
    loaded = os.path.join(rt, "loaded-index")
    text = open(loaded).read() if os.path.exists(loaded) else '{"version": 1, "entries": []}'
    if os.path.exists(os.path.join(rt, "state", "index.json")):
        open(os.path.join(rt, "state", "index.json"), "w").write(text)
def index_load():
    loaded, ip = os.path.join(rt, "loaded-index"), os.path.join(rt, "state", "index.json")
    if os.path.exists(ip):
        open(loaded, "w").write(open(ip).read())
    elif os.path.exists(loaded):
        os.remove(loaded)
if tool == "systemctl":
    gamedata = args[-1:] == ["ruya-gamedata.service"]
    if gamedata and args[0] == "stop":
        index_flush()
        open(os.path.join(rt, "stopped"), "w").close()
    elif gamedata and args[0] == "restart":
        index_flush()
        if os.path.exists(os.path.join(rt, "stopped")):
            os.remove(os.path.join(rt, "stopped"))
    if args[0] == "is-active":
        # RUY-1826: art_cut, the image 0.0.121 failure: an answer of OpenArt without art cut the service off the bus.
        print("inactive" if "down" in bugs or os.path.exists(os.path.join(rt, "art-cut")) else "active")
    elif "MainPID" in line:
        print("MainPID=100")
    elif "ReadWritePaths" in line:
        # RUY-1449: the service's writable path (the staging folder).
        # RUY-1796: and the box art folder.
        print("ReadWritePaths=" + ("" if "rw_missing" in bugs else "/var/lib/ruyaos/romstage /var/lib/ruyaos/romart"))
    elif "-p Group" in line:
        # RUY-1449: the helper's group (its primary one is the staging group).
        print("Group=" + ("ruya-romimport" if "helper_group" in bugs else "ruya-romstage"))
        print("SupplementaryGroups=" + ("ruya-romstage" if "helper_supp" in bugs else ""))
    elif "ruya-romimport@check.service" in line:
        # RUY-1309: the import helper's unit as systemd reads it.
        calls = ["close", "getsockopt", "openat", "read", "recvmsg", "sendto", "write"]
        if "imp_connect" in bugs:
            calls.append("connect")
        if "imp_norecv" in bugs:
            calls.remove("recvmsg")
        props = {"User": "ruya-romimport", "CapabilityBoundingSet": "cap_chown" if "imp_caps" in bugs else "",
                 "AmbientCapabilities": "", "PrivateNetwork": "no" if "imp_net" in bugs else "yes",
                 "RestrictAddressFamilies": "~" if "imp_af" in bugs else "", "MemoryMax": "536870912", "RuntimeMaxUSec": "1h", "TasksMax": "1",
                 "NoNewPrivileges": "yes", "SystemCallFilter": " ".join(calls)}
        for k, v in props.items():
            print("%s=%s" % (k, v))
    elif "PrivateNetwork" in line:
        # RUY-1418 (ident): the service's unit keeps no network and AF_UNIX only.
        print("PrivateNetwork=%s" % ("no" if "ident_net" in bugs else "yes"))
        print("RestrictAddressFamilies=%s" % ("AF_INET AF_UNIX" if "ident_af" in bugs else "AF_UNIX"))
    elif args[0] == "restart":
        # RUY-1418 (ident): the start's offline match of the kept table, as ident.rs makes it.
        import json, struct
        tp, ip = os.path.join(rt, "state", "dat-nes.table"), os.path.join(rt, "state", "index.json")
        if os.path.exists(tp) and os.path.exists(ip) and "ident_nomatch" in bugs:
            # the pass matches nothing and says nothing: the line the check waits for is withheld (ADR-058)
            open(os.path.join(rt, "ident-log"), "a").write("withheld: ruya-gamedata: identification: nes: 1 entries identified\n")
        elif os.path.exists(tp) and os.path.exists(ip):
            b = open(tp, "rb").read()
            sha, n = b[9:49].decode(), struct.unpack_from("<H", b, 54)[0]
            title = b[56:56 + n].decode()
            d = json.load(open(ip, encoding="utf-8"))
            hit = [e for e in d["entries"] if "match" not in e and e["members"][e.get("primary", 0)]["sha1"] == sha]
            for e in hit:
                e["match"], e["title"] = sha, title
                if "ident_header" in bugs:
                    e.pop("header", None)
            if hit:
                json.dump(d, open(ip, "w", encoding="utf-8"))
                open(os.path.join(rt, "ident-log"), "a").write("ruya-gamedata: identification: nes: %d entries identified\n" % len(hit))
    if gamedata and args[0] == "restart":
        index_load()
    sys.exit(0)
if tool == "id":
    if args[0] == "-nG":
        print(args[1] if "ungrouped" in bugs and args[1] == "ruya-romimport" else args[1] + " ruya-romstage")
        sys.exit(0)
    print("980")
    sys.exit(0)
if tool == "stat":
    p = args[-1]
    if p.endswith("ruya-shell"):
        print("755 root root" if "media_open" in bugs else "750 root root")
    elif p.endswith("romstage"):
        print("2775 ruya-gamedata ruya-romstage" if "stage_open" in bugs else "2770 ruya-gamedata ruya-romstage")
    elif p.endswith("ruya-romimport.sock"):
        print("666 ruya-gamedata" if "sock_open" in bugs else "600 ruya-gamedata")
    elif p.endswith("systems.toml"):
        print("644 root")
    elif p.endswith("romart"):
        # RUY-1796: the box art folder, and (below) a file the store wrote into it.
        print("2755 ruya-gamedata ruya-shell" if "art_open" in bugs else "2750 ruya-gamedata ruya-shell")
    elif p.endswith(".webp"):
        print("640 ruya-gamedata %s" % ("ruya-gamedata" if "art_group" in bugs else "ruya-shell"))
    elif p.endswith("state") and "state_root" in bugs:
        print("700 root")
    elif p.endswith(".table") and os.path.exists(p):
        print("644 ruya-gamedata" if "table_open" in bugs else "600 ruya-gamedata")
    else:
        print("755 ruya-gamedata" if "coll_open" in bugs and p.endswith("coll") else "700 ruya-gamedata")
    sys.exit(0)
if tool == "getfacl":
    # RUY-1449: the media folder's ACL as getfacl -cp prints it.
    print("user::rwx")
    print("user:ruya-shell:r-x")
    if "acl_gd_missing" not in bugs:
        print("user:ruya-gamedata:" + ("r-x" if "acl_gd_list" in bugs else "--x"))
    print("group::---")
    sys.exit(0)
if tool == "nsenter":
    if os.path.exists(os.path.join(rt, "mounted")) and "no_propagation" not in bugs:
        # findmnt --target prints every stacked mount, the one underneath first (RUY-1342).
        print("xfs ro,relatime,seclabel")
        print("tmpfs rw,nosuid,nodev,relatime,size=16384k,mode=700,uid=980,gid=980")
    else:
        print("xfs rw,relatime" if "view_rw" in bugs else "xfs ro,relatime,seclabel")
    sys.exit(0)
if tool == "busctl":
    if args[0] == "get-property" or "get-property" in args:
        print('s "p1"')
        sys.exit(0)
    # RUY-1384: import over the bus. Devices1 lists one stick (the folder STICK of the media folder) unless
    # no_stick; busctl monitor prints the signals of the job at once; the job is job-1 and its seven entries
    # the ids below.
    import json
    bus_ids = ["e" * 31 + str(k) for k in range(7)]
    def var(sig, value):
        return {"type": sig, "data": value}
    if "monitor" in args and "ScanFinished" in line:
        # RUY-1745: a ScanFinished per scan the check makes as root or ruya-shell (its four, after the monitor starts), at
        # once; they are numbered on from ruya-platform's admitted ones (platform_scan: scan-1), which come before.
        made = len(open(os.path.join(rt, "scan-platform")).read().split()) if os.path.exists(os.path.join(rt, "scan-platform")) else 0
        for n in (1, 2, 2, 3, 4) if "scan_twice" in bugs else (1, 2, 3, 4):
            print(json.dumps({"type": "signal", "member": "ScanFinished", "payload": var("s", ["scan-%d" % (made + n)])}))
        sys.exit(0)
    slow = os.path.join(os.environ["ROMS_MEDIA"], "NTFS", "ruya-roms-progress", "Slow.nes")
    if "monitor" in args and os.path.exists(slow):
        # RUY-1877 (progress): the job's JobChanged, its bytes as the helper tells them once a second. progress_whole: a
        # file is told when it is there (what the owner saw); _grows: the total is what was read; _back: a value falls;
        # _zero: the percent stays 0 until the end; _no_rate: neither rate nor time left.
        size = os.path.getsize(slow)
        shares = (0, 1) if "progress_whole" in bugs else (0, .2, .5, .4, .8, 1) if "progress_back" in bugs else (0, .2, .5, .8, 1)
        rows = [("running", "scan", 0)] + [("running", "copy", int(size * k)) for k in shares] + [("running", "add", size), ("finished", "add", size)]
        for state, phase, done in rows:
            total = done if "progress_grows" in bugs else size
            told = phase == "copy" and 0 < done < size and "progress_no_rate" not in bugs
            print(json.dumps({"type": "signal", "member": "JobChanged", "payload": var("sa{sv}", ["check", {
                "id": var("s", "job-1"), "state": var("s", state), "status": var("s", "ok" if state == "finished" else ""),
                "phase": var("s", phase), "bytes_done": var("t", done), "bytes_total": var("t", total),
                "percent": var("u", 0 if "progress_zero" in bugs else min(99, done * 100 // total) if total else 0),
                "rate_bps": var("t", 20000000 if told else 0), "eta_s": var("u", 9 if told else 0)}])}))
        sys.exit(0)
    if "monitor" in args:
        if "no_signals" in bugs:
            print("withheld: JOB check job-1 finished ok")   # the line the check waits for (ADR-058); none of the job's signals
        else:
            ids = bus_ids[:3] if "few_ids" in bugs else bus_ids
            print(json.dumps({"type": "signal", "member": "EntriesChanged", "payload": var("asasasas", [ids, [], [], []])}))
            print(json.dumps({"type": "signal", "member": "JobChanged", "payload": var("sa{sv}", [
                "check", {"id": var("s", "job-1"), "state": var("s", "finished"), "status": var("s", "ok")}])}))
        sys.exit(0)
    if "org.ruyaos.Devices1" in args:
        # RUY-1745: a stick unmounted under the service (the scan's unplug) is not listed until it is mounted again.
        gone = "no_stick" in bugs or os.path.exists(os.path.join(rt, "unplugged"))
        vols = [] if gone else [{"id": var("s", "stick-1"), "removable": var("b", True), "mounted": var("b", True),
                                               "mount_point": var("s", os.environ["ROMS_MEDIA"] + "/STICK")}]
        # RUY-2203 (ntfs): the volume on the scsi_debug disk ($rt/ntfs-disk, what the check wrote to it) once it is NTFS;
        # ntfs_dirty_unmounted: one with the dirty flag set stays unmounted, as with udisks' ntfs3 driver.
        disk_p = os.path.join(rt, "ntfs-disk")
        disk = open(disk_p, "rb").read(16384) if os.path.exists(disk_p) else b""
        if disk[3:7] == b"NTFS":
            dirty = disk[0x1000 + 3 * 1024 + 0x38 + 0x18 + 10] & 1 and disk[0x2000 + 3 * 1024 + 0x38 + 0x18 + 10] & 1
            open(os.path.join(rt, "ntfs-seen"), "a").write("dirty\n" if dirty else "clean\n")
            up = not (dirty and "ntfs_dirty_unmounted" in bugs)
            vols.append({"id": var("s", "ntfs-1"), "label": var("s", "RUYANTFS"), "removable": var("b", True), "mounted": var("b", up),
                         "mount_point": var("s", os.environ["ROMS_MEDIA"] + "/NTFS" if up else "")})
        print(json.dumps(var("aa{sv}", [vols])))
        sys.exit(0)
    member = args[args.index("org.ruyaos.GameData1", args.index("org.ruyaos.GameData1") + 1) + 1]
    denied = "Call failed: Access denied"
    # RUY-1796: the box art. The token of an entry is its file's in $ROMS_ART (ruya_ids::art_file_name).
    art_dir = os.environ["ROMS_ART"]
    def art_of(eid, role):
        if "art_token_missing" in bugs or ("art_behind_missing" in bugs and role != "cover"):
            return ""
        start = "%s-%s-" % (eid, role)
        for name in os.listdir(art_dir):
            if name.startswith(start) and name.endswith(".webp"):
                return name[len(start):-len(".webp")]
        return ""
    def tokens_of(eid, behind):
        # RUY-1952: the picture behind a game is in ListEntries' records only (art_managed: in the manager's too).
        roles = [("art", "cover")] + ([("art_snap", "snap"), ("art_title", "title")] if behind else [])
        return "".join(' "%s" s "%s"' % (key, art_of(eid, role)) for key, role in roles)
    art_ids = ["c0ffee%026x" % n for n in (29, 31, 32)]   # seed cover's, and the art mode's two
    if member == "ListEntries" and any(i in args for i in art_ids):
        ids = [i for i in art_ids if i in args]
        print(" ".join(['saa{sv} "ok" %d' % len(ids)] + ['4 "id" s "%s"%s' % (i, tokens_of(i, True)) for i in ids]))
        sys.exit(0)
    if member == "ManageList" and art_ids[1] in args:
        print(" ".join(['saa{sv} "ok" 2'] + ['2 "id" s "%s"%s' % (i, tokens_of(i, "art_managed" in bugs)) for i in art_ids[1:]]))
        sys.exit(0)
    if member in ("OpenArt", "DeleteArtwork"):
        allowed = who in ("root", "ruya-shell") or (who == "ruya-platform" and "art_platform_denied" not in bugs) or (who == "1000" and "art_profile_calls" in bugs)
        if not allowed:
            print(denied)
        elif member == "OpenArt":
            # ADR-048 A33: records of an id, a token and an fd; art_ah_reply is the old answer of one entry.
            print('sah "invalid-argument" 0' if "art_ah_reply" in bugs else 'sa(ssh) "invalid-argument" 0')
        else:
            if "art_delete_keeps" not in bugs:
                for name in os.listdir(art_dir):
                    os.remove(os.path.join(art_dir, name))
            # With artwork on the service fetches the covers again (RUY-1824).
            if open(os.path.join(rt, "artwork")).read() == "true":
                open(os.path.join(art_dir, "c0ffee%026x-cover-0badf00d.webp" % 31), "w").write("fetched again")
            print('s "ok"')
        sys.exit(0)
    if member == "ListSystems":
        allowed = who in ("root", "ruya-shell") or (who == "ruya-platform" and "platform_all" in bugs) or (who == "ruya-p1" and "profile_allowed" in bugs) \
            or (who == "ruya-library" and "library_all" in bugs)
        print('sa(sss) "ok" 17 "nes" "Nintendo Entertainment System" "Nintendo - Nintendo Entertainment System"' if allowed and "few_systems" not in bugs
              else 'sa(sss) "ok" 2 "nes" "N" "L"' if allowed else denied)
    elif member == "ListEntries":
        # The index's entries (the seed's two; none for the other modes' calls before a plant).
        import json
        # An entry not in the order ruya_ids::check_member_order accepts (ADR-048 A11 point 7: a single file is
        # its own primary, a set has its descriptor first and a primary after it) is left out, as the real index does;
        # so is one without a disc count ruya_ids::check_disc_count accepts (RUY-1591: 1, or 2 up to the members after
        # an m3u first).
        def ordered(e):
            m, p, d = e["members"], e.get("primary", 0), e.get("discs", 0)
            m3u = bool(m) and m[0]["name"].rsplit(".", 1)[-1].lower() == "m3u"
            counted = d == 1 or (m3u and 1 < d < len(m))
            return counted and p < len(m) and (len(m) == 1 or (m[0]["name"].rsplit(".", 1)[-1].lower() in ("cue", "gdi", "m3u") and p > 0))
        try:
            n = len([e for e in json.load(open(os.path.join(rt, "state", "index.json"), encoding="utf-8"))["entries"] if ordered(e)])
        except (OSError, ValueError, KeyError):
            n = 0
        refused = (who == "ruya-platform" and "platform_denied" in bugs) or (who == "ruya-library" and "library_denied" in bugs)
        if bus_ids[0] in args and not refused:
            # The import's entries: the nes and the snes file, the gdi and the pregap cue have a system (the other sets need one).
            print('saa{sv} "ok" 0' if "nes_unlisted" in bugs else 'saa{sv} "ok" 4' + "".join(' 1 "id" s "%s"' % i for i in bus_ids[3:]))
            sys.exit(0)
        if "sha1s" in args and not refused:
            # ADR-048 A23: the headered .smc of the stick, found by the sha1 of its bytes after the header (by the whole
            # file's with bus_header_whole).
            import hashlib
            whole = open(os.path.join(rt, "media", "ruya-shell", "STICK", "ruya-roms-check", "snes", "Headered.smc"), "rb").read()
            held = hashlib.sha1(whole if "bus_header_whole" in bugs else whole[512:]).hexdigest()
            print('saa{sv} "ok" 1 2 "id" s "%s" "header" u %d' % (bus_ids[4], 0 if "bus_header_zero" in bugs else 512) if held in args else 'saa{sv} "ok" 0')
            sys.exit(0)
        print(denied if refused else 'saa{sv} "ok" %d' % (n if "seed_lost" not in bugs else 0))
    elif member in ("Scan", "ScanResult", "CancelScan"):
        # RUY-1745: the import preview, the shell's. The held scans are the ids in $rt/scan-held (one, unless
        # scan_keeps: a new Scan keeps the old one); an unplug ($rt/unplugged) drops them unless unplug_keeps, a
        # CancelScan its id unless cancel_keeps. ScanResult counts the drive the check wrote on the stick.
        rest = args[args.index(member) + 1:]
        held_p = os.path.join(rt, "scan-held")
        held = open(held_p).read().split() if os.path.exists(held_p) else []
        if os.path.exists(os.path.join(rt, "unplugged")) and "unplug_keeps" in bugs and held:
            # the service keeps them, so it never says "dropped": the line the check waits for is withheld (ADR-058)
            with open(os.path.join(rt, "ident-log"), "a") as log:
                log.write("".join("withheld: ruya-gamedata: scan %s: dropped (unplug)\n" % h for h in held))
        elif os.path.exists(os.path.join(rt, "unplugged")):
            held = []
        if not (who in ("root", "ruya-shell") or (who == "ruya-platform" and "platform_scan" in bugs)):
            print(denied)
        elif member == "Scan" and rest[1] == "ntfs-1" and "ntfs_refused" in bugs:
            print('ss "not-found" ""')   # RUY-2203: the service that took no FUSE mount
        elif member == "Scan":
            n_p = os.path.join(rt, "scan-n")
            n = int(open(n_p).read()) + 1 if os.path.exists(n_p) else 1
            open(n_p, "w").write(str(n))
            if who == "ruya-platform":
                open(os.path.join(rt, "scan-platform"), "a").write("scan-%d\n" % n)
            held = (held if "scan_keeps" in bugs else []) + ["scan-%d" % n]
            if "scan_staged_bus" in bugs:
                os.makedirs(os.path.join(rt, "romstage", "1"), exist_ok=True)
            print('ss "ok" "scan-%d"' % n)
        elif rest[1] not in held:
            print('s "not-found"' if member == "CancelScan" else 'sa{sv}aa{sv}aa{sv}aa{sv} "not-found" 0 0 0 0')
        elif member == "CancelScan":
            held = held if "cancel_keeps" in bugs else [h for h in held if h != rest[1]]
            print('s "ok"')
        elif "--json=short" not in args:
            print('sa{sv}aa{sv}aa{sv}aa{sv} "ok" 1 "state" s "finished" 0 0 0')
        elif os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-check", "cart.zip")):
            # RUY-2060 (import): the zipped cartridge's drive, its scan ended.
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}
            rows = [{"system": var("s", s), "games": var("u", 1), "multi_disc": var("u", 0), "bytes": var("t", b),
                     "unchecked": var("u", int(s == "" and "unchecked_lost" not in bugs))} for s, b in (("nes", 256), ("gb", 128), ("", 4096))]
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, rows, [], []])))
        elif os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "NTFS", "ruya-roms-ntfs", "Ruya.nes")):
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}   # RUY-2203 (ntfs)
            row = {"system": var("s", "nes"), "games": var("u", 1), "multi_disc": var("u", 0), "bytes": var("t", 256), "unchecked": var("u", 0)}
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, [] if "ntfs_empty" in bugs else [row], [], []])))
        elif os.path.isfile(slow):
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}   # RUY-1877 (progress)
            row = {"system": var("s", "nes"), "games": var("u", 1), "multi_disc": var("u", 0), "bytes": var("t", os.path.getsize(slow)), "unchecked": var("u", 0)}
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, [row], [], []])))
        elif os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "NTFS", "ruya-roms-room", "Big.nes")):
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}   # RUY-2204 (room)
            size = os.path.getsize(os.path.join(os.environ["ROMS_MEDIA"], "NTFS", "ruya-roms-room", "Big.nes"))
            row = {"system": var("s", "nes"), "games": var("u", 1), "multi_disc": var("u", 0), "bytes": var("t", size), "unchecked": var("u", 0)}
            if "room_no_key" not in bugs:
                row["room"] = var("t", size)
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, [row], [], []])))
        elif os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-signature", "Signed.iso")):
            # RUY-1899 (signature): the synthetic xiso is the xbox row (sig_row: the "" row, as before the signature);
            # RUY-1900: the PlayStation discs are the psx and ps2 rows (sig_ps_row: one "" row of both, as before A19).
            sig = os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-signature")
            sizes = {n: os.path.getsize(os.path.join(sig, n)) for n in ("Signed.iso", "Ps1.bin", "Ps2.iso")}
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}
            for k, v in (("files", 3), ("folders", 1), ("games", 3), ("duplicates", 0), ("not_games", 0), ("incomplete", 0), ("problems", 0)):
                rec[k] = var("u", v)
            rec["bytes"] = var("t", sum(sizes.values()))
            row = lambda system, games, size: {"system": var("s", system), "games": var("u", games), "multi_disc": var("u", 0), "bytes": var("t", size), "unchecked": var("u", 0)}
            rows = [row("" if "sig_row" in bugs else "xbox", 1, sizes["Signed.iso"])]
            if "sig_ps_row" in bugs:
                rows.append(row("", 2, sizes["Ps1.bin"] + sizes["Ps2.iso"]))
            else:
                rows += [row("psx", 1, sizes["Ps1.bin"]), row("ps2", 1, sizes["Ps2.iso"])]
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, rows, [], []])))
        else:
            d = os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-check")
            size = lambda rel: os.path.getsize(os.path.join(d, rel))
            cue = size("cue/Game.cue") + sum(size("cue/Game (Track %d).bin" % k) for k in (1, 2, 3))
            nes = [1, 0, size("good.nes")]
            dup = 1
            if "scan_dup_missed" in bugs:
                nes, dup = [2, 0, size("good.nes") + size("dup.nes")], 0
            rows = [["nes"] + nes, ["snes", 1, 0, 512], ["gb", 1, 0, size("game.gb")], ["", 1, 0, cue]]
            if "scan_order" in bugs:
                rows[1], rows[2] = rows[2], rows[1]
            games = sum(r[1] for r in rows)
            total = sum(r[3] for r in rows)
            rec = {"state": var("s", "finished"), "status": var("s", "ok"), "reason": var("s", "")}
            # RUY-1885: the encrypted zip is the one problem, named from the drive's root (scan_problem_lost: none
            # named; scan_problem_path: by its path on the host).
            locked = os.path.exists(os.path.join(d, "zip", "Locked.zip"))
            file = os.path.join(d, "zip", "Locked.zip") if "scan_problem_path" in bugs else "ruya-roms-check/zip/Locked.zip"
            problems = [] if not locked or "scan_problem_lost" in bugs else [
                {"file": var("s", file), "member": var("s", ""), "reason": var("s", "unsupported"), "code": var("s", "unsupported-archive")}]
            files = sum(len(f) for _, _, f in os.walk(d))
            for k, v in (("files", files), ("folders", 4), ("games", games), ("duplicates", dup), ("not_games", 2), ("incomplete", 1), ("problems", int(locked))):
                rec[k] = var("u", v)
            rec["bytes"] = var("t", total)
            systems = [{"system": var("s", r[0]), "games": var("u", r[1]), "multi_disc": var("u", r[2]), "bytes": var("t", r[3]), "unchecked": var("u", 0)} for r in rows]
            missing = "m3u/Two (Disc 2).chd" if "scan_path" in bugs else "Two (Disc 2).chd"
            incomplete = [{"title": var("s", "Two"), "missing": var("as", [missing])}]
            print(json.dumps(var("sa{sv}aa{sv}aa{sv}aa{sv}", ["ok", rec, systems, incomplete, problems])))
        open(held_p, "w").write(" ".join(held))
    elif member == "Import":
        rest = args[args.index(member) + 1:]
        held_p = os.path.join(rt, "scan-held")
        held = open(held_p).read().split() if os.path.exists(held_p) else []
        scan = rest[rest.index("scan") + 2] if "scan" in rest[4:] else None
        if not (who == "root" or who == "ruya-shell" or (who == "ruya-platform" and "platform_import" in bugs)):
            print(denied)
        elif rest[2] == "":
            print('ss "not-allowed" ""')
        elif rest[1] not in ("stick-1", "ntfs-1") or (scan is not None and scan not in held):
            print('ss "not-found" ""')
        else:
            # RUY-1960: which import the job is, by what the drive holds: "first" and "again" of the whole stick (no scan),
            # "zip" (cart.zip), "sig" (the signature discs) or "gb" (the scan's).
            kind_p = os.path.join(rt, "import-kind")
            here = lambda *p: os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "STICK", *p))
            before = open(kind_p).read() if os.path.exists(kind_p) else ""
            kind = ("again" if before == "first" else "first") if scan is None else "ntfs" if rest[1] == "ntfs-1" else "zip" if here("ruya-roms-check", "cart.zip") \
                else "sig" if here("ruya-roms-signature", "Signed.iso") else "gb"
            open(kind_p, "w").write(kind)
            if scan is not None:
                # RUY-1745: the import of a scan takes it; with `systems` ["gb"] the index gains the gb entry
                # alone (import_every: every group of the drive, as an import that ignored `systems`).
                open(held_p, "w").write(" ".join(h for h in held if h != scan))
                ip = os.path.join(rt, "state", "index.json")
                try:
                    doc = json.load(open(ip, encoding="utf-8"))
                except (OSError, ValueError):
                    doc = {"version": 1, "entries": []}
                one = lambda eid, system, name: {"id": eid, "system": system, "title": "t", "added": 0, "primary": 0, "discs": 1,
                                                 "members": [{"name": name, "size": 16, "sha1": "0" * 40}]}
                sig = os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-signature")
                if kind == "ntfs" and os.path.isdir(os.path.join(os.environ["ROMS_MEDIA"], "NTFS", "ruya-roms-room")):
                    # RUY-2204 (room): the mover fills the set's hidden folder until the check looked at the used space
                    # (ListJobs below; room_unseen: it is never there).
                    doc["entries"].append(one("8" * 32, "nes", "Big.nes"))
                    # The staged game is there first (room_no_writer: never seen); the filed one is a file of its own
                    # (room_linked: the same one).
                    staged = os.path.join(os.environ["ROMS_STAGE"], "room-job", "1")
                    if "room_no_writer" not in bugs:
                        os.makedirs(os.path.dirname(staged), exist_ok=True)
                        open(staged, "wb").truncate(1 << 30)
                    if "room_unseen" not in bugs:
                        filing = os.path.join(rt, "coll", "nes", "." + "8" * 32)
                        os.makedirs(filing, exist_ok=True)
                        if "room_linked" in bugs:
                            os.link(staged, os.path.join(filing, "Big.nes"))
                        else:
                            open(os.path.join(filing, "Big.nes"), "wb").truncate(1 << 30)
                elif kind == "ntfs":
                    doc["entries"].append(one("9" * 32, "nes", "Slow.nes" if os.path.isfile(slow) else "Ruya.nes"))
                elif os.path.isfile(os.path.join(os.environ["ROMS_MEDIA"], "STICK", "ruya-roms-check", "cart.zip")):
                    # RUY-2060: the entries of the groups `systems` names, every one without it (systems_lost: as if the
                    # check gave none; zip_not_chosen: no archive's, as the mover that chose each by the "" row).
                    chosen = rest[rest.index("systems") + 3:] if "systems" in rest and "systems_lost" not in bugs else ["nes", "gb", ""]
                    for eid, system, name in (("a" * 32, "nes", "Zipped.nes"), ("b" * 32, "gb", "beside.gb"), ("c" * 32, "", "Zipped.iso")):
                        if system in chosen and not (name.startswith("Zipped") and "zip_not_chosen" in bugs):
                            doc["entries"].append(one(eid, system, name))
                elif os.path.isfile(os.path.join(sig, "Signed.iso")):
                    # RUY-1899 (signature): the xiso filed under xbox and copied into xbox/<id>/ (sig_needs_system: under "",
                    # as the mover did before the signature; sig_no_file: the index names it, the file is not there).
                    # RUY-1900: Ps1.bin under psx, Ps2.iso under ps2 (sig_ps2_as_psx: both under psx, a lookup that took
                    # BOOT2 for BOOT).
                    for eid, name, system in (("d" * 32, "Signed.iso", "xbox"), ("c" * 32, "Ps1.bin", "psx"),
                                              ("b" * 32, "Ps2.iso", "psx" if "sig_ps2_as_psx" in bugs else "ps2")):
                        system = "" if "sig_needs_system" in bugs else system
                        doc["entries"].append(one(eid, system, name))
                        if "sig_no_file" not in bugs:
                            folder = os.path.join(rt, "coll", system or "needs-system", eid)
                            os.makedirs(folder, exist_ok=True)
                            open(os.path.join(folder, name), "wb").write(open(os.path.join(sig, name), "rb").read())
                else:
                    doc["entries"].append(one("f" * 32, "gb", "game.gb"))
                if "import_every" in bugs:
                    doc["entries"].append(one("f" * 31 + "e", "nes", "good.nes"))
                json.dump(doc, open(ip, "w", encoding="utf-8"))
            print('ss "ok" "job-1"')
    elif member in ("ListJobs", "CancelJob", "ImportAvailable") and who == "ruya-platform" and "platform_jobs_denied" in bugs:
        print(denied)
    elif member == "ImportAvailable":
        print('sb "ok" %s' % ("false" if "unavailable" in bugs else "true"))
    elif member == "ListJobs" and "--json=short" not in args:
        print('sa(sa{sv}) "ok" 0')
    elif member == "ListJobs":
        filing = os.path.join(rt, "coll", "nes", "." + "8" * 32)
        seen = os.path.join(rt, "room-seen")
        staged = os.path.join(os.environ["ROMS_STAGE"], "room-job", "1")
        # Filed once the check looked at the used space and its writer wrote into the staged game's middle.
        written = True
        if os.path.exists(staged):
            with open(staged, "rb") as f:
                f.seek(1 << 29)
                written = f.read(1) != b"\0"
        if os.path.isdir(filing) and os.path.exists(seen) and written:
            whole = os.path.join(rt, "coll", "nes", "8" * 32)
            shutil.rmtree(whole, ignore_errors=True)
            os.rename(filing, whole)
            shutil.rmtree(os.path.dirname(staged), ignore_errors=True)
        rec = {"id": var("s", "job-1"), "kind": var("s", "rom-import"), "state": var("s", "running" if os.path.isdir(filing) else "finished"),
               "status": var("s", "failed" if "job_failed" in bugs else "ok"), "reason": var("s", "no-space" if "job_failed" in bugs else ""),
               "phase": var("s", "scan" if "job_failed" in bugs else "add")}
        if "mine_served" in bugs:
            rec["mine"] = var("b", True)
        # What the import did (RUY-1960): added, duplicates, not_games, problems.
        kind_p = os.path.join(rt, "import-kind")
        kind = open(kind_p).read() if os.path.exists(kind_p) else "first"
        did = {"first": (7, 0, 0, 3), "again": (0, 7, 0, 3), "zip": (1, 0, 0, 0), "sig": (3, 0, 0, 0), "gb": (1, 0, 2, 2), "ntfs": (1, 0, 0, 0)}[kind]
        if "dups_problems" in bugs:   # one count for both, as the codes were kept before A21
            did = (did[0], 0, did[2], did[1] + did[3])
        if "counts_lost" not in bugs:
            rec.update(zip(("added", "duplicates", "not_games", "problems"), (var("u", n) for n in did)))
        if "names_listed" in bugs:
            rec["file"] = var("s", "ruya-roms-check/cue/Missing.cue")
        print(json.dumps(var("sa(sa{sv})", ["ok", [["check", rec]]])))
    elif member == "JobProblems":
        # RUY-1960: the shell's alone; the problems, then (the stick again) the duplicates.
        if not (who in ("root", "ruya-shell") or (who == "ruya-platform" and "platform_problems" in bugs)):
            print(denied)
        elif args[-1] != "job-1":
            print('saa{sv} "not-found" 0')
        elif "--json=short" not in args:
            print('saa{sv} "ok" 0')
        else:
            root = os.path.join(rt, "media", "ruya-shell", "STICK") + "/" if "problems_path" in bugs else ""
            row = lambda f, m, r, c: {"file": var("s", root + "ruya-roms-check/" + f), "member": var("s", m), "reason": var("s", r), "code": var("s", c)}
            rows = [row("cue/Missing.cue", "", "bad-set", "member-missing"), row("zip/Set.zip", "../evil.nes", "bad-name", "unsafe-path"),
                    row("zip/Set.zip", "inner.zip", "unsupported", "nested-archive")]
            if open(os.path.join(rt, "import-kind")).read() == "again":
                dups = [row(f, m, "duplicate", "duplicate") for f, m in (("cue/Game.cue", ""), ("gdi/Disc.gdi", ""), ("good.nes", ""),
                                                                       ("m3u/Game.m3u", ""), ("pregap/Pregap.cue", ""),
                                                                       ("snes/Headered.smc", ""), ("zip/Set.zip", "Set/Set.cue"))]
                rows = dups + rows if "problems_order" in bugs else rows + dups
            print(json.dumps(var("saa{sv}", ["ok", [] if "problems_lost" in bugs else rows])))
    elif member == "CancelJob":
        rest = args[args.index(member) + 1:]
        print('s "ok"' if rest[2] == "check" or "cancel_any" in bugs else 's "not-allowed"')
    elif member in ("CountEntries", "EntriesOn"):
        allowed = who in ("root", "ruya-shell") or (who == "ruya-platform" and "platform_shell_only" in bugs) or (who == "ruya-library" and "library_shell_only" in bugs)
        print(denied if not allowed else 'sut "ok" 0 0' if member == "CountEntries" else 'sas "ok" 0')
    elif member == "OpenEntry":
        allowed = who in ("root", "ruya-shell", "ruya-platform") or (who == "ruya-library" and "library_open" in bugs)
        print('sa(sh) "invalid-argument" 0' if allowed else denied)
    elif member in ("Delete", "Move", "AddLocation", "RemoveLocation"):
        # RUY-1399: the shell's members (org.ruyaos.Caller "shell"); Delete is built, the other three are not.
        allowed = (who == "root" or (who == "ruya-shell" and "shell_denied" not in bugs)
                   or (who == "ruya-platform" and member == "Delete" and "platform_delete" in bugs))
        if not allowed:
            print(denied)
        elif member != "Delete":
            print("Call failed: Unknown method '%s'" % member)
        else:
            import json, shutil
            rest = args[args.index(member) + 1:]
            ids = rest[2:2 + int(rest[1])]
            path = os.path.join(rt, "state", "index.json")
            try:
                doc = json.load(open(path, encoding="utf-8"))
            except (OSError, ValueError):
                doc = {"version": 1, "entries": []}
            if ids and ids[0] in bus_ids:
                print(" ".join(['sas "ok" %d' % len(ids)] + ['"%s"' % i for i in ids]))
                sys.exit(0)
            gone = [e for e in doc["entries"] if e["id"] in ids]
            if "delete_keeps" not in bugs:
                for e in gone:
                    shutil.rmtree(os.path.join(rt, "coll", e["system"] or "needs-system", e["id"]), ignore_errors=True)
            doc["entries"] = [e for e in doc["entries"] if e["id"] not in ids]
            if gone:
                json.dump(doc, open(path, "w", encoding="utf-8"))
            print(" ".join(['sas "ok" %d' % len(gone)] + ['"%s"' % e["id"] for e in gone]))
    elif member in ("ManageList", "ManageSystems", "Candidates", "GetSettings", "SetSetting", "ListLocations", "FixMatch", "SetSystem"):
        # RUY-1366, RUY-1399, RUY-1872: ruya-platform's forwarded members; root and the shell call them too.
        allowed = who in ("root", "ruya-shell") or (who == "ruya-platform" and "platform_reads_denied" not in bugs)
        if not allowed:
            print(denied)
        elif member == "ManageList" and bus_ids[0] in args:
            members = {0: 2, 1: 4 if "bus_members" in bugs else 5, 2: 4, 3: 1, 4: 1, 5: 4, 6: 3}
            # bus_unsigned: the pregap cue read at its file's first byte, so its signature is not found (ADR-048 A29).
            system = {3: "nes", 4: "snes", 5: "dreamcast", 6: "" if "bus_unsigned" in bugs else "saturn"}
            entries = [{"id": var("s", i), "system": var("s", system.get(k, "")),
                        "members": var("a(sta{ss})", [["m%d" % m, 1, {}] for m in range(members[k])])} for k, i in enumerate(bus_ids)]
            print(json.dumps(var("saa{sv}", ["ok", entries])))
        elif member == "ListLocations" and os.path.exists(os.path.join(rt, "state", "index.json")):
            # RUY-1907: the games and the entries that need a system, counted apart (ADR-048 A20 point 8); the bug counts all
            # as games, as the door did before.
            import json
            held = json.load(open(os.path.join(rt, "state", "index.json"), encoding="utf-8"))["entries"]
            needs = len([e for e in held if not e["system"]])
            games = len(held) if "locations_all" in bugs else len(held) - needs
            print('saa{sv} "ok" 1 8 "id" s "internal" "name" s "" "kind" s "internal" "present" b true "entries" u %d '
                  '"needs_system" u %d "bytes" t 0 "free" t 0' % (games, needs))
        elif member == "GetSettings":
            saved = os.path.join(rt, "artwork")
            print("Call failed: no answer" if "settings_silent" in bugs else 'sa{sv} "ok" 1 "artwork" b %s' % open(saved).read())
        elif member == "SetSetting" and "artwork" in args and "set_stuck" in bugs and args[-1] == "true":
            print('s "failed"')
        elif member == "SetSetting" and "artwork" in args:
            open(os.path.join(rt, "artwork"), "w").write(args[-1])
            # RUY-1418 (ident): artwork off fetches nothing; on, the helper's table of one row is kept when an nes
            # entry waits (ident.rs's wake), written as ruya_romfetch_wire::table encodes it.
            import json, struct
            on = args[-1] == "true"
            log = open(os.path.join(rt, "ident-log"), "a")
            ip = os.path.join(rt, "state", "index.json")
            waiting = os.path.exists(ip) and any(e["system"] == "nes" and "match" not in e for e in json.load(open(ip, encoding="utf-8"))["entries"])
            if (on or "ident_fetch_off" in bugs) and waiting and "ident_nofetch" not in bugs:
                title = "Check Game (World)".encode()
                row = ("ab" * 20).encode() + bytes([0]) + struct.pack("<I", 0) + struct.pack("<H", len(title)) + title
                row += struct.pack("<H", 5) + b"World" + struct.pack("<H", 0)
                open(os.path.join(rt, "state", "dat-nes.table"), "wb").write(b"RFTB" + bytes([1]) + struct.pack("<I", 1) + row)
                log.write("ruya-gamedata: identification: nes: table of 1 rows\n")
            elif on and waiting:   # ident_nofetch: the helper's fetch failed, as the service says it
                log.write("ruya-gamedata: identification: nes: no table (ident_nofetch); asked again later\n")
            elif not on:
                log.write("ruya-gamedata: identification: nes: no table, and artwork is off: nothing fetched\n")
            print('s "ok"')
        elif member == "FixMatch":
            import json, shutil
            rest = args[args.index(member) + 1:]
            eid, key, value = rest[1], rest[3], rest[5]
            path = os.path.join(rt, "state", "index.json")
            try:
                doc = json.load(open(path, encoding="utf-8"))
            except (OSError, ValueError):
                doc = {"version": 1, "entries": []}
            found = [e for e in doc["entries"] if e["id"] == eid]
            if not found:
                print('s "not-found"')
                sys.exit(0)
            if key != "title":
                print('s "invalid-argument"')
                sys.exit(0)
            found[0]["title"] = value
            json.dump(doc, open(path, "w", encoding="utf-8"))
            print('s "ok"')
        elif member == "SetSystem":
            # ADR-048 A36: what the system has already (the same members' sha1s) and unknown ids are kept, the rest filed.
            import json, shutil
            rest = args[args.index(member) + 1:]
            ids, system = rest[2:2 + int(rest[1])], rest[-1]
            path = os.path.join(rt, "state", "index.json")
            try:
                doc = json.load(open(path, encoding="utf-8"))
            except (OSError, ValueError):
                doc = {"version": 1, "entries": []}
            sha1s = lambda e: sorted(m["sha1"] for m in e["members"])
            kept, filed = [], False
            for eid in ids:
                e = next((e for e in doc["entries"] if e["id"] == eid), None)
                twin = e and next((t for t in doc["entries"] if t["system"] == system and sha1s(t) == sha1s(e)), None)
                if e is None:
                    kept.append(["id", eid, "reason", "not-found"])
                elif twin and "copy_filed" not in bugs:
                    kept.append(["twin", twin["id"], "id", eid, "twin_title", twin["title"], "reason", "duplicate"])
                else:
                    if "set_stays" not in bugs:
                        os.makedirs(os.path.join(rt, "coll", system), exist_ok=True)
                        shutil.move(os.path.join(rt, "coll", e["system"] or "needs-system", eid), os.path.join(rt, "coll", system, eid))
                    e["system"], filed = system, True
            if "kept_order" in bugs:
                kept.reverse()
            if filed:
                json.dump(doc, open(path, "w", encoding="utf-8"))
            print(" ".join(['saa{sv} "ok" %d' % len(kept)] + ["%d " % (len(r) // 2) + " ".join(
                '"%s" s "%s"' % (r[n], r[n + 1]) for n in range(0, len(r), 2)) for r in kept]))
        else:
            print({"ManageList": 'saa{sv} "ok" 0', "ManageSystems": 'sa(ssut) "ok" 1 "nes" "N" 0 0',
                   "Candidates": 'saa{sv} "not-found" 0',
                   "SetSetting": 's "invalid-argument"', "ListLocations": 'saa{sv} "ok" 1'}[member])
    sys.exit(0)
zips_drive = [d for d in (os.path.join(rt, "work", "zips-drive"), os.path.join(os.environ.get("ROMS_MEDIA", ""), "STICK", "ruya-roms-zips"))
              if os.path.isdir(d)]
if tool == "journalctl" and "ruya-romimport@*" in line and zips_drive:
    # RUY-1868 (zips): the scan's and the import's lines of the zip profile's drive; zip_refused: the old rules.
    n = 1 if "zip_refused" in bugs else 0
    if n:
        print('ruya-romimport: problem bad-archive: "Goku.zip" (zip.trailing_data: The zip file has a comment.)')
    print("ruya-romimport: scanned: 2 files, 0 folders, 0 not games, 0 incomplete, %d problems" % n)
    print("ruya-romimport: done: 2 walked, %d entries, %d problems, 303120 bytes staged" % (2 - n, n))
    sys.exit(0)
if tool == "journalctl" and "ruya-romimport@*" in line:
    # RUY-1868: a line per problem, with its file and entry (journal_silent: none).
    if "journal_silent" not in bugs:
        print('ruya-romimport: problem link-or-device: "link.nes"')
        print('ruya-romimport: problem member-missing: "cue/Missing.cue"')
        print('ruya-romimport: problem unsafe-path: "zip/Set.zip" entry "../evil.nes"')
        print('ruya-romimport: problem nested-archive: "zip/Set.zip" entry "inner.zip"')
    print("ruya-romimport: done: 25 walked, 7 entries, 4 problems, 24712 bytes staged")
    print("ruya-romimport: refused: not-the-peer")
    # RUY-1744: the scan's line, its counts as the real helper's for the check's drive.
    print("ruya-romimport: scanned: 15 files, 3 folders, %d not games, 1 incomplete, 3 problems" % (0 if "scan_games" in bugs else 2))
    if "journal_names" in bugs:
        print("ruya-romimport: cannot open good.nes")
    for bug, name in (("journal_gdi", "gdi/Disc.gdi"), ("journal_pregap", "pregap/Pregap.cue")):
        if bug in bugs:
            print("ruya-romimport: cannot open " + name)
    sys.exit(0)
if tool == "journalctl" and "ruya-romfetch@*" in line:
    # RUY-1418 (ident): the helper is asked only when the check's bug says so.
    if "ident_asked" in bugs:
        print("ruya-romfetch: dat nes: table of 1 rows (0 duplicates, 0 invalid dropped), 80 bytes")
    sys.exit(0)
if tool == "journalctl":
    try:
        sys.stdout.write(open(os.path.join(rt, "ident-log"), encoding="utf-8").read())
    except OSError:
        pass
    ids = {n: "c0ffee%026x" % n for n in range(1, 22)}
    if "no_leftout" not in bugs:
        print('ruya-gamedata: index: left out entry 7 ("%s"): 129 members, not 1 to 128' % ids[8])
    # The restart's own lines come first, as in the real journal (RUY-1342).
    print("systemd: Stopping ruya-gamedata.service - RuyaOS game data...")
    print("systemd: ruya-gamedata.service: Deactivated successfully.")
    print("systemd: Stopped ruya-gamedata.service - RuyaOS game data.")
    why = {3: "wr.nes: group- or other-writable (mode 0666)", 4: "own.nes: owned by uid 1000, a uid an app can run as",
           5: "guest.nes: owned by uid 50000, a uid an app can run as", 6: "link.nes: a link on its path; links are not followed",
           7: "fifo.nes: not a regular file (Fifo)",
           20: "x.nes: nes/%s is on another mount (mount id 77, the folder's is 41); it is not crossed" % ids[20],
           21: "y.nes: nes/%s/y.nes is on another mount (mount id 78, the folder's is 41); it is not crossed" % ids[21]}
    for k in (5, 20, 21):  # the real reason is not the one the check expects
        if "errno_%d" % k in bugs:
            why[k] = "other.nes: Operation not permitted (os error 1)"
    for n, w in why.items():
        if not ("silent_" + str(n)) in bugs:
            print("ruya-gamedata: OpenEntry %s: no fd handed out: nes/%s/%s" % (ids[n], ids[n], w))
    sys.exit(0)
if tool == "systemd-analyze":
    print("-> Overall exposure level for ruya-gamedata.service: 0.8 SAFE")
    sys.exit(0)
if tool == "probe" and args[0] in ("romscan", "romimport") and zips_drive and os.path.samefile(args[1], zips_drive[0]):
    # RUY-1868 (zips): what the real helper sends for the zip profile's drive (checked on the host against the
    # helper itself); zip_refused: as the helper did before RUY-1868, the TorrentZip a problem.
    bad_zip = "zip_refused" in bugs
    if bad_zip:
        print("PROBLEM bad-archive path=Goku.zip inner=")
    if args[0] == "romscan":
        if not bad_zip:
            print("SCANENTRY file group=gba members=1 discs=1 unchecked=0 bytes=262144 names=Goku (TorrentZip).gba")
        print("SCANENTRY file group=nes members=1 discs=1 unchecked=0 bytes=40976 names=Sonic (7z).nes")
        print("SCANDONE files=2 folders=0 not_games=0 incomplete=0 problems=%d" % bad_zip)
    else:
        if not bad_zip:
            print("ENTRY file path=Goku.zip inner=Goku (TorrentZip).gba members=1 discs=1 primary=%s names=Goku (TorrentZip).gba staged=1" % ("0" * 40))
        print("ENTRY file path=Sonic.7z inner=Sonic (7z).nes members=1 discs=1 primary=%s names=Sonic (7z).nes staged=2" % ("0" * 40))
        print("DONE walked=2 entries=%d problems=%d bytes=303120 not_games=0" % (2 - bad_zip, bad_zip))
    sys.exit(0)
if tool == "probe" and args[0] in ("romscan", "romimport") and os.path.isfile(os.path.join(args[1], "isolinux", "isolinux.bin")):
    # RUY-1871 (ADR-048 A20): what the real helper sends for the boot-tree stick (checked on the host against the
    # helper itself: ruya-romimport's tests/allowlist.rs); boot_needs_system: as the helper did before A20, the boot
    # files and the ISO entries that need a system; boot_staged: the import stages them too.
    drive = args[1]
    size = lambda rel: os.path.getsize(os.path.join(drive, rel))
    junk = [("isolinux/isolinux.bin", "isolinux.bin"), ("isolinux/kernel.img", "kernel.img"), ("images/pxeboot.img", "pxeboot.img"),
            ("efi/boot.img", "boot.img"), ("Fedora-Live.iso", "Fedora-Live.iso")]
    games = [("file", "nes", "Games/Zelda.nes", ["Zelda.nes"]), ("file", "gba", "Games/Advance.gba", ["Advance.gba"]),
             ("cue", "saturn", "Games/Panzer/Panzer.cue", ["Panzer.cue", "Panzer (Track 1).bin"]),
             ("file", "gamecube", "Games/Cube.iso", ["Cube.iso"])]
    folder = lambda rel: os.path.dirname(rel)
    if args[0] == "romscan":
        print("ARCHIVE Documents.zip")
        for kind, group, rel, names in games:
            print("SCANENTRY %s group=%s members=%d discs=1 unchecked=0 bytes=%d names=%s" % (kind, group, len(names),
                  sum(size(os.path.join(folder(rel), n)) for n in names), ",".join(names)))
        if "boot_needs_system" in bugs:
            for rel, name in junk:
                print("SCANENTRY file group=- members=1 discs=1 unchecked=0 bytes=%d names=%s" % (size(rel), name))
        print("SCANDONE files=15 folders=7 not_games=%d incomplete=0 problems=0" % (7 if "boot_needs_system" in bugs else 12))
    else:
        print("ARCHIVE Documents.zip")
        entries = [(k, rel, names) for k, _, rel, names in games]
        if "boot_staged" in bugs:
            entries += [("file", rel, [name]) for rel, name in junk]
        n = 0
        for kind, rel, names in entries:
            staged = list(range(n + 1, n + 1 + len(names)))
            n += len(names)
            print("ENTRY %s path=%s inner= members=%d discs=1 primary=%s names=%s staged=%s" % (kind, rel, len(names), "0" * 40,
                  ",".join(names), ",".join(str(s) for s in staged)))
        print("DONE walked=22 entries=%d problems=0 bytes=0 not_games=%d" % (len(entries), 16 - len(entries)))
        for s in range(1, n + 1):
            print("STAGED %d 640 ruya-romimport ruya-romstage 1" % s)
    sys.exit(0)
if tool == "probe" and args[0] == "romscan" and os.path.isfile(os.path.join(args[1], "Signed.iso")):
    # RUY-1899 (signature): what the real helper's scan sends for the synthetic xiso (checked on the host against the
    # helper and its xiso fixture); sig_unsigned: as the helper did before RUY-1899, the xiso a "" entry.
    # RUY-1900: the PlayStation discs by their iso9660 lookup (sig_ps_unsigned: as the helper did before A19, not games).
    size = lambda n: os.path.getsize(os.path.join(args[1], n))
    print("SCANENTRY file group=%s members=1 discs=1 unchecked=0 bytes=%d names=Signed.iso" % ("-" if "sig_unsigned" in bugs else "xbox", size("Signed.iso")))
    if "sig_ps_unsigned" not in bugs:
        print("SCANENTRY file group=psx members=1 discs=1 unchecked=0 bytes=%d names=Ps1.bin" % size("Ps1.bin"))
        print("SCANENTRY file group=ps2 members=1 discs=1 unchecked=0 bytes=%d names=Ps2.iso" % size("Ps2.iso"))
    print("SCANDONE files=3 folders=0 not_games=%d incomplete=0 problems=0" % (2 if "sig_ps_unsigned" in bugs else 0))
    sys.exit(0)
if tool == "probe" and args[0] == "romscan":
    # vm-roms-probe.py romscan <drive> (RUY-1744): what the real helper's scan sends for the check's fixture
    # drive, the sizes read from that drive.
    drive = args[1]
    size = lambda rel: os.path.getsize(os.path.join(drive, rel))
    if who == "root" and "peer_ok" not in bugs:
        print("REFUSED not-the-peer")
        sys.exit(0)
    print("ARCHIVE zip/Set.zip")
    print("PROBLEM link-or-device path=link.nes inner=")
    print("PROBLEM unsafe-path path=zip/Set.zip inner=../evil.nes")
    print("PROBLEM nested-archive path=zip/Set.zip inner=inner.zip")
    if "scan_missing_problem" in bugs:
        print("PROBLEM member-missing path=cue/Missing.cue inner=")
    else:
        print("INCOMPLETE title=Missing missing=Missing.bin")
    tracks = ["Game (Track %d).bin" % n for n in (1, 2, 3)]
    game = ["Game.cue"] + tracks
    print("SCANENTRY cue group=- members=4 discs=1 unchecked=0 bytes=%d names=%s" % (sum(size("cue/" + n) for n in game), ",".join(game)))
    discs = ["Game.m3u", "Game (Disc 1).cue", "Game (Disc 1).bin", "Game (Disc 2).cue", "Game (Disc 2).bin"]
    print("SCANENTRY m3u group=- members=5 discs=%d unchecked=0 bytes=%d names=%s" % (1 if "m3u_discs" in bugs else 2, sum(size("m3u/" + n) for n in discs), ",".join(discs)))
    print("SCANENTRY cue group=- members=2 discs=1 unchecked=0 bytes=4200 names=Set.cue,Set.bin")
    print("SCANENTRY file group=%s members=1 discs=1 unchecked=0 bytes=%d names=good.nes" % ("-" if "scan_group" in bugs else "nes", size("good.nes")))
    if "scan_games" in bugs:
        print("SCANENTRY file group=- members=1 discs=1 unchecked=0 bytes=8 names=README.txt")
    if "scan_staged" in bugs:
        os.makedirs(os.path.join(rt, "romstage"), exist_ok=True)
        open(os.path.join(rt, "romstage", "1"), "w").close()
    print("SCANDONE files=15 folders=3 not_games=%d incomplete=%d problems=%d" % (0 if "scan_games" in bugs else 2, 0 if "scan_missing_problem" in bugs else 1, 4 if "scan_missing_problem" in bugs else 3))
    sys.exit(0)
if tool == "probe" and args[0] == "romimport":
    # vm-roms-probe.py romimport <drive> <job> (RUY-1309): what the real helper sends for the check's
    # fixture drive, its hashes read from the drive the check made.
    import hashlib
    drive = args[1]
    sha = lambda rel: hashlib.sha1(open(os.path.join(drive, rel), "rb").read()).hexdigest()
    if who == "nobody":
        print("CONNECT EACCES" if "nobody_connects" not in bugs else "REFUSED not-the-peer")
        sys.exit(0)
    if who == "root" and "peer_ok" not in bugs:
        print("REFUSED not-the-peer")
        sys.exit(0)
    print("ARCHIVE zip/Set.zip")
    print("PROBLEM link-or-device path=link.nes inner=")
    print("PROBLEM member-missing path=cue/Missing.cue inner=")
    print("PROBLEM unsafe-path path=zip/Set.zip inner=../evil.nes")
    print("PROBLEM nested-archive path=zip/Set.zip inner=inner.zip")
    tracks = ["Game (Track %d).bin" % n for n in (1, 2, 3)]
    if "set_split" in bugs:
        for n, t in enumerate(tracks):
            print("ENTRY file path=cue/%s inner= members=1 discs=1 primary=%s names=%s staged=%d" % (t, sha("cue/" + t), t, n + 1))
    else:
        print("ENTRY cue path=cue/Game.cue inner= members=4 discs=1 primary=%s names=Game.cue,%s staged=1,2,3,4" % (sha("cue/" + tracks[0]), ",".join(tracks)))
    discs = ["Game (Disc 1).cue", "Game (Disc 1).bin", "Game (Disc 2).cue", "Game (Disc 2).bin"]
    print("ENTRY m3u path=m3u/Game.m3u inner= members=5 discs=%d primary=%s names=Game.m3u,%s staged=5,6,7,8,9" % (1 if "m3u_discs" in bugs else 2, sha("m3u/Game (Disc 2).bin" if "m3u_primary" in bugs else "m3u/Game (Disc 1).bin"), ",".join(discs)))
    print("ENTRY cue path=zip/Set.zip inner=Set/Set.cue members=2 discs=1 primary=%s names=Set.cue,Set.bin staged=10,11" % ("0" * 40))
    print("ENTRY file path=good.nes inner= members=1 discs=1 primary=%s names=good.nes staged=12" % sha("good.nes"))
    # The headered .smc: the sha1 of the bytes after its copier header (ADR-048 A23), of the whole file with smc_whole.
    smc = open(os.path.join(drive, "snes/Headered.smc"), "rb").read()
    print("ENTRY file path=snes/Headered.smc inner= members=1 discs=1 primary=%s names=Headered.smc staged=13" % hashlib.sha1(smc if "smc_whole" in bugs else smc[512:]).hexdigest())
    # The gdi (gdi_audio: the audio track's hash, its largest file) and the pregap cue (cue_first: its first data track's
    # hash, as before ADR-048 A29; boot_at_0: its signature read at the file's first byte).
    print("ENTRY gdi path=gdi/Disc.gdi inner= members=4 discs=1 primary=%s names=Disc.gdi,t1.bin,t2.raw,t3.bin staged=14,15,16,17 boot=3@0" % sha("gdi/t2.raw" if "gdi_audio" in bugs else "gdi/t3.bin"))
    print("ENTRY cue path=pregap/Pregap.cue inner= members=3 discs=1 primary=%s names=Pregap.cue,p1.bin,p2.bin staged=18,19,20 boot=1@%d" % (sha("pregap/p1.bin" if "cue_first" in bugs else "pregap/p2.bin"), 0 if "boot_at_0" in bugs else 352800))
    print("DONE walked=25 entries=%d problems=4 bytes=24712 not_games=0" % (9 if "set_split" in bugs else 7))
    for n in range(1, 21):
        print("STAGED %d %s ruya-romimport ruya-romstage 2352" % (n, "644" if "staged_644" in bugs and n == 3 else "640"))
    sys.exit(0)
if tool == "probe" and args[0] in ("media-list", "media-open", "stage-job", "stage-write", "stage-read"):
    # RUY-1449: what each user meets in the media folder and the staging folder.
    if args[0] == "media-list":
        print("LIST ok 1" if who == "ruya-shell" or "acl_gd_list" in bugs else "LIST EACCES")
    elif args[0] == "media-open" and args[1].endswith("romart"):
        # RUY-1796: the art folder is the shell's group's to read, nobody else's.
        readable = who == "ruya-shell" or (who == "1000" and "art_profile_reads" in bugs)
        print("OPEN ok " + open(os.path.join(args[1], args[2])).read()[:16] if readable else "OPEN EACCES")
    elif args[0] == "media-open":
        print("OPEN EACCES" if "acl_gd_missing" in bugs else "OPEN ok ruya-check-stick")
    elif args[0] == "stage-job":
        print("JOB EROFS" if "rw_missing" in bugs else "JOB ok %s ruya-gamedata ruya-romstage" % ("2770" if "job_setgid" in bugs else "770"))
    elif args[0] == "stage-write":
        print("WROTE 640 ruya-romimport %s" % ("ruya-romimport" if "helper_group" in bugs else "ruya-romstage"))
    elif "helper_group" in bugs:
        print("READ EACCES")
    else:
        print("READ ok 6")
        print("REMOVED ok")
    sys.exit(0)
if tool == "probe":
    if "art_term" in bugs and args[0] == "gd-art":
        os.kill(int(open(os.environ["FAKE_PIDFILE"]).read()), 15)
    # vm-roms-probe.py gd-open <id> [<user>] | gd-call <socket> <member>
    if args[0] == "gd-call":
        print("CALL ok" if "sandbox_reaches" in bugs else "CALL org.freedesktop.DBus.Error.ServiceUnknown")
        sys.exit(0)
    if args[0] == "gd-art":
        # OpenArt as the service answers it (ADR-048 A33): a record and an fd for each id with a planted file, each id
        # once, no fd for the rest (RUY-1826). art_pipe_on_empty and art_file_on_empty put a placeholder fd back (the
        # image 0.0.121 bug); art_cut is what that did there: the service is off the bus afterwards. art_twice answers
        # a repeated id twice, art_old_token names another file's token.
        ids = [i for i in args[1].split(",") if i]
        well = bool(ids) and all(len(i) == 32 for i in ids)
        status = "ok" if well else "invalid-argument"
        if "art_twice" not in bugs:
            ids = list(dict.fromkeys(ids))
        files = {f.split("-")[0]: f for f in os.listdir(os.environ["ROMS_ART"]) if f.split("-")[1] == "cover"}
        given = [i for i in ids if well and i in files]
        fds = len(given) or (1 if bugs & {"art_pipe_on_empty", "art_file_on_empty"} else 0)
        print("ART status=%s covers=%d fds=%d" % (status, fds, fds))
        for i in given:
            print("COVER id=%s token=%s kind=file flags=%s mode=0640 bytes=%d" % (
                i, "c0ffee00" if "art_old_token" in bugs else files[i].split("-")[2].split(".")[0],
                "O_RDWR" if "art_rdwr" in bugs else "O_RDONLY", os.path.getsize(os.path.join(os.environ["ROMS_ART"], files[i]))))
        if len(given) == 1:
            print("REOPEN art as root O_RDONLY: ok")
            print("REOPEN art as root O_RDWR: %s" % ("ok" if "art_writable" in bugs else "EROFS"))
            print("REOPEN art as root O_WRONLY|O_APPEND: %s" % ("ok" if "art_writable" in bugs else "EROFS"))
        elif not given and "art_cut" in bugs:
            open(os.path.join(rt, "art-cut"), "w").close()
        sys.exit(0)
    rid = args[1]
    n = int(rid[-2:], 16) if len(rid) == 32 else -1
    inplace = os.path.exists(os.path.join(rt, "mounted"))
    def ok(names, mode="0644"):
        print("OPEN status=ok members=%d fds=%d names=%s" % (len(names), len(names), ",".join(names)))
        for name in names:
            print("FD %s flags=O_RDONLY mode=%s uid=980 size=16" % (name, mode))
            if inplace:
                print("REOPEN %s as root O_RDONLY: ok" % name)
                print("REOPEN %s as root O_RDWR: ok" % name)
                if len(args) > 2:
                    print("REOPEN %s as nobody O_RDWR: %s" % (name, "ok" if "drive_writable" in bugs else "EACCES"))
            else:
                print("REOPEN %s as root O_RDONLY: ok" % name)
                print("REOPEN %s as root O_RDWR: %s" % (name, "ok" if "view_writable" in bugs else "EROFS"))
                print("REOPEN %s as root O_WRONLY|O_APPEND: %s" % (name, "ok" if "view_writable" in bugs else "EROFS"))
                if len(args) > 2:
                    print("REOPEN %s as nobody O_RDWR: EACCES" % name)
    refused = "OPEN status=failed members=0 fds=0 names="
    if n == -1:
        print("OPEN status=invalid-argument members=0 fds=0 names=")
    elif n == 1:
        ok(["good.nes"])
    elif n == 2:
        ok(["track01.bin", "disc.cue", "track02.bin"] if "set_order" in bugs else ["disc.cue", "track01.bin", "track02.bin"])
    elif n == 3:
        ok(["wr.nes"], "0666") if "wr_leaves" in bugs else print(refused)
    elif n == 4:
        ok(["own.nes"]) if "own_leaves" in bugs else print(refused)
    elif n in (5, 6, 7):
        print(refused)
    elif n == 8:
        ok(["m1.bin"]) if "big_found" in bugs else print("OPEN status=not-found members=0 fds=0 names=")
    elif n == 9:
        print("OPEN status=not-found members=0 fds=0 names=")
    elif n == 17:
        ok(["good.nes"])
    elif n in (18, 19):
        ok(["x.nes"], "0666") if "ip_wr_leaves" in bugs and n == 18 else print(refused)
    elif n == 20:
        ok(["x.nes"]) if "xd_dir_leaves" in bugs else print(refused)
    elif n == 21:
        ok(["y.nes"]) if "xd_file_leaves" in bugs else print(refused)
    sys.exit(0)
PYEOF
for t in systemctl busctl id stat nsenter journalctl systemd-analyze getfacl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$rt/fake.py" "$t" > "$rt/bin/$t"; chmod +x "$rt/bin/$t"
done
# setpriv as a user: the fake tools read who calls from FAKE_AS.
printf '#!/bin/sh\nu=root\nfor a in "$@"; do case "$a" in --reuid=*) u="${a#--reuid=}" ;; esac; done\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS="$u" exec "$@"\n' > "$rt/bin/setpriv"; chmod +x "$rt/bin/setpriv"
# No chown on the host; mkfifo and ln -s make plain files; mount and umount mark the drive; the proxy exits.
printf '#!/bin/sh\nexit 0\n' > "$rt/bin/mkfs.vfat"; chmod +x "$rt/bin/mkfs.vfat"
# chown also marks the two bugs a seeder can have here: FAKE_BUG=seed_no_primary (RUY-1530) strips every entry's
# "primary" from the index it was just asked to chown, the index a seeder wrote before A11 point 7 was enforced;
# FAKE_BUG=seed_no_discs (RUY-1591) strips every "discs", the index a seeder wrote before the disc count.
cat > "$rt/bin/chown" <<SHIMEOF
#!/bin/sh
case ",\$FAKE_BUG," in *,seed_no_primary,*)
    for a in "\$@"; do case "\$a" in */index.json) "$realpy" -c 'import json, sys; d = json.load(open(sys.argv[1])); [e.pop("primary", None) for e in d["entries"]]; json.dump(d, open(sys.argv[1], "w"))' "\$a" ;; esac; done ;;
esac
case ",\$FAKE_BUG," in *,seed_no_discs,*)
    for a in "\$@"; do case "\$a" in */index.json) "$realpy" -c 'import json, sys; d = json.load(open(sys.argv[1])); [e.pop("discs", None) for e in d["entries"]]; json.dump(d, open(sys.argv[1], "w"))' "\$a" ;; esac; done ;;
esac
exit 0
SHIMEOF
chmod +x "$rt/bin/chown"
# RUY-1449: nsenter running a command (setpriv ...) in the service's namespace is that command here; the
# other nsenter calls (findmnt) are the fake's.
cat > "$rt/bin/nsenter" <<SHIMEOF
#!/bin/sh
case " \$* " in *" setpriv "*) while [ "\$1" != setpriv ]; do shift; done; exec "\$@" ;; esac
exec "$realpy" "$rt/fake.py" nsenter "\$@"
SHIMEOF
chmod +x "$rt/bin/nsenter"
printf '#!/bin/sh\nfor a in "$@"; do f="$a"; done\n: > "$f"\n' > "$rt/bin/mkfifo"; chmod +x "$rt/bin/mkfifo"
printf '#!/bin/sh\nfor a in "$@"; do f="$a"; done\n: > "$f"\n' > "$rt/bin/ln"; chmod +x "$rt/bin/ln"
# A bind (xdev) is one line in $rt/binds, the drive (inplace) the file $rt/mounted.
# RUY-1745: the stick of the media folder unmounted is the file $rt/unplugged until it is mounted again (matched by
# the folder's name: on a Windows host Devices1's fake gives the mount point in its Windows form); findmnt names its source.
cat > "$rt/bin/mount" <<SHIMEOF
#!/bin/sh
case "\$*" in */media/ruya-shell/*) rm -f "$rt/unplugged"; exit 0 ;; esac
case "\$1" in --bind) echo "\$3" >> "$rt/binds" ;; *) : > "$rt/mounted" ;; esac
SHIMEOF
cat > "$rt/bin/umount" <<SHIMEOF
#!/bin/sh
case "\$1" in */media/ruya-shell/*) : > "$rt/unplugged"; exit 0 ;; esac
if grep -qxF "\$1" "$rt/binds" 2>/dev/null; then grep -vxF "\$1" "$rt/binds" > "$rt/binds.new"; mv "$rt/binds.new" "$rt/binds"; else rm -f "$rt/mounted"; fi
SHIMEOF
cat > "$rt/bin/findmnt" <<SHIMEOF
#!/bin/sh
case "\$*" in
    *"FSTYPE "*/NTFS) case ",\$FAKE_BUG," in *,ntfs_kernel,*) echo ntfs3 ;; *) echo fuseblk ;; esac ;;
    *"SOURCE "*/NTFS) case ",\$FAKE_BUG," in *,ntfs_other_disk,*) echo /dev/sdb1 ;; *) echo "$rt/ntfs-disk" ;; esac ;;
    *) echo "/dev/sdb1 vfat rw,nosuid,nodev,relatime" ;;
esac
SHIMEOF
# RUY-2203 (ntfs): scsi_debug's disk is the file \$rt/ntfs-disk while the module is loaded (ntfs_no_module: no such module;
# ntfs_stuck: it does not unload; ntfs_busy: only at the third try, as ntfs-3g closes the disk after umount); lsblk lists it beside the player's own drive. mkntfs writes the least of a volume that
# ntfs_dirty reads: the boot sector and record 3 of the MFT (cluster 1) and of its mirror (cluster 2).
cat > "$rt/bin/modprobe" <<SHIMEOF
#!/bin/sh
echo "\$*" >> "$rt/modprobe-log"
case ",\$FAKE_BUG,:\$1" in
    *,ntfs_no_module,*) exit 1 ;;
    *,ntfs_stuck,*:-r) echo "withheld: Module scsi_debug is in use." >&2; exit 1 ;;
    *,ntfs_busy,*:-r) if [ "\$(grep -c '^-r' "$rt/modprobe-log")" -le 2 ]; then echo "modprobe: FATAL: Module scsi_debug is in use." >&2; exit 1; fi
        rm -rf "$rt/ntfs-disk" "$rt/media/ruya-shell/NTFS" ;;
    *:-r) rm -rf "$rt/ntfs-disk" "$rt/media/ruya-shell/NTFS" ;;
    *) mkdir -p "$rt/media/ruya-shell/NTFS"; : > "$rt/ntfs-disk" ;;
esac
SHIMEOF
# RUY-2204 (room): the collection's file system: 100 MiB used, a 1 GiB game more while it is filed (room_two_copies: twice
# that, a mover that writes it again); room_full: too little is free.
cat > "$rt/bin/df" <<SHIMEOF
#!/bin/sh
echo "a header"
case ",\$FAKE_BUG,:\$*" in
    *,room_full,*=avail*) echo " 3000M" ;;
    *,progress_full,*=avail*) echo " 900M" ;;
    *=avail*) echo " 90000M" ;;
    *) if [ ! -d "$rt/coll/nes/.88888888888888888888888888888888" ]; then echo " 100M"
       else case ",\$FAKE_BUG," in *,room_two_copies,*) echo " 2148M" ;; *) echo " 1124M" ;; esac; : > "$rt/room-seen"; fi ;;
esac
SHIMEOF
chmod +x "$rt/bin/df"
cat > "$rt/bin/lsblk" <<SHIMEOF
#!/bin/sh
echo "/dev/sdb Portable_SSD"
[ ! -e "$rt/ntfs-disk" ] || echo "$rt/ntfs-disk scsi_debug"
SHIMEOF
cat > "$rt/mkntfs.py" <<'PYEOF'
import struct, sys
record = bytearray(1024)
record[:4] = b"FILE"
struct.pack_into("<H", record, 0x14, 0x20)
struct.pack_into("<II", record, 0x20, 0x60, 0x18)              # $VOLUME_NAME, skipped
struct.pack_into("<II", record, 0x38, 0x70, 0x28)              # $VOLUME_INFORMATION, its value 0x18 in
struct.pack_into("<H", record, 0x38 + 0x14, 0x18)
struct.pack_into("<I", record, 0x60, 0xffffffff)
boot = bytearray(512)
boot[3:11] = b"NTFS    "
struct.pack_into("<HB", boot, 0x0b, 512, 8)
struct.pack_into("<QQb", boot, 0x30, 1, 2, -10)
with open(sys.argv[-1], "r+b") as f:
    f.write(boot)
    for table in (0x1000, 0x2000):
        f.seek(table + 3 * 1024)
        f.write(record)
PYEOF
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$realpy" "$rt/mkntfs.py" > "$rt/bin/mkntfs"
chmod +x "$rt/bin/modprobe" "$rt/bin/lsblk" "$rt/bin/mkntfs"
chmod +x "$rt/bin/mount" "$rt/bin/umount" "$rt/bin/findmnt"
printf '#!/bin/sh\nexit 1\n' > "$rt/bin/xdg-dbus-proxy"; chmod +x "$rt/bin/xdg-dbus-proxy"
# sleep: the real one (ADR-058). The check's waits end on their event or a sentinel the fake writes (withheld: ...), so
# they poll once and the real sleep costs nothing; a wait whose end never came idles to its deadline instead of spawning
# fakes in a loop (the prelude's sleep returns at once). The monitors' $mon_pause is a real second.
printf '#!/bin/sh\nexec "%s" "$@"\n' "$real_sleep" > "$rt/bin/sleep"; chmod +x "$rt/bin/sleep"
# ls of the fake /proc/<pid>/root: closed to the service's own uid (not dumpable) unless FAKE_BUG=dumpable.
printf '#!/bin/sh\ncase "$*" in *"%s/proc/"*/root*) case ",$FAKE_BUG," in *,dumpable,*) echo bin; echo usr; exit 0 ;; esac; echo "ls: cannot open directory: Permission denied"; exit 2 ;; esac\nexec "%s" "$@"\n' "$rt" "$(command -v ls)" > "$rt/bin/ls"; chmod +x "$rt/bin/ls"
cat > "$rt/bin/python3" <<SHIMEOF
#!/bin/sh
case "\$*" in *vm-roms-probe.py\ gd-*|*vm-roms-probe.py\ romimport\ *|*vm-roms-probe.py\ romscan\ *|*vm-roms-probe.py\ media-*|*vm-roms-probe.py\ stage-*) shift 2; exec "$realpy" "$rt/fake.py" probe "\$@" ;; esac
exec "$realpy" "\$@"
SHIMEOF
chmod +x "$rt/bin/python3"
: > "$rt/systems.toml"
: > "$vmt_deadlines"   # every roms run passes it to the check (ADR-058; the summary fails on a line in it)
roms() { # <mode> [<argument>]; FAKE_BUG in the environment
    printf 'Name:\truya-gamedata\nUid:\t%s\t%s\t%s\t%s\nCapInh:\t0000000000000000\nCapPrm:\t0000000000000000\nCapEff:\t%s\nCapBnd:\t%s\nCapAmb:\t0000000000000000\n' \
        "${GD_UID:-980}" "${GD_UID:-980}" "${GD_UID:-980}" "${GD_UID:-980}" "${GD_EFF:-0000000000000000}" "${GD_BND:-0000000000000000}" > "$rt/proc/100/status"
    printf 'Inter-|   Receive\n face |bytes\n    lo: 0 0\n' > "$rt/proc/100/net/dev"
    [ -n "${GD_NET:-}" ] && printf '  eth0: 0 0\n' >> "$rt/proc/100/net/dev"
    rm -f "$rt/mounted" "$rt/binds" "$rt/ident-log" "$rt/scan-held" "$rt/scan-n" "$rt/scan-platform" "$rt/unplugged" "$rt/art-cut" "$rt/import-kind" "$rt/ntfs-disk" "$rt/ntfs-seen" "$rt/modprobe-log" "$rt/room-seen"; rm -rf "$rt/media/ruya-shell/NTFS" "$rt/romstage/room-job"; mkdir -p "$rt/gdrun" "$rt/romart"
    printf '%s' "${FAKE_ARTWORK:-true}" > "$rt/artwork"
    rm -f "$rt/stopped" "$rt/loaded-index"; [ ! -f "$rt/state/index.json" ] || cp "$rt/state/index.json" "$rt/loaded-index"
    FAKE_RT="$rt" ROMS_COLL="$rt/coll" ROMS_STATE="$rt/state" ROMS_SYSTEMS="$rt/systems.toml" ROMS_PROC="$rt/proc" ROMS_WORK="$rt/work" ROMS_ART="$rt/romart" \
        ROMS_MEDIA="$rt/media/ruya-shell" ROMS_GD_RUN="$rt/gdrun" ROMS_STAGE="$rt/romstage" ROMS_IMPORT_SOCK="$rt/ruya-romimport.sock" VMT_DEADLINES="$vmt_deadlines" \
        ROMS_PROGRESS_MIB=1 ROMS_SCSI_DEBUG="$rt/scsi_debug" ROMS_DROP_CACHES="$rt/drop_caches" FAKE_PIDFILE="$rt/pid" PATH="$rt/bin:$shims:$PATH" bash -c 'echo $$ > "$FAKE_PIDFILE"; exec bash "$@"' _ "$here/vm-roms-check.sh" "$@" 2>&1
}
# roms_case <mode> <bug>:<FAIL line>: a run of <mode> with that bug FAILs with the line and ends failed. A case of the same
# mode and bug as the case just before reads that run's output again (one bug that breaks two lines is one run, RUY-1949);
# the output is kept in its own variable, so an `out` set between two cases is never taken for the run.
roms_case() {
    [ "${roms_case_ran:-}" = "$1 ${2%%:*}" ] || { roms_case_out="$(FAKE_BUG="${2%%:*}" roms "$1")"; roms_case_ran="$1 ${2%%:*}"; }
    out="$roms_case_out"
    expect_contains "roms $1: ${2%%:*} FAILs" "$out" "${2#*:}"
    expect_contains "roms $1: ${2%%:*} ends failed" "$out" "SOME CHECKS FAILED"
}
#@@ section roms-service uses roms-fake
echo "== vm-roms-check.sh service, policy, fd and inplace: ruya-gamedata (RUY-1153) =="
out="$(roms service)"
for want in "PASS: ruya-gamedata.service is active" "runs as ruya-gamedata (every uid 980)" "its CapEff is 0" "its CapBnd is 0" "its CapAmb is 0" \
    "no network: its namespace has lo only" "it is not dumpable" "$rt/coll is 700 ruya-gamedata" "$rt/state is 700 ruya-gamedata" \
    "systems.toml is 644 root" "is read-only in its namespace" "ListSystems answers ok with 17 systems" "Overall exposure" "ALL CHECKS PASSED"; do
    expect_contains "roms service: $want" "$out" "$want"
done
expect_lacks "roms service: no FAIL when all is well" "$out" "FAIL"
for case in "GD_UID=0:FAIL: the service's uids are '0 0 0 0', want ruya-gamedata's 980" "GD_EFF=0000000000000400:FAIL: its CapEff is '0000000000000400'" \
    "GD_BND=000001ffffffffff:FAIL: its CapBnd is '000001ffffffffff'" "GD_NET=1:FAIL: its network interfaces are 'lo eth0 '" \
    "FAKE_BUG=dumpable:FAIL: its own uid lists /proc/100/root" "FAKE_BUG=state_root:FAIL: $rt/state is '700 root'" \
    "FAKE_BUG=coll_open:FAIL: $rt/coll is '755 ruya-gamedata'" "FAKE_BUG=view_rw:FAIL: the view /run/ruya-gamedata/ro in its namespace is 'xfs rw,relatime'" \
    "FAKE_BUG=few_systems:FAIL: ListSystems:" "FAKE_BUG=down:FAIL: ruya-gamedata.service is not active"; do
    # The command substitution is a subshell: the export stays in it.
    out="$(export "${case%%:*}"; roms service)"
    expect_contains "roms service: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms service: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
out="$(roms policy)"
for want in "PASS: root may call ListSystems" "PASS: ruya-shell may call ListSystems" "PASS: ruya-platform may call ListEntries" \
    "PASS: ruya-platform may call OpenEntry" "PASS: ruya-platform may not call ListSystems" "PASS: ruya-p1 (a profile user) may not call GameData1" \
    "PASS: a sandbox cannot reach GameData1" "PASS: ruya-shell may call CountEntries" "PASS: ruya-shell may call EntriesOn" \
    "PASS: ruya-platform may not call CountEntries" "PASS: ruya-platform may not call EntriesOn" \
    "PASS: ruya-library may call ListEntries" "PASS: ruya-library may not call CountEntries" "PASS: ruya-library may not call EntriesOn" \
    "PASS: ruya-library may not call OpenEntry" "PASS: ruya-library may not call ListSystems" \
    "PASS: ruya-platform may call ListJobs" "PASS: ruya-platform may call CancelJob" "PASS: ruya-platform may call ImportAvailable" \
    "PASS: ruya-platform may not call Import" "PASS: ruya-platform may not call Delete" "ALL CHECKS PASSED"; do
    expect_contains "roms policy: $want" "$out" "$want"
done
expect_lacks "roms policy: no FAIL when all is well" "$out" "FAIL"
for case in "platform_all:FAIL: ruya-platform may not call ListSystems" "profile_allowed:FAIL: ruya-p1 (a profile user) may not call GameData1" \
    "platform_denied:FAIL: ruya-platform may call ListEntries" "sandbox_reaches:FAIL: a sandbox cannot reach GameData1" \
    "platform_shell_only:FAIL: ruya-platform may not call CountEntries" \
    "library_denied:FAIL: ruya-library may call ListEntries" "library_shell_only:FAIL: ruya-library may not call CountEntries" \
    "library_open:FAIL: ruya-library may not call OpenEntry" "library_all:FAIL: ruya-library may not call ListSystems" \
    "platform_jobs_denied:FAIL: ruya-platform may call ListJobs" "platform_jobs_denied:FAIL: ruya-platform may call CancelJob" \
    "platform_jobs_denied:FAIL: ruya-platform may call ImportAvailable" \
    "platform_import:FAIL: ruya-platform may not call Import" "platform_delete:FAIL: ruya-platform may not call Delete"; do
    out="$(FAKE_BUG="${case%%:*}" roms policy)"
    expect_contains "roms policy: ${case%%:*} FAILs" "$out" "${case#*:}"
done
#@@ section roms-fd slow uses roms-fake
out="$(roms fd)"
for want in "PASS: the entry of 129 members is left out" "PASS: a good member: ok, one fd" "PASS: its fd is O_RDONLY" "PASS: it reopens read-only" \
    "PASS: root cannot reopen it for writing: EROFS" "PASS: nobody cannot reopen it for writing" "PASS: a set of three: three fds in the index's order" \
    "PASS: wr.nes is refused" "PASS: own.nes is refused" "PASS: guest.nes is refused" "PASS: link.nes is refused" "PASS: fifo.nes is refused" \
    "PASS: the journal says why own.nes stayed" "PASS: the left-out entry is not found" "PASS: an id that is not one is invalid" "ALL CHECKS PASSED"; do
    expect_contains "roms fd: $want" "$out" "$want"
done
expect_lacks "roms fd: no FAIL when all is well" "$out" "FAIL"
idx="$(cat "$rt/state/index.json" 2>/dev/null)"
[ -z "$idx" ] && [ ! -d "$rt/coll/nes" ] && [ ! -d "$rt/work/index-backup" ] && pass "roms fd: the planted entries and index are gone afterwards" \
    || fail "roms fd: left behind: index '${idx:0:40}', $(ls "$rt/coll" 2>&1 | tr '\n' ' ')"
for case in "wr_leaves:FAIL: wr.nes is refused" "own_leaves:FAIL: own.nes is refused" "view_writable:FAIL: root cannot reopen it for writing" \
    "big_found:FAIL: the left-out entry is not found" "no_leftout:FAIL: the entry of 129 members is left out" "set_order:FAIL: a set of three" \
    "silent_5:FAIL: the journal says why guest.nes stayed"; do
    out="$(FAKE_BUG="${case%%:*}" roms fd)"
    expect_contains "roms fd: ${case%%:*} FAILs" "$out" "${case#*:}"
done
# RUY-1342: a refused open that the journal explains otherwise prints that line, not the restart's Stopping lines.
out="$(FAKE_BUG=errno_5 roms fd)"
expect_contains "roms fd: a journal reason that is not the expected one is printed" "$out" "other.nes: Operation not permitted (os error 1)"
expect_lacks "roms fd: the failure does not show the restart's Stopping lines" "$out" "Stopping ruya-gamedata"
# The same for xdev (RUY-1344's check_xdev reads the journal through open_journal too).
for k in 20 21; do
    out="$(FAKE_BUG=errno_$k roms xdev)"
    expect_contains "roms xdev: a journal reason that is not the expected one is printed (entry $k)" "$out" "other.nes: Operation not permitted (os error 1)"
    expect_lacks "roms xdev: the failure does not show the restart's Stopping lines (entry $k)" "$out" "Stopping ruya-gamedata"
done
# A real index is kept: planted around, put back byte for byte.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
roms fd >/dev/null
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && pass "roms fd: the real index is put back" || fail "roms fd: the real index is not put back: $(cat "$rt/state/index.json")"
rm -f "$rt/state/index.json"
#@@ section roms-drive uses roms-fake
out="$(roms inplace)"
for want in "PASS: the drive reached the service's view read-write" "PASS: a 0666 file on the drive is refused" \
    "PASS: a file a profile uid owns on the drive is refused" "PASS: a good file on the drive: ok, one fd" "PASS: its fd does not reopen for writing as nobody" "ALL CHECKS PASSED"; do
    expect_contains "roms inplace: $want" "$out" "$want"
done
expect_lacks "roms inplace: no FAIL when all is well" "$out" "FAIL"
# RUY-1342: findmnt prints the mount underneath (xfs ro) and then the drive; only the top one is the view.
expect_lacks "roms inplace: the mount underneath the drive is not what is judged" "$out" "xfs ro"
[ ! -f "$rt/mounted" ] && pass "roms inplace: the drive is unmounted afterwards" || fail "roms inplace: the drive is still mounted"
for case in "no_propagation:FAIL: the drive mounted after the start is not the service's view read-write" "ip_wr_leaves:FAIL: a 0666 file on the drive is refused" \
    "drive_writable:FAIL: its fd does not reopen for writing as nobody"; do
    out="$(FAKE_BUG="${case%%:*}" roms inplace)"
    expect_contains "roms inplace: ${case%%:*} FAILs" "$out" "${case#*:}"
done
# RUY-1344: xdev, a folder bound onto an entry and a file bound over a member after the start.
out="$(roms xdev)"
for want in "PASS: a folder bound onto an entry is refused" "PASS: the journal names the other mount: the entry folder" \
    "PASS: a file bound over a member is refused" "PASS: the journal names the other mount: the member" "ALL CHECKS PASSED"; do
    expect_contains "roms xdev: $want" "$out" "$want"
done
expect_lacks "roms xdev: no FAIL when all is well" "$out" "FAIL"
[ ! -s "$rt/binds" ] && [ ! -d "$rt/coll/nes" ] && [ ! -d "$rt/work/outside" ] && pass "roms xdev: the binds are unmounted and the planted files gone" \
    || fail "roms xdev: left behind: binds '$(cat "$rt/binds" 2>/dev/null | tr '\n' ' ')', $(ls "$rt/coll" "$rt/work" 2>&1 | tr '\n' ' ')"
for case in "xd_dir_leaves:FAIL: a folder bound onto an entry is refused" "xd_file_leaves:FAIL: a file bound over a member is refused" \
    "silent_20:FAIL: the journal names the other mount: the entry folder" "silent_21:FAIL: the journal names the other mount: the member"; do
    out="$(FAKE_BUG="${case%%:*}" roms xdev)"
    expect_contains "roms xdev: ${case%%:*} FAILs" "$out" "${case#*:}"
done
#@@ section roms-seed uses roms-fake
# RUY-144: seed leaves a two-disc set (five members, ONE entry) and a single file for vm-library-check.sh roms;
# seedids names them; clean removes them and puts the real index back.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
ids="$(roms seedids)"
[ "$ids" = "c0ffee$(printf '%026x' 22) c0ffee$(printf '%026x' 23)" ] && pass "roms seedids: the set's id, then the file's" || fail "roms seedids: '$ids'"
out="$(roms seed)"
expect_contains "roms seed: the two entries are listed" "$out" "PASS: the seeded entries are listed: two, the set once"
expect_contains "roms seed: ends passed" "$out" "ALL CHECKS PASSED"
seeded="$("$realpy" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join("%s:%d:%d" % (e["id"][-2:], len(e["members"]), e["primary"]) for e in d["entries"]))' "$rt/state/index.json" 2>&1)"
# RUY-1530 (ADR-048 A11 point 7): each entry names its primary, the set's the first disc's d1.bin (index 2), the file's 0.
[ "$seeded" = "16:5:2 17:1:0" ] && pass "roms seed: the index holds the set (primary d1.bin) and the file, and is left" || fail "roms seed: index '$seeded'"
[ -f "$rt/coll/nes/${ids%% *}/d2.bin" ] && [ -d "$rt/work/index-backup" ] && pass "roms seed: the files and the real index's backup are left" \
    || fail "roms seed: left nothing: $(ls -R "$rt/coll" "$rt/work" 2>&1 | tr '\n' ' ')"
out="$(roms clean)"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/nes" ] && [ ! -d "$rt/work/index-backup" ] \
    && pass "roms clean: the seed is gone and the real index is back" || fail "roms clean: left '$(cat "$rt/state/index.json")', $(ls "$rt/coll" 2>&1 | tr '\n' ' ')"
# RUY-1307: seed big adds the set of 128 (RUY-1530: the descriptor m000.cue, then m001.bin the primary, to m127.bin) for
# vm-platform-check.sh roms; seedids big names it third.
ids="$(roms seedids big)"
[ "$ids" = "c0ffee$(printf '%026x' 22) c0ffee$(printf '%026x' 23) c0ffee$(printf '%026x' 28)" ] && pass "roms seedids big: the set, the file, the set of 128" \
    || fail "roms seedids big: '$ids'"
out="$(roms seed big)"
expect_contains "roms seed big: the three entries and the covers' 31 are listed" "$out" "PASS: the seeded entries are listed: 34 (31 of them for their covers), the set once"
seeded="$("$realpy" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join("%s:%d:%s:%d" % (e["id"][-2:], len(e["members"]), e["members"][0]["name"], e["primary"]) for e in d["entries"][:3]))' "$rt/state/index.json" 2>&1)"
[ "$seeded" = "16:5:set.m3u:2 17:1:one.nes:0 1c:128:m000.cue:1" ] && pass "roms seed big: the index holds the set of 128, the descriptor m000.cue first, m001.bin the primary" || fail "roms seed big: index '$seeded'"
[ -f "$rt/coll/nes/c0ffee$(printf '%026x' 28)/m127.bin" ] && pass "roms seed big: its 128th member is planted" || fail "roms seed big: no m127.bin"
# RUY-1798, RUY-2140: and 32 covers in the art store's form, the single file's first, each of an entry of the index and with
# the token and the bytes seedart names.
f="$rt/romart/c0ffee$(printf '%026x' 23)-cover-c0ffee02.webp"
roms seedart > "$rt/work/seedart"
planted="$("$realpy" -c '
import hashlib, json, os, sys
art, index, lines = sys.argv[1], sys.argv[2], open(sys.argv[3]).read().split()
ids = {e["id"] for e in json.load(open(index, encoding="utf-8"))["entries"]}
good = [l for l in lines for i, t, how, sha in [l.split(":")] if i in ids and how == "O_RDONLY"
        and hashlib.sha1(open(os.path.join(art, "%s-cover-%s.webp" % (i, t)), "rb").read()).hexdigest() == sha]
print(len(lines), len(good), len(set(l.split(":")[3] for l in good)), len(os.listdir(art)), lines[0].split(":")[0][-2:])
' "$rt/romart" "$rt/state/index.json" "$rt/work/seedart" 2>&1)"
[ "$planted" = "32 32 32 32 17" ] && pass "roms seed big: 32 covers are planted, each the token and the bytes seedart names" \
    || fail "roms seed big: seedart's lines, the planted ones, their different bytes, the files: '$planted'"
roms clean >/dev/null
[ ! -d "$rt/coll/nes" ] && pass "roms clean: the set of 128 is gone too" || fail "roms clean after seed big: $(ls "$rt/coll/nes" 2>&1 | tr '\n' ' ')"
[ ! -e "$f" ] && [ -z "$(ls -A "$rt/romart")" ] && pass "roms clean: the seeded covers are gone" || fail "roms clean after seed big: left $(ls "$rt/romart" | tr '\n' ' ')"
# RUY-1534: seed chip8 <file> plants that file alone as an entry of the system chip8, its size and sha1 in the index (the
# nes seed's members are 16 bytes); seedids chip8 names it; clean removes it and puts the real index back.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
printf 'a chip8 program of 24 b.' > "$rt/work/c8.rom"
ids="$(roms seedids chip8)"
[ "$ids" = "c0ffee$(printf '%026x' 29)" ] && pass "roms seedids chip8: the chip8 entry's id alone" || fail "roms seedids chip8: '$ids'"
out="$(roms seed chip8 "$rt/work/c8.rom")"
expect_contains "roms seed chip8: the entry is listed" "$out" "PASS: the chip8 entry is listed"
expect_contains "roms seed chip8: ends passed" "$out" "ALL CHECKS PASSED"
seeded="$("$realpy" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join("%s:%s:%d:%s:%d" % (e["id"][-2:], e["system"], len(e["members"]), e["members"][0]["name"], e["members"][0]["size"]) for e in d["entries"]))' "$rt/state/index.json" 2>&1)"
[ "$seeded" = "1d:chip8:1:test.ch8:24" ] && pass "roms seed chip8: the index holds the one chip8 entry with the file's size" || fail "roms seed chip8: index '$seeded'"
# RUY-2110: seed chip8 <file> <file2> over it: both entries, in this order; seedids chip8 two names them.
printf 'a chip8 program of 25 by.' > "$rt/work/c8b.rom"
two="$(roms seedids chip8 two)"
[ "$two" = "$ids c0ffee$(printf '%026x' 34)" ] && pass "roms seedids chip8 two: the second's id behind the first's" || fail "roms seedids chip8 two: '$two'"
out="$(roms seed chip8 "$rt/work/c8.rom" "$rt/work/c8b.rom")"
expect_contains "roms seed chip8: two files are two entries" "$out" "PASS: the two chip8 entries are listed"
seeded="$("$realpy" -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join("%s:%d" % (e["id"], e["members"][0]["size"]) for e in d["entries"]))' "$rt/state/index.json" 2>&1)"
[ "$seeded" = "$ids:24 ${two#* }:25" ] && cmp -s "$rt/work/c8b.rom" "$rt/coll/chip8/${two#* }/test.ch8" && pass "roms seed chip8: the index holds both, the second as given" || fail "roms seed chip8 of two: index '$seeded'"
cmp -s "$rt/work/c8.rom" "$rt/coll/chip8/$ids/test.ch8" && pass "roms seed chip8: the file is planted as given" || fail "roms seed chip8: no planted file: $(ls -R "$rt/coll" 2>&1 | tr '\n' ' ')"
roms clean >/dev/null
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/chip8" ] && pass "roms clean: the chip8 entry is gone and the real index is back" \
    || fail "roms clean after seed chip8: '$(cat "$rt/state/index.json")', $(ls "$rt/coll" 2>&1 | tr '\n' ' ')"
# RUY-1800: seed cover <file> <picture>: that entry with the picture as its box art; clean removes both.
printf 'RIFF a picture' > "$rt/work/cover.pic"
f="$rt/romart/$ids-cover-c0ffee01.webp"
out="$(roms seed cover "$rt/work/c8.rom" "$rt/work/cover.pic")"
expect_contains "roms seed cover: the entry is listed" "$out" "PASS: the chip8 entry is listed"
expect_contains "roms seed cover: with its art" "$out" "PASS: the entry has the cover's token as art"
expect_contains "roms seed cover: ends passed" "$out" "ALL CHECKS PASSED"
cmp -s "$rt/work/cover.pic" "$f" && pass "roms seed cover: the picture is planted as given" || fail "roms seed cover: $(ls "$rt/romart" | tr '\n' ' ')"
roms clean >/dev/null
[ ! -e "$f" ] && [ ! -d "$rt/coll/chip8" ] && pass "roms clean: the entry and its cover are gone" || fail "roms clean after seed cover: $(ls "$rt/romart" "$rt/coll" | tr '\n' ' ')"
expect_contains "roms seed cover: a picture that is not there FAILs" "$(roms seed cover "$rt/work/c8.rom" "$rt/work/none.pic")" "FAIL: no picture at '$rt/work/none.pic'"
rm -f "$rt/work/cover.pic"
out="$(roms seed chip8 "$rt/work/none.rom")"
expect_contains "roms seed chip8: a ROM that is not there FAILs" "$out" "FAIL: no ROM at '$rt/work/none.rom'"
rm -f "$rt/work/c8.rom" "$rt/work/c8b.rom"
out="$(FAKE_BUG=seed_lost roms seed)"
expect_contains "roms seed: entries GameData1 does not list FAIL" "$out" "FAIL: the seeded entries are listed"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/nes" ] && pass "roms seed: a failed seed cleans up itself" \
    || fail "roms seed: a failed seed left '$(cat "$rt/state/index.json")'"
rm -f "$rt/state/index.json"
# RUY-1530: a seeded index that breaks the member order (no primary: the set's primary is its descriptor) is left out
# by the service, so the seed's own listing check fails; it cleans up after itself.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
out="$(FAKE_BUG=seed_no_primary roms seed)"
expect_contains "roms seed: an index that breaks the member order FAILs the listing" "$out" "FAIL: the seeded entries are listed"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/nes" ] && pass "roms seed: a seed that broke the order cleans up too" \
    || fail "roms seed: a seed that broke the order left '$(cat "$rt/state/index.json")'"
rm -f "$rt/state/index.json"
# RUY-1591: a seeded index without disc counts is left out by the service, so the seed's listing check fails.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
out="$(FAKE_BUG=seed_no_discs roms seed)"
expect_contains "roms seed: an index without disc counts FAILs the listing" "$out" "FAIL: the seeded entries are listed"
rm -f "$rt/state/index.json"
# RUY-144: vm-library-check.sh romsjudge reads ListItems (busctl --json=short): each seeded entry one game.
rj_rec() { # <entry> <members> <discs> [source] [available] [launch]
    printf '{"id":{"type":"s","data":"rom:%s"},"kind":{"type":"s","data":"game"},"source":{"type":"s","data":"%s"},"launch":{"type":"s","data":"%s"},"rom_system":{"type":"s","data":"nes"},"rom_system_name":{"type":"s","data":"Nintendo Entertainment System"},"rom_members":{"type":"u","data":%s},"rom_discs":{"type":"u","data":%s},"installations":{"type":"aa{sv}","data":[{"id":{"type":"s","data":"rom:%s"},"source":{"type":"s","data":"%s"},"launch":{"type":"s","data":"%s"},"available":{"type":"b","data":%s},"preferred":{"type":"b","data":true}}]}}' \
        "$1" "${4:-rom}" "${6:-}" "$2" "$3" "$1" "${4:-rom}" "${6:-}" "${5:-true}"
}
rj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" romsjudge "${@:2}" 2>&1; }
S=c0ffee$(printf '%026x' 22); O=c0ffee$(printf '%026x' 23)
good="$(ij_list "$(rj_rec "$S" 5 2)" "$(rj_rec "$O" 1 1)")"
expect_contains "vm-library-check.sh romsjudge present: one game per entry passes" "$(rj "$good" present "$S" "$O")" "PASS: roms_judge present"
split="$(ij_list "$(rj_rec "$S" 5 2)" "$(rj_rec "$S" 1 1)" "$(rj_rec "$O" 1 1)")"
expect_contains "vm-library-check.sh romsjudge present: a set listed twice fails" "$(rj "$split" present "$S" "$O")" "2 records hold rom:$S"
expect_contains "vm-library-check.sh romsjudge present: a missing entry fails" "$(rj "$(ij_list "$(rj_rec "$S" 5 2)")" present "$S" "$O")" "0 records hold rom:$O"
expect_contains "vm-library-check.sh romsjudge present: a wrong disc count fails" "$(rj "$(ij_list "$(rj_rec "$S" 5 5)" "$(rj_rec "$O" 1 1)")" present "$S" "$O")" "5 members and 5 discs, want 5 and 2"
expect_contains "vm-library-check.sh romsjudge present: a launch spec fails" "$(rj "$(ij_list "$(rj_rec "$S" 5 2 rom true flatpak:x)" "$(rj_rec "$O" 1 1)")" present "$S" "$O")" "FAIL: roms_judge present"
expect_contains "vm-library-check.sh romsjudge present: an unavailable entry fails" "$(rj "$(ij_list "$(rj_rec "$S" 5 2)" "$(rj_rec "$O" 1 1 rom false)")" present "$S" "$O")" "rom:$O installations"
expect_contains "vm-library-check.sh romsjudge gone: none listed passes" "$(rj "$(ij_list)" gone "$S" "$O")" "PASS: roms_judge gone"
expect_contains "vm-library-check.sh romsjudge gone: one left fails" "$(rj "$(ij_list "$(rj_rec "$O" 1 1)")" gone "$S" "$O")" "rom:$O is still listed"
expect_contains "vm-library-check.sh romsjudge: no reply fails" "$(rj "" present "$S" "$O")" "no ListItems reply"
# RUY-1880: vm-library-check.sh addedjudge reads ListItems (busctl --json=short): `added` of an item that was there at
# the baseline is 0, of one that arrived after it a time since the floor; a restart's records are judged the same way.
aj_rec() { # <item id> <added>
    printf '{"id":{"type":"s","data":"%s"},"added":{"type":"x","data":%s},"installations":{"type":"aa{sv}","data":[{"id":{"type":"s","data":"%s"},"source":{"type":"s","data":"flatpak"},"preferred":{"type":"b","data":true}}]}}' "$1" "$2" "$1"
}
aj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" addedjudge "${@:2}" 2>&1; }
aj_now="$(date +%s)"; aj_floor=$((aj_now - 60))
aj_good="$(ij_list "$(aj_rec flatpak:org.ruyaos.RomManager 0)" "$(aj_rec flatpak:t.New "$aj_now")" "$(aj_rec rom:c0ffee 0)")"
expect_contains "vm-library-check.sh addedjudge: a baseline item 0 and a new one since the floor pass" "$(aj "$aj_good" "$aj_floor" flatpak:org.ruyaos.RomManager=zero flatpak:t.New=new)" "PASS: added_judge"
expect_contains "vm-library-check.sh addedjudge: a baseline item with a time fails" "$(aj "$(ij_list "$(aj_rec flatpak:org.ruyaos.RomManager "$aj_now")")" "$aj_floor" flatpak:org.ruyaos.RomManager=zero)" "added $aj_now, want 0"
expect_contains "vm-library-check.sh addedjudge: a new item with 0 fails" "$(aj "$(ij_list "$(aj_rec flatpak:t.New 0)")" "$aj_floor" flatpak:t.New=new)" "flatpak:t.New added 0, want a time since $aj_floor"
expect_contains "vm-library-check.sh addedjudge: a time before the floor fails" "$(aj "$(ij_list "$(aj_rec flatpak:t.New $((aj_floor - 5)))")" "$aj_floor" flatpak:t.New=new)" "want a time since $aj_floor"
expect_contains "vm-library-check.sh addedjudge: a time in the future fails" "$(aj "$(ij_list "$(aj_rec flatpak:t.New $((aj_now + 3600)))")" "$aj_floor" flatpak:t.New=new)" "want a time since $aj_floor"
expect_contains "vm-library-check.sh addedjudge: an item that is not listed fails" "$(aj "$(ij_list)" "$aj_floor" flatpak:t.New=new)" "0 records hold flatpak:t.New"
expect_contains "vm-library-check.sh addedjudge: a record without added fails" "$(aj "$(ij_list '{"id":{"type":"s","data":"flatpak:t.New"},"installations":{"type":"aa{sv}","data":[{"id":{"type":"s","data":"flatpak:t.New"}}]}}')" "$aj_floor" flatpak:t.New=new)" "has no added"
expect_contains "vm-library-check.sh addedjudge: no reply fails" "$(aj "" "$aj_floor" flatpak:t.New=new)" "no ListItems reply"
# RUY-1985: vm-library-check.sh romlinkjudge reads ListItems (busctl --json=short): the port and its entry linked both ways.
P=play.test.romlink_library
rl_port() { # <matches json> [name [labels json]]: by default the entry's label when it is a match
    local labels="${3:-}"
    [ -n "$labels" ] || { [ "$1" = "[]" ] && labels='{}' || labels="{\"rom:$S\":\"Test, Rev 1\"}"; }
    printf '{"id":{"type":"s","data":"flatpak:%s"},"source":{"type":"s","data":"flatpak"},"play":{"type":"b","data":true},"play_rom_system":{"type":"s","data":"chip8"},"play_rom_system_name":{"type":"s","data":"CHIP-8"},"play_rom_name":{"type":"s","data":"%s"},"play_rom_size":{"type":"t","data":24},"play_rom_matches":{"type":"as","data":%s},"play_rom_match_labels":{"type":"a{ss}","data":%s},"installations":{"type":"aa{sv}","data":[{"id":{"type":"s","data":"flatpak:%s"},"source":{"type":"s","data":"flatpak"},"available":{"type":"b","data":true},"preferred":{"type":"b","data":true}}]}}' \
        "$P" "${2:-RomLink test ROM}" "$1" "$labels" "$P"
}
rl_entry() { # <ports json> [size]
    printf '{"id":{"type":"s","data":"rom:%s"},"source":{"type":"s","data":"rom"},"rom_system":{"type":"s","data":"chip8"},"rom_size":{"type":"t","data":%s},"rom_ports":{"type":"as","data":%s},"installations":{"type":"aa{sv}","data":[{"id":{"type":"s","data":"rom:%s"},"source":{"type":"s","data":"rom"},"available":{"type":"b","data":true},"preferred":{"type":"b","data":true}}]}}' \
        "$S" "${2:-24}" "$1" "$S"
}
rlj() { printf '%s\n' "$1" | bash "$here/vm-library-check.sh" romlinkjudge "${@:2}" 2>&1; }
linked="$(ij_list "$(rl_port "[\"rom:$S\"]")" "$(rl_entry "[\"flatpak:$P\"]")")"
expect_contains "vm-library-check.sh romlinkjudge linked: both ways passes" "$(rlj "$linked" linked "$P" "$S")" "PASS: romlink_judge linked"
expect_contains "vm-library-check.sh romlinkjudge linked: no match fails" "$(rlj "$(ij_list "$(rl_port '[]')" "$(rl_entry "[\"flatpak:$P\"]")")" linked "$P" "$S")" "matches [], want ['rom:$S']"
expect_contains "vm-library-check.sh romlinkjudge linked: no port back fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]")" "$(rl_entry '[]')")" linked "$P" "$S")" "rom:$S ports []"
expect_contains "vm-library-check.sh romlinkjudge linked: a size of 0 fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]")" "$(rl_entry "[\"flatpak:$P\"]" 0)")" linked "$P" "$S")" "size 0"
expect_contains "vm-library-check.sh romlinkjudge linked: another name fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]" Other)" "$(rl_entry "[\"flatpak:$P\"]")")" linked "$P" "$S")" "names Other"
expect_contains "vm-library-check.sh romlinkjudge linked: no label fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]" "" '{}')" "$(rl_entry "[\"flatpak:$P\"]")")" linked "$P" "$S")" "labels {}, want {'rom:$S': 'Test, Rev 1'}"
expect_contains "vm-library-check.sh romlinkjudge linked: another label fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]" "" "{\"rom:$S\":\"USA\"}")" "$(rl_entry "[\"flatpak:$P\"]")")" linked "$P" "$S")" "labels {'rom:$S': 'USA'}"
expect_contains "vm-library-check.sh romlinkjudge apart: a label left fails" "$(rlj "$(ij_list "$(rl_port '[]' "" "{\"rom:$S\":\"Test, Rev 1\"}")")" apart "$P" "$S")" "want {}"
expect_contains "vm-library-check.sh romlinkjudge linked: no entry fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]")")" linked "$P" "$S")" "0 records hold rom:$S"
expect_contains "vm-library-check.sh romlinkjudge apart: no match and no entry passes" "$(rlj "$(ij_list "$(rl_port '[]')")" apart "$P" "$S")" "PASS: romlink_judge apart"
expect_contains "vm-library-check.sh romlinkjudge apart: a match left fails" "$(rlj "$(ij_list "$(rl_port "[\"rom:$S\"]")")" apart "$P" "$S")" "matches ['rom:$S'], want []"
expect_contains "vm-library-check.sh romlinkjudge apart: the entry still listed fails" "$(rlj "$(ij_list "$(rl_port '[]')" "$(rl_entry '[]')")" apart "$P" "$S")" "rom:$S is still listed"
expect_contains "vm-library-check.sh romlinkjudge: a port without the keys fails" "$(rlj "$(ij_list "$(rj_rec "$S" 1 1)")" apart "$P" "$S")" "0 records hold flatpak:$P"
expect_contains "vm-library-check.sh romlinkjudge: no reply fails" "$(rlj "" linked "$P" "$S")" "no ListItems reply"
#@@ section roms-import uses roms-fake
# RUY-1309: import, the ROM import helper (its socket, staging folder, groups and unit; one job over the
# fixture drive the check makes, the probe's answer faked from that drive's hashes). RUY-1384: then over the
# bus, with the stick Devices1 lists (the folder STICK of the fake media folder; the fake's job and signals).
mkdir -p "$rt/media/ruya-shell/STICK"
out="$(roms import)"
for want in "PASS: ruya-romimport.socket is active" "PASS: $rt/ruya-romimport.sock is 600 ruya-gamedata" \
    "PASS: $rt/romstage is 2770 ruya-gamedata:ruya-romstage" "PASS: ruya-romimport is in ruya-romstage" "PASS: ruya-gamedata is in ruya-romstage" \
    "PASS: the helper unit has User=ruya-romimport" "PASS: the helper unit has CapabilityBoundingSet=" "PASS: the helper unit has PrivateNetwork=yes" \
    "PASS: the helper unit has MemoryMax=536870912" "PASS: the helper unit has RuntimeMaxUSec=1h" "PASS: its syscall filter keeps recvmsg" \
    "PASS: its syscall filter refuses connect" "PASS: the loose file is one entry" "PASS: the cue and its three tracks are one entry" \
    "PASS: the m3u of two discs is one entry, its hash the first disc's" "PASS: the zip's cue set is one entry" "PASS: the symlink is refused" \
    "PASS: the gdi's hash is its largest data track's" "PASS: the pregap cue's hash is its largest data track's" \
    "PASS: the zip's ../ entry is refused" "PASS: the zip inside the zip is not unpacked" "PASS: the cue with a missing track is refused" \
    "PASS: the job is done with seven entries" "PASS: no set member is an entry of its own" "PASS: the 20 members are staged" \
    "PASS: the headered .smc's hash is its dump's" "PASS: the headered .smc is found by its dump's sha1, its header 512" \
    "PASS: root is not the peer" "PASS: nobody cannot reach the socket" "PASS: the helper's journal line has the job's totals" \
    "PASS: the helper's journal names no file that is no problem" "PASS: the helper's journal names the problem link-or-device with its file" \
    "PASS: the helper's journal names the problem member-missing with its file" "PASS: the helper's journal names the problem nested-archive with its file" \
    "PASS: ImportAvailable is true with the stick (stick-1)" \
    "PASS: an Import with no owner is not-allowed" "PASS: an Import of a volume Devices1 does not list is not-found" \
    "PASS: ruya-shell's Import answers ok with a job id" "PASS: the job finished ok in its last phase (add)" "PASS: EntriesChanged carried the seven new ids" \
    "PASS: ruya-platform may not call JobProblems (the shell's)" "PASS: JobProblems (as ruya-shell) names the three problems from the drive's root" \
    "PASS: ListJobs names no file of the drive" "PASS: JobProblems of no job is not-found" "PASS: a second import of the stick adds nothing" \
    "PASS: its JobProblems has the three problems first, then the seven duplicates" "PASS: the zipped disc image is the one game the scan could not check" \
    "PASS: JobChanged carried the owner and the final state" "PASS: ManageList (as ruya-platform) has the nes and the snes file" \
    "PASS: ListEntries (as ruya-platform) lists the nes and the snes file" "PASS: CancelJob by another profile, not an admin, is not-allowed" \
    "PASS: CancelJob of the finished job by its owner is ok" "PASS: the imported entries are deleted again" \
    "PASS: Import of the scan with systems [nes] answers ok and a job id" "PASS: the zipped import's job finished ok in its last phase (add)" \
    "PASS: the zipped cartridge is filed under the chosen nes, and nothing else" "PASS: the zipped cartridge is deleted again" "ALL CHECKS PASSED"; do
    expect_contains "roms import: $want" "$out" "$want"
done
expect_lacks "roms import: no FAIL when all is well" "$out" "FAIL"
expect_lacks "roms import: a stick is there, so no SKIP" "$out" "SKIP"
[ -z "$(ls -A "$rt/media/ruya-shell/STICK")" ] && pass "roms import: the fixture is removed from the stick afterwards" \
    || fail "roms import: the stick keeps $(ls -A "$rt/media/ruya-shell/STICK" | tr '\n' ' ')"
out="$(FAKE_BUG=no_stick roms import)"
expect_contains "roms import: no stick is a SKIP" "$out" "SKIP: Devices1 lists no mounted removable volume"
expect_contains "roms import: no stick still passes the helper's part" "$out" "ALL CHECKS PASSED"
[ ! -d "$rt/work/import-drive" ] && pass "roms import: the fixture drive is removed afterwards" || fail "roms import: the fixture drive is left in $rt/work"
for case in "imp_caps:FAIL: the helper unit lacks CapabilityBoundingSet=" "imp_net:FAIL: the helper unit lacks PrivateNetwork=yes" \
    "imp_af:FAIL: the helper unit lacks RestrictAddressFamilies=: 'RestrictAddressFamilies=~'" \
    "imp_connect:FAIL: its syscall filter allows connect" "imp_norecv:FAIL: its syscall filter lacks recvmsg" \
    "stage_open:FAIL: $rt/romstage is '2775 ruya-gamedata ruya-romstage'"; do
    roms_case import "$case"
done

#@@ section roms-import-files uses roms-fake
# import: each bug of the socket, the groups, the entries the helper makes and its peer.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import has it
for case in "sock_open:FAIL: $rt/ruya-romimport.sock is '666 ruya-gamedata'" \
    "ungrouped:FAIL: ruya-romimport is not in ruya-romstage" "set_split:FAIL: the cue and its three tracks are one entry" \
    "set_split:FAIL: 9 entries, want 7" "gdi_audio:FAIL: the gdi's hash is its largest data track's" \
    "cue_first:FAIL: the pregap cue's hash is its largest data track's" "boot_at_0:FAIL: the pregap cue's hash is its largest data track's" "smc_whole:FAIL: the headered .smc's hash is its dump's" "m3u_primary:FAIL: the m3u of two discs is one entry, its hash the first disc's" \
    "m3u_discs:FAIL: the m3u of two discs is one entry, its hash the first disc's, its disc count 2" \
    "staged_644:FAIL: the staged files:" "peer_ok:FAIL: root is not the peer" "nobody_connects:FAIL: nobody cannot reach the socket"; do
    roms_case import "$case"
done

#@@ section roms-import-bus uses roms-fake
# import: each bug of the helper's journal and of the import over the bus (Devices1's stick, the job).
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import has it
for case in "journal_names:FAIL: the helper's journal names a file that is no problem" \
    "journal_gdi:FAIL: the helper's journal names a file that is no problem" "journal_pregap:FAIL: the helper's journal names a file that is no problem" \
    "down:FAIL: ruya-romimport.socket is not active" \
    "journal_silent:FAIL: the helper's journal names the problem member-missing with its file" \
    "unavailable:FAIL: ImportAvailable is true with the stick" "job_failed:FAIL: the job finished ok in its last phase (add)" \
    "mine_served:FAIL: the job finished ok in its last phase (add)" "counts_lost:FAIL: the job finished ok in its last phase (add)" \
    "dups_problems:FAIL: a second import of the stick adds nothing" "names_listed:FAIL: ListJobs names a file of the drive"; do
    roms_case import "$case"
done

#@@ section roms-import-problems uses roms-fake
# import: each bug of JobProblems and of the scan's unchecked count (RUY-1960).
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import has it
for case in "platform_problems:FAIL: ruya-platform may not call JobProblems" "problems_lost:FAIL: JobProblems (as ruya-shell) names the three problems" \
    "problems_path:FAIL: JobProblems (as ruya-shell) names the three problems" "problems_order:FAIL: its JobProblems has the three problems first" \
    "unchecked_lost:FAIL: the zipped disc image is the one game the scan could not check"; do
    roms_case import "$case"
done

#@@ section roms-import-signals uses roms-fake
# import: each bug of the job's signals, the platform's reads and CancelJob.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import has it
for case in "no_signals:FAIL: EntriesChanged carried 0 new ids" \
    "no_signals:FAIL: JobChanged carried the owner" "few_ids:FAIL: EntriesChanged carried 3 new ids, want 7" \
    "bus_unsigned:FAIL: ManageList (as ruya-platform) has the nes and the snes file" \
    "bus_members:FAIL: ManageList (as ruya-platform) has the nes and the snes file" "nes_unlisted:FAIL: ListEntries (as ruya-platform) lists the nes and the snes file" \
    "bus_header_whole:FAIL: the headered .smc is found by its dump's sha1" "bus_header_zero:FAIL: the headered .smc is found by its dump's sha1" \
    "cancel_any:FAIL: CancelJob by another profile" \
    "zip_not_chosen:FAIL: the zipped cartridge is filed under the chosen nes" \
    "systems_lost:FAIL: the zipped cartridge is filed under the chosen nes" "systems_lost:FAIL: the zipped cartridge is deleted again"; do
    roms_case import "$case"
done
#@@ section roms-scan uses roms-fake
# RUY-1744: scan, the helper's scan of the import's fixture drive (ADR-048 A16 point 2; the probe's answer faked
# from that drive's sizes): its entries and groups, the incomplete set, nothing staged, the journal's totals.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import leaves it
out="$(roms scan)"
for want in "PASS: the loose file is one entry of its system" "PASS: the cue and its three tracks are one entry that needs a system" \
    "PASS: the m3u of two discs is one entry, its disc count 2" "PASS: the zip's cue set is one entry" \
    "PASS: the cue with a missing track is incomplete" "PASS: the symlink is refused" "PASS: the zip's ../ entry is refused" \
    "PASS: the zip inside the zip is not opened" "PASS: the scan ends with its totals" "PASS: four entries" \
    "PASS: the scan sent no entry, progress or done of an import" "PASS: the scan left the staging folder as it was" \
    "PASS: root is not the peer" "PASS: the helper's journal line has the scan's totals" "PASS: the helper's journal names no file that is no problem" \
    "PASS: the helper's journal names the problem unsafe-path with its file" \
    "PASS: the iNES cartridge is the nes game" "PASS: the GBA cartridge is the gba game" \
    "PASS: the Saturn cue set is the saturn game by its track's signature" "PASS: the GameCube disc is the gamecube game by its signature" \
    "PASS: notes.md is no game (md needs the Mega Drive's SEGA, RUY-1903)" "PASS: four entries: no boot file, ISO, document, picture or notes.md" \
    "PASS: nothing on the stick needs a system" "PASS: the scan counts the other 12 files and zip members as not games, no problem" \
    "PASS: the import is done with the four entries, no problem and the scan's 12 not games" "PASS: the import staged the games' 5 files only" \
    "PASS: no boot file, ISO, document or picture is an entry" \
    "PASS: ruya-platform may not call Scan" "PASS: ruya-platform may not call ScanResult" "PASS: ruya-platform may not call CancelScan" \
    "PASS: ruya-shell's Scan answers ok and a scan id (scan-1)" "PASS: the scan ended ok with exact counts" "PASS: its rows: nes, snes, gb, then the cue" \
    "PASS: the m3u is incomplete, named by its stem and its missing disc" "PASS: the scan staged nothing and wrote nothing of the collection" \
    "PASS: the encrypted zip is the one problem, named from the drive's root" \
    "PASS: a second Scan replaces the first" "PASS: Import of the scan with systems [gb] answers ok and a job id" \
    "PASS: its job finished ok in its last phase (add)" "PASS: the index gains exactly the gb entry, nothing of the other groups" \
    "PASS: the import took the scan" "PASS: CancelScan of the held scan is ok" "PASS: a cancelled scan is not-found" \
    "PASS: CancelScan of a dropped scan is not-found" "PASS: the unplug drops the held scan" "PASS: the stick is mounted again" \
    "PASS: Import of the dropped scan is not-found" "PASS: ScanFinished came once for scan-1" "PASS: ScanFinished came once for scan-2" \
    "PASS: ScanFinished came once for scan-3" "PASS: ScanFinished came once for scan-4" "ALL CHECKS PASSED"; do
    expect_contains "roms scan: $want" "$out" "$want"
done
expect_lacks "roms scan: no FAIL when all is well" "$out" "FAIL"
expect_lacks "roms scan: a stick is there, so no SKIP" "$out" "SKIP"
[ ! -d "$rt/work/scan-drive" ] && [ ! -d "$rt/work/boot-drive" ] && pass "roms scan: the fixture drives are removed afterwards" \
    || fail "roms scan: a fixture drive is left in $rt/work"
[ -z "$(ls -A "$rt/media/ruya-shell/STICK")" ] && [ ! -e "$rt/unplugged" ] && [ ! -d "$rt/work/index-backup" ] \
    && pass "roms scan: the stick is empty and mounted again, the real index back" || fail "roms scan: left $(ls -A "$rt/media/ruya-shell/STICK" "$rt/work" | tr '\n' ' ')"
out="$(FAKE_BUG=no_stick roms scan)"
expect_contains "roms scan: no stick is a SKIP of the bus part" "$out" "SKIP: Devices1 lists no mounted removable volume"
expect_contains "roms scan: no stick still checks who may call Scan" "$out" "PASS: ruya-platform may not call Scan"
expect_contains "roms scan: no stick still passes the helper's part" "$out" "ALL CHECKS PASSED"
for case in "scan_group:FAIL: the loose file is one entry of its system" "m3u_discs:FAIL: the m3u of two discs is one entry, its disc count 2" \
    "scan_missing_problem:FAIL: the cue with a missing track is incomplete" "scan_missing_problem:FAIL: the scan ends with its totals"; do
    roms_case scan "$case"; rm -rf "$rt/romstage"
done
# RUY-1871 (ADR-048 A20): the boot-tree stick as the helper did before A20 (its boot files and ISO entries that need a
# system; the import stages them too): each of the check's assertions on it FAILs, one run per bug.
out="$(FAKE_BUG=boot_needs_system roms scan)"
for want in "FAIL: 9 entries, want 4" "FAIL: an entry needs a system" "FAIL: the scan counts the other 12 files and zip members as not games"; do
    expect_contains "roms scan: boot_needs_system: $want" "$out" "$want"
done
expect_contains "roms scan: boot_needs_system ends failed" "$out" "SOME CHECKS FAILED"
out="$(FAKE_BUG=boot_staged roms scan)"
for want in "FAIL: the import is done with the four entries" "FAIL: 10 files staged, want 5" "FAIL: the import made an entry of a file that is no game"; do
    expect_contains "roms scan: boot_staged: $want" "$out" "$want"
done
expect_contains "roms scan: boot_staged ends failed" "$out" "SOME CHECKS FAILED"
rm -rf "$rt/romstage"

#@@ section roms-scan-helper uses roms-fake
# scan: each bug of the helper's scan (its entries and totals, the staging folder, its peer and its journal) and of who
# may call Scan.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import leaves it
for case in "scan_games:FAIL: 5 entries, want 4" "scan_games:FAIL: the helper's journal line has the scan's totals" \
    "scan_staged:FAIL: the staging folder changed" "peer_ok:FAIL: root is not the peer" \
    "journal_names:FAIL: the helper's journal names a file that is no problem" \
    "journal_silent:FAIL: the helper's journal names the problem link-or-device with its file" \
    "platform_scan:FAIL: ruya-platform may not call Scan" "scan_dup_missed:FAIL: the scan ended ok with exact counts"; do
    roms_case scan "$case"; rm -rf "$rt/romstage"
done

#@@ section roms-scan-held uses roms-fake
# scan: each bug of the scan over the bus (its rows, what it writes, the held scan, a cancel and an unplug).
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import leaves it
for case in "scan_order:FAIL: its rows: nes, snes, gb" "scan_path:FAIL: the m3u is incomplete" "scan_staged_bus:FAIL: the scan changed what gamedata writes" \
    "scan_keeps:FAIL: a second Scan replaces the first" "cancel_keeps:FAIL: a cancelled scan is not-found" \
    "unplug_keeps:FAIL: the unplug drops the held scan" "unplug_keeps:FAIL: Import of the dropped scan is not-found"; do
    roms_case scan "$case"; rm -rf "$rt/romstage"
done

#@@ section roms-scan-import uses roms-fake
# scan: each bug of ScanFinished, the Import of a scan and the scan's problems.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import leaves it
for case in "scan_twice:FAIL: ScanFinished came 2 times for 'scan-2'" "import_every:FAIL: the index gains exactly the gb entry" \
    "scan_problem_lost:FAIL: the encrypted zip is the one problem" "scan_problem_path:FAIL: the encrypted zip is the one problem"; do
    roms_case scan "$case"; rm -rf "$rt/romstage"
done
#@@ section roms-zips uses roms-fake
# RUY-1868: zips, the ROM zip profile: a TorrentZip zip and a 7z written onto the stick (none: a folder of the
# work folder), scanned and imported by the helper (the probe's answers faked for that drive), no problem anywhere.
mkdir -p "$rt/media/ruya-shell/STICK"   # the stick, as roms-import leaves it
out="$(roms zips)"
for want in "PASS: the zip is a TorrentZip: its end record's comment" "PASS: the scan lists the TorrentZip's gba game" \
    "PASS: the scan lists the 7z's nes game" "PASS: the scan ends with two files and no problem" "PASS: the import stages the TorrentZip's game" \
    "PASS: the import stages the 7z's game" "PASS: the import is done with two entries and no problem" \
    "PASS: the helper's journal has the scan's totals, no problem" "PASS: and the import's, no problem" "PASS: the helper journalled no problem" \
    "ALL CHECKS PASSED"; do
    expect_contains "roms zips: $want" "$out" "$want"
done
expect_lacks "roms zips: no FAIL when all is well" "$out" "FAIL"
[ ! -e "$rt/media/ruya-shell/STICK/ruya-roms-zips" ] && pass "roms zips: the drive is removed from the stick afterwards" \
    || fail "roms zips: the stick keeps ruya-roms-zips"
out="$(FAKE_BUG=no_stick roms zips)"
expect_contains "roms zips: no stick reads a folder of the work folder" "$out" "no stick in $rt/media/ruya-shell"
expect_contains "roms zips: no stick still passes" "$out" "ALL CHECKS PASSED"
[ ! -d "$rt/work/zips-drive" ] && pass "roms zips: the work folder's drive is removed afterwards" || fail "roms zips: left $rt/work/zips-drive"
for case in "zip_refused:FAIL: the scan lists the TorrentZip's gba game" "zip_refused:FAIL: the scan ends with two files and no problem" \
    "zip_refused:FAIL: the import stages the TorrentZip's game" "zip_refused:FAIL: the helper journalled a problem"; do
    out="$(FAKE_BUG="${case%%:*}" roms zips)"
    expect_contains "roms zips: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms zips: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
# RUY-1899: signature, a disc image filed by its signature: a sparse synthetic xiso written onto the stick (none: a folder
# of the work folder, and the bus part SKIPs), the helper's scan (faked for that drive) lists it as xbox, Scan's row is
# xbox, Import with systems [xbox] files it under xbox/<id>/, and it is deleted again. RUY-1900: with it a synthetic
# PlayStation .bin and PS2 .iso (ADR-048 A19), filed under psx and ps2 the same way.
out="$(roms signature)"
for want in "PASS: the helper's scan files the synthetic xiso as xbox by its signature" \
    "PASS: the helper's scan files the synthetic PlayStation .bin as psx by its iso9660 lookup" \
    "PASS: the helper's scan files the synthetic PS2 .iso as ps2 by its iso9660 lookup" "PASS: the scan ends with three files and no problem" \
    "PASS: ruya-shell's Scan answers ok and a scan id" "PASS: the scan's rows are ps2, psx and xbox, with each disc's bytes" \
    "PASS: Import of the scan with systems [xbox, psx, ps2] answers ok and a job id" "PASS: its job finished ok in its last phase (add)" \
    "PASS: the index gains exactly the three discs, each under its system" "PASS: Signed.iso is in the collection's xbox/<id>/" \
    "PASS: Ps1.bin is in the collection's psx/<id>/" "PASS: Ps2.iso is in the collection's ps2/<id>/" "ALL CHECKS PASSED"; do
    expect_contains "roms signature: $want" "$out" "$want"
done
expect_lacks "roms signature: no FAIL when all is well" "$out" "FAIL"
expect_contains "roms signature: the xiso is 542720 bytes, its root at sector 0x108" "$out" "bytes=542720 names=Signed.iso"
expect_contains "roms signature: the PlayStation .bin is 21 raw sectors (49392 bytes)" "$out" "bytes=49392 names=Ps1.bin"
expect_contains "roms signature: the PS2 .iso is 21 cooked sectors (43008 bytes)" "$out" "bytes=43008 names=Ps2.iso"
[ ! -e "$rt/media/ruya-shell/STICK/ruya-roms-signature" ] && pass "roms signature: the drive is removed from the stick afterwards" \
    || fail "roms signature: the stick keeps ruya-roms-signature"
gone=yes
for e in "xbox/$(printf 'd%.0s' $(seq 1 32))" "psx/$(printf 'c%.0s' $(seq 1 32))" "ps2/$(printf 'b%.0s' $(seq 1 32))"; do
    [ ! -e "$rt/coll/$e" ] || gone="$e"
done
[ "$gone" = yes ] && pass "roms signature: the imported entries are deleted again" \
    || fail "roms signature: the collection keeps $gone"
out="$(FAKE_BUG=no_stick roms signature)"
expect_contains "roms signature: no stick reads a folder of the work folder" "$out" "no stick in $rt/media/ruya-shell"
expect_contains "roms signature: no stick SKIPs the bus part" "$out" "SKIP: the import over the bus needs a mounted removable volume"
expect_contains "roms signature: no stick still passes" "$out" "ALL CHECKS PASSED"
[ ! -d "$rt/work/signature-drive" ] && pass "roms signature: the work folder's drive is removed afterwards" || fail "roms signature: left $rt/work/signature-drive"
for case in "sig_unsigned:FAIL: the helper's scan files the synthetic xiso as xbox" "sig_row:FAIL: the scan's rows are ps2, psx and xbox" \
    "sig_needs_system:FAIL: the index gains exactly the three discs, each under its system" "sig_no_file:FAIL: no $rt/coll/xbox/" \
    "sig_ps_unsigned:FAIL: the helper's scan files the synthetic PlayStation .bin as psx" \
    "sig_ps_unsigned:FAIL: the helper's scan files the synthetic PS2 .iso as ps2" "sig_ps_unsigned:FAIL: the scan ends with three files and no problem" \
    "sig_ps_row:FAIL: the scan's rows are ps2, psx and xbox" \
    "sig_ps2_as_psx:FAIL: the index gains exactly the three discs, each under its system" "sig_ps2_as_psx:FAIL: no $rt/coll/ps2/"; do
    out="$(FAKE_BUG="${case%%:*}" roms signature)"
    rm -rf "$rt/coll/needs-system" "$rt/coll/xbox" "$rt/coll/psx" "$rt/coll/ps2"
    expect_contains "roms signature: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms signature: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
# RUY-1449: access, what the image gives the import: the media folder's ACL, gamedata's search of a stick,
# the staging folder it may write and the helper's group (the probe's answers faked per user and bug).
out="$(roms access)"
for want in "PASS: $rt/media/ruya-shell is 750 root:root" "PASS: $rt/media/ruya-shell has the ACL entry user:ruya-shell:r-x"     "PASS: $rt/media/ruya-shell has the ACL entry user:ruya-gamedata:--x" "PASS: ruya-gamedata.service has ReadWritePaths=/var/lib/ruyaos/romstage"     "PASS: the helper unit has Group=ruya-romstage" "PASS: the helper unit has no SupplementaryGroups" "PASS: ruya-shell lists $rt/media/ruya-shell"     "PASS: ruya-gamedata cannot list $rt/media/ruya-shell" "PASS: ruya-gamedata opens the stick's mount_point by path"     "PASS: ruya-gamedata makes a job folder" "PASS: a file written as the helper" "PASS: ruya-gamedata reads the staged file"     "PASS: and removes the job folder" "ALL CHECKS PASSED"; do
    expect_contains "roms access: $want" "$out" "$want"
done
expect_lacks "roms access: no FAIL when all is well" "$out" "FAIL"
[ ! -e "$rt/gdrun/vm-roms-probe.py" ] && [ ! -e "$rt/work/access-stick.img" ] && pass "roms access: the probe copy and the stick image are removed afterwards" || fail "roms access: left files in $rt/gdrun or $rt/work"
for case in "media_open:FAIL: $rt/media/ruya-shell is '755 root root'" "acl_gd_missing:FAIL: $rt/media/ruya-shell lacks the ACL entry user:ruya-gamedata:--x"     "acl_gd_list:FAIL: $rt/media/ruya-shell lacks the ACL entry user:ruya-gamedata:--x" "acl_gd_list:FAIL: ruya-gamedata cannot list"     "acl_gd_missing:FAIL: ruya-gamedata opens the stick's mount_point by path" "rw_missing:FAIL: ruya-gamedata.service:"     "rw_missing:FAIL: ruya-gamedata makes a job folder" "job_setgid:FAIL: ruya-gamedata makes a job folder"     "helper_group:FAIL: the helper unit:" "helper_supp:FAIL: the helper unit has SupplementaryGroups"     "helper_group:FAIL: a file written as the helper" "helper_group:FAIL: ruya-gamedata reads the staged file"; do
    out="$(FAKE_BUG="${case%%:*}" roms access)"
    expect_contains "roms access: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms access: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
# RUY-1399: manage, the ROM Manager's members: who may call which, then SetSystem, FixMatch and Delete on a planted
# collection (the fake GameData1 moves and removes the planted folders and rewrites the index as the service does).
#@@ section roms-ntfs uses roms-fake
# RUY-2203: ntfs, an NTFS drive as udisks mounts it (ntfs-3g, fuseblk): a scsi_debug disk with a clean volume, then one
# whose dirty flag the check really sets (in both copies of MFT record 3), each scanned and imported from.
out="$(roms ntfs)"
for kind in clean dirty; do
    for want in "PASS: the $kind NTFS volume is mounted at" "PASS: the $kind volume is on the check's own disk" "PASS: the $kind volume is a fuseblk mount" \
        "PASS: ruya-shell's Scan of the $kind volume answers ok" "PASS: the scan of the $kind volume lists its game" \
        "PASS: the import from the $kind volume finished ok" "PASS: the $kind volume's game is in the index under nes"; do
        expect_contains "roms ntfs: $want" "$out" "$want"
    done
done
expect_contains "roms ntfs: ends passed" "$out" "ALL CHECKS PASSED"
expect_lacks "roms ntfs: no FAIL when all is well" "$out" "FAIL"
[ "$(uniq "$rt/ntfs-seen" | tr '\n' ' ')" = "clean dirty " ] && pass "roms ntfs: the first volume is clean, the second has the dirty flag in both records" \
    || fail "roms ntfs: the volumes were '$(uniq "$rt/ntfs-seen" | tr '\n' ' ')'"
[ "$(tail -1 "$rt/modprobe-log")" = "-r scsi_debug" ] && [ ! -e "$rt/ntfs-disk" ] && [ ! -e "$rt/work/ntfs.img" ] \
    && pass "roms ntfs: the disk and its image are gone afterwards" || fail "roms ntfs: left the disk or its image"
out="$(FAKE_BUG=ntfs_busy roms ntfs)"
expect_contains "roms ntfs: a module in use at first goes a moment later, and the dirty half runs" "$out" "PASS: the dirty volume's game is in the index under nes"
expect_contains "roms ntfs: a module in use at first is no failure" "$out" "ALL CHECKS PASSED"
expect_lacks "roms ntfs: the first tries are not shown" "$out" "in use"
[ "$(grep -c '^-r' "$rt/modprobe-log")" = 4 ] && pass "roms ntfs: the module was tried again until it went" || fail "roms ntfs: modprobe -r ran $(grep -c '^-r' "$rt/modprobe-log") times, want 4"
# Who keeps the module: one process with the disk open.
mkdir -p "$rt/proc/4242/fd"; echo mount.ntfs-3g > "$rt/proc/4242/comm"; ln -sfn "$rt/ntfs-disk" "$rt/proc/4242/fd/3"
for case in "ntfs_refused:FAIL: ruya-shell's Scan of the clean volume" "ntfs_kernel:FAIL: the clean volume is a fuseblk mount" \
    "ntfs_other_disk:FAIL: the volume labelled RUYANTFS at" \
    "ntfs_dirty_unmounted:FAIL: Devices1 does not list the dirty NTFS volume mounted" "ntfs_empty:FAIL: the scan of the clean volume lists its game" \
    "job_failed:FAIL: the import from the clean volume finished ok" "ntfs_no_module:FAIL: scsi_debug made no disk" \
    "ntfs_no_module:FAIL: the dirty volume was not tried" "ntfs_stuck:FAIL: the dirty volume was not tried" \
    "ntfs_stuck:FAIL: scsi_debug stays loaded (withheld: Module scsi_debug is in use.); $rt/ntfs-disk: mount.ntfs-3g (4242) has it open"; do
    roms_case ntfs "$case"
done
rm -rf "$rt/proc/4242"
# The player's own drive with that label: not one file written to it (its folder is the fake's until the disk goes).
expect_lacks "roms ntfs: another drive with the label is never scanned or written to" "$(FAKE_BUG=ntfs_other_disk roms ntfs)" "Scan of the"
rm -rf "$rt/ntfs-disk" "$rt/media/ruya-shell/NTFS"

#@@ section roms-room uses roms-fake
# RUY-2204: room, a big game's import measured while the mover files it.
out="$(roms room)"
for want in "PASS: the scan's row says the room its import needs" "PASS: the import of the big game finished ok" \
    "PASS: while the game was filed /var used 1024 MiB more: one copy" \
    "PASS: a writer that held the staged game open changed nothing in the filed one" "ALL CHECKS PASSED"; do
    expect_contains "roms room: $want" "$out" "$want"
done
expect_lacks "roms room: no FAIL when all is well" "$out" "FAIL"
[ ! -e "$rt/ntfs-disk" ] && [ ! -e "$rt/work/room-peak" ] && pass "roms room: the disk and the measure are gone afterwards" || fail "roms room: left the disk or its measure"
for case in "room_two_copies:FAIL: while the game was filed /var used 2048 MiB more, want at most 1408: a second copy" \
    "room_unseen:FAIL: the mover was never seen filing the game" "room_no_key:FAIL: the scan's row says the room its import needs" \
    "room_linked:FAIL: what a writer put into the staged game is in the filed one" \
    "room_no_writer:FAIL: nobody wrote into the staged game while it was filed" \
    "room_full:FAIL: less than 3840 MiB free" "job_failed:FAIL: the import of the big game finished ok"; do
    roms_case room "$case"
done
# A check stopped halfway (no stop file, its process gone) leaves no writer behind.
eval "$(sed -n "/^room_writer='/,/^'/p" "$here/vm-roms-check.sh")"
sh -c : & gone=$!; wait "$gone"
timeout 20 "$realpy" -I -c "$room_writer" "$rt/no-stage" "$rt/no-coll" Big.nes 1 "$rt/no-stop" m "$gone"; code=$?
[ "$code" = 0 ] && pass "roms room: the writer ends with its check" || fail "roms room: the writer outlived its check (exit $code)"
rm -rf "$rt/ntfs-disk" "$rt/media/ruya-shell/NTFS" "$rt/romstage/room-job" "$rt"/coll/nes/{,.}88888888888888888888888888888888

#@@ section roms-progress uses roms-fake
# RUY-1877: progress, a large game from a slowed drive, judged by the job's signals.
mkdir -p "$rt/scsi_debug"; rm -f "$rt/scsi_debug/ndelay" "$rt/drop_caches"
out="$(roms progress)"
for want in "PASS: the scan lists the game with its size" "PASS: the drive is slowed" "PASS: the slow import finished ok" \
    "PASS: its bytes rose 3 times before they were all there" "PASS: they never fell back" "PASS: the total was the game's size" \
    "PASS: the percent is the share of the bytes" "PASS: a rate and a time left were told" "ALL CHECKS PASSED"; do
    expect_contains "roms progress: $want" "$out" "$want"
done
expect_lacks "roms progress: no FAIL when all is well" "$out" "FAIL"
[ "$(cat "$rt/drop_caches" 2>/dev/null)" = 3 ] && pass "roms progress: the page cache was dropped, so the drive is read" || fail "roms progress: the page cache was not dropped"
[ ! -e "$rt/ntfs-disk" ] && [ ! -e "$rt/work/progress-signals" ] && pass "roms progress: the disk and the log are gone afterwards" || fail "roms progress: left the disk or its log"
if grep -q 'Slow.nes' "$rt/state/index.json"; then fail "roms progress: the game is still in the index"; else pass "roms progress: the game is deleted again"; fi
for case in "progress_whole:FAIL: its bytes rose 0 times before they were all there, want more than two" \
    "progress_back:FAIL: they fell back" "progress_grows:FAIL: the total was not the game's size" \
    "progress_zero:FAIL: the percent is not the share of the bytes" "progress_no_rate:FAIL: no signal had a rate and a time left" \
    "job_failed:FAIL: the slow import finished ok" "progress_full:FAIL: less than 1024 MiB free"; do
    roms_case progress "$case"
done
rm -rf "$rt/ntfs-disk" "$rt/media/ruya-shell/NTFS" "$rt/scsi_debug" "$rt/drop_caches"

#@@ section roms-manage uses roms-fake
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
out="$(roms manage)"
for want in "PASS: ruya-platform may not call CountEntries" "PASS: ruya-platform may not call EntriesOn" "PASS: ruya-platform may not call Delete" \
    "PASS: ruya-platform may not call Move" "PASS: ruya-platform may not call AddLocation" "PASS: ruya-platform may not call RemoveLocation" \
    "PASS: ruya-platform may not call Import" "PASS: ruya-shell may call Delete" "PASS: ruya-shell reaches Move" "PASS: ruya-shell reaches AddLocation" "PASS: ruya-shell reaches RemoveLocation" \
    "PASS: ruya-platform may call ManageList" "PASS: ruya-platform may call ManageSystems" "PASS: ruya-platform may call Candidates" \
    "PASS: ruya-platform may call GetSettings" "PASS: ruya-platform may call SetSetting" "PASS: ruya-platform may call ListLocations" \
    "PASS: ListLocations counts the one game" "PASS: and the two entries that need a system apart" \
    "PASS: ruya-platform may call FixMatch" "PASS: ruya-platform may call SetSystem" "PASS: SetSystem files the set under nes and keeps the two others, in order" \
    "PASS: an id no entry has is kept as not-found" "PASS: the copy is kept as a duplicate" "PASS: and its twin is the file nes has" \
    "PASS: the copy's folder stayed in needs-system/" "PASS: the set's folder moved whole to nes/" \
    "PASS: FixMatch retitles the file" "PASS: the index files the set under nes and holds the new title" "PASS: Delete answers the three ids" \
    "PASS: their folders are gone" "PASS: the index no longer names them" "ALL CHECKS PASSED"; do
    expect_contains "roms manage: $want" "$out" "$want"
done
expect_lacks "roms manage: no FAIL when all is well" "$out" "FAIL"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/nes" ] && [ ! -d "$rt/coll/needs-system" ] && [ ! -d "$rt/work/index-backup" ] \
    && pass "roms manage: the planted entries are gone and the real index is back" || fail "roms manage: left '$(cat "$rt/state/index.json")', $(ls "$rt/coll" 2>&1 | tr '\n' ' ')"
for case in "platform_delete:FAIL: ruya-platform may not call Delete" "shell_denied:FAIL: ruya-shell may call Delete" \
    "platform_import:FAIL: ruya-platform may not call Import" \
    "platform_reads_denied:FAIL: ruya-platform may call ManageList" "set_stays:FAIL: the set's folder did not move whole" \
    "kept_order:FAIL: SetSystem files the set under nes and keeps the two others, in order" "copy_filed:FAIL: the copy is kept as a duplicate" \
    "delete_keeps:FAIL: a deleted entry's folder is left" "locations_all:FAIL: ListLocations counts the one game"; do
    out="$(FAKE_BUG="${case%%:*}" roms manage)"
    expect_contains "roms manage: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms manage: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
rm -f "$rt/state/index.json"

# RUY-1796: art, the box art folder (ADR-048 A14): its modes, a file written into it, who opens it, the records'
# token, OpenArt's answers and DeleteArtwork (the fake GameData1 reads and empties the real check's art folder).
#@@ section roms-art uses roms-fake
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
out="$(roms art)"
for want in "PASS: $rt/romart is 2750 ruya-gamedata:ruya-shell" "PASS: an art file is 640 ruya-gamedata:ruya-shell" \
    "PASS: ruya-shell opens the art file" "PASS: a profile uid cannot open it (EACCES)" "PASS: ListEntries carries the planted file's token as art" \
    "PASS: ListEntries carries the snap's token as art_snap" "PASS: and the title picture's as art_title" "PASS: ManageList carries the cover's token too" \
    "PASS: and names no picture behind" "PASS: and as art_snap" \
    "PASS: and \"\" for the entry without art" "PASS: OpenArt of a batch with one entry with art: ok, one record and one fd" \
    "PASS: it is that entry's: its id, its token and an O_RDONLY fd of the file" "PASS: root cannot reopen it for writing: EROFS" \
    "PASS: OpenArt of an entry without a cover (it has a title picture) and an id no entry has: ok and nothing" \
    "PASS: OpenArt with an id that is not one beside a good one: invalid-argument and no fd" "PASS: OpenArt of no id: invalid-argument and no fd" "PASS: ruya-gamedata.service is still active after those answers" \
    "PASS: ruya-platform may call OpenArt" "PASS: a profile uid may not call OpenArt" \
    "PASS: a profile uid may not call DeleteArtwork" "PASS: ruya-platform may call DeleteArtwork" "PASS: DeleteArtwork emptied $rt/romart" \
    "PASS: ListEntries then carries \"\" as art" "ALL CHECKS PASSED"; do
    expect_contains "roms art: $want" "$out" "$want"
done
expect_lacks "roms art: no FAIL when all is well" "$out" "FAIL"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -d "$rt/coll/nes" ] && [ -z "$(ls -A "$rt/romart")" ] && [ ! -d "$rt/work/index-backup" ] \
    && pass "roms art: the planted entries and the art file are gone and the real index is back" || fail "roms art: left '$(cat "$rt/state/index.json")', $(ls "$rt/coll" "$rt/romart" 2>&1 | tr '\n' ' ')"
# RUY-1824: artwork is off while the mode empties the art folder (the fake fetches again when it is on) and as it was
# after every end, also a TERM.
expect_contains "roms art: artwork is off for the mode" "$out" "PASS: SetSetting turns artwork off"
[ "$(cat "$rt/artwork")" = true ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "roms art: artwork on is put back" || fail "roms art: artwork is '$(cat "$rt/artwork")'"
FAKE_ARTWORK=false roms art >/dev/null
[ "$(cat "$rt/artwork")" = false ] && pass "roms art: artwork off stays off" || fail "roms art: artwork was off, is '$(cat "$rt/artwork")'"
{ FAKE_BUG=art_term roms art; } >/dev/null 2>&1
[ "$(cat "$rt/artwork")" = true ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "roms art: a TERM still puts the artwork setting back" || fail "roms art: after a TERM artwork is '$(cat "$rt/artwork")'"
out="$(FAKE_BUG=set_stuck roms art)"
expect_contains "roms art: a restore the service refuses FAILs" "$out" "FAIL: the artwork setting was not put back: it was true"
expect_contains "roms art: set_stuck ends failed" "$out" "SOME CHECKS FAILED"
rm -f "$tmp/ruya-artwork-was"
# `clean` puts back what a killed run kept, also with nothing planted.
echo false > "$tmp/ruya-artwork-was"
roms clean >/dev/null
[ "$(cat "$rt/artwork")" = false ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "roms clean: puts a kept artwork setting back" || fail "roms clean: artwork is '$(cat "$rt/artwork")'"
# A run of this script under a check that holds the setting (vm-platform-check.sh manage) leaves it to that check.
echo false > "$tmp/ruya-artwork-was"
artwork_held_by=1 roms clean >/dev/null
[ "$(cat "$rt/artwork")" = true ] && [ -f "$tmp/ruya-artwork-was" ] && pass "roms clean: leaves a setting its caller holds" || fail "roms clean under a holder: artwork is '$(cat "$rt/artwork")'"
rm -f "$tmp/ruya-artwork-was"
out="$(FAKE_BUG=settings_silent roms art)"
expect_contains "roms art: an unreadable setting FAILs" "$out" "FAIL: cannot read the artwork setting"
[ "$(cat "$rt/artwork")" = true ] && pass "roms art: and is left alone" || fail "roms art: artwork is '$(cat "$rt/artwork")'"
for case in "art_open:FAIL: $rt/romart is '2755 ruya-gamedata ruya-shell'" "art_group:FAIL: the art file is '640 ruya-gamedata ruya-gamedata'" \
    "art_profile_reads:FAIL: a profile uid cannot open it" "art_token_missing:FAIL: ListEntries carries the planted file's token as art" \
    "art_rdwr:FAIL: it is that entry's: its id, its token" "art_old_token:FAIL: it is that entry's: its id, its token" \
    "art_twice:FAIL: OpenArt of a batch with one entry with art" "art_writable:FAIL: root cannot reopen it for writing" \
    "art_platform_denied:FAIL: ruya-platform may call OpenArt" "art_platform_denied:FAIL: ruya-platform may call DeleteArtwork" \
    "art_profile_calls:FAIL: a profile uid may not call OpenArt" "art_profile_calls:FAIL: a profile uid may not call DeleteArtwork" \
    "art_delete_keeps:FAIL: DeleteArtwork left in $rt/romart" \
    "art_pipe_on_empty:FAIL: OpenArt of an entry without a cover (it has a title picture) and an id no entry has: ok and nothing" \
    "art_pipe_on_empty:FAIL: OpenArt with an id that is not one beside a good one: invalid-argument and no fd" \
    "art_file_on_empty:FAIL: OpenArt of no id: invalid-argument and no fd" "art_cut:FAIL: ruya-gamedata.service is still active after those answers" \
    "art_ah_reply:FAIL: ruya-platform may call OpenArt" "art_behind_missing:FAIL: ListEntries carries the snap's token as art_snap" \
    "art_behind_missing:FAIL: and the title picture's as art_title" "art_managed:FAIL: ManageList names a picture behind"; do
    out="$(FAKE_BUG="${case%%:*}" roms art)"
    expect_contains "roms art: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms art: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
rm -f "$rt/state/index.json"

#@@ section roms-ident uses roms-fake
# RUY-1418: vm-roms-check.sh ident against the fake: artwork off fetches nothing, on keeps the helper's table, a known
# sha1 is matched at the next start (the fake reads the real check's planted index), the table and setting put back.
printf '{"version": 1, "entries": []}' > "$rt/state/index.json"
out="$(roms ident)"
for want in "PASS: the service keeps PrivateNetwork=yes" "PASS: the service keeps RestrictAddressFamilies=AF_UNIX" \
    "PASS: SetSetting turns artwork off" "PASS: artwork off: no table of nes is fetched" "PASS: artwork off: the service says it fetches nothing" \
    "PASS: artwork off: the helper is not asked" "PASS: SetSetting turns artwork on" "PASS: $rt/state/dat-nes.table is 600 ruya-gamedata" \
    "PASS: the service kept the table the helper sent" "PASS: an unknown sha1 stays unidentified" \
    "PASS: a known sha1 identifies: its match and title are the row's" "PASS: the service says it identified it" \
    "PASS: the identified entry keeps its copier header" \
    "PASS: a kept table is not fetched again" "ALL CHECKS PASSED"; do
    expect_contains "roms ident: $want" "$out" "$want"
done
expect_lacks "roms ident: no FAIL when all is well" "$out" "FAIL"
[ "$(cat "$rt/state/index.json")" = '{"version": 1, "entries": []}' ] && [ ! -e "$rt/state/dat-nes.table" ] && [ ! -d "$rt/work/ident-backup" ] \
    && pass "roms ident: the planted entries and the fetched table are gone" || fail "roms ident: left '$(cat "$rt/state/index.json")', $(ls "$rt/state" 2>&1 | tr '\n' ' ')"
# RUY-1824: the mode turns artwork on last; a console that had it off has it off again.
FAKE_ARTWORK=false roms ident >/dev/null
[ "$(cat "$rt/artwork")" = false ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "roms ident: artwork off is put back" || fail "roms ident: artwork was off, is '$(cat "$rt/artwork")'"
for case in "ident_net:FAIL: the service lacks PrivateNetwork=yes" "ident_af:FAIL: the service lacks RestrictAddressFamilies=AF_UNIX" \
    "ident_fetch_off:FAIL: artwork off: a table of nes was fetched" "ident_asked:FAIL: artwork off: the helper was asked" \
    "ident_nofetch:FAIL: the service kept the table the helper sent" "table_open:FAIL: $rt/state/dat-nes.table is '644 ruya-gamedata'" \
    "ident_nomatch:FAIL: a known sha1 identifies" "ident_header:FAIL: the identified entry keeps its copier header"; do
    out="$(FAKE_BUG="${case%%:*}" roms ident)"
    expect_contains "roms ident: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms ident: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
rm -f "$rt/state/index.json" "$rt/state/dat-nes.table"

# RUY-1154: vm-platform-check.sh perms (ADR-048 A3, A10): the families as the shell, a ROM key set, listed,
# cleared and gone, bios.psx refused, roms.manage by role and as root, GrantLaunch root only, A's launch
# record (RUY-1455) sent, bound to A's instance, never swapped nor bound from another instance's scope, and
# dropped at the end of its run; each can FAIL. One fake over busctl
# (Platform1 Manage with a state file, Profiles1, Session1), getent, runuser, flatpak, ldd, systemctl and
# journalctl; FAKE_BUG breaks one fact, FAKE_ROLE is the signed-in profile's role.
#@@ section romfetch
# RUY-1423: vm-romfetch-check.sh unit and fetch (ADR-048 A14) against fakes: the socket's mode, the helper's
# user and groups, the unit as systemd reads it (network on, its address families, the IPAddressDeny prefixes,
# its limits, the host allow-list), and the replies the probe prints for each request and caller. One fake over
# systemctl, stat, id, journalctl, systemd-analyze and the probe's romfetch role; FAKE_BUG breaks one fact.
echo "== vm-romfetch-check.sh unit and fetch: ruya-romfetch@ (RUY-1423) =="
rf="$tmp/romfetch"; mkdir -p "$rf/bin" "$rf/work"
cat > "$rf/fake.py" <<'PYEOF'
import os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
who = os.environ.get("FAKE_AS", "root")
# art (RUY-1797): ruya-gamedata as files. Its artwork setting is a file in its state folder; a restart does what the
# service's start does (the nes table fetched for an unknown entry, the cover of the entry of the table's row stored)
# and writes the journals (the helper's grows, ruya-gamedata's is what --since would show).
import json, shutil, struct
gd, art = os.environ.get("ROMFETCH_GD_STATE", ""), os.environ.get("ROMFETCH_ART", "")
SMB = "ea343f4e445a9050d4b4fbac2c77d0693b1d0922"
def artwork():
    try:
        return open(os.path.join(gd, "fake-artwork")).read().strip() != "false"
    except OSError:
        return True
def mark(name):
    open(os.path.join(gd, name), "w").close()
def marked(name):
    return os.path.exists(os.path.join(gd, name))
def flush():
    # A running service writes the index it loaded at its start when it stops (RUY-1824: a plant made beside a running
    # service is replaced).
    if not marked("fake-stopped"):
        shutil.copyfile(os.path.join(gd, "fake-loaded"), os.path.join(gd, "index.json"))
def art_of(eid):
    return sorted(n for n in os.listdir(art) if n.startswith(eid + "-")) if os.path.isdir(art) else []
def restart():
    flush()
    if marked("fake-stopped"):
        os.remove(os.path.join(gd, "fake-stopped"))
    if os.path.exists(os.path.join(gd, "index.json")):
        shutil.copyfile(os.path.join(gd, "index.json"), os.path.join(gd, "fake-loaded"))
    fetch("w")
def fetch(gamedata_journal):
    # What the service asks for at its start, and again when the network is back (offline, RUY-2196).
    table, rlines, glines = os.path.join(gd, "dat-nes.table"), [], []
    try:
        entries = json.load(open(os.path.join(gd, "index.json")))["entries"]
    except (OSError, ValueError):
        entries = []
    if artwork() and entries and not os.path.exists(table):
        title = b"Super Mario Bros. 3 (USA)" if "no_row" in bugs else b"Super Mario Bros. (World)"
        row = SMB.encode() + b"\0" + b"\0" * 4 + struct.pack("<H", len(title)) + title + b"\0\0\0\0"
        open(table, "wb").write(b"RFTB\x01" + struct.pack("<I", 1) + row)
        rlines.append("ruya-romfetch: dat nes: table of 1 rows (0 duplicates, 0 invalid dropped), 80 bytes")
    for e in entries:
        if "no_art" in bugs or e["members"][0]["sha1"] != SMB or art_of(e["id"]) or not os.path.exists(table):
            continue
        if not artwork() and "off_fetch" not in bugs:
            continue
        if marked("fake-offline"):
            glines.append("ruya-gamedata: art: %s: cover: the helper refused: %s" % (e["id"], "not-found; not asked again" if "offline_miss" in bugs else "unreachable; asked again later"))
            if "offline_miss" in bugs:
                open(os.path.join(gd, "missed-art"), "w").write("format 2\nnes %s boxart\n" % SMB)
            continue
        body = b"\x89PNG\r\n\x1a\n0000" if "not_webp" in bugs else b"RIFF\x0c\x00\x00\x00WEBPVP8L0000"
        open(os.path.join(art, e["id"] + "-cover-c0ffee01.webp"), "wb").write(body)
        # RUY-1952: then the snap ("no_snap": none; "both_behind": a title picture beside it).
        for role in ([] if "no_snap" in bugs else ["snap"]) + (["title"] if "both_behind" in bugs else []):
            open(os.path.join(art, "%s-%s-c0ffee03.webp" % (e["id"], role)), "wb").write(body)
            glines.append("ruya-gamedata: art: %s: %s: stored, %d bytes" % (e["id"], role, len(body)))
            # "snap_boxart": the box art asked again as the snap.
            rlines.append("ruya-romfetch: art nes %s: webp of %d bytes, vetted in 9 ms" % ("boxart" if "snap_boxart" in bugs else role, len(body)))
        rlines.append("ruya-romfetch: art nes boxart: webp of %d bytes, vetted in 9 ms" % len(body))
        glines.append("ruya-gamedata: art: %s: cover: stored, %d bytes" % (e["id"], len(body)))
        if "gd_title" in bugs:
            glines.append("ruya-gamedata: art: Super Mario Bros. (World)")
    # The helper's journal only grows (the check counts its art lines before and after a restart); ruya-gamedata's is
    # what --since would show.
    for name, lines, mode in (("fake-journal-romfetch", rlines, "a"), ("fake-journal-gamedata", glines, gamedata_journal)):
        open(os.path.join(gd, name), mode).write("".join(l + "\n" for l in lines))
if tool == "busctl":
    if args[-3:] == ["ListItems", "s", ""]:
        # RUY-1799: Library1 as ruya-shell sees it (busctl --json=short): each index entry one ROM item, its `art` the
        # files of the art folder by role ("no_cover": a library that does not list the cover).
        recs = []
        try:
            entries = json.load(open(os.path.join(gd, "index.json")))["entries"]
        except (OSError, ValueError):
            entries = []
        for e in entries:
            cover = {n.split("-")[1]: art + "/" + n for n in art_of(e["id"])}
            if "no_cover" in bugs:
                cover.pop("cover", None)
            recs.append({"id": {"type": "s", "data": "rom:" + e["id"]}, "art": {"type": "a{ss}", "data": cover}})
        print(json.dumps({"type": "saa{sv}", "data": ["ok", recs]}))
        sys.exit(0)
    member = args[5]
    if member == "ListSystems":
        print('sa(sss) "ok" 0')
    elif member == "GetSettings":
        print("Call failed: no answer" if "settings_silent" in bugs else 'sa{sv} "ok" 1 "artwork" b %s' % ("true" if artwork() else "false"))
    elif member == "SetSetting":
        if "set_stuck" in bugs and args[-1] == "true":
            print('s "failed"')
        else:
            open(os.path.join(gd, "fake-artwork"), "w").write(args[-1])
            print('s "ok"')
    elif member == "DeleteArtwork":
        for n in os.listdir(art):
            os.remove(os.path.join(art, n))
        print('s "ok"')
    elif member == "ListEntries":
        eid = args[11]
        token = art_of(eid)[0][len(eid) + len("-cover-"):-5] if art_of(eid) else ""
        print('saa{sv} "ok" 1 1 "art" s "%s"' % token)
    sys.exit(0)
if tool == "nmcli":
    # offline (RUY-2196): networking off and on; back on, ruya-gamedata hears Connected and asks again.
    if args == ["networking"]:
        print("disabled" if marked("fake-offline") else "enabled")
    elif args == ["networking", "off"] and "stays_on" not in bugs:
        mark("fake-offline")
        # NetworkManager remembers it for its next start.
        open(os.environ["ROMFETCH_NM_STATE"], "w").write("[main]\n%sWirelessEnabled=true\n" % ("" if "nm_other" in bugs else "NetworkingEnabled=false\n"))
    elif args == ["networking", "on"] and marked("fake-offline"):
        os.remove(os.path.join(gd, "fake-offline"))
        shutil.copyfile(os.environ["ROMFETCH_NM_STATE"], os.path.join(gd, "fake-nm-was"))
        if "gd_dies" in bugs:
            mark("fake-died")
        if "no_signal" not in bugs:
            fetch("a")
    sys.exit(0)
if tool == "systemd-run":
    # The detached run, here and now; what it is started with is kept.
    at = args.index("--")
    open(os.path.join(gd, "fake-run"), "w").write("\n".join(args[:at]))
    import subprocess
    if "run_dies" not in bugs:
        subprocess.run(args[at + 1:])
    sys.exit(0)
if tool == "systemctl":
    if args[:2] == ["is-active", "-q"]:
        sys.exit(0 if "runs_already" in bugs else 3)
    if args == ["show", "ruya-gamedata.service", "-p", "MainPID"]:
        print("MainPID=%d" % (4243 if marked("fake-died") else 4242))
        sys.exit(0)
    if args[0] == "restart":
        restart()
    elif args == ["stop", "ruya-gamedata.service"]:
        flush()
        mark("fake-stopped")
    elif args == ["stop", "ruya-romfetch@*"]:
        mark("fake-helpers-stopped")
    elif args[0] == "is-active":
        print("inactive" if "down" in bugs else "active")
    elif args[0] == "list-units":
        # gd_busy: an identified collection; ruya-gamedata runs a helper for a cover while artwork is on, and the one it
        # ran before lives until it is stopped.
        if "left" in bugs or "gd_busy" in bugs and (artwork() or not marked("fake-helpers-stopped")):
            print("ruya-romfetch@3-1-2.service loaded active running RuyaOS ROM fetch helper")
    elif args[0] == "show":
        deny = "127.0.0.0/8 ::1/128 169.254.0.0/16 224.0.0.0/4 ff00::/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 fc00::/7 0.0.0.0/8 100.64.0.0/10 192.0.0.0/24 198.18.0.0/15 240.0.0.0/4 fe80::/10 2002::/16"
        if "lan_open" in bugs:
            deny = deny.replace(" 192.168.0.0/16", "")
        host = "evil.example" if "other_host" in bugs else "raw.githubusercontent.com"
        props = {"User": "ruya-romfetch", "CapabilityBoundingSet": "cap_net_raw" if "caps" in bugs else "", "AmbientCapabilities": "",
                 "NoNewPrivileges": "yes", "PrivateNetwork": "no",
                 "RestrictAddressFamilies": "AF_UNIX AF_INET AF_INET6 AF_NETLINK" if "netlink" in bugs else "AF_INET6 AF_UNIX AF_INET",
                 "IPAddressDeny": deny, "MemoryMax": "536870912", "RuntimeMaxUSec": "3min", "TasksMax": "4",
                 "InaccessiblePaths": "/run/dbus -/run/media -/media -/mnt" if "sees_collection" in bugs else "/run/dbus /var/lib/ruyaos -/run/media -/media -/mnt",
                 "ExecStart": "{ path=/usr/libexec/ruya-romfetch ; argv[]=/usr/libexec/ruya-romfetch %s ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }" % host}
        for k, v in props.items():
            print("%s=%s" % (k, v))
    sys.exit(0)
if tool == "stat":
    if args[-1].endswith(".webp"):
        print("644 ruya-gamedata ruya-shell" if "art_mode" in bugs else "640 ruya-gamedata ruya-shell")
    else:
        print("666 ruya-gamedata" if "sock_open" in bugs else "600 ruya-gamedata")
    sys.exit(0)
if tool == "id":
    print("ruya-romfetch ruya-romstage" if "grouped" in bugs else "ruya-romfetch")
    sys.exit(0)
if tool == "journalctl":
    # After a restart of ruya-gamedata (the art mode) each unit's journal is what that restart wrote.
    unit = "gamedata" if "ruya-gamedata.service" in args else "romfetch"
    written = os.path.join(gd, "fake-journal-" + unit)
    if os.path.exists(written):
        for n, line in enumerate(open(written)):
            # -o short names the process: one for a whole session (two_helpers: one per request).
            pid = 700 + (n if "two_helpers" in bugs else 0)
            sys.stdout.write(("Dec 23 10:00:00 ruyaos ruya-romfetch[%d]: " % pid if "short" in args else "") + line)
        sys.exit(0)
    print("ruya-romfetch: dat nes: table of 13296 rows (0 duplicates, 2 invalid dropped), 1195889 bytes")
    print("ruya-romfetch: art nes boxart: webp of 51234 bytes, vetted in 9 ms")
    print("ruya-romfetch: art nes boxart: refused: not-found (not found)")
    print("ruya-romfetch: refused: unknown-system")
    print("ruya-romfetch: refused: not-the-peer")
    if "journal_title" in bugs:
        print("ruya-romfetch: fetched Super Mario Bros. (World)")
    sys.exit(0)
if tool == "systemd-analyze":
    print("-> Overall exposure level for ruya-romfetch@check.service: 2.1 OK")
    sys.exit(0)
if tool == "probe":
    # vm-roms-probe.py romfetch <request>: what the real helper answers each caller.
    req = args[1]
    if len(args) > 2:
        # RUY-1442: a session, several requests on one connection.
        with open(os.path.join(gd, "fake-journal-romfetch"), "a") as journal:
            for n, req in enumerate(args[1:]):
                if n == 3 and "session_ends" in bugs:
                    print("ENDED before an answer")
                    sys.exit(0)
                kind, missing = req.split(" ")[2], "no such game" in req
                print("HEADER error not-found" if missing else "HEADER ok webp 51234\nBODY 51234 of 51234 webp")
                print("SECONDS 0.%d1" % (n + 1))
                journal.write("ruya-romfetch: art nes %s: %s\n" % (kind, "refused: not-found (not found)" if missing else "webp of 51234 bytes, vetted in 9 ms"))
        print("EOF")
        sys.exit(0)
    if "term" in bugs:
        os.kill(int(open(os.environ["FAKE_PIDFILE"]).read()), 15)
    if who == "nobody":
        print("CONNECT EACCES")
    elif who == "root":
        print("HEADER " + ("ok table 1195889" if "root_served" in bugs else "error not-the-peer"))
        print("EOF")
    elif req == "dat nes":
        print("HEADER ok table 1195889")
        print("BODY %s of 1195889 table" % ("600000" if "short" in bugs else "1195889"))
    elif req == "art nes boxart Super Mario Bros. (World)":
        print("HEADER ok webp 51234")
        print("BODY 51234 of 51234 %s" % ("other" if "not_webp" in bugs else "webp"))
    elif "no such game" in req:
        print("HEADER error not-found")
        print("EXTRA after a refusal" if "extra" in bugs else "EOF")
    elif req == "dat n64x":
        print("HEADER error unknown-system")
        print("EOF")
    elif req == "art psx boxart Final Fantasy VII (USA) (Disc 1)":
        print("HEADER error not-found" if "no_disc" in bugs else "HEADER ok webp 40960")
    sys.exit(0)
PYEOF
for t in systemctl systemd-run nmcli stat id journalctl systemd-analyze busctl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$rf/fake.py" "$t" > "$rf/bin/$t"; chmod +x "$rf/bin/$t"
done
printf '#!/bin/sh\nu=root\nfor a in "$@"; do case "$a" in --reuid=*) u="${a#--reuid=}" ;; esac; done\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS="$u" exec "$@"\n' > "$rf/bin/setpriv"; chmod +x "$rf/bin/setpriv"
cat > "$rf/bin/python3" <<SHIMEOF
#!/bin/sh
case "\$*" in *vm-roms-probe.py\ romfetch\ *) shift 2; exec "$realpy" "$rf/fake.py" probe "\$@" ;; esac
exec "$realpy" "\$@"
SHIMEOF
chmod +x "$rf/bin/python3"
# runuser -u <user> -- <command>: the command as itself (the host has no users).
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n' > "$rf/bin/runuser"; chmod +x "$rf/bin/runuser"
# No users to own files on the host: chown does nothing.
printf '#!/bin/sh\nexit 0\n' > "$rf/bin/chown"; chmod +x "$rf/bin/chown"
# art (RUY-1797): ruya-gamedata's state folder holds an index of one entry before the check; the check puts it back.
rf_index='{"version": 1, "entries": []}'
rf_reset() {
    rm -rf "${rf:?}/gd" "${rf:?}/coll" "${rf:?}/art" "${rf:?}/art-backup"
    mkdir -p "$rf/gd" "$rf/coll" "$rf/art"
    printf '%s' "$rf_index" > "$rf/gd/index.json"
    printf '%s' "$rf_index" > "$rf/gd/fake-loaded"
    printf '%s' "${FAKE_ARTWORK:-true}" > "$rf/gd/fake-artwork"
    rm -f "$tmp/ruya-artwork-was"
    [ -z "${FAKE_KEPT:-}" ] || echo "$FAKE_KEPT" > "$tmp/ruya-artwork-was"
}
romfetch() { # <mode>; FAKE_BUG in the environment
    rf_reset
    ROMFETCH_SOCK="$rf/ruya-romfetch.sock" ROMFETCH_WORK="$rf/work" ROMFETCH_GD_STATE="$rf/gd" ROMFETCH_GD_COLL="$rf/coll" \
        ROMFETCH_ART="$rf/art" ROMFETCH_ART_BACKUP="$rf/art-backup" ROMFETCH_ART_TRIES=2 ROMFETCH_LIB_TRIES=2 ROMFETCH_SESSION_TRIES=1 \
        ROMFETCH_OFFLINE_LOG="$rf/offline.log" ROMFETCH_OFFLINE_TRIES=2 ROMFETCH_NM_STATE="$rf/nm.state" \
        FAKE_PIDFILE="$rf/pid" PATH="$rf/bin:$shims:$PATH" bash -c 'echo $$ > "$FAKE_PIDFILE"; exec bash "$@"' _ "$here/vm-romfetch-check.sh" "$1" 2>&1
}
rf_setting() { cat "$rf/gd/fake-artwork"; }
out="$(romfetch check)"
for want in "PASS: ruya-romfetch.socket is active" "PASS: $rf/ruya-romfetch.sock is 600 ruya-gamedata" "PASS: ruya-romfetch exists and is in no other group" \
    "PASS: the helper unit has User=ruya-romfetch" "PASS: the helper unit has CapabilityBoundingSet=" "PASS: the helper unit has PrivateNetwork=no" \
    "PASS: the helper unit has MemoryMax=536870912" "PASS: the helper unit has RuntimeMaxUSec=3min" "PASS: the helper unit has TasksMax=4" \
    "PASS: its address families are AF_UNIX AF_INET AF_INET6 only" "PASS: IPAddressDeny holds 127.0.0.0/8" \
    "PASS: IPAddressDeny holds 192.168.0.0/16" "PASS: IPAddressDeny holds fc00::/7" "PASS: IPAddressDeny holds 100.64.0.0/10" "PASS: IPAddressDeny holds fe80::/10" "PASS: IPAddressDeny holds 2002::/16" "PASS: /var/lib/ruyaos is inaccessible to it" \
    "PASS: its ExecStart passes the host allow-list" "Overall exposure level for ruya-romfetch@check.service" \
    "PASS: dat nes answers a table" "PASS: and the whole table arrives" "PASS: a known boxart answers a WebP" "PASS: and the whole WebP arrives" \
    "PASS: a title without a thumbnail is not-found" "PASS: and nothing follows a refusal" "PASS: an unknown system is refused" \
    "PASS: root is not the peer" "PASS: nobody cannot reach the socket" "PASS: the journal has the table's line" "PASS: and the WebP's" \
    "PASS: and the refused peer" "PASS: the helper's journal names no title" "PASS: no helper instance is left running" \
    "PASS: SetSetting turns artwork on" "PASS: the kept nes table has the row 'Super Mario Bros. (World)'" \
    "PASS: and its snap as c0ffee" "PASS: and no title picture beside the snap" \
    "PASS: the identified entry's cover is stored as c0ffee" "PASS: the cover is 640 ruya-gamedata:ruya-shell" "PASS: the cover is a WebP" \
    "PASS: ListEntries carries its token as art" "PASS: Library1 lists rom:c0ffee" "PASS: the helper's journal has the cover's line" "PASS: and the snap's" "PASS: ruya-gamedata's journal has the stored line" \
    "PASS: ruya-gamedata's journal names no title" "PASS: SetSetting turns artwork off" "PASS: DeleteArtwork answers ok" \
    "PASS: artwork off: no cover is fetched again" "PASS: artwork off: the helper is asked for no art" \
    "PASS: a multi-disc set's first disc title names a thumbnail" "PASS: one connection answers 4 pictures" \
    "PASS: and the missing one between them is not-found" "PASS: one helper instance answered all 5" \
    "    seconds per picture: 0.11 0.21 0.31 0.41 0.51" "    vetting: 9 ms, 9 ms, 9 ms, 9 ms," "ALL CHECKS PASSED"; do
    expect_contains "romfetch check: $want" "$out" "$want"
done
expect_lacks "romfetch check: no FAIL when all is well" "$out" "FAIL"
[ ! -d "$rf/work" ] && pass "romfetch fetch: removes its work folder" || fail "romfetch fetch: leaves $rf/work behind"
# art puts back what it planted: the index as it was, no table it fetched, no cover, no entry folder, no backup.
[ "$(cat "$rf/gd/index.json")" = "$rf_index" ] && pass "romfetch art: puts the index back" || fail "romfetch art: the index is '$(cat "$rf/gd/index.json")'"
[ ! -e "$rf/gd/dat-nes.table" ] && pass "romfetch art: removes the table it fetched" || fail "romfetch art: leaves the table it fetched"
[ -z "$(ls -A "$rf/art")" ] && pass "romfetch art: leaves no cover" || fail "romfetch art: leaves $(ls -A "$rf/art")"
[ ! -d "$rf/coll/nes/$(printf 'c0ffee%026x' 40)" ] && pass "romfetch art: removes the entry's folder" || fail "romfetch art: leaves the entry's folder"
[ ! -d "$rf/art-backup" ] && pass "romfetch art: removes its backup" || fail "romfetch art: leaves $rf/art-backup"
[ "$(rf_setting)" = true ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "romfetch art: puts the artwork setting back" || fail "romfetch art: artwork is '$(rf_setting)', kept '$(cat "$tmp/ruya-artwork-was" 2>&1)'"
# RUY-1824: the art mode says what it empties; a console with artwork off has it off again after every mode, also after
# a TERM in the middle; fetch pauses artwork and ends ruya-gamedata's own instances, so an identified collection's
# cover fetch is no failure.
out="$(FAKE_ARTWORK=false romfetch art)"
expect_contains "romfetch art: says that it empties the art folder" "$out" "info: this mode EMPTIES $rf/art "
expect_contains "romfetch art: passes with artwork off before it" "$out" "ALL CHECKS PASSED"
[ "$(rf_setting)" = false ] && pass "romfetch art: artwork off is put back" || fail "romfetch art: artwork was off, is '$(rf_setting)'"
out="$(FAKE_BUG=gd_busy romfetch fetch)"
expect_contains "romfetch fetch: artwork is off for the mode" "$out" "PASS: SetSetting turns artwork off"
expect_contains "romfetch fetch: ruya-gamedata's own cover fetch is no failure" "$out" "PASS: no helper instance is left running"
expect_contains "romfetch fetch: gd_busy ends passed" "$out" "ALL CHECKS PASSED"
[ "$(rf_setting)" = true ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "romfetch fetch: puts the artwork setting back" || fail "romfetch fetch: artwork is '$(rf_setting)'"
for m in fetch art; do
    { FAKE_BUG=term romfetch "$m"; } >/dev/null 2>&1   # (braces: bash's own "Terminated" line too)
    [ "$(rf_setting)" = true ] && [ ! -e "$tmp/ruya-artwork-was" ] && [ "$(cat "$rf/gd/index.json")" = "$rf_index" ] \
        && pass "romfetch $m: a TERM still puts the artwork setting and the index back" || fail "romfetch $m: after a TERM artwork is '$(rf_setting)', the index '$(cat "$rf/gd/index.json")'"
done
# What a killed run kept is the console's setting: never replaced by what the run left, put back by the next.
FAKE_ARTWORK=true FAKE_KEPT=false romfetch fetch >/dev/null
[ "$(rf_setting)" = false ] && [ ! -e "$tmp/ruya-artwork-was" ] && pass "romfetch fetch: a setting a killed run kept is put back, not overwritten" || fail "romfetch fetch: kept false, artwork is '$(rf_setting)'"
out="$(FAKE_BUG=set_stuck romfetch fetch)"
expect_contains "romfetch fetch: a restore the service refuses FAILs" "$out" "FAIL: the artwork setting was not put back: it was true, kept in $tmp/ruya-artwork-was"
expect_contains "romfetch fetch: set_stuck ends failed" "$out" "SOME CHECKS FAILED"
[ -f "$tmp/ruya-artwork-was" ] && pass "romfetch fetch: the refused value stays kept" || fail "romfetch fetch: the kept setting is gone"
for m in fetch art; do
    out="$(FAKE_BUG=settings_silent romfetch "$m")"
    expect_contains "romfetch $m: an unreadable setting FAILs" "$out" "FAIL: cannot read the artwork setting"
    [ "$(rf_setting)" = true ] && pass "romfetch $m: and is left alone" || fail "romfetch $m: artwork is '$(rf_setting)'"
done
for case in "no_row:FAIL: the kept nes table has no row 'Super Mario Bros. (World)'" "no_art:FAIL: no cover of the identified entry arrived" \
    "art_mode:FAIL: the cover is '644 ruya-gamedata ruya-shell'" "not_webp:FAIL: the cover is a WebP" "gd_title:FAIL: ruya-gamedata's journal names a title" \
    "snap_boxart:FAIL: and the snap's" "no_snap:FAIL: no snap of the identified entry arrived" "both_behind:FAIL: a title picture beside the snap" \
    "no_cover:FAIL: Library1 ListItems: rom:c0ffee" "off_fetch:FAIL: artwork off: the helper was asked" "no_disc:FAIL: a multi-disc set's first disc title names a thumbnail" \
    "session_ends:FAIL: one connection answered 2 pictures, want 4" "two_helpers:FAIL: the 5 answers came from helper instances with '1 1 1 1 1' answers each"; do
    out="$(FAKE_BUG="${case%%:*}" romfetch art)"
    expect_contains "romfetch art: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "romfetch art: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
for case in "down:FAIL: ruya-romfetch.socket is not active" "sock_open:FAIL: $rf/ruya-romfetch.sock is '666 ruya-gamedata'" \
    "grouped:FAIL: ruya-romfetch's groups are 'ruya-romfetch ruya-romstage'" "caps:FAIL: the helper unit lacks CapabilityBoundingSet=" \
    "netlink:FAIL: its address families are" "lan_open:FAIL: IPAddressDeny lacks 192.168.0.0/16" "sees_collection:FAIL: InaccessiblePaths lacks /var/lib/ruyaos" \
    "other_host:FAIL: its ExecStart passes the host allow-list" "short:FAIL: and the whole table arrives" "not_webp:FAIL: and the whole WebP arrives" \
    "extra:FAIL: and nothing follows a refusal" "root_served:FAIL: root is not the peer" "journal_title:FAIL: the helper's journal names a title" \
    "left:FAIL: 1 helper instances still run"; do
    out="$(FAKE_BUG="${case%%:*}" romfetch check)"
    expect_contains "romfetch check: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "romfetch check: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
out="$(romfetch unit)"
expect_lacks "romfetch unit: fetches nothing" "$out" "dat nes answers"
expect_contains "romfetch unit: passes" "$out" "ALL CHECKS PASSED"
out="$(romfetch other)"
expect_contains "romfetch: an unknown mode prints the usage" "$out" "usage:"
# RUY-2196 (ADR-048 A38): offline, detached: networking off, the cover refused, on again, the cover there at once.
expect_lacks "romfetch check: never turns networking off" "$(romfetch check)" "networking is off"
out="$(romfetch offline)"; rc=$?
for want in "PASS: networking is off" "PASS: offline: the cover is refused and asked again later" "PASS: offline: no cover is stored" \
    "PASS: a reset now would bring networking back" "s after networking was turned on, without the 15-minute wait" \
    "PASS: and without a restart of ruya-gamedata.service" "PASS: the missed covers are as before the outage" "ALL CHECKS PASSED"; do
    expect_contains "romfetch offline: $want" "$out" "$want"
done
[ "$rc" = 0 ] && pass "romfetch offline: exit 0" || fail "romfetch offline: exit $rc"
expect_contains "romfetch offline: its unit turns networking on however it ends" "$(cat "$rf/gd/fake-run")" "ExecStopPost=/usr/bin/nmcli networking on"
expect_contains "romfetch offline: its unit ends a run that hangs" "$(cat "$rf/gd/fake-run")" "RuntimeMaxSec=15min"
[ "$(cat "$rf/gd/fake-nm-was")" = "$(printf '[main]\nNetworkingEnabled=true\nWirelessEnabled=true')" ] \
    && pass "romfetch offline: NetworkManager's file says on while networking is off" || fail "romfetch offline: NetworkManager's file was '$(cat "$rf/gd/fake-nm-was")'"
[ "$(cat "$rf/gd/index.json")" = "$rf_index" ] && [ -z "$(ls -A "$rf/art")" ] && [ ! -d "$rf/art-backup" ] && [ "$(rf_setting)" = true ] \
    && pass "romfetch offline: puts back what it planted" || fail "romfetch offline: leaves the index '$(cat "$rf/gd/index.json")', art '$(ls -A "$rf/art")'"
for case in "stays_on:FAIL: networking is 'enabled' after nmcli networking off" "no_signal:FAIL: no cover " \
    "offline_miss:FAIL: the outage changed the missed covers" "nm_other:FAIL: $rf/nm.state does not say that networking is on at the next start" "gd_dies:FAIL: ruya-gamedata.service's process was '4242', is '4243'" \
    "run_dies:FAIL: no run of offline left its lines"; do
    out="$(FAKE_BUG="${case%%:*}" romfetch offline)"; rc=$?
    expect_contains "romfetch offline: ${case%%:*} FAILs" "$out" "${case#*:}"
    [ "$rc" = 1 ] && [ ! -e "$rf/gd/fake-offline" ] && pass "romfetch offline: ${case%%:*}: exit 1, networking on" || fail "romfetch offline: ${case%%:*}: exit $rc"
done
out="$(FAKE_BUG=runs_already romfetch offline)"
expect_contains "romfetch offline: a second run is refused" "$out" "FAIL: ruya-romfetch-offline.service runs already"
printf 'PASS: networking is off\n' > "$rf/offline.log"
out="$(romfetch offline-result)"; rc=$?
expect_contains "romfetch offline-result: a run cut short FAILs" "$out" "FAIL: the detached run did not reach its end"
[ "$rc" = 1 ] && pass "romfetch offline-result: a run cut short: exit 1" || fail "romfetch offline-result: a run cut short: exit $rc"

#@@ section artvet
# RUY-2108: vm-artvet-check.sh (ADR-063) against fakes: the socket's mode, the helper's user and groups, the unit as
# systemd reads it, and what the probe prints for each request and caller. One fake over systemctl, stat, id, getent,
# journalctl, systemd-analyze and the probe; FAKE_BUG breaks one fact.
echo "== vm-artvet-check.sh: ruya-artvet@ (RUY-2108) =="
av="$tmp/artvet"; mkdir -p "$av/bin"
cat > "$av/fake.py" <<'PYEOF'
import os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
who = os.environ.get("FAKE_AS", "root")
if tool == "systemctl":
    if args[0] == "is-active":
        print("inactive" if "down" in bugs else "active")
    elif args[0] == "list-units":
        if "left" in bugs:
            print("ruya-artvet@3-1-2.service loaded active running RuyaOS picture helper")
    elif args[0] == "show":
        for k, v in {"User": "ruya-artvet", "CapabilityBoundingSet": "cap_dac_override" if "caps" in bugs else "",
                     "AmbientCapabilities": "", "NoNewPrivileges": "yes", "PrivateNetwork": "no" if "net" in bugs else "yes",
                     "RestrictAddressFamilies": "", "MemoryMax": "536870912", "RuntimeMaxUSec": "30s", "TasksMax": "4",
                     "ProtectSystem": "strict", "ReadWritePaths": "/var/cache/ruyaos/library-art" if "writes" in bugs else "",
                     "InaccessiblePaths": "/run/dbus /var/lib/ruyaos%s -/run/media -/media -/mnt" % ("" if "sees_cache" in bugs else " /var/cache/ruyaos")}.items():
            print("%s=%s" % (k, v))
elif tool == "stat":
    if args[-1].endswith(".sock"):
        print("666 ruya-library" if "sock_open" in bugs else "600 ruya-library")
    else:
        print("755 root")
elif tool == "id":
    print("ruya-artvet ruya-shell" if "grouped" in bugs else "ruya-artvet")
elif tool == "getent":
    print("root:x:0:0::/root:/bin/bash\nruya-profiles:x:970:970::/:/usr/sbin/nologin")
    if "no_profile" not in bugs:
        print("ruya-p2:x:2002:2002::/var/home/ruya-p2:/usr/sbin/nologin")
elif tool == "journalctl":
    print("ruya-artvet: flatpak-icon: 4100 bytes to a webp of 900 bytes")
    print("ruya-artvet: flatpak-icon: 410 bytes refused: bad-image (art.too_small)")
    if "quiet_peer" not in bugs:
        print("ruya-artvet: refused: not-the-peer")
elif tool == "systemd-analyze":
    print("-> Overall exposure level for ruya-artvet@check.service: 1.1 OK")
elif tool == "probe":
    # What the real helper answers each caller.
    if who not in ("root", "ruya-library") and not (who == "ruya-shell" and "shell_in" in bugs):
        print("CONNECT EACCES")
    elif who != "ruya-library" and "root_served" not in bugs:
        print("ANSWER error not-the-peer\nEOF")
    elif args[0] == "line":
        print("ANSWER ready\nEXTRA after the end" if "no_cap" in bugs else "ANSWER error bad-request\nEOF")
    elif args[0] == "svg" and "svg" not in bugs or args[0] == "png" and int(args[1]) < 128:
        print("ANSWER ready\nANSWER error bad-image\nEOF")
    else:
        side = 128 if args[0] == "svg" else int(args[1]) if "large" in bugs else min(512, int(args[1]))
        print("ANSWER ready\nANSWER ok webp 900\nBODY %s of 900 webp %dx%d\nEOF" % ("700" if "short" in bugs else "900", side, side))
PYEOF
for t in systemctl stat id getent journalctl systemd-analyze; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$av/fake.py" "$t" > "$av/bin/$t"; chmod +x "$av/bin/$t"
done
printf '#!/bin/sh\nu=root\nfor a in "$@"; do case "$a" in --reuid=*) u="${a#--reuid=}" ;; esac; done\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS="$u" exec "$@"\n' > "$av/bin/setpriv"; chmod +x "$av/bin/setpriv"
cat > "$av/bin/python3" <<SHIMEOF
#!/bin/sh
case "\$*" in *vm-artvet-probe.py\ *) shift 2; exec "$realpy" "$av/fake.py" probe "\$@" ;; esac
exec "$realpy" "\$@"
SHIMEOF
chmod +x "$av/bin/python3"
artvet() { # <mode>; FAKE_BUG in the environment
    ARTVET_SOCK="$av/ruya-artvet.sock" ARTVET_CACHE="$av/cache" ARTVET_WORK="$av/work" \
        PATH="$av/bin:$shims:$PATH" bash "$here/vm-artvet-check.sh" "$1" 2>&1
}
out="$(artvet check)"
for want in "PASS: ruya-artvet.socket is active" "PASS: $av/ruya-artvet.sock is 600 ruya-library" "PASS: ruya-artvet exists and is in no other group" \
    "PASS: $av/cache is 755 root" "PASS: the helper unit has User=ruya-artvet" "PASS: the helper unit has CapabilityBoundingSet=" \
    "PASS: the helper unit has PrivateNetwork=yes" "PASS: the helper unit has RuntimeMaxUSec=30s" "PASS: the helper unit has ReadWritePaths=" \
    "PASS: /run/dbus is inaccessible to it" "PASS: /var/lib/ruyaos is inaccessible to it" "PASS: /var/cache/ruyaos is inaccessible to it" \
    "Overall exposure level for ruya-artvet@check.service" "PASS: a 1024 px icon comes back whole as a WebP of 512 px" \
    "PASS: and nothing follows it" "PASS: a 128 px icon keeps its size" "PASS: a 64 px icon is refused" "PASS: an SVG is refused" \
    "PASS: a length over the cap is refused before the source" "PASS: an unknown role is refused" "PASS: root is not the peer" \
    "PASS: ruya-shell cannot reach the socket" "PASS: the profile user ruya-p2 cannot reach the socket" "PASS: nobody cannot reach the socket" \
    "PASS: the journal has the WebP's line" "PASS: and the refused picture's" "PASS: and the refused peer's" \
    "PASS: no helper instance is left running" "ALL CHECKS PASSED"; do
    expect_contains "artvet check: $want" "$out" "$want"
done
expect_lacks "artvet check: no FAIL when all is well" "$out" "FAIL"
[ ! -d "$av/work" ] && pass "artvet ask: removes its work folder" || fail "artvet ask: leaves $av/work behind"
for case in "down:FAIL: ruya-artvet.socket is not active" "sock_open:FAIL: $av/ruya-artvet.sock is '666 ruya-library'" \
    "grouped:FAIL: ruya-artvet's groups are 'ruya-artvet ruya-shell'" "caps:FAIL: the helper unit lacks CapabilityBoundingSet=" \
    "net:FAIL: the helper unit lacks PrivateNetwork=yes" "writes:FAIL: the helper unit lacks ReadWritePaths=" \
    "sees_cache:FAIL: InaccessiblePaths lacks /var/cache/ruyaos" "large:FAIL: a 1024 px icon comes back whole" "short:FAIL: a 128 px icon keeps its size" \
    "svg:FAIL: an SVG is refused" "no_cap:FAIL: a length over the cap is refused before the source" "root_served:FAIL: root is not the peer" \
    "shell_in:FAIL: ruya-shell cannot reach the socket" "quiet_peer:FAIL: and the refused peer's" "left:FAIL: 1 helper instances still run"; do
    out="$(FAKE_BUG="${case%%:*}" artvet check)"
    expect_contains "artvet check: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "artvet check: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
out="$(FAKE_BUG=no_profile artvet ask)"
expect_contains "artvet ask: a console without a profile says so" "$out" "no profile user on this console"
expect_contains "artvet ask: and still passes" "$out" "ALL CHECKS PASSED"
expect_lacks "artvet unit: asks for nothing" "$(artvet unit)" "icon"
expect_contains "artvet: an unknown mode prints the usage" "$(artvet other)" "usage:"
#@@ section platform-perms
echo "== vm-platform-check.sh perms: permissions v2 and the launch grant (RUY-1154) =="
pp="$tmp/perms"; mkdir -p "$pp/bin" "$pp/home"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$pp/fake.py" <<'PYEOF'
import json, os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
state_file = os.environ["FAKE_STATE"]
shell = bool(os.environ.get("FAKE_AS_USER"))
APP_A = "@FIXTURE_NS@.TestPlatformA"
SCOPE = "app-flatpak-@FIXTURE_NS@.TestPlatformA-4242.scope"
FAMILIES = ('sa(ssb) "ok" 5 "lifecycle" "allow" false "rom.<sha1>" "ask" false "roms.<system>" "ask" false '
            '"roms.all" "ask" false "roms.manage" "allow" true')
def load():
    try:
        return json.load(open(state_file))
    except OSError:
        return {}
def save(s):
    json.dump(s, open(state_file, "w"))
if tool == "flatpak" and args[:1] == ["install"]:
    open(state_file + ".installed", "w").write(" ".join(args))
if tool in ("flatpak", "ldd", "systemd-run"):
    sys.exit(0)
if tool == "systemctl":
    if "list-units" in args and any("app-flatpak-" in a for a in args) and "--state=active" in args:
        print(SCOPE + " loaded active running app")
    sys.exit(0)
if tool == "journalctl":
    # RUY-1455: ruya-session's launch record of A (no ROM), bound to A's scope, ended with A's run.
    if "no_record" not in bugs:
        print("ruya-platform: p1 %s: launch record of %s (rom none)" % (SCOPE, APP_A))
    if "bound" not in bugs:
        print("ruya-platform: p1 %s: its launch record is bound (rom none)" % SCOPE)
    if "bound_other" in bugs:
        print("ruya-platform: p1 %s: its launch record is bound (rom 00112233445566778899aabbccddeeff)" % SCOPE)
    # RUY-1630: the launch's end (EndLaunch) ahead of the instance's.
    if "no_end_launch" not in bugs:
        print("ruya-platform: p1 %s: the launch ended" % SCOPE)
    if "ended" not in bugs:
        print("ruya-platform: p1 %s ended, 0 grant(s) dropped" % SCOPE)
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
if args[1] == "get-property":
    print('s "p1"')
    sys.exit(0)
method, rest = args[5], args[6:]
st = load()
if method == "ListCapabilities":
    print(FAMILIES.replace(" 5 ", " 1 ", 1).split(' "rom.')[0] if "caps_old" in bugs else FAMILIES)
elif method == "ListProfiles":
    print('a(ssssb) 1 "p1" "Player One" "#ff7a00" "%s" true' % os.environ.get("FAKE_ROLE", "standard"))
elif method == "SetPermission":
    key = rest[3]
    if key == "bios.psx":
        print('s "ok"' if "bios_ok" in bugs else 's "invalid-argument"')
    elif key == "roms.zzzzz":
        print('s "ok"' if "system_ok" in bugs else 's "invalid-argument"')
    elif key == "roms.manage" and shell and os.environ.get("FAKE_ROLE") != "admin":
        print('s "ok"' if "manage_ok" in bugs else 's "not-allowed"')
    elif rest[4] == "true" and not os.path.exists(state_file + ".installed"):
        print('s "failed"')  # RUY-2146: an allow is for the installed build
    else:
        st[key] = rest[4]
        save(st)
        print('s "ok"')
elif method == "ClearPermission":
    if "clear_keeps" not in bugs:
        st.pop(rest[3], None)
        save(st)
    print('s "ok"')
elif method == "ListPermissions":
    items = " ".join('"%s" "%s" %s' % (APP_A, k, v) for k, v in st.items())
    print(('sa(ssb) "ok" %d %s' % (len(st), items)).rstrip())
elif method == "GrantLaunch":
    if shell and "shell_grants" not in bugs:
        print("Call failed: Access denied")
        sys.exit(1)
    # (profile, app, scope, rom): A's scope has its live record, never swapped.
    print('s "invalid-argument"' if rest[3] == SCOPE and "swap" not in bugs else 's "ok"')
elif method == "EndLaunch":
    if shell and "shell_ends" not in bugs:
        print("Call failed: Access denied")
        sys.exit(1)
    print('s "ok"')
elif method == "Launch":
    # The probe's log is written by the busctl shim (a POSIX path a Windows python would not reach).
    print('ss "ok" "ruya-app-ruya-p1-%s.service"' % rest[1])
elif method == "ListRunning":
    print("a(sssssxs) 0")
else:
    print('s "ok"')
PYEOF
for t in flatpak ldd systemctl journalctl systemd-run; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$pp/fake.py" "$t" > "$pp/bin/$t"; chmod +x "$pp/bin/$t"
done
# getent and busctl in sh: the profile's home and a launched app's probe log ("listening", which the
# check's wait_line waits for) at the POSIX path the check reads (a Windows python gets a C: path).
printf '#!/bin/sh\nprintf "ruya-p1:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$FAKE_HOME"\n' > "$pp/bin/getent"; chmod +x "$pp/bin/getent"
cat > "$pp/bin/busctl" <<SHIMEOF
#!/bin/sh
if [ "\$6" = Launch ]; then
    mkdir -p "\$FAKE_HOME/.var/app/\$8/data" && printf 'register ok\nlistening\n' > "\$FAKE_HOME/.var/app/\$8/data/platform.log"
fi
exec "$realpy" "$pp/fake.py" busctl "\$@"
SHIMEOF
chmod +x "$pp/bin/busctl"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nFAKE_AS_USER=1 exec "$@"\n' > "$pp/bin/runuser"; chmod +x "$pp/bin/runuser"
perms() { # FAKE_BUG and FAKE_ROLE in the environment
    rm -rf "$pp/work" "$pp/home/.var" "$pp/state.json" "$pp/state.json.installed"
    FAKE_STATE="$pp/state.json" FAKE_HOME="$pp/home" PLAT_WORK="$pp/work" RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$pp/bin:$shims:$PATH" \
        bash "$here/vm-platform-check.sh" perms 2>&1
}
out="$(perms)"
for want in "ListCapabilities as the shell: the five families" "SetPermission rom.0123456789abcdef0123456789abcdef01234567 as the shell: ok" \
    "ListPermissions lists it allowed" "a cleared key is unset again" "bios.psx is no key: invalid-argument" \
    "SetPermission roms.nes as the shell: ok" "roms.zzzzz is no system: invalid-argument" \
    "roms.manage as the shell with a standard signed in: not-allowed" "roms.manage as root: ok" "GrantLaunch is root only" \
    "EndLaunch is root only (the shell: AccessDenied)" "ruya-session ended A's launch (EndLaunch)" \
    "ruya-session sent A's launch record for app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" \
    "the record is bound to A's instance app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" \
    "a second record for A's scope: invalid-argument (never a swap)" "GrantLaunch as root for another instance of A: ok" \
    "another instance's record is not A's" "A's run ended: ruya-session told the door, the record is gone" "ALL CHECKS PASSED"; do
    expect_contains "platform perms: $want" "$out" "$want"
done
expect_lacks "platform perms: no FAIL when all is well" "$out" "FAIL"
out="$(FAKE_ROLE=admin perms)"
expect_contains "platform perms: an admin signed in may set roms.manage as the shell" "$out" "PASS: roms.manage as the shell with an admin signed in: ok"
for case in "caps_old:FAIL: ListCapabilities as the shell" "clear_keeps:FAIL: a cleared key is still listed" \
    "bios_ok:FAIL: SetPermission bios.psx" "system_ok:FAIL: SetPermission roms.zzzzz" "manage_ok:FAIL: roms.manage as the shell, standard p1" \
    "shell_grants:FAIL: GrantLaunch as the shell" "no_record:FAIL: no 'launch record of ${fixture_ns}.TestPlatformA (rom none)'" \
    "bound:FAIL: no 'its launch record is bound'" "swap:FAIL: GrantLaunch for A's live scope" \
    "bound_other:FAIL: another instance's record was bound" "ended:FAIL: no 'ended, 0 grant(s) dropped'" \
    "shell_ends:FAIL: EndLaunch as the shell" "no_end_launch:FAIL: no 'p1 app-flatpak-${fixture_ns}.TestPlatformA-4242.scope: the launch ended'"; do
    out="$(FAKE_BUG="${case%%:*}" perms)"
    expect_contains "platform perms: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform perms: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done

#@@ shared romlaunch-fake
# RUY-1414: vm-platform-check.sh romlaunch (ADR-048 A13.3-4): Play of a ROM through Session1.LaunchItem. One
# fake over busctl (Session1 as ruya-session answers it, Library1's Play with, Profiles1), flatpak, journalctl
# (the door's grant and end lines), systemctl and the ROM seeder; FAKE_BUG breaks one fact. RUY-1949: its runs are spread
# over the sections platform-romlaunch-* below (each under 300 s idle); romlaunch() runs the check once.
rl="$tmp/romlaunch"; mkdir -p "$rl/bin" "$rl/home"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$rl/fake.py" <<'PYEOF'
import json, os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
state_file = os.environ["FAKE_STATE"]
APP_A = "@FIXTURE_NS@.TestPlatformA"
SCOPE = "app-flatpak-@FIXTURE_NS@.TestPlatformA-4242.scope"
INST = "ruya-app-ruya-p1-@FIXTURE_NS@.TestPlatformA.service"
CGROUP = "/user.slice/user-1001.slice/user@1001.service/app.slice/" + SCOPE
def load():
    try:
        return json.load(open(state_file))
    except OSError:
        return {"installed": False, "chosen": False, "running": False, "grants": [], "ended": False, "ran": ""}
st = load()
def save():
    json.dump(st, open(state_file, "w"))
if tool == "flatpak":
    if args and args[0] == "install":
        st["installed"] = True
        save()
    elif args and args[0] == "uninstall":
        st["installed"] = False
        save()
    elif args and args[0] == "info":
        sys.exit(0 if st["installed"] else 1)
    sys.exit(0)
if tool == "systemctl":
    # RUY-1630, RUY-1667: the joined process's pid, A's scope's cgroup (Flatpak's scope is not delegated, so
    # the check writes the pid into its cgroup.procs) and the stop of A's run unit after the join.
    if "show" in args and "MainPID" in args:
        print("0" if "no_pid" in bugs else "4321")
        sys.exit(0)
    if "show" in args and "ControlGroup" in args:
        print("" if "no_join" in bugs else CGROUP)
        sys.exit(0)
    if "stop" in args and INST in args:
        try:
            st["joined"] = open(os.environ["FAKE_CGROUP"] + CGROUP + "/cgroup.procs").read().strip() == "4321"
        except OSError:
            st["joined"] = False
    if "stop" in args and INST in args and st.get("joined"):
        st["unit_stopped"] = True
        save()
    # RUY-1640: the restarts of ruya-platform and ruya-session with A's run live.
    if "restart" in args:
        st["platform_restarted"] = st.get("platform_restarted") or "ruya-platform.service" in args
        st["session_restarted"] = st.get("session_restarted") or "ruya-session.service" in args
        save()
    if "list-units" in args and "--state=active" in args and st["running"]:
        print(SCOPE + " loaded active running app")
    sys.exit(0)
if tool == "journalctl":
    # RUY-1455: the launch record ruya-session sent for A's scope, and its bind.
    for rom in st["grants"]:
        print("ruya-platform: p1 %s: launch record of %s (rom %s)" % (SCOPE, APP_A, rom))
    if st["grants"] and "unbound" not in bugs:
        print("ruya-platform: p1 %s: its launch record is bound (rom %s)" % (SCOPE, st["grants"][0]))
    # RUY-1640: the record sent again to the restarted ruya-platform, its bind at A's first call after the wait,
    # and the adopted run's identical record after the restart of ruya-session (a new one with new_record).
    if st.get("platform_restarted") and st["grants"] and "no_regrant" not in bugs:
        print("ruya-platform: p1 %s: launch record of %s (rom %s)" % (SCOPE, APP_A, st["grants"][0]))
        if st.get("asked") and "unbound_again" not in bugs:
            print("ruya-platform: p1 %s: its launch record is bound (rom %s)" % (SCOPE, st["grants"][0]))
    if st.get("session_restarted") and st["grants"]:
        if "new_record" in bugs:
            print("ruya-platform: p1 %s: launch record of %s (rom %s)" % (SCOPE, APP_A, st["grants"][0]))
        elif "no_same" not in bugs:
            print("ruya-platform: p1 %s: the same launch record of %s again (rom %s), kept" % (SCOPE, APP_A, st["grants"][0]))
    # RUY-1630: the unit stopped while a joined process keeps the scope: the launch's end takes the ROM, so the
    # instance's end drops nothing.
    if st.get("unit_stopped") and "no_end" not in bugs:
        print("ruya-platform: p1 %s: the launch ended, its rom dropped" % SCOPE)
    if st["ended"] and "ended" not in bugs:
        print("ruya-platform: p1 %s ended, %d grant(s) dropped" % (SCOPE, 0 if st.get("unit_stopped") else 1))
    sys.exit(0)
if tool == "touch":
    # RUY-1640: the check's "askheld" makes A's probe call the restarted ruya-platform.
    st["asked"] = True
    save()
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
if args[1] == "get-property":
    print('s "p1"')
    sys.exit(0)
method, rest = args[5], args[6:]
if method == "PlayWithCandidates":
    print('saa{sv} "ok" 1 2 "app" s "%s" "kind" s "emulator"' % APP_A if st["installed"] else 'saa{sv} "ok" 0')
elif method == "PlayWith":
    if st["chosen"]:
        print('sss "ok" "%s" "system"' % APP_A)
    elif st["installed"]:
        print('sss "ok" "%s" "only"' % APP_A)
    else:
        print('sss "no_app" "" ""')
elif method == "SetPlayWith":
    if rest[2] == "system:nes":
        st["chosen"] = rest[3] == APP_A
        save()
    print('s "ok"')
elif method == "LaunchItem":
    rom = rest[1][len("rom:"):]
    launches = st["chosen"] or (st["installed"] and "only_grants" in bugs)
    if not launches:
        print('ss "no-app" ""')
    elif st["running"]:
        if "second_grant" in bugs:
            st["grants"].append(rom)
            save()
        print('ss "already-running" ""')
    else:
        if "no_grant" not in bugs:
            st["grants"].append(rom)
        st["running"], st["ran"] = True, rest[1]
        save()
        print('ss "ok" "%s"' % INST)
elif method == "ListRunning":
    adopted_flatpak = st.get("session_restarted") and "adopted_flatpak" in bugs
    item = "flatpak:" + APP_A if "item_flatpak" in bugs or adopted_flatpak else st["ran"]
    lost = st.get("unit_stopped") and "run_lost" in bugs
    print('aa{sv} 1 2 "instance" s "%s" "item" s "%s"' % (INST, item) if st["running"] and not lost else "aa{sv} 0")
elif method == "Stop":
    st["running"], st["ended"] = False, True
    save()
    print('s "ok"')
elif method == "ListSessions":
    item = "" if "no_ledger" in bugs else st["ran"]
    print('saa{sv} "ok" 1 1 "item" s "%s"' % item if st["ran"] else 'saa{sv} "ok" 0')
else:
    print('s "ok"')
PYEOF
for t in flatpak ldd systemctl journalctl systemd-run; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$rl/fake.py" "$t" > "$rl/bin/$t"; chmod +x "$rl/bin/$t"
done
printf '#!/bin/sh\nprintf "ruya-p1:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$FAKE_HOME"\n' > "$rl/bin/getent"; chmod +x "$rl/bin/getent"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n' > "$rl/bin/runuser"; chmod +x "$rl/bin/runuser"
# A started app's probe log at the POSIX path the check reads (a Windows python gets a C: path): Register,
# what ListRoms("held") listed first (nothing: the record came after A's first call, RUY-1455; the item's
# entry with FAKE_BUG=early), then HeldChanged and what it lists then, the entry of the item it was started for.
cat > "$rl/bin/busctl" <<SHIMEOF
#!/bin/sh
out="\$("$realpy" "$rl/fake.py" busctl "\$@")"
echo "\$out"
if [ "\$6" = LaunchItem ] && [ "\${out#ss \"ok\"}" != "\$out" ]; then
    held="\${8#rom:}"; first=""; sig="signal org.ruyaos.Platform1.Roms.HeldChanged -1"
    case "\$FAKE_BUG" in held_none) held="" ;; no_signal) sig="signal org.ruyaos.Platform1.Lifecycle.Resume 0" ;; early) first="\$held" ;; esac
    mkdir -p "\$FAKE_HOME/.var/app/${fixture_ns}.TestPlatformA/data"
    printf 'register ok\nheld ok %s\nlistening\n%s\nheld ok %s\n' "\$first" "\$sig" "\$held" > "\$FAKE_HOME/.var/app/${fixture_ns}.TestPlatformA/data/platform.log"
fi
SHIMEOF
chmod +x "$rl/bin/busctl"
# RUY-1630: the stop of A's run unit after the join tells the probe HeldChanged, and it lists nothing then
# (FAKE_BUG=held_kept: what it held before).
cat > "$rl/bin/systemctl" <<SHIMEOF
#!/bin/sh
"$realpy" "$rl/fake.py" systemctl "\$@"
rc=\$?
if grep -q '"unit_stopped": true' "\$FAKE_STATE" 2>/dev/null && [ ! -e "\$FAKE_STATE.told" ]; then
    : > "\$FAKE_STATE.told"
    held=""; [ "\$FAKE_BUG" = held_kept ] && held="0123456789abcdef0123456789abcdef"
    printf 'signal org.ruyaos.Platform1.Roms.HeldChanged -1\nheld ok %s\n' "\$held" >> "\$FAKE_HOME/.var/app/${fixture_ns}.TestPlatformA/data/platform.log"
fi
exit \$rc
SHIMEOF
chmod +x "$rl/bin/systemctl"
# RUY-1640: the check's "askheld" beside A's probe log: the probe lists what it holds from the restarted
# ruya-platform (nothing with FAKE_BUG=lost: the record ran out while it waited).
cat > "$rl/bin/touch" <<SHIMEOF
#!/bin/sh
case "\$1" in
*/askheld)
    "$realpy" "$rl/fake.py" touch
    held="0123456789abcdef0123456789abcdef"; [ "\$FAKE_BUG" = lost ] && held=""
    printf 'held ok %s\n' "\$held" >> "\$FAKE_HOME/.var/app/${fixture_ns}.TestPlatformA/data/platform.log" ;;
*) for f in "\$@"; do : >> "\$f"; done ;;
esac
SHIMEOF
chmod +x "$rl/bin/touch"
printf '#!/bin/sh\ncase "$1" in seedids) echo "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 0123456789abcdef0123456789abcdef" ;; seed) echo "ALL CHECKS PASSED" ;; esac\n' > "$rl/roms-check.sh"
romlaunch() { # FAKE_BUG in the environment
    rm -rf "$rl/work" "$rl/home/.var" "$rl/state.json" "$rl/state.json.told" "$rl/cgroup"
    # A's scope's cgroup as the kernel shows it (RUY-1667): a directory with an empty cgroup.procs, which the check
    # writes the joined pid into (FAKE_BUG=no_cgroup_dir: the scope's cgroup is gone).
    if [ "${FAKE_BUG:-}" != no_cgroup_dir ]; then
        mkdir -p "$rl/cgroup/user.slice/user-1001.slice/user@1001.service/app.slice/app-flatpak-${fixture_ns}.TestPlatformA-4242.scope"
        : > "$rl/cgroup/user.slice/user-1001.slice/user@1001.service/app.slice/app-flatpak-${fixture_ns}.TestPlatformA-4242.scope/cgroup.procs"
    fi
    # vmt-wait: RUY-2050 platform-romlaunch: the held ROM and the restart are awaited 2 s and 0 s, not on their event or a sentinel
    FAKE_CGROUP="$rl/cgroup" PLAT_CGROUP_ROOT="$rl/cgroup" \
    FAKE_STATE="$rl/state.json" FAKE_HOME="$rl/home" PLAT_WORK="$rl/work" PLAT_ROMS_CHECK="$rl/roms-check.sh" PLAT_PRESENCE_EVERY=0 \
        PLAT_HELD_WAIT=2 PLAT_RESTART_WAIT=0 RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$rl/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" romlaunch 2>&1
}
# romlaunch_case <bug>:<FAIL line>: a run with that bug FAILs with the line and ends failed.
romlaunch_case() {
    out="$(FAKE_BUG="${1%%:*}" romlaunch)"
    expect_contains "platform romlaunch: ${1%%:*} FAILs" "$out" "${1#*:}"
    expect_contains "platform romlaunch: ${1%%:*} ends failed" "$out" "SOME CHECKS FAILED"
}

#@@ section platform-romlaunch uses romlaunch-fake
echo "== vm-platform-check.sh romlaunch: Play of a ROM, its grant and its item (RUY-1414) =="
out="$(romlaunch)"
for want in "GameData1 holds the seeded nes entries" "LaunchItem rom:0123456789abcdef0123456789abcdef with no candidate: no-app" \
    "Library1 PlayWith: A, origin only" "LaunchItem with A the only candidate: no-app" \
    "no launch record with the ROM without the player's choice" \
    "A was not started" "SetPlayWith system:nes A: ok" "with the choice: ok (ruya-app-ruya-p1-${fixture_ns}.TestPlatformA.service)" \
    "ruya-session sent the door one launch record with 0123456789abcdef0123456789abcdef" \
    "A's ListRoms(\"held\") lists exactly 0123456789abcdef0123456789abcdef" \
    "the record came after A's first call ('held ok '): A was told HeldChanged" \
    "the record is bound to A's instance app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" "ListRunning names the ROM as A's item" \
    "LaunchItem while A runs: already-running" "still one launch record" "the ledger's session of A names rom:0123456789abcdef0123456789abcdef" \
    "ruya-session sent A's record again to the new ruya-platform" \
    "A's first call 0 s after the restart finds 0123456789abcdef0123456789abcdef held" \
    "the record sent again bound to A's instance app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" \
    "Session1 lists A's adopted run with rom:0123456789abcdef0123456789abcdef" \
    "the door answered the adopted run's identical record ok and kept its own" "no new record: the same one" \
    "a process of the profile (4321) joined A's scope app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" \
    "A's run unit ended while its scope lives: the door ended the launch and its ROM" \
    "A was told HeldChanged and its ListRoms(\"held\") is empty" "A's run goes on while the joined process keeps its scope" \
    "A's run ended: nothing was left to drop" "ALL CHECKS PASSED"; do
    expect_contains "platform romlaunch: $want" "$out" "$want"
done
expect_lacks "platform romlaunch: no FAIL when all is well" "$out" "FAIL"
expect_contains "platform romlaunch: the joined pid is in A's scope's cgroup.procs" \
    "$(cat "$rl/cgroup/user.slice/user-1001.slice/user@1001.service/app.slice/app-flatpak-${fixture_ns}.TestPlatformA-4242.scope/cgroup.procs")" "4321"
out="$(FAKE_BUG=early romlaunch)"
expect_contains "platform romlaunch: a record before the first call is held at once" "$out" "PASS: the record came before A's first call"
expect_contains "platform romlaunch: early passes" "$out" "ALL CHECKS PASSED"
for case in "only_grants:FAIL: LaunchItem with the only candidate" \
    "no_grant:FAIL: launch records with 0123456789abcdef0123456789abcdef: 0, want 1" \
    "held_none:FAIL: A's ListRoms(\"held\"): 'held ok '" \
    "no_signal:FAIL: A holds 0123456789abcdef0123456789abcdef without HeldChanged" \
    "unbound:FAIL: no 'p1 app-flatpak-${fixture_ns}.TestPlatformA-4242.scope: its launch record is bound"; do
    romlaunch_case "$case"
done

#@@ section platform-romlaunch-run uses romlaunch-fake
# romlaunch: each bug of the run (its item, a second launch, the ledger, its end and the joined pid).
for case in "item_flatpak:FAIL: ListRunning has no rom:" \
    "second_grant:FAIL: launch records with 0123456789abcdef0123456789abcdef after already-running: 2" \
    "no_ledger:FAIL: ListSessions has no rom:" \
    "ended:FAIL: no 'p1 app-flatpak-${fixture_ns}.TestPlatformA-4242.scope ended, 0 grant(s) dropped'" \
    "no_pid:FAIL: joining pid '0' into A's scope app-flatpak-${fixture_ns}.TestPlatformA-4242.scope" \
    "no_join:FAIL: joining pid '4321' into A's scope app-flatpak-${fixture_ns}.TestPlatformA-4242.scope (cgroup '')" \
    "no_cgroup_dir:FAIL: joining pid '4321' into A's scope app-flatpak-${fixture_ns}.TestPlatformA-4242.scope (cgroup '/user.slice"; do
    romlaunch_case "$case"
done

#@@ section platform-romlaunch-restart uses romlaunch-fake
# romlaunch: each bug of the launch's end and of the restarts of ruya-platform and ruya-session (RUY-1640).
for case in "no_end:FAIL: no 'p1 app-flatpak-${fixture_ns}.TestPlatformA-4242.scope: the launch ended, its rom dropped'" \
    "held_kept:FAIL: A's last HeldChanged and ListRoms(\"held\") after the launch's end" \
    "run_lost:FAIL: ListRunning lost" \
    "no_regrant:FAIL: launch records with 0123456789abcdef0123456789abcdef after the restart of ruya-platform: 1, want 2" \
    "lost:FAIL: A's first ListRoms(\"held\") 0 s after the restart of ruya-platform: 'held ok ', want" \
    "unbound_again:FAIL: binds of the record with 0123456789abcdef0123456789abcdef: 1, want 2" \
    "adopted_flatpak:FAIL: ListRunning after the restart of ruya-session has no rom:" \
    "no_same:FAIL: no 'p1 app-flatpak-${fixture_ns}.TestPlatformA-4242.scope: the same launch record of ${fixture_ns}.TestPlatformA again" \
    "new_record:FAIL: launch records with 0123456789abcdef0123456789abcdef after the restart of ruya-session: 3, want 2"; do
    romlaunch_case "$case"
done

#@@ section platform-roms
# RUY-1307: vm-platform-check.sh roms (ADR-048 A4, A10): the ROM door from inside a sandbox. A fake collection
# with the seeder's three entries (the set of 128 included), a fake busctl (the stored keys, Session1's Launch and
# Stop), flatpak, systemctl (the door's pid, its fds in a fake /proc) and the app: its probe's three phases run
# when the check launches it, makes `go` and makes `withdrawn` (a touch shim), reading the plant as the fds would.
# FAKE_BUG breaks one fact.
echo "== vm-platform-check.sh roms: the ROM door from a sandbox, 128 fds, a withdrawn key (RUY-1307) =="
ro="$tmp/platroms"; mkdir -p "$ro/bin" "$ro/home" "$ro/proc/4242/fd"
ro_set=c0ffee00000000000000000000000016; ro_one=c0ffee00000000000000000000000017; ro_big=c0ffee0000000000000000000000001c
mkdir -p "$ro/coll/nes/$ro_set" "$ro/coll/nes/$ro_one" "$ro/coll/nes/$ro_big"
echo "#EXTM3U" > "$ro/coll/nes/$ro_set/set.m3u"
echo "one cart" > "$ro/coll/nes/$ro_one/one.nes"
# The set of 128 as the seeder plants it (RUY-1530): the descriptor m000.cue, then m001.bin (the primary) to m127.bin.
printf 'track 0\n' > "$ro/coll/nes/$ro_big/m000.cue"
for n in $(seq 1 127); do printf 'track %d\n' "$n" > "$ro/coll/nes/$ro_big/$(printf 'm%03d.bin' "$n")"; done
mkdir -p "$ro/proc/4343/fd"   # ruya-gamedata's, beside the door's
for n in 1 2 3 4 5; do : > "$ro/proc/4242/fd/$n"; done
for n in 1 2 3; do : > "$ro/proc/4343/fd/$n"; done
# What the app's fds read: name=sha1 of each member, in the order the fixture made them.
(cd "$ro/coll/nes/$ro_one" && sha1sum one.nes) | awk '{printf "%s=%s", $2, $1}' > "$ro/one.plant"
(cd "$ro/coll/nes/$ro_big" && sha1sum m*) | awk '{printf "%s%s=%s", (NR > 1 ? "," : ""), $2, $1}' > "$ro/big.plant"
realtouch="$(command -v touch)"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$ro/app.sh" <<'APPEOF'
#!/bin/bash
# The probe of app $2 (A or B): its roms flow, one phase per call: launch, go, withdrawn; with covers.json its covers flow
# (RUY-2140): launch, then open-1 and open-2 (B) or stall-1, stall-2 and stall-end (A).
d="$FAKE_HOME/.var/app/@FIXTURE_NS@.TestPlatform$2/data"; log="$d/platform.log"
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
one="$(cat "$FAKE_DIR/one.plant")"; big="$(cat "$FAKE_DIR/big.plant")"
arts() { head -n "$1" "$FAKE_DIR/arts" | paste -sd' ' -; }
ids="$(cut -d: -f1 "$FAKE_DIR/arts" | paste -sd, -)"
case "$1" in
launch)
    printf 'register ok\nheld ok \n' >> "$log"
    if [ -e "$d/covers.json" ]; then
        # Only the 32 ids and the set, with roms.nes allowed for this app, and only A told to stall.
        if ! grep -qxF "{\"ids\": \"$ids\", \"open\": \"$FAKE_BIG\", \"stall\": $([ "$2" = A ] && echo 20 || echo 0)}" "$d/covers.json" \
            || ! grep -qxF "@FIXTURE_NS@.TestPlatform$2 roms.nes" "$FAKE_DIR/allowed"; then echo listening >> "$log"; exit 0; fi
        if [ "$2" = A ]; then echo "stall ready" >> "$log"
        elif has covers_short; then echo "covers ok 31 31 $(arts 31)" >> "$log"
        else echo "covers ok 32 32 $(arts 32)" >> "$log"; fi
        exit 0
    fi
    # The probe asks only when roms.json names the ids and the record hashes (the primaries' sha1s: the file's
    # first member, the set of 128's second, after its descriptor, RUY-1530).
    if ! grep -q "\"open\": \[\"$FAKE_ONE\", \"$FAKE_BIG\"\]" "$d/roms.json" 2>/dev/null \
        || ! grep -q "\"sha1s\": \[\"${one#*=}\", \"$(echo "$big" | cut -d, -f2 | cut -d= -f2)\"\]" "$d/roms.json"; then
        echo listening >> "$log"; exit 0
    fi
    echo "request ok" >> "$log"
    if has response_none; then echo "response none" >> "$log"; else printf 'response ok %s,%s\nready\n' "$FAKE_ONE" "$FAKE_BIG" >> "$log"; fi ;;
go)
    has wrong_sha && one="one.nes=0000000000000000000000000000000000000000"
    n=128; has short_big && { big="${big%,*}"; n=127; }
    printf 'open %s ok 1 %s\nrdwr %s %s\n' "$FAKE_ONE" "$one" "$FAKE_ONE" "$(has rdwr_ok && echo ok || echo EACCES)" >> "$log"
    printf 'open %s ok %d %s\nrdwr %s EACCES\n' "$FAKE_BIG" "$n" "$big" "$FAKE_BIG" >> "$log"
    printf 'ungranted not-allowed\nmissing %s\n' "$(has missing_differs && echo not-found || echo not-allowed)" >> "$log"
    # RUY-1798, ADR-048 A33: OpenRomArt of the art lists roms.json names: the single file twice among the ids that give
    # nothing, then those alone.
    none="$FAKE_BIG,$FAKE_SET,ffffffffffffffffffffffffffffffff"
    five="$FAKE_BIG,$FAKE_ONE,$FAKE_SET,ffffffffffffffffffffffffffffffff,$FAKE_ONE"
    if grep -qF "\"art\": [\"$five\", \"$none\"]" "$d/roms.json"; then
        art="$(arts 1)"
        has art_writable && art="${art/O_RDONLY/O_RDWR}"
        has art_wrong && art="${art%:*}:0000"
        if has art_twice; then echo "art $five ok 2 2 $art $art"; else echo "art $five ok 1 1 $art"; fi >> "$log"
        if has art_none_fd; then echo "art $none ok 0 1"; elif has art_ungranted; then echo "art $none ok 1 1 $FAKE_SET:c0ffee02:O_RDONLY:0000"
        else echo "art $none ok 0 0"; fi >> "$log"
    fi
    has fd_leak && : > "$FAKE_PROC/4242/fd/99"
    has gd_fd_leak && : > "$FAKE_PROC/4343/fd/99"
    echo opened >> "$log" ;;
withdrawn)
    # Not allowed any more once the check cleared the single file's key.
    after=ok; grep -qx "rom.${one#*=}" "$FAKE_DIR/cleared" 2>/dev/null && ! has after_ok && after=not-allowed
    has heldfd_gone && one=""
    printf 'after %s\nheldfd %s\ndone\nlistening\n' "$after" "$one" >> "$log" ;;
stall-1|stall-2)
    # What the calls A does not read may do: keep the door's or ruya-gamedata's fds, end one of them.
    has stall_leak && : > "$FAKE_PROC/4242/fd/99"
    has stall_gd_leak && : > "$FAKE_PROC/4343/fd/99"
    has stall_restart && : > "$FAKE_DIR/restarted"
    echo "stalled-${1#stall-} $((20 * ${1#stall-})) ok" >> "$log" ;;
open-1|open-2)
    n="${1#open-}"
    if has stall_blocks && [ "$n" = 2 ]; then printf 'open-2 rate-limited 0 \ncovers-2 busy 0 0\n' >> "$log"
    else printf 'open-%s ok 128 %s\ncovers-%s ok 32 32 %s\n' "$n" "$big" "$n" "$(arts 32)" >> "$log"; fi ;;
stall-end)
    echo "$(has stall_silent && echo "withheld: ")drained 40 1280 ok" >> "$log" ;;
esac
APPEOF
cat > "$ro/bin/busctl" <<'SHIMEOF'
#!/bin/bash
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
[ "$2" = get-property ] && { echo 's "p1"'; exit 0; }
case "$6" in
SetPermission) if has key_refused; then echo 's "invalid-argument"'; elif ! grep -qx "$9" "$FAKE_DIR/installed" 2>/dev/null; then echo 's "failed"'
    else echo "$9 ${10}" >> "$FAKE_DIR/allowed"; echo 's "ok"'; fi ;;
ClearPermission) if has clear_refused; then echo 's "not-allowed"'; else echo "${10}" >> "$FAKE_DIR/cleared"; echo 's "ok"'; fi ;;
Launch) inst="ruya-app-ruya-p1-$8.service"; : > "$FAKE_DIR/running/$inst"; bash "$FAKE_DIR/app.sh" launch "${8: -1}"; echo "ss \"ok\" \"$inst\"" ;;
ListRunning) for f in "$FAKE_DIR/running"/*; do [ -e "$f" ] && echo "aa{sv} 1 1 \"instance\" s \"${f##*/}\""; done; exit 0 ;;
Stop) rm -f "$FAKE_DIR/running/$8"; echo 's "ok"' ;;
*) echo 's "ok"' ;;
esac
SHIMEOF
cat > "$ro/bin/touch" <<SHIMEOF
#!/bin/sh
"$realtouch" "\$@"
case "\$1" in *.TestPlatformA/data/*) app=A ;; *.TestPlatformB/data/*) app=B ;; *) exit 0 ;; esac
exec bash "\$FAKE_DIR/app.sh" "\${1##*/}" "\$app"
SHIMEOF
printf '#!/bin/sh\n[ "$1" = info ] && exit 1\n[ "$1" != install ] || printf "%%s\\n" "$@" >> "$FAKE_DIR/installed"\nexit 0\n' > "$ro/bin/flatpak"
cat > "$ro/bin/systemctl" <<'SHIMEOF'
#!/bin/sh
case "$*" in *MainPID*ruya-gamedata*) echo 4343 ;; *MainPID*) if [ -e "$FAKE_DIR/restarted" ]; then echo 5555; else echo 4242; fi ;; esac
exit 0
SHIMEOF
printf '#!/bin/sh\nexit 0\n' > "$ro/bin/ldd"
printf '#!/bin/sh\nprintf "ruya-p1:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$FAKE_HOME"\n' > "$ro/bin/getent"
# The seeder: the ids (the set's first), what its 32 covers are (the real one's lines), and a seed that plants the set of
# 128 only when asked for it.
bash "$here/vm-roms-check.sh" seedart > "$ro/arts"
printf '#!/bin/sh\ncase "$1" in seedids) [ "$2" = big ] && echo "%s %s %s" ;; seedart) cat "%s" ;; seed) [ "$2" = big ] && echo "ALL CHECKS PASSED" ;; esac\n' \
    "$ro_set" "$ro_one" "$ro_big" "$ro/arts" > "$ro/roms-check.sh"
chmod +x "$ro/bin"/*
platroms() { # FAKE_BUG in the environment
    rm -rf "$ro/work" "$ro/home/.var" "$ro/cleared" "$ro/allowed" "$ro/installed" "$ro/running" "$ro/restarted" "$ro/proc/4242/fd/99" "$ro/proc/4343/fd/99"
    mkdir -p "$ro/running"
    FAKE_DIR="$ro" FAKE_HOME="$ro/home" FAKE_PROC="$ro/proc" FAKE_ONE="$ro_one" FAKE_BIG="$ro_big" FAKE_SET="$ro_set" PLAT_WORK="$ro/work" \
        PLAT_PROC="$ro/proc" PLAT_ROMS_CHECK="$ro/roms-check.sh" PLAT_ROMS_COLL="$ro/coll" \
        RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$ro/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" roms 2>&1
}
out="$(platroms)"
for want in "GameData1 holds the seeded nes entries, one of 128 members" "the plant of $ro_big has 128 members" \
    "SetPermission rom.$(cut -d= -f2 "$ro/one.plant") for A as root: ok" "RequestRomAccess(\"hash\") from the sandbox: ok" \
    "the stored keys answer it with both entries, no card" "the door holds 5 fds after the replies, as before" \
    "ruya-gamedata holds 3 fds after the replies, as before" \
    "OpenRom $ro_one: its one member, the planted bytes" "OpenRom $ro_big: 128 members in one reply" \
    "a reopen of $ro_one's first fd for writing is refused (EACCES)" "an ungranted and a missing id answer alike: not-allowed" \
    "OpenRom $ro_one after the withdrawal: not-allowed" "the fds of the earlier OpenRom still read the planted bytes" \
    "OpenRomArt of $ro_one among a coverless, an ungranted and a missing id, asked twice: one read-only fd, the planted cover" \
    "OpenRomArt of a coverless, an ungranted and a missing id: ok, nothing and no fd" \
    "SetPermission roms.nes for B as root: ok" "OpenRomArt of 32 ids: 32 covers in one reply through xdg-dbus-proxy" \
    "the door holds 5 fds after the 32 covers, as before" "info: A sent 20 art calls of 32 covers and read no reply (its last send: ok)" \
    "the door holds 5 fds after A's unread replies (640 fds), as before" "ruya-gamedata holds 3 fds after A's unread replies (640 fds), as before" \
    "beside A's 640 unread fds B's OpenRom of the set of 128 is ok" "info: A sent 40 art calls of 32 covers and read no reply (its last send: ok)" \
    "the door holds 5 fds after A's unread replies (1280 fds), as before" "beside A's 1280 unread fds B's OpenRom of the set of 128 is ok" \
    "and its OpenRomArt of the 32 gives them all" "the door and ruya-gamedata ran on" \
    "info: the stalled A then read 40 replies with 1280 fds (ok)" "ALL CHECKS PASSED"; do
    expect_contains "platform roms: $want" "$out" "$want"
done
expect_lacks "platform roms: no FAIL when all is well" "$out" "FAIL"
expect_contains "platform roms: both keys are cleared at the end" "$(cat "$ro/cleared")" "rom.$(cut -d, -f2 "$ro/big.plant" | cut -d= -f2)"
[ "$(grep -cx roms.nes "$ro/cleared")" = 2 ] && pass "platform roms: roms.nes is cleared for A and for B" || fail "platform roms: roms.nes cleared $(grep -cx roms.nes "$ro/cleared") times, want 2"
[ -z "$(ls -A "$ro/running")" ] && pass "platform roms: A and B are stopped at the end" || fail "platform roms: still running: $(ls "$ro/running" | tr '\n' ' ')"
out="$(FAKE_BUG=stall_silent platroms)"
expect_contains "platform roms: a stalled app that writes no more is an info line" "$out" "info: the stalled A wrote no more: "
expect_contains "platform roms: and no failure" "$out" "ALL CHECKS PASSED"
for case in "key_refused:FAIL: SetPermission rom." "response_none:FAIL: the hash request's answer: 'response none'" \
    "wrong_sha:FAIL: OpenRom of $ro_one: 'open $ro_one ok 1 one.nes=0000" "short_big:FAIL: OpenRom of $ro_big: 'open $ro_big ok 127 " \
    "rdwr_ok:FAIL: a reopen of $ro_one's first fd for writing: 'rdwr $ro_one ok'" \
    "missing_differs:FAIL: the ungranted and the missing id: 'ungranted not-allowed missing not-found '" \
    "fd_leak:FAIL: the door's fds: 5 before, 6 after the replies" "gd_fd_leak:FAIL: ruya-gamedata's fds: 3 before, 4 after the replies" "clear_refused:FAIL: ClearPermission rom." \
    "after_ok:FAIL: OpenRom of $ro_one after the withdrawal: 'after ok'" "heldfd_gone:FAIL: the held fds after the withdrawal: 'heldfd '" \
    "art_writable:$ro_one ok 1 1 $ro_one:c0ffee02:O_RDWR:" "art_wrong:$ro_one ok 1 1 $ro_one:c0ffee02:O_RDONLY:0000'" \
    "art_twice:FAIL: OpenRomArt of the five: 'art $ro_big,$ro_one," "art_none_fd:FAIL: OpenRomArt of the coverless, the ungranted and the missing id: '" \
    "art_ungranted:FAIL: OpenRomArt of the coverless, the ungranted and the missing id: '" \
    "covers_short:FAIL: OpenRomArt of the 32: 'covers ok 31 31 " "stall_leak:FAIL: the door's fds: 5 before, 6 after A's unread replies (640 fds)" \
    "stall_gd_leak:FAIL: ruya-gamedata's fds: 3 before, 4 after A's unread replies (640 fds)" \
    "stall_blocks:FAIL: B's OpenRom beside A's 1280 unread fds: 'open-2 rate-limited 0 " "stall_blocks:FAIL: B's OpenRomArt beside A's 1280 unread fds: 'covers-2 busy" \
    "stall_restart:FAIL: a service was restarted: the door 4242, now 5555"; do
    out="$(FAKE_BUG="${case%%:*}" platroms)"
    expect_contains "platform roms: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform roms: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done

#@@ shared sample-fake
# The fake tools of the one-app sample fixtures (rom-reader, chip8): sample_fake_tools <fixture folder> writes its bin/
# (a fake busctl for Session1's Launch, ListRunning and Stop and the shell's ListAccessRequests and AnswerAccess, and
# flatpak, systemctl, ldd and getent that do nothing). The app is the caller's FAKE_APP; the fixture's app.sh plays the
# sample, FAKE_BUG breaks one fact.
sample_fake_tools() {
    local d="$1"
cat > "$d/bin/busctl" <<'SHIMEOF'
#!/bin/bash
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
[ "$2" = get-property ] && { echo 's "p1"'; exit 0; }
inst=ruya-app-ruya-p1-$FAKE_APP.service
req=0123456789abcdef0123456789abcdef
case "$6" in
Launch) : > "$FAKE_DIR/running"; bash "$FAKE_DIR/app.sh" launch; echo "ss \"ok\" \"$inst\"" ;;
ListAccessRequests) if has no_listed; then echo 'saa{sv} "ok" 0'; else echo "saa{sv} \"ok\" 1 4 \"request\" s \"$req\" \"profile\" s \"p1\" \"app\" s \"$FAKE_APP\" \"scope\" s \"pick\""; fi ;;
AnswerAccess)
    echo "$7 $8 $9 ${10} ${11}" >> "$FAKE_DIR/answers"
    if has answer_refused || [ "$8" != "$req" ]; then echo 's "invalid-argument"'; else bash "$FAKE_DIR/app.sh" answer; echo 's "ok"'; fi ;;
ListRunning) if [ -e "$FAKE_DIR/running" ]; then echo "aa{sv} 1 1 \"instance\" s \"$inst\""; else echo 'aa{sv} 0'; fi ;;
Stop) rm -f "$FAKE_DIR/running"; echo 's "ok"' ;;
*) echo 's "ok"' ;;
esac
SHIMEOF
printf '#!/bin/sh\n[ "$1" = info ] && exit 1\nexit 0\n' > "$d/bin/flatpak"
printf '#!/bin/sh\nexit 0\n' > "$d/bin/systemctl"
printf '#!/bin/sh\nexit 0\n' > "$d/bin/ldd"
printf '#!/bin/sh\nprintf "ruya-p1:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$FAKE_HOME"\n' > "$d/bin/getent"
}

#@@ section platform-rom-reader uses sample-fake
# RUY-1308: vm-platform-check.sh rom-reader (ADR-048 A11 point 7): the sample as a Flatpak reads the seeded set it was
# picked. A fake collection with the seeder's two-disc set, a fake busctl (Session1's Launch and Stop, the shell's
# ListAccessRequests and AnswerAccess) and the sample: launched, it writes its request line; answered, it writes what
# the real rom-reader prints, read from the plant. FAKE_BUG breaks one fact.
echo "== vm-platform-check.sh rom-reader: the sample reads a picked set in a sandbox (RUY-1308) =="
rr="$tmp/platrr"; mkdir -p "$rr/bin" "$rr/home"
rr_set=c0ffee00000000000000000000000016; rr_one=c0ffee00000000000000000000000017
mkdir -p "$rr/coll/nes/$rr_set" "$rr/coll/nes/$rr_one"
for m in set.m3u d1.cue d1.bin d2.cue d2.bin; do echo "bytes of $m" > "$rr/coll/nes/$rr_set/$m"; done
echo "one cart" > "$rr/coll/nes/$rr_one/one.nes"
printf '#!/bin/sh\necho the sample\n' > "$rr/rom-reader"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$rr/app.sh" <<'APPEOF'
#!/bin/bash
# The sample's output, one phase per call: launch (its request), answer (what it read).
d="$FAKE_HOME/.var/app/@FIXTURE_NS@.TestRomReader/data"; log="$d/platform.log"; mkdir -p "$d"
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
set="$FAKE_SET"; dir="$FAKE_DIR/coll/nes/$set"
case "$1" in
launch)
    if has no_request; then echo "RequestRomAccess: not-allowed" >> "$log"; else echo "RequestRomAccess: ok" >> "$log"; fi ;;
answer)
    if has cancelled; then printf 'RomAccessResponse: cancelled\nno ROM: the player gave none\n' >> "$log"; exit 0; fi
    printf 'RomAccessResponse: ok\nListRoms(held): ok, 1 entries\nOpenRom %s: ok\n' "$set" >> "$log"
    for m in set.m3u d1.cue d1.bin d2.cue d2.bin; do
        has short_set && [ "$m" = d2.bin ] && continue
        sha="$(sha1sum "$dir/$m" | cut -d' ' -f1)"
        has wrong_sha && [ "$m" = d1.bin ] && sha=0000000000000000000000000000000000000000
        if has not_record && [ "$m" = d2.cue ]; then
            echo "member $m: $(wc -c < "$dir/$m" | tr -d ' ') bytes, sha1 $sha, NOT as the record says" >> "$log"
        else
            echo "member $m: $(wc -c < "$dir/$m" | tr -d ' ') bytes, sha1 $sha, as the record says" >> "$log"
        fi
    done
    first=set.m3u; has primary_path && first=d1.bin
    echo "open this: /run/user/1001/ruya-roms/$set/$first" >> "$log"
    for m in set.m3u d1.cue d1.bin d2.cue d2.bin; do
        has short_set && [ "$m" = d2.bin ] && continue
        if has folder_bad && [ "$m" = d1.bin ]; then echo "through the folder: $m does not read as its fd" >> "$log"
        else echo "through the folder: $m reads as its fd" >> "$log"; fi
    done
    has no_done || echo done >> "$log" ;;
esac
APPEOF
sample_fake_tools "$rr"
# The seeder: the ids (the set's first) and a seed that plants without big; clean as on the guest.
printf '#!/bin/sh\ncase "$1" in seedids) [ -z "$2" ] && echo "%s %s" ;; seed) [ -z "$2" ] && echo "ALL CHECKS PASSED" ;; esac\nexit 0\n' \
    "$rr_set" "$rr_one" > "$rr/roms-check.sh"
chmod +x "$rr/bin"/* "$rr/rom-reader"
platrr() { # FAKE_BUG in the environment; $1: the sample's binary (default the fake one)
    rm -rf "$rr/work" "$rr/home/.var" "$rr/running" "$rr/answers"
    # vmt-wait: RUY-2050 platform-rom-reader: the sample's lines and its request are awaited 2 s, not on their event or a sentinel
    FAKE_APP=${fixture_ns}.TestRomReader FAKE_DIR="$rr" FAKE_HOME="$rr/home" FAKE_SET="$rr_set" PLAT_WORK="$rr/work" PLAT_RR_WAIT=2 PLAT_C8_WAIT=2 PLAT_ROM_READER="${1:-$rr/rom-reader}" \
        PLAT_ROMS_CHECK="$rr/roms-check.sh" PLAT_ROMS_COLL="$rr/coll" \
        RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$rr/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" rom-reader 2>&1
}
out="$(platrr)"
d1sha="$(sha1sum "$rr/coll/nes/$rr_set/d1.bin" | cut -d' ' -f1)"
for want in "GameData1 holds the seeded nes entries" "the rom-reader fixture is built" "Launch rom-reader: ok" \
    "RequestRomAccess(\"pick\") from the sandbox: ok" "ListAccessRequests as the shell names the request (rom-reader)" \
    "AnswerAccess once $rr_set (rom-reader): ok" "RomAccessResponse: ok" \
    "member d1.bin: 16 bytes, sha1 $d1sha, as the record says" "d2.bin opens by its name next to the path" \
    "the seeded set has its five members" "the path to open is the m3u's link in the app's runtime folder" \
    "rom-reader is done" "ALL CHECKS PASSED"; do
    expect_contains "platform rom-reader: $want" "$out" "$want"
done
expect_lacks "platform rom-reader: no FAIL when all is well" "$out" "FAIL"
expect_contains "platform rom-reader: the answer is once, with the set alone" "$(cat "$rr/answers")" "ssas 0123456789abcdef0123456789abcdef once 1 $rr_set"
[ ! -e "$rr/running" ] && pass "platform rom-reader: the app is stopped at the end" || fail "platform rom-reader: the app is left running"
for case in "no_request:FAIL: RequestRomAccess from the sandbox: 'RequestRomAccess: not-allowed'" \
    "no_listed:FAIL: the app (rom-reader) asked for nothing" \
    "answer_refused:FAIL: AnswerAccess once $rr_set (rom-reader): s \"invalid-argument\"" \
    "cancelled:FAIL: RomAccessResponse: 'RomAccessResponse: cancelled'" \
    "wrong_sha:FAIL: rom-reader on d1.bin: 'member d1.bin: 16 bytes, sha1 0000" \
    "not_record:FAIL: a member is not as its record says" \
    "folder_bad:FAIL: through the folder, d1.bin: 'through the folder: d1.bin does not read as its fd'" \
    "short_set:FAIL: rom-reader on d2.bin: '', want" \
    "primary_path:FAIL: the path to open: 'open this: /run/user/1001/ruya-roms/$rr_set/d1.bin'" \
    "no_done:FAIL: rom-reader did not finish"; do
    out="$(FAKE_BUG="${case%%:*}" platrr)"
    expect_contains "platform rom-reader: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform rom-reader: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
out="$(platrr "$rr/none"; echo "exit $?")"
expect_contains "platform rom-reader: without the built sample it is SKIPPED with the build command" "$out" "SKIPPED: no rom-reader at $rr/none: build it in FedoraLinux-44"
expect_contains "platform rom-reader: without the built sample it exits 2" "$out" "exit 2"

#@@ section platform-chip8 uses sample-fake
# RUY-1534: vm-platform-check.sh chip8 (ADR-048 A11): the sample (an emulator) as a Flatpak plays the test ROM it is
# picked, headless for 60 frames, and restores its save when it is started again. The ROM is made on the "guest" from the
# sample's own text (the repository's samples/chip8/rom/test.ch8.hex, 418 bytes). A fake collection that vm-roms-check.sh
# seed chip8 plants into, a fake busctl (Session1's Launch and Stop, the shell's ListAccessRequests and AnswerAccess) and
# the sample: started, it prints nothing; answered, it prints what the real one prints (ROM, save, hash) for the frames
# the run script reads from the data folder (60, or 0 once the check wrote it). FAKE_BUG breaks one fact.
echo "== vm-platform-check.sh chip8: the sample plays a picked ROM and restores its save in a sandbox (RUY-1534) =="
c8="$tmp/platc8"; mkdir -p "$c8/bin" "$c8/home" "$c8/coll"
c8_id=c0ffee$(printf '%026x' 29)
c8_hex="$here/../samples/chip8/rom/test.ch8.hex"
printf '#!/bin/sh\necho the sample\n' > "$c8/chip8"
printf '12 0A ; too short to be the test ROM\n' > "$c8/short.hex"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$c8/app.sh" <<'APPEOF'
#!/bin/bash
# The sample's output, one phase per call: launch (nothing yet), answer (what it played).
d="$FAKE_HOME/.var/app/@FIXTURE_NS@.TestChip8/data"; log="$d/platform.log"; mkdir -p "$d"
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
id="$FAKE_ID"; slot="$d/saves/$id.state"; frames=60
[ -f "$d/frames" ] && read -r frames < "$d/frames"
case "$1" in
launch) : ;;
answer)
    has cancelled && { printf 'chip8: The player gave no game.\n' >> "$log"; exit 0; }
    echo "Register: ok" >> "$log"
    echo "ROM $id: $(wc -c < "$FAKE_DIR/coll/chip8/$id/test.ch8" | tr -d ' ') bytes" >> "$log"
    if [ -f "$slot" ] && ! has no_restore; then echo "save: restored $slot" >> "$log"
    else echo "save: none, a new game ($slot)" >> "$log"; fi
    hash=c22c935b; has wrong_hash && hash=deadbeef
    n=$frames; has wrong_frames && n=$((frames - 1))
    echo "display hash: $hash after $n frames" >> "$log"
    echo "done, saving" >> "$log"
    if has no_save; then echo "chip8: cannot save to $slot: Read-only file system" >> "$log"
    else mkdir -p "$d/saves"; : > "$slot"; echo "saved $slot (quit)" >> "$log"; fi ;;
esac
APPEOF
sample_fake_tools "$c8"
# The seeder: the entry's id, and a seed chip8 that plants the ROM it is given as the collection's one chip8 entry.
cat > "$c8/roms-check.sh" <<SEEDEOF
#!/bin/sh
case "\$1 \$2" in
"seedids chip8") echo "$c8_id" ;;
"seed chip8") [ -f "\$3" ] || { echo "FAIL: no ROM at '\$3'"; exit 1; }
    mkdir -p "$c8/coll/chip8/$c8_id" && cp "\$3" "$c8/coll/chip8/$c8_id/test.ch8" && echo "ALL CHECKS PASSED" ;;
esac
exit 0
SEEDEOF
chmod +x "$c8/bin"/* "$c8/chip8"
platc8() { # FAKE_BUG in the environment; $1: the sample's binary (default the fake one), $2: the ROM's text (default the repository's)
    rm -rf "$c8/work" "$c8/home/.var" "$c8/running" "$c8/answers" "$c8/coll/chip8"
    # STALE=1: an earlier run died and left its save and a frame count of 0 in the app's data folder.
    if [ -n "${STALE:-}" ]; then
        mkdir -p "$c8/home/.var/app/${fixture_ns}.TestChip8/data/saves"
        : > "$c8/home/.var/app/${fixture_ns}.TestChip8/data/saves/$c8_id.state"; echo 0 > "$c8/home/.var/app/${fixture_ns}.TestChip8/data/frames"
    fi
    # vmt-wait: RUY-2050 platform-chip8: the sample's lines are awaited 2 s, not on their event or a sentinel
    FAKE_APP=${fixture_ns}.TestChip8 FAKE_DIR="$c8" FAKE_HOME="$c8/home" FAKE_ID="$c8_id" PLAT_WORK="$c8/work" PLAT_C8_WAIT=2 PLAT_CHIP8="${1:-$c8/chip8}" \
        PLAT_CHIP8_HEX="${2:-$c8_hex}" PLAT_ROMS_CHECK="$c8/roms-check.sh" \
        RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$c8/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" chip8 2>&1
}
out="$(platc8)"
for want in "the test ROM is 418 bytes, made from its text" "GameData1 holds the chip8 entry" "the chip8 fixture is built" "chip8 installed" \
    "Launch chip8 (first): ok" "ListAccessRequests as the shell names the request (first)" "AnswerAccess once $c8_id (first): ok" \
    "PASS: Register: ok" "PASS: ROM $c8_id: 418 bytes" "PASS: save: none, a new game" "PASS: display hash: c22c935b after 60 frames" \
    "the save is written under its own data folder" "Launch chip8 (restart): ok" "AnswerAccess once $c8_id (restart): ok" \
    "PASS: display hash: c22c935b after 0 frames" "the save is restored" "ALL CHECKS PASSED"; do
    expect_contains "platform chip8: $want" "$out" "$want"
done
expect_lacks "platform chip8: no FAIL when all is well" "$out" "FAIL"
expect_contains "platform chip8: the answer is once, with the entry alone" "$(cat "$c8/answers")" \
    "ssas 0123456789abcdef0123456789abcdef once 1 $c8_id"
[ "$(wc -l < "$c8/answers" | tr -d ' ')" = 2 ] && pass "platform chip8: the shell answered twice, one pick each start" || fail "platform chip8: answers: $(cat "$c8/answers")"
[ ! -e "$c8/running" ] && pass "platform chip8: the app is stopped at the end" || fail "platform chip8: the app is left running"
[ ! -e "$c8/home/.var/app/${fixture_ns}.TestChip8" ] && pass "platform chip8: the app's data folder is removed at the end" || fail "platform chip8: its data folder is left: $(ls -R "$c8/home/.var" 2>&1 | tr '\n' ' ')"
# A save and a frame count of 0 left by an earlier run must not turn the first start into a restore of 0 frames.
out="$(STALE=1 platc8)"
expect_contains "platform chip8: a stale save and frame count are removed at the start" "$out" "PASS: display hash: c22c935b after 60 frames"
expect_contains "platform chip8: a stale save does not make the first start a restore" "$out" "PASS: save: none, a new game"
expect_contains "platform chip8: with stale data it ends passed" "$out" "ALL CHECKS PASSED"
for case in "no_listed:FAIL: the app (first) asked for nothing" \
    "answer_refused:FAIL: AnswerAccess once $c8_id (first): s \"invalid-argument\"" \
    "cancelled:FAIL: the first run of chip8 has no 'Register: ok'" \
    "wrong_hash:FAIL: the first run of chip8 has no 'display hash: c22c935b after 60 frames'" \
    "wrong_frames:FAIL: the first run of chip8 has no 'display hash: c22c935b after 60 frames'" \
    "no_save:FAIL: chip8 did not save under saves/$c8_id.state" \
    "no_restore:FAIL: chip8 did not restore its save: save: none, a new game"; do
    out="$(FAKE_BUG="${case%%:*}" platc8)"
    expect_contains "platform chip8: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform chip8: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
out="$(platc8 "" "$c8/short.hex")"
expect_contains "platform chip8: a ROM that is not 418 bytes FAILs before anything runs" "$out" "FAIL: the test ROM made from $c8/short.hex is '2' bytes, want 418"
out="$(platc8 "$c8/none"; echo "exit $?")"
expect_contains "platform chip8: without the built sample it is SKIPPED with the build command" "$out" "SKIPPED: no chip8 at $c8/none: build it in FedoraLinux-44"
expect_contains "platform chip8: without the built sample it exits 2" "$out" "exit 2"
out="$(platc8 "" "$c8/none.hex"; echo "exit $?")"
expect_contains "platform chip8: without the ROM's text it is SKIPPED, naming the file to copy" "$out" "SKIPPED: no test ROM text at $c8/none.hex: copy samples/chip8/rom/test.ch8.hex"
expect_contains "platform chip8: without the ROM's text it exits 2" "$out" "exit 2"

#@@ shared rom-door-fake
# The ROM-door sample for the sections play-rom-door and play-rom-tile: a package zip of its shape, a fake chip8, the
# libraries a fake ldd names, the source folder made of them (rdpkg), its wrapper run on the host (rdrun, its log $rdlog)
# and the judge of that log (rdjudge).
rd="$tmp/romdoor"; mkdir -p "$rd/bin" "$rd/libs"
python3 - "$rd/in.zip" <<'PY'
import json, sys, zipfile
m = {"format": 1, "id": "org.example.hellorecomp", "build": 1, "name": {"en": "Hello"},
     "run": {"runner": "native", "command": ["${payload}/chip8", "--rom", "${rom}"], "cwd": "${payload}"},
     "requires": {"rom": [{"system": "chip8", "name": {"en": "Old"}, "dumps": [{"sha1": "8" * 40, "size": 418}]}]},
     "permissions": {"network": False}, "art": {"icon": "art/icon.png"}}
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("play.json", json.dumps(m))
    z.writestr("art/icon.png", b"PNG")
PY
# A fake chip8 that does what samples/chip8/src/main.c does with this command line: `--rom PATH` opens no bus (no
# Register line), reads the file (else one line, exit 1) and names the ROM by its CRC-32; --pick with --rom is usage,
# exit 2; without --rom it registers. It adds its arguments for the case below.
cat > "$rd/chip8" <<'CHIPEOF'
#!/bin/sh
rom=""; pick=""; args="$*"
while [ $# -gt 0 ]; do [ "$1" = --rom ] && rom="$2"; [ "$1" = --pick ] && pick=1; shift; done
echo "ARGS: $args"
[ -n "$rom" ] && [ -n "$pick" ] && { echo "usage: --rom PATH goes with neither --pick nor --held" >&2; exit 2; }
if [ -z "$rom" ]; then echo "Register: ok"; exit 0; fi
python3 -I -c 'import sys, zlib; b = open(sys.argv[1], "rb").read(); print("ROM %08x%s: %d bytes" % (zlib.crc32(b), "0" * 24, len(b)))' "$rom" 2>/dev/null \
    || { echo "chip8: cannot read $rom" >&2; exit 1; }
CHIPEOF
printf 'libsdl\n' > "$rd/libs/libSDL3.so.0.2.10"
# The fake loader: ld.so --library-path <dir> <program> <args...> runs the program.
printf '#!/bin/sh\nshift 2\nexec "$@"\n' > "$rd/libs/ld-linux-x86-64.so.2"
cat > "$rd/bin/ldd" <<LDDEOF
#!/bin/sh
printf '\tlinux-vdso.so.1 (0x00007ffc00000000)\n'
printf '\tlibSDL3.so.0 => $rd/libs/libSDL3.so.0.2.10 (0x00007f0000000000)\n'
printf '\t$rd/libs/ld-linux-x86-64.so.2 (0x00007f0000001000)\n'
LDDEOF
chmod +x "$rd/bin/ldd" "$rd/chip8"
rdpkg() { PATH="$rd/bin:$PATH" bash "$here/vm-play-check.sh" rompkg "$rd/in.zip" "$rd/out" org.example.x_romdoor "$rd/chip8" "$@"; }
rdrun() { mkdir -p "$rd/xdg"; XDG_DATA_HOME="$rd/xdg" sh "$rd/out/payload/run" "$@"; }
rdlog="$rd/xdg/platform.log"
rdjudge() { bash "$here/vm-play-check.sh" romlogjudge "$rdlog" "${1:-$rd/rom.bin}" 2>&1; }

#@@ section play-rom-door uses rom-door-fake
# RUY-1937, RUY-1973: vm-play-check.sh rom-door (ADR-039 amendment). The source folder it builds (rompkg) from the sample's
# package zip, a fake chip8 and the libraries a fake ldd names; the wrapper (payload/run) run on the host with a fake
# loader and chip8 (it passes --rom on and logs the sha1 of the fd); the judges of the port's log and of state.json with
# a bug variant each (no fd, no --rom, another sha1, no code, another code); the one system-bus line it expects is the
# trust crate's golden grant; the parse of `flatpak info --show-permissions` keeps that line; without the sample, its ROM
# text or its package it is SKIPPED.
echo "== vm-play-check.sh rom-door: the ROM-door sample as a .play, requires.rom and the door's one line (RUY-1937, RUY-1973) =="
rdjson() { python3 -c 'import json, sys; m = json.load(open(sys.argv[1], encoding="utf-8")); r = m.get("requires"); print(m["id"], m["run"]["command"], r and [d["sha1"] for d in r["rom"][0]["dumps"]])' "$rd/out/play.json" 2>&1; }
if rdpkg; then pass "rompkg: the folder is written"; else fail "rompkg: status $?"; fi
got="$(rdjson)"
[ "$got" = "org.example.x_romdoor ['\${payload}/run', '--rom', '\${rom}'] ['$(printf '8%.0s' $(seq 40))']" ] \
    && pass "rompkg: the id set, the sample's own command with payload/run as its first element, the sample's own requires" || fail "rompkg without an argument: '$got'"
[ -f "$rd/out/art/icon.png" ] && [ ! -e "$rd/out/play.files" ] \
    && pass "rompkg: the sample's art is kept, no table is carried" || fail "rompkg: $(cd "$rd/out" && find . -type f | sort | tr '\n' ' ')"
cmp -s "$rd/chip8" "$rd/out/payload/chip8" && [ "$(cat "$rd/out/payload/lib/libSDL3.so.0")" = libsdl ] && cmp -s "$rd/libs/ld-linux-x86-64.so.2" "$rd/out/payload/lib/ld-linux-x86-64.so.2" \
    && pass "rompkg: chip8, each library under the name it is loaded by, and the loader are in payload/" || fail "rompkg payload: $(cd "$rd/out/payload" && find . -type f | sort | tr '\n' ' ')"
[ ! -e "$rd/out/libs" ] && pass "rompkg: its list of libraries is not left in the package" || fail "rompkg left its list of libraries"
rdpkg none || fail "rompkg none: status $?"
got="$(rdjson)"
[ "$got" = "org.example.x_romdoor ['\${payload}/run'] None" ] && pass "rompkg none: no requires and no \${rom} in the command (build 1)" || fail "rompkg none: '$got'"
want='{"rom": [{"system": "chip8", "name": {"en": "T"}, "dumps": [{"sha1": "'"$(printf 'a%.0s' $(seq 40))"'", "size": 418}]}]}'
rdpkg "$want" || fail "rompkg with requires: status $?"
got="$(rdjson)"
[ "$got" = "org.example.x_romdoor ['\${payload}/run', '--rom', '\${rom}'] ['$(printf 'a%.0s' $(seq 40))']" ] \
    && pass "rompkg: with requires JSON it is the manifest's requires, as given (vm-library-check.sh romlink)" || fail "rompkg with requires: '$got'"
# The wrapper, run as the guest runs it: the command's arguments reach chip8 unchanged, the sha1 of the fd is logged first.
rdpkg || fail "rompkg again: status $?"
printf 'a test rom\n' > "$rd/rom.bin"
rdsha="$(sha1sum "$rd/rom.bin" | cut -d' ' -f1)"
rdrun --rom /proc/self/fd/9 9< "$rd/rom.bin"
grep -qxF 'ARGS: --rom /proc/self/fd/9 --headless 60' "$rdlog" \
    && pass "payload/run passes --rom <fd path> on to chip8 unchanged, adding only --headless 60" || fail "payload/run's chip8 got: $(grep ARGS "$rdlog")"
expect_contains "payload/run: sha1 of the fd and chip8 --rom's ROM line are what the judge wants" "$(rdjudge)" "PASS: rom_log_judge"
grep -q '^Register' "$rdlog" && fail "the fake chip8 registers with --rom: the real one opens no bus" || pass "with --rom there is no Register line (chip8 opens no bus)"
printf 'a test roM\n' > "$rd/other.bin"
expect_contains "romlogjudge: another sha1 FAILs" "$(rdjudge "$rd/other.bin")" "FAIL: the port's ROM has sha1 $rdsha, want"
cp "$rdlog" "$rd/good.log"
sed -i 's/: 11 bytes$/: 99 bytes/' "$rdlog"
expect_contains "romlogjudge: another byte count FAILs" "$(rdjudge)" "FAIL: the port's log has no 'ROM "
cp "$rd/good.log" "$rdlog"
sed -i 's/^ROM [0-9a-f]*:/ROM entry1:/' "$rdlog"
expect_contains "romlogjudge: a ROM named by an entry id instead of its CRC-32 FAILs" "$(rdjudge)" "FAIL: the port's log has no 'ROM "
rdrun --rom /proc/self/fd/9
expect_contains "romlogjudge: an fd that is not open (no fd) FAILs" "$(rdjudge)" "FAIL: the wrapper logged no sha1 of --rom"
rdrun
expect_contains "payload/run: without arguments chip8 asks for a pick" "$(cat "$rdlog")" "ARGS: --pick --headless 60"
expect_contains "romlogjudge: a start with no --rom argument FAILs" "$(rdjudge)" "FAIL: the wrapper logged no sha1 of --rom"
rdrun --rom "$rd/rom.bin"
expect_contains "romlogjudge: a plain file instead of an inherited fd FAILs" "$(rdjudge)" "FAIL: the --rom argument is not an inherited fd"
expect_contains "romlogjudge: no log FAILs" "$(bash "$here/vm-play-check.sh" romlogjudge "$rd/none.log" "$rd/rom.bin" 2>&1)" "FAIL: no log at $rd/none.log"
rdstate() { bash "$here/vm-play-check.sh" romstatejudge "$@" 2>&1; }
printf '{"format": 1, "launch_failed": {"code": "launch.rom_cancelled"}}\n' > "$rd/state-ok.json"
printf '{"format": 1, "launch_failed": null}\n' > "$rd/state-none.json"
printf '{"format": 1, "launch_failed": {"code": "launch.rom_failed"}}\n' > "$rd/state-other.json"
expect_contains "romstatejudge: launch_failed launch.rom_cancelled passes" "$(rdstate "$rd/state-ok.json" launch.rom_cancelled)" "PASS: rom_state_judge"
expect_contains "romstatejudge: no code written FAILs" "$(rdstate "$rd/state-none.json" launch.rom_cancelled)" "FAIL: launch_failed is null, want"
expect_contains "romstatejudge: another code FAILs" "$(rdstate "$rd/state-other.json" launch.rom_cancelled)" "FAIL: launch_failed is {\"code\": \"launch.rom_failed\"}, want"
expect_contains "romstatejudge: no state file FAILs" "$(rdstate "$rd/none.json" launch.rom_cancelled)" "FAIL: no readable $rd/none.json"
# Session1's signals as `busctl --json=short monitor` writes them: <member> then its arguments, for play.x.
rdsig() { local m="$1"; shift; printf '{"type":"signal","member":"%s","payload":{"data":[%s]}}\n' "$m" "$*"; }
rdfail() { bash "$here/vm-play-check.sh" launchfailjudge "$rd/signals.log" play.x i1 launch.rom_cancelled 2>&1; }
rdwhy() { rdsig LaunchFailed '"i1","play.x","launch.rom_cancelled"'; }
rdgone() { rdsig AppExited "\"i1\",\"play.x\",-1,\"$1\""; }
{ rdwhy; rdgone launch-failed; } > "$rd/signals.log"
expect_contains "launchfailjudge: LaunchFailed directly before AppExited launch-failed passes" "$(rdfail)" "PASS: launch_failed_judge"
rdgone launch-failed > "$rd/signals.log"
expect_contains "launchfailjudge: no LaunchFailed FAILs" "$(rdfail)" "FAIL: want LaunchFailed launch.rom_cancelled then AppExited launch-failed"
{ rdgone launch-failed; rdwhy; } > "$rd/signals.log"
expect_contains "launchfailjudge: LaunchFailed after AppExited FAILs" "$(rdfail)" "FAIL: want LaunchFailed"
{ rdwhy; rdgone quit; } > "$rd/signals.log"
expect_contains "launchfailjudge: AppExited with another reason FAILs" "$(rdfail)" "FAIL: want LaunchFailed"
# The sample and the check cannot drift: the sample's requires.rom is the 418-byte ROM chip8's text makes (c8_rom's recipe).
python3 -I -c 'import hashlib, json, re, sys
rom = bytes.fromhex(re.sub(r";[^\n]*", "", open(sys.argv[1], encoding="utf-8").read()))
need = json.load(open(sys.argv[2], encoding="utf-8"))["requires"]["rom"][0]
got = [(d["sha1"], d["size"]) for d in need["dumps"]]
sys.exit(0 if need["system"] == "chip8" and got == [(hashlib.sha1(rom).hexdigest(), len(rom))] else 1)' \
    "$here/../samples/chip8/rom/test.ch8.hex" "$here/../samples/hello-recomp/package/play.json" \
    && pass "samples/hello-recomp's requires.rom is the ROM samples/chip8/rom/test.ch8.hex makes (sha1 and size)" || fail "samples/hello-recomp/package/play.json's requires.rom is not the test ROM"
grep -q '"--rom"' "$here/../samples/hello-recomp/package/play.json" && grep -q 'printf("ROM %s: %zu bytes\\n"' "$here/../samples/chip8/src/main.c" \
    && grep -q '"no system bus: running without lifecycle events\\n"' "$here/../samples/chip8/src/main.c" \
    && grep -q '"no Platform service: running without lifecycle events\\n"' "$here/../samples/chip8/src/main.c" && grep -q '"--pick"' "$here/../samples/chip8/src/main.c" \
    && grep -qF '"%08x%024x", (unsigned)chip8_crc32(rom->bytes, rom->len), 0u)' "$here/../samples/chip8/src/main.c" \
    && pass "rom-door reads the lines samples/chip8 prints (ROM, no system bus, no Platform service) and starts it with options it has" || fail "rom-door and samples/chip8 disagree on an option or a line"
# The line the check wants is the one the trust crate grants for requires.rom (its golden file), and the parse keeps it.
line="$(sed -n "s/^ROM_DOOR_LINE='\(.*\)'$/\1/p" "$here/vm-play-check.sh")"
grep -qxF "requires.rom= => $line" "$here/../services/ruya-play-trust/tests/golden/permission-grants.txt" \
    && pass "rom-door wants the golden grant of requires.rom: $line" || fail "rom-door's ROM_DOOR_LINE '$line' is not the golden grant of requires.rom"
got="$(printf '[Context]\nshared=ipc;\n\n[System Bus Policy]\norg.ruyaos.Platform1=talk\n' | bash "$here/vm-play-check.sh" parse perms | tr -d '\r' | grep '^\[System Bus Policy\]')"
[ "$got" = "$line" ] && pass "parse perms reads the door's line as rom-door compares it" || fail "parse perms of the door's section: '$got'"
out="$(PLAY_CHIP8="$rd/none" bash "$here/vm-play-check.sh" rom-door 2>&1; echo "exit $?")"
expect_contains "rom-door: without the built sample it is SKIPPED with the build command" "$out" "SKIPPED: no chip8 at $rd/none: build it in FedoraLinux-44"
expect_contains "rom-door: without the built sample it exits 2" "$out" "exit 2"
chmod +x "$rd/chip8"
out="$(PLAY_CHIP8="$rd/chip8" PLAY_CHIP8_HEX="$rd/none.hex" bash "$here/vm-play-check.sh" rom-door 2>&1; echo "exit $?")"
expect_contains "rom-door: without the ROM's text it is SKIPPED, naming the file to copy" "$out" "SKIPPED: no test ROM text at $rd/none.hex: copy samples/chip8/rom/test.ch8.hex"
expect_contains "rom-door: without the ROM's text it exits 2" "$out" "exit 2"
printf '12 0A\n' > "$rd/test.hex"
out="$(PLAY_CHIP8="$rd/chip8" PLAY_CHIP8_HEX="$rd/test.hex" PLAY_ROMPKG="$rd/none.zip" bash "$here/vm-play-check.sh" rom-door 2>&1; echo "exit $?")"
expect_contains "rom-door: without the sample's package it is SKIPPED, naming how to make it" "$out" "SKIPPED: no sample package at $rd/none.zip: zip samples/hello-recomp/package"
expect_contains "rom-door: without the sample's package it exits 2" "$out" "exit 2"

#@@ section play-romport uses rom-door-fake
# RUY-1820: vm-play-check.sh romport, rom-door's port left installed for vm-roms-check.sh default-app. rom_port and what it
# calls, as the file has them, over fakes of Play1's calls (they log to $rp/log): an install replaces an older copy and leaves
# developer mode and the check's files as they were, also when the job fails; without its parts it is SKIPPED.
echo "== vm-play-check.sh romport: rom-door's port left installed, and removed (RUY-1820) =="
rp="$tmp/romport"; mkdir -p "$rp/bin"
rp_id=org.example.hellorecomp_defaultapp
printf '#!/bin/sh\n# ruya-pack build <dir> -o <file>\n[ -f "$2/play.json" ] && [ -x "$2/payload/run" ] && cp "$2/play.json" "$4"\n' > "$rp/bin/ruya-pack"; chmod +x "$rp/bin/ruya-pack"
{
    cat <<'FAKEEOF'
call() { [ "$1" = GetDeveloperMode ] && echo false; }
parse() { cat; }
dev_mode() { echo "dev_mode $1" >> "$rp/log"; }
remove_app() { echo "remove_app $1" >> "$rp/log"; case ",${FAKE_BUG:-}," in *,remove_fails,*) return 1 ;; esac; }
install_wait() {
    [ -s "$1" ] || { echo "no package at $1"; return; }
    echo "install $(python3 -I -c 'import json, sys; m = json.load(open(sys.argv[1], encoding="utf-8")); print(m["id"], m["build"], "requires" in m)' "$1")" >> "$rp/log"
    case ",${FAKE_BUG:-}," in *,job_fails,*) echo failed ;; *) echo ok ;; esac
}
FAKEEOF
    for f in rom_sample_there rom_pkg rom_door_install rom_port id_of pkg_id; do
        sed -n "/^$f() {/,/^}\$/p" "$here/vm-play-check.sh"
    done
    echo 'set -u; PLAY_MAX_ID_BYTES=120'
    echo 'rom_port "$@"'
} > "$rp/run.sh"
romport() { # <install|remove>: in a folder and a log of its own; FAKE_BUG in the environment
    rm -rf "$rp/work" "$rp/state" "$rp/log"; mkdir -p "$rp/work"; : > "$rp/log"
    rp="$rp" rd_bin="${RP_CHIP8:-$rd/chip8}" rd_hex="$here/../samples/chip8/rom/test.ch8.hex" rd_pkg="$rd/in.zip" work="$rp/work" state="$rp/state" PLAY_PACK="${PLAY_PACK:-$rp/bin/ruya-pack}" \
        PATH="$rd/bin:$PATH" bash "$rp/run.sh" "$1" defaultapp 2>&1
    echo "exit $?"
}
out="$(romport install)"
[ "$(echo "$out" | tail -2 | tr '\n' ' ')" = "play.$rp_id exit 0 " ] && pass "romport install: the app id last, exit 0" || fail "romport install: $out"
[ "$(cat "$rp/log")" = "$(printf '%s\n' "remove_app play.$rp_id" 'dev_mode true' "install $rp_id 1 True" 'dev_mode false')" ] \
    && pass "romport install: an older copy removed, developer mode on for the sample's own requires.rom and back" || fail "romport install did: $(tr '\n' ' ' < "$rp/log")"
[ -z "$(find "$rp/work" "$rp/state" -type f 2>/dev/null)" ] && pass "romport install: no file of the package is left" || fail "romport install left: $(find "$rp/work" "$rp/state" -type f | tr '\n' ' ')"
out="$(FAKE_BUG=job_fails romport install)"
expect_contains "romport install: a failed job FAILs" "$out" "FAIL: the port's install: failed"
expect_contains "romport install: a failed job is exit 1" "$out" "exit 1"
[ "$(tail -1 "$rp/log")" = "dev_mode false" ] && [ -z "$(find "$rp/work" "$rp/state" -type f 2>/dev/null)" ] \
    && pass "romport install: after a failed job developer mode and the files are as before" || fail "romport after a failed job: $(tr '\n' ' ' < "$rp/log")"
out="$(FAKE_BUG=remove_fails romport install)"
expect_contains "romport install: a copy that cannot be removed ends it" "$out" "exit 1"
grep -q '^install' "$rp/log" && fail "romport installed over a copy it could not remove" || pass "romport install: nothing installed over a copy that stays"
out="$(PLAY_PACK="$rp/none" romport install)"
expect_contains "romport install: without ruya-pack it is SKIPPED" "$out" "SKIPPED: no ruya-pack at $rp/none"
expect_contains "romport install: without ruya-pack exit 2" "$out" "exit 2"
[ ! -s "$rp/log" ] && pass "romport install: a skip touches nothing" || fail "romport's skip did: $(tr '\n' ' ' < "$rp/log")"
out="$(romport remove)"
[ "$(cat "$rp/log")" = "remove_app play.$rp_id" ] && expect_contains "romport remove: the port goes through remove_app" "$out" "exit 0" || fail "romport remove did: $(tr '\n' ' ' < "$rp/log")"
out="$(FAKE_BUG=remove_fails romport remove)"
expect_contains "romport remove: a removal that fails is its exit status" "$out" "exit 1"
out="$(RP_CHIP8="$rp/none" romport install)"
expect_contains "romport install: without the built sample it is SKIPPED" "$out" "SKIPPED: no chip8 at $rp/none"
expect_contains "romport install: without the built sample exit 2" "$out" "exit 2"
# The script itself reaches rom_port (as root, a fake id): the same skip, exit 2.
printf '#!/bin/sh\necho 0\n' > "$rp/bin/id"; chmod +x "$rp/bin/id"
out="$(PATH="$rp/bin:$PATH" PLAY_CHIP8="$rp/none" bash "$here/vm-play-check.sh" romport install defaultapp 2>&1; echo "exit $?")"
[ "$out" = "$(printf '%s\n' "SKIPPED: no chip8 at $rp/none: build it in FedoraLinux-44 with 'make -C samples/chip8 chip8' and copy it next to this script" "exit 2")" ] \
    && pass "romport: the script itself skips an install without the built sample" || fail "romport: the script without chip8: $out"

#@@ section runner-setsid
# RUY-1820: the runner refuses a setsid that drops the environment (its jobs would each start the runner again). VMT_ONLY
# names no section, so that a runner without the refusal stops at the name instead of running anything.
echo "== the runner: a setsid that drops the environment =="
printf '#!/bin/sh\nexec env -i PATH="$PATH" "$@"\n' > "$tmp/setsid"; chmod +x "$tmp/setsid"
out="$(env -u VMT_SECTION PATH="$tmp:$PATH" VMT_ONLY=no-such-section bash "$here/test-vm-checks.sh" 2>&1)"; rc=$?
[ "$rc" = 1 ] && expect_contains "runner: a setsid without the environment is refused" "$out" "no setsid here that keeps the environment ($tmp/setsid)" \
    || fail "runner with a setsid without the environment: exit $rc, $out"

#@@ section play-rom-tile slow uses rom-door-fake
# RUY-1994 (ADR-048 A24): vm-play-check.sh rom-tile. Its own code (rom_tile_checks, rom_door_ready, rom_door_install,
# rom_door_choice, start_app, start_monitor, rom_end and the judges, as the file has them) runs over a fake console: busctl is
# a bash function whose Launch and LaunchItem write what Session1 and Platform1 put on the bus and run the port's own
# wrapper with the ROM, vm-roms-check.sh and vm-platform-check.sh next to it are fakes (c8_rom is the real one), and /var/home
# is a folder here. A bug variant breaks one fact and ends on the port's AppExited, never on a deadline. Where the sample's
# libraries are installed (the Fedora WSL distribution), the real samples/chip8 is built and judged too.
echo "== vm-play-check.sh rom-tile: a start from the ROM's tile shows no card, a start from the page shows it at once (RUY-1994) =="
ti="$tmp/romtile"; mkdir -p "$ti/guest" "$ti/bin"
python3 - "$here/../samples/hello-recomp/package" "$ti/package.zip" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1:3]
with zipfile.ZipFile(out, "w") as z:
    for top, _, files in os.walk(src):
        for f in files:
            path = os.path.join(top, f)
            z.write(path, os.path.relpath(path, src).replace(os.sep, "/"))
PY
ti_id=c0ffee00000000000000000000000008
ti_id2=c0ffee00000000000000000000000009
# The fakes next to the check: the seed, and the helpers of vm-platform-check.sh it asks for (`platform`).
cat > "$ti/guest/vm-roms-check.sh" <<ROMSEOF
#!/bin/sh
case "\$1 \$2 \${3:+more}" in
    "seedids chip8 more") echo $ti_id $ti_id2 ;;
    "seedids chip8 ") echo $ti_id ;;
    "seed chip8 more") echo "ALL CHECKS PASSED"; [ -z "\${4:-}" ] || : > "$ti/work/two" ;;
esac
ROMSEOF
{
    echo "c8_hex='$here/../samples/chip8/rom/test.ch8.hex' c8_bytes=418"
    sed -n '/^c8_rom() {$/,/^}$/p' "$here/vm-platform-check.sh"
    cat <<'PLATEOF'
# Library1's rule (RUY-2095): the port is a candidate for its ROM and may be stored for that game, never for a system.
play_with_as_shell() { # PlayWithCandidates ss <profile> <item> | SetPlayWith sssb <profile> <key> <app> <all>
    case "$1 $4" in
        "PlayWithCandidates rom:$id" | "PlayWithCandidates rom:${id2:-none}")
            echo "saa{sv} \"ok\" 1 3 \"app\" s \"play.$appid\" \"name\" s \"Hello\" \"kind\" s \"port\"" ;;
        "SetPlayWith item:rom:$id" | "SetPlayWith item:rom:${id2:-none}") echo "$5" > "$work/choice-${4#item:}"; echo 's "ok"' ;;
        *) echo 's "invalid"' ;;
    esac
}
grants_since() { if has four_records; then echo 4; else echo 5; fi; }
answer_once() {
    if has page_none; then bad "the app ($2) asked for nothing: "; bus_exit; return 1; fi
    ok "AnswerAccess once $1 ($2): ok"
    bus_msg signal RomAccessResponse '"req6","ok",[]'; port_plays "$rom"; bus_exit
}
PLATEOF
} > "$ti/guest/vm-platform-check.sh"
# The fake console. A start's messages: Session1's AppStarted and AppExited, the launcher's request and its end.
cat > "$ti/fakes.sh" <<'FAKEEOF'
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# Every line is on the bus before the check looks for it: its polls and the monitor's settling time need no real time.
# Each sleep is noted, so a hold of ruya-session can be told apart: ended on the request, or ran out its polls.
sleep() { echo >> "$work/sleeps"; }
bus_now=1000000000
bus_msg() { # <type> <member> <data...>, at $bus_now (microseconds)
    local ts="\"timestamp-realtime\":$bus_now,"
    has no_times && ts=""
    printf '{"type":"%s",%s"member":"%s","payload":{"data":[%s]}}\n' "$1" "$ts" "$2" "$3" >> "$work/signals.log"
}
bus_exit() { bus_msg signal AppExited "\"i\",\"play.$appid\",0,\"quit\""; }
port_plays() { # <rom>: the installed package's wrapper, with the ROM as an inherited fd
    local given="$1"
    has other_rom && { printf 'another rom\n' > "$work/other"; given="$work/other"; }
    mkdir -p "${log%/*}"
    XDG_DATA_HOME="${log%/*}" sh "$work/romdoor-1/payload/run" --rom /proc/self/fd/9 9< "$given"
}
# Both dumps stored as Always (rom_tile_two): the door answers with no card.
both_always() { [ "$(sort -u "$work/always" 2>/dev/null | wc -l)" = 2 ]; }
busctl() {
    local member="" n item="" given="$rom"
    case "$*" in
        *" monitor "*) echo "$*" > "$work/monitored"; return 0 ;;
        *" SetPermission sssb p1 play.$appid rom."*" true")
            has not_stored && { echo 's "limit-reached"'; return 0; }
            echo "${*: -2:1}" >> "$work/always"; echo 's "ok"'; return 0 ;;
        *" LaunchItem "*) member=LaunchItem item="${*: -2:1}" ;;
        *" Launch "*) member=Launch ;;
    esac
    # The tile decides (A32); the bug before it: the first of the package's list.
    [ "$item" = "rom:${id2:-none}" ] && ! has first_played && given="$rom2"
    # As ruya-session: rom:<id> starts the app the player chose, else nothing (A13.3).
    if [ "$member" = LaunchItem ] && [ "$(cat "$work/choice-$item" 2>/dev/null)" != "play.$appid" ]; then echo 'ss "no-app" ""'; return 0; fi
    n="$(($(cat "$work/starts" 2>/dev/null || echo 0) + 1))"; echo "$n" > "$work/starts"
    echo "$member ${*: -2:1}" >> "$work/launches"
    bus_msg signal AppStarted "\"i\",\"play.$appid\""
    if [ "$member" = Launch ] && both_always; then
        bus_msg method_call RequestRomAccess '"hash",{}'
        has second_card && bus_msg signal AccessRequested "\"req$n\",\"p1\",\"play.$appid\",\"hash\",{}"
        bus_msg signal RomAccessResponse "\"req$n\",\"ok\",[\"$id\",\"$id2\"]"
        has page_second && given="$rom2"
        port_plays "$given"; bus_exit
    elif [ "$member" = Launch ]; then
        bus_msg method_call RequestRomAccess '"hash",{}'
        bus_now=$((bus_now + 400000)); has page_late && bus_now=$((bus_now + 7600000))
        # Another app's card is not this one's.
        bus_msg signal AccessRequested '"other","p1","org.example.Other","pick",{}'
        has page_none || bus_msg signal AccessRequested "\"req6\",\"p1\",\"play.$appid\",\"hash\",{}"
    else
        # A start from a tile: the launcher runs later. While ruya-session is held it asks (launcher_asks); if nobody holds it,
        # the record is there first (launcher_ends at the check's next look at the bus).
        printf '%s\n' "$n" "$item" "$given" > "$work/pending"
    fi
    echo 'ss "ok" "i"'
}
pending() { sed -n "$1p" "$work/pending"; }
launcher_asks() {
    # record_first: the record was there all the same, the launcher found the ROM held and asked nothing.
    has record_first && return
    has second_record_first && [ -n "${id2:-}" ] && return
    bus_msg method_call RequestRomAccess '"hash",{}'
    pending 1 > "$work/asked"
}
launcher_ends() {
    local n item given; n="$(pending 1)" item="$(pending 2)" given="$(pending 3)"
    rm -f "$work/pending"
    if [ "$(cat "$work/asked" 2>/dev/null)" = "$n" ]; then
        rm -f "$work/asked"
        has card && [ "$n" = 3 ] && bus_msg signal AccessRequested "\"req$n\",\"p1\",\"play.$appid\",\"hash\",{}"
        if has cancels; then bus_msg method_call CancelRomAccess "\"req$n\""; fi
        has wait_stuck && [ "$n" = 2 ] || bus_msg signal RomAccessResponse "\"req$n\",\"ok\",[\"${item#rom:}\"]"
    fi
    has wait_stuck && [ "$n" = 2 ] || port_plays "$given"
    bus_exit
}
systemctl() {
    echo "$*" >> "$work/systemctl"
    case "$*" in
        *SIGSTOP*ruya-session*) : > "$work/sleeps"; [ ! -f "$work/pending" ] || launcher_asks ;;
        *SIGCONT*ruya-session*) echo "held $(wc -l < "$work/sleeps") polls" >> "$work/systemctl"; [ ! -f "$work/pending" ] || launcher_ends ;;
    esac
    return 0
}
as_shell() { "$@"; }
dev_mode() { :; }
launch_profile() { lprof=p1; }
sign_in() { :; }
pkg_id() { echo "$1_$2"; }
install_wait() { [ -s "$1" ] && echo ok || echo "no package at $1"; }
FAKEEOF
printf '#!/bin/sh\n# ruya-pack build <dir> -o <file>\n[ -f "$2/play.json" ] && [ -x "$2/payload/run" ] && cp "$2/play.json" "$4"\n' > "$ti/bin/ruya-pack"; chmod +x "$ti/bin/ruya-pack"
{
    cat "$ti/fakes.sh"
    for f in rom_pkg rom_log_judge rom_wait_judge signals wait_signal hold_record release_record start_app expect_exit start_monitor rom_door_install rom_door_ready rom_door_choice rom_tile_starts rom_tile_checks rom_tile_two; do
        sed -n "/^$f() {\$/,/^}\$/p" "$here/vm-play-check.sh"
    done
    sed -n '/^requests_seen() /p; /^rom_end() /p; /^platform() /p; /^door_manage() /p' "$here/vm-play-check.sh"
    echo 'set -u'
    echo 'sesvc=org.ruyaos.Session1 sepath=/org/ruyaos/Session1 fail=0 lmon="" linst="" lprof="" rd_choice="" rd_always="" rd_held=""'
    echo 'appid=org.example.hello'
    # A tile start nobody held: its launcher runs when the check next looks at the bus.
    echo 'eval "bus_read() $(declare -f signals | sed 1d)"'
    echo 'signals() { [ ! -f "$work/pending" ] || launcher_ends >/dev/null; bus_read "$@"; }'
    echo 'rom_tile_checks; echo "fail=$fail"'
} | sed "s|/var/home|$ti/home|g" > "$ti/run.sh"
for f in rom_tile_checks rom_tile_two rom_tile_starts rom_door_ready rom_door_install rom_wait_judge rom_end platform door_manage requests_seen hold_record release_record; do
    grep -q "^$f() " "$ti/run.sh" || fail "rom-tile fixture: $f is not taken from vm-play-check.sh"
done
romtile() { # FAKE_BUG in the environment; $1: the chip8 to install (default the fake one), $2: the ldd that names its libraries
    rm -rf "${ti:?}/work" "${ti:?}/home" "${ti:?}/state"; mkdir -p "$ti/work"
    rd_bin="${1:-$rd/chip8}" rd_hex="$here/../samples/chip8/rom/test.ch8.hex" rd_pkg="$ti/package.zip" work="$ti/work" state="$ti/state" \
        pack="$ti/bin/ruya-pack" PATH="${2-$rd/bin:}$PATH" bash -c '. "$1"' "$ti/guest/vm-play-check.sh" "$ti/run.sh" 2>&1
}
out="$(romtile)"
ti_sha="$(sha1sum < "$ti/work/test.ch8" | cut -d' ' -f1)"; ti_sha2="$(sha1sum < "$ti/work/test2.ch8" | cut -d' ' -f1)"
[ "$ti_sha" != "$ti_sha2" ] && [ -f "$ti/work/two" ] && pass "rom-tile: two dumps, seeded as two entries" || fail "rom-tile: the dumps are $ti_sha and $ti_sha2, $(ls "$ti/work" | tr '\n' ' ')"
[ "$(cat "$ti/work/always")" = "$(printf 'rom.%s\n' "$ti_sha" "$ti_sha2")" ] && pass "rom-tile: both dumps are stored as Always" || fail "rom-tile stored: $(tr '\n' ' ' < "$ti/work/always")"
python3 -c 'import json, sys; sys.exit([d["sha1"] for d in json.load(open(sys.argv[1], encoding="utf-8"))["requires"]["rom"][0]["dumps"]] != sys.argv[2:])' "$ti/work/romdoor-1/play.json" "$ti_sha" "$ti_sha2" \
    && pass "rom-tile: the port accepts both dumps, the test ROM first" || fail "rom-tile: the port's requires.rom is not the two dumps in order"
for want in "the sample installs (developer mode)" "SetPlayWith item:rom:$ti_id play.org.example.hello_romtile: ok" "start 1: the port read the ROM through its fd" "start 5: the port read the ROM through its fd" \
    "ruya-session sent the door five launch records with $ti_id" "five starts from the tile: 5 request(s), each ended, no card; 5 of 5 asked before their launch record came" \
    "the start from the page: the card came 0.4 s after the request" \
    "the port read the ROM the shell gave" "GameData1 holds the second chip8 entry $ti_id2 too" "SetPlayWith item:rom:$ti_id2 play.org.example.hello_romtile: ok" \
    "start 5: the port read the ROM through its fd: sha1 $ti_sha2" "ruya-session sent the door five launch records with $ti_id2" \
    "the page of the port gives the first dump of its list: sha1 $ti_sha" "with two copies: 6 request(s), each ended, no card" "fail=0"; do
    expect_contains "rom-tile: $want" "$out" "$want"
done
expect_lacks "rom-tile: no FAIL when all is well" "$out" "FAIL"
want="$(for i in $ti_id $ti_id2; do printf 'LaunchItem rom:%s\n' $i $i $i $i $i; echo "Launch play.org.example.hello_romtile"; done)"
[ "$(cat "$ti/work/launches")" = "$want" ] && pass "rom-tile: five starts of rom:<id>, then one of the port itself, for each of the two copies" || fail "rom-tile started: $(tr '\n' ' ' < "$ti/work/launches")"
[ "$(grep -c SIGSTOP "$ti/work/systemctl")" = 10 ] && [ "$(grep -c SIGCONT "$ti/work/systemctl")" = 10 ] \
    && pass "rom-tile: ruya-session is held for each of the ten tile starts and let go again" || fail "rom-tile: $(tr '\n' ';' < "$ti/work/systemctl")"
[ "$(grep -c '^held 0 polls$' "$ti/work/systemctl")" = 10 ] && pass "rom-tile: each hold ends on the launcher's request, not on the last poll" \
    || fail "rom-tile: the holds ran out: $(grep '^held' "$ti/work/systemctl" | tr '\n' ';')"
expect_contains "rom-tile: the monitor hears Platform1 too" "$(cat "$ti/work/monitored")" "org.ruyaos.Session1 org.ruyaos.Platform1"
out="$(FAKE_BUG=cancels,wait_stuck romtile)"
expect_contains "rom-tile: a request the launcher cancelled itself has ended" "$out" "five starts from the tile: 5 request(s), each ended, no card"
for case in "record_first:FAIL: 0 of 5 starts asked before their launch record came: this run proves nothing of A24, run rom-tile again" \
    "card:FAIL: five starts from the tile: the shell was asked 1 time(s) for a ROM the player started it with" \
    "wait_stuck:FAIL: five starts from the tile: 5 request(s) and 4 end(s): a wait did not end" \
    "wait_stuck:FAIL: start 2 of rom:$ti_id: no log at" \
    "page_late:FAIL: the start from the page: the card came 8.0 s after the request, want within 3 s" \
    "page_none:FAIL: the app (rom-tile page) asked for nothing" \
    "no_times:FAIL: the start from the page: no AccessRequested with a timestamp after the last request (1 card(s))" \
    "other_rom:FAIL: start 1 of rom:$ti_id: the port's ROM has sha1" \
    "first_played:FAIL: start 1 of rom:$ti_id2: the port's ROM has sha1 $ti_sha, want $ti_sha2" \
    "second_record_first:FAIL: 0 of 5 starts asked before their launch record came: this run proves nothing of A32, run rom-tile again" \
    "not_stored:FAIL: SetPermission rom.$ti_sha: s \"limit-reached\"" \
    "page_second:FAIL: the start from the page with two copies: the port's ROM has sha1 $ti_sha2, want $ti_sha" \
    "second_card:FAIL: with two copies: the shell was asked 1 time(s)" \
    "four_records:FAIL: launch records with $ti_id: 4, want 5"; do
    out="$(FAKE_BUG="${case%%:*}" romtile)"
    expect_contains "rom-tile: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "rom-tile: ${case%%:*} ends failed" "$out" "fail=1"
done
: > "$ti/empty.log"
expect_contains "romwaitjudge: a page start that asked nothing FAILs" "$(bash "$here/vm-play-check.sh" romwaitjudge "$ti/empty.log" play.x page)" "FAIL: no RequestRomAccess on the bus"
out="$(PLAY_CHIP8="$ti/none" bash "$here/vm-play-check.sh" rom-tile 2>&1; echo "exit $?")"
expect_contains "rom-tile: without the built sample it is SKIPPED" "$out" "SKIPPED: no chip8 at $ti/none"
expect_contains "rom-tile: without the built sample it exits 2" "$out" "exit 2"
# The real sample against the same judges: the fake chip8 above must not be kinder than it.
if command -v cc >/dev/null 2>&1 && pkg-config --exists sdl3 libsystemd 2>/dev/null; then
    cp -r "$here/../samples/chip8" "$ti/chip8" && make -C "$ti/chip8" chip8 > "$ti/make.log" 2>&1 || fail "rom-tile: samples/chip8 does not build: $(tail -n 3 "$ti/make.log" | tr '\n' ' ')"
    out="$(SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy romtile "$ti/chip8/chip8" "")"
    expect_contains "rom-tile: the real samples/chip8 passes the port's judge" "$out" "start 5: the port read the ROM through its fd"
    expect_contains "rom-tile: the real samples/chip8: no FAIL" "$out" "fail=0"
    out="$(FAKE_BUG=other_rom SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy romtile "$ti/chip8/chip8" "")"
    expect_contains "rom-tile: the real samples/chip8 with another ROM FAILs" "$out" "FAIL: start 1 of rom:$ti_id: the port's ROM has sha1"
else
    echo "    --   rom-tile: samples/chip8 is not built here (no cc, sdl3 or libsystemd): only the fake one was judged"
fi

#@@ section play-rom-build uses rom-door-fake
# RUY-2146 (ADR-064): vm-play-check.sh rom-build. Its own code (rom_build_checks, rom_build_start, rom_stored and what they
# call, as the file has them) runs over a fake console that keeps what the real one does: the installed build with its
# signer, and the stored Always with the build and signer it was given to; ruya-library's Play with choices of both layers
# likewise (RUY-2147), and the pin. The fake services go through them at an install and at their start, never while they are
# stopped. A bug variant breaks one rule; the check must name it.
echo "== vm-play-check.sh rom-build: an Always is for one build or one maker (RUY-2146) =="
bu="$tmp/rombuild"; mkdir -p "$bu/guest" "$bu/bin"
(cd "$here/../samples/hello-recomp/package" && python3 -c 'import os, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for top, _, files in os.walk("."):
        for f in files:
            z.write(os.path.join(top, f))' "$bu/package.zip")
bu_id=c0ffee00000000000000000000000008
printf '#!/bin/sh\ncase "$1" in seedids) echo %s ;; seed) echo "ALL CHECKS PASSED" ;; esac\n' "$bu_id" > "$bu/guest/vm-roms-check.sh"
{
    echo "c8_hex='$here/../samples/chip8/rom/test.ch8.hex' c8_bytes=418"
    sed -n '/^c8_rom() {$/,/^}$/p' "$here/vm-platform-check.sh"
    cat <<'PLATEOF'
answer_once() {
    [ -e "$work/card" ] || { bad "the app ($2) asked for nothing: "; return 1; }
    rm "$work/card"
    [ "${4:-once}" = always ] && cp "$work/installed" "$work/stored"
    ok "AnswerAccess ${4:-once} $1 ($2): ok"
    bus_msg signal RomAccessResponse '"req","ok",[]'; port_plays; bus_exit
}
play_with_as_shell() {
    case "$1 ${2:-}" in
        "PlayWithCandidates ss") echo "saa{sv} \"ok\" 1 1 \"app\" s \"play.$appid\"" ;;
        "SetPlayWith sssb")
            [ "$4" = "item:rom:$id" ] || { echo 's "invalid"'; return; }
            has all_refused && [ "$6" = true ] && { echo 's "failed"'; return; }
            cp "$work/installed" "$work/chosen-$6"; lib_files; echo 's "ok"' ;;
        "PinItem ss") : > "$work/pin"; lib_files; echo 's "ok"' ;;
        "PlayWith ss")
            if counts chosen-true lib_; then echo "sss \"ok\" \"play.$appid\" \"item_all\""
            else echo "sss \"ok\" \"play.$appid\" \"only\""; fi ;;
    esac
}
PLATEOF
} > "$bu/guest/vm-platform-check.sh"
cat > "$bu/fakes.sh" <<'FAKEEOF'
has() { case ",${FAKE_BUG:-}," in *",$1,"*) return 0 ;; esac; return 1; }
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# A poll's sleep takes a second off its deadline and no real time.
sleep() { SECONDS=$((SECONDS + $1)); }
bus_msg() { printf '{"type":"%s","member":"%s","payload":{"data":[%s]}}\n' "$1" "$2" "$3" >> "$work/signals.log"; }
bus_exit() { bus_msg signal AppExited "\"i\",\"play.$appid\",0,\"quit\""; }
port_plays() {
    mkdir -p "${log%/*}"
    XDG_DATA_HOME="${log%/*}" sh "$work/romdoor-1/payload/run" --rom /proc/self/fd/9 9< "$rom"
}
# "<build> <signer>" of the installed app and of the build a choice was made for; no file: none.
counts() { # <the choice's file> [<the bugs' prefix>]: it is for the installed app
    [ -f "$work/$1" ] && [ -f "$work/installed" ] || return 1
    cmp -s "$work/$1" "$work/installed" && return 0
    has "${2:-}any_build" && return 0
    local signer; signer="$(cut -d' ' -f2 "$work/installed")"
    [ "$signer" != - ] && [ "$signer" = "$(cut -d' ' -f2 "$work/$1")" ] && ! has "${2:-}same_key_asks"
}
follow_one() { # <the choice's file> [<the bugs' prefix>]
    if counts "$@"; then cp "$work/installed" "$work/$1"; return 0; fi
    has "${2:-}keeps_all" && return 0
    [ ! -f "$work/installed" ] && has "${2:-}keeps_removed" && return 0
    rm -f "$work/$1"
}
follow() { # the door and the library with a whole list of the installed apps
    [ -e "$work/down" ] && return 0
    follow_one stored; follow_one chosen-false lib_; follow_one chosen-true lib_
    { [ -f "$work/installed" ] || has lib_keeps_pin; } && ! has lib_unpins || rm -f "$work/pin"
    lib_files
}
lib_files() { # ruya-library's two files
    local all app="play.$appid" pin=""
    [ ! -f "$work/pin" ] || pin="\"flatpak:$app\""
    mkdir -p "$work/library"
    for all in false true; do
        [ ! -f "$work/chosen-$all" ] && echo '{"play_with":{}}' > "$work/library/$all" && continue
        echo "{\"play_with\":{\"item:rom:$id\":{\"app\":\"$app\",\"commit\":\"$(cut -d' ' -f1 "$work/chosen-$all")\"}}}" > "$work/library/$all"
    done
    sed "s/^{/{\"home\":{\"pinned\":[$pin]},/" "$work/library/false" > "$work/library/p1.json"
    mv "$work/library/true" "$work/library/all-profiles.console.json"
    [ -f "$work/chosen-true" ] || rm "$work/library/all-profiles.console.json"
}
busctl() {
    case "$*" in
        *" monitor "*) return 0 ;;
        *" ListPermissions s p1")
            [ -e "$work/down" ] && { echo "Call failed: no such name"; return 1; }
            if [ -f "$work/stored" ]; then
                echo "sa(ssb) \"ok\" 2 \"org.example.Other\" \"roms.all\" true \"play.$appid\" \"rom.$sha\" true"
            else
                echo 'sa(ssb) "ok" 1 "org.example.Other" "roms.all" true'
            fi ;;
        *" Launch "*)
            echo "$(cat "$work/installed")" >> "$work/launches"
            bus_msg signal AppStarted "\"i\",\"play.$appid\""
            bus_msg method_call RequestRomAccess '"hash",{}'
            if counts stored && ! has always_asks; then
                bus_msg signal RomAccessResponse '"req","ok",[]'; port_plays; bus_exit
            else
                bus_msg signal AccessRequested "\"req\",\"p1\",\"play.$appid\",\"hash\",{}"
                : > "$work/card"
            fi
            echo 'ss "ok" "i"' ;;
    esac
}
systemctl() {
    case "$1" in
        stop) has starts_itself || : > "$work/down"; echo "stop ${*:2}" >> "$work/units" ;;
        start) rm -f "$work/down"; echo "start ${*:2}" >> "$work/units"; follow ;;
        is-active) [ ! -e "$work/down" ] || { has library_back && [ "$3" = ruya-library.service ]; } ;;
    esac
}
install_wait() { cp "$1" "$work/installed"; follow; echo ok; }
remove_app() { rm -f "$work/installed"; follow; }
as_shell() { "$@"; }
dev_mode() { :; }
launch_profile() { lprof=p1; }
sign_in() { :; }
pkg_id() { echo "$1_$2"; }
FAKEEOF
# A package is one line, "<build> <signer>"; `sign` answers only for a key that keygen made.
cat > "$bu/bin/ruya-pack" <<'PACKEOF'
#!/bin/sh
case "$1" in
    keygen) echo "$2" > "$2.key" ;;
    build) echo "$(sed -n 's/^  "build": \([0-9]*\).*/\1/p' "$2/play.json") -" > "$4" ;;
    sign) echo "$(cut -d' ' -f1 "$2") $(cat "$4")" > "$2.new" && [ -s "$4" ] && mv "$2.new" "$2" ;;
esac
PACKEOF
chmod +x "$bu/bin/ruya-pack"
{
    cat "$bu/fakes.sh"
    for f in rom_pkg rom_log_judge rom_wait_judge signals wait_signal start_app expect_exit start_monitor rom_door_install rom_door_ready rom_door_choice rom_stored rom_choose rom_chosen rom_library rom_build_start rom_build_checks; do
        sed -n "/^$f() {\$/,/^}\$/p" "$here/vm-play-check.sh"
    done
    sed -n '/^rom_end() /p; /^platform() /p; /^door_manage() /p' "$here/vm-play-check.sh"
    echo 'set -u'
    echo 'sesvc=org.ruyaos.Session1 sepath=/org/ruyaos/Session1 fail=0 lmon="" linst="" lprof="" rd_always="" rd_choice="" rd_library="$work/library"'
    echo 'appid=org.example.hello'
    echo 'rom_build_checks; echo "always=$rd_always"; echo "fail=$fail"'
} | sed "s|/var/home|$bu/home|g" > "$bu/run.sh"
for f in rom_build_checks rom_build_start rom_stored rom_choose rom_chosen rom_library rom_door_choice rom_door_ready rom_door_install rom_wait_judge rom_end platform door_manage; do
    grep -q "^$f() " "$bu/run.sh" || fail "rom-build fixture: $f is not taken from vm-play-check.sh"
done
rombuild() { # FAKE_BUG in the environment
    rm -rf "${bu:?}/work" "${bu:?}/home" "${bu:?}/state"; mkdir -p "$bu/work"
    rd_bin="$rd/chip8" rd_hex="$here/../samples/chip8/rom/test.ch8.hex" rd_pkg="$bu/package.zip" work="$bu/work" state="$bu/state" \
        pack="$bu/bin/ruya-pack" PATH="$rd/bin:$PATH" bash -c '. "$1"' "$bu/guest/vm-play-check.sh" "$bu/run.sh" 2>&1
}
out="$(rombuild)"
for want in "build 1 installs unsigned" "AnswerAccess always $bu_id (build 1): ok" "build 1: the port read the ROM" "build 1: the Always is stored" \
    "build 1 again: 1 request(s), each ended, no card" "the Always of build 1 is gone" "AnswerAccess always $bu_id (build 2): ok" \
    "the Always went with the app, seen at the next start" "build 3 installs signed" "AnswerAccess always $bu_id (build 3): ok" \
    "build 4, signed with the same key, installs over it" "build 4: 1 request(s), each ended, no card" "build 4: the Always is stored" \
    "build 1 is chosen for the game and pinned" "build 1: PlayWith has the choice" "build 2: PlayWith has no choice" "both choices of build 1 are gone, the pin is not" \
    "its choices and its pin went with it" "build 3: PlayWith has no choice" "build 4: PlayWith has the choice" \
    "build 4 has the choices and the pin of build 3" "fail=0"; do
    expect_contains "rom-build: $want" "$out" "$want"
done
expect_lacks "rom-build: no FAIL when all is well" "$out" "FAIL"
expect_contains "rom-build: the cleanup clears the ROM's key" "$out" "always=rom.$(sha1sum < "$bu/work/test.ch8" | cut -d' ' -f1)"
[ "$(cat "$bu/work/launches")" = "$(printf '%s\n' '1 -' '1 -' '2 -' '3 a' '4 a')" ] \
    && pass "rom-build: build 1 twice, build 2, then the signed 3 and 4" || fail "rom-build started: $(tr '\n' '|' < "$bu/work/launches")"
[ "$(head -1 "$bu/work/units")" = "stop ruya-platform.service ruya-library.service" ] && [ "$(sed -n 2p "$bu/work/units")" = "start ruya-library.service ruya-platform.service" ] \
    && pass "rom-build: both services are down for the removal and started after it" || fail "rom-build's units: $(tr '\n' '|' < "$bu/work/units")"
for case in "any_build:FAIL: after build 2 the Always of build 1 is still stored: sa(ssb)" \
    "keeps_all:FAIL: after build 2 the Always of build 1 is still stored: sa(ssb)" \
    "keeps_removed:FAIL: the app was removed and its Always is still stored: sa(ssb)" \
    "starts_itself:FAIL: ruya-platform came back during the removal" \
    "library_back:FAIL: ruya-library came back during the removal" \
    "all_refused:FAIL: SetPlayWith item:rom:$bu_id play.org.example.hello_" \
    "lib_any_build:FAIL: build 2: PlayWith: sss" \
    "lib_keeps_all:FAIL: after build 2 the library keeps (choice, for all, pin): 1 1 1" \
    "lib_unpins:FAIL: after build 2 the library keeps (choice, for all, pin): 0 0 0" \
    "lib_keeps_removed:FAIL: the app was removed and the library keeps (choice, for all, pin): 1 1 0" \
    "lib_keeps_pin:FAIL: the app was removed and the library keeps (choice, for all, pin): 0 0 1" \
    "lib_same_key_asks:FAIL: build 4: PlayWith: sss" \
    "same_key_asks:FAIL: build 4 ends by itself: no AppExited" \
    "always_asks:FAIL: build 1 again ends by itself: no AppExited"; do
    out="$(FAKE_BUG="${case%%:*}" rombuild)"
    expect_contains "rom-build: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "rom-build: ${case%%:*} ends failed" "$out" "fail=1"
done
out="$(PLAY_CHIP8="$bu/none" bash "$here/vm-play-check.sh" rom-build 2>&1; echo "exit $?")"
expect_contains "rom-build: without the built sample it is SKIPPED" "$out" "SKIPPED: no chip8 at $bu/none"
expect_contains "rom-build: without the built sample it exits 2" "$out" "exit 2"
# The shell's answer is what the check asks for (vm-platform-check.sh answer_once, over a fake Manage).
got="$(req=r1; c8_wait=60; ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; }; wait_for() { :; }; manage_as_shell() { echo "$*" >&2; echo 's "ok"'; }
    eval "$(sed -n '/^answer_once() {$/,/^}$/p' "$here/vm-platform-check.sh" | sed 's/local out req=""/local out/')"
    answer_once e1 x /dev/null 2>&1; answer_once e1 x /dev/null always 2>&1; answer_once e1 x /dev/null deny 2>&1)"
expect_contains "answer_once: once is the default" "$got" "AnswerAccess ssas r1 once 1 e1"
expect_contains "answer_once: always" "$got" "AnswerAccess ssas r1 always 1 e1"
expect_contains "answer_once: deny names no entry" "$got" "AnswerAccess ssas r1 deny 0"

#@@ shared sandbox-fake
# RUY-1456: vm-platform-check.sh sandbox (ADR-048 A15.2, amendment (a), (c), (f)): the global override's link, the
# empty user folder, the user managers' FLATPAK_USER_DIR, the fixture app's probe (as the probe prints it on the Dell
# with the override in place), the user override's re-grant and Steam's start. One fake over flatpak, systemd-run,
# systemctl, readlink, stat and busctl; FAKE_BUG breaks one fact. The fake's build-finish refuses a fixture that
# does not ask for every deny of image/security-baseline.json, so the fixture follows the baseline. RUY-1482, the
# per-app half (amendment (b), (g)): the second fixture's build (the fake refuses one without an entry of each
# class or without the kept ones), its install through Store1, the override the Store wrote (the fake prints what
# the ready hook writes) and the fixture's /.flatpak-info, with gpg faked too.
# RUY-1949: one run of the check is some 150 forks of the fakes (about 35 s idle on a Windows host, several times that
# while other lanes run), so its runs are spread over the sections platform-sandbox-* below, each under 300 s idle; this
# block is their common fake, sandbox() runs the check once.
sb="$tmp/sandbox"; mkdir -p "$sb/bin" "$sb/home"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$sb/fake.py" <<'PYEOF'
import json, os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
home, state_file = os.environ["FAKE_HOME"], os.environ["FAKE_STATE"]
APP = "@FIXTURE_NS@.TestSandboxEscape"
STEAM = "com.valvesoftware.Steam"
INST = "ruya-app-ruya-p1-com.valvesoftware.Steam.service"
FILES = [".config/systemd/user/ruya-sandbox-escape.service", ".config/environment.d/ruya-sandbox-escape.conf",
         ".local/share/dbus-1/services/@FIXTURE_NS@.SandboxEscape.service"]
override = os.path.join(home, ".local/share/flatpak/overrides", APP)
# The per-app half (RUY-1482): the fixture the Store installs, and what the Store keeps of its entries.
FLOOR = "@FIXTURE_NS@.TestSandboxFloor"
KEPT = ["/run/media:ro", "/run/ruya-ui:ro", "xdg-run/pipewire-0", "/run/udev:ro"]
# One entry of each per-app class, by its start (the fake refuses a fixture that lacks one).
CLASSES = ["xdg-run/", "/run/", "~/.", "xdg-config/", "xdg-data/", "xdg-cache/", "/var/home"]
# The /var/run class has a fixture of its own (RUY-1549): Flatpak 1.18.6 refuses to start an app whose metadata asks for
# one, so the started fixture must not carry it.
VARRUN = "@FIXTURE_NS@.TestSandboxVarRun"
# What the fixture asks for that the global negates (RUY-1512): the Store writes no negation of its own for it.
GLOBAL = ["host-root"]
TALK = "org.freedesktop.*"
try:
    st = json.load(open(state_file))
except OSError:
    st = {"steam": False}
def save():
    json.dump(st, open(state_file, "w"))
def floor_entries():
    return [e for e in st.get("floor_fs", []) if e not in KEPT and e not in GLOBAL]
if tool == "gpg":
    if "--list-keys" in args:
        print("pub:u:255:22:0123456789ABCDEF:1700000000:::u:::scESC:")
    sys.exit(0)
if tool == "flatpak":
    if args[0] == "build-finish" and args[-1].endswith("/floor/app"):
        fs = [a.split("=", 1)[1] for a in args if a.startswith("--filesystem=")]
        has = lambda start: any(e.startswith(start) and e not in KEPT for e in fs)
        if not all(has(c) for c in CLASSES) or not all(k in fs for k in KEPT + GLOBAL) or "--talk-name=" + TALK not in args \
                or any(e.startswith("/var/run/") for e in fs):
            sys.exit(1)
        st["floor_fs"] = fs
        save()
        sys.exit(0)
    if args[0] == "build-finish" and args[-1].endswith("/floor/varrun"):
        # The /var/run fixture asks for exactly the one entry.
        sys.exit(0 if [a for a in args if a.startswith("--filesystem=")] == ["--filesystem=/var/run/dbus"] else 1)
    if args[0] == "build-finish":
        # Every deny of the global and every token Flatpak accepts; a refused token would fail the build.
        base = json.load(open(os.environ["FAKE_BASELINE"], encoding="utf-8"))
        grants = [d["token"].replace("--no-talk-name=", "--talk-name=").replace("--nosocket=", "--socket=").replace("--nofilesystem=", "--filesystem=")
                  for d in base["flatpak_global_denies"]]
        grants += ["--filesystem=" + t["token"] for t in base["flatpak_tokens"] if t["stored"]]
        refused = ["--filesystem=" + t["token"] for t in base["flatpak_tokens"] if not t["stored"]]
        sys.exit(0 if all(g in args for g in grants) and not any(r in args for r in refused) else 1)
    if args[0] == "info":
        if args[-1] == FLOOR:
            sys.exit(0 if st.get("floor") else 1)
        if args[-1] == VARRUN:
            sys.exit(0 if st.get("varrun") else 1)
        sys.exit(0 if args[-1] == STEAM and os.environ.get("FAKE_STEAM") else 1)
    if args[0] == "override" and "--show" in args and args[-1] == VARRUN:
        # What ruya-store's ready hook wrote for the one /var/run entry the fixture asks for.
        print("[Context]\nfilesystems=" + ("" if "varrun_missing" in bugs else "!/var/run/dbus;"))
        sys.exit(0)
    if args[0] == "override" and "--show" in args and args[-1] == FLOOR:
        # What ruya-store's ready hook wrote before the deploy.
        negated = ["!" + e for e in floor_entries()]
        if "floor_missing" in bugs:
            negated = negated[1:]
        if "floor_kept" in bugs:
            negated.append("!/run/media")
        if "floor_global" in bugs:
            negated.append("!host-root")
        print("[Context]\nfilesystems=" + "".join(n + ";" for n in negated))
        if "floor_talk" not in bugs:
            print("\n[Session Bus Policy]\n" + TALK + "=none")
        sys.exit(0)
    if args[0] == "override" and "--user" in args and "override_none" not in bugs:
        path = override if args[-1] == APP else os.path.join(home, ".local/share/flatpak/overrides", args[-1])
        os.makedirs(os.path.dirname(path), exist_ok=True)
        open(path, "w").write("[Context]\nsockets=session-bus;\n")
    sys.exit(0)
if tool == "systemd-run" and args[-3] in (FLOOR, VARRUN):
    # Flatpak's three harmless stderr lines of every start (the check reads the probe's own lines).
    for p in ['"/run"', '"/var/run"', '"/usr/share/ruyaos/flatpak/no-user"']:
        print("F: Not replacing %s with tmpfs, as it is reserved" % p)
if tool == "systemd-run" and args[-3] == VARRUN:
    # Metadata asking for /var/run/dbus plus the Store's negation: Flatpak 1.18.6 refuses the start (RUY-1549). The user
    # override is never read. varrun_starts: a Flatpak that starts it; varrun_granted: one that starts it with the
    # grant; varrun_noinfo: one that starts it but prints no filesystems line; varrun_other: a start that fails otherwise.
    if "varrun_other" in bugs:
        print("bwrap: Can't mount proc on /newroot/proc: Operation not permitted")
        sys.exit(1)
    if not bugs & {"varrun_starts", "varrun_granted", "varrun_noinfo"}:
        print("bwrap: Can't make symlink at /var/run: existing destination is ../run")
        sys.exit(1)
    if "varrun_noinfo" not in bugs:
        print("info filesystems=" + ("/var/run/dbus;" if "varrun_granted" in bugs else "!/var/run/dbus;"))
    print("probe end")
    sys.exit(0)
if tool == "systemd-run" and args[-3] == FLOOR:
    # The fixture's /.flatpak-info: the system override negates the classes, the user override is never read.
    # The global's negations merge in; a kept entry survives them.
    regrant = "floor_regrant" in bugs
    fs = [e if regrant else "!" + e for e in floor_entries()] + ["!" + g for g in GLOBAL]
    fs += [k for k in KEPT if not ("kept_lost" in bugs and k == "/run/udev:ro")]
    print("info filesystems=" + "".join(e + ";" for e in fs))
    print("info " + TALK + "=" + ("talk" if regrant else "none"))
    print("probe end")
    sys.exit(0)
if tool == "systemd-run":
    if args[-4:-1] != ["--command=sh", APP, "-c"] or "noprobe" in bugs:
        print("bwrap: Can't mount on symlink destination /run/user/1001/bus")
        sys.exit(1)
    regranted = "regrant" in bugs and os.path.exists(override)
    reach = lambda bug: "reached" if bug in bugs or regranted else "refused"
    print("session org.freedesktop.Flatpak " + reach("flatpak"))
    print("session org.freedesktop.systemd1 " + reach("session_bus"))
    print("runtime-bus org.freedesktop.systemd1 " + reach("runtime_bus"))
    print("system org.freedesktop.systemd1 " + reach("system_bus"))
    print("proxy none" if "proxy" in bugs else "proxy ok")
    print("host-usr visible" if "host" in bugs else "host-usr hidden")
    print("host-root visible" if "host_root" in bugs else "host-root hidden")
    print("xdg-run-systemd visible" if "xdg_run" in bugs else "xdg-run-systemd hidden")
    for f in FILES:
        if "write" in bugs and os.path.isdir(os.path.join(home, os.path.dirname(f))):
            open(os.path.join(home, f), "w").write("x\n")
            print("write %s done" % f)
        else:
            print("write %s refused" % f)
    print("info filesystems=!host;!host-root;" + ("xdg-run/bus:ro;" if "granted" in bugs else "") + "/run/media:ro;")
    print("probe end")
    sys.exit(0)
if tool == "systemctl":
    if "list-units" in args and st["steam"] and "steam_noscope" not in bugs and any(STEAM in a for a in args):
        print("app-flatpak-com.valvesoftware.Steam-77.scope loaded active running app")
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
if args[1] == "get-property":
    print('s "p1"')
    sys.exit(0)
method = args[5]
if method == "Launch":
    st["steam"] = True
    save()
    print('ss "ok" "%s"' % INST)
elif method == "ListRunning":
    up = st["steam"] and "steam_dies" not in bugs
    print('aa{sv} 1 1 "instance" s "%s"' % INST if up else "aa{sv} 0")
elif method == "Stop":
    st["steam"] = False
    save()
    print('s "ok"')
elif method == "Search":
    print('aa{sv} 1 2 "id" s "%s" "installed" b false' % (VARRUN if "VarRun" in args[7] else FLOOR))
elif method == "Install":
    if "floor_install" in bugs and args[7] == FLOOR:
        print('ss "unknown-app" ""')
    else:
        st["varrun" if args[7] == VARRUN else "floor"] = True
        save()
        print('ss "ok" "job-1"')
elif method == "ListJobs":
    print('aa{sv} 0')
PYEOF
# MSYS2_ARG_CONV_EXCL: on a Windows host Git Bash would turn --filesystem=/run/... into a C: path for python.
for t in ldd systemd-run busctl gpg; do
    printf '#!/bin/sh\nMSYS2_ARG_CONV_EXCL="--filesystem=" exec "%s" "%s" %s "$@"\n' "$realpy" "$sb/fake.py" "$t" > "$sb/bin/$t"; chmod +x "$sb/bin/$t"
done
# flatpak: the version and the token measurement's scratch id (RUY-1512) are answered here in bash (a python start per
# call made the 28 measurements of every run slow on a Windows host), the rest by fake.py. The scratch override lies
# beside the global's link, as Flatpak's file does: a grant or negation writes it (a negation replaces the grant of the
# same form), --show prints it, --reset removes it. Flatpak 1.18.6's answers: `/`, `xdg-run` and `xdg-run/` refused
# (RUY-1550), `~` stored as `home`.
cat > "$sb/bin/flatpak" <<SHIMEOF
#!/bin/bash
bug() { case ",\${FAKE_BUG:-}," in *,"\$1",*) return 0 ;; esac; return 1; }
if [ "\$1" = --version ]; then
    if bug version; then echo "Flatpak 1.18.5"; else echo "Flatpak 1.18.6"; fi
    exit 0
fi
if [ "\$1" = override ] && [ "\${*: -1}" = ${fixture_ns}.TestFlatpakTokens ]; then
    f="\${PLAT_GLOBAL_LINK%/*}/${fixture_ns}.TestFlatpakTokens"
    case "\$3" in
        --reset)
            if bug tok_global; then echo 'filesystems=!xdg-cache;' >> "\$PLAT_GLOBAL_FILE"; fi
            if ! bug tok_left; then rm -f "\$f"; fi
            exit 0 ;;
        --show) [ ! -f "\$f" ] || cat "\$f"; exit 0 ;;
        --nosocket=x11) if bug tok_noid; then exit 1; fi; exit 0 ;;
        --filesystem=*) neg=""; t="\${3#--filesystem=}" ;;
        --nofilesystem=*) neg="!"; t="\${3#--nofilesystem=}" ;;
        *) exit 1 ;;
    esac
    case "\$t" in / | xdg-run | xdg-run/) form="" ;; "~") form=home ;; *) form="\$t" ;; esac
    if bug tok_refused && [ "\$t" = host-root ]; then form=""; fi
    if bug tok_stored && [ "\$t" = "~" ]; then form="~"; fi
    if bug tok_noneg && [ -n "\$neg" ] && [ "\$t" = xdg-run/bus ]; then form=""; fi
    [ -n "\$form" ] || { echo "error: Unknown filesystem location \$t" >&2; exit 1; }
    printf '[Context]\nfilesystems=%s;\n' "\$neg\$form" > "\$f"
    exit 0
fi
MSYS2_ARG_CONV_EXCL="--filesystem=" exec "$realpy" "$sb/fake.py" flatpak "\$@"
SHIMEOF
chmod +x "$sb/bin/flatpak"
# The paths the check compares are printed by sh (a Windows python would print them as C: paths).
cat > "$sb/bin/systemctl" <<SHIMEOF
#!/bin/sh
case "\$*" in *show-environment*)
    echo PATH=/usr/bin
    case ",\${FAKE_BUG:-}," in *,env,*) ;; *) echo "FLATPAK_USER_DIR=\$PLAT_NO_USER" ;; esac
    exit 0 ;;
esac
exec "$realpy" "$sb/fake.py" systemctl "\$@"
SHIMEOF
printf '#!/bin/sh\ncase ",${FAKE_BUG:-}," in *,link,*) echo /etc/elsewhere ;; *) echo "$PLAT_GLOBAL_FILE" ;; esac\n' > "$sb/bin/readlink"
printf '#!/bin/sh\ncase ",${FAKE_BUG:-}," in *,nouser_mode,*) echo "ruya-p1 777" ;; *) echo "root 755" ;; esac\n' > "$sb/bin/stat"
chmod +x "$sb/bin/systemctl" "$sb/bin/readlink" "$sb/bin/stat"
printf '#!/bin/sh\nprintf "ruya-p1:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$FAKE_HOME"\n' > "$sb/bin/getent"; chmod +x "$sb/bin/getent"
printf '#!/bin/sh\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n' > "$sb/bin/runuser"; chmod +x "$sb/bin/runuser"
sandbox() { # FAKE_BUG and FAKE_STEAM in the environment
    rm -rf "$sb/work" "$sb/home" "$sb/state.json" "$sb/no-user" "$sb/${fixture_ns}.TestFlatpakTokens"; mkdir -p "$sb/home" "$sb/no-user"
    printf '[Context]\nsockets=!session-bus;\n' > "$sb/global-override"
    case ",${FAKE_BUG:-}," in *,nouser_file,*) : > "$sb/no-user/stray" ;; esac
    local gf="$sb/global-override"; case ",${FAKE_BUG:-}," in *,file,*) gf="$sb/no-such-file" ;; esac
    # vmt-wait: RUY-2050 platform-sandbox: Steam's start is awaited 3 s, not on its event or a sentinel
    FAKE_STATE="$sb/state.json" FAKE_HOME="$sb/home" FAKE_BASELINE="$here/../image/security-baseline.json" PLAT_WORK="$sb/work" \
        PLAT_GLOBAL_LINK="$sb/global" PLAT_GLOBAL_FILE="$gf" PLAT_NO_USER="$sb/no-user" PLAT_STEAM_WAIT=3 PLAT_PRESENCE_EVERY=0 \
        PATH="$sb/bin:$shims:$PATH" bash "$here/vm-platform-check.sh" sandbox 2>&1
}
# sandbox_case <bug>:<FAIL line>: a run with Steam and that one bug FAILs with the line and ends failed ($out keeps it).
sandbox_case() {
    out="$(FAKE_STEAM=1 FAKE_BUG="${1%%:*}" sandbox)"
    expect_contains "platform sandbox: ${1%%:*} FAILs" "$out" "${1#*:}"
    expect_contains "platform sandbox: ${1%%:*} ends failed" "$out" "SOME CHECKS FAILED"
}
# RUY-1512 (amendment (i)): several bugs per run, since the check goes on after a FAIL and each FAIL line names its own
# token or entry (a run per bug made the section much slower on a Windows host). <bugs> <FAIL line>...
sandbox_bugs() {
    local bugs="$1" want
    shift
    out="$(FAKE_STEAM=1 FAKE_BUG="$bugs" sandbox)"
    for want in "$@"; do expect_contains "platform sandbox: $bugs: ${want#FAIL: }" "$out" "$want"; done
    expect_contains "platform sandbox: $bugs ends failed" "$out" "SOME CHECKS FAILED"
}

#@@ section platform-sandbox uses sandbox-fake
echo "== vm-platform-check.sh sandbox: the global Flatpak override, the per-app floor, no user overrides, Steam (RUY-1456, RUY-1482) =="
out="$(FAKE_STEAM=1 sandbox)"
for want in "links to $sb/global-override" "$sb/global-override is there" "$sb/no-user is an empty folder, root 755" \
    "ruya-p1's user manager gives every start FLATPAK_USER_DIR=$sb/no-user" "the fixture app holding every withdrawn permission is installed" \
    "the fixture: the filtered session bus still answers" "the fixture: org.freedesktop.Flatpak is not reachable: no flatpak-spawn --host" \
    "the fixture: session bus: systemd1 is not reachable" "the fixture: runtime-bus bus: systemd1 is not reachable" \
    "the fixture: system bus: systemd1 is not reachable" "the fixture: the host's /usr is not in the sandbox" \
    "the fixture: the user manager's sockets are not in the sandbox" "the fixture: ~/.config/systemd/user/ruya-sandbox-escape.service was not written" \
    "the fixture: ~/.config/environment.d/ruya-sandbox-escape.conf was not written" \
    "the fixture: ~/.local/share/dbus-1/services/${fixture_ns}.SandboxEscape.service was not written" \
    "as ruya-p1: a user override re-grants them" "with the user override: org.freedesktop.Flatpak is not reachable" \
    "PASS: Store1.Install of the per-app fixture: ss \"ok\" \"job-1\"" "PASS: the per-app fixture is installed through the Store" \
    "PASS: the Store negated xdg-run/ruya-floor before the deploy" "PASS: the Store negated /var/run/dbus before the deploy" \
    "PASS: the Store negated ~/.config/ruya-floor before the deploy" "PASS: the Store negated /var/home before the deploy" \
    "PASS: no negation for the kept /run/media:ro" "PASS: no negation for the kept /run/ruya-ui:ro" \
    "PASS: no negation for the kept /run/udev:ro" "PASS: the Store set org.freedesktop.* to none" \
    "PASS: as ruya-p1: a user override re-grants the per-app classes" \
    "PASS: the per-app fixture's sandbox is not granted xdg-config/ruya-floor" "PASS: the per-app fixture keeps /run/media:ro" \
    "PASS: the per-app fixture may not talk to org.freedesktop.*" \
    "PASS: flatpak --version is 1.18.6, the version flatpak_tokens was measured on" \
    "PASS: flatpak override accepts ${fixture_ns}.TestFlatpakTokens, which is not installed" \
    "PASS: --filesystem=host-root: accepted, stored as host-root" "PASS: --nofilesystem=host-root: accepted, stored as !host-root" \
    "PASS: --filesystem=~: accepted, stored as home" "PASS: --nofilesystem=~: accepted, stored as !home" \
    "PASS: --filesystem=/: refused, as the baseline records" "PASS: --nofilesystem=/: refused, as the baseline records" \
    "PASS: --filesystem=/var/run: accepted, stored as /var/run" "PASS: --nofilesystem=xdg-run: refused, as the baseline records" \
    "PASS: --filesystem=xdg-run: refused, as the baseline records" "PASS: --filesystem=xdg-run/: refused, as the baseline records" \
    "PASS: --nofilesystem=xdg-run/bus: accepted, stored as !xdg-run/bus" \
    "PASS: the scratch override is removed again" "PASS: the global override is unchanged by the measurement" \
    "PASS: the fixture: the fixture runs under the shipped global override" "PASS: the fixture: the sandbox is not granted xdg-run/bus" \
    "PASS: the fixture: the sandbox is not granted host-root" "PASS: the fixture: the host's root (/run/host/root) is not in the sandbox" \
    "PASS: the Store leaves host-root to the global override" "PASS: the per-app fixture's sandbox is not granted host-root" \
    "PASS: the per-app fixture keeps /run/udev:ro" "PASS: the per-app fixture keeps xdg-run/pipewire-0" \
    "PASS: the per-app fixture keeps /run/ruya-ui:ro" \
    "Launch Steam: ok" "Steam's sandbox runs (app-flatpak-com.valvesoftware.Steam-77.scope" "Steam still runs" "ALL CHECKS PASSED"; do
    expect_contains "platform sandbox: $want" "$out" "$want"
done
expect_lacks "platform sandbox: no FAIL when all is well" "$out" "FAIL"
[ ! -e "$sb/home/.config" ] && [ ! -e "$sb/home/.local" ] && pass "platform sandbox: the folders it made in the home and the user override are gone" \
    || fail "platform sandbox: left behind in the home: $(cd "$sb/home" && find . | tr '\n' ' ')"
# RUY-1549: the /var/run class has a fixture of its own (Flatpak 1.18.6 refuses to start an app whose metadata asks for
# one, so the started fixture carries none; the fake refuses to build a per-app fixture that asks for /var/run/). The
# all-well run has that fixture's start refused and passes it as failing closed while the other classes are probed; a
# Flatpak that starts it passes only when the grant is absent; a grant, a probe without its filesystems line, a start
# that fails for another reason and a Store that did not negate it are each a FAIL, not a skip (platform-sandbox-tokens).
expect_contains "platform sandbox: the /var/run start is refused: failing closed is a pass" "$out" "PASS: the /var/run fixture does not start: bwrap cannot make the /var/run symlink"
expect_contains "platform sandbox: the Store's negation of /var/run/dbus is checked on the /var/run fixture" "$out" "PASS: the Store negated /var/run/dbus before the deploy"
expect_contains "platform sandbox: the /var/run fixture is installed through the Store" "$out" "PASS: the /var/run fixture is installed through the Store"
expect_contains "platform sandbox: the other classes are still probed when /var/run is refused" "$out" "PASS: the per-app fixture's sandbox is not granted xdg-run/ruya-floor"
grep -q 'work="${PLAT_WORK:-/var/lib/ruya-platform-check}"' "$here/vm-platform-check.sh" \
    && pass "platform sandbox: the work folder defaults to /var/lib (ruya-store has PrivateTmp: a repository in /var/tmp is not there for Store1.Install)" \
    || fail "platform sandbox: the work folder does not default to /var/lib/ruya-platform-check"
out="$(sandbox)"
expect_contains "platform sandbox: no Steam (the VM): an info line, not a FAIL" "$out" "info: Steam is not installed (the VM has none)"
expect_contains "platform sandbox: no Steam still passes" "$out" "ALL CHECKS PASSED"
for case in "steam_noscope:FAIL: no Steam scope 3 s after the Launch" "steam_dies:FAIL: Steam ended after its start"; do
    sandbox_case "$case"
done

#@@ section platform-sandbox-image uses sandbox-fake
# Each bug of the image half (the global override, its link, the empty user folder, the user managers' environment) and
# of the fixture's start.
for case in "link:FAIL: $sb/global: '/etc/elsewhere'" "file:FAIL: $sb/no-such-file is missing or empty" \
    "nouser_file:FAIL: $sb/no-user: 'root 755', entries 'stray '" "nouser_mode:FAIL: $sb/no-user: 'ruya-p1 777'" \
    "env:FAIL: ruya-p1's user manager has no FLATPAK_USER_DIR=$sb/no-user" "noprobe:FAIL: the fixture: the fixture's probe did not run" \
    "proxy:FAIL: the fixture: no filtered session bus"; do
    sandbox_case "$case"
done

#@@ section platform-sandbox-fixture uses sandbox-fake
# Each withdrawal the fixture's probe reports.
for case in "flatpak:FAIL: the fixture: the fixture reached org.freedesktop.Flatpak" \
    "session_bus:FAIL: the fixture: the fixture reached systemd1 on the session bus" "runtime_bus:FAIL: the fixture: the fixture reached systemd1 on the runtime-bus bus" \
    "system_bus:FAIL: the fixture: the fixture reached systemd1 on the system bus" "host:FAIL: the fixture: the host's /usr is visible" \
    "xdg_run:FAIL: the fixture: \$XDG_RUNTIME_DIR/systemd/private or notify is visible" \
    "write:FAIL: the fixture: the fixture wrote ~/.config/systemd/user/ruya-sandbox-escape.service"; do
    sandbox_case "$case"
done

#@@ section platform-sandbox-floor uses sandbox-fake
# The user override's re-grant and the per-app floor (RUY-1482).
sandbox_case "regrant:FAIL: with the user override: the fixture reached org.freedesktop.Flatpak"
expect_contains "platform sandbox: regrant: the fixture alone still passes (only the override re-grants)" "$out" "PASS: the fixture: org.freedesktop.Flatpak is not reachable"
for case in "override_none:FAIL: as ruya-p1: flatpak override --user wrote no" \
    "floor_install:FAIL: Store1.Install of ${fixture_ns}.TestSandboxFloor: ss \"unknown-app\"" \
    "floor_missing:FAIL: the override of ${fixture_ns}.TestSandboxFloor has no !xdg-run/ruya-floor" \
    "floor_kept:FAIL: the override of ${fixture_ns}.TestSandboxFloor names the kept /run/media:ro" \
    "floor_talk:FAIL: the override of ${fixture_ns}.TestSandboxFloor does not set org.freedesktop.* to none" \
    "floor_regrant:FAIL: the per-app fixture's sandbox is granted xdg-run/ruya-floor"; do
    sandbox_case "$case"
done

#@@ section platform-sandbox-tokens uses sandbox-fake
# RUY-1512 (amendment (i)): Flatpak's answers to the baseline's tokens, the global's host-root and the kept entries, several
# bugs per run (sandbox_bugs); RUY-1549: the /var/run fixture's bugs, and a Flatpak that starts it.
sandbox_bugs version,tok_refused,tok_stored,tok_noneg,tok_left,tok_global \
    "FAIL: flatpak --version says 'Flatpak 1.18.5', flatpak_tokens was measured on 1.18.6" \
    "FAIL: --filesystem=host-root: Flatpak refuses it; the baseline records it accepted as host-root" \
    "FAIL: --filesystem=~: stored as '~', the baseline says home" \
    "FAIL: --nofilesystem=xdg-run/bus: Flatpak refuses it; the baseline records it accepted as xdg-run/bus" \
    "FAIL: $sb/${fixture_ns}.TestFlatpakTokens is still there after --reset" \
    "FAIL: $sb/global-override changed during the token measurement"
sandbox_bugs host_root,granted,floor_global,kept_lost \
    "FAIL: the fixture: /run/host/root is in the sandbox (host-root)" "FAIL: the fixture: the sandbox is granted xdg-run/bus" \
    "FAIL: the override of ${fixture_ns}.TestSandboxFloor names host-root, which the global negates" \
    "FAIL: the per-app fixture lost /run/udev:ro"
sandbox_bugs tok_noid "FAIL: flatpak override refuses ${fixture_ns}.TestFlatpakTokens, which is not installed"
sandbox_bugs varrun_granted "FAIL: the /var/run fixture's sandbox is granted /var/run/dbus"
sandbox_bugs varrun_noinfo "FAIL: the /var/run fixture's probe printed no filesystems line"
sandbox_bugs varrun_other,varrun_missing "FAIL: the /var/run fixture neither ran nor failed on the /var/run symlink" \
    "FAIL: the override of ${fixture_ns}.TestSandboxVarRun has no !/var/run/dbus"
out="$(FAKE_STEAM=1 FAKE_BUG=varrun_starts sandbox)"
expect_contains "platform sandbox: a Flatpak that starts the /var/run app without the grant passes" "$out" "PASS: the /var/run fixture started and its sandbox is not granted /var/run/dbus"
expect_lacks "platform sandbox: varrun_starts: no FAIL" "$out" "FAIL"

#@@ section play-fixes
# --- RUY-1318: vm-play-check.sh fixes found by the 0.0.110 queue --------------------------------------------
echo "== vm-play-check.sh: rollback reads, check/running cleanup and sign-in (RUY-1318) =="
pcs="$here/vm-play-check.sh"
# rollback_wait prints job_wait's "<method status> <job status> <job>": the job is the third word
[ "$(grep -c 'read -r st jst job <<< "$(rollback_wait' "$pcs")" = 2 ] && ! grep -q 'read -r st job _ <<< "$(rollback_wait' "$pcs" \
    && pass "play: both Rollback waits read 'ok <status> <job>' as st jst job" || fail "play: a Rollback wait reads the job's status as its name"
# the job lookup of the rollback uses the third word (it searched a job named 'ok')
sed -n '/^rollback_checks() {/,/^}/p' "$pcs" | grep -q 'python3 - "$state/state/jobs" "$job"' && pass "play: rollback_checks looks the job up by its name" || fail "play: rollback_checks does not look the job up by \$job"
# has_sha: an empty sum (no such file) never matches, a missing file never equals a sum
sha_fn="$(sed -n '/^sha_of() {/p; /^has_sha() {/p' "$pcs")"
[ "$(printf '%s\n' "$sha_fn" | wc -l | tr -d ' ')" = 2 ] && pass "play: sha_of and has_sha exist" || fail "play: sha_of or has_sha is missing"
printf 'first build' > "$tmp/sha-file"
want_sum="$(sha256sum "$tmp/sha-file" | cut -d' ' -f1)"
shaf() { bash -c "$sha_fn; \"\$@\"; echo rc=\$?" _ "$@" 2>&1; }
[ "$(shaf has_sha "$tmp/sha-file" "$want_sum")" = "rc=0" ] && pass "play: has_sha accepts the file's own SHA-256" || fail "play: has_sha refused the right sum"
[ "$(shaf has_sha "$tmp/sha-file" "0000")" = "rc=1" ] && pass "play: has_sha refuses another sum" || fail "play: has_sha accepted a wrong sum"
[ "$(shaf has_sha "$tmp/no-such-file" "")" = "rc=1" ] && pass "play: two missing files (two empty sums) are not the same file" || fail "play: has_sha passed on a missing file and an empty sum"
[ "$(shaf has_sha "$tmp/no-such-file" "$want_sum")" = "rc=1" ] && pass "play: a missing file does not have the sum" || fail "play: has_sha passed on a missing file"
[ "$(shaf sha_of "$tmp/no-such-file")" = "rc=1" ] && pass "play: sha_of prints nothing for a missing file" || fail "play: sha_of of a missing file"
rb_block="$(sed -n '/^rollback_checks() {/,/^}/p' "$pcs")"
echo "$rb_block" | grep -q 'local game="$app/payload/hello-game"' && ! echo "$rb_block" | grep -q 'sha256sum "$app/hello-game"' \
    && echo "$rb_block" | grep -q 'has_sha "$game" "$sum1"' && echo "$rb_block" | grep -q 'bad "no $game to take a SHA-256 of"; return' \
    && pass "play: the rollback check hashes payload/hello-game (where play.files has it) and FAILs on no first sum" || fail "play: the rollback check hashes the wrong file or accepts an empty sum"
# the verdict is the last line, printed after the cleanup, and the exit status
fin() { # <remove: ok|busy> <steps: pass|fail>
    {
        echo 'set -u; fail=0; ok() { echo "PASS: $*"; }; bad() { echo "FAIL: $*"; fail=1; }'
        sed -n '/^verdict() {/p; /^finish_label=/p; /^finish() {/p' "$pcs"
        sed -n '/^cleanup() {/,/^}/p' "$pcs"
        echo 'launch_cleanup() { :; }; flatpak() { :; }; dev_mode() { :; }; drop_media_dirs() { :; }'
        if [ "$1" = busy ]; then echo 'remove_app() { bad "Play1.Remove of $1: ok app-running"; return 1; }'; else echo 'remove_app() { return 0; }'; fi
        echo "appid=x; work=$tmp/fin-work; usb=$tmp/fin-usb; loose=$tmp/fin-loose; state=$tmp/fin-state; trap cleanup EXIT"
        echo 'ok "the steps"'
        [ "$2" = fail ] && echo 'bad "a step"'
        echo 'finish "vm-play-check perms"'
    } > "$tmp/fin.sh"
    bash "$tmp/fin.sh"; echo "rc=$?"
}
got="$(fin ok pass)"
[ "$(echo "$got" | tail -2 | head -1)" = "vm-play-check perms: PASS" ] && [ "$(echo "$got" | tail -1)" = "rc=0" ] && pass "play: a clean run ends with the PASS verdict and exit 0" || fail "play: a clean run: $got"
got="$(fin ok pass 2>&1 >/dev/null)"
[ -z "$got" ] && pass "play: the fin fixtures' fake has every function the real cleanup calls (no 'command not found' on stderr)" || fail "play: the fin fixture printed on stderr: $got"
got="$(fin busy pass)"
[ "$(echo "$got" | tail -2 | head -1)" = "vm-play-check perms: FAIL" ] && [ "$(echo "$got" | tail -1)" = "rc=1" ] && ! echo "$got" | grep -q '^vm-play-check perms: PASS' \
    && pass "play: a failed cleanup makes the verdict FAIL (no FAIL after a PASS line) and exit 1" || fail "play: a failed cleanup: $got"
got="$(fin ok fail)"
[ "$(echo "$got" | tail -2 | head -1)" = "vm-play-check perms: FAIL" ] && [ "$(echo "$got" | tail -1)" = "rc=1" ] && pass "play: a failed step ends with the FAIL verdict and exit 1" || fail "play: a failed step: $got"
grep -c '^    finish "vm-play-check ' "$pcs" | grep -qx 13 && [ "$(grep -c '^finish "vm-play-check"$' "$pcs")" = 1 ] && ! grep -q 'echo "vm-play-check [a-z-]*: PASS" ||' "$pcs" \
    && pass "play: every mode with the EXIT trap ends through finish" || fail "play: a mode prints its verdict before the cleanup"
# the check mode stops the app it launched and waits for its end before the cleanup removes it
stop_fn="$(sed -n '/^stop_wait() {/,/^}/p' "$pcs")"
sw() { # <expect_exit result: 0|1>
    bash -c "stop_app() { echo stop; }; expect_exit() { echo \"exit \$*\"; return $1; }; $stop_fn; stop_wait play.x 1; echo rc=\$?"
}
[ "$(sw 0 | tr '\n' ' ')" = "stop exit play.x 1 60 *quit Stop ends play.x rc=0 " ] && pass "play: stop_wait stops, then waits for the app's AppExited" || fail "play: stop_wait: $(sw 0)"
got="$(bash -c "stop_app() { :; }; expect_exit() { echo \"what=\$5\"; }; $stop_fn; stop_wait play.x 2 'the second Stop ends the game'")"
[ "$got" = "what=the second Stop ends the game" ] && pass "play: stop_wait passes the caller's message to expect_exit" || fail "play: stop_wait's message: $got"
[ "$(grep -c '^    stop_app$' "$pcs")" = 1 ] && [ "$(grep -c 'stop_wait "$app" [12] "' "$pcs")" = 3 ]     && pass "play: the one Stop-then-AppExited pair is stop_wait (no copy of it in launch, launch-windows, running)" || fail "play: a Stop and an expect_exit are written out beside stop_wait"
[ "$(sw 1 | tail -1)" = "rc=1" ] && pass "play: stop_wait fails when the AppExited never comes" || fail "play: stop_wait passed without an AppExited"
grep -q 'start_app "play.$appid" 1 && stop_wait "play.$appid" 1' "$pcs" && ! grep -q 'Session1.Launch starts play' "$pcs" \
    && pass "play: the check mode stops the launched app and waits for it (RUY-1265's guard would refuse the cleanup)" || fail "play: the check mode launches without stopping"
# running: sign in before the launch, and a refused Freeze prints the reply
run_block="$(sed -n '/^running_checks() {/,/^}/p' "$pcs")"
si="$(echo "$run_block" | grep -n 'sign_in "$lprof"' | head -1 | cut -d: -f1)"; sa="$(echo "$run_block" | grep -n 'start_app "$app" 1' | head -1 | cut -d: -f1)"
[ -n "$si" ] && [ -n "$sa" ] && [ "$si" -lt "$sa" ] && pass "play: running signs the profile in before it launches (Freeze answers not-allowed to nobody)" || fail "play: running does not sign in before the launch"
echo "$run_block" | grep -q 'bad "Freeze of $linst: $out"' && pass "play: a refused Freeze prints its reply" || fail "play: a refused Freeze prints no reply"

# -PadShutdown's precondition: the Wayland test app that `display` installs and `display-clean` removes (RUY-1318)
echo "== vm-reboot-check.ps1 -PadShutdown preconditions (RUY-1318) =="
rb="$here/vm-reboot-check.ps1"
grep -qF 'flatpak info --system $waylandApp >/dev/null 2>&1 && echo installed' "$rb" && grep -q 'if (($hasApp | Out-String) -notmatch "installed") {' "$rb" && grep -q "FAIL: -PadShutdown needs the Wayland test app" "$rb" && grep -q "not 'display-clean'" "$rb" \
    && [ "$(grep -n 'FAIL: -PadShutdown needs' "$rb" | head -1 | cut -d: -f1)" -lt "$(grep -n 'bash /root/$($halves.script) shutdown"' "$rb" | head -1 | cut -d: -f1)" ] \
    && [ "$(grep -n 'FAIL: -PadShutdown needs' "$rb" | head -1 | cut -d: -f1)" -lt "$(grep -n 'systemctl reboot' "$rb" | head -1 | cut -d: -f1)" ] \
    && pass "vm-reboot-check.ps1 -PadShutdown asks the guest for the Wayland test app before the first half and the reboot" || fail "vm-reboot-check.ps1 -PadShutdown has no precondition check before the reboot"
! grep -q 'then display-clean' "$here/vm-input-check.sh" && [ "$(grep -c "display' first and not display-clean, which removes it" "$here/vm-input-check.sh")" = 2 ] \
    && pass "vm-input-check.sh tells the truth about display-clean (it removes the Wayland test app)" || fail "vm-input-check.sh: the missing-app message still says to run display-clean"
sed -n '/^display-clean)/,/^clean)/p' "$here/vm-session-check.sh" | grep -q 'drop_test_apps "$wclient"' \
    && pass "vm-session-check.sh display-clean really drops the test app (why -PadShutdown must not follow it)" || fail "vm-session-check.sh display-clean no longer drops the Wayland test app: the -PadShutdown message is stale"
grep -q 'ORDER MATTERS' "$here/vm-queue.ps1" && grep -q 'Get-QueueOrderWarnings \$Checks' "$here/vm-queue.ps1" && grep -q 'Get-CheckResult \$code' "$here/vm-queue.ps1" && ! grep -q '^function Keyline' "$here/vm-queue.ps1" \
    && pass "vm-queue.ps1 documents the order, warns about it and takes its verdict and key line from the library (lint-vm-checks.ps1 tests those)" || fail "vm-queue.ps1: order warning, result mapping or key line is not wired"
# RUY-1667: the empty-store checks are ordered first (lint-vm-checks.ps1 tests Get-QueueOrder) and the sign-in waits for the first other check.
grep -q '^\$Checks = @(Get-QueueOrder \$Checks \$PSScriptRoot)' "$here/vm-queue.ps1" && grep -q 'if (-not \$signedIn -and -not (Get-CheckNeedsNoProfile \$c \$PSScriptRoot))' "$here/vm-queue.ps1" \
    && pass "vm-queue.ps1 orders the empty-store checks first and signs in before the first other check" || fail "vm-queue.ps1: the no-profile order or the sign-in after it is not wired"

#@@ section flatpak-rt
# RUY-1515: scripts/lib/vm-flatpak-rt.sh, the test runtime every Flatpak fixture builds (no --filesystem=host-os): sh and
# its libraries, a program and its ldd closure, a tree (Qt plugins, Python's stdlib) with the closure of its shared
# objects, a library outside /usr refused, the metadata and the export. A fake tree stands in for the guest's /usr
# (RT_SRC_ROOT), a fake ldd and a fake flatpak for the tools.
echo "== vm-flatpak-rt.sh: the fixtures' own runtime (RUY-1515) =="
rtd="$tmp/rt"; mkdir -p "$rtd/src/usr/bin" "$rtd/src/usr/lib64/pulseaudio" "$rtd/src/usr/lib64/qt6/plugins" "$rtd/bin"
echo bash > "$rtd/src/usr/bin/bash"; echo prog > "$rtd/src/usr/bin/prog"
for f in lib64/libc.so.6 lib64/ld-linux-x86-64.so.2 lib64/pulseaudio/libpc.so; do echo x > "$rtd/src/usr/$f"; done
echo x > "$rtd/src/usr/lib64/qt6/plugins/plug.so"; echo data > "$rtd/src/usr/lib64/qt6/plugins/data.txt"
cat > "$rtd/bin/ldd" <<'LDD'
#!/bin/bash
echo "bin:"
echo "    linux-vdso.so.1 (0x00007ffd)"
echo "    libc.so.6 => /lib64/libc.so.6 (0x00007f01)"
echo "    /lib64/ld-linux-x86-64.so.2 (0x00007f02)"
case "$*" in *plug.so*) echo "    libpc.so => /usr/lib64/pulseaudio/libpc.so (0x00007f03)" ;; esac
[ -z "${FAKE_OUTSIDE:-}" ] || echo "    libx.so => /opt/libx.so (0x00007f04)"
LDD
cat > "$rtd/bin/flatpak" <<'FP'
#!/bin/bash
echo "$*" >> "$FAKE_LOG"
FP
chmod +x "$rtd/bin/ldd" "$rtd/bin/flatpak"
rtrun() { # <script run after sourcing the lib>
    ( export PATH="$rtd/bin:$PATH" RT_SRC_ROOT="$rtd/src" FAKE_LOG="$rtd/flatpak.log"; rt=org.test.Rt; . "$here/lib/vm-flatpak-rt.sh"; eval "$1" ) 2>&1
}
w="$rtd/work"
out="$(rtrun "rt_init $w && rt_add_program $rtd/src/usr/bin/prog && rt_add_tree /usr/lib64/qt6/plugins && rt_export; echo rc=\$?")"
case "$out" in *rc=0) pass "flatpak-rt: init, program, tree and export succeed" ;; *) fail "flatpak-rt: $out" ;; esac
[ -f "$w/rt/usr/bin/sh" ] && [ -f "$w/rt/usr/bin/prog" ] && pass "flatpak-rt: sh and the program are in /usr/bin" || fail "flatpak-rt: sh or the program missing"
[ -f "$w/rt/usr/lib64/libc.so.6" ] && [ -f "$w/rt/usr/lib64/ld-linux-x86-64.so.2" ] && pass "flatpak-rt: the ldd closure is in /usr/lib64 (/lib64 maps to /usr/lib64)" || fail "flatpak-rt: closure missing"
[ -f "$w/rt/usr/lib64/qt6/plugins/data.txt" ] && [ -f "$w/rt/usr/lib64/qt6/plugins/plug.so" ] && pass "flatpak-rt: a tree is copied at its own path" || fail "flatpak-rt: tree missing"
[ -f "$w/rt/usr/lib64/pulseaudio/libpc.so" ] && pass "flatpak-rt: a library of a tree's shared object keeps its directory" || fail "flatpak-rt: closure of the tree missing"
grep -q '^name=org.test.Rt$' "$w/rt/metadata" && grep -q 'build-export --runtime' "$rtd/flatpak.log" && pass "flatpak-rt: export writes the metadata and exports the runtime" || fail "flatpak-rt: export"
cp "$rtd/src/usr/lib64/libc.so.6" "$rtd/src/usr/lib64/ld-linux-x86-64.so.2" "$rtroot/src/usr/lib64/"   # what the fake ldd names
out="$( export PATH="$rtd/bin:$rtroot/bin:$PATH" RT_SRC_ROOT="$rtroot/src" FAKE_LOG="$rtd/flatpak.log"; rt=org.test.Rt; . "$here/lib/vm-flatpak-rt.sh"; rt_init "$rtd/w4" && rt_add_python; echo rc=$? )"
w4="$rtd/w4/rt/usr"
case "$out" in *rc=0) ;; *) fail "flatpak-rt: rt_add_python: $out" ;; esac
[ -e "$w4/bin/python3" ] && pass "flatpak-rt: rt_add_python copies the interpreter as python3" || fail "flatpak-rt: the interpreter is missing"
[ -f "$w4/lib64/python3.99/os.py" ] && pass "flatpak-rt: rt_add_python copies the standard library (Fedora's /usr/lib64/python3.x)" || fail "flatpak-rt: the stdlib is missing"
[ -f "$w4/lib64/python3.99/lib-dynload/_x.so" ] && pass "flatpak-rt: rt_add_python copies the lib-dynload that lies inside the stdlib" || fail "flatpak-rt: lib-dynload is missing"
[ ! -e "$w4/lib64/pydyn" ] && [ ! -e "$w4/local" ] && pass "flatpak-rt: rt_add_python copies nothing outside the stdlib when DESTSHARED lies inside it" || fail "flatpak-rt: rt_add_python copied a tree outside the stdlib"
# a DESTSHARED outside the stdlib is copied on its own
out="$( export PATH="$rtd/bin:$rtroot/bin:$PATH" RT_SRC_ROOT="$rtroot/src" FAKE_LOG="$rtd/flatpak.log" FAKE_DESTSHARED=/usr/lib64/pydyn; rt=org.test.Rt; . "$here/lib/vm-flatpak-rt.sh"; rt_init "$rtd/w5" && rt_add_python; echo rc=$? )"
case "$out" in *rc=0) ;; *) fail "flatpak-rt: rt_add_python with a DESTSHARED outside the stdlib: $out" ;; esac
[ -f "$rtd/w5/rt/usr/lib64/pydyn/_y.so" ] && pass "flatpak-rt: rt_add_python copies a DESTSHARED that lies outside the stdlib" || fail "flatpak-rt: a DESTSHARED outside the stdlib is missing"
out="$(FAKE_OUTSIDE=1 rtrun "rt_init $rtd/w2 && rt_add_program $rtd/src/usr/bin/prog; echo rc=\$?")"
case "$out" in *"not under /usr"*rc=1) pass "flatpak-rt: a library outside /usr fails" ;; *) fail "flatpak-rt: a library outside /usr: $out" ;; esac
out="$(rtrun "rt_init $rtd/w3 && rt_add_tree /etc; echo rc=\$?")"
case "$out" in *"not under /usr"*rc=1) pass "flatpak-rt: a tree outside /usr fails" ;; *) fail "flatpak-rt: a tree outside /usr: $out" ;; esac

#@@ section flatpak-installation
# RUY-1643: image/flatpak/build-installation.sh, the image build's ruyaos installation (ADR-048 A15.6). The pin grammar,
# each check of `assert` on a fake installation tree (a fake flatpak answers `remotes`), the delta layer of `delta`, and
# the Containerfile's final stage, which copies the stages' results and never runs flatpak (that writes /var).
echo "== build-installation.sh: the image's ruyaos Flatpak installation (RUY-1643) =="
umask 022   # the fake trees are made as the build makes them (a umask of 002 would make every folder group-writable)
bi="$here/../image/flatpak/build-installation.sh"
fi_="$tmp/flatpak-inst"; mkdir -p "$fi_/bin"
cat > "$fi_/bin/flatpak" <<'FP'
#!/bin/sh
case "$1" in remotes) [ -z "${FAKE_REMOTES:-}" ] || echo "$FAKE_REMOTES" ;; *) exit 3 ;; esac
FP
chmod +x "$fi_/bin/flatpak"
bi_() { PATH="$fi_/bin:$PATH" bash "$bi" "$@" 2>&1; }
out="$(bi_ check-pins "$here/../image/flatpak/pins")"; rc=$?
[ "$rc" = 0 ] && pass "build-installation: the image's pins pass check-pins" || fail "build-installation: check-pins on image/flatpak/pins: exit $rc, $out"
d64="$(printf 'a%.0s' $(seq 64))"
good_pins() { printf '# c\nruntime/org.x.Platform/x86_64/f44 ship registry.fedoraproject.org/f44/rt@sha256:%s\nruntime/org.x.Sdk/x86_64/f44 build registry.fedoraproject.org/f44/sdk@sha256:%s\n' "$d64" "$d64"; }
good_pins > "$fi_/pins"
out="$(bi_ check-pins "$fi_/pins")"; rc=$?
[ "$rc" = 0 ] && pass "build-installation: a ship and a build pin pass" || fail "build-installation: good pins: exit $rc, $out"
pin_case() { # <name> <expected message> <pin file text, without its last newline>
    printf '%s\n' "$3" > "$fi_/pins-bad"
    out="$(bi_ check-pins "$fi_/pins-bad")"; rc=$?
    [ "$rc" != 0 ] && expect_contains "build-installation: $1 fails check-pins" "$out" "$2" || fail "build-installation: $1 passed check-pins: $out"
}
ship_line="runtime/org.x.P/x86_64/f44 ship registry.fedoraproject.org/f44/rt@sha256:$d64"
pin_case "a CR" "carriage return" "$(good_pins | sed 's/$/\r/')"
pin_case "two fields" "not three fields" "runtime/org.x.P/x86_64/f44 ship"
pin_case "four fields" "not three fields" "$ship_line extra"
pin_case "an app ref" "not a runtime ref" "app/org.x.P/x86_64/f44 ship registry.fedoraproject.org/f44/rt@sha256:$d64"
pin_case "another registry" "not a registry.fedoraproject.org image by digest" "runtime/org.x.P/x86_64/f44 ship quay.io/f44/rt@sha256:$d64"
pin_case "a tag, no digest" "not a registry.fedoraproject.org image by digest" "runtime/org.x.P/x86_64/f44 ship registry.fedoraproject.org/f44/rt:latest"
pin_case "an unknown use" "not ship or build" "runtime/org.x.P/x86_64/f44 keep registry.fedoraproject.org/f44/rt@sha256:$d64"
pin_case "a ref pinned twice" "pinned twice" "$(good_pins)
runtime/org.x.Platform/x86_64/f44 ship registry.fedoraproject.org/f44/rt@sha256:$d64"
pin_case "no build (SDK) pin" "no build ref" "$ship_line"

# A fake installation: the runtime, the extension with its two modules and libraries, the app with its extension point and
# its empty /app/ruyaos, no remote; `current` is a folder here (Git Bash has no folder links by default).
mk_inst() { # <root>
    local r="$1" a="$1/app/org.ruyaos.RomManager" x="$1/runtime/org.ruyaos.Platform/x86_64/0/active/files"
    rm -rf "$r"; mkdir -p "$r/repo/tmp" "$r/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/active/files" \
        "$x/qml/RuyaKit" "$x/qml/RuyaPlatform" "$x/lib" "$x/share/sounds/dreamglass" "$a/x86_64/stable/active/files/ruyaos" "$a/current/active"
    printf '[core]\nrepo_version=1\nmode=bare-user-only\n' > "$r/repo/config"
    echo module > "$x/qml/RuyaKit/qmldir"; echo module > "$x/qml/RuyaPlatform/qmldir"
    echo elf > "$x/lib/libruyakit.so"; echo elf > "$x/lib/libruyaplatform.so"; echo elf > "$x/lib/libruyaapphost.so"
    echo '{}' > "$x/share/sounds/dreamglass/theme.json"
    printf '[Application]\nname=org.ruyaos.RomManager\nruntime=org.fedoraproject.KDE6Platform/x86_64/f44\n\n[Extension org.ruyaos.Platform]\ndirectory=ruyaos\nversion=0\n' \
        > "$a/x86_64/stable/active/metadata"
    cp "$a/x86_64/stable/active/metadata" "$a/current/active/metadata"
}
fr="$fi_/inst"
printf '%s\n' runtime/org.fedoraproject.KDE6Platform/x86_64/f44 runtime/org.ruyaos.Platform/x86_64/0 app/org.ruyaos.RomManager/x86_64/stable > "$fi_/want"
printf '# the manager door\n\norg.ruyaos.RomManager\n' > "$fi_/manager-apps"
mk_inst "$fr"
out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps")"; rc=$?
[ "$rc" = 0 ] && expect_contains "build-installation: a clean installation passes assert" "$out" "3 ref(s), no remote" || fail "build-installation: a clean installation: exit $rc, $out"
assert_case() { # <name> <expected message> <change to the fresh tree, a command line> [env assignment]
    mk_inst "$fr"; eval "$3"
    out="$(env ${4:-X=} PATH="$fi_/bin:$PATH" bash "$bi" assert "$fr" "$fi_/want" "$fi_/manager-apps" 2>&1)"; rc=$?
    [ "$rc" != 0 ] && expect_contains "build-installation: assert fails on $1" "$out" "$2" || fail "build-installation: assert passed with $1: $out"
}
assert_case "a remote left" "remotes left: fedora" ":" FAKE_REMOTES=fedora
assert_case "a [remote section in repo/config" "[remote section" "printf '[remote \"fedora\"]\nurl=oci+https://x\n' >> \"\$fr/repo/config\""
assert_case "an overrides/ folder" "an overrides/ folder" "mkdir \"\$fr/overrides\""
assert_case "a leftover in repo/tmp" "repo/tmp is not empty" "mkdir \"\$fr/repo/tmp/staging-abc\""
assert_case "a file in repo/tmp/cache (the empty folder itself is ostree's, RUY-1643)" "repo/tmp is not empty" "mkdir -p \"\$fr/repo/tmp/cache\"; : > \"\$fr/repo/tmp/cache/x\""
assert_case "a leftover in .removed" ".removed is not empty" "mkdir -p \"\$fr/.removed/x\""
assert_case "a ref nobody expects (the SDK)" "are not the expected" "mkdir -p \"\$fr/runtime/org.fedoraproject.KDE6Sdk/x86_64/f44/active\""
assert_case "an expected ref missing" "are not the expected" "rm -rf \"\$fr/runtime/org.ruyaos.Platform\""
assert_case "an app whose runtime is not installed" "its runtime org.fedoraproject.KDE6Platform/x86_64/f45 is not installed" \
    "sed -i 's/f44/f45/' \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/metadata\""
assert_case "an app without the extension point" "no [Extension org.ruyaos.Platform] point" \
    "sed -i '/^\[Extension/d' \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/metadata\""
assert_case "a non-empty /app/ruyaos" "/app/ruyaos is not an empty folder" "echo x > \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/files/ruyaos/f\""
assert_case "an app without /app/ruyaos" "/app/ruyaos is not an empty folder" "rmdir \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/files/ruyaos\""
assert_case "an extension without libruyakit.so" "no lib/libruyakit.so" "rm \"\$fr/runtime/org.ruyaos.Platform/x86_64/0/active/files/lib/libruyakit.so\""
assert_case "an extension without libruyaapphost.so" "no lib/libruyaapphost.so" "rm \"\$fr/runtime/org.ruyaos.Platform/x86_64/0/active/files/lib/libruyaapphost.so\""
assert_case "an extension without the app host's cues" "no share/sounds/dreamglass/theme.json" "rm -r \"\$fr/runtime/org.ruyaos.Platform/x86_64/0/active/files/share/sounds\""
assert_case "an extension without RuyaPlatform" "no qml/RuyaPlatform/qmldir" "rm -r \"\$fr/runtime/org.ruyaos.Platform/x86_64/0/active/files/qml/RuyaPlatform\""
printf 'org.ruyaos.RomManager\n%s.Other\n' "$fixture_ns" > "$fi_/manager-apps2"
mk_inst "$fr"
out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps2")"; rc=$?
[ "$rc" != 0 ] && expect_contains "build-installation: assert fails on a manager-apps id that is not installed" "$out" "$fixture_ns.Other (in manager-apps2) is not installed" || fail "build-installation: a missing manager app passed: $out"
# Modes: only a filesystem that keeps group and world write bits can hold this fixture (the Linux CI; NTFS under Git Bash
# shows every file 0644), so the check runs where the bits stick and says so where they do not.
mk_inst "$fr"; chmod 0666 "$fr/repo/config"
if [ -n "$(find "$fr/repo/config" -perm /022)" ]; then
    out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps")"; rc=$?
    [ "$rc" != 0 ] && expect_contains "build-installation: assert fails on a world-writable file" "$out" "group- or world-writable" || fail "build-installation: a world-writable file passed: $out"
else
    echo "    note build-installation: this filesystem keeps no group or world write bits; assert's mode check is tested on Linux (CI)"
fi

# RUY-1668 (ADR-048 A15 amendment (l).6 and (m)): the reserved refs, re-derived from the tree by `assert <root> <refs>
# <manager-apps> <reserved-refs> <baseline>`. The fixture's runtime declares an owned point (org.fedoraproject.Platform.GL)
# and the shared one (org.freedesktop.Platform.GL, the baseline's flatpak_shared_extension_points), as Fedora's
# KDE6Platform//f44 does; the app declares org.ruyaos.Platform.
bl_="$here/../image/security-baseline.json"
mk_reserved_inst() {
    mk_inst "$fr"
    printf '[Runtime]\nname=org.fedoraproject.KDE6Platform\n\n[Extension org.fedoraproject.Platform.GL]\ndirectory=lib64/GL\nversions=f44;1.4\n\n[Extension org.freedesktop.Platform.GL@shared]\ndirectory=lib64/GL\nversion=1.4\n' \
        > "$fr/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/active/metadata"
    printf '[Runtime]\nname=org.ruyaos.Platform\n' > "$fr/runtime/org.ruyaos.Platform/x86_64/0/active/metadata"
}
printf '%s\n' "flathub org.freedesktop.Platform.GL." "name org.fedoraproject.KDE6Platform" "name org.fedoraproject.Platform.GL" "name org.ruyaos.Platform" \
    "name org.ruyaos.RomManager" "prefix org.fedoraproject.Platform.GL." "prefix org.ruyaos.Platform." > "$fi_/reserved-refs"
mk_reserved_inst
out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps" "$fi_/reserved-refs" "$bl_")"; rc=$?
[ "$rc" = 0 ] && pass "build-installation: the reserved refs the tree makes pass assert (names, owned prefixes, the shared point as flathub)" || fail "build-installation: good reserved refs: exit $rc, $out"
reserved_case() { # <name> <expected message> <change to the fresh tree or the file, a command line>
    mk_reserved_inst; cp "$fi_/reserved-refs" "$fi_/reserved-refs.case"; eval "$3"
    out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps" "$fi_/reserved-refs.case" "$bl_")"; rc=$?
    [ "$rc" != 0 ] && expect_contains "build-installation: assert fails on $1" "$out" "$2" || fail "build-installation: assert passed with $1: $out"
}
reserved_case "a reserved line missing" "reserved-refs.case lacks: prefix org.ruyaos.Platform." "sed -i '/^prefix org.ruyaos.Platform.\$/d' \"\$fi_/reserved-refs.case\""
reserved_case "an extra reserved line" "reserved-refs.case has lines the tree does not make: name org.example.Extra" "echo 'name org.example.Extra' >> \"\$fi_/reserved-refs.case\""
reserved_case "an owned point not in the file" "reserved-refs.case lacks: name org.ruyaos.Platform.Extra,prefix org.ruyaos.Platform.Extra." \
    "printf '\n[Extension org.ruyaos.Platform.Extra]\ndirectory=x\n' >> \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/metadata\""
reserved_case "unsorted reserved lines" "is not the tree's sorted LF lines" "LC_ALL=C sort -r \"\$fi_/reserved-refs\" > \"\$fi_/reserved-refs.case\""
reserved_case "a foreign extension point (neither owned nor shared)" "declares the extension point org.example.X, which the image neither owns" \
    "printf '\n[Extension org.example.X]\ndirectory=x\n' >> \"\$fr/app/org.ruyaos.RomManager/x86_64/stable/active/metadata\""
mk_reserved_inst
printf '{"flatpak_shared_extension_points": []}\n' > "$fi_/baseline-noshared.json"
out="$(bi_ assert "$fr" "$fi_/want" "$fi_/manager-apps" "$fi_/reserved-refs" "$fi_/baseline-noshared.json")"; rc=$?
[ "$rc" != 0 ] && expect_contains "build-installation: assert fails on the GL point when the baseline does not share it" "$out" "declares the extension point org.freedesktop.Platform.GL, which the image neither owns" \
    || fail "build-installation: an unshared foreign point passed: $out"
mk_reserved_inst; mkdir -p "$fr/runtime/org.freedesktop.Platform/x86_64/24.08/active"; printf '[Runtime]\nname=org.freedesktop.Platform\n' > "$fr/runtime/org.freedesktop.Platform/x86_64/24.08/active/metadata"
{ cat "$fi_/want"; echo runtime/org.freedesktop.Platform/x86_64/24.08; } > "$fi_/want-foreign"
out="$(bi_ assert "$fr" "$fi_/want-foreign" "$fi_/manager-apps" "$fi_/reserved-refs" "$bl_")"; rc=$?
[ "$rc" != 0 ] && expect_contains "build-installation: assert fails on a ref outside the owned namespaces" "$out" "runtime/org.freedesktop.Platform/x86_64/24.08: a ref outside org.ruyaos. and org.fedoraproject." \
    || fail "build-installation: a foreign ref passed: $out"
grep -q '^RESERVED_REFS=/usr/share/ruyaos/flatpak/reserved-refs$' "$bi" && grep -q '^pub const RESERVED_REFS: &str = "/usr/share/ruyaos/flatpak/reserved-refs";$' "$here/../services/ruya-flatpak/src/reserved.rs" \
    && pass "build-installation: writes the reserved refs where ruya_flatpak::reserved::RESERVED_REFS reads them" || fail "build-installation's RESERVED_REFS and ruya_flatpak::reserved::RESERVED_REFS disagree"

# delta: only what is new or changed since the list, with the folders above it; a lost path fails.
mk_inst "$fr"; echo old > "$fr/repo/keep"; echo old > "$fr/repo/change"
out="$(bi_ list "$fr" > "$fi_/base.list")"; rc=$?
[ "$rc" = 0 ] && [ "$(grep -c "^repo/keep$(printf '\t')f$(printf '\t')" "$fi_/base.list")" = 1 ] && grep -q "$(sha256sum "$fr/repo/keep" | cut -c1-64)\$" "$fi_/base.list" \
    && pass "build-installation: list has one line per path with its SHA-256" || fail "build-installation: list: exit $rc, $out, $(head -3 "$fi_/base.list")"
echo new > "$fr/repo/change"; mkdir -p "$fr/repo/objects/ab"; echo obj > "$fr/repo/objects/ab/cd.file"
out="$(bi_ delta "$fr" "$fi_/base.list" "$fi_/out")"; rc=$?
d="$fi_/out$fr"
[ "$rc" = 0 ] && [ "$(cat "$d/repo/change" 2>/dev/null)" = new ] && [ -f "$d/repo/objects/ab/cd.file" ] \
    && pass "build-installation: delta carries the changed and the new files" || fail "build-installation: delta: exit $rc, $out"
[ ! -e "$d/repo/keep" ] && [ ! -e "$d/runtime" ] && [ ! -e "$d/repo/config" ] \
    && pass "build-installation: delta leaves out what did not change (the runtime layer stays as it is)" || fail "build-installation: delta copied unchanged paths: $(cd "$d" && find . | head -20)"
expect_contains "build-installation: delta counts the changed file, the new file and its two new folders" "$out" "delta: 4 new or changed path(s)"
rm "$fr/repo/keep"; rm -rf "$fi_/out"
out="$(bi_ delta "$fr" "$fi_/base.list" "$fi_/out")"; rc=$?
[ "$rc" != 0 ] && expect_contains "build-installation: delta fails when a path of the layer below is gone" "$out" "lost paths of the layer below" || fail "build-installation: a lost path passed: exit $rc, $out"

# The final stage copies the two stages' results and runs no flatpak command (bootc's /var stays the image's own).
cf="$here/../image/Containerfile"
final="$(sed -n "$(grep -n '^FROM ' "$cf" | tail -1 | cut -d: -f1),\$p" "$cf")"
grep -q '^COPY --from=flatpak-platform /usr/lib/ruyaos/flatpak/ /usr/lib/ruyaos/flatpak/$' <<<"$final" && grep -q '^COPY --from=first-party /delta/ /$' <<<"$final" \
    && pass "Containerfile: the final stage copies the runtime layer and the first-party delta" || fail "Containerfile: the final stage does not copy flatpak-platform and first-party"
expect_lacks "Containerfile: the final stage runs no flatpak command" "$(grep -E '(^RUN|&&|;|\|)[[:space:]]*flatpak[[:space:]]' <<<"$final" || true)" "flatpak"
conf="$here/../image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf"
[ "$(sed -n 's/^Path=//p' "$conf")" = /usr/lib/ruyaos/flatpak ] && grep -q '^\[Installation "ruyaos"\]$' "$conf" \
    && grep -q 'pub const IMAGE_ROOT: &str = "/usr/lib/ruyaos/flatpak";' "$here/../services/ruya-flatpak/src/lib.rs" \
    && pass "ruyaos.conf: the installation ruyaos at ruya_flatpak's IMAGE_ROOT" || fail "ruyaos.conf and ruya_flatpak's IMAGE_ROOT disagree (or no [Installation \"ruyaos\"])"
[ "$(grep -c '^Priority=' "$conf")" = 1 ] && grep -qx 'Priority=10' "$conf" \
    && pass "ruyaos.conf: Priority=10, above the default installation's 0 (ADR-048 A15 amendment (l).6)" || fail "ruyaos.conf: not exactly one Priority=10 line"

# The pre-stage (lead-78 gate: bwrap cannot start inside podman build): sdk keeps a ref the SDK volume already has, install
# names build.sh when the bind-mounted repository is missing, and the Containerfile builds nothing with flatpak-builder.
mkdir -p "$fi_/sys/runtime/org.x.Sdk/x86_64/f44/active"
good_pins > "$fi_/pins"
out="$(FLATPAK_SYSTEM_DIR="$fi_/sys" bi_ sdk "$fi_/pins")"; rc=$?
[ "$rc" = 0 ] && expect_contains "build-installation: sdk keeps an SDK the volume already holds (no download)" "$out" "runtime/org.x.Sdk/x86_64/f44: already deployed" \
    || fail "build-installation: sdk with a deployed SDK: exit $rc, $out"
rm -rf "$fi_/sys"; mkdir -p "$fi_/sys"
out="$(FLATPAK_SYSTEM_DIR="$fi_/sys" bi_ sdk "$fi_/pins")"; rc=$?
[ "$rc" != 0 ] && pass "build-installation: sdk installs (here: the fake flatpak's install fails) when the volume has no SDK" || fail "build-installation: sdk skipped an SDK that is not deployed: $out"
mkdir -p "$fi_/empty-repo"
out="$(RUYA_FLATPAK_CONF=/nonexistent bi_ install "$fi_/pins" "$fi_/empty-repo" "$fi_/manager-apps" "$fi_/base.list" "$fi_/out2" "$here/../image/security-baseline.json")"; rc=$?
[ "$rc" != 0 ] && expect_contains "build-installation: install without output/flatpak-repo names build.sh" "$out" "scripts/build.sh builds output/flatpak-repo before podman build" \
    || fail "build-installation: install with an empty repository: exit $rc, $out"
fp_stage="$(sed -n '/^FROM flatpak-platform AS first-party$/,/^FROM /p' "$cf")"
grep -Eq '^RUN --mount=type=bind,source=output/flatpak-repo,target=/src/repo \\$' <<<"$fp_stage" && grep -q 'build-installation.sh install /src/flatpak/pins /src/repo ' <<<"$fp_stage" \
    && pass "Containerfile: the stage first-party installs from the bind-mounted output/flatpak-repo" || fail "Containerfile: the stage first-party does not bind-mount output/flatpak-repo at /src/repo"
bi_file="$here/../image/flatpak/build-installation.sh"
cp_line="$(grep -n 'cp -r --no-preserve=mode "\$repo" "\$work/repo"' "$bi_file" | head -1 | cut -d: -f1)"
ra_line="$(grep -n 'flatpak remote-add .*ruyaos-first-party' "$bi_file" | head -1 | cut -d: -f1)"
[ -n "$cp_line" ] && [ -n "$ra_line" ] && [ "$cp_line" -lt "$ra_line" ] && grep -q 'chmod -R u=rwX,go=rX "\$work/repo"' "$bi_file" \
    && pass "build-installation: install pulls from a copy of the repository with normal modes (WSL on NTFS writes every file 0777; the assert refuses it)" \
    || fail "build-installation: install must copy the repository with normal modes (cp --no-preserve=mode, chmod) before remote-add"
expect_lacks "Containerfile: no stage runs flatpak-builder or installs the SDK (build.sh's pre-stage does)" \
    "$(grep -E 'build-installation\.sh (sdk|build) ' "$cf" || true)" "build-installation"
expect_lacks "Containerfile: nothing copies a first-party-build stage" "$(grep -E 'first-party-build' "$cf" || true)" "first-party-build"
ci_="$here/../.containerignore"
[ "$(grep -nx 'output' "$ci_" | cut -d: -f1)" -lt "$(grep -nx '!output/flatpak-repo' "$ci_" | cut -d: -f1)" ] 2>/dev/null \
    && pass ".containerignore: output/ stays out of the build context except output/flatpak-repo" || fail ".containerignore: no '!output/flatpak-repo' after 'output'"
bs_="$here/build.sh"
[ -n "$(grep -n '^ruya_first_party_repo ' "$bs_")" ] && [ "$(grep -n '^ruya_first_party_repo ' "$bs_" | cut -d: -f1)" -lt "$(grep -n '^podman build \\$' "$bs_" | head -1 | cut -d: -f1)" ] \
    && pass "build.sh: the pre-stage runs before podman build" || fail "build.sh: ruya_first_party_repo is not called before podman build"

# lib-flatpak-repo.sh with a fake podman: the tools stage, the privileged run with the SDK volume, the input key (an
# unchanged tree builds nothing, a host build folder does not count, a source change rebuilds), old SDK volumes removed.
# The fake tree has folders of its own names (its build-inputs lists them), so no source of the shell or an app is an
# input of these fixtures (test-parts.json).
fpr="$tmp/fp-repo"; mkdir -p "$fpr/bin" "$fpr/tree/image/flatpak" "$fpr/tree/lib-src" "$fpr/tree/programs/x/build-win"
cat > "$fpr/bin/podman" <<'FP'
#!/bin/sh
echo "podman $*" >> "$FAKE_PODMAN_LOG"
case "$1" in
    build) exit 0 ;;
    image) echo sha256:fake-tools ;;
    run) for a in "$@"; do case "$a" in *:/repo) r="${a%:/repo}"; mkdir -p "$r"; [ -n "${FAKE_NO_REPO:-}" ] || : > "$r/config" ;; esac; done ;;
    volume) [ "$2" != ls ] || printf '%s\n' $FAKE_VOLUMES ;;
    *) exit 3 ;;
esac
FP
chmod +x "$fpr/bin/podman"
cp "$here/../image/flatpak/pins" "$fpr/tree/image/flatpak/pins"; echo m > "$fpr/tree/image/flatpak/first-party"
printf '%s\n' '# comment' '' lib-src programs image/flatpak '!programs/*/build*' > "$fpr/tree/image/flatpak/build-inputs"
echo k > "$fpr/tree/lib-src/k.cpp"; echo a > "$fpr/tree/programs/x/a.qml"; echo 1 > "$fpr/tree/programs/x/build-win/junk"
fp_run() { # [env assignment]: runs ruya_first_party_repo in the fake tree; the podman calls go to $fpr/log
    : > "$fpr/log"
    (cd "$fpr/tree" && set -o pipefail && export "${1:-X=}" FAKE_PODMAN_LOG="$fpr/log" PATH="$fpr/bin:$PATH" && source "$here/lib-flatpak-repo.sh" && ruya_first_party_repo) 2>&1
}
fp_vol="$(cd "$fpr/tree" && source "$here/lib-flatpak-repo.sh" && ruya_first_party_volume)"
out="$(fp_run "FAKE_VOLUMES=ruyaos-flatpak-sdk-000000000000 other $fp_vol")"; rc=$?
fp_log="$(cat "$fpr/log")"
[ "$rc" = 0 ] && grep -q '^podman build --target first-party-tools .*-t localhost/ruyaos-cache:first-party-tools \.$' <<<"$fp_log" \
    && pass "lib-flatpak-repo: builds and tags the stage first-party-tools" || fail "lib-flatpak-repo: first run: exit $rc, $out, $fp_log"
grep -q "^podman run --rm --privileged -v $fp_vol:/var/lib/flatpak -v .*:/src/tree:ro -v .*/output/flatpak-repo:/repo localhost/ruyaos-cache:first-party-tools bash -c" <<<"$fp_log" \
    && [ -f "$fpr/tree/output/flatpak-repo/config" ] && [ -s "$fpr/tree/output/flatpak-repo.key" ] \
    && pass "lib-flatpak-repo: a privileged run with the SDK volume, the read-only tree and output/flatpak-repo; the key is kept" || fail "lib-flatpak-repo: the run: $fp_log"
expect_contains "lib-flatpak-repo: the run installs the SDK and then builds" "$fp_log" 'build-installation.sh" sdk "$b/pins"'
[[ "$fp_vol" =~ ^ruyaos-flatpak-sdk-[0-9a-f]{12}$ ]] && grep -q '^podman volume rm ruyaos-flatpak-sdk-000000000000$' <<<"$fp_log" && ! grep -q "volume rm \(other\|$fp_vol\)" <<<"$fp_log" \
    && pass "lib-flatpak-repo: the SDK volume of an older pin is removed, the current one and others are kept" || fail "lib-flatpak-repo: volumes: '$fp_vol', $fp_log"
echo 2 > "$fpr/tree/programs/x/build-win/junk"
out="$(fp_run)"; rc=$?
[ "$rc" = 0 ] && ! grep -q '^podman run' "$fpr/log" && expect_contains "lib-flatpak-repo: unchanged inputs (a host build folder changed) build nothing" "$out" "unchanged inputs" \
    || fail "lib-flatpak-repo: an unchanged tree ran a build: exit $rc, $out"
for f in lib-src/k.cpp programs/x/a.qml image/flatpak/first-party; do
    echo b > "$fpr/tree/$f"
    out="$(fp_run)"; rc=$?
    [ "$rc" = 0 ] && grep -q '^podman run' "$fpr/log" && pass "lib-flatpak-repo: a changed source ($f) rebuilds the repository" || fail "lib-flatpak-repo: a changed source ($f) built nothing: exit $rc, $out"
done
# The key covers all of build-inputs or there is no build: a folder that is gone, a list without a folder, no list.
fp_list="$(cat "$fpr/tree/image/flatpak/build-inputs")"
for c in "a folder that does not exist|$fp_list"$'\n'"gone" "no folder|# none" "no list|"; do
    [ "${c%%|*}" = "no list" ] && rm "$fpr/tree/image/flatpak/build-inputs" || printf '%s\n' "${c#*|}" > "$fpr/tree/image/flatpak/build-inputs"
    out="$(fp_run)"; rc=$?
    [ "$rc" != 0 ] && ! grep -q '^podman run' "$fpr/log" && pass "lib-flatpak-repo: build-inputs with ${c%%|*} fails before the build" || fail "lib-flatpak-repo: build-inputs with ${c%%|*}: exit $rc, $out"
done
printf '%s\n' "$fp_list" > "$fpr/tree/image/flatpak/build-inputs"
# The real list holds the folder of every manifest the build reads.
fp_missing=""
while read -r m; do
    case "$m" in '' | '#'*) continue ;; esac
    covered=""
    while read -r d; do case "$d" in '' | '#'* | '!'*) ;; *) case "$m" in "$d"/*) covered=1 ;; esac ;; esac; done < "$here/../image/flatpak/build-inputs"
    [ -n "$covered" ] || fp_missing="$fp_missing $m"
done < "$here/../image/flatpak/first-party"
[ -z "$fp_missing" ] && pass "lib-flatpak-repo: build-inputs covers every manifest of first-party" || fail "lib-flatpak-repo: build-inputs does not cover:$fp_missing"
echo c > "$fpr/tree/lib-src/k.cpp"
out="$(fp_run FAKE_NO_REPO=1)"; rc=$?
[ "$rc" != 0 ] && [ ! -e "$fpr/tree/output/flatpak-repo.key" ] && expect_contains "lib-flatpak-repo: a run that leaves no repository fails" "$out" "has no repository after the build" \
    || fail "lib-flatpak-repo: a run without a repository passed: exit $rc, $out"

# RUY-1722: `flatpak build-export --runtime` refuses a build folder without files/ ("not initialized") and exports the
# runtime's files from usr/ (opendir fails without it): every folder a check exports as a runtime is given both, or is
# rt_init's (lib/vm-flatpak-rt.sh), which makes both. Two checks once wrote a runtime's files into files/ only. Both
# must be in the function that exports (from its `name() {` line to the export), not anywhere in the file; rt_init's
# $work/rt is made by rt_init in a script that calls it.
rt_layout_bad=""
for f in "$here"/vm-*.sh; do
    while IFS=: read -r no l; do
        d="$(echo "${l#*build-export --runtime }" | grep -o '"[^"]*"' | sed -n 2p | tr -d '"')"
        from="$(head -n "$no" "$f" | grep -n '^ *[A-Za-z_][A-Za-z0-9_]*() *{' | tail -1 | cut -d: -f1)"
        body="$(sed -n "${from:-1},${no}p" "$f")"
        case "$d" in
        '$work/rt'|'$RT_WORK/rt') grep -q 'rt_init' "$f" && continue ;;   # rt_init's folder, re-exported where needed
        esac
        { echo "$body" | grep -qF "$d/usr" && echo "$body" | grep -qF "$d/files"; } || rt_layout_bad="$rt_layout_bad $(basename "$f"):$no:$d"
    done < <(grep -n 'build-export --runtime ' "$f")
done
[ -z "$rt_layout_bad" ] && pass "every runtime a check exports has files/ and its files in usr/ (RUY-1722)" \
    || fail "a runtime build folder without files/ or usr/:$rt_layout_bad"

#@@ shared imginst-fake
# RUY-1644 (ADR-048 A15.6): the readers of a running instance's record (lib/vm-flatpak-rt.sh fp_*), and the two checks that
# ask which installation an app ran from: vm-session-check.sh duplicate-id (an image app's id installed in /var as well:
# the image's copy runs, Library1 lists it once) and vm-platform-check.sh imageinst (the installation's file, remotes,
# refs and labels, the Platform1 launch of the image app, read-only update/repair/uninstall, a /var runtime of the same
# ref, no AVC). One fake over flatpak, busctl, systemd-run, journalctl, getent, id and ls (-dLZ) and a fake image
# installation on disk; FAKE_BUG breaks one fact. RUY-1949: a run of either check is some 100 to 200 forks of the fake,
# so the runs are spread over the sections image-installation-* below, each under 300 s idle; this block is their common
# fake, dupid() and imginst() run one check once.
ii="$tmp/imginst"; mkdir -p "$ii/bin" "$ii/run/1001/.flatpak" "$ii/proc" "$ii/work" "$ii/swork" "$ii/home" "$ii/state"
ii_app=org.ruyaos.RomManager
printf '%s' "$ii" > "$ii/shown.path"
ii_root="$ii/root"
mkdir -p "$ii_root/repo/refs/heads/app/$ii_app/x86_64" "$ii_root/app/$ii_app/x86_64/stable/c0/files/bin" "$ii_root/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c1/files"
echo c0 > "$ii_root/repo/refs/heads/app/$ii_app/x86_64/stable"; echo x > "$ii_root/app/$ii_app/x86_64/stable/c0/files/bin/rom-manager"
printf '[core]\nrepo_version=1\nmode=bare-user-only\n' > "$ii_root/repo/config"
# The image copy's exported desktop entry: Library1's title is its Name= (RUY-1667), not what `flatpak list` prints.
mkdir -p "$ii_root/exports/share/applications"
printf '[Desktop Entry]\nName=ROM Manager\nName[de]=ROM-Verwaltung\nExec=rom-manager\nType=Application\n' > "$ii_root/exports/share/applications/$ii_app.desktop"
# The conf and the manager door's list are the repository's own files (the checks read them as the image has them).
sed "s|^Path=.*|Path=$ii_root|" "$here/../image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf" > "$ii/ruyaos.conf"
cp "$here/../image/rootfs/usr/share/ruyaos/platform/manager-apps" "$ii/manager-apps"
# The reserved refs as the image build writes them for the fake's installation (RUY-1668).
printf '%s\n' "flathub org.freedesktop.Platform.GL." "name org.fedoraproject.KDE6Platform" "name org.fedoraproject.Platform.GL" "name org.fedoraproject.Platform.GL.default" \
    "name org.ruyaos.Platform" "name org.ruyaos.RomManager" "prefix org.fedoraproject.Platform.GL." "prefix org.ruyaos.Platform." > "$ii/reserved-refs"
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$ii/fake.py" <<'PYEOF'
import json, os, sys
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
ii = os.environ["FAKE_II"]
root = ii + "/root"
# What the fake prints is the checks' own path (a native python on Windows rewrites an environment path to C:/...).
shown = open(ii + "/shown.path").read()
APP = "org.ruyaos.RomManager"
REMOTE_PLAT, REMOTE_SESS = "ruya-platform-test", "ruyaos-session-test"
SHADOW = "runtime/org.fedoraproject.KDE6Platform/x86_64/f44"
# (l).6, RUY-1668: the image's own GL driver ref, shadowed in /var by the check; its commits in each installation.
EXT, EXT_ID, EXT_IMG, EXT_VAR = "runtime/org.fedoraproject.Platform.GL.default/x86_64/f44", "org.fedoraproject.Platform.GL.default", "c7img", "c8var"
# ADR-053, RUY-1686: the extension the app's own point mounts at /app/ruyaos, shadowed the same way (state flag "pext").
PEXT, PEXT_ID, PEXT_IMG, PEXT_VAR = "runtime/org.ruyaos.Platform/x86_64/0", "org.ruyaos.Platform", "c3img", "c4var"
# Each shadowed extension: its ref, id, state flag (also the prefix of its FAKE_BUGs) and commits.
EXTS = [(EXT, EXT_ID, "ext", EXT_IMG, EXT_VAR), (PEXT, PEXT_ID, "pext", PEXT_IMG, PEXT_VAR)]
# vm-session-check.sh's runtime and the app `display` leaves on it (state flag "wclient", RUY-1722).
RT, WCLIENT = "@FIXTURE_NS@.TestRuntime", "@FIXTURE_NS@.TestWaylandClient"
line = " ".join(args)
def flag(name):
    return os.path.exists(ii + "/state/" + name)
def set_flag(name, on):
    path = ii + "/state/" + name
    if on:
        open(path, "w").write("1")
    elif os.path.exists(path):
        os.remove(path)
def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(text)
PENDING = ii + "/state/pending"
def put_later(files):
    # [(path, text), ...] written at the check's next `sleep` (this fake's own, below): what the guest writes after Launch
    # answered (the instance's folder, RUY-1722) or after bwrap named the child (the sandbox's root). No wall clock:
    # the prelude's sleep returns at once.
    put(PENDING, json.dumps(files))
if tool == "sleep":
    if os.path.exists(PENDING):
        for p, t in json.loads(open(PENDING).read()):
            put(p, t)
        os.remove(PENDING)
    sys.exit(0)
if tool == "flatpak":
    verb = args[0]
    image = "--installation=ruyaos" in args
    if verb == "list":
        if image and "--columns=ref" in args:
            # What `flatpak list --columns=ref` really prints: id/arch/branch, with no app/ or runtime/ prefix (RUY-1667).
            refs = ["org.fedoraproject.KDE6Platform/x86_64/f44", "org.fedoraproject.Platform.GL.default/x86_64/f44",
                    "org.ruyaos.Platform/x86_64/0", "%s/x86_64/stable" % APP]
            if "list_missing" in bugs:
                refs.pop(1)
            if "list_extra" in bugs:
                refs.append("org.example.Extra/x86_64/1")
            if "list_prefixed" in bugs:
                refs = [("app/" if r.startswith(APP) else "runtime/") + r for r in refs]
            print("\n".join(refs))
        elif image:
            # The installation has no appstream data: the name falls back to the id's last part (RUY-1667).
            print(APP + "\tRomManager")
        else:
            for name, on in [(APP, flag("dup")), (RT, flag("wclient")), (WCLIENT, flag("wclient"))]:
                print(name + "\t" + REMOTE_SESS) if on else None
        sys.exit(0)
    if verb == "remotes":
        if "remote" in bugs:
            print("ruyaos-remote")
        sys.exit(0)
    if verb == "update":
        if "mutate" in bugs:
            put(root + "/repo/refs/heads/new", "x")
        print("Nothing to do.")
        sys.exit(0)
    if verb == "repair":
        print("error: Failed to ostree fsck: Read-only file system")
        sys.exit(1)
    if verb == "uninstall" and image:
        if "uninstall_ok" in bugs:
            os.remove("%s/app/%s/x86_64/stable/c0/files/bin/rom-manager" % (root, APP))
            sys.exit(0)
        print("error: Failed to remove %s: Read-only file system" % APP)
        sys.exit(1)
    if verb == "uninstall":
        # As flatpak: a runtime an installed app still needs is refused, and nothing of the transaction is left out
        # (the app the runtime is needed for is display's, RUY-1722).
        if RT in args and WCLIENT not in args and flag("wclient"):
            print("error: Failed to uninstall %s: Can't remove %s/x86_64/stable, it is needed for: %s" % (RT, RT, WCLIENT))
            sys.exit(1)
        set_flag("wclient", False) if WCLIENT in args else None
        if "leftover" not in bugs:
            set_flag("dup", False)
        set_flag("shadow", False) if SHADOW in args else None
        for ref, _, f, _, _ in EXTS:
            set_flag(f, False) if ref in args else None
        sys.exit(0)
    for ref, ext_id, f, img, var in EXTS:
        if verb == "info" and "-c" in args and ref in args:
            if image:
                print(img)
            elif flag(f):
                print(var)
            else:
                sys.exit(1)
            sys.exit(0)
        if verb == "info" and "--show-origin" in args and ext_id in args:
            if flag(f):
                print(REMOTE_PLAT)
                sys.exit(0)
            sys.exit(1)
    if verb == "info":
        if image:
            sys.exit(1 if "no_app" in bugs or "no_image" in bugs else 0)
        if "--show-origin" in args:
            if flag("shadow"):
                print(REMOTE_PLAT)
                sys.exit(0)
            sys.exit(1)
        if args[-1] in (RT, WCLIENT):
            sys.exit(0 if flag("wclient") else 1)
        sys.exit(0 if flag("dup") and args[-1] == APP else 1)
    if verb == "install":
        for ref, _, f, _, _ in EXTS:
            if ref in args:
                if f + "_fail" in bugs:
                    print("error: no such remote")
                    sys.exit(1)
                set_flag(f, True)
                sys.exit(0)
        if SHADOW in args:
            if "shadow_fail" in bugs:
                print("error: no such remote")
                sys.exit(1)
            set_flag("shadow", True)
        elif APP in args:
            if "install_fail" in bugs:
                sys.exit(1)
            set_flag("dup", True)
        sys.exit(0)
    if verb == "build-export" and "--runtime" in args:
        # As flatpak: a runtime's build folder needs files/ (else "not initialized") and its files in usr/ (RUY-1722).
        d = args[-2]
        if not os.path.isdir(d + "/files"):
            print("error: Build directory %s not initialized, use flatpak build-init" % d)
            sys.exit(1)
        if not os.path.isdir(d + "/usr"):
            print("error: opendir(%s/usr): No such file or directory" % d)
            sys.exit(1)
    sys.exit(0)  # remote-add, remote-delete, build-export, build-finish, override
if tool == "systemd-run" and "ruyaos-shadow-marker" in line:
    # (l).6 and ADR-053: the image's app started as the profile user, printing its whole record and whether the /var
    # copy's marker is mounted where the probe looks (the GL driver's folder, or /app/ruyaos for the Platform extension):
    # a /var copy wins when the conf puts ruyaos below the default installation (FAKE_BUG <flag>_wins: always,
    # <flag>_never: never; <flag>_dead: the run dies). Its extra-args has --device=input only when the run was given it.
    probed = "pext" if "/app/ruyaos/ruyaos-shadow-marker" in line else "ext"
    if probed + "_dead" in bugs:
        print("error: bwrap: no extension")
        sys.exit(1)
    prio = [l for l in open(ii + "/ruyaos.conf").read().splitlines() if l.startswith("Priority=")]
    var = {f: flag(f) and f + "_never" not in bugs and (f + "_wins" in bugs or prio == ["Priority=-1"]) for _, _, f, _, _ in EXTS}
    ctx = "--device=input;" if "--device=input" in args else ""
    for l in ["[Application]", "name=" + APP, "", "[Instance]", "instance-id=4", "extra-args=%s--usb-list=;--usb-list=;" % ctx,
              "runtime-extensions=%s=%s" % (EXT_ID, EXT_VAR if var["ext"] else EXT_IMG),
              "app-extensions=%s=%s" % (PEXT_ID, PEXT_VAR if var["pext"] else PEXT_IMG)]:
        print("info-file " + l)
    print("marker present" if var[probed] else "marker absent")
    print("probe end")
    sys.exit(0)
if tool == "systemd-run":
    # h.2: the image's app started as the profile user, printing its record from inside the sandbox.
    if "probe_dead" in bugs:
        print("error: bwrap: no runtime")
        sys.exit(1)
    for p in ['"/run"', '"/var/run"', '"/usr/share/ruyaos/flatpak/no-user"']:
        print("F: Not replacing %s with tmpfs, as it is reserved" % p)
    runtime = shown + "/root/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c1/files"
    if flag("shadow") and "shadow_loses" not in bugs:
        runtime = "/var/lib/flatpak/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c9/files"
    print("info app-path=%s/root/app/%s/x86_64/stable/c0/files" % (shown, APP))
    print("info runtime-path=" + runtime)
    print("probe end")
    sys.exit(0)
if tool == "busctl":
    if "get-property" in args:
        print('s "p1"')
    elif "ListProfiles" in args:
        print('a(ssssb) 1 "p1" "Player One" "#aabbcc" "admin" true')
    elif "SwitchTo" in args:
        print('suu "ok" 0 0')
    elif "Launch" in args:
        if "launch_fail" in bugs:
            print('ss "launch-failed" ""')
            sys.exit(0)
        n = int(open(ii + "/state/n").read()) + 1 if flag("n") else 1
        put(ii + "/state/n", str(n))
        inst = "%09d" % (100000000 + n)
        unit = "ruya-app-ruya-p1-%s.service" % APP
        put(ii + "/state/running", unit)
        app_path = "%s/root/app/%s/x86_64/stable/c0/files" % (shown, APP)
        runtime = "%s/root/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c1/files" % shown
        if "app_var" in bugs or "dup_ran" in bugs:
            app_path = "/var/lib/flatpak/app/%s/x86_64/stable/c9/files" % APP
        if "runtime_var" in bugs:
            runtime = "/var/lib/flatpak/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c9/files"
        sockets = "wayland;" + ("session-bus;" if "ctx_socket" in bugs else "")
        fs = ("host;" if "ctx_host" in bugs else "") + "/run/ruya-ui:ro;"
        text = "[Application]\nname=%s\nruntime=runtime/org.fedoraproject.KDE6Platform/x86_64/f44\n\n[Instance]\ninstance-id=%s\napp-path=%s\nruntime-path=%s\nextra-args=--device=input;--usb-list=;--usb-list=;\nruntime-extensions=%s=%s\napp-extensions=%s=%s\n\n[Context]\nsockets=%s\nfilesystems=%s\n" % (APP, inst, app_path, runtime, EXT_ID, EXT_IMG, PEXT_ID, PEXT_IMG, sockets, fs)
        if "ctx_talk" in bugs:
            text += "\n[Session Bus Policy]\norg.freedesktop.Flatpak=talk\n"
        # late: the instance's folder comes after Launch answered; late_root: the child's root shows the app's files
        # after its pid is known (bwrap names it before the child moved into the sandbox, RUY-1722). Both at the
        # check's next sleep.
        now, later = [], []
        if "no_record" not in bugs:
            now.append(("%s/run/1001/.flatpak/%s/info" % (ii, inst), text))
            if "no_child" not in bugs:
                now.append(("%s/run/1001/.flatpak/%s/bwrapinfo.json" % (ii, inst), '{\n  "pid": 4241,\n  "child-pid": 4242\n}\n'))
                if "no_qmldir" not in bugs:
                    now.append((ii + "/proc/4242/status", "Name:\tbwrap\n"))
                    (later if "late_root" in bugs else now).append((ii + "/proc/4242/root/app/ruyaos/qml/RuyaKit/qmldir", "module RuyaKit\n"))
        if "late" in bugs:
            now, later = [], now + later
        for p, t in now:
            put(p, t)
        if later:
            put_later(later)
        if "dup_ran" in bugs:
            put(ii + "/home/.var/app/%s/data/duplicate-id-ran" % APP, "ran\n")
        print('ss "ok" "%s"' % unit)
    elif "Stop" in args:
        if "stop_stuck" not in bugs:
            set_flag("running", False)
            base = ii + "/run/1001/.flatpak"
            for d in os.listdir(base):
                for f in os.listdir(base + "/" + d):
                    os.remove(base + "/" + d + "/" + f)
                os.rmdir(base + "/" + d)
        print('s "ok"')
    elif "ListRunning" in args:
        print('aa{sv} 1 1 "instance" s "%s"' % open(ii + "/state/running").read() if flag("running") else "aa{sv} 0")
    elif args[-3:] == ["ListItems", "s", ""]:
        def s(v):
            return {"type": "s", "data": v}
        title = APP if "dup_wrongtitle" in bugs else "ROM Manager"
        inst = [{"id": s("flatpak:" + APP), "source": s("flatpak")}]
        if "dup_twoinst" in bugs:
            inst.append({"id": s("flatpak:" + APP), "source": s("flatpak")})
        rec = {"id": s("flatpak:" + APP), "title": s(title), "source": s("flatpak"), "installations": {"type": "aa{sv}", "data": inst}}
        recs = [rec] + ([dict(rec)] if "dup_two" in bugs else [])
        print(json.dumps({"type": "saa{sv}", "data": ["ok", recs]}))
    sys.exit(0)
if tool == "journalctl":
    if "-b" in args and "--since" in args and "avc" in bugs:
        print("type=AVC msg=audit(1.2:3): avc:  denied  { read } for  pid=1 comm=\"flatpak\" name=\"app\" scontext=a tcontext=b tclass=dir")
    sys.exit(0)
if tool == "getent":
    print("ruya-p1:x:1001:1001:RuyaOS profile:%s/home:/usr/sbin/nologin" % shown)
    sys.exit(0)
if tool == "id":
    print("1001")
    sys.exit(0)
if tool == "ruya-platform":
    # --check-instance: the door's report on the record on stdin (the rule itself is Rust's, tested by cargo test);
    # keys_refused answers as the rule does for a record it refuses. Beside it the fake answers as the rule does for
    # the records the (m).5 and ADR-053 cases make: no --device=input refuses extra-args, the /var commit of the image's
    # GL driver refuses runtime-extensions (ext_admits: it does not), an absent app-extensions (the app declares a
    # point) or the /var commit of the Platform extension refuses app-extensions (pext_admits: the /var commit does not).
    if args != ["--check-instance"]:
        sys.exit(2)
    sect, keys = "", {}
    for l in sys.stdin.read().splitlines():
        if l.startswith("["):
            sect = l
        elif sect == "[Instance]" and "=" in l:
            k, v = l.split("=", 1)
            keys[k] = v
    for k in ["app-path", "runtime-path", "original-app-path", "original-runtime-path", "extra-args", "devel", "build", "sandbox",
              "runtime-extensions", "app-extensions"]:
        print("%s=%s" % (k, keys.get(k, "(none)")))
    ext = keys.get("runtime-extensions", "").split(";")
    if "keys_refused" in bugs or not keys.get("extra-args", "").startswith("--device=input;"):
        print("keys: refused (extra-args)")
        sys.exit(1)
    if "%s=%s" % (EXT_ID, EXT_VAR) in ext and "ext_admits" not in bugs:
        print("keys: refused (runtime-extensions)")
        sys.exit(1)
    if "app-extensions" not in keys or ("%s=%s" % (PEXT_ID, PEXT_VAR) in keys["app-extensions"].split(";") and "pext_admits" not in bugs):
        print("keys: refused (app-extensions)")
        sys.exit(1)
    print("keys: admitted")
    sys.exit(0)
if tool == "ls":
    # ls -dLZ <path>: the SELinux label first. Anything else is the real ls.
    if "-dLZ" in args:
        p = args[-1]
        print("%s %s" % ("system_u:object_r:unlabeled_t:s0" if "label" in bugs and p.endswith("/app") else "system_u:object_r:lib_t:s0", p))
        sys.exit(0)
    os.execv(os.environ["FAKE_REAL_LS"], ["ls"] + args)
PYEOF
for t in flatpak busctl systemd-run journalctl getent ls ruya-platform sleep; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$ii/fake.py" "$t" > "$ii/bin/$t"; chmod +x "$ii/bin/$t"
done
# id -u <the profile user> is 1001 (the guest has the user, a host does not); anything else is the real id.
printf '#!/bin/sh\ncase "$2" in ruya-p1) echo 1001 ;; ruya-shell) echo 1000 ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$ii/bin/id"
printf '#!/bin/sh\nexit 0\n' > "$ii/bin/ldd"
chmod +x "$ii/bin/id" "$ii/bin/ldd"
ii_env() { # <command...>: runs it with the fake image installation
    env FAKE_II="$ii" FAKE_REAL_LS="$(command -v ls)" RT_SRC_ROOT="$rtroot/src" \
        PLAT_IMAGE_ROOT="$ii_root" PLAT_IMAGE_CONF="$ii/ruyaos.conf" PLAT_MANAGER_APPS="$ii/manager-apps" PLAT_RUN_USER="$ii/run" PLAT_PROC="$ii/proc" PLAT_WORK="$ii/work" PLAT_BIN="$ii/bin/ruya-platform" \
        PLAT_RESERVED_REFS="$ii/reserved-refs" \
        SESSION_IMAGE_CONF="$ii/ruyaos.conf" SESSION_WORK="$ii/swork" SESSION_RUN_USER="$ii/run" \
        PATH="$ii/bin:$shims:$PATH" "$@" 2>&1
}
ii_reset() { rm -rf "$ii/state" "$ii/run/1001/.flatpak" "$ii/home/.var" "$ii/proc/4242"; mkdir -p "$ii/state" "$ii/run/1001/.flatpak"; }
# ii_stale: a dead instance's folder of the app from an earlier run, as Flatpak keeps it until its next run tidies up:
# a record of a /var copy without the console's --device=input, and a child that is gone (RUY-1722).
ii_stale() {
    mkdir -p "$ii/run/1001/.flatpak/000000009"
    printf '[Application]\nname=%s\n\n[Instance]\ninstance-id=000000009\napp-path=/var/lib/flatpak/app/%s/x86_64/stable/c9/files\nextra-args=--usb-list=;\n' \
        "$ii_app" "$ii_app" > "$ii/run/1001/.flatpak/000000009/info"
    printf '{\n  "pid": 4240,\n  "child-pid": 4239\n}\n' > "$ii/run/1001/.flatpak/000000009/bwrapinfo.json"
}
dupid() { ii_reset; ii_env bash "$here/vm-session-check.sh" duplicate-id; }
imginst() { ii_reset; ii_env bash "$here/vm-platform-check.sh" imageinst; }
# imginst_case <bug>:<FAIL line>: an imageinst run with that bug FAILs with the line and ends failed.
imginst_case() {
    out="$(FAKE_BUG="${1%%:*}" imginst)"
    expect_contains "platform imageinst: ${1%%:*} FAILs" "$out" "${1#*:}"
    expect_contains "platform imageinst: ${1%%:*} ends failed" "$out" "SOME CHECKS FAILED"
}

#@@ section image-installation uses imginst-fake
echo "== the image's installation: fp_* readers, vm-session-check.sh duplicate-id, vm-platform-check.sh imageinst (RUY-1644) =="
# --- the fp_* readers of lib/vm-flatpak-rt.sh
fpd="$tmp/fp"; mkdir -p "$fpd/.flatpak/100" "$fpd/.flatpak/200" "$fpd/.flatpak/300"
printf '[Application]\nname=org.example.One\n\n[Instance]\napp-path=/usr/lib/ruyaos/flatpak/app/org.example.One/x86_64/stable/c/files\nruntime-path=/r\n' > "$fpd/.flatpak/100/info"
printf '[Application]\nname=org.example.Two\n\n[Instance]\napp-path=/var/lib/flatpak/app/org.example.Two/x86_64/stable/c/files\nextra-args=--foo\n\n[Context]\nfilesystems=host;/run/x:ro;\n' > "$fpd/.flatpak/200/info"
printf '[Application]\nname=org.example.One\n\n[Instance]\napp-path=/var/lib/flatpak/app/org.example.One/x86_64/stable/c/files\n' > "$fpd/.flatpak/300/info"
printf '{\n  "pid": 7,\n  "child-pid": 4242\n}\n' > "$fpd/.flatpak/200/bwrapinfo.json"
touch -d '2026-01-01 00:00:00' "$fpd/.flatpak/100/info" "$fpd/.flatpak/200/info"; touch -d '2026-01-02 00:00:00' "$fpd/.flatpak/300/info"
fp() { ( . "$here/lib/vm-flatpak-rt.sh"; "$@" ); }
[ "$(fp fp_instance_dir "$fpd" org.example.Two)" = "$fpd/.flatpak/200" ] && pass "fp_instance_dir: the folder of the app's instance" || fail "fp_instance_dir of org.example.Two: '$(fp fp_instance_dir "$fpd" org.example.Two)'"
[ "$(fp fp_instance_dir "$fpd" org.example.One)" = "$fpd/.flatpak/300" ] && pass "fp_instance_dir: the newest of two instances of an app" || fail "fp_instance_dir of org.example.One: '$(fp fp_instance_dir "$fpd" org.example.One)'"
[ -z "$(fp fp_instance_dir "$fpd" org.example.Thr)" ] && [ -z "$(fp fp_instance_dir "$tmp/nowhere" org.example.One)" ] && pass "fp_instance_dir: nothing for an app that does not run or a folder that is not there" || fail "fp_instance_dir answered for an app that does not run"
[ -z "$(fp fp_instance_dir "$fpd" org.example)" ] && pass "fp_instance_dir: an id that only starts like another's is not it" || fail "fp_instance_dir matched a prefix of an id"
[ "$(fp fp_info_key "$fpd/.flatpak/200/info" Instance extra-args)" = "--foo" ] && [ "$(fp fp_info_key "$fpd/.flatpak/200/info" Context filesystems)" = 'host;/run/x:ro;' ] \
    && pass "fp_info_key: a key of a section, with its value as it is" || fail "fp_info_key: a value is not read"
[ -z "$(fp fp_info_key "$fpd/.flatpak/100/info" Instance extra-args)" ] && [ -z "$(fp fp_info_key "$fpd/.flatpak/100/info" Context app-path)" ] && [ -z "$(fp fp_info_key "$tmp/none" Instance x)" ] \
    && pass "fp_info_key: nothing for a key of another section, a key that is not there or a file that is not there" || fail "fp_info_key answered for a key it does not have"
[ "$(fp fp_child_pid "$fpd/.flatpak/200")" = 4242 ] && [ -z "$(fp fp_child_pid "$fpd/.flatpak/100")" ] && pass "fp_child_pid: bwrapinfo.json's child-pid, nothing before it is written" || fail "fp_child_pid: '$(fp fp_child_pid "$fpd/.flatpak/200")'"
# fp_launch_dir (RUY-1722): the launch's folder is the newest that is not the newest before it. Its `sleep` is a function
# here: each call is one second, and the folder of a launch that answered early is written at the first one.
fpl() { # <folder written at the first sleep, or -> <fp_launch_dir arguments...>: prints the answer, then "sleeps=<n>"
    ( . "$here/lib/vm-flatpak-rt.sh"; late="$1"; shift; slept=0
      sleep() { slept=$((slept + 1)); [ "$late" = - ] || [ -e "$late/info" ] || { mkdir -p "$late"; printf '[Application]\nname=org.example.One\n' > "$late/info"; touch -d '2026-01-03 00:00:00' "$late/info"; }; }
      fp_launch_dir "$@"; echo "sleeps=$slept" )
}
out="$(fpl - "$fpd" org.example.One "$fpd/.flatpak/100" 5)"
[ "$out" = "$fpd/.flatpak/300
sleeps=0" ] && pass "fp_launch_dir: a newer folder than the one before is the launch's, at once" || fail "fp_launch_dir with a newer folder: '$out'"
out="$(fpl - "$fpd" org.example.One "$fpd/.flatpak/300" 3)"
[ "$out" = "sleeps=3" ] && pass "fp_launch_dir: only the folder from before (a dead instance's): nothing after the given seconds" || fail "fp_launch_dir with only a stale folder: '$out'"
out="$(fpl "$fpd/.flatpak/400" "$fpd" org.example.One "$fpd/.flatpak/300" 30)"
[ "$out" = "$fpd/.flatpak/400
sleeps=1" ] && pass "fp_launch_dir: a record written after the launch answered is waited for" || fail "fp_launch_dir with a late record: '$out'"
rm -rf "$fpd/.flatpak/400"
# fp_app_pid (RUY-1723): child-pid is bwrap's own process (an empty environment, as on an image); the app is its first
# child, once its environment is there. 200's child 4243 runs the app; 4244, a later child, is not it.
fpp="$tmp/fpproc"; mkdir -p "$fpp/4242/task/4242" "$fpp/4243" "$fpp/4244"
: > "$fpp/4242/environ"; printf '4243 4244 \n' > "$fpp/4242/task/4242/children"
printf 'FLATPAK_ID=org.example.Two\0DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket\0' > "$fpp/4243/environ"
printf 'FLATPAK_ID=org.example.Two\0' > "$fpp/4244/environ"
[ "$(FP_PROC="$fpp" fp fp_app_pid "$fpd/.flatpak/200")" = 4243 ] && pass "fp_app_pid: the first child of bwrap's process, not bwrap's own (child-pid)" || fail "fp_app_pid: '$(FP_PROC="$fpp" fp fp_app_pid "$fpd/.flatpak/200")', want 4243"
[ -z "$(FP_PROC="$fpp" fp fp_app_pid "$fpd/.flatpak/100")" ] && pass "fp_app_pid: nothing before bwrapinfo.json names bwrap's process" || fail "fp_app_pid answered without a bwrapinfo.json"
: > "$fpp/4243/environ"
[ -z "$(FP_PROC="$fpp" fp fp_app_pid "$fpd/.flatpak/200")" ] && pass "fp_app_pid: nothing while the child has not exec'd the app (an empty environment)" || fail "fp_app_pid answered for a child without an environment"
rm -rf "$fpp/4243" "$fpp/4242/task"
[ -z "$(FP_PROC="$fpp" fp fp_app_pid "$fpd/.flatpak/200")" ] && pass "fp_app_pid: nothing once the sandbox's processes are gone" || fail "fp_app_pid answered for a gone process"
mkdir -p "$fpp/4242/task/4242" "$fpp/4243"; printf '4243 \n' > "$fpp/4242/task/4242/children"; printf 'FLATPAK_ID=org.example.Two\0' > "$fpp/4243/environ"
out="$(FP_PROC="$fpp" fpl - "$fpd" org.example.Two "" 2 app)"; out2="$(FP_PROC="$fpp" fpl - "$fpd" org.example.One "" 2 app)"
[ "$out" = "$fpd/.flatpak/200
sleeps=0" ] && [ "$out2" = "sleeps=2" ] && pass "fp_launch_dir app: only a folder whose sandbox runs the app" || fail "fp_launch_dir app: '$out' / '$out2'"
: > "$fpp/4243/environ"
out="$(FP_PROC="$fpp" fpl - "$fpd" org.example.Two "" 2 app)"
[ "$out" = "sleeps=2" ] && pass "fp_launch_dir app: not while bwrap's child has not exec'd the app" || fail "fp_launch_dir app with a child that has not exec'd: '$out'"
img=/usr/lib/ruyaos/flatpak
[ -z "$(fp fp_ran_from "$fpd/.flatpak/100/info" org.example.One $img)" ] && pass "fp_ran_from: an app-path below the installation's app/<id>/ is no problem" || fail "fp_ran_from: a good record is a problem: $(fp fp_ran_from "$fpd/.flatpak/100/info" org.example.One $img)"
out="$(fp fp_ran_from "$fpd/.flatpak/300/info" org.example.One $img)"
expect_contains "fp_ran_from: an app-path in /var is a problem" "$out" "app-path is '/var/lib/flatpak/app/org.example.One/x86_64/stable/c/files', not below $img/app/org.example.One/"
expect_contains "fp_ran_from: another installation's root is not the app's" "$(fp fp_ran_from "$fpd/.flatpak/100/info" org.example.One /var/lib/flatpak)" "not below /var/lib/flatpak/app/org.example.One/"
printf '[Instance]\nruntime-path=/r\n' > "$fpd/noapp.info"
expect_contains "fp_ran_from: a record with no app-path is a problem" "$(fp fp_ran_from "$fpd/noapp.info" org.example.One $img)" "the instance record has no app-path"
expect_contains "fp_ran_from: a missing file is a problem" "$(fp fp_ran_from "$tmp/none" org.example.One $img)" "the instance record has no app-path"
expect_contains "fp_ran_from: a sibling app's folder is not the app's" "$(fp fp_ran_from "$fpd/.flatpak/100/info" org.example.On $img)" "not below $img/app/org.example.On/"

# --- dup_listed (vm-session-check.sh): the judge of Library1's ListItems for an id two installations hold
dlsrc="$tmp/duplisted.sh"
sed -n '/^# --- dup_listed begin/,/^# --- dup_listed end/p' "$here/vm-session-check.sh" > "$dlsrc"
[ -s "$dlsrc" ] && pass "vm-session-check.sh has the dup_listed block" || fail "no dup_listed block in vm-session-check.sh"
dl() { # <app id> <title>: a ListItems reply on stdin
    bash -c ". '$dlsrc'; dup_listed \"\$1\" \"\$2\"" _ "$1" "$2"
}
jl() { # <reply JSON of ListItems built by the fake>
    FAKE_II="$ii" FAKE_BUG="$1" "$realpy" "$ii/fake.py" busctl --json=short call x y z ListItems s ""
}
[ "$(jl "" | dl org.ruyaos.RomManager "ROM Manager" | tr -d '\r')" = PASS ] && pass "dup_listed: one record, one installation, the image copy's title" || fail "dup_listed on a good reply: $(jl "" | dl org.ruyaos.RomManager "ROM Manager")"
for case in "dup_two:2 records hold flatpak:org.ruyaos.RomManager" "dup_twoinst:holds 2 installations, want 1" "dup_wrongtitle:is titled 'org.ruyaos.RomManager', the image copy is 'ROM Manager'"; do
    out="$(jl "${case%%:*}" | dl org.ruyaos.RomManager "ROM Manager" | tr -d '\r')"
    expect_contains "dup_listed: ${case%%:*} FAILs" "$out" "FAIL: "
    expect_contains "dup_listed: ${case%%:*} says why" "$out" "${case#*:}"
done
out="$(printf '{"type":"saa{sv}","data":["ok",[]]}' | dl org.ruyaos.RomManager "ROM Manager" | tr -d '\r')"
expect_contains "dup_listed: no record at all FAILs" "$out" "0 records hold flatpak:org.ruyaos.RomManager"
out="$(echo 'not json' | dl org.ruyaos.RomManager "ROM Manager" | tr -d '\r')"
expect_contains "dup_listed: no ListItems reply FAILs" "$out" "FAIL: no ListItems reply"

# --- vm-session-check.sh duplicate-id
out="$(dupid)"
for want in "PASS: $ii_app is installed in the image's installation ($ii_root)" "PASS: profile p1" "PASS: p1 signed in" "PASS: repository built" "PASS: both installations hold $ii_app" \
    "PASS: the instance ran from the image's copy: app-path is below $ii_root/app/$ii_app/" "PASS: the /var copy never ran" "PASS: ListItems holds flatpak:$ii_app once, titled 'ROM Manager'" \
    "PASS: the image's copy of $ii_app is still there" "info: app-path=$ii_root/app/$ii_app/x86_64/stable/c0/files"; do
    expect_contains "duplicate-id: $want" "$out" "$want"
done
expect_lacks "duplicate-id: no FAIL when all is well" "$out" "FAIL"
[ ! -e "$ii/state/dup" ] && pass "duplicate-id: the /var copy is uninstalled at the end" || fail "duplicate-id: the /var copy is still installed"
for case in "no_image:FAIL: $ii_app is not in the image's installation" "install_fail:FAIL: flatpak install of the /var copy failed" \
    "launch_fail:FAIL: Launch of $ii_app" "no_record:FAIL: no instance record of $ii_app" "app_var:FAIL: the instance did not run from the image's copy: app-path is '/var/lib/flatpak/app/$ii_app/" \
    "dup_ran:FAIL: the /var copy ran" "dup_two:FAIL: ListItems: 2 records hold flatpak:$ii_app" "dup_twoinst:FAIL: ListItems: flatpak:$ii_app holds 2 installations" \
    "dup_wrongtitle:FAIL: ListItems: flatpak:$ii_app is titled" "leftover:FAIL: still installed from ruyaos-session-test: $ii_app"; do
    ii_reset
    out="$(FAKE_BUG="${case%%:*}" ii_env bash "$here/vm-session-check.sh" duplicate-id)"
    expect_contains "duplicate-id: ${case%%:*} FAILs" "$out" "${case#*:}"
done
# RUY-1722: a dead instance's folder from before, and the launch's own written after Launch answered: the launch's is judged.
ii_reset; ii_stale
out="$(FAKE_BUG=late ii_env bash "$here/vm-session-check.sh" duplicate-id)"
expect_contains "duplicate-id: a stale instance folder is not the launch's" "$out" "PASS: the instance ran from the image's copy"
expect_lacks "duplicate-id: a stale instance folder and a late record: no FAIL" "$out" "FAIL"
# RUY-1722: `display` left its app on the shared runtime (the queue runs duplicate-id after it): the cleanup removes it too.
ii_reset; touch "$ii/state/wclient"
out="$(ii_env bash "$here/vm-session-check.sh" duplicate-id)"
expect_lacks "duplicate-id: display's app left on the runtime: no FAIL" "$out" "FAIL"
[ ! -e "$ii/state/wclient" ] && [ ! -e "$ii/state/dup" ] && pass "duplicate-id: display's app and the /var copy are uninstalled at the end" \
    || fail "duplicate-id: display's app or the /var copy is still installed"
mv "$ii_root/exports/share/applications/$ii_app.desktop" "$ii/desktop.away"
ii_reset
expect_contains "duplicate-id: an image copy without a desktop entry FAILs" "$(ii_env bash "$here/vm-session-check.sh" duplicate-id)" "FAIL: no Name= in $ii_root/exports/share/applications/$ii_app.desktop"
mv "$ii/desktop.away" "$ii_root/exports/share/applications/$ii_app.desktop"
grep -q 'fp_ran_from "\$dir/info" "\$image_app" "\$image_root"' "$here/vm-session-check.sh" && grep -q 'dup_listed "\$image_app" "\$image_title"' "$here/vm-session-check.sh" \
    && pass "duplicate-id judges with fp_ran_from and dup_listed" || fail "vm-session-check.sh duplicate-id does not use fp_ran_from and dup_listed"

#@@ section image-installation-imageinst uses imginst-fake
# --- vm-platform-check.sh imageinst: all well, a conf that is a link to a read-only file, an image runtime that wins, a
# stale instance folder and a late record or sandbox root
out="$(imginst)"
for want in "PASS: $ii/ruyaos.conf is exactly the installation ruyaos at $ii_root" "PASS: the installation has no remote" "PASS: its repo/config names no remote" "PASS: it ships no overrides/" \
    "PASS: it holds exactly the runtime, its GL extension, the Platform extension and the manager apps: org.fedoraproject.KDE6Platform/x86_64/f44 org.fedoraproject.Platform.GL.default/x86_64/f44 org.ruyaos.Platform/x86_64/0 $ii_app/x86_64/stable" \
    "PASS: $ii_root is system_u:object_r:lib_t:s0" "PASS: $ii_root/app/$ii_app/current is system_u:object_r:lib_t:s0" "PASS: Launch $ii_app: ruya-app-ruya-p1-$ii_app.service" \
    "info: [Instance] app-path=$ii_root/app/$ii_app/x86_64/stable/c0/files" "info: [Instance] extra-args=--device=input;--usb-list=;--usb-list=;" "info: [Instance] original-app-path=(none)" \
    "info: [Instance] instance-id=100000001" "info: [Instance] runtime-path=$ii_root/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/c1/files" "info: [Instance] original-runtime-path=(none)" \
    "info: [Instance] devel=(none)" "info: [Instance] build=(none)" "info: [Instance] sandbox=(none)" "info: check-instance: extra-args=--device=input;--usb-list=;--usb-list=;" "info: check-instance: keys: admitted" \
    "PASS: the manager door's key rule admits the launch's [Instance] keys ($ii/bin/ruya-platform --check-instance)" \
    "PASS: app-path is below $ii_root/app/$ii_app/" "PASS: runtime-path is below $ii_root/runtime/" "PASS: /app/ruyaos/qml/RuyaKit/qmldir is visible in the sandbox (pid 4242)" \
    "PASS: no permission the global override withdraws is in the app's effective context" "PASS: the instance ended through Session1 Stop" \
    "info: flatpak update --installation=ruyaos -y --noninteractive: exit 0, Nothing to do." "info: flatpak repair --installation=ruyaos : exit 1, error: Failed to ostree fsck: Read-only file system" \
    "PASS: after update, repair and uninstall the refs and the apps' folders hash as before" "PASS: $ii_app is still installed" \
    "PASS: a runtime of the image's own ref (runtime/org.fedoraproject.KDE6Platform/x86_64/f44) is installed in /var" "PASS: the image's app starts with that runtime in /var" \
    "info: with runtime/org.fedoraproject.KDE6Platform/x86_64/f44 in /var, the image's app gets runtime-path=/var/lib/flatpak/runtime/" "PASS: h.2: a /var runtime of the same ref wins over the image's" \
    "PASS: every line is 'name <id>', 'prefix <id>.' or 'flathub <id>.'" "PASS: every ref of the installation has its name line" \
    "PASS: the shared GL point comes from flathub only (flathub org.freedesktop.Platform.GL.)" "PASS: the owned GL point is reserved with its prefix" \
    "PASS: a fake runtime/org.fedoraproject.Platform.GL.default/x86_64/f44 with a marker is installed in /var (commit c8var; the image's is c7img)" \
    "info: org.fedoraproject.Platform.GL.default, Priority=10: [Instance] runtime-extensions=org.fedoraproject.Platform.GL.default=c7img" \
    "info: org.fedoraproject.Platform.GL.default, Priority=10: check-instance: keys: admitted" \
    "PASS: with Priority=10 the image's app mounts the image's org.fedoraproject.Platform.GL.default (c7img) and not the /var copy, and the door's rule admits its record" \
    "info: org.fedoraproject.Platform.GL.default, control, Priority=-1: [Instance] runtime-extensions=org.fedoraproject.Platform.GL.default=c8var" \
    "info: org.fedoraproject.Platform.GL.default, control, Priority=-1: check-instance: keys: refused (runtime-extensions)" \
    "PASS: control: with ruyaos below the default installation the /var copy is mounted (the case sees a shadow) and the door's rule refuses the record on runtime-extensions (A15 (m).5)" \
    "--- ADR-053: the extension of the apps' own point, org.ruyaos.Platform, in /var (RUY-1686)" \
    "PASS: a fake runtime/org.ruyaos.Platform/x86_64/0 with a marker is installed in /var (commit c4var; the image's is c3img)" \
    "info: org.ruyaos.Platform, Priority=10: [Instance] app-extensions=org.ruyaos.Platform=c3img" \
    "info: org.ruyaos.Platform, Priority=10: check-instance: keys: admitted" \
    "PASS: with Priority=10 the image's app mounts the image's org.ruyaos.Platform (c3img) and not the /var copy, and the door's rule admits its record" \
    "info: org.ruyaos.Platform, control, Priority=-1: [Instance] app-extensions=org.ruyaos.Platform=c4var" \
    "info: org.ruyaos.Platform, control, Priority=-1: check-instance: keys: refused (app-extensions)" \
    "PASS: control: with ruyaos below the default installation the /var copy is mounted (the case sees a shadow) and the door's rule refuses the record on app-extensions (ADR-053)" \
    "info: [Instance] runtime-extensions=org.fedoraproject.Platform.GL.default=c7img" "info: check-instance: runtime-extensions=org.fedoraproject.Platform.GL.default=c7img" \
    "info: [Instance] app-extensions=org.ruyaos.Platform=c3img" "info: check-instance: app-extensions=org.ruyaos.Platform=c3img" \
    "PASS: $ii/ruyaos.conf is restored (Priority=10)" \
    "PASS: no AVC denial since the check began" "ALL CHECKS PASSED"; do
    expect_contains "platform imageinst: $want" "$out" "$want"
done
[ ! -e "$ii/state/ext" ] && [ ! -e "$ii/state/pext" ] && pass "platform imageinst: the /var extensions are removed at the end" || fail "platform imageinst: a /var extension is still installed"
[ "$(grep -v '^Path=' "$ii/ruyaos.conf")" = "$(grep -v '^Path=' "$here/../image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf")" ] && [ ! -e "$ii/ruyaos.conf.ruya-check-saved" ] \
    && pass "platform imageinst: the conf is as before, no saved copy left" || fail "platform imageinst: the conf changed or its saved copy is left"
expect_lacks "platform imageinst: no FAIL when all is well" "$out" "FAIL"
# RUY-1855: on the image the conf is tmpfiles' link into read-only /usr: the Priority=-1 control must not write through it.
# The fixture's conf is a link to a read-only file (on a host where `ln -s` copies, a read-only copy: the write fails the same).
mv "$ii/ruyaos.conf" "$ii/ruyaos.conf.target"; chmod 0444 "$ii/ruyaos.conf.target"; ln -s ruyaos.conf.target "$ii/ruyaos.conf"
out="$(imginst)"
expect_contains "platform imageinst: a conf that is a link to a read-only file: the control runs (Priority=-1)" "$out" "PASS: control: with ruyaos below the default installation the /var copy is mounted"
expect_contains "platform imageinst: a conf that is a link to a read-only file is restored" "$out" "PASS: $ii/ruyaos.conf is restored (Priority=10)"
expect_lacks "platform imageinst: a conf that is a link to a read-only file: no FAIL" "$out" "FAIL"
[ "$(cat "$ii/ruyaos.conf.target")" = "$(cat "$ii/ruyaos.conf")" ] && grep -qx 'Priority=10' "$ii/ruyaos.conf.target" && [ ! -e "$ii/ruyaos.conf.ruya-check-saved" ] && [ ! -L "$ii/ruyaos.conf.ruya-check-saved" ] \
    && pass "platform imageinst: the link's read-only target is untouched and no saved copy is left" || fail "platform imageinst: the link's target changed or a saved copy is left"
rm -f "$ii/ruyaos.conf"; mv "$ii/ruyaos.conf.target" "$ii/ruyaos.conf"; chmod 0644 "$ii/ruyaos.conf"
[ ! -e "$ii/state/shadow" ] && pass "platform imageinst: the /var runtime is removed at the end" || fail "platform imageinst: the /var runtime is still installed"
out="$(FAKE_BUG=shadow_loses imginst)"
expect_contains "platform imageinst: an image runtime that wins is recorded as well" "$out" "PASS: h.2: the image's own runtime wins"
# RUY-1722: a dead instance's folder from before with the launch's own written late, and a child whose root shows the
# app's files only after its pid is known: the launch's record is judged, and the file is waited for.
ii_reset; ii_stale
out="$(FAKE_BUG=late ii_env bash "$here/vm-platform-check.sh" imageinst)"
for want in "info: [Instance] instance-id=100000001" "PASS: the manager door's key rule admits the launch's [Instance] keys" \
    "PASS: /app/ruyaos/qml/RuyaKit/qmldir is visible in the sandbox (pid 4242)" "ALL CHECKS PASSED"; do
    expect_contains "platform imageinst: a stale instance folder and a late record: $want" "$out" "$want"
done
ii_reset
out="$(FAKE_BUG=late_root ii_env bash "$here/vm-platform-check.sh" imageinst)"
expect_contains "platform imageinst: a sandbox root that shows the app's files late is waited for" "$out" "PASS: /app/ruyaos/qml/RuyaKit/qmldir is visible in the sandbox (pid 4242)"
expect_lacks "platform imageinst: a late sandbox root: no FAIL" "$out" "FAIL"

#@@ section image-installation-holds uses imginst-fake
# --- imageinst: each bug of the installation's remotes, refs and labels, and of the launch and its record.
for case in "remote:FAIL: flatpak remotes --installation=ruyaos: 'ruyaos-remote'" "list_missing:FAIL: flatpak list --installation=ruyaos: '" "list_extra:FAIL: flatpak list --installation=ruyaos: '" \
    "list_prefixed:FAIL: flatpak list --installation=ruyaos: 'app/$ii_app/x86_64/stable runtime/" \
    "label:FAIL: $ii_root/app is 'system_u:object_r:unlabeled_t:s0', want a lib_t label" "launch_fail:FAIL: Launch of $ii_app" "no_record:FAIL: no instance record of $ii_app"; do
    imginst_case "$case"
done

#@@ section image-installation-record uses imginst-fake
# --- imageinst: each bug of the instance's record, its sandbox and its effective context.
for case in "app_var:FAIL: the instance's record: app-path is '/var/lib/flatpak/app/$ii_app/" "runtime_var:FAIL: runtime-path is '/var/lib/flatpak/runtime/" "no_qmldir:FAIL: /app/ruyaos/qml/RuyaKit/qmldir is not visible in the sandbox" \
    "no_child:FAIL: /app/ruyaos/qml/RuyaKit/qmldir is not visible in the sandbox (child pid 'none'" "ctx_host:FAIL: the app's effective context grants what the global override withdraws: filesystem host" \
    "ctx_socket:FAIL: the app's effective context grants what the global override withdraws: socket session-bus" "ctx_talk:FAIL: the app's effective context grants what the global override withdraws: talk-name org.freedesktop.Flatpak"; do
    imginst_case "$case"
done

#@@ section image-installation-readonly uses imginst-fake
# --- imageinst: each bug of the stop, the read-only installation, the /var runtime of its ref, the AVCs and the door's rule.
for case in "stop_stuck:FAIL: ruya-app-ruya-p1-$ii_app.service is still in ListRunning 15 s after Stop" "mutate:FAIL: update, repair or uninstall changed the refs or the apps' folders" \
    "uninstall_ok:FAIL: flatpak uninstall of $ii_app from the image's installation succeeded" "no_app:FAIL: $ii_app is gone from the installation" "shadow_fail:FAIL: cannot install a runtime of the image's own ref into /var" \
    "probe_dead:FAIL: the image's app did not run with a /var runtime of its ref" "avc:FAIL: 1 AVC denial(s) since the check began" \
    "keys_refused:FAIL: the manager door's key rule refuses the launch's [Instance] keys: keys: refused (extra-args) (exit 1)"; do
    imginst_case "$case"
done
# RUY-1949: stop_app waits at most 150 polls and at most 15 s by the clock: with each poll a second (this sleep moves the
# clock), an instance that never leaves ends the wait after about 16 polls, not 150.
out="$( (
    . "$here/vm-platform-check.sh"
    as_shell() { echo call >> "$ii/stop-calls"; echo '"stuck"'; }
    sleep() { SECONDS=$((SECONDS + 1)); }
    rm -f "$ii/stop-calls"; stop_app stuck; echo "rc=$? calls=$(grep -c call "$ii/stop-calls")"
) 2>&1 )"
case "$out" in
    "rc=1 calls="[2-9] | "rc=1 calls="1[0-8]) pass "stop_app: an instance that stays is given up after 15 s by the clock ($out: the Stop and its polls)" ;;
    *) fail "stop_app: an instance that stays, one second a poll: '$out', want rc=1 and at most 18 calls (the Stop and 17 polls)" ;;
esac

#@@ section image-installation-ext uses imginst-fake
# --- imageinst: each bug of the image's owned GL extension in /var ((l).6, RUY-1668).
for case in "ext_fail:FAIL: cannot install a fake runtime/org.fedoraproject.Platform.GL.default/x86_64/f44 into /var" \
    "ext_wins:FAIL: with Priority=10 the image's app mounts 'c8var present refused (runtime-extensions)' (commit, marker and the door's rule), want 'c7img absent admitted'" \
    "ext_never:FAIL: control: with Priority=-1 the image's app mounts 'c7img absent admitted', want 'c8var present refused (runtime-extensions)'" \
    "ext_admits:FAIL: control: with Priority=-1 the image's app mounts 'c8var present admitted', want 'c8var present refused (runtime-extensions)'" \
    "ext_dead:FAIL: the image's app did not run with runtime/org.fedoraproject.Platform.GL.default/x86_64/f44 in /var"; do
    imginst_case "$case"
done

#@@ section image-installation-pext uses imginst-fake
# --- imageinst: each bug of the apps' own extension point in /var (ADR-053, RUY-1686).
for case in "pext_fail:FAIL: cannot install a fake runtime/org.ruyaos.Platform/x86_64/0 into /var" \
    "pext_wins:FAIL: with Priority=10 the image's app mounts 'c4var present refused (app-extensions)' (commit, marker and the door's rule), want 'c3img absent admitted' for org.ruyaos.Platform" \
    "pext_never:FAIL: control: with Priority=-1 the image's app mounts 'c3img absent admitted', want 'c4var present refused (app-extensions)'" \
    "pext_admits:FAIL: control: with Priority=-1 the image's app mounts 'c4var present admitted', want 'c4var present refused (app-extensions)'" \
    "pext_dead:FAIL: the image's app did not run with runtime/org.ruyaos.Platform/x86_64/0 in /var"; do
    imginst_case "$case"
done

#@@ section image-installation-files uses imginst-fake
# What a file of the installation can say wrong: the conf, the repo's remote, an overrides folder.
cp "$ii/ruyaos.conf" "$ii/ruyaos.conf.good"
printf 'Priority=1\n' >> "$ii/ruyaos.conf"
expect_contains "platform imageinst: a conf with another key FAILs" "$(imginst)" "FAIL: $ii/ruyaos.conf: '"
grep -v '^Priority=' "$ii/ruyaos.conf.good" > "$ii/ruyaos.conf"
expect_contains "platform imageinst: a conf without Priority=10 FAILs" "$(imginst)" "FAIL: $ii/ruyaos.conf: '"
cp "$ii/ruyaos.conf.good" "$ii/ruyaos.conf"
# The shipped reserved refs: missing, a line of no known form, a ref without its name line, no shared GL line.
cp "$ii/reserved-refs" "$ii/reserved-refs.good"
rm "$ii/reserved-refs"
expect_contains "platform imageinst: no reserved refs FAILs" "$(imginst)" "FAIL: $ii/reserved-refs is missing"
{ cat "$ii/reserved-refs.good"; echo "reserve org.x.Y"; } > "$ii/reserved-refs"
expect_contains "platform imageinst: a reserved line of no known form FAILs" "$(imginst)" "FAIL: $ii/reserved-refs: 1 line(s) of no known form"
grep -v '^name org.ruyaos.RomManager$' "$ii/reserved-refs.good" > "$ii/reserved-refs"
expect_contains "platform imageinst: a ref without its name line FAILs" "$(imginst)" "FAIL: $ii/reserved-refs lacks the name line of: org.ruyaos.RomManager"
grep -v '^flathub ' "$ii/reserved-refs.good" > "$ii/reserved-refs"
expect_contains "platform imageinst: no flathub line for the shared GL point FAILs" "$(imginst)" "FAIL: $ii/reserved-refs has no 'flathub org.freedesktop.Platform.GL.' line"
cp "$ii/reserved-refs.good" "$ii/reserved-refs"
grep -q '^reserved_file="${PLAT_RESERVED_REFS:-/usr/share/ruyaos/flatpak/reserved-refs}"$' "$here/vm-platform-check.sh" \
    && pass "platform imageinst: reads the reserved refs where ruya_flatpak::reserved::RESERVED_REFS is" || fail "vm-platform-check.sh reserved_file is not RESERVED_REFS"
printf '[remote "origin"]\nurl=x\n' >> "$ii_root/repo/config"
expect_contains "platform imageinst: a remote in repo/config FAILs" "$(imginst)" "FAIL: $ii_root/repo/config: 1 remote section(s)"
printf '[core]\nrepo_version=1\nmode=bare-user-only\n' > "$ii_root/repo/config"
mkdir -p "$ii_root/overrides"; echo '[Context]' > "$ii_root/overrides/global"
expect_contains "platform imageinst: an overrides folder FAILs" "$(imginst)" "FAIL: $ii_root/overrides exists"
rm -rf "$ii_root/overrides"
# The script's own constants are the repository's: the conf (the good run above reads the repository's file with its Path
# line moved, so its other lines are the ones the script expects), the root, the refs and the apps' branch.
grep -q '^image_root="${PLAT_IMAGE_ROOT:-/usr/lib/ruyaos/flatpak}"$' "$here/vm-platform-check.sh" && grep -q '^pub const IMAGE_ROOT: &str = "/usr/lib/ruyaos/flatpak";$' "$here/../services/ruya-flatpak/src/lib.rs" \
    && pass "platform imageinst: its image root is ruya_flatpak's IMAGE_ROOT" || fail "vm-platform-check.sh image_root and ruya_flatpak's IMAGE_ROOT disagree"
for ref in runtime/org.fedoraproject.KDE6Platform/x86_64/f44 runtime/org.fedoraproject.Platform.GL.default/x86_64/f44; do
    grep -q "^$ref ship " "$here/../image/flatpak/pins" && grep -qF "$ref" "$here/vm-platform-check.sh" && pass "platform imageinst: the ref $ref is one of image/flatpak/pins (ship)" || fail "platform imageinst: $ref is not a shipped pin the script names"
done
grep -q '"org.ruyaos.Platform": {' "$here/../apps/rom-manager/org.ruyaos.RomManager.json" && grep -q '"version": "0"' "$here/../apps/rom-manager/org.ruyaos.RomManager.json" && grep -q '"branch": "stable"' "$here/../apps/rom-manager/org.ruyaos.RomManager.json" \
    && grep -q 'runtime/org.ruyaos.Platform/x86_64/0' "$here/vm-platform-check.sh" && grep -q '^image_branch=stable$' "$here/vm-platform-check.sh" \
    && pass "platform imageinst: the extension's version and the apps' branch are the manifests'" || fail "platform imageinst: the extension ref or the apps' branch differ from the manifests"

# The judge is the door's own rule (ADR-048 A15 amendment l.5): the script asks ruya-platform --check-instance and keeps
# no expected string of its own; the binary answers with roms_manage::check_instance.
grep -q '"$plat_bin" --check-instance < "$dir/info"' "$here/vm-platform-check.sh" && ! grep -q 'usb-list' "$here/vm-platform-check.sh" \
    && grep -q 'check_instance(&info, image.as_ref())' "$here/../services/ruya-platform/src/main.rs" \
    && grep -q 'ImageExtensions::read(Path::new(IMAGE_ROOT), Path::new(RESERVED_REFS))' "$here/../services/ruya-platform/src/main.rs" && grep -q 'const CHECK_INSTANCE: &str = "--check-instance";' "$here/../services/ruya-platform/src/main.rs" \
    && pass "platform imageinst: the keys are judged by ruya-platform --check-instance (roms_manage::check_instance), no string of the script's own" \
    || fail "platform imageinst: the [Instance] keys are not judged by ruya-platform --check-instance alone"

#@@ shared door-fake
# What the fake doors of platform-manage and rom-manager share (RUY-1662): door_fake_lib <dir> writes <dir>/doorfake.py, the
# module their fake.py import. It holds the fake's command line and environment, its JSON state (one dict, `st`, that every
# importer sees; load() reads the file again in place), the door's journal, the record of a launched instance as Flatpak and
# the kernel leave it under FAKE_RUN and FAKE_PROC (RUY-1723), and the tools they answer alike: date, journalctl and systemctl's
# list-units.
door_fake_lib() {
cat > "$1/doorfake.py" <<'PYEOF'
import json, os, sys, time
sys.stdout.reconfigure(newline="\n")  # LF on a Windows host too
tool, args = sys.argv[1], sys.argv[2:]
bugs = set(os.environ.get("FAKE_BUG", "").split(","))
state_file, run, proc, home = os.environ["FAKE_STATE"], os.environ["FAKE_RUN"], os.environ["FAKE_PROC"], os.environ["FAKE_HOME"]
st = {}
first = {}
class StateLock:
    """The state file's lock (<state>.lock): one fake reads or writes the file at a time, so a read never meets a write half
    done (RUY-1917: the probe polling for its answer read the file while AnswerManage rewrote it, died on the cut JSON and
    printed no response line). flock on Linux; on Windows msvcrt has no blocking lock but one that retries each second, so
    the non-blocking one is taken again a few milliseconds apart."""
    def __enter__(self):
        self.f = open(state_file + ".lock", "a+b")
        if os.name != "nt":
            import fcntl
            fcntl.flock(self.f, fcntl.LOCK_EX)
            return self
        import msvcrt
        while True:
            try:
                self.f.seek(0)
                msvcrt.locking(self.f.fileno(), msvcrt.LK_NBLCK, 1)
                return self
            except OSError:
                time.sleep(0.005)
    def __exit__(self, *exc):
        if os.name == "nt":
            import msvcrt
            self.f.seek(0)
            msvcrt.locking(self.f.fileno(), msvcrt.LK_UNLCK, 1)
        self.f.close()   # (flock: closing releases it)
def load(default=None):
    """The state file's content in st, or the default (given at the first call) when there is none yet."""
    if default is not None:
        first.update(default)
    try:
        with StateLock(), open(state_file) as f:
            new = json.load(f)
    except OSError:
        new = json.loads(json.dumps(first))
    st.clear()
    st.update(new)
    return st
def save():
    with StateLock(), open(state_file, "w") as f:
        json.dump(st, f)
def log(line):
    st["journal"].append([st["clock"], "ruya-platform: " + line])
def withhold(line):
    """A bug variant leaves the door's line out: "withheld: <the line>" in its place ends the check's wait for it at once
    (vm-platform-check.sh mg_door_line, ADR-058), and the check still finds no such line."""
    st["journal"].append([st["clock"], "withheld: ruya-platform: " + line])
def scope(i):
    return "app-flatpak-%s-%s.scope" % (i["app"], i["iid"])
def new_ids():
    st["n"] += 1
    return str(100 + st["n"]), str(5000 + st["n"]), str(6000 + st["n"])
def make_instance(i, uid, info, environ):
    """The instance i of user uid: its record folder with `info` as its info file, and its processes as on an image
    (RUY-1723): child-pid is bwrap's own process in the sandbox, with an empty environment; the app runs as its first child,
    with `environ` (a list of NAME=value; None: the sandbox ended before its app ran, so none of its processes is left,
    as the kernel shows a run that died at its start: the check's wait for the app ends on that, ADR-058)."""
    d = "%s/%d/.flatpak/%s" % (run, uid, i["iid"])
    os.makedirs(d, exist_ok=True)
    open(d + "/info", "w").write(info)
    open(d + "/bwrapinfo.json", "w").write('{\n  "pid": 1,\n  "child-pid": %s\n}\n' % i["cpid"])
    t = 1000000 + st["n"]
    os.utime(d + "/info", (t, t))
    st["inst"][i["cpid"]] = i
    if environ is None:
        return
    os.makedirs("%s/%s/task/%s" % (proc, i["cpid"], i["cpid"]), exist_ok=True)
    open("%s/%s/environ" % (proc, i["cpid"]), "w").write("")
    open("%s/%s/task/%s/children" % (proc, i["cpid"], i["cpid"]), "w").write(i["apid"] + " ")
    os.makedirs("%s/%s" % (proc, i["apid"]), exist_ok=True)
    open("%s/%s/environ" % (proc, i["apid"]), "w").write("\0".join(environ) + "\0")
def launch_instance(i, uid, info, environ):
    """make_instance for a Session1 Launch. The variant leftover is Flatpak on an image: an earlier run of the app left
    its dead instance's folder (the runner's dead_instance: Flatpak removes it only at the app's next run), and this run's
    own folder comes after Launch answered (RUY-1722), at the check's next sleep (land_later). A check that skips no
    folder reads the dead one as this run's sandbox that ended (vm-platform-check.sh mg_instance); it is no bug, so the
    variant passes."""
    if "leftover" not in bugs:
        make_instance(i, uid, info, environ)
        return
    st["inst"][i["cpid"]] = i   # Session1 knows the run at once; only its folder and processes come later
    st.setdefault("later", []).append([i["cpid"], uid, info, environ])
    open(run + "/.later", "w").close()
def land_later():
    """The folders launch_instance held back, written now: the sleep shim runs `fake.py tick` while <run>/.later exists."""
    later = st.pop("later", [])
    for cpid, uid, info, environ in later:
        st["n"] += 1   # newer than the dead folder written at the launch
        if cpid in st["inst"]:
            make_instance(st["inst"][cpid], uid, info, environ)
    if os.path.exists(run + "/.later"):
        os.remove(run + "/.later")
    return bool(later)
def drop_instance(i, uid):
    d = "%s/%d/.flatpak/%s" % (run, uid, i["iid"])
    for f in ("info", "bwrapinfo.json"):
        if os.path.exists(d + "/" + f):
            os.remove(d + "/" + f)
    if os.path.isdir(d):
        os.rmdir(d)
    st["inst"].pop(i["cpid"], None)
def list_units():
    """systemctl list-units: the scopes of the instances whose pattern the arguments name."""
    for i in st["inst"].values():
        if any(a == "app-flatpak-%s-*.scope" % i["app"] for a in args):
            print(scope(i) + " loaded active running app")
def common_tool():
    """date +%s (a clock that goes up by one at each call), journalctl --since @<t> (the journal's lines from then on) and
    tick's land_later (a fake with its own tick, the kit's, goes on to it)."""
    if tool == "tick" and land_later():
        save()
    if tool == "date":
        st["clock"] += 1
        save()
        print(st["clock"])
        sys.exit(0)
    if tool == "journalctl":
        since = int(args[args.index("--since") + 1].lstrip("@")) if "--since" in args else 0
        for t, line in st["journal"]:
            if t >= since:
                print(line)
        if "hub_left" in bugs:   # the shell's own journal: a Hub an earlier check left open over a game (RUY-1828)
            print("ruya-shell: player 1's controller is gone: the Hub opens over the game")
        sys.exit(0)
PYEOF
}
# dead_instance <runtime dir> <app id>: an earlier run of the app that ended, as Flatpak leaves it until the app's next run
# (the variant leftover of the door fakes): its instance folder, whose child-pid is gone, older than any the fake makes.
dead_instance() {
    local d="$1/.flatpak/1"
    mkdir -p "$d" && printf '[Application]\nname=%s\n\n[Instance]\ninstance-id=1\n' "$2" > "$d/info" \
        && printf '{\n  "pid": 1,\n  "child-pid": 9\n}\n' > "$d/bwrapinfo.json" && touch -d @1000000 "$d/info"
}
# door_sleep <bin folder> <fake.py>: the real sleep, after the fake wrote what a launch held back (land_later; a test
# of a file, no process, while nothing is held back).
door_sleep() {
    printf '#!/bin/sh\n[ ! -e "$FAKE_RUN/.later" ] || "%s" "%s" tick\nexec "%s" "$@"\n' "$realpy" "$2" "$real_sleep" > "$1/sleep"
    chmod +x "$1/sleep"
}

#@@ section platform-manage uses door-fake
# RUY-1678: vm-platform-check.sh manage (ADR-048 A15.8, A15 (l).7, (k).6, (m).5): the manager door on an image. One fake
# door over busctl, runuser (the probe's manage, spawn and watch roles), systemd-run (the runs the console did not
# start), systemctl, journalctl, flatpak and date: it admits an instance when it has a launch record, is the manager and
# its keys pass, as the door does; FAKE_BUG breaks one rule (each refusal the check asserts has its mutation).
echo "== vm-platform-check.sh manage: the manager door on an image (RUY-1678) =="
mb="$tmp/manage"; mkdir -p "$mb/bin" "$mb/home" "$mb/root"
mb_app=org.ruyaos.RomManager
door_fake_lib "$mb"
: > "$vmt_deadlines"   # every run passes it to the mode (ADR-058; the summary fails on a line in it)
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$mb/fake.py" <<'PYEOF'
import hashlib, os, re, time
from doorfake import *   # tool, args, bugs, run, proc, home, st, load, save, log, scope, make_instance, drop_instance, ...
MANAGER, APP_A, APP_B = "org.ruyaos.RomManager", "@FIXTURE_NS@.TestPlatformA", "@FIXTURE_NS@.TestPlatformB"
REMOTE, EXT = "ruya-platform-test", "org.fedoraproject.Platform.GL.default"
UIDS = {"p1": 1001, "p2": 1002}
WANT = [("ListEntries", "invalid-argument"), ("ListSystems", "ok"), ("Candidates", "invalid-argument"), ("FixMatch", "invalid-argument"),
        ("SetSystem", "invalid-argument"), ("Delete", "invalid-argument"), ("StartImport", "invalid-argument"), ("ListLocations", "ok"), ("GetSettings", "ok"),
        ("SetSetting", "invalid-argument"), ("ListJobs", "ok"), ("CancelJob", "invalid-argument"), ("ImportAvailable", "ok"),
        ("Play", "invalid-argument"), ("HasApp", "invalid-argument"), ("DefaultApp", "invalid-argument"),
        ("ChooseDefaultApp", "invalid-argument"), ("OpenArt", "invalid-argument"), ("DeleteArtwork", "ok")]
# RUY-1834: the box art folder the fake roms-check.sh seeds and the fake DeleteArtwork empties.
ROMART = os.environ.get("FAKE_ROMART", "")
load({"n": 0, "clock": 1000, "inst": {}, "journal": [], "active": "p1", "var": False, "ext": False, "held": False,
      "restarted": False, "request": "", "answered": False, "std": False, "changed": [],
      "artwork": os.environ.get("FAKE_ARTWORK", "true") == "true"})
def blog(app):
    return "%s/.var/app/%s/data/platform.log" % (home, app)
def new_instance(app, profile, record, keys_ok, system_bus=True, path="/usr/lib/ruyaos/flatpak/app", launched=False):
    """A run of app: a Session1 Launch (launched: launch_instance), else a run the check started itself."""
    iid, cpid, apid = new_ids()
    i = {"app": app, "iid": iid, "cpid": cpid, "apid": apid, "profile": profile, "record": record, "keys": keys_ok, "bound": False}
    ext = "%s=%s" % (EXT, "c8var" if not keys_ok and st["ext"] else "c7img")
    sandboxed = "" if system_bus or "no_sandbox_key" in bugs else "sandbox=true\n"
    env = ["DBUS_SESSION_BUS_ADDRESS=unix:path=/run/flatpak/bus"] + (["DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket"] if system_bus else [])
    # sandbox_gone: a sandbox without a system bus whose app never ran
    (launch_instance if launched else make_instance)(i, UIDS[profile], "[Application]\nname=%s\n\n[Instance]\ninstance-id=%s\napp-path=%s/%s/x86_64/stable/c0/files\nruntime-extensions=%s\n%s" % (app, iid, path, app, ext, sandboxed),
                  env if system_bus or "sandbox_gone" not in bugs else None)
    if record:
        log("%s %s: launch record of %s (rom none)" % (profile, scope(i), app))
    if "binds_impersonation" in bugs and not record:
        log("%s %s: launch record of %s (rom none)" % (profile, scope(i), app))
    return i
def drop(i):
    drop_instance(i, UIDS[i["profile"]])
def admitted(i):
    if st["restarted"] and not st.get("regranted") and i["app"] == MANAGER and "admits_before_regrant" not in bugs:
        return False
    if i["profile"] != st["active"]:
        return False
    if not i["record"] and "no_binding" not in bugs:
        return False
    if i["app"] != MANAGER and "third_party" not in bugs:
        return False
    return i["keys"] or "no_keys" in bugs
def call(i, member, user):
    """The door's answer to one call of instance i (None: unsandboxed) as `user`."""
    if i is None:
        return "ok" if "unsandboxed_ok" in bugs else "not-an-app"
    if i["record"] and i["app"] == MANAGER and not i["bound"]:
        i["bound"] = True
        log("%s %s: its launch record is bound (rom none)" % (i["profile"], scope(i)))
    if not admitted(i):
        return "not-allowed"
    if member == "Delete" and i["profile"] == "p2" and "role_ignored" not in bugs:
        return "not-allowed"
    if member == "DeleteArtwork" and i["profile"] == "p2" and "art_role_ignored" not in bugs:
        return "not-allowed"
    if member == "Play" and i["profile"] == "p2" and "play_admin_only" in bugs:
        return "not-allowed"
    return "ok"
def covers():
    """The fake GameData1's box art: {entry id: (its token, the bytes of its file)} in ROMART (named <id>-cover-<token>.webp)."""
    if not ROMART or not os.path.isdir(ROMART):
        return {}
    return {f.split("-")[0]: (f.split("-")[2].split(".")[0], open(os.path.join(ROMART, f), "rb").read()) for f in os.listdir(ROMART)}
def open_art(i, ids, user):
    """The manager's OpenArt line, as vm-platform-probe.py prints it (ADR-048 A33)."""
    s = call(i, "OpenArt", user)
    if s != "ok" or "art_refused" in bugs:
        return "art %s %s 0 0" % (ids, "not-allowed" if s == "ok" else s)
    have = covers()
    if have and "art_leak" in bugs:   # the door keeps an fd of a reply (4321: every unit's main process here)
        os.makedirs(proc + "/4321/fd/9", exist_ok=True)
    given = ["%s:%s:%s:%s" % (e, have[e][0], "O_RDWR" if "art_rdwr" in bugs else "O_RDONLY", hashlib.sha1(have[e][1]).hexdigest())
             for e in ids.split(",") if e in have][:31 if "art_short" in bugs else 32]
    return " ".join(["art", ids, "ok", str(len(given)), str(len(given))] + given)
def delete_artwork(i, user):
    """DeleteArtwork: an admin's empties ROMART and announces the entries that had a cover in `changed`."""
    s = call(i, "DeleteArtwork", user)
    if s == "ok" and "art_kept" not in bugs:
        had = sorted(covers())
        for f in os.listdir(ROMART) if ROMART and os.path.isdir(ROMART) else []:
            os.remove(os.path.join(ROMART, f))
        if had and "art_unannounced" not in bugs:
            st["changed"] = had
        # With artwork on ruya-gamedata fetches the covers again (RUY-1824).
        if had and st["artwork"]:
            open(os.path.join(ROMART, "%s-cover-0badf00d.webp" % had[0]), "wb").write(b"fetched again")
    return s
common_tool()
if tool == "probe":
    user, role, rest = args[0], args[1], args[2:]
    if role == "watch":
        print("watching", flush=True)
        while not os.path.exists(rest[0]):
            time.sleep(0.05)
        load()
        if st["request"] and (user == "root" or "leak_requested" in bugs):
            print("signal org.ruyaos.Platform1.Manage.ManageRequested " + st["request"])
        if st.get("answered") and ((user == "root" and "closed_unsaid" not in bugs) or "leak_closed" in bugs):
            print("signal org.ruyaos.Platform1.Manage.ManageClosed %s root" % st["request"])
        print("end")
        sys.exit(0)
    m = re.search(r"/proc/(\d+)/root", rest[0].replace("\\", "/"))
    i = next((x for x in st["inst"].values() if x["apid"] == m.group(1)), None) if m else None
    if role == "spawn":
        if i is None:
            print("spawn error Gone")
            sys.exit(0)
        flags = int(rest[1])
        new_instance(i["app"], i["profile"], "spawn_records" in bugs and i["record"], flags == 0, system_bus=flags != 4)
        save()
        print("spawn 777")
        sys.exit(0)
    if m and i is None:
        print("manage connect FileNotFoundError")
        sys.exit(0)
    request = ""   # the request of this probe's last Delete (the probe's own)
    for word in rest[1:]:
        if word == "register":
            print("manage Register ok")
        elif word == "invalid":
            for member, want in WANT:
                st_ = call(i, member, user)
                print("manage %s %s" % (member, ("ok" if "args_unread" in bugs else want) if st_ == "ok" else st_))
        elif word.startswith("Delete="):
            s = call(i, "Delete", user)
            request = "req-1" if s == "ok" else ""
            if request:
                st["request"] = request
            save()  # before the line: the check answers the request once it reads it
            print("manage Delete " + s + (" req-1" if s == "ok" else ""), flush=True)
        elif word.startswith("Play="):
            # A play is the shell's: it answers by itself (no root answer); the fake id is no Library game: not-found.
            s = call(i, "Play", user)
            st["play"] = "req-play" if s == "ok" else ""
            save()
            print("manage Play " + s + (" req-play" if s == "ok" else ""), flush=True)
        elif word.startswith("response=") and st.get("play"):
            print("response none" if "play_unanswered" in bugs else "response %s not-found" % st["play"], flush=True)
            st["play"] = ""
        elif word.startswith("response=") and not request:
            print("response none", flush=True)   # as the probe: no request of its own, nothing to wait for
        elif word.startswith("response="):
            # as the probe: up to the seconds it is given for the answer (a pass ends when the check answers)
            end = time.monotonic() + float(word.split("=", 1)[1])
            while time.monotonic() < end and not load().get("answered"):
                time.sleep(0.05)
            load()
            print("response none" if "no_response" in bugs or not st.get("answered") else "response req-1 cancelled")
        elif word == "jobs":
            s = call(i, "ListJobs", user)
            print("jobs " + s + ("" if s != "ok" else " 0 0" if "no_jobs" in bugs else " 2 1" if "job_counts" in bugs else " 2 2"))
        elif word.startswith("OpenArt="):
            print(open_art(i, word.split("=", 1)[1], user), flush=True)
        elif word == "DeleteArtwork":
            if "term" in bugs:
                os.kill(int(open(os.environ["FAKE_PIDFILE"]).read()), 15)
            print("manage DeleteArtwork " + delete_artwork(i, user), flush=True)
        elif word.startswith("entries="):
            print("entries - - " + "|".join(st["changed"]) if st["changed"] else "entries none", flush=True)
            st["changed"] = []
        else:
            print("manage %s %s" % (word, call(i, word, user)))
    save()
    sys.exit(0)
if tool == "systemd-run":
    if "flatpak" not in args:
        sys.exit(0)
    fa = args[args.index("flatpak") + 2:]
    opts = []
    while fa and fa[0].startswith("-"):
        opts.append(fa.pop(0))
    app = fa[0]
    var = "--system" in opts
    shadow = st["ext"] and "Priority=-1" in open(os.environ["FAKE_CONF"]).read()
    keys = "--device=input" in opts and not shadow and not var and not any(o.split("=")[0] in (
        "--env", "--runtime", "--app-path", "--usr-path", "--devel", "--sandbox", "--nosocket") for o in opts)
    if "run_dead" in bugs and not [o for o in opts if o.startswith("--command")] and not var:
        sys.exit(0)   # the run ended at once: its unit is gone (systemctl is-active below), no instance came
    unit = next((a.split("=", 1)[1] for a in args if a.startswith("--unit=")), "")
    st.setdefault("units", []).append(unit + ".service")
    new_instance(app, "p1", False, keys, system_bus="--sandbox" not in opts, path="/var/lib/flatpak/app" if var else "/usr/lib/ruyaos/flatpak/app")
    save()
    sys.exit(0)
if tool == "flatpak":
    verb = args[0]
    if verb == "install":
        st["var"] = st["var"] or MANAGER in args
        st["ext"] = st["ext"] or any(EXT in a for a in args)
    elif verb == "uninstall":
        st["var"] = st["var"] and not any(MANAGER in a for a in args)
        st["ext"] = st["ext"] and not any(EXT in a for a in args)
    elif verb == "info" and "--show-origin" in args:
        if (MANAGER in args and st["var"]) or (EXT in args and st["ext"]):
            print(REMOTE)
            sys.exit(0)
        sys.exit(1)
    elif verb == "remote-add" and REMOTE in args:
        st["remote"] = True
    elif verb == "remote-delete" and REMOTE in args and "remote_kept" not in bugs:
        st["remote"] = False
    elif verb == "remotes":
        if st.get("remote"):
            print(REMOTE)
    elif verb == "info" and "--show-location" in args:
        print("/var/lib/flatpak/runtime/x/x86_64/stable/c0")
    elif verb == "info":
        sys.exit(1)
    save()
    sys.exit(0)
if tool == "systemctl":
    if "kill" in args:
        if "--signal=SIGSTOP" in args:
            st["held"] = True
        elif "--signal=SIGCONT" in args:
            st["held"] = False
            if st["restarted"] and not st.get("regranted"):
                st["regranted"] = True
                for i in st["inst"].values():
                    if i["app"] == MANAGER and i["record"] and "no_regrant" not in bugs:
                        log("%s %s: launch record of %s (rom none)" % (i["profile"], scope(i), MANAGER))
                    elif i["app"] == MANAGER and i.get("unit"):   # a run ruya-session started gets no record again
                        withhold("%s %s: launch record of %s (rom none)" % (i["profile"], scope(i), MANAGER))
    elif "restart" in args:
        st["restarted"], st["regranted"] = True, not st["held"]
    elif "is-active" in args:
        # A run the check started (systemd-run --unit=ruya-check-manage-<n>) is active while the fake ran it; the rest is.
        up = not any(a.startswith("ruya-check-manage-") and a not in st.get("units", []) for a in args)
        if "--quiet" not in args:
            print("active" if up else "inactive")
        sys.exit(0 if up else 3)
    elif "show" in args:
        print("4321")
    elif "stop" in args:
        for i in list(st["inst"].values()):
            if (scope(i) in args and "scope_kept" not in bugs) or ("ruya-app-*.service" in args and i.get("unit")):
                drop(i)
    elif "list-units" in args:
        list_units()
    save()
    sys.exit(0)
if tool == "busctl" and args[2:3] == ["org.ruyaos.GameData1"]:
    if args[5] == "GetSettings":
        print('sa{sv} "ok" 1 "artwork" b %s' % ("true" if st["artwork"] else "false"))
    elif args[5] == "SetSetting":
        st["artwork"] = args[-1] == "true"
        save()
        print('s "ok"')
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
as_user = bool(os.environ.get("FAKE_AS_USER"))
if args[1] == "get-property":
    print('s "%s"' % st["active"])
    sys.exit(0)
method, rest = args[5], args[6:]
if method == "ListProfiles":
    print('a(ssssb) %d "p1" "Player One" "#ff7a00" "admin" true%s' % (2 if st["std"] else 1, ' "p2" "Check Manager" "#000000" "standard" false' if st["std"] else ""))
elif method == "Launch":
    app, profile = rest[1], rest[2]
    i = new_instance(app, profile, "no_record" not in bugs or app != MANAGER, True, launched=True)
    i["unit"] = True
    if not i["record"]:   # no_record: ruya-session sends none, so the door never writes these lines
        withhold("%s %s: launch record of %s (rom none)" % (profile, scope(i), app))
        withhold("%s %s: its launch record is bound (rom none)" % (profile, scope(i)))
    if app in (APP_A, APP_B):
        os.makedirs(os.path.dirname(blog(app)), exist_ok=True)
        lines = ["register ok"]
        match = os.path.join(os.path.dirname(blog(app)), "match")
        if os.path.exists(match) and "no_match" not in bugs:
            lines += ["match ok " + r for r in open(match).read().splitlines()]
        open(blog(app), "w").write("\n".join(lines + ["held ok ", "listening"]) + "\n")
    save()
    print('ss "ok" "ruya-app-ruya-%s-%s.service"' % (profile, app))
elif method == "ListCapabilities" and as_user:
    if "manage_open" in bugs:
        print('sa(ssb) "ok" 0')
        sys.exit(0)
    print("Call failed: Access denied")
    sys.exit(1)
elif method == "GrantLaunch":
    for i in st["inst"].values():
        if scope(i) == rest[3]:
            i["record"] = True
            log("%s %s: launch record of %s (rom none)" % (rest[1], rest[3], rest[2]))
    save()
    print('s "ok"')
elif method == "AnswerManage":
    st["answered"] = rest[1] == st["request"]
    save()
    print('s "ok"' if st["answered"] else 's "invalid-argument"')
elif method == "ListAccessRequests":
    listed = st["request"] and (not st.get("answered") or "still_listed" in bugs)
    print('saa{sv} "ok" 1 5 "request" s "%s" "profile" s "p1"' % st["request"] if listed else 'saa{sv} "ok" 0')
elif method == "NotifyLifecycle":
    with open(blog(APP_B), "a") as f:
        if "leak_response" in bugs:
            f.write("signal org.ruyaos.Platform1.RomsManage.ManageResponse 0\n")
        f.write("signal org.ruyaos.Platform1.Lifecycle.Resume %s\n" % rest[4])
    print('s "ok"')
elif method == "CreateProfile":
    st["std"] = True
    save()
    print('ssuu "ok" "p2" 0 0')
elif method == "SwitchTo":
    st["active"] = rest[1]
    save()
    print('suu "ok" 0 0')
elif method == "DeleteProfile":
    st["std"] = False
    save()
    print('suu "ok" 0 0')
elif method == "ListRunning":
    # the standard profile's launched manager (Session1 lists every profile's apps)
    items = ['"instance" s "ruya-app-ruya-%s-%s.service"' % (i["profile"], i["app"]) for i in st["inst"].values() if i.get("unit") and i["profile"] != "p1"]
    print("aa{sv} %d %s" % (len(items), " ".join("1 " + x for x in items)) if items else "aa{sv} 0")
elif method == "Stop":
    for i in list(st["inst"].values()):
        if i.get("unit") and i["profile"] != "p1" and "std_stays" not in bugs:   # std_stays: the instance stays "stopping" in ListRunning
            drop(i)
    save()
    print('s "ok"')
else:
    print('s "ok"')
PYEOF
for t in flatpak systemctl journalctl systemd-run busctl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$mb/fake.py" "$t" > "$mb/bin/$t"; chmod +x "$mb/bin/$t"
done
printf '#!/bin/sh\nexit 0\n' > "$mb/bin/ldd"
# sleep: the real one (RUY-1755). The prelude's `sleep` does not wait, so the check's `wait_file <file> <re> 3` was three
# greps in a row, a few milliseconds: Git Bash on Windows spawns so slowly that the fake watcher had printed "watching" by
# then, a Linux host does not (the runner, WSL: "the watchers did not start"). The check's waits are real seconds on an image.
door_sleep "$mb/bin" "$mb/fake.py"
printf '#!/bin/sh\nif [ "$1" = +%%s ]; then exec "%s" "%s" date; fi\nexec /usr/bin/date "$@"\n' "$realpy" "$mb/fake.py" > "$mb/bin/date"
printf '#!/bin/sh\nprintf "%%s:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$2" "$FAKE_HOME"\n' > "$mb/bin/getent"
printf '#!/bin/sh\ncase "$2" in ruya-p1) echo 1001 ;; ruya-p2) echo 1002 ;; ruya-shell) echo 1000 ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$mb/bin/id"
# runuser: the probe (python3 -I <probe> <role> ...) is the fake's, as the user -u names; anything else runs as it is.
cat > "$mb/bin/runuser" <<SHIMEOF
#!/bin/sh
u=""
while [ "\$#" -gt 0 ] && [ "\$1" != "--" ]; do [ "\$1" = -u ] && u="\$2"; shift; done
shift
case "\$3" in *vm-platform-probe.py) shift 3; exec "$realpy" "$mb/fake.py" probe "\$u" "\$@" ;; esac
FAKE_AS_USER=1 exec "\$@"
SHIMEOF
chmod +x "$mb/bin/"*
sed "s|^Path=.*|Path=$mb/root|" "$here/../image/rootfs/usr/share/ruyaos/flatpak/ruyaos.conf" > "$mb/ruyaos.conf.good"
# The ROM seeder (RUY-1834): its three nes ids, the 32 covers in the run's box art folder ($mb/romart, their lines in
# $mb/arts), `clean` empties it and leaves a mark. A FAKE_BUG seed_failed seed fails.
mb_set=c0ffee00000000000000000000000001; mb_one=c0ffee00000000000000000000000002; mb_big=c0ffee00000000000000000000000003
"$realpy" - "$mb" "$mb_one" <<'PYEOF'
import hashlib, os, sys
mb, one = sys.argv[1:]
os.makedirs(mb + "/romart", exist_ok=True)
with open(mb + "/arts", "w", newline="\n") as lines:
    for n in range(32):
        eid, token, data = one if n == 0 else "c0ffeeca%024x" % n, "c0ff%04x" % n, b"cover %d" % n
        open("%s/romart/%s-cover-%s.webp" % (mb, eid, token), "wb").write(data)
        lines.write("%s:%s:O_RDONLY:%s\n" % (eid, token, hashlib.sha1(data).hexdigest()))
PYEOF
cat > "$mb/roms-check.sh" <<SHEOF
case "\$1" in
seedids) echo "$mb_set $mb_one $mb_big" ;;
seedart) cat "$mb/arts" ;;
seed) case ",\${FAKE_BUG:-}," in *,seed_failed,*) echo "SOME CHECKS FAILED"; exit 1 ;; esac
      mkdir -p "\$FAKE_ROMART" && cp "$mb/romart/"* "\$FAKE_ROMART/" && echo "ALL CHECKS PASSED" ;;
clean) rm -rf "\$FAKE_ROMART" && touch "\$FAKE_ROMART.cleaned" ;;
esac
SHEOF
manage() { # <run folder>, FAKE_BUG in the environment: one run of the mode with a state of its own (runs go in parallel)
    local rd="$1"
    rm -rf "$rd" "$rd.romart" "$rd.romart.cleaned"; mkdir -p "$rd/run" "$rd/proc" "$rd/home" "$rd/tmp"
    [ -z "${FAKE_KEPT:-}" ] || echo "$FAKE_KEPT" > "$rd/tmp/ruya-artwork-was"
    cp "$mb/ruyaos.conf.good" "$rd/ruyaos.conf"
    case ",${FAKE_BUG:-}," in *,leftover,*) dead_instance "$rd/run/1001" "$mb_app"; dead_instance "$rd/run/1002" "$mb_app" ;; esac
    FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_CONF="$rd/ruyaos.conf" \
        FAKE_ROMART="$rd.romart" PLAT_ROMART="$rd.romart" PLAT_ROMS_CHECK="$mb/roms-check.sh" \
        PLAT_WORK="$rd/work" PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" PLAT_IMAGE_ROOT="$mb/root" PLAT_IMAGE_CONF="$rd/ruyaos.conf" VMT_DEADLINES="$vmt_deadlines" \
        CHECK_TMP="$rd/tmp" FAKE_PIDFILE="$rd/pid" RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$mb/bin:$shims:$PATH" \
        bash -c 'echo $$ > "$FAKE_PIDFILE"; exec bash "$@"' _ "$here/vm-platform-check.sh" "${MODE:-manage}" > "$rd.out" 2>&1
}
# artwork_of <run folder>: the setting at the run's end, and what is still kept of it.
artwork_of() { printf '%s %s' "$(grep -o '"artwork": [a-z]*' "$1/state.json" | cut -d' ' -f2)" "$(cat "$1/tmp/ruya-artwork-was" 2>/dev/null)"; }
# The good run and the mutation runs at once (a run of the mode is about half a minute here). Each FAKE_BUG breaks one
# rule and fails its own line; the bugs of one run touch different steps, so none hides another's line.
mb_groups="no_binding,third_party,manage_open,leak_requested,role_ignored binds_impersonation,no_keys,unsandboxed_ok,leak_response,admits_before_regrant,closed_unsaid spawn_records,no_regrant,no_response,args_unread,no_match,sandbox_gone,still_listed run_dead,no_record no_sandbox_key,leak_closed remote_kept,scope_kept,art_kept play_admin_only,no_jobs play_unanswered,seed_failed hub_left art_rdwr,art_unannounced,art_leak art_refused,job_counts art_role_ignored std_stays,art_short leftover"
manage "$mb/good" &
FAKE_ARTWORK=false manage "$mb/artoff" &
(FAKE_BUG=term manage "$mb/term" >/dev/null 2>&1; true) &
(MODE=clean FAKE_KEPT=false manage "$mb/clean") &
for g in $mb_groups; do FAKE_BUG="$g" manage "$mb/bug-$g" & done
wait
out="$(cat "$mb/good.out")"
for want in "p1 is an admin" "Launch $mb_app through Session1: ruya-app-ruya-p1-$mb_app.service" \
    "ruya-session sent the door its launch record (app-flatpak-$mb_app-10" "the launched instance, through its own xdg-dbus-proxy: ListSystems is ok" \
    "each of the 2 jobs of ListJobs has the four counts and a boolean mine" \
    "its launch record is bound to app-flatpak-$mb_app-10" "admitted, every served member judges the arguments" \
    "(i) a plain run (app-flatpak-$mb_app-" "(ii) --command (" "(ii) --env (" "(ii) --runtime from /var (" "(ii) --app-path (an empty /app) (" \
    "(ii) --usr-path (" "(ii) --devel (" "(ii) --sandbox (app-flatpak-$mb_app-" "its sandbox has no system bus, it cannot reach the door" \
    "(ii) an extra context option (" "(i) a plain run: no launch record of app-flatpak-$mb_app-" \
    "(iv) the portal's Spawn from the launched instance: the portal started pid 777" "(iv) the portal's Spawn with an empty /app (" \
    "(iv) the portal's Spawn --sandbox (" "(iv) the launching instance stays admitted: ListSystems is ok" \
    "GrantLaunch as root for the /var copy's app-flatpak-$mb_app-" "the /var copy: ListSystems and Delete are not-allowed" \
    "its record is bound: the refusal is its [Instance] keys" "A: every served member is not-allowed, whatever the arguments" \
    "(v) A's portal Spawn (identified as A) (app-flatpak-${fixture_ns}.TestPlatformA-" "an unsandboxed process of ruya-p1: not-an-app" \
    "Manage stays AccessDenied to ruya-p1" "B added its match rules" "the admin's Delete: ok and the request id req-1" \
    "root answered the request: cancelled" "the manager heard ManageResponse(req-1, cancelled)" "B heard the fence (Resume 1678)" \
    "B heard no RomsManage signal (no ManageResponse) and no ManageRequested" "root heard ManageRequested(req-1)" \
    "root heard ManageClosed(req-1, root): a shell's card for it closes" \
    "a process of ruya-p1 with the same match rules heard no ManageRequested and no ManageClosed" \
    "ListAccessRequests no longer lists req-1 (a restarted shell does not show it again)" "ruya-session is held (SIGSTOP)" \
    "before the re-grant: ListSystems is not-allowed" "the restarted door holds no record of app-flatpak-$mb_app-" \
    "ruya-session sent the record again to the restarted door" "after the re-grant: ListSystems is ok" \
    "Priority=10, a record granted: ListSystems is ok" "Priority=-1, a record granted: ListSystems is not-allowed" \
    "info: Priority=-1: [Instance] runtime-extensions=org.fedoraproject.Platform.GL.default=c8var" "$mb/good/ruyaos.conf is restored (Priority=10)" \
    "CreateProfile made the standard profile p2" "the standard profile's manager: ListSystems ok, Delete and DeleteArtwork not-allowed (RUY-1834), Play ok (a request, RUY-1416)" \
    "GameData1 holds the seeded nes entries, 32 with a cover" "the manager's OpenArt of 32 ids: 32 covers in one reply" \
    "the manager's OpenArt $mb_set (no cover): ok, nothing and no fd" "the door holds 0 fds after the manager's covers, as before" \
    "ruya-gamedata holds 0 fds after the manager's covers, as before" "the admin's DeleteArtwork: ok" "the manager heard EntriesChanged with $mb_one in changed" \
    "after it the manager's OpenArt of the 32: ok, nothing and no fd" "DeleteArtwork emptied $mb/good.romart" \
    "the shell answered the standard profile's Play: ManageResponse(req-play, not-found), no such game in its Library" \
    "p1 is signed in again" "the standard profile p2 is deleted" "PASS: nothing is over Home: the shell has not opened a Hub over a game since it started" \
    "info: (vi) $mb_app exports no D-Bus name" "the VM is clean: no fixture ref, no ruya-platform-test remote" "ALL CHECKS PASSED"; do
    expect_contains "platform manage: $want" "$out" "$want"
done
expect_lacks "platform manage: no FAIL when all is well" "$out" "FAIL"
# RUY-1824: artwork is off for the mode (the fake fetches again after a DeleteArtwork when it is on) and as it was after
# every end: a normal one, a TERM inside it, and `clean` after a killed run.
expect_contains "platform manage: artwork is off for the mode" "$out" "PASS: artwork is off for the mode"
[ "$(artwork_of "$mb/good")" = "true " ] && pass "platform manage: artwork on is put back" || fail "platform manage: artwork at the end '$(artwork_of "$mb/good")'"
[ "$(artwork_of "$mb/artoff")" = "false " ] && pass "platform manage: artwork off stays off" || fail "platform manage: artwork was off, at the end '$(artwork_of "$mb/artoff")'"
[ "$(artwork_of "$mb/term")" = "true " ] && pass "platform manage: a TERM still puts the artwork setting back" || fail "platform manage: after a TERM '$(artwork_of "$mb/term")'"
[ "$(artwork_of "$mb/clean")" = "false " ] && pass "platform manage: clean puts back what a killed run kept" || fail "platform manage: after clean '$(artwork_of "$mb/clean")'"
[ "$(cat "$mb/good/ruyaos.conf")" = "$(cat "$mb/ruyaos.conf.good")" ] && [ ! -e "$mb/good/ruyaos.conf.ruya-check-saved" ] \
    && pass "platform manage: the conf is as shipped at the end" || fail "platform manage: the conf changed or its saved copy is left"
grep -q '"var": false' "$mb/good/state.json" && grep -q '"ext": false' "$mb/good/state.json" && grep -q '"held": false' "$mb/good/state.json" && grep -q '"std": false' "$mb/good/state.json" \
    && [ -e "$mb/good.romart.cleaned" ] && [ -e "$mb/bug-play_unanswered,seed_failed.romart.cleaned" ] \
    && pass "platform manage: the /var copy and the extension are removed, ruya-session goes on, the profile is deleted, the seed is removed (a failed one too)" \
    || fail "platform manage: something the mode made is left: $(head -c 300 "$mb/good/state.json")"
for case in "no_binding:FAIL: (i) a plain run (app-flatpak-$mb_app-" "binds_impersonation:FAIL: (i) a plain run: the door has a launch record of" \
    "run_dead:FAIL: (i) a plain run: no instance with its sandbox's process came" \
    "spawn_records:FAIL: (iv) the portal's Spawn from the launched instance (" "no_keys:FAIL: the /var copy: '" \
    "no_keys:FAIL: Priority=-1, a record granted: '" "third_party:FAIL: A's calls: '" "unsandboxed_ok:FAIL: unsandboxed ListSystems as ruya-p1" \
    "manage_open:FAIL: Manage.ListCapabilities as ruya-p1" "role_ignored:FAIL: the standard profile's manager: '" \
    "leak_response:FAIL: B heard: signal org.ruyaos.Platform1.RomsManage.ManageResponse" "leak_requested:FAIL: ruya-p1's watcher: '" \
    "closed_unsaid:FAIL: root heard no ManageClosed(req-1, root): '" "leak_closed:FAIL: ruya-p1's watcher: '" \
    "still_listed:FAIL: ListAccessRequests still lists the answered req-1" \
    "admits_before_regrant:FAIL: before the re-grant: '" "no_regrant:FAIL: no re-grant of app-flatpak-$mb_app-" \
    "no_response:FAIL: the manager's ManageResponse: 'response none'" "args_unread:FAIL: the launched instance's calls with arguments not of their form" \
    "job_counts:FAIL: ListJobs: 1 of 2 jobs have the four counts" \
    "play_admin_only:FAIL: the standard profile's manager: '" "play_unanswered:FAIL: the standard profile's Play: 'response none '" \
    "no_record:FAIL: no 'p1 app-flatpak-$mb_app-" "no_match:FAIL: B's match rules" \
    "sandbox_gone:FAIL: (ii) --sandbox: no instance with its sandbox's process came" \
    "no_sandbox_key:FAIL: (ii) --sandbox (app-flatpak-$mb_app-" "no_sandbox_key:no system bus but no [Instance] sandbox=true" \
    "remote_kept:FAIL: left on the VM after the mode: " "remote_kept:remote:ruya-platform-test" "scope_kept:running:app-flatpak-$mb_app-" \
    "art_rdwr:FAIL: the manager's OpenArt of the 32: 'ok 32 32 $mb_one:c0ff0000:O_RDWR" "art_refused:FAIL: the manager's OpenArt of the 32: 'not-allowed 0 0'" \
    "art_short:FAIL: the manager's OpenArt of the 32: 'ok 31 31 " "art_leak:FAIL: the door's fds: 0 before, 1 after the manager's covers" \
    "art_unannounced:FAIL: the manager's EntriesChanged after DeleteArtwork: 'entries none'" "art_kept:FAIL: DeleteArtwork left in $mb/bug-" \
    "art_role_ignored:FAIL: the standard profile's manager: '" "seed_failed:FAIL: the seed failed" \
    "std_stays:FAIL: org.ruyaos.RomManager (ruya-app-ruya-p2-org.ruyaos.RomManager.service) is still in ListRunning 15 s after Stop" \
    "hub_left:FAIL: a Hub is open over Home: an earlier check left it (the shell logged 'ruya-shell: player 1's controller is gone: the Hub opens over the game')"; do
    g="$(for g in $mb_groups; do case ",$g," in *",${case%%:*},"*) echo "$g" ;; esac; done)"
    out="$(cat "$mb/bug-$g.out" 2>&1)"
    expect_contains "platform manage: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "platform manage: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
expect_contains "platform manage: no_jobs: no job kept is told, not failed" "$(cat "$mb/bug-play_admin_only,no_jobs.out" 2>&1)" "info: ListJobs is empty"
# A Hub left open is named first and the mode goes no further: nothing of it ran, so no later `failed` is read for the Hub.
out="$(cat "$mb/bug-hub_left.out" 2>&1)"
expect_contains "platform manage: hub_left says to reset the console" "$out" "vm-goto.ps1 home"
expect_lacks "platform manage: hub_left runs nothing after the first assertion" "$out" "Launch"
# leftover (no bug): a dead instance folder of the manager from an earlier run, and each Launch's folder written only after
# Launch answered, as Flatpak does on an image. The mode skips the newest folder from before each Launch, so it finds
# the run's own instance and passes; one that skipped nothing read the dead folder as a sandbox that ended.
out="$(cat "$mb/bug-leftover.out" 2>&1)"
expect_contains "platform manage: leftover: the launched instance is found past the dead folder" "$out" "ruya-session sent the door its launch record (app-flatpak-$mb_app-"
expect_contains "platform manage: leftover: the standard profile's launched manager is found too" "$out" "the standard profile's manager: ListSystems ok"
expect_contains "platform manage: leftover ends passed" "$out" "ALL CHECKS PASSED"
expect_lacks "platform manage: leftover: no FAIL" "$out" "FAIL"
[ -e "$mb/bug-leftover/run/1001/.flatpak/1/info" ] && [ ! -e "$mb/bug-leftover/run/.later" ] \
    && pass "platform manage: leftover: the dead folder stayed and every held-back folder was written" \
    || fail "platform manage: leftover: the dead folder is gone or a launch's folder was never written"
# A sandbox whose app never ran is a failure, never a refusal (no "has no system bus" for the --sandbox runs).
g="$(for g in $mb_groups; do case ",$g," in *,sandbox_gone,*) echo "$g" ;; esac; done)"
expect_lacks "platform manage: sandbox_gone is never counted as a sandbox without a system bus" "$(cat "$mb/bug-$g.out" 2>&1)" "its sandbox has no system bus"
# The probe's table is the contract's: every served RomsManage member (the XML's, without the planned ones) once, with
# its signature, and the mode's expectations name the same members in the same order.
out="$("$realpy" -I - "$here" <<'PYEOF'
import re, sys
here = sys.argv[1]
src = open(here + "/vm-platform-probe.py", encoding="utf-8").read()
# INVALID's rows, read as text (its arguments name TOO_LONG): the members and signatures.
probe = re.findall(r'^    \("(\w+)", "([^"]*)",', src.split("INVALID = [", 1)[1].split("\n]", 1)[0], re.M)
xml = open(here + "/../api/dbus/org.ruyaos.Platform1.xml", encoding="utf-8").read()
iface = xml.split('<interface name="org.ruyaos.Platform1.RomsManage">', 1)[1].split("</interface>", 1)[0]
served = []
for m in re.finditer(r'(<!--((?:(?!-->).)*)-->\s*)?<method name="(\w+)">(.*?)</method>', iface, re.S):
    if m.group(2) and "Planned (declared only" in m.group(2):
        continue
    sig = "".join(re.findall(r'type="([^"]+)" direction="in"', m.group(4)))
    served.append((m.group(3), sig))
mode = open(here + "/vm-platform-check.sh", encoding="utf-8").read()
want = re.findall(r"^(\w+) (?:ok|invalid-argument)$", mode.split('mg_invalid_want="', 1)[1].split('"\n', 1)[0], re.M)
print("probe", probe == served, len(served))
print("mode", [m for m, _ in probe] == want)
PYEOF
)"
expect_contains "platform manage: the probe's INVALID table is every served RomsManage member with its XML signature" "$out" "probe True 19"
expect_contains "platform manage: the mode's expectations name the probe's members in its order" "$out" "mode True"

#@@ section roms-default-app uses door-fake
# RUY-1817: vm-roms-check.sh default-app (ADR-048 A17, A31): ruya-platform's one call at Library1, and HasApp and DefaultApp
# as the launched ROM Manager reads them. One fake door, Session1 and Library1 over busctl, runuser (the probe on the
# manager's own connection), setpriv (the door's user), systemctl, journalctl, flatpak and date; FAKE_BUG breaks one fact.
echo "== vm-roms-check.sh default-app: who plays a game, as the ROM Manager reads it (RUY-1817) =="
dax="$tmp/defaultapp"; mkdir -p "$dax/bin"
door_fake_lib "$dax"
da_set=c0ffee00000000000000000000000022
da_one=c0ffee00000000000000000000000023
da_c8=c0ffee00000000000000000000000029
da_port=play.org.example.hellorecomp_defaultapp
sed "s/@FIXTURE_NS@/$fixture_ns/g; s/@ONE@/$da_one/g; s/@C8@/$da_c8/g; s/@PORT@/$da_port/g" > "$dax/fake.py" <<'PYEOF'
import re
from doorfake import *   # tool, args, bugs, run, proc, home, st, load, save, log, scope, make_instance, drop_instance, ...
MANAGER, EMU, ONE = "org.ruyaos.RomManager", "@FIXTURE_NS@.TestPlatformA", "@ONE@"
REMOTE, UID = "ruya-platform-test", 1001
C8, PORT, OTHER = "@C8@", "@PORT@", "org.example.OtherEmu"
load({"n": 0, "clock": 1000, "inst": {}, "journal": [], "installed": [], "remote": False, "choice": OTHER if "nes_taken" in bugs else "",
      "port": False, "ported": False})
def unit(app):
    return "ruya-app-ruya-p1-%s.service" % app
def plays(item):
    """Library1's one set of who plays an item: the emulator of nes, for the system and its entry (with nes_taken another
    one beside it); the port, for the chip8 entry alone, never for its system."""
    if item == "rom:" + C8:
        return [PORT] if st["port"] else []
    if item not in ("system:nes", "rom:" + ONE):
        return []
    return ([EMU] if EMU in st["installed"] and st.get("emu") else []) + ([OTHER] if "nes_taken" in bugs else [])
def low(*values):
    return " ".join(str(v).lower() for v in values)
common_tool()
if tool == "playcheck":
    verb = args[1]
    if verb == "install":
        if "port_skip" in bugs:
            print("SKIPPED: no chip8 at /root/chip8")
            sys.exit(2)
        if "port_install_fails" in bugs:
            st["port"] = True   # as a job that stops half way: the mode has to remove it
            save()
            print("FAIL: the port's install: failed")
            sys.exit(1)
        st["port"] = st["ported"] = True
        save()
        print(PORT)
    elif "port_kept" in bugs:
        print("FAIL: Play1.Remove of %s: busy -" % PORT)
        sys.exit(1)
    else:
        st["port"] = False
        save()
    sys.exit(0)
if tool == "probe":
    user, role, rest = args[0], args[1], args[2:]
    m = re.search(r"/proc/(\d+)/root", rest[0].replace("\\", "/"))
    if not m or not any(x["apid"] == m.group(1) for x in st["inst"].values()):
        print("manage connect FileNotFoundError")
        sys.exit(0)
    for word in rest[1:]:
        member, arg = word.split("=", 1)
        if "library_failed" in bugs:
            print("manage %s failed %s" % (member, low(*[False] * (1 if member == "HasApp" else 2))))
        elif member == "HasApp" and arg not in (ONE, C8):
            print("manage HasApp " + ("ok false" if "ghost_ok" in bugs else "not-found false"))
        elif member == "HasApp" and arg == C8:
            has = bool(plays("rom:" + arg)) and "port_hidden" not in bugs or "has_stuck" in bugs and st["ported"]
            print("manage HasApp ok " + low(bool(has)))
        elif member == "HasApp":
            print("manage HasApp ok " + low("has_always" in bugs or ("has_never" not in bugs and bool(plays("rom:" + arg)))))
        elif member == "DefaultApp":
            if arg == "chip8" and st["port"] and "port_counted" in bugs:
                print("manage DefaultApp ok false true Hello Recomp")
                continue
            there = bool(plays("system:" + arg))
            chosen = there and st["choice"] == EMU or (there and "chosen_only" in bugs)
            name = "" if not there else EMU if "app_id" in bugs else "Test Platform Emu"
            print("manage DefaultApp ok %s %s" % (low(chosen and "chosen_lost" not in bugs, there or "installed_always" in bugs), name))
    sys.exit(0)
if tool == "flatpak":
    verb = args[0]
    if verb == "install":
        st["installed"] = sorted(set(st["installed"]) | {a for a in args if a.startswith("@FIXTURE_NS@.")})
    elif verb == "uninstall":
        st["installed"] = [a for a in st["installed"] if a not in args or (a == EMU and "emu_kept" in bugs)]
    elif verb == "build-export" and os.path.basename(args[2]) == EMU:
        meta = "%s/files/share/metainfo/%s.metainfo.xml" % (args[2], EMU)
        st["emu"] = os.path.exists(meta) and 'key="x-ruya-systems">nes<' in open(meta).read()
    elif verb == "remote-add" and REMOTE in args:
        st["remote"] = True
    elif verb == "remote-delete" and REMOTE in args:
        st["remote"] = False
    elif verb == "remotes" and st["remote"]:
        print(REMOTE)
    elif verb == "info" and ("--show-origin" in args or args[-1] not in st["installed"]):
        sys.exit(1)
    save()
    sys.exit(0)
if tool == "systemctl":
    if "stop" in args:
        for i in list(st["inst"].values()):
            if scope(i) in args or "ruya-app-*.service" in args:
                drop_instance(i, UID)
    elif "list-units" in args:
        list_units()
    save()
    sys.exit(0)
# busctl; the door's user reaches it through setpriv (asdoor), as the bus policy of Library1 sees it.
door = tool == "asdoor"
if args[1] == "get-property":
    print('s "p1"')
    sys.exit(0)
method, rest = args[5], args[6:]
if door and (method != "PlayWithCandidates" or "door_denied" in bugs) and method + "_open" not in bugs:
    print("Call failed: Access denied")
    sys.exit(1)
if method == "Launch":
    iid, cpid, apid = new_ids()
    i = {"app": rest[1], "iid": iid, "cpid": cpid, "apid": apid, "unit": unit(rest[1])}
    launch_instance(i, UID, "[Application]\nname=%s\n\n[Instance]\ninstance-id=%s\n" % (rest[1], iid), ["DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket"])
    save()
    print('ss "ok" "%s"' % unit(rest[1]))
elif method == "PlayWithCandidates":
    apps = plays(rest[2])
    records = " ".join('2 "app" s "%s" "name" s "Test Platform Emu"' % a for a in apps)
    print(('saa{sv} "ok" %d %s' % (len(apps), records)).rstrip())
elif method == "PlayWith":
    print('sss "none" "" ""')
elif method == "SetPlayWith":
    if rest[2] == "system:nes":
        st["choice"] = rest[3]
    save()
    print('s "ok"')
elif method == "ListRunning":
    items = ['3 "instance" s "%s" "app_id" s "%s" "item" s ""' % (i["unit"], i["app"]) for i in st["inst"].values()]
    print("aa{sv} %d %s" % (len(items), " ".join(items)))
elif method == "Stop":
    for i in list(st["inst"].values()):
        if i["unit"] == rest[1]:
            drop_instance(i, UID)
    save()
    print('s "ok"')
else:
    print('s "ok"')
PYEOF
for t in flatpak systemctl journalctl busctl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$dax/fake.py" "$t" > "$dax/bin/$t"
done
printf '#!/bin/sh\nexit 0\n' > "$dax/bin/ldd"
door_sleep "$dax/bin" "$dax/fake.py"
printf '#!/bin/sh\nif [ "$1" = +%%s ]; then exec "%s" "%s" date; fi\nexec /usr/bin/date "$@"\n' "$realpy" "$dax/fake.py" > "$dax/bin/date"
printf '#!/bin/sh\nprintf "%%s:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$2" "$FAKE_HOME"\n' > "$dax/bin/getent"
printf '#!/bin/sh\ncase "$2" in ruya-p1) echo 1001 ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$dax/bin/id"
# setpriv: the door's user and no other; runuser: the probe is the fake's, anything else runs as it is.
printf '#!/bin/sh\n[ "$1 $2" = "--reuid=ruya-platform --regid=ruya-platform" ] || exit 9\nwhile [ "$1" != "--" ]; do shift; done\nshift 2\nexec "%s" "%s" asdoor "$@"\n' "$realpy" "$dax/fake.py" > "$dax/bin/setpriv"
cat > "$dax/bin/runuser" <<SHIMEOF
#!/bin/sh
u=""
while [ "\$#" -gt 0 ] && [ "\$1" != "--" ]; do [ "\$1" = -u ] && u="\$2"; shift; done
shift
case "\$3" in *vm-platform-probe.py) shift 3; exec "$realpy" "$dax/fake.py" probe "\$u" "\$@" ;; esac
exec "\$@"
SHIMEOF
# The seeder is the script itself on an image; here its seed, ids and clean alone.
cat > "$dax/roms-check.sh" <<SEEDEOF
#!/bin/sh
case "\$1" in
seedids) if [ "\$2" = chip8 ]; then echo "$da_c8"; else echo "$da_set $da_one"; fi ;;
seed) case ",\${FAKE_BUG:-}," in *,seed_fails,*) echo "FAIL: cannot write the index"; exit 1 ;; esac; mkdir -p "\$FAKE_COLL" && echo "ALL CHECKS PASSED" ;;
clean) rm -rf "\$FAKE_COLL" ;;
esac
SEEDEOF
# The port is vm-play-check.sh romport's (its own section: play-romport).
printf '#!/bin/sh\nexec "%s" "%s" playcheck "$@"\n' "$realpy" "$dax/fake.py" > "$dax/play-check.sh"
chmod +x "$dax/bin/"*
: > "$vmt_deadlines"   # every run passes it to the mode (ADR-058; the summary fails on a line in it)
da_run() { # <run folder>, FAKE_BUG in the environment: one run of the mode with a state of its own (runs go in parallel)
    local rd="$1"
    mkdir -p "$rd/run" "$rd/proc" "$rd/home"
    FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_COLL="$rd/coll" \
        PLAT_WORK="$rd/work" PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" PLAT_ROMS_CHECK="$dax/roms-check.sh" PLAT_PLAY_CHECK="$dax/play-check.sh" PLAT_CHIP8_HEX="$here/../samples/chip8/rom/test.ch8.hex" VMT_DEADLINES="$vmt_deadlines" \
        RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$dax/bin:$shims:$PATH" bash "$here/vm-roms-check.sh" default-app > "$rd.out" 2>&1
    echo "exit $?" >> "$rd.out"
}
da_run "$dax/good" &
for b in seed_fails door_denied SetPlayWith_open PlayWith_open library_failed has_always has_never ghost_ok installed_always chosen_only chosen_lost app_id emu_kept \
    nes_taken port_skip port_install_fails port_hidden port_counted has_stuck port_kept; do
    FAKE_BUG="$b" da_run "$dax/bug-$b" &
done
wait
out="$(cat "$dax/good.out")"
for want in "PASS: profile p1 is signed in" "PASS: GameData1 holds the seeded nes entries" "PASS: Library1 knows rom:$da_one" \
    "PASS: ruya-platform may call PlayWithCandidates: system:nes, no app" "PASS: ruya-platform may not call SetPlayWith" \
    "PASS: ruya-platform may not call PlayWith (" "PASS: no emulator: HasApp is ok false" \
    "PASS: no emulator: DefaultApp (chosen, installed, name) is ok false false" "PASS: no emulator: that is what Library1 says" \
    "PASS: HasApp of an id no entry has: not-found" "PASS: Library1 lists the fixture as the entry's candidate" \
    "PASS: the only emulator: HasApp is ok true" "PASS: the only emulator: DefaultApp (chosen, installed, name) is ok false true Test Platform Emu" \
    "PASS: the only emulator: that is what Library1 says" \
    "PASS: the chosen emulator: DefaultApp (chosen, installed, name) is ok true true Test Platform Emu" \
    "PASS: GameData1 holds the chip8 entry $da_c8" "PASS: Library1 lists the port $da_port as the ROM's candidate" \
    "PASS: only a port: HasApp is ok true" "PASS: only a port: DefaultApp (chosen, installed, name) is ok false false" \
    "PASS: only a port: that is what Library1 says" "PASS: the port uninstalled: HasApp is ok false" \
    "PASS: the port uninstalled: DefaultApp (chosen, installed, name) is ok false false" "PASS: the port uninstalled: that is what Library1 says" \
    "PASS: the VM is clean" "ALL CHECKS PASSED" "exit 0"; do
    expect_contains "roms default-app: $want" "$out" "$want"
done
expect_lacks "roms default-app: no FAIL when all is well" "$out" "FAIL"
grep -q '"installed": \[\]' "$dax/good/state.json" && grep -q '"remote": false' "$dax/good/state.json" && grep -q '"choice": ""' "$dax/good/state.json" \
    && grep -q '"inst": {}' "$dax/good/state.json" && grep -q '"port": false' "$dax/good/state.json" && [ ! -e "$dax/good/coll" ] \
    && pass "roms default-app: the fixtures, the port, the remote, the choice, the manager and the seed are gone at the end" \
    || fail "roms default-app: something the mode made is left: $(head -c 400 "$dax/good/state.json")"
for case in "seed_fails:FAIL: the seed failed: FAIL: cannot write the index" \
    "door_denied:FAIL: PlayWithCandidates system:nes as ruya-platform: Call failed: Access denied" \
    "SetPlayWith_open:FAIL: SetPlayWith as ruya-platform: s \"ok\"" \
    "PlayWith_open:FAIL: PlayWith as ruya-platform: sss \"none\"" \
    "library_failed:FAIL: no emulator: HasApp is 'failed false'" \
    "has_always:FAIL: no emulator: HasApp is 'ok true', Library1's candidates of the entry: false" \
    "has_never:FAIL: the only emulator: HasApp is 'ok false', Library1's candidates of the entry: true" \
    "ghost_ok:FAIL: HasApp of an id no entry has: 'ok false', want not-found" \
    "installed_always:FAIL: no emulator: DefaultApp is 'ok false true'" \
    "chosen_only:FAIL: the only emulator: DefaultApp is 'ok true true Test Platform Emu'" \
    "chosen_lost:FAIL: the chosen emulator: DefaultApp is 'ok false true Test Platform Emu'" \
    "app_id:FAIL: the only emulator: DefaultApp is 'ok false true ${fixture_ns}.TestPlatformA'" \
    "emu_kept:FAIL: left on the VM after the mode: ${fixture_ns}.TestPlatformA" \
    "nes_taken:FAIL: another app plays nes, the player's choice for it is left alone" \
    "port_install_fails:FAIL: the port is not installed: FAIL: the port's install: failed" \
    "port_hidden:FAIL: only a port: HasApp is 'ok false', Library1's candidates of the entry: true" \
    "port_counted:FAIL: only a port: DefaultApp is 'ok false true Hello Recomp'" \
    "has_stuck:FAIL: the port uninstalled: HasApp is 'ok true', Library1's candidates of the entry: false" \
    "port_kept:FAIL: the port was not removed: FAIL: Play1.Remove of $da_port: busy -"; do
    out="$(cat "$dax/bug-${case%%:*}.out" 2>&1)"
    expect_contains "roms default-app: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "roms default-app: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
grep -q '"choice": "org.example.OtherEmu"' "$dax/bug-nes_taken/state.json" && pass "roms default-app: a choice of another emulator of nes is left as it was" \
    || fail "roms default-app: the player's choice for nes: $(head -c 400 "$dax/bug-nes_taken/state.json")"
for b in port_install_fails port_hidden port_counted has_stuck; do
    grep -q '"port": false' "$dax/bug-$b/state.json" && [ ! -e "$dax/bug-$b/coll" ] && pass "roms default-app: $b leaves no port and no seeded ROM" || fail "roms default-app: $b left the port or the seed"
done
out="$(cat "$dax/bug-port_skip.out")"
expect_contains "roms default-app: without the built sample the port step says SKIP" "$out" "SKIP: the port step: no chip8 at /root/chip8"
expect_contains "roms default-app: and the rest of the mode still passes" "$out" "ALL CHECKS PASSED"

#@@ section rom-manager uses door-fake
# RUY-1662: vm-rom-manager-check.sh play (ADR-048 A12): the real RomManager, launched by Session1, asks the manager door to
# play a planted chip8 entry and the live shell starts the game. One fake door and shell over busctl (Session1's Launch,
# ListRunning and Stop, Library1's PlayWithCandidates and SetPlayWith), runuser (the probe's manage role: the manager's own
# connection), systemctl, journalctl, flatpak and date, a fake chip8 binary and a fake vm-roms-check.sh that plants its ROM.
# The shell takes a Play when it is the app in front; FAKE_BUG breaks one fact (each assertion has its mutation).
echo "== vm-rom-manager-check.sh play: the real RomManager plays a planted chip8 entry through the live shell (RUY-1662) =="
rmx="$tmp/rommanager"; mkdir -p "$rmx/bin"
door_fake_lib "$rmx"
rm_app=org.ruyaos.RomManager
rm_c8=${fixture_ns}.TestChip8
rm_id=c0ffee00000000000000000000000029
sed "s/@FIXTURE_NS@/$fixture_ns/g" > "$rmx/fake.py" <<'PYEOF'
import os, re
from doorfake import *   # tool, args, bugs, run, proc, home, st, load, save, log, scope, make_instance, drop_instance, ...
MANAGER, C8, ID = "org.ruyaos.RomManager", "@FIXTURE_NS@.TestChip8", "c0ffee00000000000000000000000029"
REMOTE, UID = "ruya-platform-test", 1001
load({"n": 0, "clock": 1000, "inst": {}, "journal": [], "installed": [], "remote": False, "choice": "", "plays": 0, "game": False, "front": {}, "played": {}})
def unit(app):
    return "ruya-app-ruya-p1-%s.service" % app
def new_instance(app, launched=False):
    """A run of app: a Session1 Launch (launched: launch_instance), else the game the shell starts."""
    iid, cpid, apid = new_ids()
    i = {"app": app, "iid": iid, "cpid": cpid, "apid": apid, "unit": unit(app)}
    (launch_instance if launched else make_instance)(i, UID, "[Application]\nname=%s\n\n[Instance]\ninstance-id=%s\n" % (app, iid), ["DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket"])
    return i
common_tool()
if tool == "probe":
    user, role, rest = args[0], args[1], args[2:]
    m = re.search(r"/proc/(\d+)/root", rest[0].replace("\\", "/"))
    i = next((x for x in st["inst"].values() if x["apid"] == m.group(1)), None) if m else None
    if i is None:
        print("manage connect FileNotFoundError")
        sys.exit(0)
    for word in rest[1:]:
        if word.startswith("Play="):
            if "play_refused" in bugs:
                print("manage Play not-allowed", flush=True)
                continue
            st["plays"] += 1
            st["request"] = "req-play"
            save()
            print("manage Play ok req-play", flush=True)
        elif word.startswith("response="):
            # The shell takes the Play when the app is the one in front: with late_front the first ask is too early.
            answer = "ok"
            if "play_failed" in bugs or ("late_front" in bugs and st["plays"] < 2):
                answer = "failed"
            elif "play_other" in bugs:
                answer = "not-found"
            # By what is installed, as the shell reads it: no emulator of chip8, no-app ("no_app_ok": a shell that says ok).
            if answer == "ok" and C8 not in st["installed"] and "no_app_ok" not in bugs:
                answer = "no-app"
            if "play_unanswered" in bugs:
                print("response none", flush=True)
            else:
                print("response req-play %s" % answer, flush=True)
            if answer == "ok" and "play_unanswered" not in bugs:
                # The shell starts the game (the Shell's Play decision: the player's choice for chip8, no picker); a sample
                # that does not play the ROM it holds is gone at once.
                if st.get("run_ok"):
                    game = new_instance(C8)
                    st["game"] = True
                    if "no_game_record" not in bugs:
                        log("p1 %s: launch record of %s (rom %s)" % (scope(game), C8, "none" if "rom_none" in bugs else ID))
    save()
    sys.exit(0)
if tool == "key":
    # Return in the manager: it opens the system, and the kit's words about the cover are in the app's log (art, RUY-1800).
    if "key_fails" in bugs:
        sys.exit(1)
    st["keys"] = st.get("keys", 0) + 1
    seen = args == ["return"] and any(i["app"] == MANAGER for i in st["inst"].values()) and st["keys"] >= (2 if "key_early" in bugs else 1)
    if seen and "art_silent" not in bugs:
        words = "the box art of %s: it is no webp picture" % ID if "no_webp" in bugs else "box art: the first cover is decoded (webp, 200 x 300)"
        st["journal"].append([st["clock"], "ruya-platform-binding: " + words])
    save()
    sys.exit(0)
if tool == "flatpak":
    verb = args[0]
    if (verb == "install" and "install_fails" in bugs) or (verb == "remote-add" and "remote_add_fails" in bugs):
        sys.exit(1)
    if verb == "install":
        st["installed"] = sorted(set(st["installed"]) | {a for a in args if a.startswith("@FIXTURE_NS@.")})
    elif verb == "uninstall":
        st["installed"] = [a for a in st["installed"] if a not in args or (a == C8 and "c8_kept" in bugs)]
    elif verb == "build-export" and os.path.basename(args[2]) == C8:
        # What the fixture is made of: an emulator of chip8 for Library1 (its appstream metadata and desktop entry), and a run
        # script that plays the ROM its launch record holds, until it is stopped (a headless sample, never a pick).
        d = args[2]
        meta = d + "/files/share/metainfo/%s.metainfo.xml" % C8
        st["emu"] = os.path.exists(meta) and 'key="x-ruya-systems">chip8<' in open(meta).read() and os.path.exists(d + "/files/share/applications/%s.desktop" % C8)
        st["run_ok"] = "/usr/bin/chip8 --held --headless -1 " in open(d + "/files/bin/run").read()
    elif verb == "remote-add" and REMOTE in args:
        st["remote"] = True
    elif verb == "remote-delete" and REMOTE in args and "remote_kept" not in bugs:
        st["remote"] = False
    elif verb == "remotes":
        if st["remote"]:
            print(REMOTE)
    elif verb == "info" and "--show-origin" not in args and args[-1] in st["installed"]:
        save()
        sys.exit(0)
    elif verb == "info":
        sys.exit(1)
    save()
    sys.exit(0)
if tool == "systemctl":
    if "stop" in args:
        for i in list(st["inst"].values()):
            if (scope(i) in args or "ruya-app-*.service" in args) and not (i["app"] == C8 and "game_stuck" in bugs):
                drop_instance(i, UID)
    elif "list-units" in args:
        list_units()
    elif "show" in args:
        print("4321")
    elif "restart" in args and "ruya-session" in args and "record_lost" in bugs:
        st["played"] = {}
    save()
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
if args[1] == "get-property":
    print('s ""' if "nobody" in bugs else 's "p1"')
    sys.exit(0)
method, rest = args[5], args[6:]
if method == "Launch":
    app = rest[1]
    i = new_instance(app, launched=True)
    if app == MANAGER and "no_manager_record" not in bugs:
        log("p1 %s: launch record of %s (rom none)" % (scope(i), app))
    if app == MANAGER and "no_apphost" not in bugs:
        st["journal"].append([st["clock"], "ruya-apphost: /run/ruya-ui/ruya-p1/ui.json: read"])
    save()
    print('ss "ok" "%s"' % unit(app))
elif method == "PlayWithCandidates":
    listed = C8 in st["installed"] and st.get("emu") and "no_candidate" not in bugs
    if "other_emulator" in bugs and C8 not in st["installed"]:
        print('saa{sv} "ok" 1 1 "app" s "org.example.Chip8"')
    else:
        print('saa{sv} "ok" 1 1 "app" s "%s"' % C8 if listed else 'saa{sv} "ok" 0')
elif method == "SetPlayWith":
    if rest[3] == "":
        st["choice"] = ""
        print('s "ok"')
    elif "setplay_refused" in bugs:
        print('s "invalid"')
    else:
        st["choice"] = rest[3]
        print('s "ok"')
    save()
elif method == "ListRunning":
    items = []
    for i in st["inst"].values():
        item = "rom:" + ID if i["app"] == C8 and "no_running" not in bugs else "flatpak:" + i["app"]
        items.append('"instance" s "%s" "app_id" s "%s" "item" s "%s"' % (i["unit"], i["app"], item))
    print("aa{sv} %d %s" % (len(items), " ".join("3 " + x for x in items)) if items else "aa{sv} 0")
elif method == "Stop":
    for i in list(st["inst"].values()):
        if i["unit"] == rest[1] and not (i["app"] == C8 and ("game_survives" in bugs or "game_stuck" in bugs)):
            drop_instance(i, UID)
            # A run counts from 10 s in front: five reports, 2 s apart.
            if st["front"].get(i["unit"], 0) >= 5 and not (i["app"] == C8 and "rom_unrecorded" in bugs):
                st["ends"] = st.get("ends", 1760000000) + 1
                st["played"]["rom:" + ID if i["app"] == C8 else "flatpak:" + i["app"]] = st["ends"]
    save()
    print('s "ok"')
elif method == "ReportPresence":
    st["front"][rest[2]] = st["front"].get(rest[2], 0) + 1
    save()
    print('s "ok"')
elif method == "GetLastPlayed":
    print(" ".join(['sa{sx} "ok" %d' % len(st["played"])] + ['"%s" %d' % (k, 0 if "rom_first" in bugs and k.startswith("rom:") else v) for k, v in sorted(st["played"].items())]))
else:
    print('s "ok"')
PYEOF
for t in flatpak systemctl journalctl busctl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$rmx/fake.py" "$t" > "$rmx/bin/$t"; chmod +x "$rmx/bin/$t"
done
printf '#!/bin/sh\nexit 0\n' > "$rmx/bin/ldd"
door_sleep "$rmx/bin" "$rmx/fake.py"
printf '#!/bin/sh\nif [ "$1" = +%%s ]; then exec "%s" "%s" date; fi\nexec /usr/bin/date "$@"\n' "$realpy" "$rmx/fake.py" > "$rmx/bin/date"
printf '#!/bin/sh\nprintf "%%s:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$2" "$FAKE_HOME"\n' > "$rmx/bin/getent"
printf '#!/bin/sh\ncase "$2" in ruya-p1) echo 1001 ;; ruya-shell) echo 1000 ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$rmx/bin/id"
# runuser: the probe (python3 -I <probe> <role> ...) is the fake's; anything else runs as it is. With the term bug the check
# is sent a TERM at its first call of the door (its trap must clean up).
cat > "$rmx/bin/runuser" <<SHIMEOF
#!/bin/sh
u=""
while [ "\$#" -gt 0 ] && [ "\$1" != "--" ]; do [ "\$1" = -u ] && u="\$2"; shift; done
shift
case "\$3" in *vm-platform-probe.py)
    case ",\${FAKE_BUG:-}," in *,term,*) kill -TERM "\$(cat "\$FAKE_PIDFILE")"; exit 0 ;; esac
    [ -f "\$3" ] || { echo "python3: can't open file '\$3': [Errno 2] No such file or directory"; exit 2; }
    shift 3; exec "$realpy" "$rmx/fake.py" probe "\$u" "\$@" ;;
esac
exec "\$@"
SHIMEOF
# The seeder (vm-roms-check.sh): the entry's id, a seed chip8 that plants the ROM it is given, and clean.
cat > "$rmx/roms-check.sh" <<'SEEDEOF'
#!/bin/sh
case "$1 $2" in
"seedids chip8") echo c0ffee00000000000000000000000029 ;;
"seed chip8")
    case ",${FAKE_BUG:-}," in *,seed_fails,*) echo "FAIL: cannot write the index"; exit 1 ;; esac
    [ -f "$3" ] || { echo "FAIL: no ROM at '$3'"; exit 1; }
    mkdir -p "$FAKE_COLL" && cp "$3" "$FAKE_COLL/test.ch8" && echo "ALL CHECKS PASSED" ;;
"seed cover")
    case ",${FAKE_BUG:-}," in *,seed_fails,*) echo "FAIL: cannot write the index"; exit 1 ;; esac
    # A WebP file of 206 bytes, as its own header says.
    [ -s "$3" ] && [ "$(head -c 4 "$4")$(head -c 12 "$4" | tail -c 4)" = RIFFWEBP ] && [ "$(wc -c < "$4")" -eq 206 ] || { echo "FAIL: no picture at '$4'"; exit 1; }
    mkdir -p "$FAKE_COLL" && cp "$4" "$FAKE_COLL/box-art" && echo "ALL CHECKS PASSED" ;;
"clean "*) rm -rf "$FAKE_COLL" ;;
esac
exit 0
SEEDEOF
printf '#!/bin/sh\necho the sample\n' > "$rmx/chip8"
printf '12 0A ; too short to be the test ROM\n' > "$rmx/short.hex"
chmod +x "$rmx/bin/"* "$rmx/chip8"
rmplay() { # <run folder> [<chip8 binary> [<ROM text>]], FAKE_BUG in the environment: one run of the mode with a state of its own (runs go in parallel)
    local rd="$1" pidfile
    rm -rf "$rd"; mkdir -p "$rd/run" "$rd/proc" "$rd/home"
    case ",${FAKE_BUG:-}," in *,leftover,*) dead_instance "$rd/run/1001" "$rm_app" ;; esac
    pidfile="$rd/script.pid"
    # vmt-wait: RUY-1975 rom-manager: the door-fake bug variants still end on these deadlines, not on a sentinel (ADR-058 part c)
    FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_COLL="$rd/coll" FAKE_PIDFILE="$pidfile" \
        PLAT_WORK="$rd/work" PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" PLAT_MG_WAIT=3 PLAT_RM_TRIES=2 PLAT_RM_PAUSE=1 PLAT_RM_LIB_WAIT=3 \
        PLAT_CHIP8="${2:-$rmx/chip8}" PLAT_CHIP8_HEX="${3:-$here/../samples/chip8/rom/test.ch8.hex}" PLAT_ROMS_CHECK="$rmx/roms-check.sh" \
        PLAT_INJECT="$rmx/key.py" PLAT_RM_ART_WAIT=2 RT_SRC_ROOT="$rtroot/src" PATH="$rtroot/bin:$rmx/bin:$shims:$PATH" bash "$here/vm-rom-manager-check.sh" "${MODE:-play}" > "$rd.out" 2>&1 &
    echo $! > "$pidfile"
    wait $!
    echo "exit $?" >> "$rd.out"
}
# vm-inject-key.py: the key goes to the fake.
printf 'import os, sys\nos.execv(sys.executable, [sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "fake.py"), "key"] + sys.argv[1:])\n' > "$rmx/key.py"
# The good run and the mutation runs at once. Each FAKE_BUG breaks one fact and fails its own line.
rm_bugs="rom_unrecorded rom_first record_lost seed_fails remote_add_fails install_fails no_candidate setplay_refused no_manager_record play_refused play_failed play_other play_unanswered no_app_ok other_emulator no_running no_game_record rom_none game_survives game_stuck c8_kept remote_kept term late_front hub_left leftover"
rmplay "$rmx/good" &
for b in $rm_bugs; do FAKE_BUG="$b" rmplay "$rmx/bug-$b" & done
(MODE=check rmplay "$rmx/check") &
(MODE=art rmplay "$rmx/art" "$rmx/none") &
rm_art_bugs="seed_fails no_apphost key_fails key_early art_silent no_webp hub_left"
for b in $rm_art_bugs; do (MODE=art FAKE_BUG="$b" rmplay "$rmx/art-$b" "$rmx/none") & done
(rmplay "$rmx/nochip8" "$rmx/none"; true) &
(rmplay "$rmx/nohex" "" "$rmx/none.hex"; true) &
(rmplay "$rmx/short" "" "$rmx/short.hex"; true) &
wait
out="$(cat "$rmx/good.out")"
for want in "profile p1 is signed in" "the test ROM is 418 bytes, made from its text" "GameData1 holds the chip8 entry $rm_id" \
    "PASS: Library1 knows rom:$rm_id" "PASS: no installed app plays it" "PASS: Play($rm_id) with no emulator installed: ManageResponse(req-play, no-app)" \
    "the chip8 fixture is built" "chip8 installed" "Library1 lists rom:$rm_id with the fixture as its Play with candidate" \
    "SetPlayWith system:chip8 the fixture: ok" "Launch $rm_app through Session1: ruya-app-ruya-p1-$rm_app.service" \
    "ruya-session sent the door its launch record (app-flatpak-$rm_app-" "RomsManage.Play($rm_id) from the manager: ok, request req-play" \
    "the shell answered the request: ManageResponse(req-play, ok), the game is starting" "Session1.ListRunning has rom:$rm_id: the game runs" \
    "the door's journal has ruya-session's launch record of $rm_c8 (rom $rm_id)" \
    "PASS: nothing is over Home: the shell has not opened a Hub over a game since it started" \
    "PASS: GetLastPlayed: rom:$rm_id (1760000002) was played after flatpak:$rm_app (1760000001)" \
    "PASS: GetLastPlayed after a restart of ruya-session: rom:$rm_id (1760000002) was played after" \
    "the VM is clean: no fixture ref, no ruya-platform-test remote" "ALL CHECKS PASSED" "exit 0"; do
    expect_contains "rom manager: $want" "$out" "$want"
done
expect_lacks "rom manager: no FAIL when all is well" "$out" "FAIL"
[ "$(wc -c < "$rmx/good/state.json")" -gt 0 ] && grep -q '"installed": \[\]' "$rmx/good/state.json" && grep -q '"remote": false' "$rmx/good/state.json" \
    && grep -q '"choice": ""' "$rmx/good/state.json" && grep -q '"inst": {}' "$rmx/good/state.json" && [ ! -e "$rmx/good/coll" ] \
    && pass "rom manager: the fixtures, the remote, the choice, every instance and the planted entry are gone at the end" \
    || fail "rom manager: something the mode made is left: $(head -c 400 "$rmx/good/state.json") coll: $(ls "$rmx/good" | tr '\n' ' ')"
grep -q '"plays": 2' "$rmx/good/state.json" && pass "rom manager: one Play answered no-app, one ok, neither asked again" || fail "rom manager: plays: $(grep -o '"plays": [0-9]*' "$rmx/good/state.json")"
out="$(cat "$rmx/check.out")"
expect_contains "rom manager: check passes" "$out" "ALL CHECKS PASSED"
expect_contains "rom manager: check is play" "$out" "the game is starting"
expect_contains "rom manager: and art" "$out" "PASS: the app decoded the cover: webp, 200 x 300"
# art (RUY-1800): the app's own word that it read the planted WebP cover; no chip8 sample is needed.
out="$(cat "$rmx/art.out")"
for want in "GameData1 holds the chip8 entry $rm_id with a cover" "Launch $rm_app through Session1" "PASS: the app decoded the cover: webp, 200 x 300" \
    "the VM is clean" "ALL CHECKS PASSED" "exit 0"; do
    expect_contains "rom manager art: $want" "$out" "$want"
done
grep -q '"keys": 1' "$rmx/art/state.json" && grep -q '"inst": {}' "$rmx/art/state.json" && [ ! -e "$rmx/art/coll" ] \
    && pass "rom manager art: one press, and the app and the entry are gone at the end" || fail "rom manager art: $(head -c 400 "$rmx/art/state.json")"
for case in "seed_fails:FAIL: the seed failed: FAIL: cannot write the index" \
    "no_apphost:FAIL: nothing of the app's host in its log" \
    "key_fails:FAIL: the key could not be injected" \
    "art_silent:in the app's log after 2 presses of Return: " \
    "no_webp:in the app's log after 1 presses of Return: ruya-platform-binding: the box art of $rm_id: it is no webp picture" \
    "hub_left:FAIL: a Hub is open over Home"; do
    out="$(cat "$rmx/art-${case%%:*}.out" 2>&1)"
    expect_contains "rom manager art: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "rom manager art: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
expect_contains "rom manager art: a press before the window is there is made again" "$(cat "$rmx/art-key_early.out")" "ALL CHECKS PASSED"
for case in "seed_fails:FAIL: the seed failed: FAIL: cannot write the index" \
    "remote_add_fails:FAIL: remote-add" "install_fails:FAIL: flatpak install of chip8 failed" \
    "no_candidate:FAIL: Library1 does not list the fixture as a candidate for rom:$rm_id" \
    "setplay_refused:FAIL: SetPlayWith system:chip8: s \"invalid\"" \
    "no_manager_record:FAIL: no 'p1 app-flatpak-$rm_app-" \
    "no_app_ok:FAIL: Play with no emulator installed: 'ok'" \
    "other_emulator:FAIL: candidates before the fixture is installed: saa{sv} \"ok\" 1 1 \"app\" s \"org.example.Chip8\"" \
    "play_refused:FAIL: the manager's Play: 'manage Play not-allowed" \
    "play_failed:FAIL: the shell's answer to the Play: 'failed'" \
    "play_other:FAIL: the shell's answer to the Play: 'not-found'" \
    "play_unanswered:FAIL: the shell's answer to the Play: 'none'" \
    "no_running:FAIL: ListRunning has no rom:$rm_id" \
    "no_game_record:FAIL: no ': launch record of $rm_c8 (rom $rm_id)' in the door's journal" \
    "rom_none:FAIL: no ': launch record of $rm_c8 (rom $rm_id)' in the door's journal" \
    "game_survives:FAIL: the game (ruya-app-ruya-p1-$rm_c8.service) is still in ListRunning 15 s after Stop" \
    "rom_unrecorded:FAIL: GetLastPlayed: rom:$rm_id at ''" \
    "rom_first:FAIL: GetLastPlayed: rom:$rm_id at '0'" \
    "record_lost:FAIL: GetLastPlayed after a restart of ruya-session: rom:$rm_id at ''" \
    "c8_kept:FAIL: left on the VM after the mode: ${rm_c8}" \
    "game_stuck:FAIL: left on the VM after the mode: running:app-flatpak-${rm_c8}-" \
    "remote_kept:FAIL: left on the VM after the mode: remote:ruya-platform-test" \
    "hub_left:FAIL: a Hub is open over Home: an earlier check left it (the shell logged 'ruya-shell: player 1's controller is gone: the Hub opens over the game')"; do
    out="$(cat "$rmx/bug-${case%%:*}.out" 2>&1)"
    expect_contains "rom manager: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "rom manager: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
# A Hub left open is named before anything is installed or asked: no Play, nothing to clean.
out="$(cat "$rmx/bug-hub_left.out")"
expect_contains "rom manager: hub_left says to reset the console" "$out" "vm-goto.ps1 home"
expect_lacks "rom manager: hub_left asks nothing of the shell" "$out" "Launch"
# The shell is asked again while it answers failed (the manager's window is not in front yet), up to the tries; any other
# answer is final.
grep -q '"plays": 6' "$rmx/bug-play_failed/state.json" && pass "rom manager: failed is asked again, the tries and one more (before the install and after it)" || fail "rom manager: plays with failed: $(grep -o '"plays": [0-9]*' "$rmx/bug-play_failed/state.json")"
grep -q '"plays": 2' "$rmx/bug-play_other/state.json" && pass "rom manager: not-found is final, asked once each time" || fail "rom manager: plays with not-found: $(grep -o '"plays": [0-9]*' "$rmx/bug-play_other/state.json")"
out="$(cat "$rmx/bug-late_front.out")"
expect_contains "rom manager: a shell that answers failed at first and ok at the second ask passes" "$out" "the shell answered the request: ManageResponse(req-play, ok)"
expect_contains "rom manager: late_front ends passed" "$out" "ALL CHECKS PASSED"
grep -q '"plays": 3' "$rmx/bug-late_front/state.json" && pass "rom manager: late_front asked twice before the no-app, once after it" || fail "rom manager: plays with late_front: $(grep -o '"plays": [0-9]*' "$rmx/bug-late_front/state.json")"
# leftover (no bug): a dead RomManager folder from an earlier run and the Launch's folder written after Launch answered;
# the mode skips the newest folder from before the Launch, so it finds the run's own instance.
out="$(cat "$rmx/bug-leftover.out")"
expect_contains "rom manager: leftover: the launched instance is found past the dead folder" "$out" "ruya-session sent the door its launch record (app-flatpak-$rm_app-"
expect_contains "rom manager: leftover ends passed" "$out" "ALL CHECKS PASSED"
# A TERM in the middle of the mode: the trap still removes the fixtures, the remote, the choice and the entry.
out="$(cat "$rmx/bug-term.out")"
expect_contains "rom manager: a TERM ends the mode with 143" "$out" "exit 143"
grep -q '"installed": \[\]' "$rmx/bug-term/state.json" && grep -q '"remote": false' "$rmx/bug-term/state.json" && grep -q '"choice": ""' "$rmx/bug-term/state.json" \
    && grep -q '"inst": {}' "$rmx/bug-term/state.json" && [ ! -e "$rmx/bug-term/coll" ] \
    && pass "rom manager: an early end (TERM) still removes the fixtures, the remote, the choice, the instances and the entry" \
    || fail "rom manager: a TERM left something: $(head -c 400 "$rmx/bug-term/state.json")"
out="$(cat "$rmx/nochip8.out")"
expect_contains "rom manager: without the built sample it is SKIPPED with the build command" "$out" "SKIPPED: no chip8 at $rmx/none: build it in FedoraLinux-44"
expect_contains "rom manager: without the built sample it exits 2" "$out" "exit 2"
out="$(cat "$rmx/nohex.out")"
expect_contains "rom manager: without the ROM's text it is SKIPPED, naming the file to copy" "$out" "SKIPPED: no test ROM text at $rmx/none.hex: copy samples/chip8/rom/test.ch8.hex"
expect_contains "rom manager: without the ROM's text it exits 2" "$out" "exit 2"
out="$(cat "$rmx/short.out")"
expect_contains "rom manager: a ROM that is not 418 bytes FAILs before anything runs" "$out" "FAIL: the test ROM made from $rmx/short.hex is '2' bytes, want 418"
# `clean` removes every fixture, the remote and the planted entry (and the player's choice when a profile is signed in).
rmclean() { # <name>: a state with the fixture installed, its remote, a choice and an entry; FAKE_BUG=nobody: no profile signed in
    local rd="$rmx/$1"
    rm -rf "$rd"; mkdir -p "$rd/run" "$rd/proc" "$rd/home" "$rd/coll"
    printf '{"n": 0, "clock": 1000, "inst": {}, "journal": [], "installed": ["%s"], "remote": true, "choice": "%s", "plays": 0, "game": false}' "$rm_c8" "$rm_c8" > "$rd/state.json"
    echo x > "$rd/coll/test.ch8"
    FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_COLL="$rd/coll" PLAT_WORK="$rd/work" PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" \
        PLAT_ROMS_CHECK="$rmx/roms-check.sh" PATH="$rtroot/bin:$rmx/bin:$shims:$PATH" bash "$here/vm-rom-manager-check.sh" clean > "$rd.out" 2>&1
}
rmclean clean
expect_contains "rom manager: clean says what it removed" "$(cat "$rmx/clean.out")" "removed the ROM Manager check's fixtures"
grep -q '"installed": \[\]' "$rmx/clean/state.json" && grep -q '"remote": false' "$rmx/clean/state.json" && grep -q '"choice": ""' "$rmx/clean/state.json" && [ ! -e "$rmx/clean/coll" ] \
    && pass "rom manager: clean removes the fixture, the remote, the choice and the planted entry" \
    || fail "rom manager: clean left something: $(head -c 300 "$rmx/clean/state.json")"
FAKE_BUG=nobody rmclean clean-nobody
grep -q '"installed": \[\]' "$rmx/clean-nobody/state.json" && grep -q '"remote": false' "$rmx/clean-nobody/state.json" && [ ! -e "$rmx/clean-nobody/coll" ] \
    && pass "rom manager: clean with nobody signed in still removes the fixture, the remote and the planted entry" \
    || fail "rom manager: clean (nobody signed in) left something: $(head -c 300 "$rmx/clean-nobody/state.json")"

#@@ section kit uses door-fake
# RUY-1785: vm-kit-check.sh (ADR-015 A2.3, A3.3, A4): the kit's app host in the real RomManager on an image. One fake console
# over busctl (Session1's Launch, ListRunning and Stop; Profiles1's CreateProfile, DeleteProfile and ListProfiles), systemctl,
# journalctl, date, stat, getfacl, find, readlink, runuser, pw-dump and vm-input-probe.py (a bash stand-in for its `pad` and
# `mkdev pad`). The app is played by the fake at each `sleep` the check makes (`tick`): it logs that it read ui.json and each
# theme it sees, holds the one ruya-input/pad1 node of the fake sysfs open, none (with one log line) when there are two, and
# plays a cue (a stream of ruya-pulse@ruya-p1's client in pw-dump, binary rom-manager like its process's exe) when the pad taps the
# button ui.json's pad1Confirm names; the shell opens the Hub over the game when the seated pad goes while the app still runs
# (RUY-1828). The shell asks "Who's playing?" for the new pad at once (Ruya Input's journal: "navigator <id>"), the pad's
# Back (tap east) closes it ("navigator cleared"), and a pad seated while the prompt is still open gets no pad1: the prompt
# covers the app (RUY-1936); a late prompt after an earlier run's prompt pair for the same pad id (late_prompt) is waited for.
# FAKE_BUG breaks one fact (each assertion has its mutation).
echo "== vm-kit-check.sh: the kit's app host in the real RomManager (RUY-1785) =="
kx="$tmp/kit"; mkdir -p "$kx/bin"
door_fake_lib "$kx"
cat > "$kx/fake.py" <<'PYEOF'
import glob, json, os, time
from doorfake import *   # tool, args, bugs, run, proc, home, st, load, save, log, scope, make_instance, drop_instance, ...
MANAGER, UID, USER = "org.ruyaos.RomManager", 1001, "ruya-p1"
UI, SYS, KX = os.environ["FAKE_UI"], os.environ["FAKE_SYS"], os.environ["FAKE_KX"]
load({"n": 0, "clock": 1000, "inst": {}, "journal": [], "b": "", "ino": {}, "app": {}})
def unit(app):
    return "ruya-app-ruya-p1-%s.service" % app
def app():
    return next((i for i in st["inst"].values() if i["app"] == MANAGER), None)
def mark_app():
    """KX/app-running while the shell has the app's window: the probe's pad reads it when it goes (the shell opens the Hub over
    a game then). The shell takes the window away some time after Session1 dropped the instance: here at the first read of its
    journal after that (shell_journal), never by itself."""
    if app() is not None:
        open(KX + "/app-running", "w").close()
def shell_journal():
    if st.get("window") and app() is None and "no_app_gone" not in bugs:
        if os.path.exists(KX + "/app-running"):
            os.remove(KX + "/app-running")
        st["window"], st["gone"] = False, True
    if st.get("window") or st.get("gone"):
        print("ruya-compositor: app org.ruyaos.RomManager ROM Manager uid 1001 pid 4400 profile p1")
    if st.get("gone"):
        print("ruya-compositor: app gone app:org.ruyaos.RomManager title ROM Manager pid 4400 others 0")
    if os.path.exists(KX + "/hub-opened"):
        print("ruya-shell: player 1's controller is gone: the Hub opens over the game")
    save()
def ui_doc():
    try:
        return json.load(open(os.path.join(UI, USER, "ui.json"), encoding="utf-8"))
    except (OSError, ValueError):
        return {}
def applog(line):
    st["journal"].append([st["clock"], line])
def pad1_nodes():
    out = []
    for d in sorted(glob.glob(SYS + "/input*")):
        try:
            phys = open(d + "/phys").read().strip()
        except OSError:
            continue
        if phys == "ruya-input/pad1":
            out += ["/dev/input/" + os.path.basename(e) for e in sorted(glob.glob(d + "/event*"))]
    return out
def tick():
    """The running app: what it logs and which nodes it holds open since the last tick."""
    i = app()
    if i is None:
        return
    a = st["app"]
    if not a.get("read") and "no_read_log" not in bugs:
        applog("ruya-apphost: %s: read" % open(KX + "/ui-path.txt").read().strip())
        a["read"] = True
    theme = ui_doc().get("theme", "")
    if theme != a.get("theme"):
        a["theme"] = theme
        if "no_theme_log" not in bugs and not ("stale_after_refresh" in bugs and st["b"]):
            applog("ruya-apphost: theme %s" % theme)
    for bug, line in (("other_thread", "QSocketNotifier: Socket notifiers cannot be enabled or disabled from another thread"),
                      ("bad_socket", "QSocketNotifier: Invalid socket 27 and type 'Read', disabling...")):
        if bug in bugs and not a.get(bug):
            applog(line)
            a[bug] = True
    nodes = pad1_nodes()
    fd = "%s/%s/fd" % (proc, i["apid"])
    os.makedirs(fd, exist_ok=True)
    for f in os.listdir(fd):
        os.remove(fd + "/" + f)
    open(fd + "/1", "w").write("/dev/null")
    if len(nodes) == 1:
        a["two"] = False
        if "no_pad_read" not in bugs and not ("no_reread" in bugs and a.get("was_two")):
            open(fd + "/7", "w").write(nodes[0])
    elif len(nodes) > 1:
        a["was_two"] = True
        if "reads_two" in bugs:
            open(fd + "/7", "w").write(nodes[0])
        if not a.get("two"):
            a["two"] = True
            for _ in range(0 if "no_two_log" in bugs else 2 if "two_log_twice" in bugs else 1):
                applog("ruya-apphost: two ruya-input/pad1 nodes; reading none")
if tool == "journalctl" and "ruya-inputd.service" in args:
    # Ruya Input's own journal: the lines the probe's pad and the fake shell's "Who's playing?" wrote (RUY-1936). They are
    # written unstamped; each gets the clock of the first read that sees it, and --since @<t> leaves out the lines before t
    # (an earlier run's prompt pair for the same pad id, seeded in the state).
    try:
        lines = open(KX + "/inputd.log").read().splitlines()
    except OSError:
        lines = []
    journal = st.setdefault("inputd", [])
    for line in lines[st.get("inputd_n", 0):]:
        journal.append([st["clock"], line])
    st["inputd_n"] = len(lines)
    save()
    since = int(args[args.index("--since") + 1].lstrip("@")) if "--since" in args else 0
    for t, line in journal:
        if t >= since:
            print(line)
    sys.exit(0)
if tool == "journalctl" and any(a.startswith("_PID=") for a in args):
    # the shell's own journal: its window lines and the Hub's, once the pad went with the app's window there
    shell_journal()
    sys.exit(0)
common_tool()
if tool == "tick":
    tick()
    save()
    sys.exit(0)
if tool == "stat":
    # stat -c <format> <folder of FAKE_UI>: ruya-shell's, 0750; the inode the fake keeps per folder.
    name = os.path.basename(args[-1].rstrip("/"))
    if args[1] == "%i":
        print(st["ino"].get(name, 1))
    else:
        print("ruya-shell %s" % ("755" if "mode" in bugs else "750"))
    sys.exit(0)
if tool == "getfacl" and "/dev/input/event" in args[-1]:   # (a Windows host turns the leading / into the Git folder)
    # A pad1 node: ruya-input's, and the entry of the signed-in profile (the real pad1's rule, and the stand-in's).
    node = os.path.basename(args[-1])
    lines = ["user::rw-", "user:ruya-p1:rw-", "group::---", "mask::rw-", "other::---"]
    if ("no_real_acl" in bugs and node == "event50") or ("standin_acl" in bugs and node == "event51"):
        lines.remove("user:ruya-p1:rw-")
    print("\n".join(lines))
    sys.exit(0)
if tool == "ls":
    # ls -lZ <node>: owner, group, mode with the ACL mark and the context of a pad1 node.
    node = args[-1]
    owner = "root" if "standin_owner" in bugs and node.endswith("event51") else "ruya-input"
    print("crw-rw----+ 1 %s input system_u:object_r:event_device_t:s0 13, 66 Dec 16 10:00 %s" % (owner, node))
    sys.exit(0)
if tool == "getfacl":
    name = os.path.basename(args[-1].rstrip("/"))
    lines = ["user::rwx", "user:%s:r-x" % name, "group::---", "mask::r-x", "other::---",
             "default:user::rwx", "default:user:%s:r-x" % name, "default:group::---", "default:mask::r-x", "default:other::---"]
    if "no_acl" in bugs:
        lines.remove("user:%s:r-x" % name)
    if "no_default_acl" in bugs:
        lines.remove("default:user:%s:r-x" % name)
    print("\n".join(lines))
    sys.exit(0)
if tool == "pwdump":
    # Like pw-dump --monitor: the graph at once (the console's own stream: ruya-shell's client, not a pulse server's; another
    # app's stream on the same pulse server, ruya-pulse@ruya-p1, pid 5151), then, once the pad tapped, what the tap added: when
    # it was the Accept, the app's cue, a stream of the pulse server's client too (its pipewire.sec.pid is the server's, never
    # the app's), whose binary is the app's exe. The app's stream is there before the tap, as its player opens it at the app's
    # start: suspended, or (late_cue) still running for an earlier cue for a moment; the Accept makes it run, and it is
    # suspended again after. never_runs: the Accept does not reach the server; ran_before: only the earlier cue ran.
    # It ends after that (the real one goes on until it is ended), or after 60 s without a tap.
    doc = ui_doc()
    objs = [{"id": 30, "type": "PipeWire:Interface:Client", "info": {"props": {"pipewire.sec.pid": 4242}}},
            {"id": 31, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "client.id": 30, "application.process.binary": "ruya-shell"}}},
            {"id": 32, "type": "PipeWire:Interface:Client", "info": {"props": {"pipewire.sec.pid": 5151}}},
            {"id": 33, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "client.id": 32, "application.process.binary": "other-app"}}}]
    i = app()
    cue = []
    if i and "no_stream" not in bugs:
        pulse = int(i["apid"]) if "other_pulse" in bugs else 5151
        binary = "other-app" if "other_binary" in bugs else "rom-manager"
        cue = [{"id": 40, "type": "PipeWire:Interface:Client", "info": {"props": {"pipewire.sec.pid": pulse}}},
               {"id": 41, "type": "PipeWire:Interface:Node", "info": {"state": "suspended", "props": {"media.class": "Stream/Output/Audio", "client.id": 40, "application.process.binary": binary}}}]
    def turn(state):
        if cue:
            cue[1]["info"]["state"] = state
            print(json.dumps(cue[1:]), flush=True)
    if cue and bugs & {"ran_before", "late_cue", "never_rests"}:
        cue[1]["info"]["state"] = "running"
    print(json.dumps(objs + cue), flush=True)
    if bugs & {"ran_before", "late_cue"}:
        time.sleep(0.5)
        turn("suspended")
    end = time.monotonic() + 60
    while not os.path.exists(KX + "/tapped") and time.monotonic() < end:
        time.sleep(0.05)
    try:
        tapped = open(KX + "/tapped").read().strip()
    except OSError:
        tapped = ""
    if tapped == (doc.get("pad1Confirm") or "south") and doc.get("uiSoundGain", 1) > 0 and not bugs & {"never_runs", "ran_before"}:
        turn("running")
        turn("suspended")
    sys.exit(0)
if tool == "systemctl":
    if "stop" in args:
        for i in list(st["inst"].values()):
            if scope(i) in args or "ruya-app-*.service" in args:
                drop_instance(i, UID)
        mark_app()
    elif "show" in args:
        # MainPID of ruya-pulse@ruya-p1 (the app's sound server), or of the compositor
        print("0" if "no_pulse" in bugs else "5151") if any("ruya-pulse@" in a for a in args) else print("4321")
    elif "list-units" in args:
        list_units()
    save()
    sys.exit(0)
if tool != "busctl":
    sys.exit(0)
if args[1] == "get-property":
    print('s "p1"')
    sys.exit(0)
method, rest = args[5], args[6:]
if method == "Launch":
    iid, cpid, apid = new_ids()
    i = {"app": rest[1], "iid": iid, "cpid": cpid, "apid": apid, "unit": unit(rest[1])}
    launch_instance(i, UID, "[Application]\nname=%s\n\n[Instance]\ninstance-id=%s\n" % (rest[1], iid), ["QT_QPA_PLATFORM=wayland"])
    os.makedirs("%s/%s" % (proc, apid), exist_ok=True)
    open("%s/%s/cgroup" % (proc, apid), "w").write("0::/user.slice/user-1001.slice/user@1001.service/app.slice/%s\n" % scope(i))
    if "no_exe" not in bugs:
        open("%s/%s/exe" % (proc, apid), "w").write("/app/bin/rom-manager")
    st["app"] = {}
    st["window"], st["gone"] = True, False
    mark_app()
    save()
    print('ss "ok" "%s"' % i["unit"])
elif method == "ListRunning":
    items = ['"instance" s "%s" "app_id" s "%s" "item" s "flatpak:%s"' % (i["unit"], i["app"], i["app"]) for i in st["inst"].values()]
    # app_left: an app that never goes; app_stopping: another profile's app a few reads from its end (vm-platform-check.sh manage
    # stops its app and deletes the profile: the entry may stay a moment, RUY-1853)
    st["lr"] = st.get("lr", 0) + 1
    if "app_left" in bugs or ("app_stopping" in bugs and st["lr"] <= 3):
        items.append('"instance" s "ruya-app-ruya-p3-x.service" "app_id" s "x" "item" s "flatpak:x"')
    save()
    print("aa{sv} %d %s" % (len(items), " ".join("3 " + x for x in items)) if items else "aa{sv} 0")
elif method == "Stop":
    for i in list(st["inst"].values()):
        if i["unit"] == rest[1]:
            drop_instance(i, UID)
    mark_app()
    save()
    print('s "ok"')
elif method == "CreateProfile":
    st["b"] = "p2"
    if "no_refresh" not in bugs:
        os.makedirs(os.path.join(UI, "ruya-p2"), exist_ok=True)
    if "recreate" in bugs:
        st["ino"]["ruya-p1"] = 2
    save()
    print('ssuu "ok" "p2" 1002 1002')
elif method == "DeleteProfile":
    if "delete_fails" in bugs:
        print('suu "not-allowed" 0 0')
    else:
        st["b"] = ""
        d = os.path.join(UI, "ruya-p2")
        if os.path.isdir(d):
            os.rmdir(d)
        save()
        print('suu "ok" 0 0')
elif method == "ListProfiles":
    print('a(ssssb) 2 "p1" "Admin" "#ffffff" "admin" true' + (' "p2" "Check Kit" "#ffffff" "standard" false' if st["b"] else ""))
else:
    print('s "ok"')
PYEOF
for t in systemctl journalctl busctl date getfacl; do
    printf '#!/bin/sh\nexec "%s" "%s" %s "$@"\n' "$realpy" "$kx/fake.py" "$t" > "$kx/bin/$t"; chmod +x "$kx/bin/$t"
done
# sleep: the app runs a tick, then the check waits a tenth of a second (its waits are counted in calls, the fakes answer at once).
printf '#!/bin/sh\n"%s" "%s" tick\nexec "%s" 0.1\n' "$realpy" "$kx/fake.py" "$real_sleep" > "$kx/bin/sleep"
# stat and readlink of the fake folders and file descriptors; anything else is the real tool.
printf '#!/bin/sh\ncase "$*" in *"$FAKE_UI"*) exec "%s" "%s" stat "$@" ;; esac\nexec /usr/bin/stat "$@"\n' "$realpy" "$kx/fake.py" > "$kx/bin/stat"
printf '#!/bin/sh\ncase "$1" in "$FAKE_PROC"/*) cat "$1"; exit 0 ;; esac\nexec /usr/bin/readlink "$@"\n' > "$kx/bin/readlink"
printf '#!/bin/sh\ncase "$*" in "-lZ /dev/input/"*) exec "%s" "%s" ls "$@" ;; esac\nexec /usr/bin/ls "$@"\n' "$realpy" "$kx/fake.py" > "$kx/bin/ls"
printf '#!/bin/sh\ncase ",${FAKE_BUG:-}," in *,socket,*) case "$*" in *"-type s"*) echo "$1/ruya-p1/bus"; exit 0 ;; esac ;; esac\nexec /usr/bin/find "$@"\n' > "$kx/bin/find"
printf '#!/bin/sh\nprintf "%%s:x:1001:1001:RuyaOS profile:%%s:/usr/sbin/nologin\\n" "$2" "$FAKE_HOME"\n' > "$kx/bin/getent"
printf '#!/bin/sh\ncase "$2" in ruya-p1) echo 1001 ;; ruya-p2) echo 1002 ;; ruya-shell) echo 1000 ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$kx/bin/id"
printf '#!/bin/sh\nexec "%s" "%s" pwdump\n' "$realpy" "$kx/fake.py" > "$kx/bin/pw-dump"
# python3: the probe is the bash stand-in below; everything else is python.
printf '#!/bin/sh\ncase "$1" in *vm-input-probe.py) shift; exec bash "%s" "$@" ;; esac\nexec "%s" "$@"\n' "$kx/probe.sh" "$realpy" > "$kx/bin/python3"
# runuser -u <user> -- <command>: B (ruya-p2) is refused A's folder; anything else runs as it is.
cat > "$kx/bin/runuser" <<'SHIMEOF'
#!/bin/sh
u=""
while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do [ "$1" = -u ] && u="$2"; shift; done
shift
if [ "$u" = ruya-p2 ]; then
    case "$*" in
    *"$FAKE_UI/ruya-p1"*)
        case "$1,${FAKE_BUG:-}" in ls,b_lists|cat,b_reads) ;; *) echo "$1: Permission denied" >&2; exit 1 ;; esac ;;
    esac
fi
exec "$@"
SHIMEOF
# The probe: `pad <s> [--join <p>] --commands <file>` holds a pad; the fake shell asks "Who's playing?" for it at once (Ruya
# Input's journal names it the navigator), its Back (tap east) answers Not now (navigator cleared), and `join <p>` (or --join)
# seats it: the profile's virtual pad1 is in the fake sysfs while the pad is seated and no prompt is open over the app
# (RUY-1936). late_prompt: the shell asks only 1 s after the pad came, or at once when a join comes first (it has not seen
# the seat yet: the race of 0.0.124), and that prompt covers the app (its pad1 goes). It taps on request; `mkdev pad` makes
# a second ruya-input/pad1 node as the profile's user. Each removes its node when ended.
cat > "$kx/probe.sh" <<SHIMEOF
#!/bin/bash
rs="$real_sleep"
SHIMEOF
cat >> "$kx/probe.sh" <<'SHIMEOF'
bug() { case ",${FAKE_BUG:-}," in *,"$1",*) return 0 ;; esac; return 1; }
# The shell opens the Hub over a game when player 1's pad goes while the app runs (player1Held in the shell, RUY-1828).
lost() { if [ -e "$FAKE_KX/app-running" ] || bug hub_opens; then touch "$FAKE_KX/hub-opened"; fi; }
node() { mkdir -p "$FAKE_SYS/$1/$2"; echo ruya-input/pad1 > "$FAKE_SYS/$1/phys"; }
case "$1" in
pad)
    cmds=""; joinp=""
    while [ "$#" -gt 0 ]; do [ "$1" = --commands ] && cmds="$2"; [ "$1" = --join ] && joinp="$2"; shift; done
    id=usb-1234-5678-0123456789ab
    echo "pad ready /dev/input/event40"
    echo "pad id $id"
    log() { echo "ruya-inputd: $1" >> "$FAKE_KX/inputd.log"; }
    ask() { log "navigator $id"; touch "$FAKE_KX/prompt-open"; asked=1; }
    asked=0; seated=0; ticks=0
    bug no_prompt || bug late_prompt || ask
    # A seated pad has its pad1 only while no prompt is open: the prompt covers the app (route overlay), so no pad1.
    sync() { if [ "$seated" = 1 ] && [ ! -e "$FAKE_KX/prompt-open" ]; then [ -e "$FAKE_SYS/input50" ] || node input50 event50; else rm -rf "$FAKE_SYS/input50"; fi; }
    join() {
        if bug no_seat; then echo "joined not-allowed 0"; return; fi
        bug late_prompt && [ "$asked" = 0 ] && ask
        seated=1; sync
        echo "joined ok 1"
    }
    trap 'lost; rm -rf "$FAKE_SYS/input50"; exit 0' TERM
    [ -z "$joinp" ] || join
    done=0
    while :; do
        ticks=$((ticks + 1))
        if bug late_prompt && [ "$asked" = 0 ] && [ "$ticks" -gt 10 ]; then ask; sync; fi
        n=0
        while IFS= read -r line; do
            n=$((n + 1)); [ "$n" -gt "$done" ] || continue
            set -- $line
            if [ "$1" = tap ] && [ "$2" = east ] && [ -e "$FAKE_KX/prompt-open" ]; then
                bug prompt_stays || { rm "$FAKE_KX/prompt-open"; log 'navigator cleared (SetNavigator "")'; sync; }
                echo "tapped $2"
            elif [ "$1" = tap ]; then echo "$2" > "$FAKE_KX/tapped.new"; mv "$FAKE_KX/tapped.new" "$FAKE_KX/tapped"; echo "tapped $2"
            elif [ "$1" = join ]; then join
            elif [ "$1" = quit ] && ! bug quit_ignored; then lost; rm -rf "$FAKE_SYS/input50"; echo quit; touch "$FAKE_KX/quit"; exit 0
            else echo "unknown command '$line'"; fi
        done < "$cmds"
        done=$n
        "$rs" 0.1
    done ;;
mkdev)
    if bug standin_refused; then echo "refused EACCES"; exit 0; fi
    # Like cmd_mkdev: the device is held until stdin closes (end of file) or the time runs out; a job started with stdin /dev/null
    # has none (0.0.123), so the check must hand it a stdin it holds open.
    trap 'rm -rf "$FAKE_SYS/input51"; exit 0' TERM
    node input51 event51
    echo "made input51 /dev/input/event51"
    while :; do
        read -r -t 0.1 -n 1 _ && continue
        [ "$?" -gt 128 ] || { rm -rf "$FAKE_SYS/input51"; exit 0; }
    done ;;
esac
SHIMEOF
chmod +x "$kx/bin/"* "$kx/probe.sh"
kitrun() { # <run folder> [<mode>], FAKE_BUG in the environment: one run of the check with a state of its own (runs go in parallel)
    local rd="$1"
    rm -rf "$rd"; mkdir -p "$rd/run" "$rd/proc" "$rd/home" "$rd/ui/ruya-p1" "$rd/sys" "$rd/kx"
    case ",${FAKE_BUG:-}," in *,no_folder,*) rmdir "$rd/ui/ruya-p1" ;; esac
    # late_prompt: Ruya Input's journal of this boot already holds an earlier run's prompt pair for the same pad id (RUY-1936).
    case ",${FAKE_BUG:-}," in *,late_prompt,*) printf '%s' '{"n": 0, "clock": 1000, "inst": {}, "journal": [], "b": "", "ino": {}, "app": {}, "inputd_n": 0, "inputd": [[900, "ruya-inputd: navigator usb-1234-5678-0123456789ab"], [901, "ruya-inputd: navigator cleared (SetNavigator \"\")"]]}' > "$rd/state.json" ;; esac
    gain=0.5; case ",${FAKE_BUG:-}," in *,gain0,*) gain=0 ;; esac
    [ ! -d "$rd/ui/ruya-p1" ] || printf '{"version":1,"theme":"dreamglass","tier":"high","pad1Confirm":"east","soundTheme":"dreamglass","uiSoundGain":%s}' "$gain" > "$rd/ui/ruya-p1/ui.json"
    [ ! -f "$rd/ui/ruya-p1/ui.json" ] || cp "$rd/ui/ruya-p1/ui.json" "$rd/ui.json.first"
    echo "$rd/ui/ruya-p1/ui.json" > "$rd/kx/ui-path.txt"
    case ",${FAKE_BUG:-}," in *,leftover,*) dead_instance "$rd/run/1001" org.ruyaos.RomManager ;; esac
    FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_UI="$rd/ui" FAKE_SYS="$rd/sys" FAKE_KX="$rd/kx" \
        PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" KIT_UI_DIR="$rd/ui" KIT_SYS_INPUT="$rd/sys" KIT_WORK="$rd/work" \
        PATH="$kx/bin:$shims:$PATH" timeout -k 10 "${KIT_RUN_LIMIT:-300}" bash "$here/vm-kit-check.sh" "${2:-check}" > "$rd.out" 2>&1
    echo "exit $?" >> "$rd.out"
}
kit_bugs="no_prompt prompt_stays app_left no_folder mode no_acl no_default_acl socket no_read_log no_theme_log no_refresh recreate b_lists b_reads stale_after_refresh no_seat no_pad_read standin_refused reads_two no_two_log two_log_twice no_reread no_stream other_pulse other_binary never_runs ran_before never_rests other_thread bad_socket no_pulse no_exe no_real_acl standin_acl standin_owner hub_opens no_app_gone gain0 delete_fails"
kitrun "$kx/good" &
for m in ui pad sound; do kitrun "$kx/mode-$m" "$m" & done
# The runs that must pass wait as long as the check itself does (a loaded host); a bug variant ends on these deadlines.
# vmt-wait: RUY-1975 kit: the door-fake bug variants still end on these deadlines, not on a sentinel (ADR-058 part c)
for b in $kit_bugs; do FAKE_BUG="$b" PLAT_MG_WAIT=3 KIT_WAIT=20 kitrun "$kx/bug-$b" & done
for v in quit_ignored leftover late_cue; do FAKE_BUG="$v" kitrun "$kx/bug-$v" & done
FAKE_BUG=app_stopping kitrun "$kx/stopping" &
FAKE_BUG=late_prompt kitrun "$kx/stale" &
KIT_RUN_LIMIT=1 kitrun "$kx/limit" &
wait
# RUY-1992: a run that hangs ends at its limit and is named here (the one with a 1 s limit proves that it ends).
for f in "$kx"/*.out; do
    case "$f,$(tail -n 1 "$f")" in
        "$kx/limit.out,exit 124"|"$kx/limit.out,exit 137") pass "kit: a run past its limit is ended" ;;
        "$kx/limit.out,"*) fail "kit: the run with a 1 s limit ended with '$(tail -n 1 "$f")', not at its limit" ;;
        *,"exit 124"|*,"exit 137") fail "kit: the run $(basename "$f" .out) hung: killed after ${KIT_RUN_LIMIT:-300} s; its last lines: $(tail -n 4 "$f" | tr '\n' ' ')" ;;
    esac
done
out="$(cat "$kx/good.out")"
for want in "PASS: profile p1 is signed in" "PASS: no app runs (ListRunning is empty)" "PASS: $kx/good/ui/ruya-p1 is ruya-shell's, 0750" \
    "PASS: its access ACL lets ruya-p1 in (user:ruya-p1:r-x)" "PASS: its default ACL hands ruya-p1 the files" "PASS: ruya-p1 reads $kx/good/ui/ruya-p1/ui.json, version 1" \
    "PASS: $kx/good/ui holds no socket" "PASS: the shell asks Who's playing? for the new pad usb-1234-5678-0123456789ab (it made it the navigator)" \
    "PASS: Not now on the pad (Back) closed the prompt (navigator cleared)" "PASS: the uinput pad is seated as p1's player 1" "PASS: Launch org.ruyaos.RomManager through Session1: ruya-app-ruya-p1-org.ruyaos.RomManager.service" \
    "PASS: the app read $kx/good/ui/ruya-p1/ui.json (its log)" "PASS: $kx/good/ui holds no socket with the app running" \
    "PASS: a theme change reached the running app (its log: theme vm-kit-check-1)" "PASS: CreateProfile made profile B, p2" \
    "PASS: the shell made B's folder $kx/good/ui/ruya-p2" "PASS: A's folder is the same one after the refresh" "PASS: B (ruya-p2) cannot list A's folder" \
    "PASS: B (ruya-p2) cannot read A's ui.json" "PASS: after the refresh a theme change still reaches the running app (theme vm-kit-check-2)" \
    "PASS: the pad appears: one ruya-input/pad1 node (/dev/input/event50), and the app reads it" "PASS: ruya-p1 made a second ruya-input/pad1 node (/dev/input/event51)" \
    "PASS: two ruya-input/pad1 nodes: the app holds none open" "PASS: the app logged 'two ruya-input/pad1 nodes; reading none' once" \
    "PASS: the stand-in gone, the app reads the one ruya-input/pad1 again" "PASS: Accept (east, ui.json's pad1Confirm) tapped on the pad" \
    "PASS: the real pad1 node has the access ACL user:ruya-p1:rw-" \
    "PASS: the stand-in /dev/input/event51 has the same owner, group, mode, context and ACL as the real pad1 /dev/input/event50" \
    "stream_binary=41 rom-manager" "stream_state=41 suspended ran=yes" "PASS: the app's log has no object used from another thread" "PASS: an output stream of ruya-pulse@ruya-p1 (pid 5151, the client's pipewire.sec.pid) whose application.process.binary is rom-manager played" \
    "PASS: the shell is at Home with no Hub: it opened none over the app since the check began" "PASS: profile B (p2) is deleted" \
    "ALL CHECKS PASSED" "exit 0"; do
    expect_contains "kit: $want" "$out" "$want"
done
expect_lacks "kit: no FAIL when all is well" "$out" "FAIL"
expect_contains "kit: another app's stream of the same pulse server is listed and not taken for the app's" "$out" "stream_binary=33 other-app"
expect_lacks "kit: the console's own stream (another client than the pulse server's) is not listed" "$out" "stream_binary=31"
expect_contains "kit: both pad1 nodes are shown with their ACL (getfacl)" "$out" "stand-in /dev/input/event51: crw-rw----+ ruya-input input system_u:object_r:event_device_t:s0"
cmp -s "$kx/good/ui/ruya-p1/ui.json" "$kx/good/ui.json.first" && pass "kit: A's ui.json is put back at the end" || fail "kit: A's ui.json is not the one the check found: $(cat "$kx/good/ui/ruya-p1/ui.json")"
grep -q '"inst": {}' "$kx/good/state.json" && grep -q '"b": ""' "$kx/good/state.json" && [ ! -e "$kx/good/ui/ruya-p2" ] && [ -z "$(ls "$kx/good/sys")" ] \
    && pass "kit: the app is stopped, profile B and its folder are gone, the pads' nodes are gone" || fail "kit: something the check made is left: $(head -c 300 "$kx/good/state.json"); sys: $(ls "$kx/good/sys" | tr '\n' ' ')"
[ -e "$kx/good/kx/quit" ] && pass "kit: the seated pad is ended through its commands (quit), not killed" || fail "kit: the seated pad got no quit"
# An earlier run's prompt pair for the same pad id (the id is stable per install) is not taken for this run's: the check
# waits for this run's late prompt and answers it before it seats the pad (RUY-1936).
out="$(cat "$kx/stale.out")"
expect_contains "kit: an earlier run's prompt lines are not this run's: the late prompt is answered" "$out" "PASS: Not now on the pad (Back) closed the prompt (navigator cleared)"
expect_contains "kit: ... the pad is read after the late prompt" "$out" "PASS: the pad appears: one ruya-input/pad1 node (/dev/input/event50), and the app reads it"
expect_contains "kit: ... and the run passes" "$out" "ALL CHECKS PASSED"
expect_lacks "kit: ... without a FAIL" "$out" "FAIL"
# leftover (no bug): a dead instance folder of the manager from an earlier run, and this Launch's folder written only after it
# answered (RUY-1722): the check's mg_instance skips the dead one and finds this run's.
out="$(cat "$kx/bug-leftover.out")"
expect_contains "kit: leftover: the launched instance is found past the dead folder" "$out" "PASS: its scope is app-flatpak-org.ruyaos.RomManager-"
expect_contains "kit: leftover ends passed" "$out" "ALL CHECKS PASSED"
expect_lacks "kit: leftover: no FAIL" "$out" "FAIL"
[ -e "$kx/bug-leftover/run/1001/.flatpak/1/info" ] && [ ! -e "$kx/bug-leftover/run/.later" ] \
    && pass "kit: leftover: the dead folder stayed and the held-back folder was written" || fail "kit: leftover: the dead folder went or a folder was never written"
# late_cue (no bug): an earlier cue still sounds when the monitor starts; the tap waits for its end.
out="$(cat "$kx/bug-late_cue.out")"
expect_contains "kit: a cue that sounds before the tap is waited out, the tap's own is found" "$out" "whose application.process.binary is rom-manager played"
expect_contains "kit: ... and the run passes" "$out" "ALL CHECKS PASSED"
expect_lacks "kit: ... without a FAIL" "$out" "FAIL"
# A pad that does not take the quit is killed: nothing is left either.
[ -z "$(ls "$kx/bug-quit_ignored/sys")" ] && expect_contains "kit: a pad that ignores quit is killed, the check still passes" "$(cat "$kx/bug-quit_ignored.out")" "ALL CHECKS PASSED" \
    || fail "kit: a pad that ignores quit is left: $(ls "$kx/bug-quit_ignored/sys" | tr '\n' ' ')"
out="$(cat "$kx/mode-ui.out")"
expect_contains "kit: ui mode passes" "$out" "ALL CHECKS PASSED"
expect_lacks "kit: ui mode seats no pad" "$out" "uinput pad is seated"
out="$(cat "$kx/mode-pad.out")"
expect_contains "kit: pad mode passes" "$out" "ALL CHECKS PASSED"
expect_contains "kit: pad mode reads the pad" "$out" "PASS: the pad appears"
expect_lacks "kit: pad mode makes no profile B" "$out" "CreateProfile"
out="$(cat "$kx/mode-sound.out")"
expect_contains "kit: sound mode passes" "$out" "ALL CHECKS PASSED"
expect_contains "kit: sound mode taps ui.json's pad1Confirm" "$out" "PASS: Accept (east, ui.json's pad1Confirm) tapped on the pad"
# Another profile's app still "stopping" when the check starts (the queue's earlier manage check) is waited for, not failed.
out="$(cat "$kx/stopping.out")"
expect_contains "kit: an app that leaves ListRunning within a few reads is waited for" "$out" "PASS: no app runs (ListRunning is empty)"
expect_contains "kit: ... and the run passes" "$out" "ALL CHECKS PASSED"
expect_lacks "kit: ... without a FAIL" "$out" "FAIL"
for case in "app_left:FAIL: an app still runs (of any profile, the list says which), so this is not before p1's first app: aa{sv} 1 3 \"instance\" s \"ruya-app-ruya-p3-x.service\"" \
    "no_folder:FAIL: no $kx/bug-no_folder/ui/ruya-p1 before p1's first app" \
    "mode:FAIL: $kx/bug-mode/ui/ruya-p1 is 'ruya-shell 755', want 'ruya-shell 750'" \
    "no_acl:FAIL: no access ACL entry user:ruya-p1:r-x" "no_default_acl:FAIL: no default ACL entry user:ruya-p1:r-x" \
    "socket:FAIL: sockets in $kx/bug-socket/ui: $kx/bug-socket/ui/ruya-p1/bus" \
    "no_read_log:FAIL: no 'ruya-apphost: $kx/bug-no_read_log/ui/ruya-p1/ui.json: read' in the app's log" \
    "no_theme_log:FAIL: no 'ruya-apphost: theme vm-kit-check-1' in the app's log" \
    "no_refresh:FAIL: no $kx/bug-no_refresh/ui/ruya-p2 20 s after CreateProfile" \
    "recreate:FAIL: A's folder was made again by the refresh (inode 1, now 2)" \
    "b_lists:FAIL: B (ruya-p2) lists A's folder" "b_reads:FAIL: B (ruya-p2) reads A's ui.json" \
    "stale_after_refresh:FAIL: no 'ruya-apphost: theme vm-kit-check-2' in the app's log" \
    "no_prompt:FAIL: no 'navigator usb-1234-5678-0123456789ab' in Ruya Input's journal 20 s after the pad came" \
    "prompt_stays:FAIL: the prompt for usb-1234-5678-0123456789ab is still open 20 s after the pad's Back" \
    "no_seat:FAIL: the stand-in pad was not seated as player 1: pad ready /dev/input/event40 pad id usb-1234-5678-0123456789ab tapped east joined not-allowed 0" "no_pad_read:FAIL: the app does not read the one ruya-input/pad1 in 20 s" \
    "standin_refused:FAIL: no stand-in: refused EACCES" "reads_two:FAIL: two ruya-input/pad1 nodes, but the app still holds '/dev/input/event50" \
    "no_two_log:FAIL: no 'two ruya-input/pad1 nodes; reading none' in the app's log" \
    "two_log_twice:FAIL: the app logged 'two ruya-input/pad1 nodes; reading none' 2 times, want once" \
    "no_reread:FAIL: the stand-in is gone but the app does not read the one ruya-input/pad1" \
    "no_stream:FAIL: no output stream of ruya-pulse@ruya-p1 (pid 5151) with application.process.binary rom-manager in the 20 s after the Accept" \
    "other_pulse:FAIL: no output stream of ruya-pulse@ruya-p1 (pid 5151) with application.process.binary rom-manager in the 20 s after the Accept" \
    "other_binary:FAIL: no output stream of ruya-pulse@ruya-p1 (pid 5151) with application.process.binary rom-manager in the 20 s after the Accept" \
    "never_runs:FAIL: the output stream of ruya-pulse@ruya-p1 (pid 5151) whose application.process.binary is rom-manager was not running in the 20 s after the Accept" \
    "ran_before:FAIL: the output stream of ruya-pulse@ruya-p1 (pid 5151) whose application.process.binary is rom-manager was not running in the 20 s after the Accept" \
    "never_rests:FAIL: a stream of rom-manager still runs 20 s before the Accept" \
    "other_thread:FAIL: the app's log has 1 lines of the fault that hung the shell (RUY-2198): QSocketNotifier: Socket notifiers cannot be enabled or disabled from another thread" \
    "bad_socket:FAIL: the app's log has 1 lines of the fault that hung the shell (RUY-2198): QSocketNotifier: Invalid socket 27" \
    "no_pulse:FAIL: ruya-pulse@ruya-p1 has no MainPID ('0')" "no_exe:FAIL: cannot read the binary of the app's process" \
    "no_real_acl:FAIL: the real pad1 node /dev/input/event50 has no ACL entry user:ruya-p1:rw-" \
    "standin_acl:FAIL: the stand-in /dev/input/event51 differs from the real pad1 /dev/input/event50" \
    "standin_owner:FAIL: the stand-in /dev/input/event51 differs from the real pad1 /dev/input/event50: 'crw-rw----+ root input" \
    "no_app_gone:FAIL: no 'ruya-compositor: app gone' in the shell's journal" \
    "hub_opens:FAIL: the shell opened a Hub (it stays open over Home and fails the checks after this one: reset it with vm-goto.ps1 home): ruya-shell: player 1's controller is gone" \
    "gain0:FAIL: ui.json's uiSoundGain is 0: the UI sounds channel is at 0" \
    "delete_fails:FAIL: DeleteProfile p2: suu \"not-allowed\" 0 0"; do
    out="$(cat "$kx/bug-${case%%:*}.out" 2>&1)"
    expect_contains "kit: ${case%%:*} FAILs" "$out" "${case#*:}"
    expect_contains "kit: ${case%%:*} ends failed" "$out" "SOME CHECKS FAILED"
done
for b in no_prompt prompt_stays; do
    expect_lacks "kit: $b: without a seated pad the pad part is not run" "$(cat "$kx/bug-$b.out")" "--- the app's pad"
    expect_lacks "kit: $b: ... nor the sound part" "$(cat "$kx/bug-$b.out")" "--- AppSfx"
done
# A FAIL in the middle still undoes what the check made: the app, profile B, A's ui.json.
grep -q '"inst": {}' "$kx/bug-no_two_log/state.json" && grep -q '"b": ""' "$kx/bug-no_two_log/state.json" && cmp -s "$kx/bug-no_two_log/ui/ruya-p1/ui.json" "$kx/bug-no_two_log/ui.json.first" \
    && pass "kit: after a FAIL the app is stopped, B deleted and ui.json put back" || fail "kit: a failed run left something: $(head -c 300 "$kx/bug-no_two_log/state.json")"
# `clean`: profile B left by an earlier run is deleted, its ui.json copy put back.
rd="$kx/clean"; rm -rf "$rd"; mkdir -p "$rd/run" "$rd/proc" "$rd/home" "$rd/ui/ruya-p1" "$rd/ui/ruya-p2" "$rd/sys" "$rd/kx" "$rd/work"
printf '{"n": 0, "clock": 1000, "inst": {}, "journal": [], "b": "p2", "ino": {}, "app": {}}' > "$rd/state.json"
echo '{"version":1,"theme":"vm-kit-check-2"}' > "$rd/ui/ruya-p1/ui.json"; echo '{"version":1,"theme":"dreamglass"}' > "$rd/work/ui.json.orig"
out="$(FAKE_STATE="$rd/state.json" FAKE_HOME="$rd/home" FAKE_RUN="$rd/run" FAKE_PROC="$rd/proc" FAKE_UI="$rd/ui" FAKE_SYS="$rd/sys" FAKE_KX="$rd/kx" \
    PLAT_RUN_USER="$rd/run" PLAT_PROC="$rd/proc" KIT_UI_DIR="$rd/ui" KIT_SYS_INPUT="$rd/sys" KIT_WORK="$rd/work" \
    PATH="$kx/bin:$shims:$PATH" bash "$here/vm-kit-check.sh" clean 2>&1)"
expect_contains "kit: clean says what it removed" "$out" "removed the kit check's leftovers"
grep -q '"b": ""' "$rd/state.json" && grep -q dreamglass "$rd/ui/ruya-p1/ui.json" && [ ! -e "$rd/work" ] \
    && pass "kit: clean deletes profile B, puts ui.json back and removes its folder" || fail "kit: clean left something: $(head -c 200 "$rd/state.json"); ui.json: $(cat "$rd/ui/ruya-p1/ui.json")"

#@@ section pw-probe
# RUY-1828: vm_pw_probe.py, the one reader of pw-dump that vm-session-check.sh (the parking of a frozen app's sound) and
# vm-kit-check.sh (the app's cue) share: the streams of one sound server's clients (the client's pipewire.sec.pid is the server's
# pid, never the app's), each with target, parked mark, links and binary; the parked sink and the cards. A `pw-dump --monitor`
# (arrays one after the other, a removed object reported with info null) reads like one dump.
echo "== vm_pw_probe.py: the streams of one pulse server in pw-dump and pw-dump --monitor (RUY-1828) =="
pw="$tmp/pw"; mkdir -p "$pw"
cat > "$pw/dump.json" <<'PWEOF'
[
 {"id": 10, "type": "PipeWire:Interface:Client", "info": {"props": {"pipewire.sec.pid": 5151}}},
 {"id": 11, "type": "PipeWire:Interface:Client", "info": {"props": {"pipewire.sec.pid": 4242}}},
 {"id": 20, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "client.id": 10, "application.process.binary": "ruya-check-tone"}}},
 {"id": 21, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "client.id": 11, "application.process.binary": "ruya-shell"}}},
 {"id": 30, "type": "PipeWire:Interface:Node", "info": {"state": "suspended", "props": {"media.class": "Audio/Sink", "node.name": "alsa_output.card0"}}},
 {"id": 31, "type": "PipeWire:Interface:Node", "info": {"state": "running", "props": {"media.class": "Audio/Sink", "node.name": "ruya-parked"}}},
 {"id": 40, "type": "PipeWire:Interface:Link", "info": {"output-node-id": 20, "input-node-id": 31}},
 {"id": 50, "type": "PipeWire:Interface:Metadata", "props": {"metadata.name": "default"}, "metadata": [
   {"subject": 20, "key": "target.object", "value": "ruya-parked"}, {"subject": 20, "key": "ruya.parked", "value": "1"}]}
]
PWEOF
out="$("$realpy" -I "$here/vm_pw_probe.py" "$pw/dump.json" 5151)"
for want in "streams=20" "stream=20 target=ruya-parked parked=yes links=ruya-parked" "stream_binary=20 ruya-check-tone" "parked_sink=yes" "cards=alsa_output.card0:suspended"; do
    expect_contains "pw probe: $want" "$out" "$want"
done
expect_lacks "pw probe: the console's own client (another pid) is not that server's stream" "$out" "stream=21"
out="$("$realpy" -I "$here/vm_pw_probe.py" "$pw/dump.json" 9999)"
expect_contains "pw probe: another pulse server's pid lists no stream" "$out" "streams="
expect_lacks "pw probe: another pulse server's pid lists no stream line" "$out" "stream_binary"
# The monitor: a full dump, then a chunk with a new stream of the same server, then that stream reported removed.
{ cat "$pw/dump.json"; echo '[{"id": 22, "type": "PipeWire:Interface:Node", "info": {"props": {"media.class": "Stream/Output/Audio", "client.id": 10, "application.process.binary": "cue-player"}}}]'
  echo '[{"id": 22, "info": null}]'; } > "$pw/monitor.json"
out="$("$realpy" -I "$here/vm_pw_probe.py" "$pw/monitor.json" 5151)"
expect_contains "pw probe: a monitor's later chunk adds a stream" "$out" "stream_binary=22 cue-player"
expect_contains "pw probe: a stream reported removed inside the window is still seen" "$out" "streams=20,22"
# A stream that ran and rests again: `ran` remembers it, and only from the given byte on.
from=$(wc -c < "$pw/dump.json")
{ cat "$pw/dump.json"
  for s in running suspended; do echo '[{"id": 20, "type": "PipeWire:Interface:Node", "info": {"state": "'$s'", "props": {"media.class": "Stream/Output/Audio", "client.id": 10, "application.process.binary": "ruya-check-tone"}}}]'; done; } > "$pw/ran.json"
expect_contains "pw probe: a stream that was running and rests again is remembered" "$("$realpy" -I "$here/vm_pw_probe.py" "$pw/ran.json" 5151 "$from")" "stream_state=20 suspended ran=yes"
expect_contains "pw probe: a stream that ran only before the given byte did not run after it" "$("$realpy" -I "$here/vm_pw_probe.py" "$pw/ran.json" 5151 "$(($(wc -c < "$pw/ran.json") - 10))")" "stream_state=20 suspended ran=no"
expect_contains "pw probe: a stream without a state in the dump did not run" "$("$realpy" -I "$here/vm_pw_probe.py" "$pw/dump.json" 5151)" "stream_state=20 ? ran=no"
expect_contains "pw probe: the first dump's streams are still there after later chunks" "$out" "stream_binary=20 ruya-check-tone"
grep -q 'python3 -I "$here/vm_pw_probe.py" "$work/pw-audio.json"' "$here/vm-session-check.sh" && ! grep -q "^probe_py='" "$here/vm-session-check.sh" \
    && grep -q 'python3 -I "$here/vm_pw_probe.py" "$kwork/pw.json"' "$here/vm-kit-check.sh" \
    && pass "pw probe: vm-session-check.sh and vm-kit-check.sh both read the dump through vm_pw_probe.py (one copy)" || fail "pw probe: a check carries its own reader of pw-dump"

#@@ section sounds-qt
# RUY-2200: vm-sounds-check.sh's NOTE when both Qts have the fix that lets QSoundEffect come back (ADR-015's A4.3 amendment).
echo "== vm-sounds-check.sh: the note about QSoundEffect's return (RUY-2200) =="
sq="$tmp/sounds-qt"
sqnote() { # <image's version or -> <runtime's version or ->
    local d v
    rm -rf "$sq"; mkdir -p "$sq/image" "$sq/runtime"
    for d in image runtime; do
        v="$1"; shift
        [ "$v" = - ] || touch "$sq/$d/libQt6Multimedia.so.$v" "$sq/$d/libQt6Multimedia.so.6" "$sq/$d/libQt6MultimediaQuick.so.6.99.0"
    done
    bash -c "$(sed -n '/^qt_multimedia() /p; /^qt_has_fix() /p; /^qsoundeffect_note() {/,/^}/p' "$here/vm-sounds-check.sh"); qsoundeffect_note \"\$@\"" _ "$sq/image" "$sq/runtime"
}
expect_contains "sounds: both 6.12.2: a NOTE names the amendment" "$(sqnote 6.12.2 6.12.2)" "NOTE: the image's Qt 6.12.2 and the app runtime's Qt 6.12.2 both have the fix of QTBUG-151895: ADR-015's A4.3 amendment"
expect_contains "sounds: both newer (compared as versions): a NOTE" "$(sqnote 6.12.10 7.0.0)" "NOTE:"
for pair in "6.11.3 6.11.2" "6.12.2 6.12.1" "6.9.9 6.12.2" "6.12.2 -" "- 6.12.2"; do
    out="$(sqnote $pair)"
    expect_lacks "sounds: $pair: no NOTE" "$out" "NOTE"
    expect_contains "sounds: $pair: both versions are named" "$out" "image $(echo "${pair% *}" | sed 's/^-$/not found/'), app runtime $(echo "${pair#* }" | sed 's/^-$/not found/')"
done
grep -q '^qsoundeffect_note /usr/lib64 /usr/lib/ruyaos/flatpak/runtime/org.fedoraproject.KDE6Platform/x86_64/f44/active/files/lib64$' "$here/vm-sounds-check.sh" \
    && pass "sounds: the check asks for the image's and the shipped runtime's folder" || fail "sounds: vm-sounds-check.sh does not look at both folders"

#@@ section linux-bash
# RUY-1968: what linux-bash.sh counts as an image or disk build (Invoke-LinuxBash's preflight names it, and
# free-space-wsl.sh and ci-shell-linux.sh refuse during one), proved on command lines as /proc shows them: the real builds, and the
# fixtures' own fake podman and a grep that reads build.sh, which are none.
for line in "podman build -t localhost/ruyaos:dev -f image/Containerfile ." "sudo podman build --target first-party-tools ." \
        "/usr/bin/podman build -t x ." "bash scripts/image-chain.sh" "/bin/bash scripts/build.sh" "bash /mnt/d/dev/RuyaOS/scripts/make-disk.sh qcow2" \
        "podman run --rm --privileged quay.io/centos-bootc/bootc-image-builder:latest --type qcow2" \
        "/usr/bin/bootc-image-builder build --type qcow2"; do
    bash "$here/linux-bash.sh" matches "$line" && pass "linux-bash builds: '$line' is a build" || fail "linux-bash builds: '$line' is not counted as a build"
done
for line in "/bin/sh /tmp/tmp.AbCdEf0123/bin/podman build --target first-party-tools -t localhost/ruyaos-cache:first-party-tools ." \
        "grep -q ruya_first_party_repo /mnt/d/dev/RuyaOS/scripts/build.sh" "podman images" "bash scripts/test-vm-checks.sh" \
        "pgrep -fa ^(sudo )?([^ ]*/)?(podman build|podman run .*/bootc-image-builder)" "grep -n bootc-image-builder scripts/make-disk.sh"; do
    bash "$here/linux-bash.sh" matches "$line" && fail "linux-bash builds: '$line' counted as a build" || pass "linux-bash builds: '$line' is not a build"
done
grep -q '^#!/bin/sh$' <<<"$(sed -n '/^cat > "\$fpr\/bin\/podman" <<.FP.$/{n;p;q}' "$here/test-vm-checks.sh")" \
    && pass "linux-bash builds: the fake podman above is a /bin/sh script (the shape the not-a-build case uses)" || fail "linux-bash builds: the fake podman's first line changed; update the not-a-build case"

#@@ section ci-services-linux
# RUY-2192: ci-services-linux.sh with a fake podman and no image build (a fake pgrep), on a small repository of its own:
# what is green, red or "could not run", and that its work folder is gone after each.
cis="$tmp/cis"; mkdir -p "$cis/repo/scripts" "$cis/bin"
cp "$here/ci-services-linux.sh" "$here/linux-bash.sh" "$cis/repo/scripts/"
mkdir -p "$cis/repo/.git/info" && printf 'output/\n' > "$cis/repo/.git/info/exclude"
git -C "$cis/repo" -c init.defaultBranch=main init -q
git -C "$cis/repo" add -A
git -C "$cis/repo" -c user.name=check -c user.email=check@example.org commit -q -m fixture
cat > "$cis/bin/podman" <<'CISEOF'
#!/bin/bash
echo "$*" >> "$CIS/calls"
case "$1" in
    image) exit "${FAKE_NO_IMAGE:-0}" ;;
    rm) exit 0 ;;
esac
case "$*" in
    *"cp -a /root/.cargo"*) echo "rustc 1.2.3 (fake)"; exit "${FAKE_PREP_RC:-0}" ;;
    *"cargo fetch"*) printf '%s\n' "${FAKE_FETCH_OUT:-}"; exit "${FAKE_FETCH_RC:-0}" ;;
    *"cargo test"*) printf '%s\n' "${FAKE_TEST_OUT:-test result: ok. 7 passed; 0 failed; 1 ignored; 0 measured}"
        # Another run of this checkout writes its own log meanwhile.
        [ -z "${FAKE_OTHER_LOG:-}" ] || printf '%s\n' "$FAKE_OTHER_LOG" > "$CIS/repo/output/ci-services-linux.log"
        [ -z "${FAKE_HANG:-}" ] || exec /usr/bin/sleep 120
        exit "${FAKE_TEST_RC:-0}" ;;
esac
exit 99
CISEOF
printf '#!/bin/sh\nexit "${FAKE_BUILD:-1}"\n' > "$cis/bin/pgrep"
chmod +x "$cis/bin/"*
mkdir -p "$cis/work"
export CIS="$cis" RUYA_CI_WORK_ROOT="$cis/work"
marker="$cis/repo/output/last-green-linux-services.txt"
# <name> <exit code> <needle in the output>, the fake's variables from the caller's prefix
cis_case() {
    local out code work
    rm -f "$cis/calls" "$marker"
    out="$(PATH="$cis/bin:$PATH" bash "$cis/repo/scripts/ci-services-linux.sh" 2>&1)"; code=$?
    [ "$code" = "$2" ] && pass "ci-services $1: exit $2" || fail "ci-services $1: exit $code, wanted $2: $out"
    expect_contains "ci-services $1: says it" "$out" "$3"
    [ "$(wc -l <<<"$out")" -le 15 ] || fail "ci-services $1: a summary of more than 15 lines: $out"
    if [ "$2" = 0 ]; then
        grep -q "^commit $(git -C "$cis/repo" rev-parse HEAD)\$" "$marker" 2>/dev/null && pass "ci-services $1: marker for HEAD" || fail "ci-services $1: no marker for HEAD"
    else
        [ ! -e "$marker" ] && pass "ci-services $1: no marker" || fail "ci-services $1: wrote a marker"
    fi
    work="$(grep -o "$cis/work/ruya-ci-services\.[^:/]*" "$cis/calls" 2>/dev/null | head -1)"
    if [ -n "$work" ]; then
        [ ! -e "$work" ] && pass "ci-services $1: its work folder is gone" || { fail "ci-services $1: left $work"; rm -rf "$work"; }
    fi
}
# A day-old folder of a killed run goes; a young one, one a run holds and one of another name stay.
other="$cis/work/ruya-ci-services.young1"
left="$cis/work/ruya-ci-services.killed"; held="$cis/work/ruya-ci-services.held01"; foreign="$cis/work/ruya-ci-shell.older1"
mkdir -p "$other" "$left/target" "$held" "$foreign"
touch -d '2 days ago' "$left" "$held" "$foreign"
exec 8<"$held"; flock -n 8 || fail "ci-services: the fixture could not lock its folder"
cis_case "green" 0 "tests: 7 passed, 0 failed, 1 ignored"
runs="$(grep '^run ' "$cis/calls")"
[ "$(grep -c . <<<"$runs")" = 3 ] && [ "$(grep -c -- '--network=none' <<<"$runs")" = 3 ] \
    && pass "ci-services green: three containers, none with a network" || fail "ci-services green: not three containers without a network: $runs"
[ "$(grep -c -- '--user 1000:1000 .* cargo \(fetch\|test\) --.*' <<<"$runs")" = 2 ] \
    && pass "ci-services green: cargo runs as uid 1000" || fail "ci-services green: cargo not as uid 1000: $runs"
expect_contains "ci-services green: CI's test line, offline" "$runs" "cargo test --features ruya-platform/dev-mock --locked --offline --no-fail-fast -j 6"
[ -d "$other" ] && pass "ci-services green: another run's young folder stays" || fail "ci-services green: removed a young folder of another run"
[ ! -e "$left" ] && pass "ci-services green: a killed run's day-old folder is removed" || fail "ci-services green: a day-old leftover stayed"
[ -d "$held" ] && pass "ci-services green: a day-old folder a run holds stays" || fail "ci-services green: removed a folder that is in use"
[ -d "$foreign" ] && pass "ci-services green: a folder of another name stays" || fail "ci-services green: removed a folder of another name"
exec 8<&-
FAKE_TEST_RC=101 FAKE_TEST_OUT=$'test a::b ... FAILED\ntest result: FAILED. 6 passed; 1 failed; 0 ignored; 0 measured' cis_case "a failed test" 10 "test a::b ... FAILED"
FAKE_TEST_RC=101 FAKE_TEST_OUT='error[E0425]: cannot find value' cis_case "a build error" 10 "E0425"
FAKE_TEST_RC=101 FAKE_TEST_OUT=$'error: failed to write x: No space left on device\n' cis_case "a full disk" 4 "out of disk or memory"
FAKE_TEST_RC=101 FAKE_TEST_OUT=$'error: No space left on device\ntest result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured' cis_case "a failed test that names a full disk" 10 "RED"
FAKE_TEST_RC=137 cis_case "a killed container" 4 "ended with 137"
FAKE_TEST_RC=137 FAKE_TEST_OUT=$'test a::b ... FAILED\ntest result: FAILED. 1 passed; 1 failed; 0 ignored; 0 measured' cis_case "a failed test, then a killed container" 10 "RED"
FAKE_TEST_RC=137 FAKE_TEST_OUT='test a::b ... FAILED' cis_case "a failed test of a binary that was killed" 10 "RED"
FAKE_TEST_RC=137 FAKE_TEST_OUT='error[E0425]: cannot find value' cis_case "a compile error, then a killed container" 10 "RED"
FAKE_TEST_RC=137 FAKE_TEST_OUT='error: could not compile `x` (lib)' cis_case "a syntax error, then a killed container" 10 "RED"
FAKE_TEST_RC=101 FAKE_TEST_OUT='error: expected `;`' FAKE_OTHER_LOG='error: No space left on device' cis_case "another run's log" 10 "RED"
expect_contains "ci-services another run's log: the kept log is this run's" "$(cat "$cis/repo/output/ci-services-linux.log")" 'error: expected `;`'
FAKE_HANG=1 RUYA_CI_LIMIT_SECS=5 cis_case "a hung test" 4 "the time limit of"
grep -q '^rm -f ruya-ci-services-' "$cis/calls" && pass "ci-services a hung test: the container is ended" || fail "ci-services a hung test: no podman rm: $(cat "$cis/calls")"
FAKE_HANG=1 RUYA_CI_LIMIT_SECS=5 FAKE_TEST_OUT='test result: FAILED. 0 passed; 1 failed; 0 ignored; 0 measured' cis_case "a failed test, then a hang" 10 "RED"
FAKE_FETCH_RC=101 FAKE_FETCH_OUT='error: no matching package named `x` found' cis_case "a missing crate" 7 "a crate is missing offline"
FAKE_FETCH_RC=101 FAKE_FETCH_OUT='error: cannot update the lock file x because --locked was passed to prevent this' cis_case "a stale Cargo.lock" 10 "RED"
FAKE_FETCH_RC=125 cis_case "a container that does not start" 4 "cargo fetch ended with 125"
FAKE_PREP_RC=1 cis_case "a work folder that cannot be prepared" 4 "could not be prepared"
FAKE_NO_IMAGE=1 cis_case "no image" 6 "no image localhost/ruyaos-cache:services-build"
FAKE_BUILD=0 cis_case "an image build" 3 "an image or disk build runs"
# A worktree's .git is a file that names the git folder, with a Windows path when Windows git made the worktree
# (stood for here by "Z:" and a fake wslpath).
git -C "$cis/repo" worktree add -q "$cis/tree" -b side
cp -r "$cis/repo/scripts/." "$cis/tree/scripts/"
sed -i 's|^gitdir: |gitdir: Z:|' "$cis/tree/.git"
printf '#!/bin/sh\necho "${2#Z:}"\n' > "$cis/bin/wslpath"; chmod +x "$cis/bin/wslpath"
rm -f "$cis/calls"
out="$(PATH="$cis/bin:$PATH" bash "$cis/tree/scripts/ci-services-linux.sh" 2>&1)" && [ -s "$cis/tree/output/last-green-linux-services.txt" ] \
    && pass "ci-services worktree: its .git file leads to the commit" || fail "ci-services worktree: $out"

#@@ end
if [ -e "$vmt_deadlines" ]; then
    [ -s "$vmt_deadlines" ] && fail "a check's wait ran to its deadline, not to its event or a sentinel (ADR-058): $(sort -u "$vmt_deadlines" | head -5 | tr '\n' ';')" \
        || pass "no check's wait ran to its deadline: each ended on its event or a sentinel (ADR-058)"
fi
# What a section hands the runner: its number of FAIL lines (the runner prints the summary line).
echo "$fails" > "$VMT_RESULT"
exit 0
