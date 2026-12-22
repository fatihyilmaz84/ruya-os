#!/usr/bin/env bash
# modes: check unit ask
# Checks the picture helper ruya-artvet@ (ADR-063 points 1 to 4, RUY-2108) inside a running VM or on the Dell, as root.
# It changes nothing. Modes:
#   check  (default) every mode below
#   unit   its socket is active and 600 ruya-library; the user ruya-artvet exists and is in no other group; the unit as
#          systemd reads it (an instance of the template, never started here): User=ruya-artvet, no capability,
#          NoNewPrivileges, PrivateNetwork, no address family, MemoryMax=512M, RuntimeMaxSec=30s, four tasks,
#          ProtectSystem=strict with no ReadWritePaths, and /run/dbus, /var/lib/ruyaos and /var/cache/ruyaos
#          inaccessible (the last one exists, 755 root); prints its exposure (vm-security-check.sh holds it to the
#          baseline)
#   ask    as ruya-library: a 1024 px PNG comes back as a 512 px WebP and a 128 px one as 128 px, a 64 px PNG and an SVG are
#          `bad-image`, a length over the role's cap and an unknown role `bad-request` before the source is asked for;
#          root is `not-the-peer`; ruya-shell, a profile user (when the console has one) and nobody cannot connect; the
#          helper's journal has a line for the WebP, the refused picture and the refused peer; no instance is left
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-artvet-check.sh scripts/vm-artvet-probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-artvet-check.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
mode="${1:-check}"
# Overridable for the host tests (test-vm-checks.sh).
sock="${ARTVET_SOCK:-/run/ruya-artvet.sock}"
cache="${ARTVET_CACHE:-/var/cache/ruyaos}"
work="${ARTVET_WORK:-/var/tmp/ruya-artvet-check}"
lib_user=ruya-library
vet_user=ruya-artvet
instance=ruya-artvet@check.service
fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# prop <name> < `systemctl show -p ...` output: the value of one property
prop() { tr -d '\r' | sed -n "s/^$1=//p" | head -1; }
# expect <label> <output> <extended regex>
expect() { if echo "$2" | grep -qE "$3"; then pass "$1"; else bad "$1: '$(echo "$2" | head -3 | tr '\n' ' ')' has no '$3'"; fi; }
# ask <user> <probe arguments...>: the probe as that user
ask() {
    local user="$1"
    shift
    setpriv --reuid="$user" --regid="$user" --init-groups -- python3 -I "$work/vm-artvet-probe.py" "$@" 2>&1 | tr -d '\r'
}

check_unit() {
    local out props want w
    echo "--- unit: the picture helper's socket, user and unit (ADR-063)"
    if [ "$(systemctl is-active ruya-artvet.socket 2>&1 | tr -d '\r')" = active ]; then pass "ruya-artvet.socket is active"; else bad "ruya-artvet.socket is not active"; fi
    out="$(stat -c '%a %U' "$sock" 2>&1 | tr -d '\r')"
    if [ "$out" = "600 $lib_user" ]; then pass "$sock is 600 $lib_user"; else bad "$sock is '$out', want 600 $lib_user"; fi
    out="$(id -nG "$vet_user" 2>&1 | tr -d '\r')"
    if [ "$out" = "$vet_user" ]; then pass "$vet_user exists and is in no other group"; else bad "$vet_user's groups are '$out', want only $vet_user"; fi
    out="$(stat -c '%a %U' "$cache" 2>&1 | tr -d '\r')"
    if [ "$out" = "755 root" ]; then pass "$cache is 755 root"; else bad "$cache is '$out', want 755 root"; fi
    props="$(systemctl show "$instance" -p User -p CapabilityBoundingSet -p AmbientCapabilities -p NoNewPrivileges -p PrivateNetwork \
        -p RestrictAddressFamilies -p MemoryMax -p RuntimeMaxUSec -p TasksMax -p ProtectSystem -p ReadWritePaths -p InaccessiblePaths 2>&1 | tr -d '\r')"
    for want in "User=$vet_user" "CapabilityBoundingSet=" "AmbientCapabilities=" "NoNewPrivileges=yes" "PrivateNetwork=yes" \
        "RestrictAddressFamilies=" "MemoryMax=536870912" "RuntimeMaxUSec=30s" "TasksMax=4" "ProtectSystem=strict" "ReadWritePaths="; do
        if echo "$props" | grep -qxF "$want"; then pass "the helper unit has $want"; else bad "the helper unit lacks $want: '$(echo "$props" | grep "^${want%%=*}=")'"; fi
    done
    out=" $(echo "$props" | prop InaccessiblePaths) "
    for w in /run/dbus /var/lib/ruyaos /var/cache/ruyaos; do
        case "$out" in *" $w "*) pass "$w is inaccessible to it" ;; *) bad "InaccessiblePaths lacks $w: '$out'" ;; esac
    done
    echo "    $(systemd-analyze security "$instance" --no-pager 2>&1 | grep -i 'overall exposure' | tr -d '\r')"
}

