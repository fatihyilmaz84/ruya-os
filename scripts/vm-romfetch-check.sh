#!/usr/bin/env bash
# modes: check unit fetch art offline offline-run offline-result
# Checks the ROM fetch helper ruya-romfetch@ (ADR-048 A14 and A14.6, RUY-1423) inside a running VM or on the
# Dell, as root. Modes:
#   check  (default) unit, fetch and art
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
#          but never a title, and no instance is left running; artwork is off for the mode and the instances
#          ruya-gamedata runs then (cover fetches) are stopped first, the setting put back after
#   art    needs the Internet; ruya-gamedata's cover fetch (RUY-1797, ADR-048 A14 point 3): with artwork on, an nes entry
#          is planted in the collection and the index (the index, the kept nes table and the missed covers backed up
#          first and put back after, ruya-gamedata stopped while the index is written; the artwork setting likewise,
#          lib/vm-artwork.sh: every exit puts it back). The planted one-entry index (the start's art sweep) and
#          DeleteArtwork EMPTY /var/lib/ruyaos/romart: the covers ruya-gamedata fetched are gone (with artwork on it
#          fetches them again; on the Dell that is one helper run per identified entry). Its member's sha1 is the kept
#          table's row titled "Super Mario Bros. (World)" (the table is fetched first, through an unknown entry, when none is kept);
#          after a restart the service identifies it and stores its cover in /var/lib/ruyaos/romart as
#          <id>-cover-<token>.webp, 640 ruya-gamedata:ruya-shell, a RIFF/WEBP file; ListEntries carries the token; its
#          snap follows as <id>-snap-<token>.webp and no title picture (RUY-1952); Library1
#          ListItems (as ruya-shell) lists rom:<id> with `art` exactly {cover, snap: <the files' paths>} (RUY-1799, within
#          30 s: ruya-library follows EntriesChanged), the helper's journal has the WebP's line, ruya-gamedata's journal has the stored line and names no title;
#          then artwork off, DeleteArtwork and a restart: the cover is gone and the helper is asked for no art (0
#          connections). Last, `art psx boxart Final Fantasy VII (USA) (Disc 1)`, a multi-disc set's first disc's
#          raw dat title (what the service sends for an m3u set), answers a WebP (RUY-1797's Dell question),
#          and five requests of the nes title on one connection (box art, snap, a title with no thumbnail, title picture,
#          box art) are answered by one helper instance (ADR-048 A35, RUY-1442); prints the seconds per picture and the
#          vetting times of the journal
#   offline  needs the Internet, and turns the guest's networking OFF for about a minute (ADR-048 A38, RUY-2196), so it is
#          no part of check: with it off ruya-gamedata starts, wants the cover of art's planted entry and is refused
#          (unreachable); with it on again the cover arrives within 2 minutes, though the timer waits for 15, as
#          ruya-devices says Connected; the service was not restarted and the missed file is the same after the outage. It
#          runs detached (offline-run in the unit ruya-romfetch-offline, which ends after 15 minutes at the latest and
#          turns networking on again however it ends) and prints that run's lines when the ssh session outlives the
#          outage; else ask for them with offline-result. NetworkManager keeps "off" across a reboot
#          (NetworkManager.state, read at its start): the mode writes "on" back into that file while networking is off,
#          so a machine that is reset in that minute comes up with its network (not tried yet: prove it in the VM before
#          this mode runs on the Dell). What the mode planted is then put back by the next art or offline run
#   offline-result  waits for the detached run and prints its lines; fails when it did not end passed
#   offline-run  the detached run itself: only offline starts it
# Copy and run (vm-queue.ps1 copies every vm-*/vm_* file and lib/vm-*.sh):
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-romfetch-check.sh scripts/vm-roms-probe.py root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-artwork.sh root@127.0.0.1:/root/lib/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-romfetch-check.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib/vm-artwork.sh" || { echo "FAIL: lib/vm-artwork.sh must be next to this script"; exit 1; }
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
disc_title="Final Fantasy VII (USA) (Disc 1)"
# art: ruya-gamedata's state, collection and art folder, the planted entry (an id no import makes) and the waits.
gd_state="${ROMFETCH_GD_STATE:-/var/lib/ruyaos/gamedata}"
gd_coll="${ROMFETCH_GD_COLL:-/var/lib/ruyaos/roms}"
art_dir="${ROMFETCH_ART:-/var/lib/ruyaos/romart}"
art_tries="${ROMFETCH_ART_TRIES:-150}"
art_pause="${ROMFETCH_ART_PAUSE:-5}"
lib_tries="${ROMFETCH_LIB_TRIES:-30}"
session_tries="${ROMFETCH_SESSION_TRIES:-10}"
gd_unit=ruya-gamedata.service
gd_dest=org.ruyaos.GameData1
gd_path=/org/ruyaos/GameData1
art_id="$(printf 'c0ffee%026x' 40)"
# Outside $work, which the fetch mode removes: a backup an earlier run left must survive until it is put back.
art_backup="${ROMFETCH_ART_BACKUP:-/var/tmp/ruya-romfetch-art-backup}"
# offline: its unit, its lines, and the seconds the cover may take (far less than schedule.rs's RETRY_FIRST, 15 min).
offline_unit=ruya-romfetch-offline.service
offline_log="${ROMFETCH_OFFLINE_LOG:-/var/tmp/ruya-romfetch-offline.log}"
offline_tries="${ROMFETCH_OFFLINE_TRIES:-120}"
nm_state="${ROMFETCH_NM_STATE:-/var/lib/NetworkManager/NetworkManager.state}"
fail=0
pass() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# prop <name> < `systemctl show -p ...` output: the value of one property
prop() { tr -d '\r' | sed -n "s/^$1=//p" | head -1; }
# expect <label> <output> <extended regex>
expect() { if echo "$2" | grep -qE "$3"; then pass "$1"; else bad "$1: '$(echo "$2" | head -3 | tr '\n' ' ')' has no '$3'"; fi; }
probe() { python3 -I "$helpers/vm-roms-probe.py" romfetch "$1" 2>&1 | tr -d '\r'; }
# probe_gd <request>...: the same as ruya-gamedata's user, every request on one connection
probe_gd() { setpriv --reuid="$gd_user" --regid="$gd_user" --init-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "$@" 2>&1 | tr -d '\r'; }
gd_call() { busctl --system call "$gd_dest" "$gd_path" "$gd_dest" "$@" 2>&1 | tr -d '\r'; }

