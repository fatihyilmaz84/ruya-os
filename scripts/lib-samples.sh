# SPDX-License-Identifier: MIT
#
# Shared by scripts/ci-samples-linux.sh, scripts/play-vm-files.sh (RUY-860) and scripts/sample-vm-files.sh: building
# ruya-pack, removing the .play samples' build outputs again, and the stamp of a file for the VM queue. Source it; it
# sets nothing by itself.
#     . "$(dirname "$0")/lib-samples.sh"

# samples_build_pack <repo root>: builds ruya-pack (release) into $CARGO_TARGET_DIR (default
# <root>/services/target-samples) and exports RUYA_PACK, the path of the binary.
samples_build_pack() {
    local root=$1
    export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/services/target-samples}"
    (cd "$root/services" && cargo build -p ruya-pack --locked --release) || return 1
    export RUYA_PACK="$CARGO_TARGET_DIR/release/ruya-pack"
    [ -x "$RUYA_PACK" ] || { echo "samples: $RUYA_PACK was not built" >&2; return 1; }
}

# samples_clean_outputs <repo root> <sample>...: the build outputs of the samples (all git-ignored).
# Left in place they fail ruya-pack's samples test.
samples_clean_outputs() {
    local root=$1 s p
    shift
    for s in "$@"; do
        p="$root/samples/$s"
        rm -rf "$p/package/payload" "$p/package/play.files" "$p/package/play.sig" "$p/$s.play.zip"
    done
}

# samples_stamp <repo root> <built file> <source file or folder under the root>...: writes <built file>.sources, a
# sha256sum list of what it was built from. vm-queue-lib.ps1's Get-VmFileProblem compares the list with the checkout
# before the VM boots (RUY-2168). Call it when the build outputs are gone from the source folders.
samples_stamp() {
    local root=$1 built=$2 list
    shift 2
    list=$(set -o pipefail; cd "$root" && find "$@" -type f -print0 | sort -zu | xargs -0r sha256sum) && [ -n "$list" ] \
        || { echo "samples: no list of what $built was built from" >&2; return 1; }
    printf '%s\n' "$list" > "$built.sources"
}

# samples_pack_sources <repo root>: what ruya-pack was built from, one path under the root per line: the files cargo
# itself lists beside the binary (the crates' sources and what they build in), each crate's manifest, the lock file
# and the toolchain.
samples_pack_sources() {
    local root dep paths
    root=$(realpath "$1")
    dep=$(sed 's/^[^:]*: *//' "$RUYA_PACK.d") && [ -n "$dep" ] || { echo "samples: cargo wrote no $RUYA_PACK.d" >&2; return 1; }
    # shellcheck disable=SC2086
    paths=$(realpath --relative-to="$root" $dep) || return 1
    printf '%s\n' "$paths" services/Cargo.toml services/Cargo.lock rust-toolchain.toml
    sed -n 's|^\(services/[^/]*\)/.*|\1/Cargo.toml|p' <<<"$paths" | sort -u
}
