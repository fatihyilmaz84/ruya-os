# Sourced by the scripts that drive the Dell over ssh (dell-glass-check.sh, dell-hub-check.sh, dell-epp-bench.sh,
# dell-perf-bench.sh); not run on its own. The caller sets HOST before sourcing and, for signin, may
# set RUYA_PIN. The Dell is a test machine (CLAUDE.md).
DELL_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSHO="-i $HOME/.ssh/ruyaos_dev -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR"
r() { ssh $SSHO "root@$HOST" "$@"; }
BUS='runuser -u ruya-shell -- busctl --system'
SESSION="$BUS call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1"
now() { r 'date +%s'; }

# The signed-in profile id ("" when nobody is).
active() { r "$BUS get-property org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ActiveProfile" | sed -n 's/^s "\(.*\)"/\1/p'; }

# The Profile records of ListProfiles as JSON, one per line; id_of < records: their ids.
profile_records() { r "$BUS --json=short call org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ListProfiles" | sed 's/}},{/}}\n{/g'; }
id_of() { sed -n 's/.*"id":{"type":"s","data":"\([^"]*\)".*/\1/p'; }
no_pin='"has_pin":{"type":"b","data":false}'

# Signs a profile in over D-Bus: the first one with RUYA_PIN, else the first one with no PIN.
signin() {
    local id pin
    if [ -n "${RUYA_PIN:-}" ]; then
        id=$(profile_records | id_of | head -1)
        pin="$RUYA_PIN"
    else
        id=$(profile_records | grep -F "$no_pin" | id_of | head -1)
        pin=""
    fi
    [ -n "$id" ] || return 1
    r "$BUS call org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 SwitchTo ss $id '$pin'" | grep -q '"ok"' || return 1
    sleep 3
}

# Can the signed-in profile be signed in again after a Lock? It has no PIN, or RUYA_PIN is the right one.
can_sign_in_again() {
    local id
    id="$(active)"
    profile_records | grep -F "$no_pin" | id_of | grep -qx "$id" && return 0
    [ -n "${RUYA_PIN:-}" ] && r "$BUS call org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 VerifyPin ss $id $(printf %q "$RUYA_PIN")" | grep -q '"ok"'
}

apps_running() { r "$SESSION ListRunning" | grep -q 'ruya-app-'; }

# Stops every running app (Home).
stop_apps() {
    local i
    for i in $(r "$BUS --json=short call org.ruyaos.Session1 /org/ruyaos/Session1 org.ruyaos.Session1 ListRunning" | grep -o 'ruya-app-[^"]*service'); do
        r "$SESSION Stop s $i" >/dev/null
    done
}

# shell_cost <seconds>: over that long, prints "<render ms> <cpu ticks> <package W> <package C>": the
# shell's drm render time and CPU ticks (100 is one core), the RAPL package power and the package
# temperature at the end ("-" without a reading). Runs lib/dell-cost.sh on the Dell.
shell_cost() { r "bash -s -- $1" < "$DELL_LIB/dell-cost.sh"; }

# The booted image's version ("" when bootc does not say).
image_version() { r "bootc status --json | python3 -c 'import json,sys;print(json.load(sys.stdin)[\"status\"][\"booted\"][\"image\"][\"version\"])'" 2>/dev/null; }

# RUYA_PERF_LOG=1 for the shell: the compositor's frame meter then logs "perf-frames" four times a
# second. A volatile systemd drop-in in /run: perflog_dropin_add <file> writes it, perflog_dropin_rm
# <file> removes it; the caller restarts ruya-compositor@tty1 (the shell) to take either one.
PERFLOG_DIR=/run/systemd/system/ruya-compositor@tty1.service.d
perflog_dropin_add() { r "mkdir -p $PERFLOG_DIR; printf '[Service]\nEnvironment=RUYA_PERF_LOG=1\n' > $PERFLOG_DIR/$1; systemctl daemon-reload"; }
perflog_dropin_rm() { r "rm -f $PERFLOG_DIR/$1; rmdir $PERFLOG_DIR 2>/dev/null; systemctl daemon-reload"; }

# --- A check that changes the console leaves it as it found it (RUY-2308): sound output, volume, mute, UI scale, theme,
# profile and apps (vm_console_state.py). The script sets CHECK_NAME; check_begin [<undo function>] saves the state, and
# from then on every end of the script, an abort too, runs the undo function, puts back what differs and prints the
# verdict: FAIL when something stays different. An app that runs is NOT RUN: a check would stop it, and nobody can put a
# game back.
WALK=/var/tmp/ruya-walk
check_begin() {
    local f
    CHECK_UNDO="${1:-:}"
    r "[ ! -e $WALK/found.json ]" || not_run "an earlier check could not put the console back, or runs now: python3 $WALK/vm_console_state.py restore $WALK/found.json on the console, then remove $WALK"
    r "mkdir -p $WALK" || not_run "the console does not answer"
    for f in vm_uinput_trust.py vm_walk.py vm-inject-key.py vm_console_state.py; do
        r "cat > $WALK/$f" < "$DELL_LIB/../$f" || not_run "$f could not be copied"
    done
    r "python3 $WALK/vm_console_state.py save $WALK/found.json --idle" || { r "rm -rf $WALK"; not_run "the console's state was not saved"; }
    trap 'check_end $?' EXIT
    trap 'exit 130' INT TERM
}
check_end() {
    local rc="$1" back
    trap - EXIT
    trap '' INT TERM                # a second Ctrl-C does not stop the putting back
    $CHECK_UNDO
    r "RUYA_PIN=$(printf %q "${RUYA_PIN:-}") python3 $WALK/vm_console_state.py restore $WALK/found.json"; back=$?
    if [ "$back" = 0 ] || [ "$back" = 1 ]; then r "rm -rf $WALK"; else echo "the console did not answer: $WALK/found.json there has the state to put back"; fi
    [ "$back" = 0 ] || { echo "FAIL: the console is not as it was found"; rc=1; }
    case "$rc" in
        0) echo "$CHECK_NAME PASS" ;;
        2) ;;                       # not_run has said why
        *) echo "$CHECK_NAME FAIL${fails:+ ($fails failed steps)}" ;;
    esac
    exit "$rc"
}
not_run() { echo "$CHECK_NAME NOT RUN: $*"; exit 2; }

# walk <step>...: keys on the console, each Accept, Left and Right only on the item it names (vm_walk.py).
walk() { r "python3 $WALK/vm-inject-key.py $(printf '%q ' "$@")"; }