# lib_art <entry id> <cover> <snap>: PASS when Library1's ListItems (as ruya-shell, the shell's view) has exactly one
# record of the id "rom:<entry id>" and its `art` is {"cover": <cover>, "snap": <snap>}; else "FAIL: <why>".
lib_art() {
    runuser -u ruya-shell -- busctl --system --json=short call org.ruyaos.Library1 /org/ruyaos/Library1 org.ruyaos.Library1 ListItems s "" 2>&1 \
        | python3 -I -c '
import json, sys
entry, cover, snap = sys.argv[1:4]
def val(v):
    return v.get("data") if isinstance(v, dict) and "type" in v and "data" in v else v
try:
    recs = [{k: val(x) for k, x in r.items()} for r in (json.load(sys.stdin).get("data") or ["", []])[1]]
except (ValueError, AttributeError):
    print("FAIL: no ListItems reply")
    sys.exit(0)
found = [r for r in recs if r.get("id") == "rom:" + entry]
if len(found) != 1:
    print("FAIL: %d records are rom:%s" % (len(found), entry))
elif found[0].get("art") != {"cover": cover, "snap": snap}:
    print("FAIL: rom:%s art is %s, want {cover: %s, snap: %s}" % (entry, found[0].get("art"), cover, snap))
else:
    print("PASS")
' "$1" "$2" "$3"
}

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
    # ruya-gamedata fetching covers of an identified collection would run instances of its own: artwork off, and the
    # ones it has now are ended, so that what is left at the end is this mode's.
    artwork_keep || { bad "cannot read the artwork setting"; return; }
    expect "SetSetting turns artwork off" "$(gd_call SetSetting sv artwork b false)" '^s "ok"$'
    systemctl stop 'ruya-romfetch@*'
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    out="$(probe_gd "dat nes")"
    echo "$out" | sed 's/^/    /'
    expect "dat nes answers a table" "$out" '^HEADER ok table [1-9][0-9]*$'
    expect "and the whole table arrives" "$out" '^BODY ([0-9]+) of \1 table$'
    out="$(probe_gd "art nes boxart $title")"
    echo "$out" | sed 's/^/    /'
    expect "a known boxart answers a WebP" "$out" '^HEADER ok webp [1-9][0-9]*$'
    expect "and the whole WebP arrives" "$out" '^BODY ([0-9]+) of \1 webp$'
    out="$(probe_gd "art nes boxart $missing")"
    expect "a title without a thumbnail is not-found" "$out" '^HEADER error not-found$'
    expect "and nothing follows a refusal" "$out" '^EOF$'
    out="$(probe_gd "dat n64x")"
    expect "an unknown system is refused" "$out" '^HEADER error unknown-system$'
    out="$(probe "dat nes")"
    expect "root is not the peer" "$out" '^HEADER error not-the-peer$'
    out="$(setpriv --reuid=nobody --regid=nobody --clear-groups -- python3 -I "$helpers/vm-roms-probe.py" romfetch "dat nes" 2>&1 | tr -d '\r')"
    expect "nobody cannot reach the socket" "$out" '^CONNECT EACCES$'
    out="$(journalctl -u 'ruya-romfetch@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the journal has the table's line" "$out" '^ruya-romfetch: dat nes: table of [0-9]+ rows '
    expect "and the WebP's" "$out" '^ruya-romfetch: art nes boxart: webp of [0-9]+ bytes, vetted in [0-9]+ ms$'
    expect "and the refused peer" "$out" '^ruya-romfetch: refused: not-the-peer$'
    if echo "$out" | grep -qF -e "Super Mario" -e "no such game"; then bad "the helper's journal names a title: '$(echo "$out" | grep -F -e "Super Mario" -e "no such game" | head -1)'"
    else pass "the helper's journal names no title"; fi
    out="$(systemctl list-units --no-legend --state=active 'ruya-romfetch@*' 2>&1 | tr -d '\r' | grep -c 'ruya-romfetch@')"
    if [ "$out" = 0 ]; then pass "no helper instance is left running"; else bad "$out helper instances still run"; fi
    artwork_restore || fail=1
    rm -rf "$work"
}

