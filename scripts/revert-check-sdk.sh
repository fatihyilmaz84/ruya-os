#!/bin/bash
# The Linux side of revert-check.ps1 -Mode sdk (RUY-2476): does a test program of sdk/ fail with a mutation in it? It works
# on a copy of the checkout's folders in a Fedora 44 container, so the checkout is never written and a run that is cut
# leaves nothing in it.
#
#     RUYA_SDK_PLAN=<folder> revert-check-sdk.sh             builds the image if it is not there and runs the next line in it
#     revert-check-sdk.sh inner <checkout> <plan folder>     the check itself (dev.ps1's self-check runs it without a container)
#
# The plan folder holds `mutated` (the whole file with the change) and `plan`, one order per line:
#     dir <folder>          where make runs and the tests start
#     copy <folder>         a folder of the checkout the copy needs (one line each)
#     file <path>           the file that `mutated` replaces (it must be in the copy, in that case)
#     reads                 a named test reads that file when it runs, so equal programs do not mean it is not reached
#     build <target>...     what the tests need
#     run <name> <command>  a test (one line each)
# Exit codes: 0 every test still passed with the change, 10 one failed (CAUGHT, one `RUYA-SDK failed:` line each), and no
# verdict: 11 the unchanged copy did not build or pass, 12 the changed one did not build or parse, 13 a test did not run to
# its end, 14 no container or no such file, 15 the change reaches no named test. Anything else is podman's or `timeout`'s
# own.
set -u
limit=300   # seconds for one test: a change that makes it hang fails it

inner() {
    local src=$1 orders=$2 key value dir="" file="" targets="" reads="" before after copies=() names=() commands=()
    while read -r key value; do
        case $key in
            dir) dir=$value ;;
            copy) copies+=("$value") ;;
            file) file=$value ;;
            reads) reads=1 ;;
            build) targets=$value ;;
            run) names+=("${value%% *}"); commands+=("${value#* }") ;;
        esac
    done < "$orders/plan"
    local work
    work=$(mktemp -d) || exit 14
    trap 'rm -rf "$work"' EXIT
    for value in "${copies[@]}"; do
        mkdir -p "$work/$(dirname "$value")" && cp -r "$src/$value" "$work/$value" || { echo "cannot copy $value"; exit 14; }
    done

    [ -f "$work/$file" ] || { echo "there is no $file in the copy"; exit 14; }

    build() {
        rm -rf "$work/$dir/build"   # the checkout's own, and then the unchanged one: everything is built from the sources
        # shellcheck disable=SC2086
        make -C "$work/$dir" $targets >"$work/make.log" 2>&1 || { grep -m 8 -E 'error|Error' "$work/make.log" || tail -8 "$work/make.log"; return 1; }
    }
    # A line for each program and library of the build, without what only says where in the source the code is (debug
    # info, and the build ID that is made of it): two builds of the same code give the same lines.
    programs() {
        (cd "$work/$dir/build" && find . -type f ! -name '*.o' ! -name '*.a' | LC_ALL=C sort | while read -r value; do
            objcopy --strip-all --remove-section=.note.gnu.build-id "$value" "$work/plain" || exit 1
            echo "$value $(sha256sum < "$work/plain")"
        done)
    }
    # A script or a data file that is no longer one says nothing about the tests that read it.
    parses() {
        case $file in
            *.py) python3 -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' "$work/$file" ;;
            *.json) python3 -c 'import json, sys; json.load(open(sys.argv[1], "rb"))' "$work/$file" ;;
        esac >"$work/parse.log" 2>&1 || { tail -3 "$work/parse.log"; echo "$file does not parse"; return 1; }
    }
    # Sets $failed (the tests that ran and failed) and $unrun (those not started, or killed before their end).
    run_all() {
        local i code
        failed=()
        unrun=()
        for i in "${!names[@]}"; do
            (cd "$work/$dir" && timeout -k 10 "$limit" sh -c "${commands[$i]}") >"$work/test.log" 2>&1
            code=$?
            [ "$code" -eq 0 ] && continue
            tail -8 "$work/test.log"
            case $code in
                126 | 127) unrun+=("${names[$i]} (exit $code: not started)") ;;
                137) unrun+=("${names[$i]} (exit $code: killed)") ;;
                124) failed+=("${names[$i]} (still running after $limit s)") ;;
                *) failed+=("${names[$i]} (exit $code)") ;;
            esac
        done
    }

    SECONDS=0
    build || exit 11
    before=$(programs) || exit 14
    run_all
    if [ $((${#failed[@]} + ${#unrun[@]})) -ne 0 ]; then
        printf 'unchanged: %s\n' "${failed[@]}" "${unrun[@]}" | grep -v ': $'
        exit 11
    fi
    echo "unchanged: built and green, $SECONDS s"

    cp "$orders/mutated" "$work/$file" || exit 14
    SECONDS=0
    parses || exit 12
    build || exit 12
    after=$(programs) || exit 14
    [ -z "$reads" ] && [ "$before" = "$after" ] && exit 15
    run_all
    echo "changed: built and run, $SECONDS s"
    if [ ${#failed[@]} -ne 0 ]; then
        printf 'RUYA-SDK failed: %s\n' "${failed[@]}"
        exit 10
    fi
    if [ ${#unrun[@]} -ne 0 ]; then
        printf '%s\n' "${unrun[@]}"
        exit 13
    fi
    exit 0
}

if [ "${1:-}" = inner ]; then inner "$2" "$3"; fi

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
: "${RUYA_SDK_PLAN:?run it through revert-check.ps1 -Mode sdk}"
command -v podman >/dev/null 2>&1 || { echo "podman is not available in this Linux"; exit 14; }
read -r -d '' cfile <<'EOS'
FROM registry.fedoraproject.org/fedora:44
RUN dnf -y install --setopt=install_weak_deps=False gcc make binutils python3 dbus-daemon systemd-libs
EOS
scratch=$(mktemp -d /tmp/ruya-sdk-image.XXXXXX) || exit 14
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/context"
. "$root/scripts/lib-podman-image.sh"
podman_image ruya-sdk-test "$cfile" "$scratch/context" "$scratch/image.log" || { tail -8 "$scratch/image.log"; echo "the image build failed"; exit 14; }
[ "$image" = built ] && echo "image built: $imgtag"
# podman's limit ends the container also when the run that started it is gone. Not `timeout` as the container's first
# process: as PID 1 it ends 125 at once and says nothing (coreutils 9.10).
podman run --rm --network=none --timeout=900 --tmpfs /tmp:rw,exec -v "$root":/src:ro -v "$RUYA_SDK_PLAN":/plan:ro "$imgtag" bash /src/scripts/revert-check-sdk.sh inner /src /plan
