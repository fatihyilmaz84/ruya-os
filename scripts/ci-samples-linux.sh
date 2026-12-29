#!/bin/bash
# SPDX-License-Identifier: MIT
#
# CI "samples" job (RUY-822): compile the .play samples (RUY-1946: hello-recomp too), build each .play.zip with the real
# ruya-pack and inspect it; then (RUY-158) the Platform conformance run against the developer mock
# with its self-test, platform-demo's `make test` against the mock, and the same test with no mock
# (it must fail and say why); (RUY-1308) rom-reader's `make test-libraries` (the
# reader and a client on libdbus and one on QtDBus against the mock) and the same with no mock; (RUY-1315) chip8's `make test` (the CHIP-8
# core's test, then the player headless against the mock) and the same with no mock; (RUY-2205, RUY-2457) `make test` of the SDK
# and hello-game; (RUY-2299) `make test` of two-players. Run it in
# Fedora 44 (the CI container, or WSL: FedoraLinux-44):
#
#     bash scripts/ci-samples-linux.sh
#
# It installs nothing. Packages (the same line as the `samples` job in .github/workflows/ci.yml):
#     gcc SDL3-devel pkgconf-pkg-config mingw64-gcc mingw32-gcc cargo rust findutils make
#     systemd-devel dbus-daemon dbus-devel qt6-qtbase-devel gcc-c++ python3
# CARGO_TARGET_DIR overrides where ruya-pack, the mock and the runner are built (default:
# services/target-samples).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/scripts/lib-samples.sh"

samples_build_pack "$root" || exit 1

# Warnings fail here; a developer's plain ./build.sh keeps its defaults.
export CC="${CC:-cc} -Werror"
# The Windows build.sh quotes $MINGW_CC and $MINGW_CC32 as one word each, so -Werror goes in a tiny
# wrapper per compiler.
wrap=$(mktemp -d)
# The build outputs go on exit (lib-samples.sh).
clean() {
    rm -rf "$wrap"
    samples_clean_outputs "$root" hello-play-native hello-play-wine hello-recomp
}
trap clean EXIT
for w in "mingw-gcc:${MINGW_CC:-x86_64-w64-mingw32-gcc}" "mingw32-gcc:${MINGW_CC32:-i686-w64-mingw32-gcc}"; do
    printf '#!/bin/sh
exec %s -Werror "$@"
' "${w#*:}" > "$wrap/${w%%:*}"
    chmod +x "$wrap/${w%%:*}"
done
export MINGW_CC="$wrap/mingw-gcc" MINGW_CC32="$wrap/mingw32-gcc"

fail=0
summary=""
for s in hello-play-native hello-play-wine hello-recomp; do
    dir="$root/samples/$s"
    zip="$dir/$s.play.zip"
    rm -f "$zip"
    # The build scripts exit 0 without ruya-pack; the zip check below catches that.
    if ! sh "$dir/build.sh"; then
        summary="$summary$s: FAILED (build.sh)\n"; fail=1; continue
    fi
    if [ ! -s "$zip" ]; then
        summary="$summary$s: FAILED (no zip)\n"; fail=1; continue
    fi
    summary="$summary$s: $(wc -c < "$zip") bytes, inspect ok\n"
done

# RUY-158: conformance.sh builds the mock into $CARGO_TARGET_DIR (lib-samples.sh exported it),
# where platform-demo's test finds it.
if bash "$root/scripts/conformance.sh" --self-test; then
    summary="${summary}conformance: passed, self-test ok\n"
else
    summary="${summary}conformance: FAILED\n"; fail=1
fi
if make -C "$root/samples/platform-demo" test; then
    summary="${summary}platform-demo: make test ok\n"
else
    summary="${summary}platform-demo: FAILED (make test)\n"; fail=1
fi
# With no mock the test must fail and say what is missing.
if absent=$(RUYA_PLATFORM_MOCK=/nonexistent/ruya-platform-mock make -C "$root/samples/platform-demo" test 2>&1); then
    summary="${summary}platform-demo: FAILED (make test passed with no mock)\n"; fail=1
elif printf '%s\n' "$absent" | grep -q "no Platform mock at /nonexistent/ruya-platform-mock"; then
    summary="${summary}platform-demo: with no mock it fails and says so\n"