# gd_restart: restart ruya-gamedata and wait until it answers on the bus (at most 10 s).
gd_restart() {
    local i
    systemctl reset-failed "$gd_unit" 2>/dev/null
    systemctl restart "$gd_unit" || return 1
    for i in $(seq 1 50); do
        gd_call ListSystems | grep -q '"ok"' && return 0
        sleep 0.2
    done
    return 1
}

# gd_index <sha1>: an index of one nes entry, $art_id, whose one member art.nes has <sha1> (index.rs's form).
# ruya-gamedata is stopped first (its own write would replace the plant); gd_restart starts it on it.
gd_index() {
    systemctl stop "$gd_unit" || return 1
    python3 -I - "$gd_state/index.json" "$art_id" "$1" <<'PY'
import json, sys, time
out, eid, sha = sys.argv[1:]
entry = {"id": eid, "system": "nes", "title": "check art", "added": int(time.time()), "primary": 0, "discs": 1,
         "members": [{"name": "art.nes", "size": 16, "sha1": sha}]}
with open(out, "w", encoding="utf-8") as f:
    json.dump({"version": 1, "entries": [entry]}, f)
PY
    chown "$gd_user:$gd_user" "$gd_state/index.json" && chmod 0600 "$gd_state/index.json"
}

# row_sha <table> <title>: the sha1 of the kept table's row of that title (ruya_romfetch_wire::table version 1: magic
# RFTB, version, rows u32, then per row the sha1, has_crc u8, crc32 u32, and title, region and serial as len u16 + UTF-8).
row_sha() {
    python3 -I - "$1" "$2" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
if b[:5] != b"RFTB\x01":
    sys.exit("not a table")
n, at = struct.unpack_from("<I", b, 5)[0], 9
for _ in range(n):
    sha = b[at:at + 40].decode("ascii")
    at += 45
    strings = []
    for _ in range(3):
        k = struct.unpack_from("<H", b, at)[0]
        strings.append(b[at + 2:at + 2 + k].decode("utf-8"))
        at += 2 + k
    if strings[0] == sys.argv[2]:
        print(sha)
        break
PY
}

