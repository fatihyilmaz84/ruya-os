#!/usr/bin/env bash
# modes: baseline busy eject fmtrefuse fmtservice format gone meject mformat mounted mplugged plugged scan security watch
# Checks Devices1.Storage (udisks2, T-174) inside a running VM. Normally driven from the host by
# scripts/vm-storage-check.ps1, which hot-plugs a USB stick through the QEMU monitor
# (device_add usb-storage) between these steps. Run as root in the guest:
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-wait.sh root@127.0.0.1:/root/lib/
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-storage-check.sh root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-storage-check.sh <step>
# It formats disks, so it runs on the QEMU VM only (the DMI vendor), and never touches a disk the system runs from.
# Steps, in the order the host runs them:
#   baseline   service up, polkit allows ruya-shell exactly what it needs, ListVolumes (no stick yet),
#              another user is refused
#   format     waits for the blank USB disk the host attached, formats it exFAT (label RUYASTICK)
#   gone       waits until the host has detached the stick again
#   mounted    (RUY-1762) after the host attached the formatted stick: waits up to 40 s (STORAGE_MOUNTED_TRIES) until Devices1 lists it
#              (label RUYASTICK) mounted with its mount point inside /run/media/ruya-shell, and asserts nothing
#              else. vm-queue.ps1 runs it for the checks that declare `# needs: stick` (vm-roms-check.sh import,
#              scan); `plugged` has the assertions
#   watch      starts recording the Storage signals (busctl monitor)
#   plugged    after the host re-attached the formatted stick: VolumeAdded then VolumesChanged,
#              the volume is listed and mounted nosuid,nodev,noexec, writing works, a program on it
#              does not run, free_bytes is the real free space
#   scan       (T-331) the service's scan of the stick: ROMs and a backup folder, a stray file and a
#              script that must not run; used_bytes within 5 % of du, the categories add up, a tree
#              10 levels deep ends partial, nothing ran, VolumeScanChanged was sent, a second call
#              answers from the cache
#   busy       a process with its working directory on the stick makes Eject answer busy, the stick
#              stays mounted and listed
#   eject      Eject answers ok, the volume leaves the list, nothing stays mounted, no VolumeAdded
#              for the volumes that were there before
#   mformat    (T-184) waits for the second blank USB disk the host attached and gives it a GPT
#              with three partitions: two exFAT (RUYAPART1, RUYAPART2) and one ext2 (RUYARAW, a
#              filesystem the service does not mount)
#   mplugged   after the host re-attached that disk: the three partitions are listed with one and
#              the same "drive" value (not the first stick's), the exFAT ones mounted
#              nosuid,nodev,noexec, the ext2 one listed as "unknown" and not mounted, one
#              VolumeAdded per partition, VolumeAdded before VolumesChanged
#   meject     Eject of one partition takes the whole drive off: all three leave the list
#   fmtservice (RUY-56; only `vm-storage-check.ps1 -Format`: the console has no eraser before ruya-drive-format, ADR-070)
#              Devices1.Storage.Format on the one drive ListFormatDrives offers, whatever is on it (blank, or with
#              partitions): "ok" means started, GetFormat ends ok, one exFAT with the Turkish label, a new UUID, one
#              partition of type 7 in an MBR, mounted nosuid,nodev,noexec for the group ruya-media, writable, announced
#   fmtrefuse  after fmtservice: every refusal leaves the stick as it was (a checksum of all but its first 2 MiB, where the
#              filesystem marks itself mounted, and its UUID): bad arguments, nobody, a wrong admin, an open file (busy, mounted
#              again), the system's disk, and the token of before a replug
#   security   systemd-analyze --user security ruya-devices
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib/vm-wait.sh" || { echo "FAIL: lib/vm-wait.sh must be next to this script"; exit 1; }
svc=org.ruyaos.Devices1
path=/org/ruyaos/Devices1
st=org.ruyaos.Devices1.Storage
label=RUYASTICK
media=/run/media/ruya-shell   # where udisks mounts a removable volume for the shell
mounted_tries="${STORAGE_MOUNTED_TRIES:-40}"   # `mounted` waits this many seconds (the host fixtures shorten it)
log="${CHECK_TMP:-/tmp}/storage-signals.log"   # CHECK_TMP: the host fixtures run several at once (RUY-1968)
uid="$(id -u ruya-shell)"
as_shell() { runuser -u ruya-shell -- env XDG_RUNTIME_DIR="/run/user/$uid" "$@"; }
fail=0

# start_monitor: the signals of $svc go to $log, and it listens: a signal sent before its first line is lost. $monitor is
# its pid. The log is emptied here, not by the child: a run before this one left that line in it.
monitor_begun() { grep -q "^Monitoring bus message stream" "$log"; }
monitor_begun_or_gone() { monitor_begun || ! kill -0 "$monitor" 2>/dev/null; }
start_monitor() {
    : > "$log"
    nohup busctl --system monitor "$svc" >> "$log" 2>&1 &
    monitor=$!
    wait_for 10 monitor_begun_or_gone
    monitor_begun && return
    bad "busctl monitor did not start: $(head -c 200 "$log")"
    kill "$monitor" 2>/dev/null
    return 1
}
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }

polkit_expect() { # polkit_expect <action-id> <pid> <allow|deny> <text>; T-193
    local action="$1" pid="$2" want="$3" text="$4" rc
    # pkcheck answers "not authorized" (1) for an id polkit does not know too, so a mistyped or
    # removed id would pass as "refused": the id must be registered (pkaction exits 0) first.
    if ! pkaction --action-id "$action" >/dev/null 2>&1; then
        bad "polkit action $action is not registered (pkaction --action-id fails): its verdict means nothing"
        return
    fi
    pkcheck --action-id "$action" --process "$pid" >/dev/null 2>&1; rc=$?
    if [ "$want" = allow ]; then
        [ "$rc" = 0 ] && ok "$text" || bad "polkit verdict for $action: exit $rc (want 0)"
    else
        # Exactly 1 (not authorized): 2 would mean "asks for a password", a different policy, and any
        # other code (127, 126, a crash) means pkcheck itself broke and proves nothing.
        if [ "$rc" = 1 ]; then ok "$text (exit 1)"; elif [ "$rc" = 0 ]; then bad "polkit allows $action, it must not"; else bad "polkit verdict for $action: exit $rc (want 1, not authorized)"; fi
    fi
}

