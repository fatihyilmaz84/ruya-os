#!/bin/bash
# T-463: the offscreen Qt Quick tests, one process per test file (the runner takes one -input), N of
# them at a time, biggest file first, each with its own log. CI's shell job runs this; dev.ps1 does the
# same on Windows (Invoke-QmlShards). A file whose process exits non-zero, ends without a "Totals" line
# (a crash) or runs longer than RUYA_QML_TIMEOUT seconds (default 600) fails the run and its log is named.
# The slowest files are named with their seconds, and each over half the limit gets a WARNING line that fails
# nothing (RUY-2466: a file grew past the limit unseen).
# Usage: scripts/run-qml-tests.sh <tst_ruyashell> <shards> <logdir> [testdir]   (testdir: shell/tests)
# Needs QT_QPA_PLATFORM=offscreen in the environment, as the gate sets it.
set -u
exe="${1:?usage: run-qml-tests.sh <tst_ruyashell> <shards> <logdir> [testdir]}"
shards="${2:-3}"
logdir="${3:?log directory}"
testdir="${4:-shell/tests}"
# RUY-1202: a failed build leaves no test program. Every file would then end in exit 127 and its own
# "crashed or hung" line, which hides the cause: say it once, at once (dev.ps1 Invoke-QmlShards does the same).
if [ ! -f "$exe" ] || [ ! -x "$exe" ]; then
  echo "SHARD FAILED: $exe not found: the build failed"
  exit 1
fi
mkdir -p "$logdir"
rm -f "$logdir"/*.txt "$logdir"/*.out "$logdir"/*.err "$logdir"/*.sec
limit="${RUYA_QML_TIMEOUT:-600}"

run_one() {
  local f="$1" base log code began
  base=$(basename "$f" .qml)
  log="$LOGDIR/$base.txt"
  began=$(date +%s)
  # -k: a hung program that ignores the first signal is killed 5 s later (RUY-2197).
  timeout -k 5 "$LIMIT" "$EXE" -o "$log,txt" -input "$f" >"$log.out" 2>"$log.err"
  code=$?
  echo "$base $(( $(date +%s) - began ))" > "$log.sec"
  if ! grep -aq '^Totals:' "$log" 2>/dev/null; then
    echo "SHARD FAILED: $base: crashed or hung (exit code $code, no Totals line) - log $log"
    return 1
  elif [ "$code" -ne 0 ]; then
    echo "SHARD FAILED: $base: failed (exit code $code) - log $log"
    # -A3: Qt prints Actual, Expected and Loc on the lines after FAIL!; CI keeps no logs, so
    # without them a red CI run does not say which comparison failed (lead-14).
    grep -a -A3 '^FAIL\|^XPASS\|failure location' "$log" | grep -av '^--$' | sed "s/^/    $base: /"
    return 1
  fi
}
export -f run_one
export EXE="$exe" LOGDIR="$logdir" LIMIT="$limit"

files=$(ls -S "$testdir"/tst_*.qml)
count=$(echo "$files" | wc -l)
start=$(date +%s)
echo "$files" | xargs -P "$shards" -I{} bash -c 'run_one {}' > "$logdir/shards.out"
cat "$logdir/shards.out"
bad=$(grep -c '^SHARD FAILED' "$logdir/shards.out")
elapsed=$(( $(date +%s) - start ))

done_files=$(ls "$logdir"/*.txt 2>/dev/null | wc -l)
grep -ah '^Totals:' "$logdir"/*.txt | awk -v n="$done_files" -v s="$shards" -v t="$elapsed" '
  { p += $2; f += $4; k += $6 }
  END { printf "Totals: %d passed, %d failed, %d skipped in %d files, %d at a time, %d s\n", p, f, k, n, s, t }'
cat "$logdir"/*.sec | sort -k2,2nr -k1,1 | awk -v limit="$limit" '
  NR <= 5 { slowest = slowest (NR > 1 ? ", " : "") $1 " " $2 " s" }
  $2 * 2 > limit { near = near "WARNING: " $1 " took " $2 " s, over half of its limit of " limit " s: split it by subject\n" }
  END { print "Slowest: " slowest; printf "%s", near }'
if [ "$bad" -ne 0 ] || [ "$done_files" -ne "$count" ]; then
  echo "run-qml-tests: FAILED ($bad bad file(s), $done_files of $count logs)"
  exit 1
fi
echo "run-qml-tests: ok"