# art_files: the planted entry's art files, one name a line.
# art_files [<role>]: the planted entry's pictures (of one role: cover, snap or title).
art_files() { ls -A "$art_dir" 2>/dev/null | grep "^$art_id-${1:+$1-}"; }

# helper_art_lines: the helper's art request lines in the whole journal, newest last (a count taken before and after a
# step is exact: journalctl --since cuts at whole seconds, and a line of the step before in the same second as the
# mark is shown again, RUY-1854). It assumes the journal is not rotated or vacuumed between the two counts.
helper_art_lines() { journalctl -u 'ruya-romfetch@*' -o cat --no-pager 2>&1 | tr -d '\r' | grep '^ruya-romfetch: art '; }

# check_session: several pictures on one connection are one helper instance's (ADR-048 A35, RUY-1442), a picture
# that is not there among them; prints each picture's seconds and its vetting time.
check_session() {
    local out lines before i n
    # Counted lines, as helper_art_lines: `-o short` names the process of each.
    session_lines() { journalctl -u 'ruya-romfetch@*' -o short --no-pager 2>&1 | tr -d '\r' | grep 'ruya-romfetch: art nes '; }
    before="$(session_lines | wc -l)"
    out="$(probe_gd "art nes boxart $title" "art nes snap $title" "art nes boxart $missing" "art nes title $title" "art nes boxart $title")"
    echo "$out" | sed 's/^/    /'
    n="$(echo "$out" | grep -cE '^BODY ([0-9]+) of \1 webp$')"
    if [ "$n" = 4 ]; then pass "one connection answers 4 pictures"; else bad "one connection answered $n pictures, want 4"; fi
    n="$(echo "$out" | grep -cxF 'HEADER error not-found')"
    if [ "$n" = 1 ]; then pass "and the missing one between them is not-found"; else bad "$n not-found answers on the connection, want 1"; fi
    for i in $(seq 1 "$session_tries"); do
        lines="$(session_lines | tail -n +"$((before + 1))")"
        [ "$(echo "$lines" | grep -c .)" -ge 5 ] && break
        sleep 1
    done
    n="$(echo "$lines" | sed -n 's/^.* ruya-romfetch\[\([0-9]*\)\]: .*/\1/p' | sort | uniq -c | sed 's/^ *//' | cut -d' ' -f1 | tr '\n' ' ')"
    if [ "$n" = "5 " ]; then pass "one helper instance answered all 5"; else bad "the 5 answers came from helper instances with '${n% }' answers each"; fi
    echo "    seconds per picture: $(echo "$out" | sed -n 's/^SECONDS //p' | tr '\n' ' ')"
    echo "    vetting: $(echo "$lines" | sed -n 's/^.*, vetted in \([0-9]* ms\)$/\1,/p' | tr '\n' ' ')"
}

# art_unplant: puts back what check_art planted (ruya-gamedata stopped meanwhile, then restarted) and the artwork
# setting a mode kept. Also the exit trap.
art_unplant() {
    if [ -d "$art_backup" ]; then art_restore_files; fi
    artwork_restore || fail=1
}
art_restore_files() {
    local f
    systemctl stop "$gd_unit"
    rm -f "${art_dir:?}/${art_id:?}-"* "${art_dir:?}/.${art_id:?}-"*
    rm -rf "${gd_coll:?}/nes/${art_id:?}"
    for f in index.json dat-nes.table missed-art; do
        if [ -f "$art_backup/$f" ]; then cp -p "$art_backup/$f" "$gd_state/$f"; else rm -f "${gd_state:?}/$f"; fi
    done
    rm -rf "${art_backup:?}"
    gd_restart >/dev/null 2>&1 || { echo "FAIL: $gd_unit did not come back after the clean-up"; fail=1; }
}

