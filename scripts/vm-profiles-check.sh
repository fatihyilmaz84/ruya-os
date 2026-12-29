#!/usr/bin/env bash
# modes: create guests introspect lifecycle security state private helper follow
# signs-out: guests follow lifecycle
# Looks at the Profiles service inside a running VM (T-120). Copy it over and run it as root:
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-profiles-check.sh image/security-baseline.json root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-profiles-check.sh [introspect|state|security|create|lifecycle|guests|private|helper|follow]
# follow (RUY-1275, ADR-045 amendment 2026-11-28, after create; ADMIN_ID/ADMIN_PIN/KID_ID override p1/1234 and
# the second profile without a PIN): PASS/FAIL, exit 1 on a failure: ruya-notifications and ruya-platform saw
# each switch of the active profile (Lock, kid, Lock, admin, kid, admin: PropertiesChanged alone) and a guest
# made and removed while the admin is signed in (ProfilesChanged alone), each within 5 s
# (FOLLOW_TRIES, 0.2 s apart): Notifications1 refuses a settings write while it sees nobody, its Quiet is the
# active profile's (kid false, admin true; both put back afterwards), a removed guest's items are gone;
# Platform1's ListPermissions answers ok for the new guest (SetPermission for it is not-allowed: a temporary
# guest keeps nothing) and invalid-argument once it is removed; a kept profile made, given a permission and
# deleted shows the permission file sweep (ruya-platform's 'permissions of X removed with the profile' line)
# and the end of its library data (/var/lib/ruyaos/library/X.json, made by SetHomeRowHidden, ADR-062);
# ruya-platform logs each active profile. Ends locked.
# security: the unit is active, and systemd-analyze security of ruya-profiles and of the accounts
# helper (ADR-049), recorded for image/security-baseline.json.
# No argument = state: what the service lists and what is on disk.
# create: on an empty store, creates an admin "Check Admin" (PIN 1234) and a standard profile
# "Check Kid" over the bus as root (no UI), then prints the state and the modes of the account
# files useradd rewrote (T-126: the unit's UMask must not leak into them). It also asks for a
# profile with role guest (RUY-716, RUY-728): FAIL (exit 1) unless the answer is not-allowed and
# no new ruya-p* user appeared. Then (RUY-1347) it makes the user of the next id by hand (as an
# older install left ruya-p1 on the Dell) and asks for a standard profile: FAIL unless the answer is
# ok with the id after it, the leftover user is untouched and the new user exists; the profile and
# the leftover are removed again.
# lifecycle (T-118, RUY-74; after create: p1 is the admin with PIN 1234, p2 the kid): PASS/FAIL, exit 1 on a failure:
# the Profile record's seven keys; UpdateProfile is not-allowed with nobody signed in and for a standard profile that
# names another, ok for itself and for an admin, invalid for a role, name-taken in any case; ListLooks has the player
# name and never a console name or has_pin; the store stays 600. Then it deletes p2 and is refused for the last admin.
# Signs p2 and p1 in, and ends locked.
# guests (RUY-125, after create): temporary guests with PASS/FAIL lines and exit 1 on a failure:
# three CreateGuest are ok and a fourth not-allowed, each user has a uid in 50000-59999 and the
# comment "RuyaOS profile (guest)" and gid == uid, ListProfiles never lists one, VerifyPin with a wrong PIN leaves
# ActiveProfile alone, RemoveGuest leaves no user and no home and the next guest's uid is greater,
# Lock wipes every guest. Host fixtures: scripts/test-vm-checks.sh.
# private (RUY-1130, ADR-049, after create; copy image/security-baseline.json next to the script):
# PASS/FAIL, exit 1 on a failure: the store directory is 700 and the store 600, both
# ruya-profiles:ruya-profiles, ruya-profiles sees its store, and every other ruya-* system unit that runs as root, but the baseline's private_state
# exceptions, lists /var/lib/ruyaos/profiles and the aliases (/sysroot) in InaccessiblePaths and,
# when it runs, sees neither the store nor its /sysroot/ostree/deploy/*/var copy from its mount
# namespace (nsenter -m), and, when it holds cap_dac_read_search, has a SystemCallFilter allow list
# without open_by_handle_at; a transient with ruya-play's capabilities answers DENIED for the store
# through /proc/<ruya-profiles pid>/root (it is not dumpable; READ, no answer or a failed systemd-run
# FAIL), and so does a transient with ruya-store's capabilities that takes the ruya-profiles uid with
# setpriv (CAP_SETUID: the same uid meets dumpable=0, ADR-049), while this root shell can read it (the
# probes are not vacuous). ruya-profiles runs no program (ADR-049), so it has no dumpable children.
# helper (ADR-049, RUY-1264, after create): ruya-profiles runs as the user ruya-profiles (all four
# uids) with every capability set 0; the accounts helper's socket is 660 root:ruya-profiles; a root
# request is not-allowed, nobody cannot connect, the ruya-profiles uid gets bad-request for a path,
# not-a-profile-user for `delete shell` (ruya-shell stays) and ok for a user that is gone; the
# helper's journal has the `create` lines of the create mode.
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
svc=org.ruyaos.Profiles1
path=/org/ruyaos/Profiles1
# The store (RUY-1130): its own 0700 directory.
# RUYA_STATE_ROOT is for the host fixtures only; the units hide the real $hidden.
state_root="${RUYA_STATE_ROOT:-/var/lib/ruyaos}"
store_dir="$state_root/profiles"
store="$store_dir/profiles.toml"
hidden=/var/lib/ruyaos/profiles
# The host's views of the same store (RUYA_PROC_ROOT, RUYA_SYSROOT: host fixtures only).
proc_root="${RUYA_PROC_ROOT:-/proc}"
sysroot="${RUYA_SYSROOT:-/sysroot}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fails=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
call() { busctl --system --json=short call "$svc" "$path" "$svc" "$@"; }
# field <n> < reply: data[n] of a busctl --json reply ("" when it is not one)
field() {
    python3 -c 'import json, sys
try: print(json.load(sys.stdin)["data"][int(sys.argv[1])])
except Exception: print("")' "$1" | tr -d '\r'
}
# first_fields < reply: the first member of every struct in data[0], one per line
first_fields() {
    python3 -c 'import json, sys
try:
    for row in json.load(sys.stdin)["data"][0]: print(row[0])
except Exception: pass' | tr -d '\r'
}
# records < reply: every a{sv} record in data[0] as "<id> <key>=<value> ...", the keys in alphabetical order
records() {
    python3 -c 'import json, sys
try:
    for row in json.load(sys.stdin)["data"][0]:
        print(row["id"]["data"], *("%s=%s" % (k, json.dumps(v["data"], ensure_ascii=False)) for k, v in sorted(row.items())))
except Exception: pass' | tr -d '\r'
}
ids() { records | cut -d' ' -f1; }
# update <want> <what> <id> <count> <key s value...>: UpdateProfile answers want
update() {
    local want="$1" what="$2" out; shift 2
    out="$(call UpdateProfile 'sa{sv}' "$@")"
    if [ "$(echo "$out" | field 0)" = "$want" ]; then pass "UpdateProfile, $what: $want"; else fail "UpdateProfile, $what: want $want: $out"; fi
}
# profile_users: the Unix users of every profile and guest (ruya-p*), sorted, one per line
profile_users() { getent passwd | tr -d '\r' | awk -F: '$1 ~ /^ruya-p/ { print $1 }' | sort; }
# modes_of <path>: "<octal mode> <user>:<group>" ("" when it is not there)
modes_of() { stat -c '%a %U:%G' "$1" 2>/dev/null | tr -d '\r'; }
# expect_modes <path> <want>
expect_modes() {
    local got
    got="$(modes_of "$1")"
    if [ "$got" = "$2" ]; then pass "$1 is $2"; else fail "$1 is '${got:-missing}', want $2"; fi
}
# prop <name> < `systemctl show -p ...` output: the value of one property
prop() { tr -d '\r' | sed -n "s/^$1=//p" | head -1; }