# What the rule 50-ruyaos-storage.rules allows ruya-shell. Every other udisks2 action there is, is refused (NO), including
# what udisks2's default policy would allow an active session: erasing and partitioning (ADR-070), unlocking, loop devices.
udisks_allowed="filesystem-mount filesystem-mount-other-seat eject-media eject-media-other-seat power-off-drive power-off-drive-other-seat"
polkit_all() { # polkit_all <pid>
    local a found=" "
    for a in $(pkaction 2>/dev/null | sed -n 's/^org\.freedesktop\.udisks2\.//p'); do
        found="$found$a "
        case " $udisks_allowed " in
        *" $a "*) polkit_expect "org.freedesktop.udisks2.$a" "$1" allow "polkit allows ruya-devices: $a" ;;
        *) polkit_expect "org.freedesktop.udisks2.$a" "$1" deny "polkit does not allow ruya-devices: $a" ;;
        esac
    done
    # The list was read, and holds what matters most.
    for a in $udisks_allowed modify-device modify-device-other-seat modify-device-system filesystem-mount-system filesystem-unmount-others; do
        case "$found" in *" $a "*) ;; *) bad "pkaction does not list org.freedesktop.udisks2.$a" ;; esac
    done
}

list() { busctl --system call "$svc" "$path" "$st" ListVolumes; }
# T-193: ListVolumes is read as JSON (busctl --json=short, python3 as in vm-update-check.sh), so the
# order of the keys in a dictionary does not matter. The reply is {"type":"aa{sv}","data":[[{key:
# {"type":..,"data":..}, ...}, ...]]}.
list_json() { busctl --system --json=short call "$svc" "$path" "$st" ListVolumes; }
# volume_count: the number of volumes; fails (and prints nothing) when the reply is not that JSON.
vol_count_py='
import json, sys
vols = json.load(sys.stdin)["data"][0]
if not isinstance(vols, list) or not all(isinstance(v, dict) for v in vols):
    sys.exit(1)
print(len(vols))
'
volume_count() { list_json 2>/dev/null | python3 -c "$vol_count_py" 2>/dev/null; }
# list_ok: ListVolumes answered a parsable list. A "left the list" wait must hold this first: an error
# reply (service down, call refused) has no volumes in it either, and would pass as "gone".
list_ok() { volume_count >/dev/null; }
# One field of the volume labelled $1: field_of LABEL KEY. Prints nothing when there is no such
# volume or key; booleans print as true/false.
vol_field_py='
import json, sys
label, key = sys.argv[1], sys.argv[2]
for v in json.load(sys.stdin)["data"][0]:
    if v.get("label", {}).get("data") == label:
        x = v.get(key, {}).get("data", "")
        print(str(x).lower() if isinstance(x, bool) else x)
        break
'
field_of() { list_json 2>/dev/null | python3 -c "$vol_field_py" "$1" "$2" 2>/dev/null; }
stick_id() { field_of "$label" id; }
# One field of the stick's dictionary.
field() { field_of "$label" "$1"; }
dev="${STORAGE_DEV:-/dev}"; sys="${STORAGE_SYS:-/sys}"   # the host fixtures have their own
# The disks the system runs from, by name. A VM started from usb-storage has its own disk among the USB ones, and first.
system_disks() {
    local m
    for m in /sysroot /boot /boot/efi /var; do findmnt -nro SOURCE "$m" 2>/dev/null; done | sed 's/\[.*//' | sort -u |
        while read -r m; do lsblk -nrso NAME,TYPE "$m" 2>/dev/null; done | awk '$2 == "disk" {print $1}' | sort -u
}
# The sticks: every USB disk but the system's. Fails, and names none, when the system's disk cannot be told.
usb_disks() {
    local own
    own="$(system_disks | tr '\n' ' ')"
    [ -n "$own" ] || { echo "the system's own disk is not known" >&2; return 1; }
    lsblk -dno NAME,TRAN | awk -v dev="$dev" -v own=" $own" '$2 == "usb" && !index(own, " " $1 " ") {print dev "/" $1}'
}
# The one stick; none when there are more.
usb_disk() { local all; all="$(usb_disks)" && [ "$(wc -w <<< "$all")" = 1 ] && echo "$all"; }

baseline() {
    echo "--- baseline: the service and its permissions"
    if as_shell systemctl --user is-active ruya-devices >/dev/null; then ok "ruya-devices is active"; else bad "ruya-devices not active"; fi
    owner="$(busctl --system status "$svc" 2>/dev/null | sed -n 's/^UID=//p' | head -1)"
    [ "$owner" = "$uid" ] && ok "the name is owned by ruya-shell" || bad "name owner uid '$owner'"
    if busctl --system introspect "$svc" "$path" "$st" >/dev/null 2>&1; then ok "the Storage interface is served"; else bad "no Storage interface"; fi
    # udisks2 is D-Bus activated: the service's first read has started it.
    if systemctl is-active udisks2 >/dev/null; then ok "udisks2.service is active"; else bad "udisks2.service not active"; fi
    pid="$(pgrep -u ruya-shell -x ruya-devices | head -1)"
    if [ -z "$pid" ]; then bad "no ruya-devices process"; else
        # pkcheck: exit 0 = authorized without a prompt, 1 = not authorized, 2 = would ask for a password.
        polkit_all "$pid"
        # An admin's PIN passes through it (RUY-56): the kernel gives the files of a process that is not dumpable to root.
        [ "$(stat -c %u "/proc/$pid/environ" 2>/dev/null)" = 0 ] && ok "ruya-devices is not dumpable" || bad "ruya-devices is dumpable"
    fi
    echo "ListVolumes (no stick yet):"; list
    # An empty answer below only means "no stick" if the reply parsed: a failed call or unparsable JSON is a FAIL.
    if count="$(volume_count)"; then ok "ListVolumes answers parsable JSON ($count volumes)"; else bad "ListVolumes did not answer parsable JSON"; fi
    if [ -z "$(stick_id)" ]; then ok "the stick is not there yet"; else bad "a volume labelled $label exists already"; fi
    if out="$(runuser -u nobody -- busctl --system call "$svc" "$path" "$st" ListVolumes 2>&1)"; then
        bad "nobody could call ListVolumes: $out"
    else
        echo "$out"; ok "storage call from nobody refused"
    fi
    for bad_id in "" "/org/freedesktop/UDisks2/block_devices/nope"; do
        r="$(busctl --system call "$svc" "$path" "$st" Eject s "$bad_id")"
        want='s "unknown-volume"'; [ -z "$bad_id" ] && want='s "invalid"'
        [ "$r" = "$want" ] && ok "Eject '$bad_id' answers $want" || bad "Eject '$bad_id' answered $r"
    done
}

