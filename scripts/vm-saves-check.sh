#!/usr/bin/env bash
# modes: check unit bus life
# Checks ruya-saves, org.ruyaos.Saves1 (ADR-067, 08-saves.md section 4.1, RUY-2243) inside a running VM or on the Dell, as root.
# It reads and writes no save. `life` signs made-up profiles in and out of the service: whoever was signed in is no longer
# known to it afterwards, until ruya-session says so again (the next profile switch, or its restart). Modes:
#   check  (default) every mode below
#   unit   the unit as systemd reads it: User=ruya-saves, which is in no other group, no capability, NoNewPrivileges,
#          PrivateNetwork, AF_UNIX alone, ProtectSystem=strict with no ReadWritePaths, MemoryMax=512M; it is not enabled;
#          its exposure is at most 1.6
#   bus    ruya-shell reads and may not call what is ruya-session's; ruya-library, ruya-platform and nobody call nothing
#   life   a call starts it; with another profile it answers `again`, ends, and the call after that finds a new process;
#          with nobody signed in it ends; 60 switches in a row are no fault and lose no answer
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-saves-check.sh root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-saves-check.sh
set -u
mode="${1:-check}"
# Overridable for the host tests (test-vm-checks.sh).
wait_s="${SAVES_WAIT:-10}"
switches="${SAVES_SWITCHES:-60}"
unit=ruya-saves.service
user=ruya-saves
dest=org.ruyaos.Saves1
opath=/org/ruyaos/Saves1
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
    for who in ruya-library ruya-platform nobody; do
        expect "$who may not call it" "$(call "$who" ListGames suu vm-saves-check 0 1)" 'Access denied|AccessDenied|not permitted'
    done
}

check_life() {
    local out old new i
    echo "--- life: a call starts it, and it ends with its profile"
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
    i=0
    out=ok
    while [ "$i" -lt "$switches" ]; do
        # An answer cut off by the end of the process is what this looks for (about one in five, before RUY-2243's fix).
        out="$(sign_in "vm-saves-$i")"
        [ "$out" = 's "again"' ] && out="$(sign_in "vm-saves-$i")" && [ "$out" = 's "ok"' ] || { out="switch $((i + 1)): $out"; break; }
        out=ok
        i=$((i + 1))
    done
    if [ "$out" = ok ]; then pass "$switches switches in a row are no fault"; else bad "$out was not taken"; fi
    old="$(pid)"
    expect "signing out is taken" "$(sign_in "")" '^s "ok"$'
    if ended "$old"; then pass "and ends it"; else bad "it still runs as $old after signing out"; fi
    out="$(systemctl show "$unit" -p Result --value 2>&1 | tr -d '\r')"
    if [ "$out" = success ]; then pass "each end was a clean one"; else bad "the unit's result is '$out'"; fi
    echo "    the service knows no profile now: switch the profile, or restart ruya-session, before another check of saves"
}

case "$mode" in
check|unit|bus|life) ;;
*) echo "usage: $0 [check|unit|bus|life]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = unit ] && check_unit
[ "$mode" = check ] || [ "$mode" = bus ] && check_bus
[ "$mode" = check ] || [ "$mode" = life ] && check_life
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
