#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# stop-example.sh, run in sdk/ by `make test`: the guide's example without a console. A SIGTERM ends it as Close app
# would, its save is there, and the next run goes on from it.
set -eu

work=$(mktemp -d)
example=
trap '[ -z "$example" ] || kill -KILL "$example" 2>/dev/null || true; rm -rf "$work"' EXIT
export XDG_DATA_HOME="$work" DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent

fail() { echo "stop-example: $*: $(cat "$work/log")" >&2; exit 1; }

# run <text>: starts it, waits for the text, plays for a moment and stops it.
run() {
    build/example-lifecycle > "$work/log" 2>&1 &
    example=$!
    i=0
    until grep -qF "$1" "$work/log"; do
        i=$((i + 1))
        [ "$i" -le 100 ] || fail "no '$1' within 10 s"
        sleep 0.1
    done
    sleep 0.5
    kill -TERM "$example"
    wait "$example" || fail "it did not end by itself with 0"
    example=
    grep -qF "example: 5000 ms to save" "$work/log" || fail "it saw no stop"
}
run "example: 0 frames played before"
saved=$(sed -n 's/^example: saved \([1-9][0-9]*\) frames$/\1/p' "$work/log")
[ -n "$saved" ] || fail "nothing was saved"
run "example: $saved frames played before"
echo "stop-example: ok"