# art_plant: an identified nes entry without a cover, $art_id, in the collection and the index, its sha1 (of the kept nes
# table's row of $title); artwork on, ruya-gamedata stopped. Fails with its reason; art_unplant undoes it.
art_plant() {
    local i f sha table="$gd_state/dat-nes.table"
    install -d -m 0755 "$work" "$helpers" && install -m 0644 "$here/vm-roms-probe.py" "$helpers/" || { bad "cannot copy the probe to $helpers"; return 1; }
    echo "info: this mode EMPTIES $art_dir (the planted one-entry index, then DeleteArtwork); with artwork on the covers are fetched again afterwards"
    artwork_keep || { bad "cannot read the artwork setting"; return 1; }
    # What it changes, kept once (a backup an earlier run left is put back, never overwritten).
    if [ ! -d "$art_backup" ]; then
        # Whole or not there: a run ended in the middle must not put half a backup back.
        rm -rf "${art_backup:?}.new"
        { mkdir -p "$art_backup.new" && chmod 0700 "$art_backup.new"; } || { bad "cannot make $art_backup.new"; return 1; }
        for f in index.json dat-nes.table missed-art; do
            [ ! -f "$gd_state/$f" ] || cp -p "$gd_state/$f" "$art_backup.new/" || { bad "cannot keep $f"; return 1; }
        done
        mv -T "$art_backup.new" "$art_backup" || { bad "cannot make $art_backup"; return 1; }
    fi
    expect "SetSetting turns artwork on" "$(gd_call SetSetting sv artwork b true)" '^s "ok"$'
    { mkdir -p "$gd_coll/nes/$art_id" && chmod 0700 "$gd_coll/nes" "$gd_coll/nes/$art_id" \
        && chown "$gd_user:$gd_user" "$gd_coll/nes" "$gd_coll/nes/$art_id"; } || { bad "cannot make the entry's folder"; return 1; }
    head -c 16 /dev/urandom > "$gd_coll/nes/$art_id/art.nes" && chown "$gd_user:$gd_user" "$gd_coll/nes/$art_id/art.nes"
    if [ ! -f "$table" ]; then
        # No kept table: an unknown entry makes the service fetch it.
        gd_index 0000000000000000000000000000000000000000 || { bad "cannot plant the index"; return 1; }
        gd_restart || { bad "$gd_unit did not answer after the restart"; return 1; }
        for i in $(seq 1 "$art_tries"); do [ -f "$table" ] && break; sleep 1; done
    fi
    sha="$(row_sha "$table" "$title" 2>&1)"
    if ! echo "$sha" | grep -qE '^[0-9a-f]{40}$'; then bad "the kept nes table has no row '$title': '$sha'"; return 1; fi
    pass "the kept nes table has the row '$title'"
    gd_index "$sha" || { bad "cannot plant the index"; return 1; }
}