format() {
    echo "--- format: the blank stick the host attached"
    n=0; disk=""
    while [ -z "$disk" ] && [ "$n" -lt 30 ]; do disk="$(usb_disk)"; [ -z "$disk" ] && sleep 1; n=$((n + 1)); done
    if [ -z "$disk" ]; then bad "no USB disk appeared"; return; fi
    ok "USB disk $disk appeared"
    mkfs.exfat -L "$label" "$disk" >/dev/null && ok "formatted exFAT, label $label" || bad "mkfs.exfat failed"
    sync
}

gone() {
    echo "--- gone: the host detached the stick"
    n=0; while [ -n "$(usb_disks)" ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    if left="$(usb_disks)" && [ -z "$left" ]; then ok "the USB disk is gone"; else bad "the USB disk is still there"; fi
    # The kernel is ahead of the service: ruya-devices publishes the removal (a VolumesChanged)
    # after its debounce. `watch` starts right after this step and would record that late signal
    # as the first VolumesChanged of the next plug, and the "signal order" check of mplugged fails
    # (it did on 0.0.46-t195, where logins are fast enough to start the recording within 0.3 s of
    # the detach). So wait until the service's own list is empty and its quiet time has passed.
    n=0; while [ "$(volume_count)" != 0 ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    if ! list_ok; then bad "ListVolumes failed (an error reply is not an empty list)"
    elif [ "$(volume_count)" = 0 ]; then ok "the service lists no volume"; else bad "the service still lists volumes"; fi
    sleep 2
}

watch() {
    echo "--- watch: recording Storage signals"
    pkill -f "busctl --system monitor $svc" 2>/dev/null
    start_monitor && ok "recording to $log"
}

# mounted: the stick is listed mounted inside $media (the wait vm-queue.ps1 makes before a check that needs a stick).
mounted() {
    echo "--- mounted: waiting for Devices1 to list $label mounted in $media"
    n=0; mp=""
    while [ "$n" -lt "$mounted_tries" ]; do
        if [ "$(field mounted)" = true ]; then
            mp="$(field mount_point)"
            case "$mp" in "$media"/*) break ;; esac
        fi
        mp=""; sleep 1; n=$((n + 1))
    done
    if [ -n "$mp" ]; then ok "ListVolumes lists $label mounted at $mp after ~$n s"; else bad "ListVolumes never listed $label mounted in $media"; list; fi
}

plugged() {
    echo "--- plugged: the stick was attached while the service ran"
    n=0; id=""
    while [ -z "$id" ] && [ "$n" -lt 40 ]; do id="$(stick_id)"; [ -z "$id" ] && sleep 1; n=$((n + 1)); done
    if [ -z "$id" ]; then bad "ListVolumes never listed $label"; list; return; fi
    ok "ListVolumes lists $label ($id) after ~$n s"
    # The mount happens before the list is published: the first listing is already mounted.
    mounted="$(field mounted)"; mp="$(field mount_point)"
    [ "$mounted" = true ] && ok "mounted: true" || bad "mounted='$mounted'"
    echo "filesystem=$(field filesystem) removable=$(field removable) read_only=$(field read_only) mount_point=$mp size=$(field size_bytes) free=$(field free_bytes)"
    [ "$(field filesystem)" = exfat ] && ok "filesystem exfat" || bad "filesystem $(field filesystem)"
    [ "$(field removable)" = true ] && ok "removable: true" || bad "removable $(field removable)"
    case "$(field drive)" in /org/freedesktop/UDisks2/drives/*) ok "drive: $(field drive)";; *) bad "drive '$(field drive)'";; esac
    field drive > /tmp/storage-first-drive # mplugged compares the second stick's drive with it
    [ -n "$mp" ] && [ -d "$mp" ] && ok "the mount point exists: $mp" || bad "mount point '$mp'"
    opts="$(findmnt -no OPTIONS "$mp" 2>/dev/null)"
    echo "mount options: $opts"
    if out="$(runuser -u nobody -- ls "$media" 2>&1)"; then bad "nobody can list $media: $out"; else ok "nobody cannot read $media"; fi
    for o in nosuid nodev noexec; do
        case ",$opts," in *",$o,"*) ok "mounted $o";; *) bad "mount option $o missing";; esac
    done
    # Signals: VolumeAdded for exactly this id, before VolumesChanged.
    sleep 1
    added="$(grep -ic "member=VolumeAdded" "$log")"
    [ "$added" = 1 ] && ok "exactly one VolumeAdded" || bad "VolumeAdded count $added"
    grep -q "$id" "$log" && ok "VolumeAdded carries the volume id" || bad "VolumeAdded without the id"
    first_add="$(grep -in "member=VolumeAdded" "$log" | head -1 | cut -d: -f1)"
    first_chg="$(grep -in "member=VolumesChanged" "$log" | head -1 | cut -d: -f1)"
    if [ -n "$first_add" ] && [ -n "$first_chg" ] && [ "$first_add" -lt "$first_chg" ]; then ok "VolumeAdded came before VolumesChanged"; else bad "signal order: added line '$first_add', changed line '$first_chg'"; fi
    # Writing works; running something from the stick does not.
    if echo hello > "$mp/test.txt" && [ "$(cat "$mp/test.txt")" = hello ]; then ok "writing to the stick works"; else bad "cannot write to $mp"; fi
    cp /usr/bin/true "$mp/prog" 2>/dev/null; chmod +x "$mp/prog" 2>/dev/null
    if out="$("$mp/prog" 2>&1)"; then bad "a program on the stick ran"; else echo "$out"; ok "a program on the stick does not run (noexec)"; fi
    # Free space is the filesystem's own, within a cluster of what the kernel says.
    kfree=$(( $(stat -f -c %a "$mp") * $(stat -f -c %S "$mp") )); sfree="$(field free_bytes)"
    echo "free: service $sfree, kernel $kfree"
    if [ -n "$sfree" ] && [ "$sfree" -gt 0 ] && [ $(( kfree - sfree )) -lt 4194304 ] && [ $(( sfree - kfree )) -lt 4194304 ]; then ok "free_bytes matches the filesystem"; else bad "free_bytes $sfree vs $kfree"; fi
    out="$(as_shell busctl --system call "$svc" "$path" "$st" ListVolumes >/dev/null 2>&1; echo $?)"
    [ "$out" = 0 ] && ok "ruya-shell can list" || bad "ruya-shell could not list"
}

busy() {
    echo "--- busy: a process works on the stick"
    id="$(stick_id)"; mp="$(field mount_point)"
    [ -n "$id" ] || { bad "no stick listed"; return; }
    (cd "$mp" && exec sleep 600) &
    holder=$!
    sleep 1
    r="$(busctl --system call "$svc" "$path" "$st" Eject s "$id")"
    [ "$r" = 's "busy"' ] && ok "Eject while a process uses the stick: busy" || bad "Eject answered $r"
    [ "$(field mounted)" = true ] && findmnt "$mp" >/dev/null && ok "still mounted and listed after busy" || bad "not mounted after busy"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
}

# T-331: what RuyaOS recognises on the stick. Files are made as root, the walk is the service's (ruya-shell,
# readdir and lstat only): the numbers must match du, nothing on the stick may have run, a tree deeper than
# the bound is partial. GetVolumeScan is read as JSON (busctl --json=short).
scan_py='
import json, sys
d = json.load(sys.stdin)["data"][0]
def g(k, default=""):
    return d.get(k, {}).get("data", default)
cats = g("categories", [])
if cats and isinstance(cats[0], list):
    cats = cats[0]
out = {"state": g("state"), "partial": g("partial", False), "used": g("used_bytes", 0), "other": g("other_bytes", 0)}
for c in cats:
    out["cat_" + c["key"]["data"]] = c["bytes"]["data"]
for k, v in sorted(out.items()):
    print(k + "=" + str(v).lower() if isinstance(v, bool) else k + "=" + str(v))
'
scan_of() { busctl --system --json=short call "$svc" "$path" "$st" GetVolumeScan s "$1" 2>/dev/null | python3 -c "$scan_py" 2>/dev/null; }
scan_get() { scan_of "$1" | sed -n "s/^$2=//p"; }

scan() {
    echo "--- scan: what RuyaOS finds on the stick"
    id="$(stick_id)"; mp="$(field mount_point)"
    [ -n "$id" ] && [ -n "$mp" ] || { bad "no stick listed"; return; }
    rm -f /tmp/scan-ran
    mkdir -p "$mp/RuyaOS/ROMs/snes" "$mp/RuyaOS-Backups/p"
    dd if=/dev/zero of="$mp/RuyaOS/ROMs/snes/a.bin" bs=1M count=3 status=none
    dd if=/dev/zero of="$mp/RuyaOS-Backups/p/b.tar.zst" bs=1M count=1 status=none
    dd if=/dev/zero of="$mp/stray.bin" bs=1M count=1 status=none
    printf '#!/bin/sh\ntouch /tmp/scan-ran\n' > "$mp/run.sh"; chmod +x "$mp/run.sh"
    # 10 levels deep: the bound is 6.
    deep="$mp/deep/1/2/3/4/5/6/7/8/9/10"
    mkdir -p "$deep"; echo x > "$deep/f.bin"
    sync
    r="$(busctl --system call "$svc" "$path" "$st" ScanVolume sb "$id" false)"
    [ "$r" = 's "ok"' ] && ok "ScanVolume answers ok" || bad "ScanVolume answered $r"
    n=0; while [ "$(scan_get "$id" state)" != done ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    [ "$(scan_get "$id" state)" = done ] && ok "the scan is done after ~$n s" || { bad "scan state '$(scan_get "$id" state)'"; scan_of "$id"; return; }
    scan_of "$id"
    # Sizes: allocated bytes, within 5 % of du (the tree below level 6 is a few kB).
    used="$(scan_get "$id" used)"; dub="$(du -sB1 "$mp" | cut -f1)"
    echo "used_bytes=$used du=$dub"
    if [ -n "$used" ] && [ "$dub" -gt 0 ] && [ $(( (used - dub) * 100 )) -lt $(( dub * 5 )) ] && [ $(( (dub - used) * 100 )) -lt $(( dub * 5 )) ]; then ok "used_bytes is within 5 % of du"; else bad "used_bytes $used vs du $dub"; fi
    games="$(scan_get "$id" cat_games)"; backups="$(scan_get "$id" cat_backups)"
    [ -n "$games" ] && [ "$games" -ge 3145728 ] && [ "$games" -lt 3500000 ] && ok "games: $games bytes" || bad "games '$games'"
    [ -n "$backups" ] && [ "$backups" -ge 1048576 ] && [ "$backups" -lt 1300000 ] && ok "backups: $backups bytes" || bad "backups '$backups'"
    other="$(scan_get "$id" other)"
    [ -n "$other" ] && [ "$other" -ge 1048576 ] && ok "other: $other bytes (the stray file and the rest)" || bad "other '$other'"
    [ $(( games + backups + other )) -eq "$used" ] && ok "the parts add up to used_bytes" || bad "parts $(( games + backups + other )) vs used $used"
    # Nothing on the stick was run or opened for its content.
    [ ! -e /tmp/scan-ran ] && ok "run.sh did not run" || bad "/tmp/scan-ran exists: something on the stick ran"
    # The deep tree is cut at the bound.
    [ "$(scan_get "$id" partial)" = true ] && ok "a tree 10 levels deep ends partial" || bad "partial '$(scan_get "$id" partial)'"
    sleep 1
    [ "$(grep -ic "member=VolumeScanChanged" "$log")" -ge 1 ] && ok "VolumeScanChanged was sent" || bad "no VolumeScanChanged"
    # A fresh result is kept: the same call answers ok at once, the numbers are the same.
    r="$(busctl --system call "$svc" "$path" "$st" ScanVolume sb "$id" false)"
    [ "$r" = 's "ok"' ] && [ "$(scan_get "$id" used)" = "$used" ] && ok "a second call answers from the cache" || bad "second ScanVolume answered $r"
    # A plain cancel keeps a finished result; force walks the volume again in one call (RUY-651).
    busctl --system call "$svc" "$path" "$st" CancelScan s "$id" >/dev/null 2>&1
    [ "$(scan_get "$id" state)" = done ] && [ "$(scan_get "$id" used)" = "$used" ] && ok "CancelScan keeps a finished result" || bad "CancelScan changed the result: '$(scan_get "$id" state)'"
    r="$(busctl --system call "$svc" "$path" "$st" ScanVolume sb "$id" true)"
    [ "$r" = 's "ok"' ] && ok "ScanVolume force answers ok" || bad "ScanVolume force answered $r"
    n=0; while [ "$(scan_get "$id" state)" != done ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    [ "$(scan_get "$id" state)" = done ] && [ "$(scan_get "$id" used)" = "$used" ] && ok "the forced scan is done again with the same numbers" || bad "forced scan state '$(scan_get "$id" state)'"
    for a in "" "/org/freedesktop/UDisks2/block_devices/nope"; do
        r="$(busctl --system call "$svc" "$path" "$st" ScanVolume sb "$a" false)"
        want='s "unknown-volume"'; [ -z "$a" ] && want='s "invalid"'
        [ "$r" = "$want" ] && ok "ScanVolume '$a' answers $want" || bad "ScanVolume '$a' answered $r"
    done
    [ "$(scan_get "no-such-volume" state)" = idle ] && ok "an unknown volume is idle" || bad "unknown volume state '$(scan_get "no-such-volume" state)'"
}

eject() {
    echo "--- eject"
    id="$(stick_id)"; mp="$(field mount_point)"
    [ -n "$id" ] || { bad "no stick listed"; return; }
    r="$(busctl --system call "$svc" "$path" "$st" Eject s "$id")"
    [ "$r" = 's "ok"' ] && ok "Eject answers ok" || bad "Eject answered $r"
    n=0; while { ! list_ok || [ -n "$(stick_id)" ]; } && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    if ! list_ok; then bad "ListVolumes failed (an error reply is not an empty list)"
    elif [ -z "$(stick_id)" ]; then ok "the volume left the list"; else bad "still listed"; fi
    findmnt "$mp" >/dev/null 2>&1 && bad "still mounted at $mp" || ok "nothing mounted at $mp"
    if usb_disks | grep -q .; then echo "note: the USB disk $(usb_disks) is still known to the kernel (QEMU keeps the device after PowerOff)"; else ok "the USB disk is gone from the kernel"; fi
    sleep 2
    # After the eject nothing must remount it: no new mount, no VolumeAdded beyond the first.
    [ "$(grep -ic "member=VolumeAdded" "$log")" = 1 ] && ok "no second VolumeAdded after the eject" || bad "VolumeAdded count $(grep -ic "member=VolumeAdded" "$log")"
    systemctl is-active udisks2 >/dev/null && ok "udisks2 still active" || bad "udisks2 not active"
    as_shell systemctl --user is-active ruya-devices >/dev/null && ok "ruya-devices still active" || bad "ruya-devices not active"
    pkill -f "busctl --system monitor $svc" 2>/dev/null
}

# --- formatting (RUY-56) ---
fmt_label="Küçük İş"
fmt_call() { busctl --system call "$svc" "$path" "$st" Format 'sssssa{sv}' "$@" 2>&1; }   # as root: no PIN
# fmt_drive KEY: a field of the one removable drive that may be formatted; fails unless there is exactly one.
fmt_drive_py='
import json, sys
rows = [d for d in json.load(sys.stdin)["data"][0] if d["refused"]["data"] == ""]
if len(rows) != 1:
    sys.exit(1)
x = rows[0][sys.argv[1]]["data"]
print(" ".join(x) if isinstance(x, list) else x)
'
fmt_drive() { busctl --system --json=short call "$svc" "$path" "$st" ListFormatDrives 2>/dev/null | python3 -c "$fmt_drive_py" "$1" 2>/dev/null; }
# The disk of that drive, from udisks; none when it is not one disk, or is the system's.
fmt_disk() {
    local d drive found=""
    drive="$(fmt_drive drive)"
    [ -n "$drive" ] || return 0
    for d in $(usb_disks); do
        [ "$(busctl --system get-property org.freedesktop.UDisks2 "/org/freedesktop/UDisks2/block_devices/${d##*/}" org.freedesktop.UDisks2.Block Drive 2>/dev/null)" = "o \"$drive\"" ] && found="$found $d"
    done
    [ "$(wc -w <<< "$found")" = 1 ] && echo "${found# }"
}
fmt_state_py='
import json, sys
x = json.load(sys.stdin)["data"][0][sys.argv[1]]["data"]
print(str(x).lower() if isinstance(x, bool) else x)
'
fmt_state() { busctl --system --json=short call "$svc" "$path" "$st" GetFormat 2>/dev/null | python3 -c "$fmt_state_py" "$1" 2>/dev/null; }
fmt_tries="${STORAGE_FORMAT_TRIES:-120}"
fmt_wait() { # until the format ended; prints "<state> <reason> <erased>"
    local n=0 s
    while s="$(fmt_state state)"; [ "$s" != ok ] && [ "$s" != failed ] && [ "$n" -lt "$fmt_tries" ]; do sleep 1; n=$((n + 1)); done
    echo "$s $(fmt_state reason) $(fmt_state erased)"
}
fmt_ready() { # waits for the drive; its token
    local n=0 t
    while t="$(fmt_drive token)"; [ -z "$t" ] && [ "$n" -lt "$mounted_tries" ]; do sleep 1; n=$((n + 1)); done
    echo "$t"
}
fmt_refused() { # fmt_refused <text> <wanted status> <Format arguments>
    local text="$1" want="$2" r; shift 2
    r="$(fmt_call "$@")"
    [ "$r" = "suu \"$want\" 0 0" ] && ok "Format: $text: $want" || bad "Format: $text answered '$r' (want $want)"
}

