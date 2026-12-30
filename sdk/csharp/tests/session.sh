#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The ROM, the players and the lifecycle part of test-csharp.sh, inside its private bus: session.sh <mock> <Tests.dll> <work folder>.
set -eu

mock=$1
tests=$2
work=$3
export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export XDG_RUNTIME_DIR="$work/run"
mkdir -m 0700 "$XDG_RUNTIME_DIR"
export XDG_DATA_HOME="$work/rom-saves"
mkdir "$XDG_DATA_HOME"

"$mock" --scenario "$(dirname "$0")/scenario.json" --state "$work/state" 2> "$work/mock.log" &
mock_pid=$!
trap 'kill "$mock_pid" 2>/dev/null || true' EXIT
"$mock" wait 10
# The console starts the test program with the cartridge (Roms.Started).
"$mock" launch "" fedcba9876543210fedcba9876543210 > /dev/null
for part in roms players life; do
    dotnet "$tests" "$part" "$mock" || { cat "$work/mock.log" >&2; exit 1; }
done
