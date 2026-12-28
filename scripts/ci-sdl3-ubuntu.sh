#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# CI's lint job (Ubuntu 24.04, as root): what the samples' `make test` needs there (RUY-2460). Ubuntu 24.04 has no
# package of SDL 3, which chip8 links, so it is built from the project's own release, pinned by its hash. The tests
# open no window and play no sound: no video or audio system is built in, only SDL's dummy ones.
#
#     sudo bash scripts/ci-sdl3-ubuntu.sh
set -euo pipefail

version=3.4.22
sha256=60311d7eb782ba4db8dcf29c01c25e04071973a464a31dd96016dcdbe3ec9427

apt-get update -q
apt-get install -y -q --no-install-recommends ca-certificates cmake curl dbus-daemon gcc libc6-dev libsystemd-dev make \
    ninja-build pkg-config
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/sdl.tar.gz" \
    "https://github.com/libsdl-org/SDL/releases/download/release-$version/SDL3-$version.tar.gz"
echo "$sha256  $work/sdl.tar.gz" | sha256sum -c -
mkdir "$work/src"
tar -xzf "$work/sdl.tar.gz" -C "$work/src" --strip-components=1
cmake -S "$work/src" -B "$work/build" -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
    -DSDL_UNIX_CONSOLE_BUILD=ON -DSDL_STATIC=OFF -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF >"$work/configure.log" \
    || { cat "$work/configure.log" >&2; exit 1; }
cmake --build "$work/build"
cmake --install "$work/build" >/dev/null
ldconfig
echo "ci-sdl3-ubuntu: SDL $(pkg-config --modversion sdl3)"
