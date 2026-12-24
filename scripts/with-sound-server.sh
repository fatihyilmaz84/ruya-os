#!/usr/bin/env bash
# RUY-2201: runs a command with a sound server of its own (PipeWire, WirePlumber and pipewire-pulse, one null sink) and
# ends with the command's exit code. CI has no sound server, and tst_kitcues needs a real one to see what the console
# leaves there. RUYA_TEST_SOUND_SERVER tells the test that the server is here, so it fails instead of skipping.
# A server that does not come up is an error, never a run without one.
#
#   bash scripts/with-sound-server.sh <command> [argument...]
# Fedora: pipewire wireplumber pipewire-pulseaudio pulseaudio-utils dbus-daemon
set -eu
[ $# -gt 0 ] || { echo "usage: with-sound-server.sh <command> [argument...]"; exit 2; }
if [ -z "${RUYA_TEST_SOUND_SERVER:-}" ]; then
    # Its own session bus: WirePlumber wants one, and the user's must not see this.
    RUYA_TEST_SOUND_SERVER=1 exec dbus-run-session -- bash "$0" "$@"
fi

dir=$(mktemp -d)
pids=()
finish() {
    [ ${#pids[@]} -eq 0 ] || { kill "${pids[@]}" 2>/dev/null || true; wait "${pids[@]}" 2>/dev/null || true; }
    rm -rf "$dir"
}
trap finish EXIT
unset PULSE_SERVER PIPEWIRE_REMOTE
export XDG_RUNTIME_DIR="$dir/runtime" XDG_CONFIG_HOME="$dir/config" XDG_STATE_HOME="$dir/state" XDG_CACHE_HOME="$dir/cache"
export QT_AUDIO_BACKEND=pulseaudio      # as in the compositor's unit
mkdir -m 700 "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"

# until_ready <what> <command...>: the command, until it works.
until_ready() {
    local what=$1 deadline=$((SECONDS + 20)); shift
    until "$@" >/dev/null 2>&1; do
        [ $SECONDS -lt $deadline ] || { echo "with-sound-server.sh: $what did not come up"; tail -n 20 "$dir"/*.log; exit 1; }
        sleep 0.1
    done
}
pipewire >"$dir/pipewire.log" 2>&1 & pids+=($!)
until_ready PipeWire test -S "$XDG_RUNTIME_DIR/pipewire-0"
wireplumber >"$dir/wireplumber.log" 2>&1 & pids+=($!)
pipewire-pulse >"$dir/pipewire-pulse.log" 2>&1 & pids+=($!)
# The socket first: a client makes the folder "pulse" too, and pipewire-pulse gives up when that happens under its hands.
until_ready pipewire-pulse test -S "$XDG_RUNTIME_DIR/pulse/native"
until_ready "pipewire-pulse's answer" pactl info
pactl load-module module-null-sink sink_name=ruya_test >/dev/null
until_ready "the null sink" pactl set-default-sink ruya_test

code=0
"$@" || code=$?
exit $code
