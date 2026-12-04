#!/usr/bin/env bash
# modes: check unit fetch
# Checks the ROM fetch helper ruya-romfetch@ (ADR-048 A14 and A14.6, RUY-1423) inside a running VM or on the
# Dell, as root. Modes:
#   check  (default) both modes below
#   unit   its socket is active and 600 ruya-gamedata; the user ruya-romfetch exists and is in no other group;
#          the unit as systemd reads it (an instance of the template, never started here): User=ruya-romfetch,
#          no capability, NoNewPrivileges, network on (PrivateNetwork=no) with exactly AF_UNIX AF_INET AF_INET6,
#          IPAddressDeny holding loopback, link-local (fe80::/10), multicast, the private, CGNAT, reserved and 6to4 ranges, MemoryMax=512M,
#          RuntimeMaxSec=3min, four tasks, /var/lib/ruyaos and /run/dbus inaccessible, and ExecStart passing the
#          host allow-list raw.githubusercontent.com; prints its exposure (vm-security-check.sh holds it to the
#          baseline)
#   fetch  needs the Internet: as ruya-gamedata, `dat nes` answers `ok table <n>` with n bytes of an RFTB table,
#          `art nes boxart Super Mario Bros. (World)` answers `ok webp <n>` with a WebP, a title with no thumbnail
#          answers `error not-found`, and `dat n64x` `error unknown-system`, each with nothing after a refusal;
#          root is refused (not-the-peer), nobody cannot connect, the helper's journal lines name the system
#          but never a title, and no instance is left running
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-romfetch-check.sh scripts/vm-roms-probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-romfetch-check.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
mode="${1:-check}"
# Overridable for the host tests (test-vm-checks.sh).
sock="${ROMFETCH_SOCK:-/run/ruya-romfetch.sock}"
work="${ROMFETCH_WORK:-/var/tmp/ruya-romfetch-check}"
helpers="$work/helpers"
gd_user=ruya-gamedata
fetch_user=ruya-romfetch
instance=ruya-romfetch@check.service
title="Super Mario Bros. (World)"
missing="RuyaOS check: no such game (World)"
fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# prop <name> < `systemctl show -p ...` output: the value of one property
prop() { tr -d '\r' | sed -n "s/^$1=//p" | head -1; }
# expect <label> <output> <extended regex>
expect() { if echo "$2" | grep -qE "$3"; then pass "$1"; else bad "$1: '$(echo "$2" | head -3 | tr '\n' ' ')' has no '$3'"; fi; }
probe() { python3 -I "$helpers/vm-roms-probe.py" romfetch "$1" 2>&1 | tr -d '\r'; }

check_unit() {
    local out props want words w
    echo "--- unit: the ROM fetch helper's socket, user and unit (ADR-048 A14)"
    if [ "$(systemctl is-active ruya-romfetch.socket 2>&1 | tr -d '\r')" = active ]; then pass "ruya-romfetch.socket is active"; else bad "ruya-romfetch.socket is not active"; fi
    out="$(stat -c '%a %U' "$sock" 2>&1 | tr -d '\r')"
    if [ "$out" = "600 $gd_user" ]; then pass "$sock is 600 $gd_user"; else bad "$sock is '$out', want 600 $gd_user"; fi
    out="$(id -nG "$fetch_user" 2>&1 | tr -d '\r')"
    if [ "$out" = "$fetch_user" ]; then pass "$fetch_user exists and is in no other group"; else bad "$fetch_user's groups are '$out', want only $fetch_user"; fi
    props="$(systemctl show "$instance" -p User -p CapabilityBoundingSet -p AmbientCapabilities -p NoNewPrivileges -p PrivateNetwork \
        -p RestrictAddressFamilies -p IPAddressDeny -p MemoryMax -p RuntimeMaxUSec -p TasksMax -p InaccessiblePaths -p ExecStart 2>&1 | tr -d '\r')"
    for want in "User=$fetch_user" "CapabilityBoundingSet=" "AmbientCapabilities=" "NoNewPrivileges=yes" "PrivateNetwork=no" \
        "MemoryMax=536870912" "RuntimeMaxUSec=3min" "TasksMax=4"; do
        if echo "$props" | grep -qxF "$want"; then pass "the helper unit has $want"; else bad "the helper unit lacks $want: '$(echo "$props" | grep "^${want%%=*}=")'"; fi
    done
    # systemd prints the families in its own order.
    words="$(echo "$props" | prop RestrictAddressFamilies | tr ' ' '\n' | sort | tr '\n' ' ')"
    if [ "$words" = "AF_INET AF_INET6 AF_UNIX " ]; then pass "its address families are AF_UNIX AF_INET AF_INET6 only"; else bad "its address families are '$words'"; fi
    # systemd prints the deny list as prefixes: localhost, link-local and multicast expanded. It reduces overlapping
    # prefixes when it parses the unit (in_addr_prefixes_reduce), so link-local's fe80::/64 is folded into fe80::/10.
    out=" $(echo "$props" | prop IPAddressDeny) "
    for w in 127.0.0.0/8 ::1/128 169.254.0.0/16 224.0.0.0/4 ff00::/8 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 fc00::/7 0.0.0.0/8 100.64.0.0/10 192.0.0.0/24 198.18.0.0/15 240.0.0.0/4 fe80::/10 2002::/16; do
        case "$out" in *" $w "*) pass "IPAddressDeny holds $w" ;; *) bad "IPAddressDeny lacks $w: '$out'" ;; esac
    done
    out=" $(echo "$props" | prop InaccessiblePaths) "
    for w in /run/dbus /var/lib/ruyaos; do
        case "$out" in *"$w"*) pass "$w is inaccessible to it" ;; *) bad "InaccessiblePaths lacks $w: '$out'" ;; esac
    done
    out="$(echo "$props" | prop ExecStart)"
    expect "its ExecStart passes the host allow-list" "$out" 'path=/usr/libexec/ruya-romfetch ; argv\[\]=/usr/libexec/ruya-romfetch raw\.githubusercontent\.com ;'
    echo "    $(systemd-analyze security "$instance" --no-pager 2>&1 | grep -i 'overall exposure' | tr -d '\r')"
}

