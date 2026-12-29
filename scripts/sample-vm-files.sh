#!/bin/bash
# SPDX-License-Identifier: MIT
#
# The binaries the VM checks need on the guest (RUY-1531): samples/rom-reader (vm-platform-check.sh rom-reader, RUY-1308),
# samples/chip8 (RUY-1315, its VM mode is RUY-1534) and, for vm-input-check.sh seat (RUY-2299), the SDK's libruya.so and
# samples/two-players. The image has no compiler, so they are built here. scripts/vm-queue.ps1 copies them to /root/, where
# the checks find them. Run it in Fedora 44 (WSL: FedoraLinux-44), from the repo root:
#
#     bash scripts/sample-vm-files.sh
#
# Needs make, a C compiler (CC, default cc), pkg-config and the development files of libsystemd (rom-reader)
# and SDL3 (chip8, two-players): dnf install gcc make pkgconf-pkg-config systemd-devel SDL3-devel.
# Writes each to output/sample-vm/, with a <file>.sources list of what it was built from (the queue refuses a file whose
# sources have changed since, RUY-2168), and runs `make clean` in their folders, so `git status` stays clean. A missing
# tool or a failed build prints one line saying why and exits 1: the queue then finds no binary and the check says SKIPPED
# (it never fails). None is committed.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/scripts/lib-samples.sh"
out="$root/output/sample-vm"

die() { echo "sample-vm-files: $*" >&2; exit 1; }

for tool in make pkg-config "${CC:-cc}"; do
    command -v "$tool" >/dev/null 2>&1 || die "no $tool (dnf install gcc make pkgconf-pkg-config systemd-devel SDL3-devel): nothing is built"
done
for module in libsystemd sdl3; do
    pkg-config --exists "$module" || die "pkg-config finds no $module (dnf install systemd-devel SDL3-devel): nothing is built"
done

clean() { for d in samples/rom-reader samples/chip8 sdk samples/two-players; do make -C "$root/$d" clean >/dev/null 2>&1; done; }
trap clean EXIT

# build <name> <folder> <make target> <the file it makes there> <source file or folder>...: output/sample-vm/<name>
build() {
    local name=$1 folder=$2 target=$3 file=$4
    shift 4
    rm -f "$out/$name" "$out/$name.sources"
    make -C "$root/$folder" "$target" >"$out/$name.build.log" 2>&1 || die "make -C $folder $target failed (see $out/$name.build.log)"
    [ -x "$root/$folder/$file" ] || die "$folder built no $file"
    cp "$root/$folder/$file" "$out/$name"
    rm -f "$out/$name.build.log"
    make -C "$root/$folder" clean >/dev/null 2>&1
    samples_stamp "$root" "$out/$name" "$@" scripts/lib-samples.sh scripts/sample-vm-files.sh || die "no list of the sources of $name"
    echo "sample-vm-files: $out/$name ($(wc -c < "$out/$name") bytes)"
}

mkdir -p "$out"
roms="sdk/ruya-roms.c sdk/ruya-roms.h sdk/ruya-bus.c sdk/ruya-bus.h"
# shellcheck disable=SC2086
build rom-reader samples/rom-reader rom-reader rom-reader samples/rom-reader $roms
# shellcheck disable=SC2086
build chip8 samples/chip8 chip8 chip8 samples/chip8 $roms sdk/ruya-lifecycle.c sdk/ruya-lifecycle.h samples/common/ask-replace.c samples/common/ask-replace.h sdk/ruya-saves.c sdk/ruya-saves.h
# shellcheck disable=SC2046
build libruya.so sdk all build/libruya.so sdk/Makefile sdk/VERSION sdk/ruya.map $(cd "$root" && ls sdk/ruya-*.c sdk/ruya-*.h)
build two-players samples/two-players two-players two-players samples/two-players sdk/ruya-input.c sdk/ruya-input.h sdk/ruya-players.c sdk/ruya-players.h sdk/ruya-bus.c sdk/ruya-bus.h
