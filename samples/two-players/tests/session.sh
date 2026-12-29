#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The steps of run.sh, inside its private bus: session.sh <sample> <mock>. The game uses the system bus as on a console;
# here that is the private bus. It runs on SDL's dummy screen and says in its log who plays.
set -eu

here=$1
mock=$2
work=$(mktemp -d)
mock_pid=
game_pid=
cleanup() {
    [ -z "$game_pid" ] || kill "$game_pid" 2>/dev/null || true
    [ -z "$mock_pid" ] || kill "$mock_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export SDL_VIDEO_DRIVER=dummy

fail() {
    echo "two-players test: FAILED: $*" >&2
    for log in "$work"/*.log; do
        [ -f "$log" ] || continue
        echo "--- $(basename "$log")" >&2
        cat "$log" >&2
    done
    exit 1
}

# until_says <text>: until the game's last word on the players is that text, at most 10 s.
until_says() {
    i=0
    until [ "$(grep -E 'the console says|no console' "$work/game.log" 2>/dev/null | tail -n 1)" = "two-players: $1" ]; do
        i=$((i + 1))
        [ "$i" -le 100 ] || fail "the last word on the players was not '$1' within 10 s"
        sleep 0.1
    done
}

# started <player> <times>: so often that player has started at zero.
started() {
    n=$(grep -c "^two-players: player $1 starts at zero\$" "$work/game.log" || true)
    [ "$n" = "$2" ] || fail "player $1 started at zero $n times, not $2"
}

play() {
    "$here/two-players" --windowed > "$work/game.log" 2>&1 &
    game_pid=$!
}

stop() {
    kill -TERM "$game_pid"
    code=0
    wait "$game_pid" || code=$?
    game_pid=
    [ "$code" -eq 0 ] || fail "the game exited $code"
    grep -qx "two-players: bye" "$work/game.log" || fail "the game did not end by itself"
}

start_mock() {
    "$mock" --scenario "$here/tests/scenario.json" --state "$work/state" 2>> "$work/mock.log" &
    mock_pid=$!
    "$mock" wait 10 2>> "$work/mock.log" || fail "the mock did not start"
}

# console <word>...: plays the console.
console() {
    got=$("$mock" "$@" 2>> "$work/mock.log") || fail "the mock could not $*"
    [ "$got" = ok ] || fail "$* answered '$got', not 'ok'"
}

# 1. No service on the bus.
play
until_says "no console: whoever has a controller plays"
stop

# 2. Two people sit there at the start, each in their colour.
start_mock
play
until_says "the console says: 1 #3a5bd9 2 #2e7d3a"
started 1 1
started 2 1

# 3. Somebody joins, a controller goes and comes back, somebody leaves. Nobody else starts again.
console join 3 p3
until_says "the console says: 1 #3a5bd9 2 #2e7d3a 3 #5a6478"
console away 2 on
until_says "the console says: 1 #3a5bd9 2 #2e7d3a (away) 3 #5a6478"
console away 2 off
until_says "the console says: 1 #3a5bd9 2 #2e7d3a 3 #5a6478"
console leave 3
until_says "the console says: 1 #3a5bd9 2 #2e7d3a"
started 1 1
started 2 1
started 3 1

# 4. Another person takes seat 2, with the same colour: they start at zero.
console join 2 p4
i=0
until [ "$(grep -c "player 2 starts at zero" "$work/game.log")" = 2 ]; do
    i=$((i + 1))
    [ "$i" -le 100 ] || fail "player 2 did not start again within 10 s"
    sleep 0.1
done
until_says "the console says: 1 #3a5bd9 2 #2e7d3a"
started 1 1

# 5. The console restarts its service, which starts with the scenario's two again. Nobody knows who sits in seat 2 now.
kill "$mock_pid"
wait "$mock_pid" || true
start_mock
i=0
until [ "$(grep -c "player 2 starts at zero" "$work/game.log")" = 3 ]; do
    i=$((i + 1))
    [ "$i" -le 100 ] || fail "player 2 did not start again within 10 s of the restart"
    sleep 0.1
done
started 1 1
stop

echo "two-players test: ok"
