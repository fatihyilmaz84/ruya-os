#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# Builds the local-port sample: compiles the CHIP-8 player (../chip8/src, no copy of it) into
# package/payload/chip8, then, when ruya-pack is on the PATH (or RUYA_PACK names it), writes
# play.files and the zip. The package holds no ROM: the player's own copy comes from the console
# (`requires.rom`, `${rom}`). Needs a C compiler, SDL3 and systemd development files (Fedora:
# gcc SDL3-devel systemd-devel pkgconf).
#
#     ./build.sh                     # compile, then build hello-recomp.play.zip
#     ./build.sh --payload-only      # compile only
set -eu

here=$(cd "$(dirname "$0")" && pwd)
src="$here/../chip8/src"
payload="$here/package/payload"

mkdir -p "$payload"
# shellcheck disable=SC2046
${CC:-cc} -std=c11 -O2 -D_DEFAULT_SOURCE -Wall -Wextra \
    -o "$payload/chip8" "$src/main.c" "$src/door.c" "$src/chip8.c" "$src/save.c" \
    $(pkg-config --cflags --libs sdl3 libsystemd)
chmod 755 "$payload/chip8"
echo "built $payload/chip8"

[ "${1:-}" = "--payload-only" ] && exit 0

pack=${RUYA_PACK:-ruya-pack}
if ! command -v "$pack" >/dev/null 2>&1; then
    echo "ruya-pack not found: set RUYA_PACK or put it on the PATH to build the zip" >&2
    exit 0
fi
"$pack" build "$here/package" -o "$here/hello-recomp.play.zip"
"$pack" inspect "$here/hello-recomp.play.zip"
