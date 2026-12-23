# The console's artwork setting (GameData1 GetSettings/SetSetting, ADR-048 A14 point 4) while a VM check changes it
# (RUY-1824): artwork_keep before the first SetSetting, artwork_restore on every way out. Sourced by vm-roms-check.sh,
# vm-platform-check.sh and vm-romfetch-check.sh as $here/lib/vm-artwork.sh: the same place as in the repository (vm-queue.ps1 copies it to
# /root/lib/).

# One file for both checks, outside their work folders: what a killed run left is put back by the next run of either.
artwork_kept="${CHECK_TMP:-/var/tmp}/ruya-artwork-was"
artwork_call() { busctl --system call org.ruyaos.GameData1 /org/ruyaos/GameData1 org.ruyaos.GameData1 "$@" 2>&1 | tr -d '\r'; }

# artwork_keep: keeps the setting as it is, once (a kept one is never overwritten: it is the console's own). Fails when
# the service does not say what it is: the caller must not change it then.
artwork_keep() {
    local was
    # The outermost run that holds it puts it back: a check it runs (manage runs vm-roms-check.sh) leaves it alone.
    export artwork_held_by="${artwork_held_by:-$$}"
    [ ! -f "$artwork_kept" ] || return 0
    was="$(artwork_call GetSettings | sed -n 's/.*"artwork" b \(true\|false\).*/\1/p')"
    [ -n "$was" ] && echo "$was" > "$artwork_kept"
}

# artwork_restore: puts the kept setting back; nothing kept, nothing done. The kept value stays when the service does
# not take it.
artwork_restore() {
    [ "${artwork_held_by:-$$}" = "$$" ] || return 0
    [ -f "$artwork_kept" ] || return 0
    [ "$(artwork_call SetSetting sv artwork b "$(cat "$artwork_kept")")" = 's "ok"' ] && rm -f "$artwork_kept" && return 0
    echo "FAIL: the artwork setting was not put back: it was $(cat "$artwork_kept"), kept in $artwork_kept"
    return 1
}