check_art() {
    local out since i f snap token
    echo "--- art: ruya-gamedata fetches an identified entry's cover (RUY-1797; needs the Internet)"
    art_plant || return
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    gd_restart || { bad "$gd_unit did not answer after the restart"; return; }
    for i in $(seq 1 "$art_tries"); do [ -n "$(art_files cover)" ] && break; sleep 1; done
    f="$(art_files cover | head -1)"
    if [ -z "$f" ]; then bad "no cover of the identified entry arrived in $art_dir"; return; fi
    pass "the identified entry's cover is stored as $f"
    out="$(stat -c '%a %U %G' "$art_dir/$f" 2>&1 | tr -d '\r')"
    if [ "$out" = "640 $gd_user ruya-shell" ]; then pass "the cover is 640 $gd_user:ruya-shell"; else bad "the cover is '$out', want 640 $gd_user ruya-shell"; fi
    out="$(python3 -I -c 'import sys; b = open(sys.argv[1], "rb").read(12); print("WEBP" if b[:4] == b"RIFF" and b[8:12] == b"WEBP" else "OTHER")' "$art_dir/$f" 2>&1)"
    expect "the cover is a WebP" "$out" '^WEBP$'
    token="${f#"$art_id"-cover-}"
    token="${token%.webp}"
    expect "ListEntries carries its token as art" "$(gd_call ListEntries 'a{sv}uu' 1 ids as 1 "$art_id" 0 500)" "\"art\" s \"$token\""
    # RUY-1952: the snap comes after the cover, and then no title picture is asked.
    for i in $(seq 1 "$art_tries"); do [ -n "$(art_files snap)" ] && break; sleep 1; done
    snap="$(art_files snap | head -1)"
    if [ -n "$snap" ]; then pass "and its snap as $snap"; else bad "no snap of the identified entry arrived in $art_dir"; return; fi
    if [ -z "$(art_files title)" ]; then pass "and no title picture beside the snap"; else bad "a title picture beside the snap: $(art_files title)"; fi
    # RUY-1799: Library1 lists the stored pictures as the item's `cover` and `snap` roles (ruya-library follows GameData1's EntriesChanged).
    for i in $(seq 1 "$lib_tries"); do
        out="$(lib_art "$art_id" "$art_dir/$f" "$art_dir/$snap")"
        [ "$out" = PASS ] && break
        sleep 1
    done
    if [ "$out" = PASS ]; then pass "Library1 lists rom:$art_id with the cover $art_dir/$f and the snap"; else bad "Library1 ListItems: ${out#FAIL: }"; fi
    out="$(journalctl -u 'ruya-romfetch@*' --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "the helper's journal has the cover's line" "$out" '^ruya-romfetch: art nes boxart: webp of [0-9]+ bytes, vetted in [0-9]+ ms$'
    expect "and the snap's" "$out" '^ruya-romfetch: art nes snap: webp of [0-9]+ bytes, vetted in [0-9]+ ms$'
    out="$(journalctl -u "$gd_unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r')"
    expect "ruya-gamedata's journal has the stored line" "$out" "^ruya-gamedata: art: $art_id: cover: stored, [0-9]+ bytes\$"
    if echo "$out" | grep -qF "Super Mario"; then bad "ruya-gamedata's journal names a title: '$(echo "$out" | grep -F "Super Mario" | head -1)'"
    else pass "ruya-gamedata's journal names no title"; fi
    # Artwork off: the art goes (DeleteArtwork), and a restart asks the helper for nothing.
    expect "SetSetting turns artwork off" "$(gd_call SetSetting sv artwork b false)" '^s "ok"$'
    expect "DeleteArtwork answers ok" "$(gd_call DeleteArtwork)" '^s "ok"$'
    asked="$(helper_art_lines | wc -l)"
    gd_restart || { bad "$gd_unit did not answer after the restart"; return; }
    sleep "$art_pause"
    if [ -z "$(art_files)" ]; then pass "artwork off: no cover is fetched again"; else bad "artwork off: a cover arrived: $(art_files | tr '\n' ' ')"; fi
    if [ "$(helper_art_lines | wc -l)" -gt "$asked" ]; then bad "artwork off: the helper was asked: '$(helper_art_lines | tail -1)'"
    else pass "artwork off: the helper is asked for no art"; fi
    out="$(probe_gd "art psx boxart $disc_title")"
    expect "a multi-disc set's first disc title names a thumbnail ($disc_title)" "$out" '^HEADER ok webp [1-9][0-9]*$'
    check_session
    art_unplant
    rm -rf "${work:?}"
}

# gd_pid: ruya-gamedata's main process; gd_missed: the missed covers (a snap that does not exist may join meanwhile).
gd_pid() { systemctl show "$gd_unit" -p MainPID | prop MainPID; }
gd_missed() { grep ' boxart$' "$gd_state/missed-art" 2>/dev/null; }
# nm_on_at_boot: NetworkManager starts with networking on, though it is off now (it reads the file at its start only).
nm_on_at_boot() {
    sed -i 's/^NetworkingEnabled=false$/NetworkingEnabled=true/' "$nm_state" && sync "$nm_state" \
        && grep -qx 'NetworkingEnabled=true' "$nm_state"
}

