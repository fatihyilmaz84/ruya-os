# vm-offline.sh: a check that turns the machine's networking off (sourced; vm-romfetch-check.sh and vm-store-check.sh).
# The run happens in a transient unit, for the ssh session that asked for it may end with the network. The script has
# the modes offline (offline_start), offline-run (the run itself: its EXIT trap turns networking on) and offline-result
# (offline_result), and sets before it calls:
#   here          its own folder
#   offline_unit  the unit's name
#   offline_log   the file the run's lines go to
nm_state="${VM_NM_STATE:-/var/lib/NetworkManager/NetworkManager.state}"

# nm_on_at_boot: NetworkManager starts with networking on, though it is off now (it reads the file at its start only).
nm_on_at_boot() {
    sed -i 's/^NetworkingEnabled=false$/NetworkingEnabled=true/' "$nm_state" && sync "$nm_state" \
        && grep -qx 'NetworkingEnabled=true' "$nm_state"
}

# offline_begin: networking off, and on again after a reset; when it fails, $offline_said tells why.
offline_begin() {
    nmcli networking off
    offline_said="$(nmcli networking 2>&1 | tr -d '\r')"
    if [ "$offline_said" != disabled ]; then offline_said="networking is '$offline_said' after nmcli networking off"; return 1; fi
    nm_on_at_boot && return 0
    offline_said="$nm_state does not say that networking is on at the next start"
    return 1
}

# offline_start: the script's offline-run in a unit of its own, which outlives this ssh session and turns networking on
# again however it ends, a run that hangs included (RuntimeMaxSec: more than all of the check's waits together).
offline_start() {
    if systemctl is-active -q "$offline_unit"; then echo "FAIL: $offline_unit runs already: see offline-result"; return 1; fi
    rm -f "$offline_log"
    systemd-run --quiet --collect --unit="$offline_unit" -p RuntimeMaxSec=15min -p "ExecStopPost=/usr/bin/nmcli networking on" \
        -- bash -c 'exec bash "$0" offline-run > "$1" 2>&1' "$here/${0##*/}" "$offline_log" \
        || { echo "FAIL: cannot start $offline_unit"; return 1; }
    echo "info: networking goes off for a few minutes at most; if this session ends, run: $0 offline-result"
    offline_result
}

# offline_result: the detached run's lines, once it ended; fails unless they end passed.
offline_result() {
    while systemctl is-active -q "$offline_unit"; do sleep 2; done
    if [ ! -s "$offline_log" ]; then echo "FAIL: no run of offline left its lines in $offline_log"; return 1; fi
    cat "$offline_log"
    case "$(tail -1 "$offline_log")" in "ALL CHECKS PASSED") return 0 ;; "SOME CHECKS FAILED") return 1 ;; esac
    echo "FAIL: the detached run did not reach its end"
    return 1
}
