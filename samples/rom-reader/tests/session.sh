#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The steps of `make test`, inside the private bus of tests/run.sh: session.sh <sample> <mock>.
# The reader uses the system bus as on a console; here that is the private bus. The scenario's
# collection (tests/scenario.json) holds a cue set of three members, one of 20 tracks (21 members,
# more than the 16 fds libdbus and QtDBus take in one message), a cartridge and an .smc with a
# copier header; its bytes are text, never a ROM.
set -eu

here=$1
mock=$2
reader="$here/rom-reader"
work=$(mktemp -d)
mock_pid=
reader_pid=
cleanup() {
    [ -z "$reader_pid" ] || kill "$reader_pid" 2>/dev/null || true
    [ -z "$mock_pid" ] || kill "$mock_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

export DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS"
export XDG_RUNTIME_DIR="$work/run"
mkdir -m 0700 "$XDG_RUNTIME_DIR"
cue=0123456789abcdef0123456789abcdef
tracks=2020202020202020202020202020202a
smc=5bc05bc05bc05bc05bc05bc05bc05bc0

fail() {
    echo "rom-reader test: FAILED: $*" >&2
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

# finish <log>: waits for the reader and wants exit status 0.
finish() {
    code=0
    wait "$reader_pid" || code=$?
    reader_pid=
    [ "$code" -eq 0 ] || fail "the reader exited $code ($1)"
}

# launch <app>: the console starts the scenario app without a ROM (the mock's `launch`), so its pick
# is shown to the player at once; without a launch the console waits up to 8 s for one.
launch() {
    got=$("$mock" launch "$1" "" 2>> "$work/mock.log") || fail "the mock's launch failed ($1)"
    [ "$got" = ok ] || fail "Launch $1 answered '$got', not 'ok'"
}

sha1_of() {
    printf '%s' "$1" | sha1sum | cut -d' ' -f1
}

# 0. A wrong command line: the usage, exit 2.
code=0
"$reader" --pick > "$work/usage.log" 2>&1 || code=$?
[ "$code" -eq 2 ] || fail "a wrong command line exited $code, not 2"
has usage.log "usage: rom-reader [--held] | --pick <system>"

# 1. No service on the bus: the reader says so and exits 0.
"$reader" --pick psx > "$work/alone.log" 2>&1 || fail "the reader failed with no service"
has alone.log "no ROM: no Platform service, or no permission to talk to it"

# 2. The mock on the bus. The reader asks for a pick; the player picks the cue set, only this time.
"$mock" --scenario "$here/tests/scenario.json" --state "$work/state" 2> "$work/mock.log" &
mock_pid=$!
"$mock" wait 10 2>> "$work/mock.log" || fail "the mock did not start"
launch ""
"$reader" --pick psx > "$work/pick.log" 2>&1 &
reader_pid=$!
wait_for pick.log "asking for a ROM of psx"
answer=$("$mock" answer once "$cue" 2>> "$work/mock.log") || fail "the mock could not answer"
[ "$answer" = ok ] || fail "AnswerAccess answered '$answer', not 'ok'"
finish pick.log
has pick.log "entry $cue: Mock Disc (psx), 3 members"
has pick.log "member Mock Disc.cue: "
has pick.log "member Mock Disc (Track 1).bin: 10 bytes, sha1 $(sha1_of "data track")"
has pick.log "member Mock Disc (Track 2).bin: 11 bytes, sha1 $(sha1_of "audio track")"
# The record's hash is the primary's: the data track, not the cue.
has pick.log "the record's sha1 is Mock Disc (Track 1).bin's"
# The path to open is the cue's link (the first member), never the primary data track's.
grep -qE "^open this: $XDG_RUNTIME_DIR/ruya-roms/$cue\.[0-9]+\.1/Mock Disc\.cue\$" "$work/pick.log" || fail "the path to open is not the cue's link"
has pick.log "through the folder: Mock Disc (Track 2).bin reads as its fd"
# It has a cover (the scenario's "art"): OpenRomArt gives those bytes.
has pick.log "OpenRomArt: ok, 1 of 1 covers"
has pick.log "box art $cue: 15 bytes, sha1 $(sha1_of "Mock Disc cover")"
has pick.log "done"
# Done with the set, it took the folder away again.
has pick.log "closed: the folder is removed"
[ -z "$(ls "$XDG_RUNTIME_DIR/ruya-roms")" ] || fail "a folder is left after the reader"

# 3. The same instance holds the set this time (a new process of it did not pick it): --held reads it without asking.
"$reader" --held > "$work/held.log" 2>&1 || fail "the reader failed reading what it holds"
has held.log "entry $cue: Mock Disc (psx), 3 members"
has held.log "member Mock Disc (Track 1).bin: 10 bytes, sha1 $(sha1_of "data track")"
has held.log "done"

# 3b. The cover's token stays until a new cover comes (the mock's deliver-cover, as the console's
# cover fetch stores one): the record then has another token, and OpenRomArt serves that cover.
token=$(grep -o 'token [0-9a-z]*' "$work/held.log") || fail "no box art token in held.log"
grep -qF "$token" "$work/pick.log" || fail "the token changed without a new cover"
cover=$("$mock" deliver-cover "$cue" 2>> "$work/mock.log") || fail "the mock could not deliver a cover"
[ "$cover" = ok ] || fail "DeliverCover answered '$cover', not 'ok'"
# No argument is --held: what the console and the Flatpak manifest run.
"$reader" > "$work/cover.log" 2>&1 || fail "the reader failed after a new cover"
has cover.log "entry $cue: Mock Disc (psx), 3 members"
has cover.log "box art $cue: 15 bytes, sha1 $(sha1_of "Mock Disc cover")"
if grep -qF "$token" "$work/cover.log"; then fail "the new cover kept the old token"; fi

# 3c. A dump behind a copier header: the record's hash is of the bytes after it, the fd the whole file.
launch snes
RUYA_MOCK_APP=snes "$reader" --pick snes > "$work/smc.log" 2>&1 &
reader_pid=$!
wait_for smc.log "asking for a ROM of snes"
answer=$("$mock" answer once "$smc" --app org.example.Snes 2>> "$work/mock.log") || fail "the mock could not answer"
[ "$answer" = ok ] || fail "AnswerAccess of the .smc answered '$answer', not 'ok'"
finish smc.log
has smc.log "the dump starts after a header of 512 bytes"
dump=$(head -c 1024 /dev/zero | tr '\0' d)
has smc.log "member Mock Headered.smc: 1536 bytes, sha1 $(sha1_of "$dump")"
has smc.log "the record's sha1 is Mock Headered.smc's"
if grep -qF "header of" "$work/pick.log"; then fail "a set has a header"; fi

# 3d. A cue with 20 tracks is one entry and comes whole in one reply.
launch tracks
RUYA_MOCK_APP=tracks "$reader" --pick psx > "$work/tracks.log" 2>&1 &
reader_pid=$!
wait_for tracks.log "asking for a ROM of psx"
answer=$("$mock" answer once "$tracks" --app org.example.Tracks 2>> "$work/mock.log") || fail "the mock could not answer"
[ "$answer" = ok ] || fail "AnswerAccess of the 20 tracks answered '$answer', not 'ok'"
finish tracks.log
has tracks.log "entry $tracks: Mock Tracks (psx), 21 members"
has tracks.log "member Mock Tracks (Track 20).bin: 8 bytes, sha1 $(sha1_of "track 20")"
has tracks.log "through the folder: Mock Tracks (Track 20).bin reads as its fd"

# 3e. The same set for an app on libdbus or QtDBus (make test-libraries): asked for 16 fds, the
# status, and the app is still on the bus for its next call; with its limit raised, the whole set.
if [ -n "${RUYA_TEST_LIBRARIES:-}" ]; then
    for library in libdbus qtdbus; do
        sleep 2 # the instance's budget: a burst of 10 calls, then 2 a second
        RUYA_MOCK_APP=tracks timeout 30 "$here/bus-$library" "$tracks" > "$work/$library.log" 2>&1 || fail "the $library client failed ($?)"
        has "$library.log" "OpenRom 16: too-many-fds, 0 fds"
        has "$library.log" "OpenRom 128: ok, 21 fds"
        has "$library.log" "on the bus: yes"
    done
    # What the raise is for: libdbus drops the connection at a reply with more fds than it takes.
    RUYA_MOCK_APP=tracks timeout 30 "$here/bus-libdbus" "$tracks" cut > "$work/cut.log" 2>&1 || fail "the libdbus client failed ($?)"
    has cut.log "OpenRom 128: org.freedesktop.DBus.Error."
    has cut.log "on the bus: no"
fi

# 3f. ruya-roms' other questions to the door: a port asks for its game by hash, not the first of its dumps (the door
# checks the answer against them), and then holds it.
cart=fedcba9876543210fedcba9876543210
launch port
RUYA_MOCK_APP=port "$here/library-calls" hash nes "$(sha1_of "another dump")" "$(sha1_of cart | tr a-f A-F)" > "$work/hash.log" 2>&1 &
reader_pid=$!
answer=$("$mock" answer once "$cart" --app org.example.Port 2>> "$work/mock.log") || fail "the mock could not answer"
[ "$answer" = ok ] || fail "AnswerAccess of the hash answered '$answer', not 'ok'"
finish hash.log
has hash.log "rom $cart nes sha1 $(sha1_of cart) reads 4 bytes"
RUYA_MOCK_APP=port "$here/library-calls" hash nes "$(sha1_of cart)" > "$work/hash2.log" 2>&1 || fail "the held ROM was not found by its hash"
has hash2.log "rom $cart nes"

# 3g. An app with a list of its own: nothing without the player's yes, then a system, then everything.
launch shelf
if RUYA_MOCK_APP=shelf "$here/library-calls" list psx > "$work/list0.log" 2>&1; then fail "a list came without a yes"; fi
has list0.log "no answer: Permission denied"
for scope in psx all; do
    RUYA_MOCK_APP=shelf "$here/library-calls" ask-list $scope > "$work/list-$scope.log" 2>&1 &
    reader_pid=$!
    answer=$("$mock" answer once --app org.example.Shelf 2>> "$work/mock.log") || fail "the mock could not answer"
    [ "$answer" = ok ] || fail "AnswerAccess of the list of $scope answered '$answer', not 'ok'"
    finish list-$scope.log
done
has list-psx.log "2 ROMs"
has list-psx.log "rom $cue psx sha1 $(sha1_of "data track") Mock Disc, 3 members"
has list-psx.log "rom $tracks psx"
has list-all.log "4 ROMs"
has list-all.log "rom $cart nes sha1 $(sha1_of cart)"
has list-all.log "rom $smc snes"

# 4. Without permission: another app asks, the player says no. It exits 0 with no ROM.
launch other
RUYA_MOCK_APP=other "$reader" --pick nes > "$work/deny.log" 2>&1 &
reader_pid=$!
wait_for deny.log "asking for a ROM of nes"
answer=$("$mock" answer deny --app org.example.Other 2>> "$work/mock.log") || fail "the mock could not answer"
[ "$answer" = ok ] || fail "AnswerAccess deny answered '$answer', not 'ok'"
finish deny.log
has deny.log "no ROM: none was given"
if grep -qF "entry " "$work/deny.log"; then fail "the reader opened a ROM it was not given"; fi

# 5. That app holds nothing: --held ends once the console's 8 s to name the ROM are over.
RUYA_MOCK_APP=other "$reader" --held > "$work/none.log" 2>&1 || fail "the reader failed holding nothing"
has none.log "no ROM: none was given to this program"

echo "rom-reader test: ok"
