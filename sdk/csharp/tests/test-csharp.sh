#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# The test of Ruya.cs and of the examples of docs/developers/engines.md. Linux with a .NET 10 SDK, a C compiler,
# make, binutils, Python 3, rustc, dbus-daemon, dbus-run-session, dbus-send and libsystemd.so.0. The ROMs are
# played against the developer mock, $RUYA_PLATFORM_MOCK, else the one cargo built in this repository:
#     (cd services && cargo build -p ruya-platform --features dev-mock --bin ruya-platform-mock)
# Everything it builds goes into sdk/build.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
sdk=$(cd "$here/../.." && pwd)
repo=$(cd "$sdk/.." && pwd)
mock=${RUYA_PLATFORM_MOCK:-${CARGO_TARGET_DIR:-$repo/services/target}/debug/ruya-platform-mock}

fail() {
    echo "ruya-csharp test: FAILED: $*" >&2
    exit 1
}
[ -x "$mock" ] || fail "no Platform mock at $mock: build it, or set RUYA_PLATFORM_MOCK"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset LD_LIBRARY_PATH

make -C "$sdk" all
out=$sdk/build/csharp
cd "$here" # global.json names the SDK
# Unity's C# and framework first, then the runtime the test runs on.
dotnet build netstandard/Ruya.NetStandard.csproj -c Release --artifacts-path "$out" --nologo
dotnet build Tests.csproj -c Release --artifacts-path "$out" --nologo
tests="$out/bin/Tests/release/Tests.dll"

python3 check.py bindings "$sdk/build/libruya.so"
python3 check.py layout "$work" > "$work/layout.txt"
dotnet "$tests" layout "$work/layout.txt"

# No library, a file that is none, and one without any call.
dotnet "$tests" absent
mkdir "$work/broken" "$work/empty" "$work/old" "$work/old-rom"
echo "not a library" > "$work/broken/libruya.so"
LD_LIBRARY_PATH="$work/broken" dotnet "$tests" absent
cc -shared -fPIC -o "$work/empty/libruya.so" -x c /dev/null
LD_LIBRARY_PATH="$work/empty" dotnet "$tests" absent
cc -shared -fPIC -Wall -Wextra -Werror -o "$work/old/libruya.so" stub.c
LD_LIBRARY_PATH="$work/old" dotnet "$tests" old
cc -shared -fPIC -Wall -Wextra -Werror -DSTUB_ROM -o "$work/old-rom/libruya.so" stub.c
LD_LIBRARY_PATH="$work/old-rom" dotnet "$tests" old-rom
status=0
dotnet "$tests" sigterm-alone || status=$?
[ "$status" = 143 ] || fail "without the library a SIGTERM ended the program with $status, not 143"

export LD_LIBRARY_PATH="$sdk/build"
mkdir "$work/saves"
XDG_DATA_HOME="$work/saves" dotnet "$tests" saves
# Close app is a SIGTERM: a game that takes it and disposes keeps the last save.
mkdir "$work/term"
XDG_DATA_HOME="$work/term" dotnet "$tests" term
XDG_DATA_HOME="$work/term" dotnet "$tests" term-check
# The same with Lifecycle, whose Saved waits for the writes.
mkdir "$work/stop"
XDG_DATA_HOME="$work/stop" dotnet "$tests" stop
XDG_DATA_HOME="$work/stop" dotnet "$tests" term-check
XDG_DATA_HOME="$work/no-such-folder" dotnet "$tests" nodata

# The private bus with the console's fd limit, as the sample rom-reader uses it.
dbus-run-session --config-file="$repo/samples/rom-reader/tests/bus.conf" -- \
    sh "$here/session.sh" "$mock" "$tests" "$work"

# The chapter's code, as it stands there.
block() {
    awk -v open="\`\`\`$1" '$0 == open { on = 1; next } on && $0 == "```" { exit } on' \
        "$repo/docs/developers/engines.md"
}
# The C# block is tests/Example.cs, which the .NET Standard project compiled above.
block csharp | diff - Example.cs || fail "the C# block of engines.md is not tests/Example.cs"
block python > "$work/line.py"
block rust > "$work/line.rs"
[ -s "$work/line.py" ] && [ -s "$work/line.rs" ] || fail "engines.md has no python or no rust block"
mkdir "$work/python" "$work/rust"
said=$(XDG_DATA_HOME="$work/python" python3 "$work/line.py")
[ "$said" = 0 ] || fail "the Python line said '$said', not 0"
rustc -L "$sdk/build" -o "$work/line" "$work/line.rs"
said=$(XDG_DATA_HOME="$work/rust" "$work/line")
[ "$said" = 0 ] || fail "the Rust line said '$said', not 0"

echo "ruya-csharp test: ok"
