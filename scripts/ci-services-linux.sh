#!/usr/bin/env bash
# RUY-2192: the tests of CI's `services` job on Linux, before a push. `dev.ps1 test`
# runs them on Windows only, where a test can depend on what Linux does not give (the folder order of a disk
# turned train 15 red on GitHub).
#
# Run from WSL, at the repository root (or a worktree):   bash scripts/ci-services-linux.sh
# It tests the commit RUYA_CI_COMMIT (push-main.ps1 sets it), else HEAD: `git archive` into a folder of this WSL
# distribution under /var/tmp, never on /mnt, so uncommitted changes are not in it. No downloads: every
# container runs with --network=none and cargo with --offline. The toolchain and most crates come from the image
# localhost/ruyaos-cache:services-build (scripts/build.sh tags it), the others from this PC's cargo cache
# (RUYA_CI_CARGO_HOME, a .cargo folder as WSL sees it). The tests run as uid 1000 (some refuse root). The work
# folder (source, crates and the build, without debug info) is removed when the script ends, also after a failure.
# A passing run writes output/last-green-linux-services.txt (commit, tree, time) for push-main.ps1.
# Exit codes: 0 passed, 10 red, 3 an image or disk build runs, 4 the set-up or a container failed (also a full
# disk or a compiler the kernel killed), 5 podman is missing, 6 the image is missing, 7 a crate is missing
# offline; push-main.ps1 refuses the push only on 10, and warns on every other code but 0.
# The whole output is in output/ci-services-linux.log; the summary on stdout is at most 15 lines.
set -uo pipefail

# Every `run:` line of CI's services job is one of these, so that the two cannot drift apart
# (scripts/lint-ci-lines.ps1 compares them): the one that runs here, and the ones that do not, with why.
ci_test='cargo test --features ruya-platform/dev-mock --locked'
ci_not_here=(
    'rustup toolchain install'  # the image brings its own Rust
    'sudo apt-get update && sudo apt-get install -y --no-install-recommends libflatpak-dev'  # the image has flatpak-devel
    'cargo fmt --check'  # no rustfmt in the image; dev.ps1 test runs it
    'cargo clippy --all-targets --features ruya-platform/dev-mock --locked -- -D warnings'  # no clippy in the image; dev.ps1 test runs it (for Linux without ruya-romfetch)
    'pwsh -NoProfile -File ../scripts/lint-dev-docs.ps1 -ApisJson ../output/apis.json'  # no pwsh in the image; dev.ps1 test runs the coverage
    'cargo run --locked -q -p ruya-platform --features dev-mock --bin ruya-platform-conformance -- coverage --apis ../output/apis.json'  # needs the line above
)

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
image=localhost/ruyaos-cache:services-build
log="$repo/output/ci-services-linux.log"
mkdir -p "$repo/output"
: >"$log"

say() { echo "CI-SERVICES-LINUX: $*"; }
could_not() { # <exit code> <why>
    say "COULD NOT RUN: $2 (log: $log)"
    exit "$1"
}

command -v podman >/dev/null 2>&1 || could_not 5 "podman is not available"
if bash "$repo/scripts/linux-bash.sh" builds >/dev/null; then could_not 3 "an image or disk build runs in this WSL; try again when it ends"; fi
podman image exists "$image" || could_not 6 "no image $image (scripts/build.sh makes it)"

# A worktree's .git names its git folder with a Windows path, which git in WSL cannot follow by itself.
git_at=(-C "$repo")
if [ -f "$repo/.git" ]; then
    dir=$(sed -n 's/^gitdir: //p' "$repo/.git" | tr -d '\r')
    case "$dir" in [A-Za-z]:*) dir=$(wslpath -u "$dir") ;; esac
    git_at=(--git-dir="$dir")
fi
repo_git() { git -c safe.directory='*' "${git_at[@]}" "$@"; }
commit=${RUYA_CI_COMMIT:-$(repo_git rev-parse HEAD)}
tree=$(repo_git rev-parse "$commit^{tree}") || could_not 4 "git does not know the commit '$commit'"

