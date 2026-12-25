#!/usr/bin/env bash
# wait-for.sh <file> <extended regex> [seconds: default 150, at most 180]
# How an agent waits on background work (RUY-2293): until a line of <file> matches. By the clock and never by a count
# of steps: on a busy PC a loop of 17 x "sleep 10" ran 320 s and more, and an agent's prompt cache ends after 300 s.
# Keep the default seconds, give the tool call a timeout above them (200000 ms) and call again while it says STILL
# WAITING: a call that ran 180 s was moved to the background by the tool.
# Git Bash and Linux; reads UTF-8 logs and the UTF-16 ones PowerShell writes.
# Prints the verdict, the time waited and the file's last two lines.
# Exit 0 = found, 1 = not yet, 2 = wrong arguments, 3 = there is no such file (it never appeared).
usage() { echo "usage: wait-for.sh <file> <extended regex> [seconds, at most 180]" >&2; exit 2; }
[ $# -ge 2 ] && [ $# -le 3 ] || usage
f=$1; re=$2; max=${3:-150}
case $max in '' | *[!0-9]*) usage ;; esac
max=$((10#$max)); [ "$max" -gt 180 ] && max=180
# grep says 2 for a pattern it cannot read, which would otherwise look like "not yet" to the end.
grep -qE -- "$re" < /dev/null; [ $? -le 1 ] || usage

# UTF-16 is read by dropping its NULs and its byte order mark (FF FE never occur in UTF-8).
text() { LC_ALL=C tr -d '\000\r\376\377'; }

hit=no; SECONDS=0
while :; do
    [ -f "$f" ] && text < "$f" | LC_ALL=C grep -aqE -- "$re" && { hit=yes; break; }
    left=$((max - SECONDS))
    [ "$left" -le 0 ] && break
    sleep $((left < 5 ? left : 5))
done

if [ ! -f "$f" ]; then
    echo "NO FILE after ${SECONDS} s: $f (from $PWD). Check the path and that the job started before you call again."
    exit 3
fi
if [ $hit = yes ]; then echo "FOUND after ${SECONDS} s"; else echo "STILL WAITING after ${SECONDS} s"; fi
tail -c 1200 "$f" | text | tail -n 2 | cut -c1-200
[ $hit = yes ]
