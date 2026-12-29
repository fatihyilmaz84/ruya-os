#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The steps of `make test`, inside the private bus of tests/run.sh: session.sh <sample> <mock>.
# The demo uses the system bus as on a console; here that is the private bus.
set -eu

here=$1
mock=$2
demo="$here/platform-demo"
work=$(mktemp -d)
mock_pid=
demo_pid=
cleanup() {
    [ -z "$demo_pid" ] || kill "$demo_pid" 2>/dev/null || true
    [ -z "$mock_pid" ] || kill "$mock_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export XDG_DATA_HOME="$work/data"
mkdir -p "$XDG_DATA_HOME"

fail() {
    echo "platform-demo test: FAILED: $*" >&2
    for log in "$work"/*.log; do
        [ -f "$log" ] || continue
        echo "--- $(basename "$log")" >&2
        cat "$log" >&2
    done
    exit 1
}

# wait_for <log> <text>: until the text is in the log, at most 10 s.
wait_for() {
    i=0
    while ! grep -qF -- "$2" "$work/$1" 2>/dev/null; do
        i=$((i + 1))
        [ "$i" -le 100 ] || fail "'$2' did not appear in $1 within 10 s"
        sleep 0.1
    done
}

# 1. No service on the bus: the demo runs on without lifecycle events.
"$demo" --frames 5 > "$work/alone.log" 2>&1 || fail "the demo failed with no service"
wait_for alone.log "no Platform service: running without lifecycle events"
wait_for alone.log "saved"

start_mock() {
    "$mock" --scenario "$here/tests/scenario.json" --state "$work/state" 2>> "$work/mock.log" &
    mock_pid=$!
    "$mock" wait 10 2>> "$work/mock.log" || fail "the mock did not start"
}

# last_players <line>: until the demo's last word on the players is that line, at most 10 s.
last_players() {
    i=0
    until [ "$(grep -E '^(players|GetPlayers)' "$work/demo.log" | tail -n 1)" = "$1" ]; do
        i=$((i + 1))
        [ "$i" -le 100 ] || fail "the last line on the players was not '$1' within 10 s"
        sleep 0.1
    done
}

# pause: the demo stands still for longer than its gap, as in a freeze.
pause() {
    kill -STOP "$demo_pid"
    sleep 1.5
    kill -CONT "$demo_pid"
}

# 2. The mock on the bus: the demo registers.
start_mock
"$demo" > "$work/demo.log" 2>&1 &
demo_pid=$!
wait_for demo.log "Register: ok"

# 3. The clock gap is the primary path: stopped for 1.5 s, as a freeze would.
pause
wait_for demo.log "we were frozen"

# 4. Resume carries the frozen time.
[ "$("$mock" fire resume 1500)" = ok ] || fail "Fire resume was not ok"
wait_for demo.log "Resume: in front again, frozen for 1500 ms"

# 5. The players: who sits there at first, somebody joins, a controller goes, somebody leaves.
wait_for demo.log "players: 1 #3a5bd9"
[ "$("$mock" join 2 p2)" = ok ] || fail "join was not ok"
wait_for demo.log "players: 1 #3a5bd9 2 #2e7d3a"
[ "$("$mock" away 2 on)" = ok ] || fail "away was not ok"
wait_for demo.log "players: 1 #3a5bd9 2 #2e7d3a (away)"
[ "$("$mock" leave 2)" = ok ] || fail "leave was not ok"
last_players "players: 1 #3a5bd9"

# 6. Another profile signs in: a question is refused, no signal follows, and the demo asks again after a pause
# and after Resume.
[ "$("$mock" switch-profile p2)" = ok ] || fail "switch-profile p2 was not ok"
pause
last_players "GetPlayers: not-allowed"
[ "$("$mock" switch-profile p1)" = ok ] || fail "switch-profile p1 was not ok"
pause
last_players "players: 1 #3a5bd9"
[ "$("$mock" switch-profile p2)" = ok ] || fail "switch-profile p2 was not ok"
pause
last_players "GetPlayers: not-allowed"
[ "$("$mock" switch-profile p1)" = ok ] || fail "switch-profile p1 was not ok"
[ "$("$mock" fire resume 1500)" = ok ] || fail "Fire resume was not ok"
last_players "players: 1 #3a5bd9"

# 7. The players do not need the lifecycle events: with Register refused they are there.
"$mock" fault Register not-allowed > /dev/null || fail "fault was refused"
"$demo" --frames 120 > "$work/refused.log" 2>&1 || fail "the demo failed with Register refused"
"$mock" fault Register > /dev/null || fail "fault did not end"
wait_for refused.log "Register: not-allowed"
wait_for refused.log "players: 1 #3a5bd9"

# 8. The console restarts its service: the demo registers again (step 9 needs it) and follows the players again.
kill "$mock_pid"
wait "$mock_pid" 2> /dev/null || true
start_mock
wait_for demo.log "Register again: ok"
[ "$("$mock" join 2 p2)" = ok ] || fail "join was not ok after the restart"
last_players "players: 1 #3a5bd9 2 #2e7d3a"

# 9. Stopping: the demo saves, then SaveDone ends the wait with "saved", and it exits 0.
answer=$("$mock" fire stopping 5000)
[ "$answer" = saved ] || fail "Fire stopping answered '$answer', not 'saved'"
code=0
wait "$demo_pid" || code=$?
demo_pid=
[ "$code" -eq 0 ] || fail "the demo exited $code"
wait_for demo.log "SaveDone: ok"
[ -s "$XDG_DATA_HOME/platform-demo.save" ] || fail "no save was written"

echo "platform-demo test: ok"