# The one folder this run removes: the one it made itself.
work=$(mktemp -d /var/tmp/ruya-ci-services.XXXXXX) || could_not 4 "no work folder under /var/tmp"
container="ruya-ci-services-$$"
cleanup() {
    podman rm -f "$container" >/dev/null 2>&1
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 4' HUP INT TERM

started=$SECONDS
mkdir "$work/src" && repo_git archive "$commit" | tar -x -C "$work/src" || could_not 4 "git archive of $commit failed"

# Prepare, as the container's root: the image's cargo folder, this PC's newer registry files over it (crates the
# image does not have), and everything owned by the user that runs the tests.
mounts=(-v "$work":/work:Z)
crates="the image's only (RUYA_CI_CARGO_HOME names no cargo folder)"
for part in cache index; do
    if [ -n "${RUYA_CI_CARGO_HOME:-}" ] && [ -d "$RUYA_CI_CARGO_HOME/registry/$part" ]; then
        mounts+=(-v "$RUYA_CI_CARGO_HOME/registry/$part":/host/$part:ro)
        crates="the image's and $RUYA_CI_CARGO_HOME"
    fi
done
podman run --name "$container" --rm --pull=never --network=none "${mounts[@]}" "$image" bash -c '
    set -e
    rustc --version
    cp -a /root/.cargo /work/ch
    if [ -d /host ]; then cp -ru /host/. /work/ch/registry/; fi
    mkdir -p /work/target /work/home
    chown -R 1000:1000 /work' >>"$log" 2>&1 || { tail -5 "$log"; could_not 4 "the work folder could not be prepared"; }

# Runs one cargo command in services/ as uid 1000; its output goes to the log after a line that names it.
in_services() {
    echo "== $*" >>"$log"
    podman run --name "$container" --rm --pull=never --network=none --user 1000:1000 \
        -e HOME=/work/home -e CARGO_HOME=/work/ch -e CARGO_TARGET_DIR=/work/target -e CARGO_PROFILE_DEV_DEBUG=0 -e CARGO_INCREMENTAL=0 \
        -v "$work":/work:Z -w /work/src/services "$image" "$@" >>"$log" 2>&1
}
red() {
    say "RED (log: $log)"
    exit 10
}

# First the crates alone, so that a missing one is not a red test.
in_services cargo fetch --offline --locked --target x86_64-unknown-linux-gnu
code=$?
if [ "$code" -ne 0 ]; then
    grep -a '^error\|^Caused by\|^  ' "$log" | head -8
    grep -aq -- '--locked was passed' "$log" && red
    [ "$code" -eq 101 ] && could_not 7 "a crate is missing offline (run dev.ps1 test on this PC, or scripts/build.sh for the image)"
    could_not 4 "cargo fetch ended with $code"
fi

# CI's test line; --no-fail-fast so that one run names every failure.
# shellcheck disable=SC2086
in_services $ci_test --offline --no-fail-fast -j 6
code=$?
minutes=$(((SECONDS - started + 30) / 60))
echo "commit ${commit:0:10}; $(grep -a -m1 '^rustc ' "$log") (CI pins rust-toolchain.toml); crates: $crates; $minutes min"
awk '/^test result:/ { p += $4; f += $6; i += $8 } END { printf "tests: %d passed, %d failed, %d ignored\n", p, f, i }' "$log"
if [ "$code" -ne 0 ]; then
    grep -a '^test .* FAILED$\|^error' "$log" | head -8
    [ "$code" -eq 101 ] || could_not 4 "cargo test ended with $code, which is not a test or build failure"
    # A build that the machine stopped is not the code's fault; a failed test always is.
    if ! grep -aq '^test result: FAILED' "$log" && grep -aq '^error.*No space left on device\|rustc .*(signal: 9, SIGKILL' "$log"; then
        could_not 4 "the build ran out of disk or memory"
    fi
    red
fi

printf 'commit %s\ntree %s\ntime %s\n' "$commit" "$tree" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$repo/output/last-green-linux-services.txt"
say "PASSED ($minutes min); marker: output/last-green-linux-services.txt"
exit 0