check_offline() {
    local out since pid i start missed
    echo "--- offline: a cover refused while the network is away arrives when it is back (ADR-048 A38; needs the Internet)"
    art_plant || return
    missed="$(gd_missed)"
    nmcli networking off
    out="$(nmcli networking 2>&1 | tr -d '\r')"
    if [ "$out" = disabled ]; then pass "networking is off"; else bad "networking is '$out' after nmcli networking off"; return; fi
    if nm_on_at_boot; then pass "a reset now would bring networking back"; else bad "$nm_state does not say that networking is on at the next start"; return; fi
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    gd_restart || { bad "$gd_unit did not answer after the restart"; return; }
    for i in $(seq 1 "$art_tries"); do
        out="$(journalctl -u "$gd_unit" --since "$since" -o cat --no-pager 2>&1 | tr -d '\r' | grep -F "art: $art_id: ")"
        [ -n "$out" ] && break
        sleep 1
    done
    expect "offline: the cover is refused and asked again later" "$out" "^ruya-gamedata: art: $art_id: cover: the helper refused: (unreachable|timeout); asked again later\$"
    if [ -z "$(art_files)" ]; then pass "offline: no cover is stored"; else bad "offline: a cover arrived: $(art_files | tr '\n' ' ')"; fi
    pid="$(gd_pid)"
    nmcli networking on
    start="$SECONDS"
    for i in $(seq 1 "$offline_tries"); do [ -n "$(art_files cover)" ] && break; sleep 1; done
    if [ -n "$(art_files cover)" ]; then pass "the cover arrived $((SECONDS - start)) s after networking was turned on, without the 15-minute wait"
    else bad "no cover $((SECONDS - start)) s after networking was turned on"; fi
    out="$(gd_pid)"
    if [ -n "$pid" ] && [ "$out" = "$pid" ]; then pass "and without a restart of $gd_unit"; else bad "$gd_unit's process was '$pid', is '$out'"; fi
    if [ "$(gd_missed)" = "$missed" ]; then pass "the missed covers are as before the outage"; else bad "the outage changed the missed covers"; fi
    art_unplant
    rm -rf "${work:?}"
}

# offline_start: check_offline in a unit of its own, which outlives this ssh session and turns networking on again
# however it ends, a run that hangs included (RuntimeMaxSec: more than all of the check's waits together).
offline_start() {
    if systemctl is-active -q "$offline_unit"; then echo "FAIL: $offline_unit runs already: see offline-result"; return 1; fi
    rm -f "$offline_log"
    systemd-run --quiet --collect --unit="$offline_unit" -p RuntimeMaxSec=15min -p "ExecStopPost=/usr/bin/nmcli networking on" \
        -- bash -c 'exec bash "$0" offline-run > "$1" 2>&1' "$here/${0##*/}" "$offline_log" \
        || { echo "FAIL: cannot start $offline_unit"; return 1; }
    echo "info: networking goes off for about a minute; if this session ends, run: $0 offline-result"
    offline_result
}

# offline_result: the detached run's lines, once it ended; fails unless they end passed.
offline_result() {
    while systemctl is-active -q "$offline_unit"; do sleep 2; done
    if [ ! -s "$offline_log" ]; then echo "FAIL: no run of offline left its lines in $offline_log"; return 1; fi
    cat "$offline_log"
    case "$(tail -1 "$offline_log")" in "ALL CHECKS PASSED") return 0 ;; "SOME CHECKS FAILED") return 1 ;; esac
    echo "FAIL: the detached run did not reach its end"
    return 1
}

case "$mode" in
check|unit|fetch|art) trap art_unplant EXIT ;;
offline-run) trap 'nmcli networking on; art_unplant' EXIT ;;
offline) offline_start; exit ;;
offline-result) offline_result; exit ;;
*) echo "usage: $0 [check|unit|fetch|art|offline|offline-result]"; exit 2 ;;
esac
[ "$mode" = check ] || [ "$mode" = unit ] && check_unit
[ "$mode" = check ] || [ "$mode" = fetch ] && check_fetch
[ "$mode" = check ] || [ "$mode" = art ] && check_art
[ "$mode" = offline-run ] && check_offline
if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