case "${1:-state}" in
introspect)
    busctl --system introspect "$svc" "$path" "$svc"
    ;;
security)
    systemctl is-active ruya-profiles
    # ADR-049: the service as its own user and the accounts helper, recorded for the baseline.
    for unit in ruya-profiles.service ruya-accounts@check.service; do
        echo "--- systemd-analyze security $unit"
        systemd-analyze security --no-pager "$unit" | tail -1
    done
    echo "unit hardening: scripts/vm-security-check.sh (one place, with a baseline)"
    ;;
create)
    echo "--- CreateProfile: first admin (empty store, no admin credentials needed)"
    busctl --system call "$svc" "$path" "$svc" CreateProfile 'ssa{sv}s' "" "" 2 name s "Check Admin" role s admin 1234
    admin="$(busctl --system call "$svc" "$path" "$svc" ListProfiles | grep -o '"p[0-9]*"' | head -1 | tr -d '"')"
    echo "--- CreateProfile: standard profile, with the admin ($admin) PIN"
    busctl --system call "$svc" "$path" "$svc" CreateProfile 'ssa{sv}s' "$admin" 1234 2 name s "Check Kid" role s standard ""
    echo "--- CreateProfile: role guest (RUY-716, no new kept guests): expect not-allowed, no user made"
    before="$(profile_users)"
    out="$(call CreateProfile 'ssa{sv}s' "$admin" 1234 2 name s "Check Guest" role s guest "")"
    echo "$out"
    st="$(echo "$out" | field 0)"
    if [ "$st" = not-allowed ]; then pass "CreateProfile role guest: not-allowed"; else fail "CreateProfile role guest answered '$st', want not-allowed: $out"; fi
    made="$(comm -13 <(echo "$before") <(profile_users) | tr '\n' ' ')"
    if [ -z "${made// /}" ]; then pass "CreateProfile role guest made no user"; else fail "CreateProfile role guest made the user(s) $made"; fi
    # RUY-1347: the next id's user exists already (left by an older install, as on the Dell after
    # RUY-1130): the service skips that id instead of answering failed, and the leftover stays.
    last="$(call ListProfiles | ids | sed -n 's/^p\([0-9][0-9]*\)$/\1/p' | sort -n | tail -1)"
    taken="p$(( ${last:-0} + 1 ))"
    want="p$(( ${last:-0} + 2 ))"
    echo "--- CreateProfile over a leftover user ruya-$taken (RUY-1347): expect ok as $want"
    useradd --create-home --home-dir "/var/home/ruya-$taken" --user-group --shell /usr/sbin/nologin \
        --comment "RuyaOS profile" -K UID_MAX=49999 -K GID_MAX=49999 "ruya-$taken"
    leftover="$(getent passwd "ruya-$taken" | tr -d '\r')"
    if [ -n "$leftover" ]; then
        out="$(call CreateProfile 'ssa{sv}s' "$admin" 1234 2 name s "Check Taken" role s standard "")"
        echo "$out"
        st="$(echo "$out" | field 0)"
        id="$(echo "$out" | field 1)"
        if [ "$st" = ok ] && [ "$id" = "$want" ]; then pass "CreateProfile over the leftover ruya-$taken: ok as $want"
        else fail "CreateProfile over the leftover ruya-$taken answered '$st' '$id', want ok $want: $out"; fi
        if [ "$(getent passwd "ruya-$taken" | tr -d '\r')" = "$leftover" ]; then pass "the leftover ruya-$taken is untouched"
        else fail "the leftover ruya-$taken changed or is gone"; fi
        if getent passwd "ruya-$want" >/dev/null; then pass "the user ruya-$want was made"; else fail "no user ruya-$want"; fi
        # Leave the state as before: the profile and the leftover go.
        [ "$st" = ok ] && call DeleteProfile sss "$admin" 1234 "$id" >/dev/null
        userdel --remove "ruya-$taken"
    else
        fail "could not make the leftover user ruya-$taken"
    fi
    bash "$0" state
    echo "--- account files (expect 644 passwd/group, 0 shadow/gshadow)"
    stat -c '%a %U:%G %n' /etc/passwd /etc/group /etc/shadow /etc/gshadow
    if [ "$fails" != 0 ]; then echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
