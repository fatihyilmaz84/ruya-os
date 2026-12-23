#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The steps of `make test`, inside the private bus of tests/run.sh: session.sh <sample> <mock>.
# The player runs headless (--headless <frames>: no window, no SDL) and uses the system bus as on
# a console; here that is the private bus. The scenario's collection (tests/scenario.json) holds
# the test ROM and four files that are not CHIP-8 programs (too big, empty, a two-file set, a
# program of exactly the largest size).
set -eu

here=$1
mock=$2
player="$here/chip8"
work=$(mktemp -d)
mock_pid=
player_pid=
cleanup() {
    [ -z "$player_pid" ] || kill "$player_pid" 2>/dev/null || true
    [ -z "$mock_pid" ] || kill "$mock_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export XDG_DATA_HOME="$work/data"
mkdir -p "$XDG_DATA_HOME"
test_id=c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c1
big_id=c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c2
empty_id=c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c3
pair_id=c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c4
exact_id=c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c5
# The save state of the test ROM: its folder is named by the record's SHA-1, never by the entry id.
state="$XDG_DATA_HOME/states/rom-8934c031e251c4b3089ded14842e59a816a1a843/resume"
# The display of the test ROM after 60 frames: the same hash tests/test-core.c holds, from a machine
# that has no save and the seed 1 (what --headless starts with).
hash60=c22c935b

fail() {
    echo "chip8 test: FAILED: $*" >&2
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

# has <log> <text>: the text is in the finished log.
has() {
    grep -qF -- "$2" "$work/$1" || fail "'$2' is not in $1"
}

# lacks <log> <text>: it is not.
lacks() {
    if grep -qF -- "$2" "$work/$1"; then fail "'$2' is in $1"; fi
}

# finish <log>: waits for the player and wants exit status 0.
finish() {
    code=0
    wait "$player_pid" || code=$?
    player_pid=
    [ "$code" -eq 0 ] || fail "the player exited $code ($1)"
}

# settle: the console answers one app instance a burst of 10 calls, then 2 a second (rate-limited
# after that, as a flood would be). A run of the player makes 3 to 5 calls (Register,
# RequestRomAccess, ListRoms, OpenRom, SaveDone), so each waits for the calls it spent.
settle() {
    sleep 2.5
}

# data <state's folder>: the file with the bytes of its last write, whose number slot.json has.
data() {
    echo "$1/data-$(sed -n 's/^ *"current": { "n": \([0-9]*\),.*/\1/p' "$1/slot.json")"
}

# kept <state's folder>: its files and their bytes, to see that nothing wrote there.
kept() {
    (cd "$1" && sha256sum -- *)
}

# forget <state's folder>: the player has no state of that ROM any more.
forget() {
    rm -f "$1"/slot.json "$1"/data-*
}

# answer <choice> [<id>|--app <app>]: the player's answer to the one request waiting.
answer() {
    got=$("$mock" answer "$@" 2>> "$work/mock.log") || fail "the mock could not answer ($*)"
    [ "$got" = ok ] || fail "AnswerAccess $* answered '$got', not 'ok'"
}

# launch <app> <rom-id>: the console starts the scenario app with that ROM ("" for none): the mock's
# `launch` (its Launch, Platform1Mock.xml). Waits for nothing. Before a --pick: the console shows a
# request at once when it knows the app was started without a ROM, and waits up to 8 s to know. For
# a record that comes late, call it after the player says it is waiting.
launch() {
    got=$("$mock" launch "$1" "$2" 2>> "$work/mock.log") || fail "the mock's launch failed ($*)"
    [ "$got" = ok ] || fail "Launch $* answered '$got', not 'ok'"
}

# The collection's files: the test ROM (made from text by the Makefile), and the others.
cp "$here/tests/test.ch8" "$work/test.ch8"
head -c 3585 /dev/zero > "$work/big.ch8"
head -c 3584 /dev/zero > "$work/exact.ch8"
cp "$here/tests/scenario.json" "$work/scenario.json"

# 1. No service on the bus: it says so and leaves, exit 0, with nothing saved.
"$player" --headless 5 > "$work/alone.log" 2>&1 || fail "the player failed with no service"
has alone.log "no Platform service: running without lifecycle events"
has alone.log "chip8: The console's game service is not running, so there is no game to play."
[ ! -e "$XDG_DATA_HOME/states" ] || fail "it saved with no ROM"

# 2. The mock on the bus. A pick the player answers "only this time": the ROM runs 60 frames and the
# display is the test ROM's, byte for byte.
"$mock" --scenario "$work/scenario.json" --state "$work/state" 2> "$work/mock.log" &
mock_pid=$!
"$mock" wait 10 2>> "$work/mock.log" || fail "the mock did not start"
settle
launch player ""
"$player" --pick --headless 60 > "$work/pick.log" 2>&1 &
player_pid=$!
answer once "$test_id"
finish pick.log
has pick.log "Register: ok"
has pick.log "ROM $test_id: 418 bytes"
has pick.log "save: none, a new game"
has pick.log "display hash: $hash60 after 60 frames"
has pick.log "saved resume (quit)"
[ -s "$(data "$state")" ] || fail "no save was written"
grep -qF '"game": { "title": "Chip Test", "system": "chip8" }' "$state/slot.json" || fail "slot.json does not name the ROM"
grep -qF '"compat": "chip8-1"' "$state/slot.json" || fail "the state has no compat"

# 3. The instance holds that ROM now (the one a player starts it with): --held needs no asking. It
# restores the save, and goes on from it.
settle
"$player" --held --headless 0 > "$work/held.log" 2>&1 || fail "the player failed reading what it holds"
has held.log "ROM $test_id: 418 bytes"
has held.log "save: restored resume"
has held.log "display hash: $hash60 after 0 frames"
lacks held.log "RequestRomAccess"

# 4. Stop and start: 30 frames, a save, 30 more frames after the restore: the same display as 60
# frames in one go. The state before it is kept as the previous one.
forget "$state"
settle
"$player" --held --headless 30 > "$work/half.log" 2>&1 || fail "the player failed (first half)"
has half.log "save: none, a new game"
lacks half.log "display hash: $hash60"
settle
"$player" --held --headless 30 > "$work/rest.log" 2>&1 || fail "the player failed (second half)"
has rest.log "save: restored resume"
has rest.log "display hash: $hash60 after 30 frames"
[ "$(ls "$state" | wc -l)" -eq 3 ] || fail "not slot.json and two data files: $(ls "$state" | tr '\n' ' ')"

# 5. A damaged state: the one before it is restored. A state of another version of the player is not
# loaded, and without any state it starts anew.
printf 'not a save' > "$(data "$state")"
settle
"$player" --held --headless 0 > "$work/bak.log" 2>&1 || fail "the player failed with a damaged save"
has bak.log "save: resume is damaged, restored the one before it"
lacks bak.log "display hash: $hash60"
sed -i 's/chip8-1/chip8-0/' "$state/slot.json"
before=$(kept "$state")
settle
"$player" --held --headless 0 > "$work/other.log" 2>&1 || fail "the player failed with another version's state"
has other.log "save: not loaded, a new game (Operation not supported)"
has other.log "not saved: resume could not be loaded and is kept"
[ "$(kept "$state")" = "$before" ] || fail "the state of another version was written over"
# The same in the window (no screen, no sound): nobody answers its question, and it is stopped.
settle
SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy "$player" --held > "$work/ask.log" 2>&1 &
player_pid=$!
wait_for ask.log "chip8: Where you stopped could not be loaded. Another version of this game made it."
kill -TERM "$player_pid"
finish ask.log
has ask.log "not saved: resume could not be loaded and is kept"
[ "$(kept "$state")" = "$before" ] || fail "the question was not answered, and the state was written over"
# Whole for the library, but no machine of this ROM.
sed -i 's/chip8-0/chip8-1/' "$state/slot.json"
printf 'hello' > "$(data "$state")"
sed -i "/\"current\"/s/\"size\": [0-9]*, \"sha256\": \"[0-9a-f]*\"/\"size\": 5, \"sha256\": \"$(printf hello | sha256sum | cut -d' ' -f1)\"/" "$state/slot.json"
before=$(kept "$state")
settle
"$player" --held --headless 0 > "$work/parse.log" 2>&1 || fail "the player failed with a state that is no machine"
has parse.log "save: not loaded, a new game (Bad message)"
[ "$(kept "$state")" = "$before" ] || fail "a state the player cannot read was written over"
forget "$state"
settle
"$player" --held --headless 0 > "$work/fresh.log" 2>&1 || fail "the player failed with no save"
has fresh.log "save: none, a new game"

# 6. SIGTERM (what the console sends to stop a game) saves too.
settle
"$player" --held --headless -1 > "$work/term.log" 2>&1 &
player_pid=$!
wait_for term.log "save: restored"
forget "$state"
kill -TERM "$player_pid"
finish term.log
has term.log "saved resume (sigterm)"
[ -s "$(data "$state")" ] || fail "SIGTERM saved nothing"

# 7. Stopping: the console asks it to save, it saves, answers SaveDone and leaves with exit 0. The
# console ends the instance after it, so the ROM it held is not held any more: this comes after the
# steps that read it with --held.
forget "$state"
settle
"$player" --held --headless -1 > "$work/stop.log" 2>&1 &
player_pid=$!
wait_for stop.log "save: none, a new game"
got=$("$mock" fire stopping 5000 2>> "$work/mock.log") || fail "Fire stopping failed"
[ "$got" = saved ] || fail "Fire stopping answered '$got', not 'saved'"
finish stop.log
has stop.log "Stopping: saving"
has stop.log "saved resume (stopping)"
has stop.log "SaveDone: ok"
[ -s "$(data "$state")" ] || fail "Stopping saved nothing"

# 8. The player says no: it shows a plain message and leaves with exit 0, having opened nothing.
settle
launch other ""
RUYA_MOCK_APP=other "$player" --pick --headless 5 > "$work/deny.log" 2>&1 &
player_pid=$!
answer deny --app org.example.Other
finish deny.log
has deny.log "chip8: No game was chosen, so there is nothing to play."
lacks deny.log "ROM c8"
lacks deny.log "saved "

# 9. It is stopped before the player answered: it withdraws the request and leaves, exit 0.
settle
"$player" --pick --headless 5 > "$work/early.log" 2>&1 &
player_pid=$!
wait_for early.log "Register: ok"
kill -TERM "$player_pid"
finish early.log
has early.log "chip8: Stopped before a game was chosen."
lacks early.log "ROM c8"

# 10. Nothing was given to this app: --held says so and leaves, exit 0.
settle
RUYA_MOCK_APP=other "$player" --held --headless 5 > "$work/none.log" 2>&1 || fail "the player failed holding nothing"
has none.log "chip8: No CHIP-8 game was given to this app."

# 10b. Started by the console without a ROM (no mode; the mock's Launch with no ROM): the console
# never sends HeldChanged, so the player waits its bound (5 s), then asks the player, who says no.
settle
RUYA_MOCK_APP=other "$player" --headless 5 > "$work/default.log" 2>&1 &
player_pid=$!
wait_for default.log "waiting up to 5 s for the console to give one"
launch other ""
answer deny --app org.example.Other
finish default.log
has default.log "chip8: No CHIP-8 game was given to this app."
has default.log "chip8: No game was chosen, so there is nothing to play."
lacks default.log "ROM c8"
"$mock" fire ended 0 --app other > /dev/null 2>> "$work/mock.log" || fail "Fire ended (other) failed"

# 10c. Started by the console with a ROM that it grants late: the first ListRoms holds nothing, the
# mock's Launch binds the ROM afterwards and the console sends HeldChanged; the player reads the
# list again on the signal and plays, without asking the player (no request is waiting). The
# player's earlier picks end first (Fire ended), so it holds nothing when it starts.
"$mock" fire ended 0 > /dev/null 2>> "$work/mock.log" || fail "Fire ended (player) failed"
settle
"$player" --headless 60 > "$work/late.log" 2>&1 &
player_pid=$!
wait_for late.log "waiting up to 5 s for the console to give one"
launch player "$test_id"
wait_for late.log "ROM $test_id: 418 bytes"
finish late.log
has late.log "display hash: $hash60 after 60 frames"
lacks late.log "No game was chosen"
"$mock" fire ended 0 > /dev/null 2>> "$work/mock.log" || fail "Fire ended (player) failed"

# 11. Files that are not CHIP-8 programs: said in plain words, exit 0, nothing run.
launch player ""
for case in "$big_id|That game is too big for CHIP-8 (3584 bytes at most)." \
            "$empty_id|That game is empty." \
            "$pair_id|That is not a single CHIP-8 file, so it cannot be played."; do
    id=${case%%|*}
    say=${case#*|}
    settle
    "$player" --pick --headless 5 > "$work/refused.log" 2>&1 &
    player_pid=$!
    answer once "$id"
    finish refused.log
    has refused.log "chip8: $say"
    lacks refused.log "ROM c8"
done

# 12. The largest program there is (3584 bytes) is accepted and runs.
settle
"$player" --pick --headless 3 > "$work/exact.log" 2>&1 &
player_pid=$!
answer once "$exact_id"
finish exact.log
has exact.log "ROM $exact_id: 3584 bytes"
has exact.log "after 3 frames"

# 13. --rom PATH (what a .play port gets as ${rom}): the ROM from a file, or from an fd as
# /proc/self/fd/<n>, with no bus at all (the bus address points at nothing, and the player must not
# look at it). There is no record, so its state is named by the ROM's CRC-32 (22dd2fcb for the test ROM).
rom_state="$XDG_DATA_HOME/states/crc-22dd2fcb/resume"
DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent "$player" --rom "$work/test.ch8" --headless 60 > "$work/file.log" 2>&1 \
    || fail "the player failed with --rom <file>"
has file.log "ROM 22dd2fcb000000000000000000000000: 418 bytes"
has file.log "display hash: $hash60 after 60 frames"
has file.log "saved resume (quit)"
lacks file.log "Register"
lacks file.log "no system bus"
[ -s "$(data "$rom_state")" ] || fail "--rom saved nothing"
DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent "$player" --rom /proc/self/fd/3 --headless 0 3< "$work/test.ch8" \
    > "$work/fd.log" 2>&1 || fail "the player failed with --rom /proc/self/fd/3"
has fd.log "ROM 22dd2fcb000000000000000000000000: 418 bytes"
has fd.log "save: restored resume"
has fd.log "display hash: $hash60 after 0 frames"

# A file that is not there: one line on stderr, exit 1, nothing else on the log.
code=0
"$player" --rom "$work/missing.ch8" --headless 5 > "$work/missing.log" 2>&1 || code=$?
[ "$code" -eq 1 ] || fail "--rom <missing file> exited $code, not 1"
[ "$(wc -l < "$work/missing.log")" -eq 1 ] || fail "--rom <missing file> printed more than one line"
has missing.log "chip8: Cannot open $work/missing.ch8: No such file or directory."
# A file that is no program, the same way: exit 1 and the sentence of step 11.
code=0
"$player" --rom "$work/big.ch8" --headless 5 > "$work/bigrom.log" 2>&1 || code=$?
[ "$code" -eq 1 ] || fail "--rom <big file> exited $code, not 1"
has bigrom.log "chip8: That game is too big for CHIP-8 (3584 bytes at most)."
# --rom is one way to get the ROM: with --pick it is a wrong command line (exit 2).
code=0
"$player" --rom "$work/test.ch8" --pick --headless 5 > "$work/both.log" 2>&1 || code=$?
[ "$code" -eq 2 ] || fail "--rom with --pick exited $code, not 2"

echo "chip8 test: ok"
