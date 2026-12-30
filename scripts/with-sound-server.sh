#!/usr/bin/env bash
# RUY-2201: runs a command with a sound server of its own (PipeWire, WirePlumber and pipewire-pulse, one null sink) and
# ends with the command's exit code. CI has no sound server, and tst_kitcues needs a real one to see what the console
# leaves there. RUYA_TEST_SOUND_SERVER tells the test that the server is here, so it fails instead of skipping.
# A server that does not come up is an error, never a run without one.
#
#   bash scripts/with-sound-server.sh [option...] <command> [argument...]
#   --profile=<name>   also a profile's sound server (ruya-pulse@.service), with the shipped ruya-profile-pulse.conf. Its
#                      socket is $RUYA_TEST_PROFILES/<name>/native, its pid is in $RUYA_TEST_PROFILES/<name>/pid. Repeatable.
#   --config=<folder>  adds the folder's pipewire/ and wireplumber/ to the configuration; a ruya-profile-pulse.conf there
#                      replaces the shipped one
#   --no-sink          without the null sink: the command makes its own outputs
# Fedora: pipewire wireplumber pipewire-pulseaudio pulseaudio-utils dbus-daemon
set -eu
all=("$@") profiles=() config='' sink=1
while [ $# -gt 0 ]; do
    case $1 in
        --profile=?*) profiles+=("${1#*=}") ;;
        --config=?*) config=$(cd "${1#*=}" && pwd) ;;
        --no-sink) sink='' ;;
        *) break ;;
    esac
    shift
done
[ $# -gt 0 ] || { echo "usage: with-sound-server.sh [option...] <command> [argument...]"; exit 2; }
if [ -z "${RUYA_TEST_SOUND_SERVER:-}" ]; then
    # Its own session bus: WirePlumber wants one, and the user's must not see this.
    RUYA_TEST_SOUND_SERVER=1 exec dbus-run-session -- bash "$0" "${all[@]}"
fi

here=$(cd "$(dirname "$0")" && pwd)
dir=$(mktemp -d)
pids=()
finish() {
    [ ${#pids[@]} -eq 0 ] || { kill "${pids[@]}" 2>/dev/null || true; wait "${pids[@]}" 2>/dev/null || true; }
    rm -rf "$dir"
}
trap finish EXIT
unset PULSE_SERVER PIPEWIRE_REMOTE
export XDG_RUNTIME_DIR="$dir/runtime" XDG_CONFIG_HOME="$dir/config" XDG_STATE_HOME="$dir/state" XDG_CACHE_HOME="$dir/cache"
export XDG_DATA_HOME="$dir/data" RUYA_TEST_PROFILES="$dir/profiles"
export QT_AUDIO_BACKEND=pulseaudio      # as in the compositor's unit
mkdir -m 700 "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$RUYA_TEST_PROFILES"
mkdir "$XDG_CONFIG_HOME/pipewire" "$XDG_CONFIG_HOME/wireplumber" "$XDG_DATA_HOME/wireplumber"
[ ${#profiles[@]} -eq 0 ] || cp "$here/../image/rootfs/usr/share/pipewire/ruya-profile-pulse.conf" "$XDG_CONFIG_HOME/pipewire/"
if [ -n "$config" ]; then
    cp -r "$config"/pipewire/. "$XDG_CONFIG_HOME/pipewire/"
    cp -r "$config"/wireplumber/wireplumber.conf.d "$XDG_CONFIG_HOME/wireplumber/"
    [ ! -d "$config/wireplumber/scripts" ] || cp -r "$config/wireplumber/scripts" "$XDG_DATA_HOME/wireplumber/"
fi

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
if [ -n "$sink" ]; then
    pactl load-module module-null-sink sink_name=ruya_test >/dev/null
    until_ready "the null sink" pactl set-default-sink ruya_test
fi
# WirePlumber is ready when it has chosen a default (with no output at all: auto_null or ruya-silence).
until_ready WirePlumber wpctl inspect @DEFAULT_AUDIO_SINK@
# lasting_sinks <number>: that many profile servers have their lasting sink in the graph (ADR-074: ready means that too).
lasting_sinks() { [ "$(pw-cli ls Node | grep -c 'node.name = "ruya-game-sound"$')" -eq "$1" ]; }
started=0
for name in ${profiles[@]+"${profiles[@]}"}; do
    mkdir -m 700 "$RUYA_TEST_PROFILES/$name"
    PULSE_RUNTIME_PATH="$RUYA_TEST_PROFILES/$name" pipewire -c ruya-profile-pulse.conf >"$dir/profile-$name.log" 2>&1 & pids+=($!)
    echo $! >"$RUYA_TEST_PROFILES/$name/pid"
    started=$((started + 1))
    until_ready "the sound server of $name" test -S "$RUYA_TEST_PROFILES/$name/native"
    ! grep -q ruya-game-sound "$XDG_CONFIG_HOME/pipewire/ruya-profile-pulse.conf" || until_ready "the lasting sink of $name" lasting_sinks $started
done

code=0
"$@" || code=$?
exit $code
