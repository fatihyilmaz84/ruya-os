#!/usr/bin/env bash
# The VM checks' one wait (ADR-058), sourced by vm-roms-check.sh, vm-platform-check.sh (and through it by
# vm-rom-manager-check.sh and vm-kit-check.sh), vm-notifications-check.sh, vm-library-check.sh, vm-session-check.sh,
# vm-saves-check.sh, vm-sounds-check.sh, vm-store-check.sh (offline), vm-storage-check.sh (fmtservice)
# and vm-input-check.sh (join). vm-queue.ps1 copies it to /root/lib/, where each
# check sources it as $here/lib/vm-wait.sh: the same place as in the repository.
#
# wait_for <seconds> <command...>: the command once a second until it succeeds; 1 once <seconds> s passed by the clock.
# A wait ends on its event, never on a count of tries (a poll through a loaded host's fakes costs seconds), and a host
# fake that withholds the event on purpose (a bug variant) writes a sentinel the command also takes, so no variant runs
# into the deadline. A host fixture names a file in VMT_DEADLINES and fails on any wait written there.
# SECONDS counts whole seconds, so the bound is -gt: never less than <seconds> s.
wait_for() {
    local end=$((SECONDS + $1))
    shift
    until "$@"; do
        if [ "$SECONDS" -gt "$end" ]; then
            [ -z "${VMT_DEADLINES:-}" ] || echo "${0##*/}: $(printf '%s' "$*" | tr '\n' ' ' | cut -c1-300)" >> "$VMT_DEADLINES"
            return 1
        fi
        sleep 1
    done
}