check_ask() {
    local out since user
    echo "--- ask: pictures of ruya-library, and who else gets an answer"
    install -d -m 0755 "$work" && install -m 0644 "$here/vm-artvet-probe.py" "$work/" || { bad "cannot copy the probe to $work"; return; }
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    out="$(ask "$lib_user" png 1024)"
    echo "$out" | sed 's/^/    /'
    expect "a 1024 px icon comes back whole as a WebP of 512 px" "$out" '^BODY ([0-9]+) of \1 webp 512x512$'
    expect "and nothing follows it" "$out" '^EOF$'
    expect "a 128 px icon keeps its size" "$(ask "$lib_user" png 128)" '^BODY ([0-9]+) of \1 webp 128x128$'
    expect "a 64 px icon is refused" "$(ask "$lib_user" png 64)" '^ANSWER error bad-image$'
    expect "an SVG is refused" "$(ask "$lib_user" svg)" '^ANSWER error bad-image$'
    # The first answer: the source was never asked for.
    out="$(ask "$lib_user" line "flatpak-icon 99999999" | head -1)"
    expect "a length over the cap is refused before the source" "$out" '^ANSWER error bad-request$'
    out="$(ask "$lib_user" line "no-such-role 10" | head -1)"
    expect "an unknown role is refused" "$out" '^ANSWER error bad-request$'
    expect "root is not the peer" "$(ask root png 128 | head -1)" '^ANSWER error not-the-peer$'
    expect "ruya-shell cannot reach the socket" "$(ask ruya-shell png 128)" '^CONNECT EACCES$'
    user="$(getent passwd | tr -d '\r' | cut -d: -f1 | grep -E '^ruya-p[0-9]+$' | head -1)"
    if [ -n "$user" ]; then expect "the profile user $user cannot reach the socket" "$(ask "$user" png 128)" '^CONNECT EACCES$'
    else echo "    no profile user on this console: nobody stands for it"; fi
    expect "nobody cannot reach the socket" "$(ask nobody png 128)" '^CONNECT EACCES$'
    out="$(journalctl -u 'ruya-artvet@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the journal has the WebP's line" "$out" '^ruya-artvet: flatpak-icon: [0-9]+ bytes to a webp of [0-9]+ bytes$'
    expect "and the refused picture's" "$out" '^ruya-artvet: flatpak-icon: [0-9]+ bytes refused: bad-image \(art\.too_small\)$'
    expect "and the refused peer's" "$out" '^ruya-artvet: refused: not-the-peer$'
    out="$(systemctl list-units --no-legend --state=active 'ruya-artvet@*' 2>&1 | tr -d '\r' | grep -c 'ruya-artvet@')"
    if [ "$out" = 0 ]; then pass "no helper instance is left running"; else bad "$out helper instances still run"; fi
    rm -rf "${work:?}"
}

case "$mode" in
check|unit|ask) ;;
*) echo "usage: $0 [check|unit|ask]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = unit ] && check_unit
[ "$mode" = check ] || [ "$mode" = ask ] && check_ask
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
