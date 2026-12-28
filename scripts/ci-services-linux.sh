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
# folder (source, crates and the build, without debug info) is removed when the script ends, also after a failure;
# one that a killed run left (kill -9, a WSL shutdown) is removed by a run a day later, never one a run holds.
# A run has 45 minutes; a hung test then ends the container and the run "could not run".
# A passing run writes output/last-green-linux-services.txt (commit, tree, time) for push-main.ps1.
# Exit codes: 0 passed, 10 red (a failed test or a compile error, whatever ended the run), 3 an image or disk build
# runs, 4 the set-up or a container failed (also a full disk, a compiler the kernel killed, the time limit), 5 podman
# is missing, 6 the image is missing, 7 a crate is missing
# offline; push-main.ps1 refuses the push only on 10, and warns on every other code but 0.
# The whole output is copied to output/ci-services-linux.log when the run ends (the verdict is read from the run's
# own log in its work folder); the summary on stdout is at most 15 lines.
# For the host fixtures: RUYA_CI_WORK_ROOT (default /var/tmp) and RUYA_CI_LIMIT_SECS (default 2700).
set -uo pipefail

# Every `run:` line of CI's services job is one of these, so that the two cannot drift apart
# (scripts/lint-ci-lines.ps1 compares them): the one that runs here, and the ones that do not, with why.
ci_test='cargo test --features ruya-platform/dev-mock --locked'
ci_not_here=(
    'rustup toolchain install'  # the image brings its own Rust
    'sudo apt-get update && sudo apt-get install -y --no-install-recommends libflatpak-dev'  # the image has flatpak-devel
    'cargo fmt --check'  # no rustfmt in the image; dev.ps1 test runs it
    'cargo clippy --all-targets --features ruya-platform/dev-mock --locked -- -D warnings'  # no clippy in the image; dev.ps1 test runs it (for Linux without ruya-romfetch)
    'cargo test -p ruya-platform --locked --lib pidfd'  # the same on any host; dev.ps1 test runs it
    'pwsh -NoProfile -File ../scripts/lint-dev-docs.ps1 -ApisJson ../output/apis.json'  # no pwsh in the image; dev.ps1 test runs the coverage
    'cargo run --locked -q -p ruya-platform --features dev-mock --bin ruya-platform-conformance -- coverage --apis ../output/apis.json'  # needs the line above
)

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
image=localhost/ruyaos-cache:services-build
kept="$repo/output/ci-services-linux.log"
work_root=${RUYA_CI_WORK_ROOT:-/var/tmp}
limit=${RUYA_CI_LIMIT_SECS:-2700}
mkdir -p "$repo/output"

say() { echo "CI-SERVICES-LINUX: $*"; }
could_not() { # <exit code> <why>
    say "COULD NOT RUN: $2"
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

# Work folders of runs that never cleaned up: this script's own naming, a day old, and no run holds its lock.
find "$work_root" -maxdepth 1 -type d -name 'ruya-ci-services.??????' -mtime +0 2>/dev/null |
    while IFS= read -r old; do flock -n "$old" rm -rf -- "$old" 2>/dev/null; done

# The folder of this run, locked for as long as the run (and what it started) lives.
work=$(mktemp -d "$work_root/ruya-ci-services.XXXXXX") || could_not 4 "no work folder under $work_root"
exec 9<"$work" && flock -n 9 || could_not 4 "the work folder $work cannot be locked"
log="$work/log"
: >"$log"
container="ruya-ci-services-$$"
cleanup() {
    podman rm -f "$container" >/dev/null 2>&1
    cp -- "$log" "$kept" && say "log: $kept"
    rm -rf -- "$work"
}
trap cleanup EXIT
trap 'exit 4' HUP INT TERM

started=$SECONDS
# `podman run` within what is left of the run's time; the exit trap removes a container that is still there.
limited() {
    local left=$((started + limit - SECONDS))
    [ "$left" -gt 0 ] || return 124
    timeout -k 30 "$left" podman run --name "$container" --rm --pull=never --network=none "$@"
}
out_of_time() { [ $((SECONDS - started)) -ge "$limit" ]; }
time_is_up() { could_not 4 "the time limit of $((limit / 60)) min ($limit s) is over, the container is ended"; }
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
limited "${mounts[@]}" "$image" bash -c '
    set -e
    rustc --version
    cp -a /root/.cargo /work/ch
    if [ -d /host ]; then cp -ru /host/. /work/ch/registry/; fi
    mkdir -p /work/target /work/home
    chown -R 1000:1000 /work' >>"$log" 2>&1 || {
    tail -5 "$log"
    out_of_time && time_is_up
    could_not 4 "the work folder could not be prepared"
}

# Runs one cargo command in services/ as uid 1000, with every test that needs a mount namespace made to run
# (ruya-gamedata/tests/drive_mounts.rs); its output goes to the log after a line that names it.
in_services() {
    echo "== $*" >>"$log"
    limited --user 1000:1000 \
        -e HOME=/work/home -e CARGO_HOME=/work/ch -e CARGO_TARGET_DIR=/work/target -e CARGO_PROFILE_DEV_DEBUG=0 -e CARGO_INCREMENTAL=0 \
        -e RUYA_REQUIRE_MOUNT_TESTS=1 \
        -v "$work":/work:Z -w /work/src/services "$image" "$@" >>"$log" 2>&1
}
red() {
    say "RED"
    exit 10
}

# First the crates alone, so that a missing one is not a red test.
in_services cargo fetch --offline --locked --target x86_64-unknown-linux-gnu
code=$?
if [ "$code" -ne 0 ]; then
    grep -a '^error\|^Caused by\|^  ' "$log" | head -8
    grep -aq -- '--locked was passed' "$log" && red
    out_of_time && time_is_up
    [ "$code" -eq 101 ] && could_not 7 "a crate is missing offline (cargo fetch --locked in services/ on this PC gets it)"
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
    # A failed test or a compile error is the code's fault, whatever ended the run afterwards (a killed container,
    # the time limit). Only without one: a build that the machine stopped is not the code's fault.
    grep -aq '^test result: FAILED\|^test .* \.\.\. FAILED$\|^error\[E[0-9]' "$log" && red
    out_of_time && time_is_up
    grep -aq '^error.*No space left on device\|rustc .*(signal: 9, SIGKILL' "$log" && could_not 4 "the build ran out of disk or memory"
    if [ "$code" -eq 101 ] || grep -aq '^error: could not compile' "$log"; then red; fi
    could_not 4 "cargo test ended with $code, which is not a test or build failure"
fi

printf 'commit %s\ntree %s\ntime %s\n' "$commit" "$tree" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$repo/output/last-green-linux-services.txt"
say "PASSED ($minutes min); marker: output/last-green-linux-services.txt"
exit 0
