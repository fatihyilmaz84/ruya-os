#!/bin/bash
# SPDX-License-Identifier: MIT
#
# The binaries the platform VM checks need on the guest (RUY-1531): samples/rom-reader (vm-platform-check.sh
# rom-reader, RUY-1308) and samples/chip8 (RUY-1315, its VM mode is RUY-1534). The image has no compiler, so they are built
# here. scripts/vm-queue.ps1 copies them to /root/ (vm-platform-check.sh finds them there). Run it in Fedora 44 (WSL:
# FedoraLinux-44), from the repo root:
#
#     bash scripts/sample-vm-files.sh
#
# Needs make, a C compiler (CC, default cc), pkg-config and the development files of libsystemd (rom-reader and chip8)
# and SDL3 (chip8): dnf install gcc make pkgconf-pkg-config systemd-devel SDL3-devel.
# Writes output/sample-vm/rom-reader and output/sample-vm/chip8, each with a <file>.sources list of what it was built from
# (the queue refuses a file whose sources have changed since, RUY-2168), and runs `make clean` in both sample folders, so
# `git status` stays clean. A missing tool or a failed build prints one line saying why and exits 1: the queue then
# finds no binary and the check says SKIPPED (it never fails). Neither binary is committed.
set -u

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/scripts/lib-samples.sh"
out="$root/output/sample-vm"
samples="rom-reader chip8"

die() { echo "sample-vm-files: $*" >&2; exit 1; }

for tool in make pkg-config "${CC:-cc}"; do
    command -v "$tool" >/dev/null 2>&1 || die "no $tool (dnf install gcc make pkgconf-pkg-config systemd-devel SDL3-devel): nothing is built"
done
for module in libsystemd sdl3; do
    pkg-config --exists "$module" || die "pkg-config finds no $module (dnf install systemd-devel SDL3-devel): nothing is built"
done

clean() { for s in $samples; do make -C "$root/samples/$s" clean >/dev/null 2>&1; done; }
trap clean EXIT

mkdir -p "$out"
for s in $samples; do
    rm -f "$out/$s" "$out/$s.sources"
    make -C "$root/samples/$s" "$s" >"$out/$s.build.log" 2>&1 || die "make -C samples/$s $s failed (see $out/$s.build.log)"
    [ -x "$root/samples/$s/$s" ] || die "samples/$s built no $s"
    cp "$root/samples/$s/$s" "$out/$s"
    rm -f "$out/$s.build.log"
    make -C "$root/samples/$s" clean >/dev/null 2>&1
    # What each builds from outside its own folder: the SDK's ROM library; chip8 also the saves library and the
    # screen the samples share.
    library="sdk/ruya-roms.c sdk/ruya-roms.h sdk/ruya-bus.c sdk/ruya-bus.h"; [ "$s" != chip8 ] || library="$library samples/common/ask-replace.c samples/common/ask-replace.h sdk/ruya-saves.c sdk/ruya-saves.h"
    # shellcheck disable=SC2086
    samples_stamp "$root" "$out/$s" "samples/$s" $library scripts/lib-samples.sh scripts/sample-vm-files.sh || die "no list of the sources of $s"
    echo "sample-vm-files: $out/$s ($(wc -c < "$out/$s") bytes)"
done
