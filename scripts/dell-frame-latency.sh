#!/usr/bin/env bash
# Which game frame each flip holds, and how old it is when shown (RUY-2558, ADR-075 step 1). Run from Git
# Bash or WSL on the host, with a game already running and in front on the Dell:
#   scripts/dell-frame-latency.sh [host] [label]     RUYA_LAT_RUNS (3) runs of RUYA_LAT_SECS (10) s
#   scripts/dell-frame-latency.sh --analyze <trace>  the figures of a recorded trace again
# Needs the key ~/.ssh/ruyaos_dev and python3 on the host and the console. Starts and changes nothing:
# it traces what runs (dell-frame-latency.py: a private trace instance and two uprobes on the shell's
# compositor library, all removed at the end of a run, an interrupted one too). The first second of a
# trace is left out. The traces stay in output/perf/frame-latency/. A broken chain (frame, latch, flip,
# vblank) is an error, never a figure. Exit 0 done, 1 a run broke, 2 NOT RUN.
# After a killed run: python3 dell-frame-latency.py cleanup on the console (a reboot removes it too).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || { echo "DELL FRAME LATENCY NOT RUN: no python3 on this host"; exit 2; }
if [ "${1:-}" = "--analyze" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --analyze <trace>"; exit 2; }
    exec "$PY" -I "$HERE/dell-frame-latency.py" analyze "$2"
fi
HOST="${1:-192.168.178.109}"
label="${2:-run}"
. "$HERE/lib/dell-common.sh"   # r
RUNS="${RUYA_LAT_RUNS:-3}"
SECS="${RUYA_LAT_SECS:-10}"
D=/var/tmp/ruya-latency
OUT="$HERE/../output/perf/frame-latency"

r 'pgrep -x ruya-shell >/dev/null' || { echo "DELL FRAME LATENCY NOT RUN: the console is not reachable or ruya-shell is not running"; exit 2; }
trap 'r "rm -rf $D"' EXIT
trap 'exit 130' INT TERM    # the recording on the console ends by itself after SECS and cleans up then
r "mkdir -p $D" && for f in dell-frame-latency.py vm_stats.py; do r "cat > $D/$f" < "$HERE/$f" || exit 2; done
mkdir -p "$OUT"
rc=0
for run in $(seq 1 "$RUNS"); do
    file="$OUT/$label-$(date +%F-%H%M%S)-$run.trace"
    r "python3 $D/dell-frame-latency.py record $SECS" > "$file" || { echo "DELL FRAME LATENCY NOT RUN: run $run was not recorded"; exit 2; }
    echo "== $label, run $run of $RUNS (${file#"$HERE/../"})"
    "$PY" -I "$HERE/dell-frame-latency.py" analyze "$file" || rc=1
done
exit "$rc"