lifecycle)
    # T-118, RUY-74: after `create`, change and delete the standard profile (p2) with the admin (p1, PIN 1234)
    # signed in, then show that the admin is refused for its own deletion and that the Unix user and home are gone.
    echo "--- the Profile record: its seven keys, a look for everybody"
    shape='^p[0-9]+ avatar="[a-z0-9_]*" color="[a-z0-9_]+" has_pin=(true|false) id="p[0-9]+" name=".+" player_name=".*" role="[a-z]+"$'
    out="$(call ListProfiles | records)"
    echo "$out"
    if [ -n "$out" ] && ! echo "$out" | grep -qvE "$shape"; then pass "every profile has the record's keys"; else fail "a record is not id, name, player_name, avatar, color, role, has_pin: $out"; fi
    echo "--- UpdateProfile: the active profile decides"
    call Lock >/dev/null
    update not-allowed "nobody signed in" p2 1 name s "Renamed Kid"
    call SwitchTo ss p2 "" >/dev/null
    update not-allowed "a standard profile for the admin" p1 1 name s "Renamed Admin"
    update ok "a standard profile for itself" p2 2 player_name s Ace color s pink
    call SwitchTo ss p1 1234 >/dev/null
    update invalid "a role is no change" p2 1 role s admin
    update name-taken "the admin's name in capitals" p2 1 name s "CHECK ADMIN"
    update ok "the admin for the kid" p2 1 name s "Renamed Kid"
    out="$(call ListProfiles | records | grep '^p2 ')"
    case "$out" in
    *' color="pink" has_pin=false id="p2" name="Renamed Kid" player_name="Ace" role="standard"') pass "the changes are listed, and only they" ;;
    *) fail "p2 after the changes: '$out'" ;;
    esac
    echo "--- ListLooks: what a game may be told, never the name on this console"
    out="$(call ListLooks)"
    case "$out" in *'"Ace"'*) pass "ListLooks has the player name" ;; *) fail "ListLooks without the player name: $out" ;; esac
    case "$out" in *'Renamed Kid'* | *'Check Admin'* | *has_pin* | *'"name"'*) fail "ListLooks tells a console name or a PIN: $out" ;; *) pass "ListLooks has no console name and no PIN" ;; esac
    expect_modes "$store" "600 ruya-profiles:ruya-profiles"
    call Lock >/dev/null
    echo "--- DeleteProfile p1 (last admin): expect not-allowed"
    busctl --system call "$svc" "$path" "$svc" DeleteProfile sss p1 1234 p1
    echo "--- DeleteProfile p2"
    busctl --system call "$svc" "$path" "$svc" DeleteProfile sss p1 1234 p2
    bash "$0" state
    echo "--- account files (expect 644 passwd/group, 0 shadow/gshadow)"
    stat -c '%a %U:%G %n' /etc/passwd /etc/group /etc/shadow /etc/gshadow
    if [ "$fails" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
guests)
    # RUY-125: temporary guests over the bus as root, with assertions. Needs an admin to sign in:
    # after `create` that is p1 with PIN 1234 (ADMIN_ID / ADMIN_PIN override it). Starts with a
    # Lock and ends locked (the picker). RUYA_HOME_ROOT is for the host fixtures only.
    admin="${ADMIN_ID:-p1}"
    admin_pin="${ADMIN_PIN:-1234}"
    homes="${RUYA_HOME_ROOT:-/var/home}"
    etc="${RUYA_ETC_ROOT:-/etc}"
    active() {
        busctl --system --json=short get-property "$svc" "$path" "$svc" ActiveProfile | python3 -c 'import json, sys
try: print(json.load(sys.stdin)["data"])
except Exception: print("?")' | tr -d '\r'
    }
    # guest_uid <id>: the uid of ruya-<id> when it is a temporary guest user (comment, home), else ""
    guest_uid() {
        getent passwd "ruya-$1" | tr -d '\r' |
            awk -F: -v home="/var/home/ruya-$1" '$5 == "RuyaOS profile (guest)" && $6 == home { print $3 }'
    }
    # guest_gid <id>: the gid in the passwd line of the guest user ruya-<id>
    guest_gid() {
        getent passwd "ruya-$1" | awk -F: '{ print $4 }' | tr -d "[:cntrl:]"
    }
    gone() { # <id> <step>: no user and no home left
        if getent passwd "ruya-$1" >/dev/null; then fail "$2 left the user ruya-$1"; return; fi
        if [ -e "$homes/ruya-$1" ]; then fail "$2 left $homes/ruya-$1"; return; fi
        pass "$2 left no user ruya-$1 and no $homes/ruya-$1"
    }

    call Lock >/dev/null
    out="$(call SwitchTo ss "$admin" "$admin_pin")"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "SwitchTo $admin"; else fail "SwitchTo $admin: $out"; fi

    ids=""
    for n in 1 2 3; do
        out="$(call CreateGuest)"
        st="$(echo "$out" | field 0)"; id="$(echo "$out" | field 1)"; num="$(echo "$out" | field 2)"
        if [ "$st" = ok ] && [ "$num" = "$n" ]; then pass "CreateGuest $n: ok, $id, number $num"; else fail "CreateGuest $n: $out"; fi
        [ -n "$id" ] && ids="$ids $id"
    done
    out="$(call CreateGuest)"
    st="$(echo "$out" | field 0)"; id="$(echo "$out" | field 1)"
    if [ "$st" = not-allowed ]; then pass "a fourth CreateGuest is not-allowed"; else fail "a fourth CreateGuest: $out"; fi
    [ -n "$id" ] && ids="$ids $id"

    max=0
    for id in $ids; do
        uid="$(guest_uid "$id")"
        if [ -n "$uid" ] && [ "$uid" -ge 50000 ] && [ "$uid" -le 59999 ]; then
            pass "ruya-$id: uid $uid, comment 'RuyaOS profile (guest)'"
        else
            fail "ruya-$id is no guest user in 50000-59999: $(getent passwd "ruya-$id" || echo 'no such user')"
        fi
        gid="$(guest_gid "$id")"
        if [ -n "$uid" ] && [ "$gid" = "$uid" ]; then pass "ruya-$id: gid $gid equals its uid"; else fail "ruya-$id: gid '$gid' is not its uid '$uid'"; fi
        if [ -n "$uid" ] && [ "$uid" -gt "$max" ]; then max="$uid"; fi
        if [ -d "$homes/ruya-$id" ]; then pass "$homes/ruya-$id exists"; else fail "no $homes/ruya-$id"; fi
        # RUY-652: useradd -K SUB_UID_COUNT=0 -K SUB_GID_COUNT=0 leaves no subordinate id range
        if grep -qs "^ruya-$id:" "$etc/subuid" "$etc/subgid"; then
            fail "ruya-$id has a line in $etc/subuid or $etc/subgid"
        else
            pass "ruya-$id: no $etc/subuid or $etc/subgid line"
        fi
    done

    listed=" $(call ListProfiles | ids | tr '\n' ' ') "
    leaked=""
    for id in $ids; do case "$listed" in *" $id "*) leaked="$leaked $id" ;; esac; done
    if [ -z "$leaked" ]; then pass "ListProfiles lists no guest"; else fail "ListProfiles lists the guest(s)$leaked"; fi
    listed=" $(call ListGuests | first_fields | tr '\n' ' ') "
    missing=""
    for id in $ids; do case "$listed" in *" $id "*) ;; *) missing="$missing $id" ;; esac; done
    if [ -z "$missing" ]; then pass "ListGuests lists every guest"; else fail "ListGuests misses$missing"; fi

    out="$(call VerifyPin ss "$admin" 0000)"
    if [ "$(echo "$out" | field 0)" = wrong-pin ]; then pass "VerifyPin with a wrong PIN: wrong-pin"; else fail "VerifyPin with a wrong PIN: $out"; fi
    now="$(active)"
    if [ "$now" = "$admin" ]; then pass "ActiveProfile is still $admin"; else fail "VerifyPin changed ActiveProfile to '$now'"; fi
    call VerifyPin ss "$admin" "$admin_pin" >/dev/null # a right PIN resets the failure counter

    read -r first _ <<< "$ids"
    out="$(call RemoveGuest s "$first")"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "RemoveGuest $first"; else fail "RemoveGuest $first: $out"; fi
    gone "$first" RemoveGuest
    out="$(call CreateGuest)"
    id="$(echo "$out" | field 1)"
    [ -n "$id" ] && ids="$ids $id"
    uid="$(guest_uid "$id")"
    if [ -n "$uid" ] && [ "$uid" -gt "$max" ]; then
        pass "the new guest $id has uid $uid, greater than $max"
    else
        fail "the new guest's uid '$uid' is not greater than $max: $out"
    fi

    call Lock >/dev/null
    left="$(call ListGuests | first_fields | tr '\n' ' ')"
    if [ -z "${left// /}" ]; then pass "Lock: ListGuests is empty"; else fail "Lock left the guests $left"; fi
    for id in $ids; do gone "$id" Lock; done

    if [ "$fails" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
private)
    # RUY-1130: the PIN store is ruya-profiles' alone. A mode does not stop root, so every other
    # root unit must have the directory hidden in its own mount namespace, also where /var comes
    # from (/sysroot), and ruya-profiles itself must not be dumpable (/proc/<pid>/root).
    baseline="${PROFILES_BASELINE:-}"
    for c in "$here/security-baseline.json" "$here/../image/security-baseline.json" /root/security-baseline.json; do
        [ -n "$baseline" ] || { [ -f "$c" ] && baseline="$c"; }
    done
    if [ -z "$baseline" ]; then echo "FAIL: no security-baseline.json next to the script: copy image/security-baseline.json over"; exit 1; fi
    # private_state_of <field>: the entry's aliases, or its exception units, one line, space-separated.
    # Python prints every entry and bash picks this one: Git Bash would turn a path handed to a
    # Windows python (argument or environment) into a Windows path.
    private_state_of() {
        python3 -c 'import json, sys
for e in json.load(open(sys.argv[1], encoding="utf-8")).get("private_state", []):
    v = e.get(sys.argv[2], [])
    print(e["path"] + "|" + " ".join(x["unit"] if isinstance(x, dict) else x for x in v))' "$baseline" "$1" |
            tr -d '\r' | awk -F'|' -v p="$hidden" '$1 == p { print $2 }'
    }
    aliases="$(private_state_of aliases)"
    exceptions=" $(private_state_of exceptions) "
    expect_modes "$store_dir" "700 ruya-profiles:ruya-profiles"
    expect_modes "$store" "600 ruya-profiles:ruya-profiles"
    # The store's other view, which a unit must hide as well (else the check of it is vacuous).
    if ls -d "$sysroot"/ostree/deploy/*"$hidden" >/dev/null 2>&1; then
        pass "the store's directory is also at $sysroot/ostree/deploy/*$hidden (hidden by the /sysroot alias)"
    else
        fail "no $sysroot/ostree/deploy/*$hidden: the alias probe below would prove nothing"
    fi
    owner="$(systemctl show ruya-profiles.service -p MainPID | prop MainPID)"
    if [ "${owner:-0}" -gt 0 ] && nsenter -m -t "$owner" -- test -e "$hidden/profiles.toml"; then
        pass "ruya-profiles (pid $owner) sees its store"
    else
        fail "ruya-profiles (pid ${owner:-none}) does not see $hidden/profiles.toml (not running, or no store: run create first)"
    fi
    # /proc/<pid>/root: open to this full-capability root shell, closed to ruya-play's capabilities.
    if [ "${owner:-0}" -gt 0 ] && [ -e "$proc_root/$owner/root$hidden/profiles.toml" ]; then
        pass "this root shell reads $proc_root/$owner/root$hidden/profiles.toml (the probe can succeed)"
    else
        fail "this root shell cannot read $proc_root/${owner:-none}/root$hidden/profiles.toml: the ruya-play probe would prove nothing"
    fi
    # The transient says what it saw: DENIED is the only pass. It first checks that it can walk its own
    # /proc/self/root, so an empty answer, a systemd-run that did not start (a property it refused) or
    # a broken probe is a FAIL, never a pass.
    play_caps="$(systemctl show ruya-play.service -p CapabilityBoundingSet | prop CapabilityBoundingSet)"
    probe='if ! test -e /proc/self/root/; then echo SELFCHECK-FAILED; exit 0; fi
if test -e "/proc/$1/root$2/profiles.toml"; then echo READ; else echo DENIED; fi'
    verdict="$(systemd-run --quiet --wait --pipe --collect -p "CapabilityBoundingSet=$play_caps" -p NoNewPrivileges=yes \
        /bin/sh -c "$probe" sh "${owner:-0}" "$hidden" 2>&1)"; rc=$?
    verdict="$(echo "$verdict" | tr -d '\r' | tail -1)"
    if [ "$rc" = 0 ] && [ "$verdict" = DENIED ]; then
        pass "a root process with ruya-play's capabilities: DENIED reading the store through /proc/$owner/root"
    elif [ "$verdict" = READ ]; then
        fail "a root process with ruya-play's capabilities ($play_caps): READ the store through /proc/$owner/root: ruya-profiles is dumpable"
    else
        fail "the /proc/$owner/root probe with ruya-play's capabilities did not answer DENIED or READ (exit $rc): '$verdict'"
    fi
    # ADR-049: a peer with CAP_SETUID (ruya-store's capability set) takes the ruya-profiles uid. The
    # store's directory is that uid's own, so only dumpable=0 stands between it and the store. The
    # transient first checks that it did become ruya-profiles: a setpriv that failed is a FAIL.
    store_caps="$(systemctl show ruya-store.service -p CapabilityBoundingSet | prop CapabilityBoundingSet)"
    setuid_probe='if [ "$(id -un)" != ruya-profiles ] || ! test -e /proc/self/root/; then echo SELFCHECK-FAILED; exit 0; fi
if test -e "/proc/$1/root$2/profiles.toml"; then echo READ; else echo DENIED; fi'
    verdict="$(systemd-run --quiet --wait --pipe --collect -p "CapabilityBoundingSet=$store_caps" -p NoNewPrivileges=yes \
        setpriv --reuid=ruya-profiles --regid=ruya-profiles --clear-groups -- /bin/sh -c "$setuid_probe" sh "${owner:-0}" "$hidden" 2>&1)"; rc=$?
    verdict="$(echo "$verdict" | tr -d '\r' | tail -1)"
    if [ "$rc" = 0 ] && [ "$verdict" = DENIED ]; then
        pass "a process with ruya-store's capabilities that took the ruya-profiles uid: DENIED reading the store through /proc/$owner/root"
    elif [ "$verdict" = READ ]; then
        fail "a process with ruya-store's capabilities ($store_caps) as ruya-profiles READ the store through /proc/$owner/root: ruya-profiles is dumpable"
    else
        fail "the /proc/$owner/root probe as ruya-profiles with ruya-store's capabilities did not answer DENIED or READ (exit $rc): '$verdict'"
    fi
    for unit in $(systemctl list-unit-files --type=service --no-legend 'ruya-*' | tr -d '\r' | awk '{ print $1 }'); do
        [ "$unit" = ruya-profiles.service ] && continue
        name="$unit"
        case "$unit" in *@.service) name="${unit%@.service}@check.service" ;; esac
        props="$(systemctl show "$name" -p User -p DynamicUser -p InaccessiblePaths -p MainPID -p CapabilityBoundingSet -p SystemCallFilter)"
        user="$(echo "$props" | prop User)"
        if [ "$(echo "$props" | prop DynamicUser)" = yes ] || { [ -n "$user" ] && [ "$user" != root ]; }; then
            echo "skip: $unit runs as ${user:-a dynamic user} (the 0700 root directory is closed to it)"
            continue
        fi
        case "$exceptions" in *" $unit "*)
            echo "skip: $unit is a private_state exception (its reason: image/security-baseline.json)"
            continue ;;
        esac
        paths=" $(echo "$props" | prop InaccessiblePaths) "
        for p in "$hidden" $aliases; do
            case "$paths" in
            *" $p "*) pass "$unit hides $p (InaccessiblePaths)" ;;
            *) fail "$unit runs as root and does not hide $p: InaccessiblePaths='${paths# }'" ;;
            esac
        done
        # CAP_DAC_READ_SEARCH opens a file by handle (open_by_handle_at) past any mount hiding: such a unit's
        # filter, as systemd expanded it, must be an allow list without that call.
        case " $(echo "$props" | prop CapabilityBoundingSet) " in
        *" cap_dac_read_search "*)
            filter="$(echo "$props" | prop SystemCallFilter)"
            case "$filter" in
            "" | "~"*) fail "$unit holds cap_dac_read_search and its SystemCallFilter is no allow list: '${filter:0:60}'" ;;
            *) case " $filter " in
                *" open_by_handle_at "*) fail "$unit holds cap_dac_read_search and its SystemCallFilter allows open_by_handle_at" ;;
                *) pass "$unit holds cap_dac_read_search; its SystemCallFilter has no open_by_handle_at" ;;
                esac ;;
            esac ;;
        esac
        pid="$(echo "$props" | prop MainPID)"
        if [ "${pid:-0}" -gt 0 ]; then
            if nsenter -m -t "$pid" -- test -e "$hidden/profiles.toml"; then
                fail "$unit (pid $pid) sees $hidden/profiles.toml in its mount namespace"
            else
                pass "$unit (pid $pid) cannot see $hidden/profiles.toml"
            fi
            if nsenter -m -t "$pid" -- sh -c "ls -d /sysroot/ostree/deploy/*$hidden" >/dev/null 2>&1; then
                fail "$unit (pid $pid) sees the store's directory under /sysroot/ostree/deploy/*/var"
            else
                pass "$unit (pid $pid) cannot see it under /sysroot either"
            fi
        fi
    done
    if [ "$fails" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
helper)
    # ADR-049 (RUY-1264): ruya-profiles runs as its own user with no capability, and the root
    # accounts helper answers the ruya-profiles user alone and only its grammar.
    socket="${ACCOUNTS_SOCKET:-/run/ruya-accounts.sock}"
    puid="$(getent passwd ruya-profiles | tr -d '\r' | cut -d: -f3)"
    if [ -n "$puid" ]; then pass "the user ruya-profiles exists (uid $puid)"; else fail "no user ruya-profiles"; fi
    pid="$(systemctl show ruya-profiles.service -p MainPID | prop MainPID)"
    status="$proc_root/${pid:-0}/status"
    if [ "${pid:-0}" -gt 0 ] && [ -r "$status" ]; then
        uids="$(awk '$1 == "Uid:" { print $2, $3, $4, $5 }' "$status" | tr -d '\r')"
        if [ -n "$puid" ] && [ "$uids" = "$puid $puid $puid $puid" ]; then
            pass "ruya-profiles (pid $pid) runs as uid $puid (real, effective, saved, filesystem)"
        else
            fail "ruya-profiles (pid $pid) runs as the uids '$uids', want ${puid:-the ruya-profiles uid}"
        fi
        for set in CapInh CapPrm CapEff CapBnd CapAmb; do
            v="$(awk -v k="$set:" '$1 == k { print $2 }' "$status" | tr -d '\r')"
            if [ "$v" = 0000000000000000 ]; then pass "ruya-profiles $set is 0"; else fail "ruya-profiles $set is '$v', want 0000000000000000"; fi
        done
    else
        fail "ruya-profiles is not running (MainPID '${pid:-}')"
    fi
    expect_modes "$socket" "660 root:ruya-profiles"
    # ask <user> <line>: the helper's reply to <line> sent as <user>, CONNECT-DENIED when the socket
    # refused the connection, NO-REPLY when the helper closed it without an answer.
    ask() {
        setpriv --reuid="$1" --regid="$1" --clear-groups -- python3 -c 'import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
s.settimeout(30)
try:
    s.connect(sys.argv[1])
except PermissionError:
    print("CONNECT-DENIED")
    sys.exit(0)
s.send(sys.argv[2].encode() + b"\n")
print(s.recv(128).decode(errors="replace").strip() or "NO-REPLY")' "$socket" "$2" 2>&1 | tr -d '\r' | tail -1
    }
    expect_reply() { # <user> <line> <want>
        local got
        got="$(ask "$1" "$2")"
        if [ "$got" = "$3" ]; then pass "'$2' as $1: $3"; else fail "'$2' as $1 answered '$got', want '$3'"; fi
    }
    # A user that does not exist: a request that got through would answer ok and remove nothing.
    expect_reply root "delete p99999" "error not-allowed"
    expect_reply nobody "delete p99999" "CONNECT-DENIED"
    expect_reply ruya-profiles "delete ../../etc" "error bad-request"
    expect_reply ruya-profiles "delete p1 --force" "error bad-request"
    expect_reply ruya-profiles "delete shell" "error not-a-profile-user"
    if getent passwd ruya-shell >/dev/null; then pass "ruya-shell is still a user"; else fail "ruya-shell is gone"; fi
    expect_reply ruya-profiles "delete p99999" "ok"
    # The users of the create mode were made through the helper.
    made="$(journalctl -b --no-pager -o cat -u 'ruya-accounts@*' | tr -d '\r' | grep -cE '^ruya-accounts: create p[0-9]+ regular: ok$')"
    if [ "${made:-0}" -ge 1 ]; then pass "the helper's journal has $made 'create ... regular: ok' line(s)"; else fail "no 'ruya-accounts: create p<n> regular: ok' line in the helper's journal (run create first)"; fi
    if [ "$fails" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
follow)
    # RUY-1275 (ADR-045 amendment 2026-11-28): Profiles1's broadcasts reach the services that follow
    # them. Each step changes one thing, so it sends one signal: a switch between kept profiles with no
    # guest is PropertiesChanged alone, a guest made or removed while someone else is signed in is
    # ProfilesChanged alone. Notifications1 shows what it followed on the bus (a settings write is
    # refused while it sees nobody; Quiet is the active profile's; a removed guest's items are gone);
    # Platform1 shows the guests it knows (ListPermissions answers invalid-argument for one it does not
    # know) and logs each active profile it takes over (nothing on the bus shows that). ruya-library
    # follows ProfilesChanged alone (ADR-062): the file it keeps for a profile goes with it.
    admin="${ADMIN_ID:-p1}"
    admin_pin="${ADMIN_PIN:-1234}"
    nsvc=org.ruyaos.Notifications1
    npath=/org/ruyaos/Notifications1
    psvc=org.ruyaos.Platform1
    ppath=/org/ruyaos/Platform1
    pman=org.ruyaos.Platform1.Manage
    lsvc=org.ruyaos.Library1
    lpath=/org/ruyaos/Library1
    library_dir="${RUYA_LIBRARY_STATE:-/var/lib/ruyaos/library}"
    tries="${FOLLOW_TRIES:-25}"   # 0.2 s apart: 5 s (the host fixtures set 1)
    cursor=""
    # until_ok <what> <cmd...>: runs cmd every 0.2 s until it succeeds, at most `tries` times; PASS or FAIL <what>
    until_ok() {
        local what="$1" n=0
        shift
        while ! "$@"; do
            n=$((n + 1))
            if [ "$n" -ge "$tries" ]; then fail "$what (not after $tries tries 0.2 s apart)"; return 1; fi
            sleep 0.2
        done
        pass "$what"
    }
    quiet() {
        busctl --system --json=short get-property "$nsvc" "$npath" "$nsvc" Quiet 2>/dev/null | python3 -c 'import json, sys
try: print("true" if json.load(sys.stdin)["data"] else "false")
except Exception: print("?")' | tr -d '\r'
    }
    set_quiet() { busctl --system set-property "$nsvc" "$npath" "$nsvc" Quiet b "$1" 2>&1; }
    # sees_nobody: Notifications1 refuses a settings write because it sees nobody signed in
    sees_nobody() {
        local out
        out="$(set_quiet false)" && return 1
        case "$out" in *"nobody is signed in"*) return 0 ;; esac
        return 1
    }
    # sees_someone: a write of Quiet's own value is taken (it sees someone signed in)
    sees_someone() {
        local q
        q="$(quiet)"
        { [ "$q" = true ] || [ "$q" = false ]; } && set_quiet "$q" >/dev/null
    }
    quiet_is() { [ "$(quiet)" = "$1" ]; }
    # items_are <profile> <n>: Notifications1 List of the profile has n items
    items_are() {
        local got
        got="$(busctl --system --json=short call "$nsvc" "$npath" "$nsvc" List s "$1" 2>/dev/null | python3 -c 'import json, sys
try: print(len(json.load(sys.stdin)["data"][0]))
except Exception: print("?")' | tr -d '\r')"
        [ "$got" = "$2" ]
    }
    # perms_say <profile> <status>: Platform1 ListPermissions of the profile answers status
    perms_say() { [ "$(busctl --system --json=short call "$psvc" "$ppath" "$pman" ListPermissions s "$1" 2>/dev/null | field 0)" = "$2" ]; }
    # mark: remember the journal's cursor; logged <text>: ruya-platform logged text after the mark
    mark() { cursor="$(journalctl -n 0 --show-cursor --no-pager 2>/dev/null | tr -d '\r' | sed -n 's/^-- cursor: //p')"; }
    logged() { [ -n "$cursor" ] && journalctl -u ruya-platform --after-cursor="$cursor" --no-pager -o cat 2>/dev/null | tr -d '\r' | grep -qF "$1"; }
    switch() { # <id> <pin>: SwitchTo, PASS or FAIL
        local out
        out="$(call SwitchTo ss "$1" "$2")"
        if [ "$(echo "$out" | field 0)" = ok ]; then pass "SwitchTo $1"; else fail "SwitchTo $1: $out"; fi
    }
    is_bool() { [ "$1" = true ] || [ "$1" = false ]; }

    for u in ruya-notifications ruya-platform ruya-library; do
        if [ "$(systemctl is-active "$u" 2>/dev/null | tr -d '\r')" = active ]; then pass "$u is active"; else fail "$u is not active"; fi
    done
    # The second kept profile without a PIN (after `create`: Check Kid); KID_ID overrides it.
    kid="${KID_ID:-$(call ListProfiles | python3 -c 'import json, sys
