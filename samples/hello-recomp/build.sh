#!/bin/sh
# SPDX-License-Identifier: CC0-1.0
#
# Builds the local-port sample: builds the CHIP-8 player with ../chip8's Makefile (no copy of it) into
# package/payload/chip8, then, when ruya-pack is on the PATH (or RUYA_PACK names it), writes
# play.files and the zip. The package holds no ROM: the player's own copy comes from the console
# (`requires.rom`, `${rom}`). Needs a C compiler, SDL3 and systemd development files (Fedora:
# gcc SDL3-devel systemd-devel pkgconf).
#
#     ./build.sh                     # compile, then build hello-recomp.play.zip
#     ./build.sh --payload-only      # compile only
set -eu

here=$(cd "$(dirname "$0")" && pwd)
chip8="$here/../chip8"
payload="$here/package/payload"

mkdir -p "$payload"
# The player's own Makefile rule (sources, flags, pkg-config): one place for how chip8 is built.
make -C "$chip8" chip8
install -Dm755 "$chip8/chip8" "$payload/chip8"
echo "built $payload/chip8"

[ "${1:-}" = "--payload-only" ] && exit 0

pack=${RUYA_PACK:-ruya-pack}
if ! command -v "$pack" >/dev/null 2>&1; then
    echo "ruya-pack not found: set RUYA_PACK or put it on the PATH to build the zip" >&2
    exit 0
fi
"$pack" build "$here/package" -o "$here/hello-recomp.play.zip"
"$pack" inspect "$here/hello-recomp.play.zip"
