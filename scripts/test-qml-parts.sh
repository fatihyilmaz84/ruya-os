#!/bin/bash
# RUY-2523: the self-test of `run-qml-tests.sh --part k/n`, on made-up test files and a stand-in test program: the parts
# together run every file exactly once (also with one file and with more parts than files), the same way each time;
# the big files are spread; and a part with a failed or crashed file, a wrong part or an empty folder is red.
# dev.ps1 runs it (Test-QmlShardRunner). Usage: bash scripts/test-qml-parts.sh
set -u
runner="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/run-qml-tests.sh"
fx=$(mktemp -d)
trap 'rm -rf "$fx"' EXIT
wrong=0
say_wrong() { echo "WRONG: $1"; wrong=1; }

# The stand-in: called as `<program> -o <log>,txt -input <file>`.
cat > "$fx/program" <<'EOS'
#!/bin/bash
log="${2%,txt}"
case "$4" in
  *tst_fail.qml) echo 'Totals: 0 passed, 1 failed, 0 skipped' > "$log"; exit 1 ;;
  *tst_crash.qml) exit 3 ;;
  *) echo 'Totals: 1 passed, 0 failed, 0 skipped' > "$log" ;;
esac
EOS
chmod +x "$fx/program"

# make_files <folder> <name>=<bytes>...
make_files() {
  local dir="$fx/$1" f; shift
  mkdir -p "$dir"
  for f in "$@"; do head -c "${f#*=}" /dev/zero > "$dir/tst_${f%=*}.qml"; done
}
# run_part <folder> <k/n>: the output in $out, the exit code in $code, the files that ran in $ran.
run_part() {
  out=$(bash "$runner" --part "$2" "$fx/program" 3 "$fx/logs" "$fx/$1" 2>&1)
  code=$?
  ran=$(echo "$out" | sed -n 's/^finished \(tst_[a-z0-9]*\) [0-9]* s$/\1/p' | sort)
}
# all_once <folder> <n>: parts 1..n are green and run every file of the folder exactly once. The files of part k: ${of[k]}.
all_once() {
  local k got="" want
  of=()
  for ((k = 1; k <= $2; k++)); do
    run_part "$1" "$k/$2"
    [ "$code" -eq 0 ] || say_wrong "$1: part $k of $2 ended with $code: $out"
    of[k]="$ran"
    got+="$ran"$'\n'
  done
  want=$(cd "$fx/$1" && ls tst_*.qml | sed 's/\.qml$//' | sort)
  [ "$(echo "$got" | grep . | sort)" = "$want" ] || say_wrong "$1: the $2 parts ran:"$'\n'"$got"
}

make_files one only=10
all_once one 1
all_once one 2
[[ "$out" == *"(no file in this part)" ]] || say_wrong "one: the second part does not say that it has no file: $out"

# Two files of one size (d, e) and an empty one among them. Each file, the biggest first, went to the part with the
# fewest bytes so far; and a part has the same files in every run.
make_files many a=900 b=800 c=700 d=200 e=200 f=0
all_once many 3
split=$(echo ${of[1]} / ${of[2]} / ${of[3]})
[ "$split" = "tst_a tst_f / tst_b tst_e / tst_c tst_d" ] || say_wrong "many: the bytes are not spread over the parts: $split"
run_part many 3/3
[ "$ran" = "${of[3]}" ] || say_wrong "part 3 of 3 changed from one run to the next: ${of[3]} / $ran"

# Only the part with a bad file is red, and it names the file.
make_files bad ok=30 fail=20 crash=10
run_part bad 1/3
[ "$code" -eq 0 ] || say_wrong "bad: the part with the good file ended with $code: $out"
run_part bad 2/3
{ [ "$code" -eq 1 ] && [[ "$out" == *"SHARD FAILED: tst_fail: failed "* ]]; } || say_wrong "bad: the failed file's part ended with $code: $out"
run_part bad 3/3
{ [ "$code" -eq 1 ] && [[ "$out" == *"SHARD FAILED: tst_crash: crashed "* ]]; } || say_wrong "bad: the crashed file's part ended with $code: $out"

for part in 0/3 4/3 3 ""; do
  run_part many "$part"
  { [ "$code" -eq 2 ] && [ -z "$ran" ]; } || say_wrong "part '$part' ended with $code: $out"
done
mkdir "$fx/none"
run_part none 1/2
[ "$code" -eq 1 ] || say_wrong "a folder without test files ended with $code: $out"

[ "$wrong" -eq 0 ] || { echo "test-qml-parts: FAILED"; exit 1; }
echo "test-qml-parts: ok"