fmtservice() {
    echo "--- fmtservice: the service formats the attached drive"
    token="$(fmt_ready)"; disk="$(fmt_disk)"
    if [ -z "$token" ] || [ -z "$disk" ]; then bad "no drive to format"; busctl --system call "$svc" "$path" "$st" ListFormatDrives; return; fi
    parts="$(lsblk -nro TYPE "$disk" | grep -c '^part$')"; shown="$(fmt_drive volumes | wc -w)"; others="$(fmt_drive other_partitions)"
    echo "$disk: $parts partitions, $shown volumes listed, $others others; $(fmt_drive name), $(fmt_drive size_bytes) bytes"
    if [ "$parts" -gt 0 ]; then
        [ $(( shown + others )) = "$parts" ] && ok "volumes and other_partitions are all $parts partitions" || bad "$shown volumes and $others others of $parts partitions"
    else
        [ $(( shown + others )) -le 1 ] && ok "a drive without partitions is listed" || bad "$shown volumes and $others others without a partition"
    fi
    [ "$(fmt_drive size_bytes)" = "$(blockdev --getsize64 "$disk")" ] && ok "size_bytes is the whole drive's" || bad "size_bytes $(fmt_drive size_bytes)"
    [ "$(fmt_drive filesystems)" = exfat ] && ok "exFAT can be made" || bad "filesystems '$(fmt_drive filesystems)'"
    old="$(blkid -p -o value -s UUID "$disk" "$disk"[0-9]* 2>/dev/null)"
    before="$(fmt_state state)"; seq="$(cat "$sys/block/${disk##*/}/diskseq")"
    start_monitor || return
    r="$(fmt_call "$token" exfat "$fmt_label" "" "" 0)"
    [ "$r" = 'suu "ok" 0 0' ] && ok "Format answers ok: it has started (GetFormat was $before)" || { bad "Format answered '$r'"; kill "$monitor"; return; }
    end="$(fmt_wait)"; sleep 1; kill "$monitor" 2>/dev/null
    [ "$end" = "ok  true" ] && ok "GetFormat: ok, erased" || { bad "GetFormat ended '$end'"; return; }
    [ "$(cat "$sys/block/${disk##*/}/diskseq")" = "$seq" ] && ok "the erase did not change the diskseq" || bad "another diskseq after the erase"
    [ -n "$(fmt_state volume)" ] && [ "$(field_of "$fmt_label" id)" = "$(fmt_state volume)" ] && ok "the new volume is listed as '$fmt_label' and is GetFormat's" || { bad "volume '$(fmt_state volume)', listed '$(field_of "$fmt_label" id)'"; list; return; }
    [ "$(field_of "$fmt_label" filesystem)" = exfat ] && ok "filesystem exfat" || bad "filesystem $(field_of "$fmt_label" filesystem)"
    uuid="$(field_of "$fmt_label" fs_uuid)"
    if [ -n "$uuid" ] && ! grep -qxF "$uuid" <<< "$old"; then ok "a new UUID: $uuid"; else bad "UUID '$uuid', before: '$old'"; fi
    [ "$(lsblk -nro TYPE "$disk" | grep -c '^part$')" = 1 ] && [ "$(blkid -p -o value -s PTTYPE "$disk")" = dos ] && [ "$(lsblk -nrdo PARTTYPE "${disk}1")" = 0x7 ] && ok "an MBR with one partition of type 7" || bad "partitions: $(lsblk -nro NAME,TYPE,PARTTYPE "$disk" | tr '\n' ';')"
    mp="$(field_of "$fmt_label" mount_point)"; opts=",$(findmnt -no OPTIONS "$mp" 2>/dev/null),"
    echo "mounted at '$mp': $opts"
    for o in nosuid nodev noexec "gid=$(getent group ruya-media | cut -d: -f3)" dmask=0002 fmask=0133; do
        case "$opts" in *",$o,"*) ok "mounted $o";; *) bad "mount option $o missing";; esac
    done
    if echo hello > "$mp/test.txt" && sync && [ "$(cat "$mp/test.txt")" = hello ]; then ok "writing to it works"; else bad "cannot write to $mp"; fi
    [ "$(grep -c "Member=FormatChanged" "$log")" = 2 ] && ok "FormatChanged at the start and at the end" || bad "FormatChanged count $(grep -c "Member=FormatChanged" "$log")"
    added="$(grep -n "Member=VolumeAdded" "$log" | cut -d: -f1)"; last="$(grep -n "Member=FormatChanged" "$log" | tail -1 | cut -d: -f1)"
    [ -n "$added" ] && [ "$(wc -w <<< "$added")" = 1 ] && [ "$added" -lt "${last:-0}" ] && ok "one VolumeAdded, before the last FormatChanged" || bad "VolumeAdded at '$added', FormatChanged at '$last'"
    [ "$(fmt_drive other_partitions)" = 0 ] && [ "$(fmt_drive token)" != "$token" ] && ok "the drive has another token now" || bad "other_partitions '$(fmt_drive other_partitions)', token '$(fmt_drive token)'"
}

# What must not change: the UUID and all but the first 2 MiB (the partition starts at 1 MiB, and its boot region says whether
# it is mounted).
fmt_sum() { sync; echo "$(tail -c +2097153 "$1" | sha256sum | cut -d' ' -f1) $(blkid -p -o value -s UUID "${1}1")"; }

fmtrefuse() {
    echo "--- fmtrefuse: a refused format leaves the drive as it was"
    token="$(fmt_ready)"; disk="$(fmt_disk)"; mp="$(field_of "$fmt_label" mount_point)"
    if [ -z "$token" ] || [ -z "$disk" ] || [ -z "$mp" ] || [ "$(field_of "$fmt_label" drive)" != "$(fmt_drive drive)" ]; then bad "no drive from fmtservice"; return; fi
    head -c 3000000 /dev/urandom > "$mp/keep.bin"
    sum="$(fmt_sum "$disk")"
    for l in "" "123456789012" "a/b" 'a\b' "$(printf 'a\nb')"; do fmt_refused "the label '$l'" invalid "$token" exfat "$l" "" "" 0; done
    fmt_refused "no token" invalid "" exfat GAMES "" "" 0
    fmt_refused "a key in args" invalid "$token" exfat GAMES "" "" 1 force b true
    fmt_refused "ext4" unsupported "$token" ext4 GAMES "" "" 0
    fmt_refused "a token nobody was given" changed 00000000000000000000000000000000 exfat GAMES "" "" 0
    if out="$(runuser -u nobody -- busctl --system call "$svc" "$path" "$st" Format 'sssssa{sv}' "$token" exfat GAMES "" "" 0 2>&1)"; then bad "nobody could call Format: $out"; else ok "Format from nobody refused"; fi
    r="$(as_shell busctl --system call "$svc" "$path" "$st" Format 'sssssa{sv}' "$token" exfat GAMES no-such-admin 0000 0 2>&1)"
    [ "$r" = 'suu "forbidden" 0 0' ] && ok "ruya-shell without the active admin: forbidden" || bad "ruya-shell with a wrong admin answered '$r'"
    # The system's own disk: not offered, or (started from USB) refused by name.
    root="$(system_disks | tr '\n' ' ')"
    offered="$(busctl --system --json=short call "$svc" "$path" "$st" ListFormatDrives | python3 -c '
import json, sys
print(sum(d["refused"]["data"] != "system-drive" for d in json.load(sys.stdin)["data"][0]))' 2>/dev/null)"
    others="$(usb_disks | wc -l)"
    [ -n "$root" ] && [ -n "$offered" ] && [ "$offered" = "$others" ] && ok "the system's disk ($root) is not offered" || bad "$offered drives offered, $others USB disks beside the system's '$root'"
    # A process with an open file: started, then busy, and mounted again.
    sleep 600 < "$mp/keep.bin" & holder=$!
    sleep 1
    r="$(fmt_call "$token" exfat GAMES "" "" 0)"; end="$(fmt_wait)"
    [ "$r" = 'suu "ok" 0 0' ] && [ "$end" = "failed busy false" ] && ok "an open file: failed, busy, nothing erased" || bad "an open file: '$r', then '$end'"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    [ "$(field_of "$fmt_label" mounted)" = true ] && ok "mounted as before" || bad "not mounted after busy"
    [ "$(fmt_sum "$disk")" = "$sum" ] && ok "the drive is unchanged" || bad "the drive changed"
    # The same stick plugged in again: same serial, size and UUID, another attachment.
    token="$(fmt_ready)"; name="${disk##*/}"; seq="$(cat "$sys/block/$name/diskseq")"
    umount "$mp" && echo 1 > "$sys/block/$name/device/delete"
    n=0; while usb_disks | grep -qxF "$disk" && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    for h in "$sys"/class/scsi_host/host*/scan; do echo "- - -" > "$h"; done
    new="$(fmt_ready)"; disk="$(fmt_disk)"
    if [ -z "$disk" ] || [ "$(cat "$sys/block/${disk##*/}/diskseq")" = "$seq" ]; then bad "the replug gave no new attachment"; return; fi
    [ -n "$new" ] && [ "$new" != "$token" ] && ok "after a replug the drive has another token" || bad "token '$new' after a replug, '$token' before"
    fmt_refused "the token of before the replug" changed "$token" exfat GAMES "" "" 0
    [ "$(fmt_sum "$disk")" = "$sum" ] && ok "the drive is still unchanged" || bad "the drive changed after the replug"
}

part1=RUYAPART1
part2=RUYAPART2
rawpart=RUYARAW

# T-184: a stick with several partitions. The service announces VolumeAdded once per partition
# (also for the one it does not mount); the shell groups them by the "drive" value and toasts once.
mformat() {
    echo "--- mformat: a second blank stick, three partitions"
    n=0; disk=""
    while [ -z "$disk" ] && [ "$n" -lt 30 ]; do disk="$(usb_disk)"; [ -z "$disk" ] && sleep 1; n=$((n + 1)); done
    if [ -z "$disk" ]; then bad "no USB disk appeared"; return; fi
    ok "USB disk $disk appeared"
    if printf 'label: gpt\n,24M\n,24M\n,\n' | sfdisk -q "$disk"; then ok "partitioned $disk (3 partitions)"; else bad "sfdisk failed"; return; fi
    udevadm settle
    n=0; while [ ! -b "${disk}3" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    if [ -b "${disk}1" ] && [ -b "${disk}2" ] && [ -b "${disk}3" ]; then ok "the three partition nodes exist"; else bad "partition nodes missing"; return; fi
    mkfs.exfat -L "$part1" "${disk}1" >/dev/null && ok "${disk}1: exFAT $part1" || bad "mkfs.exfat ${disk}1 failed"
    mkfs.exfat -L "$part2" "${disk}2" >/dev/null && ok "${disk}2: exFAT $part2" || bad "mkfs.exfat ${disk}2 failed"
    # ext2 is a filesystem udisks knows and the service does not mount ("unknown" in the contract).
    mkfs.ext2 -q -F -L "$rawpart" "${disk}3" && ok "${disk}3: ext2 $rawpart" || bad "mkfs.ext2 ${disk}3 failed"
    sync
    # The service mounts the partitions as they get their filesystem; let go before the host detaches.
    sleep 2
    for p in 1 2 3; do umount "${disk}$p" 2>/dev/null; done
    sync
}

mplugged() {
    echo "--- mplugged: the three-partition stick was attached while the service ran"
    n=0
    while { [ -z "$(field_of "$part1" id)" ] || [ -z "$(field_of "$part2" id)" ] || [ -z "$(field_of "$rawpart" id)" ]; } && [ "$n" -lt 40 ]; do sleep 1; n=$((n + 1)); done
    id1="$(field_of "$part1" id)"; id2="$(field_of "$part2" id)"; id3="$(field_of "$rawpart" id)"
    if [ -z "$id1" ] || [ -z "$id2" ] || [ -z "$id3" ]; then bad "not all partitions were listed (after ~$n s): '$id1' '$id2' '$id3'"; list; return; fi
    ok "ListVolumes lists all three partitions after ~$n s"
    d1="$(field_of "$part1" drive)"; d2="$(field_of "$part2" drive)"; d3="$(field_of "$rawpart" drive)"
    echo "drive values: '$d1' '$d2' '$d3'"
    if [ -n "$d1" ] && [ "$d1" = "$d2" ] && [ "$d1" = "$d3" ]; then ok "the three partitions share one non-empty drive value"; else bad "drive values differ or are empty"; fi
    [ "$(field_of "$part1" filesystem)" = exfat ] && [ "$(field_of "$part2" filesystem)" = exfat ] && ok "both exFAT partitions report exfat" || bad "filesystems '$(field_of "$part1" filesystem)' '$(field_of "$part2" filesystem)'"
    [ "$(field_of "$part1" mounted)" = true ] && [ "$(field_of "$part2" mounted)" = true ] && ok "both exFAT partitions are mounted" || bad "exFAT partitions not both mounted"
    for l in "$part1" "$part2"; do
        mp="$(field_of "$l" mount_point)"
        opts="$(findmnt -no OPTIONS "$mp" 2>/dev/null)"
        for o in nosuid nodev noexec; do
            case ",$opts," in *",$o,"*) ok "$l mounted $o";; *) bad "$l: mount option $o missing ($opts)";; esac
        done
    done
    # The unsupported partition stays listed, as "unknown", and is never mounted.
    [ "$(field_of "$rawpart" filesystem)" = unknown ] && ok "the ext2 partition is listed as unknown" || bad "ext2 partition filesystem '$(field_of "$rawpart" filesystem)'"
    [ "$(field_of "$rawpart" mounted)" = false ] && ok "the ext2 partition is not mounted" || bad "ext2 partition mounted='$(field_of "$rawpart" mounted)'"
    [ "$(field_of "$rawpart" removable)" = true ] && ok "the ext2 partition is removable" || bad "ext2 partition removable"
    first="$(cat /tmp/storage-first-drive 2>/dev/null)"
    if [ -z "$first" ]; then bad "no drive recorded for the first stick (plugged did not run)"
    elif [ "$d1" != "$first" ]; then ok "not the same drive as the first stick ($first)"
    else bad "the partitioned stick has the first stick's drive: $d1"; fi
    # Signals: one VolumeAdded per partition, each before the VolumesChanged that lists it.
    sleep 1
    added="$(grep -ic "member=VolumeAdded" "$log")"
    [ "$added" = 3 ] && ok "three VolumeAdded, one per partition" || bad "VolumeAdded count $added (want 3)"
    for id in "$id1" "$id2" "$id3"; do
        grep -q "$id" "$log" && ok "VolumeAdded carries $id" || bad "no signal carries $id"
    done
    first_add="$(grep -in "member=VolumeAdded" "$log" | head -1 | cut -d: -f1)"
    first_chg="$(grep -in "member=VolumesChanged" "$log" | head -1 | cut -d: -f1)"
    if [ -n "$first_add" ] && [ -n "$first_chg" ] && [ "$first_add" -lt "$first_chg" ]; then ok "VolumeAdded came before VolumesChanged"; else bad "signal order: added line '$first_add', changed line '$first_chg'"; fi
}

meject() {
    echo "--- meject: ejecting one partition takes the whole drive off"
    id1="$(field_of "$part1" id)"; mp1="$(field_of "$part1" mount_point)"; mp2="$(field_of "$part2" mount_point)"
    [ -n "$id1" ] || { bad "no partition listed"; return; }
    r="$(busctl --system call "$svc" "$path" "$st" Eject s "$id1")"
    [ "$r" = 's "ok"' ] && ok "Eject answers ok" || bad "Eject answered $r"
    n=0; while { ! list_ok || [ -n "$(field_of "$part1" id)" ] || [ -n "$(field_of "$part2" id)" ] || [ -n "$(field_of "$rawpart" id)" ]; } && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
    if ! list_ok; then bad "ListVolumes failed (an error reply is not an empty list)"
    elif [ -z "$(field_of "$part1" id)" ] && [ -z "$(field_of "$part2" id)" ] && [ -z "$(field_of "$rawpart" id)" ]; then ok "all three partitions left the list"; else bad "a partition is still listed"; fi
    for mp in "$mp1" "$mp2"; do
        findmnt "$mp" >/dev/null 2>&1 && bad "still mounted at $mp" || ok "nothing mounted at $mp"
    done
    systemctl is-active udisks2 >/dev/null && ok "udisks2 still active" || bad "udisks2 not active"
    as_shell systemctl --user is-active ruya-devices >/dev/null && ok "ruya-devices still active" || bad "ruya-devices not active"
    pkill -f "busctl --system monitor $svc" 2>/dev/null
}

# scripts/lint-vm-checks.ps1 sources this file with the variable set to run its helpers on canned data.
if [ "${VM_CHECK_LIB_ONLY:-0}" = 1 ]; then return 0 2>/dev/null || exit 0; fi

maker="$(cat "${STORAGE_VENDOR:-/sys/class/dmi/id/sys_vendor}" 2>/dev/null)"
[ "$maker" = QEMU ] || { echo "STORAGE CHECK NOT RUN: its steps format disks, and this is not the QEMU VM (its vendor is '$maker')"; exit 2; }

step="${1:-}"
case "$step" in
baseline) baseline ;;
mformat) mformat ;;
mplugged) mplugged ;;
meject) meject ;;
format) format ;;
gone) gone ;;
watch) watch ;;
mounted) mounted ;;
plugged) plugged ;;
scan) scan ;;
busy) busy ;;
eject) eject ;;
fmtservice) fmtservice ;;
fmtrefuse) fmtrefuse ;;
security) as_shell systemd-analyze --user security ruya-devices --no-pager | tail -15 ;;
*) echo "usage: $0 baseline|format|gone|watch|mounted|plugged|scan|busy|eject|mformat|mplugged|meject|fmtservice|fmtrefuse|security" >&2; exit 2 ;;
esac
if [ "$fail" = 0 ]; then
    echo "STEP OK: $step"
else
    echo "STEP FAILED: $step"
fi
exit "$fail"
