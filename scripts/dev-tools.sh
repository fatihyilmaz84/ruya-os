#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# The two programs a game's developer runs on an ordinary Linux PC (ADR-072): ruya-pack and the Platform mock,
# ruya-platform-mock, with its ready scenarios (services/ruya-platform/scenarios). x86_64, one file each, linked
# statically with musl: they need no library and no minimum glibc of the PC, so there is no old distribution to
# build them on. Both crates and all they depend on are Rust, so nothing of C is compiled.
#
#     bash scripts/dev-tools.sh build <folder>    needs rustup's cargo, a C compiler to link with, and the target:
#                                                 rustup target add x86_64-unknown-linux-musl
#                                                 It replaces its own files there by name; all others stay.
#     bash scripts/dev-tools.sh check <folder>    starts both in clean Ubuntu 24.04 and Fedora 44 containers with no
#                                                 network (docker or podman; RUYA_CONTAINERS=<name> to choose)
#
# Fedora's own cargo has no musl target: on this project's PC, build inside docker.io/library/rust (docs/dev-setup.md).
# Never part of the image: image/build/98-guard.sh fails a build that has one of them.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
images=(docker.io/library/ubuntu:24.04 registry.fedoraproject.org/fedora:44)
target=x86_64-unknown-linux-musl

usage() { sed -n '9,14p' "$0" >&2; exit 2; }
die() { echo "dev-tools: $*" >&2; exit 1; }

build() {
    local out built bin program dynamic file
    # An absolute path: cargo runs in another folder. The new files are made beside it and moved in when all are good.
    mkdir -p "$1"
    out=$(cd "$1" && pwd)
    built=${CARGO_TARGET_DIR:-$root/services/target}
    # The service with the mock's feature must not compile in release: the image builds the whole workspace in
    # release, so it can never have the mock's way to find a caller by its pid (services/ruya-platform/src/main.rs).
    if said=$(cd "$root/services" && cargo check --release --locked --target "$target" -p ruya-platform \
        --features dev-mock --bin ruya-platform 2>&1); then
        die "a release build of ruya-platform with the feature dev-mock compiles"
    fi
    grep -q 'never released with the feature dev-mock' <<<"$said" || { echo "$said" >&2; die "ruya-platform failed for another reason"; }

    (cd "$root/services" && CARGO_PROFILE_RELEASE_STRIP=symbols cargo build --release --locked --target "$target" \
        -p ruya-pack -p ruya-platform --features ruya-platform/dev-mock --bin ruya-pack --bin ruya-platform-mock)
    new=$(mktemp -d "$(dirname "$out")/.dev-tools.XXXXXX")
    trap 'rm -rf "$new"' EXIT
    mkdir "$new/scenarios"
    for bin in ruya-pack ruya-platform-mock; do
        install -m755 "$built/$target/release/$bin" "$new/$bin"
        program=$(readelf -lW "$new/$bin")
        dynamic=$(readelf -dW "$new/$bin")
        if grep -q 'program interpreter' <<<"$program" || grep -q '(NEEDED)' <<<"$dynamic"; then
            die "$bin is not statically linked"
        fi
    done
    install -m644 "$root"/services/ruya-platform/scenarios/*.json "$new/scenarios/"
    # The caller's folder may hold files of their own: nothing in it is deleted, each of ours is replaced by its name.
    mkdir -p "$out/scenarios"
    for file in "$new"/ruya-* "$new"/scenarios/*.json; do
        mv -fT "$file" "$out/${file#"$new"/}"
    done
    ls -l "$out"
}

# In a clean container: a package made, signed and checked, and the mock's usage. (The mock serves on a bus, which
# a clean container has not: the samples' tests run it, scripts/lint-dev-docs.ps1 -Samples.)
inside='set -eu
cd "$(mktemp -d)"
if command -v cargo; then echo "not a clean container: it has cargo" >&2; exit 1; fi
/tools/ruya-pack init game --id com.example.game --name "My Game" >/dev/null
test -s game/play.json
/tools/ruya-pack keygen mine >/dev/null
test -s mine.key
/tools/ruya-platform-mock --help | grep -q "usage: ruya-platform-mock --scenario"
. /etc/os-release
echo "dev-tools: both start in $PRETTY_NAME"'

check() {
    local out engine image
    out=$(cd "$1" && pwd)
    engine=${RUYA_CONTAINERS:-$(command -v docker || command -v podman)} || die "no docker and no podman"
    for image in "${images[@]}"; do
        "$engine" pull -q "$image" >/dev/null || die "cannot get $image"
        "$engine" run --rm --network=none -v "$out:/tools:ro" "$image" sh -c "$inside" || die "a tool does not start in $image"
    done
}

[ $# -eq 2 ] || usage
case $1 in
    build) build "$2" ;;
    check) check "$2" ;;
    *) usage ;;
esac