check_fetch() {
    local out since
    echo "--- fetch: requests of ruya-gamedata over the network (needs the Internet)"
    install -d -m 0755 "$work" "$helpers" && install -m 0644 "$here/vm-roms-probe.py" "$helpers/" || { bad "cannot copy the probe to $helpers"; return; }
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "dat nes" 2>&1 | tr -d '\r')"
    echo "$out" | sed 's/^/    /'
    expect "dat nes answers a table" "$out" '^HEADER ok table [1-9][0-9]*$'
    expect "and the whole table arrives" "$out" '^BODY ([0-9]+) of \1 table$'
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "art nes boxart $title" 2>&1 | tr -d '\r')"
    echo "$out" | sed 's/^/    /'
    expect "a known boxart answers a WebP" "$out" '^HEADER ok webp [1-9][0-9]*$'
    expect "and the whole WebP arrives" "$out" '^BODY ([0-9]+) of \1 webp$'
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "art nes boxart $missing" 2>&1 | tr -d '\r')"
    expect "a title without a thumbnail is not-found" "$out" '^HEADER error not-found$'
    expect "and nothing follows a refusal" "$out" '^EOF$'
    out="$(setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "dat n64x" 2>&1 | tr -d '\r')"
    expect "an unknown system is refused" "$out" '^HEADER error unknown-system$'
    out="$(probe "dat nes")"
    expect "root is not the peer" "$out" '^HEADER error not-the-peer$'
    out="$(setpriv --reuid=nobody --regid=nobody --clear-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "dat nes" 2>&1 | tr -d '\r')"
    expect "nobody cannot reach the socket" "$out" '^CONNECT EACCES$'
    out="$(journalctl -u 'ruya-romfetch@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the journal has the table's line" "$out" '^ruya-romfetch: dat nes: table of [0-9]+ rows '
    expect "and the WebP's" "$out" '^ruya-romfetch: art nes boxart: webp of [0-9]+ bytes$'
    expect "and the refused peer" "$out" '^ruya-romfetch: refused: not-the-peer$'
    if echo "$out" | grep -qF -e "Super Mario" -e "no such game"; then bad "the helper's journal names a title: '$(echo "$out" | grep -F -e "Super Mario" -e "no such game" | head -1)'"
    else pass "the helper's journal names no title"; fi
    out="$(systemctl list-units --no-legend --state=active 'ruya-romfetch@*' 2>&1 | tr -d '\r' | grep -c 'ruya-romfetch@')"
    if [ "$out" = 0 ]; then pass "no helper instance is left running"; else bad "$out helper instances still run"; fi
    rm -rf "$work"
}

case "$mode" in
check|unit|fetch) ;;
*) echo "usage: $0 [check|unit|fetch]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = unit ] && check_unit
[ "$mode" = check ] || [ "$mode" = fetch ] && check_fetch
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