try:
    for row in json.load(sys.stdin)["data"][0]:
        if row["id"]["data"] != sys.argv[1] and not row["has_pin"]["data"]:
            print(row["id"]["data"]); break
except Exception: pass' "$admin" | tr -d '\r')}"
    if [ -z "$kid" ]; then fail "no second profile without a PIN (run create first)"; echo "$fails CHECK(S) FAILED"; exit 1; fi

    echo "--- a switch between kept profiles, no guest: PropertiesChanged alone"
    call Lock >/dev/null
    until_ok "Notifications1 sees nobody after Lock" sees_nobody
    mark; switch "$kid" ""
    until_ok "Notifications1 saw the switch to $kid" sees_someone
    kid_quiet="$(quiet)"
    set_quiet false >/dev/null || fail "cannot set Quiet of $kid"
    until_ok "ruya-platform saw the switch to $kid" logged "ruya-platform: the active profile is now \"$kid\""
    mark; call Lock >/dev/null
    until_ok "Notifications1 saw the Lock" sees_nobody
    until_ok "ruya-platform saw the Lock" logged 'ruya-platform: the active profile is now ""'
    mark; switch "$admin" "$admin_pin"
    until_ok "Notifications1 saw the switch to $admin" sees_someone
    admin_quiet="$(quiet)"
    set_quiet true >/dev/null || fail "cannot set Quiet of $admin"
    until_ok "ruya-platform saw the switch to $admin" logged "ruya-platform: the active profile is now \"$admin\""
    mark; switch "$kid" ""
    until_ok "Notifications1 followed $admin -> $kid: Quiet is $kid's (false)" quiet_is false
    until_ok "ruya-platform followed $admin -> $kid" logged "ruya-platform: the active profile is now \"$kid\""
    mark; switch "$admin" "$admin_pin"
    until_ok "Notifications1 followed $kid -> $admin: Quiet is $admin's (true)" quiet_is true
    until_ok "ruya-platform followed $kid -> $admin" logged "ruya-platform: the active profile is now \"$admin\""
    if is_bool "$admin_quiet"; then set_quiet "$admin_quiet" >/dev/null; fi

    echo "--- a guest made and removed while $admin is signed in: ProfilesChanged alone"
    out="$(call CreateGuest)"
    guest="$(echo "$out" | field 1)"
    if [ "$(echo "$out" | field 0)" = ok ] && [ -n "$guest" ]; then pass "CreateGuest: $guest"; else fail "CreateGuest: $out"; fi
    until_ok "ruya-platform saw the new guest $guest (ListPermissions ok)" perms_say "$guest" ok
    # A temporary guest keeps nothing (ADR-048 A3, door.rs may_change): the door refuses the write for every caller.
    out="$(busctl --system --json=short call "$psvc" "$ppath" "$pman" SetPermission sssb "$guest" ${fixture_ns}.FollowCheck lifecycle false 2>&1)"
    if [ "$(echo "$out" | field 0)" = not-allowed ]; then pass "SetPermission for the temporary guest $guest: not-allowed"; else fail "SetPermission for the temporary guest $guest: $out (want not-allowed)"; fi
    out="$(busctl --system --json=short call "$nsvc" "$npath" "$nsvc" Post 'ssssssssa(ss)sb' "$guest" follow-check system "" info "Follow check" "" "" 0 normal false 2>&1)"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "Post to $guest"; else fail "Post to $guest: $out"; fi
    if items_are "$guest" 1; then pass "List $guest shows the item"; else fail "List $guest does not show the item"; fi
    mark
    out="$(call RemoveGuest s "$guest")"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "RemoveGuest $guest"; else fail "RemoveGuest $guest: $out"; fi
    until_ok "Notifications1 saw $guest removed: its items are gone" items_are "$guest" 0
    until_ok "ruya-platform saw $guest removed (ListPermissions invalid-argument)" perms_say "$guest" invalid-argument

    # The permission file sweep is for a KEPT profile (a guest has no file): made, given a permission, deleted.
    echo "--- a kept profile made and deleted while $admin is signed in: its permission file is swept"
    out="$(call CreateProfile 'ssa{sv}s' "$admin" "$admin_pin" 2 name s "Follow Sweep" role s standard "")"
    kept="$(echo "$out" | field 1)"
    if [ "$(echo "$out" | field 0)" = ok ] && [ -n "$kept" ]; then pass "CreateProfile: $kept"; else fail "CreateProfile: $out"; fi
    until_ok "ruya-platform saw the new profile $kept (ListPermissions ok)" perms_say "$kept" ok
    out="$(busctl --system --json=short call "$psvc" "$ppath" "$pman" SetPermission sssb "$kept" ${fixture_ns}.FollowCheck lifecycle false 2>&1)"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "SetPermission for the kept profile $kept"; else fail "SetPermission for the kept profile $kept: $out"; fi
    # ruya-library keeps the profile's Home in a file of its own (ADR-062). ProfilesChanged is all that
    # tells it of the delete, so a broadcast its policies drop leaves the file.
    kept_library="$library_dir/$kept.json"
    out="$(busctl --system --json=short call "$lsvc" "$lpath" "$lsvc" SetHomeRowHidden ssb "$kept" continue true 2>&1)"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "SetHomeRowHidden for $kept"; else fail "SetHomeRowHidden for $kept: $out"; fi
    if [ -e "$kept_library" ]; then pass "ruya-library keeps $kept_library"; else fail "ruya-library keeps no $kept_library"; fi
    mark
    out="$(call DeleteProfile sss "$admin" "$admin_pin" "$kept")"
    if [ "$(echo "$out" | field 0)" = ok ]; then pass "DeleteProfile $kept"; else fail "DeleteProfile $kept: $out"; fi
    until_ok "ruya-platform saw $kept deleted (ListPermissions invalid-argument)" perms_say "$kept" invalid-argument
    until_ok "ruya-platform dropped $kept's permissions" logged "ruya-platform: permissions of $kept removed with the profile"
    until_ok "ruya-library removed $kept's data" [ ! -e "$kept_library" ]

    # The kid's Quiet as it was, then the picker again.
    switch "$kid" ""
    if until_ok "Notifications1 is on $kid again" quiet_is false && is_bool "$kid_quiet"; then set_quiet "$kid_quiet" >/dev/null; fi
    call Lock >/dev/null
    if [ "$fails" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "$fails CHECK(S) FAILED"; exit 1; fi
    ;;
state)
    echo "--- ListProfiles"
    busctl --system call "$svc" "$path" "$svc" ListProfiles
    echo "--- ActiveProfile"
    busctl --system get-property "$svc" "$path" "$svc" ActiveProfile
    echo "--- $store"
    if [ -e "$store" ]; then
        stat -c '%a %U:%G %n' "$store_dir" "$store"
        # PINs are stored as argon2id hashes only: show the file with the hashes cut off.
        sed -E 's/(pin_hash *= *"[^"]{0,24})[^"]*/\1…"/' "$store"
    else
        echo "(does not exist)"
    fi
    echo "--- unix users ruya-p*"
    getent passwd | grep '^ruya-p' || echo "(none)"
    ls -ld /var/home/ruya-p* 2>/dev/null || echo "(no /var/home/ruya-p*)"
    ;;
*)
    echo "usage: $0 [introspect|state|security|create|lifecycle|guests|private|helper|follow]" >&2
    exit 2
    ;;
esac