else
    summary="${summary}platform-demo: FAILED (no readable message with no mock)\n"; fail=1
    printf '%s\n' "$absent"
fi
make -C "$root/samples/platform-demo" clean > /dev/null

# RUY-1308: the ROM door's sample, against the same mock; test-libraries is `test` with the clients
# of libdbus and QtDBus (RUY-2164, ADR-048 A34).
if make -C "$root/samples/rom-reader" test-libraries; then
    summary="${summary}rom-reader: make test-libraries ok\n"
else
    summary="${summary}rom-reader: FAILED (make test-libraries)\n"; fail=1
fi
# With no mock the test must fail and say what is missing.
if absent=$(RUYA_PLATFORM_MOCK=/nonexistent/ruya-platform-mock make -C "$root/samples/rom-reader" test 2>&1); then
    summary="${summary}rom-reader: FAILED (make test passed with no mock)\n"; fail=1
elif printf '%s\n' "$absent" | grep -q "no Platform mock at /nonexistent/ruya-platform-mock"; then
    summary="${summary}rom-reader: with no mock it fails and says so\n"
else
    summary="${summary}rom-reader: FAILED (no readable message with no mock)\n"; fail=1
    printf '%s\n' "$absent"
fi
make -C "$root/samples/rom-reader" clean > /dev/null

# RUY-2205, RUY-2457: the SDK (its symbols and version, the saves library's kill, fault and case-file tests, the ROM
# helper's test), then the two samples built on the saves library (hello-game here, chip8 below).
if make -C "$root/sdk" test; then
    summary="${summary}sdk: make test ok\n"
else
    summary="${summary}sdk: FAILED (make test)\n"; fail=1
fi
# The door parts compile on Windows too (ADR-072 point 6); no runner here can start the program.
if make -C "$root/sdk" windows; then
    summary="${summary}sdk: make windows ok\n"
else
    summary="${summary}sdk: FAILED (make windows)\n"; fail=1
fi
make -C "$root/sdk" clean > /dev/null
# test-window needs SDL 3.
if make -C "$root/samples/hello-game" test test-window; then
    summary="${summary}hello-game: make test test-window ok\n"
else
    summary="${summary}hello-game: FAILED (make test test-window)\n"; fail=1
fi
make -C "$root/samples/hello-game" clean > /dev/null

# RUY-2299, RUY-2366: a game for one to four, on SDL's dummy screen with controllers that SDL makes itself, then against
# the same mock.
if make -C "$root/samples/two-players" test; then
    summary="${summary}two-players: make test ok\n"
else
    summary="${summary}two-players: FAILED (make test)\n"; fail=1
fi
# With no mock the test must fail and say what is missing.
if absent=$(RUYA_PLATFORM_MOCK=/nonexistent/ruya-platform-mock make -C "$root/samples/two-players" test 2>&1); then
    summary="${summary}two-players: FAILED (make test passed with no mock)\n"; fail=1
elif printf '%s\n' "$absent" | grep -q "no Platform mock at /nonexistent/ruya-platform-mock"; then
    summary="${summary}two-players: with no mock it fails and says so\n"
else
    summary="${summary}two-players: FAILED (no readable message with no mock)\n"; fail=1
    printf '%s\n' "$absent"
fi
make -C "$root/samples/two-players" clean > /dev/null

# RUY-1315: the CHIP-8 emulator, which plays a ROM it gets through the same door.
if make -C "$root/samples/chip8" test; then
    summary="${summary}chip8: make test ok\n"
else
    summary="${summary}chip8: FAILED (make test)\n"; fail=1
fi
# With no mock the test must fail and say what is missing.
if absent=$(RUYA_PLATFORM_MOCK=/nonexistent/ruya-platform-mock make -C "$root/samples/chip8" test 2>&1); then
    summary="${summary}chip8: FAILED (make test passed with no mock)\n"; fail=1
elif printf '%s\n' "$absent" | grep -q "no Platform mock at /nonexistent/ruya-platform-mock"; then
    summary="${summary}chip8: with no mock it fails and says so\n"
else
    summary="${summary}chip8: FAILED (no readable message with no mock)\n"; fail=1
    printf '%s\n' "$absent"
fi
make -C "$root/samples/chip8" clean > /dev/null

echo "== ci-samples summary =="
printf '%b' "$summary"
exit $fail
