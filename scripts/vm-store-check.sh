#!/usr/bin/env bash
# modes: check clean downloads offline offline-run offline-result playmanaged reboot-jobs reboot-jobs-verify security perms
# Checks ruya-store (org.ruyaos.Store1, T-134) inside a running VM, as root. It builds a tiny signed
# Flatpak repository (one runtime, one app, no download), adds it through the service and drives
# install / uninstall over the system bus. Copy and run:
#   scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-store-check.sh root@127.0.0.1:/root/
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 bash /root/vm-store-check.sh [check|downloads|playmanaged|perms|offline|offline-result|security|clean]
# `offline` (RUY-2312; needs the Internet once, before) also wants its two libs next to the script:
#   ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 mkdir -p /root/lib && scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/lib/vm-offline.sh scripts/lib/vm-wait.sh root@127.0.0.1:/root/lib/
# It turns networking off, removes Flatpak's summary cache (as the prune at the end of any uninstall does) and starts
# ruya-store as a boot without a link does: the catalogue is the last known one, also without the service's own record of
# the last read; with networking on it is read again and CatalogChanged tells it. Runs detached (lib/vm-offline.sh: the
# session may end with the network; then ask with `offline-result`); only `offline` starts `offline-run`.
# `reboot-jobs` and `reboot-jobs-verify` (RUY-2118) are the two halves of `vm-reboot-check.ps1 -Jobs`: a paused, a running and
# a queued install go down with the system, and the next boot says what became of each.
# Works with or without a saved profile: "AddRemote by the shell" is forbidden when no admin profile
# is active, and allowed (then undone) when one is (the service asks Profiles1 for the active one).
# RUY-679: it removes a leftover test runtime of another check (vm-session-check) first.
set -u
# The ids of this check's fixture apps share one prefix that is not org.ruyaos.* (RUY-1642): that namespace is the image's
# (ruya_flatpak::installation_for), so a fixture under it would be launched from the image installation. lint-vm-checks.ps1 enforces it.
fixture_ns=test.ruyaos.fixture
svc=org.ruyaos.Store1
path=/org/ruyaos/Store1
ifc=org.ruyaos.Store1
app=${fixture_ns}.TestApp
# RUY-634: asks for API level 99, far above the console's: Install and Update refuse it, nothing is queued.
fut=${fixture_ns}.TestFuture
rt=${fixture_ns}.TestRuntime
# RUY-1668 (ADR-048 A15 amendment (l).6): an app whose runtime has a name the image reserves (the prefix of its owned
# extension point org.fedoraproject.Platform.GL in /usr/share/ruyaos/flatpak/reserved-refs): the ready hook refuses the
# install, nothing is deployed. Not a first-party id: the image's namespace is org.ruyaos.*.
rapp=${fixture_ns}.TestReserved
rrt=org.fedoraproject.Platform.GL.ruyatest
remote=ruyaos-test
work=/var/lib/ruya-store-test
uid="$(id -u ruya-shell)"
fail=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
# Every state file the service writes is mode 0600 (ruya_fs::write_atomic, RUY-1356); the same in
# vm-store-check.sh and vm-update-check.sh (test-vm-checks.sh holds them in step).
private_files() {
    for f in "$@"; do
        m="$(stat -c %a "$f" 2>/dev/null)"
        [ "$m" = 600 ] && ok "$f is mode 0600" || bad "$f is mode ${m:-missing}, not 600"
    done
}

# A call as another user over the system bus.
as_shell() { runuser -u ruya-shell -- "$@"; }

# The signed-in profile and its role, as Profiles1 has them: sets $active and $role ("" for none). The
# service asks the same to decide whether the shell's call comes from an admin.
active_role() {
    active="$(busctl --system get-property org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ActiveProfile 2>/dev/null | sed -n 's/^s "\(.*\)"$/\1/p')"
    role="$(busctl --system --json=short call org.ruyaos.Profiles1 /org/ruyaos/Profiles1 org.ruyaos.Profiles1 ListProfiles 2>/dev/null |
        python3 -c 'import json, sys
for r in json.load(sys.stdin)["data"][0]:
    if r["id"]["data"] == sys.argv[1]: print(r["role"]["data"])' "$active" 2>/dev/null | tr -d '\r')"
}

build_repo() {
    rm -rf "$work"; mkdir -p "$work/gpg" "$work/rt/usr/share/ruya-test" "$work/app/files/bin" "$work/app/files/share/metainfo"
    chmod 700 "$work/gpg"
    # what flatpak build-init would have made
    mkdir -p "$work/rt/files" "$work/rt/var" "$work/app/var"
    gpg --homedir "$work/gpg" --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "ruya-store-test <test@example.org>" default default never >/dev/null 2>&1 || return 1
    key="$(gpg --homedir "$work/gpg" --list-keys --with-colons | awk -F: '/^pub/ {k=$5} END {print k}')"
    echo hello > "$work/rt/usr/share/ruya-test/hello"
    # Incompressible payload in the app: the install must take long enough to show progress.
    head -c 50000000 /dev/urandom > "$work/app/files/share/payload.bin"
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$rt" "$rt" "$rt" > "$work/rt/metadata"
    printf '#!/bin/sh\necho hello\n' > "$work/app/files/bin/hello"; chmod 755 "$work/app/files/bin/hello"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=hello\n\n[Context]\nshared=network;\nsockets=pulseaudio;\n' "$app" "$rt" "$rt" > "$work/app/metadata"
    cat > "$work/app/files/share/metainfo/$app.metainfo.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$app</id>
  <name>Test App</name>
  <summary>A tiny app for the store check</summary>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>MIT</project_license>
  <developer_name>RuyaOS</developer_name>
  <description><p>Nothing to see.</p></description>
  <categories><category>Game</category></categories>
  <screenshots><screenshot type="default"><image type="source" width="800" height="450">https://example.org/ruya-store-test.png</image></screenshot></screenshots>
  <releases><release version="1.2.3" date="2024-03-01"><description><p>Check release.</p></description></release></releases>
</component>
EOF
    # build-update-repo reads the catalogue from files/share/app-info (flatpak-builder composes it;
    # the image has no appstreamcli-compose): write the composed form of the metainfo by hand.
    mkdir -p "$work/app/files/share/app-info/xmls"
    { echo '<?xml version="1.0" encoding="UTF-8"?>'; echo '<components version="0.16" origin="flatpak">'
      sed 1d "$work/app/files/share/metainfo/$app.metainfo.xml"; echo '</components>'; }         | gzip -9n > "$work/app/files/share/app-info/xmls/$app.xml.gz"
    sign="--gpg-sign=$key --gpg-homedir=$work/gpg"
    flatpak build-export --runtime $sign "$work/repo" "$work/rt" stable || return 1
    flatpak build-finish --command=hello --share=network --socket=pulseaudio "$work/app" || return 1
    flatpak build-export $sign "$work/repo" "$work/app" stable || return 1
    # The future app: metadata and a catalogue entry, one tiny file (it is never installed).
    mkdir -p "$work/fut/files/bin" "$work/fut/files/share/metainfo" "$work/fut/files/share/app-info/xmls" "$work/fut/var"
    printf '#!/bin/sh\necho hello\n' > "$work/fut/files/bin/hello"; chmod 755 "$work/fut/files/bin/hello"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=hello\n' "$fut" "$rt" "$rt" > "$work/fut/metadata"
    cat > "$work/fut/files/share/metainfo/$fut.metainfo.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$fut</id>
  <name>Test Future App</name>
  <summary>Asks for a newer RuyaOS than this console has</summary>
  <metadata_license>CC0-1.0</metadata_license>
  <custom><value key="x-ruya-min-api-level">99</value></custom>
</component>
EOF
    { echo '<?xml version="1.0" encoding="UTF-8"?>'; echo '<components version="0.16" origin="flatpak">'
      sed 1d "$work/fut/files/share/metainfo/$fut.metainfo.xml"; echo '</components>'; }         | gzip -9n > "$work/fut/files/share/app-info/xmls/$fut.xml.gz"
    flatpak build-finish --command=hello "$work/fut" || return 1
    flatpak build-export $sign "$work/repo" "$work/fut" stable || return 1
    # The reserved runtime and its app (RUY-1668): one tiny file each (a runtime's in usr/, as $rt's, RUY-1722).
    mkdir -p "$work/rrt/files" "$work/rrt/usr" "$work/rrt/var" "$work/rapp/files/bin" "$work/rapp/var"
    echo reserved > "$work/rrt/usr/ruyaos-reserved-marker"
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$rrt" "$rrt" "$rrt" > "$work/rrt/metadata"
    flatpak build-export --runtime $sign "$work/repo" "$work/rrt" stable || return 1
    printf '#!/bin/sh\necho hello\n' > "$work/rapp/files/bin/hello"; chmod 755 "$work/rapp/files/bin/hello"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=hello\n' "$rapp" "$rrt" "$rrt" > "$work/rapp/metadata"
    flatpak build-finish --command=hello "$work/rapp" || return 1
    flatpak build-export $sign "$work/repo" "$work/rapp" stable || return 1
    flatpak build-update-repo $sign "$work/repo" || echo "(build-update-repo warned: appstream data may be missing, the store falls back to the id)"
    {
        printf '[Flatpak Repo]\nTitle=Store check\nUrl=file://%s/repo\n' "$work"
        printf 'GPGKey=%s\n' "$(gpg --homedir "$work/gpg" --export "$key" | base64 -w0)"
    } > "$work/test.flatpakrepo"
    # The same app in a repository without a key.
    flatpak build-export "$work/repo-unsigned" "$work/app" stable >/dev/null 2>&1
    printf '[Flatpak Repo]\nTitle=Unsigned\nUrl=file://%s/repo-unsigned\n' "$work" > "$work/unsigned.flatpakrepo"
}

wait_job_in() { # signals log, job-id, seconds -> prints the JobFinished line or nothing
    n=0
    while [ "$n" -lt "$3" ]; do   # vmt-wait: RUY-2050 a counted poll
        st="$(grep -h "\"member\":\"JobFinished\"" "$1" 2>/dev/null | grep "\"$2\"" | head -1)"
        [ -n "$st" ] && { echo "$st"; return 0; }
        sleep 1; n=$((n + 1))
    done
    return 1
}
wait_job() { wait_job_in "$work/signals.log" "$1" "$2"; } # job-id, seconds

# --- downloads (RUY-28): bytes, rate, pause, resume, cancel over a throttled local remote
dapp=${fixture_ns}.TestDownload
dapp2=${fixture_ns}.TestDownloadTwo
# The SIGKILL step's app: a fresh one, so the objects it reuses can only be the ones the killed pull staged.
dapp3=${fixture_ns}.TestDownloadThree
drt=${fixture_ns}.TestDownloadRuntime
dremote=ruyaos-dl-test
dwork=/var/lib/ruya-store-dl-test
dport=18086

# serve_throttled <dir> <port> <bytes per second> <marker> [<counter>]: serves <dir> over HTTP on 127.0.0.1 at
# that rate for all connections together (OSTree fetches objects in parallel), in the background; prints the
# PID once it listens (no sleep needed after it) or, when it cannot (a busy port), says why on stderr and returns 1.
# The marker file appears once an object is asked for: then bytes are flowing. The counter file, when
# given, holds the bytes of objects sent so far (what came over the network, whatever libflatpak reports).
# The caller kills the PID in a trap on every exit: an interrupted run must not leave a server holding the port.
serve_throttled() {
    local err ready pid line holder
    err="$(mktemp)"
    # The server prints "ready" once it is bound; reading that line is the wait (an EOF is a server that died).
    exec {ready}< <(python3 - "$@" 2>"$err" <<'PYEOF'
import http.server, os, sys, threading, time
root, port, rate, marker = sys.argv[1], int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
counter = sys.argv[5] if len(sys.argv) > 5 else None
lock = threading.Lock()
due = [time.monotonic()]
sent = [0]
class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)
    def copyfile(self, src, dst):
        objects = "/objects/" in self.path
        if objects:
            open(marker, "a").close()
        while True:
            chunk = src.read(65536)
            if not chunk:
                return
            with lock:
                at = max(due[0], time.monotonic())
                due[0] = at + len(chunk) / rate
            time.sleep(max(0.0, at - time.monotonic()))
            dst.write(chunk)
            if objects and counter:
                with lock:
                    sent[0] += len(chunk)
                    with open(counter + ".tmp", "w") as f:
                        f.write(str(sent[0]))
                    os.replace(counter + ".tmp", counter)
    def log_message(self, *a):
        pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
sys.stdout.buffer.write(b"ready\n")   # bytes: a Windows host python would write CRLF
sys.stdout.buffer.flush()
server.serve_forever()
PYEOF
)
    pid=$!
    line=""; read -r -t 30 -u "$ready" line || :
    exec {ready}<&-
    if [ "$line" != ready ]; then
        kill "$pid" 2>/dev/null
        holder="$(ss -ltnpH "sport = :$2" 2>/dev/null | grep -o 'pid=[0-9]*' | head -1)"
        echo "serve_throttled: cannot serve $1 on 127.0.0.1:$2: $(tail -n 1 "$err" 2>/dev/null)${holder:+ (port in use by ${holder/pid=/PID })}" >&2
        rm -f "$err"
        return 1
    fi
    rm -f "$err"
    echo "$pid"
}

# job_records <job> <signals log>: one line per JobChanged of that job in a `busctl --json=short monitor`
# log, "state percent bytes_done rate_bps bytes_total status reason" (keys picked by name: a{sv} has no order).
job_records() {
    python3 - "$@" <<'PYEOF'
import json, sys
job, log = sys.argv[1], sys.argv[2]
for line in open(log, encoding="utf-8", errors="replace"):
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    if not isinstance(msg, dict) or msg.get("member") != "JobChanged":
        continue
    data = (msg.get("payload") or {}).get("data") or []
    if not data or not isinstance(data[0], dict):
        continue
    rec = {k: (v.get("data") if isinstance(v, dict) else v) for k, v in data[0].items()}
    if rec.get("id") != job:
        continue
    print(" ".join(str(rec.get(k, "")) or "-" for k in
                   ("state", "percent", "bytes_done", "rate_bps", "bytes_total", "status", "reason")))
PYEOF
}

# never_decreasing <field number>: whether that column of job_records output on stdin never goes down.
never_decreasing() { awk -v f="$1" 'NR > 1 && $f + 0 < last + 0 {bad = 1} {last = $f} END {exit bad}'; }

# listed_job <job> [key...]: "state status reason" (or the keys named) of that job in a
# `busctl --json=short call ... ListJobs` answer on stdin, "-" for an empty value; nothing when the job is not listed.
listed_job() {
    python3 -c '
import json, sys
job = sys.argv[1]
keys = sys.argv[2:] or ["state", "status", "reason"]
try:
    answer = json.loads(sys.stdin.read())
except ValueError:
    sys.exit(0)
for jobs in answer.get("data") or []:
    for rec in jobs if isinstance(jobs, list) else []:
        if not isinstance(rec, dict):
            continue
        rec = {k: (v.get("data") if isinstance(v, dict) else v) for k, v in rec.items()}
        if rec.get("id") == job:
            print(" ".join(str(rec.get(k, "")) or "-" for k in keys))
' "$@"
}

# job_said <job>: "status: detail" of that job as the service lists it (RUY-1316: a failed job says why, in
# Flatpak's words), for a FAIL line.
job_said() {
    local listed
    listed="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListJobs 2>/dev/null)"
    echo "$(printf '%s' "$listed" | listed_job "$1" status): $(printf '%s' "$listed" | listed_job "$1" detail)"
}

# uninstall_present <ref>...: removes those of them that are installed, flatpak's errors shown (RUY-1316: a cleanup
# that sent them to /dev/null left the app installed for every later step, and nobody saw why).
uninstall_present() {
    local present="" r
    for r in "$@"; do flatpak info --system "$r" >/dev/null 2>&1 && present="$present $r"; done
    [ -z "$present" ] && return 0
    # shellcheck disable=SC2086
    flatpak uninstall --system -y --noninteractive $present >/dev/null && return 0
    echo "cleanup: flatpak uninstall$present failed (its error above)"
    return 1
}

# remote_delete_present <remote>: deletes the system remote if it is there, flatpak's errors shown.
remote_delete_present() {
    flatpak remotes --system --columns=name 2>/dev/null | grep -qx "$1" || return 0
    flatpak remote-delete --system --force "$1" >/dev/null && return 0
    echo "cleanup: flatpak remote-delete $1 failed (its error above)"
    return 1
}

# served_bytes: the bytes of objects the throttled server has sent so far.
served_bytes() { cat "$dwork/sent" 2>/dev/null || echo 0; }

# store_rss: ruya-store's resident memory in kB (0 when it does not run).
store_rss() {
    spid="$(systemctl show -p MainPID --value ruya-store)"
    [ "${spid:-0}" -gt 0 ] && ps -o rss= -p "$spid" | tr -d ' ' || echo 0
}

# A signed repository with a runtime and two apps of many incompressible files each (OSTree keeps whole
# objects in its staging directory over a pause: a few big files would leave nothing to resume).
dl_repo() {
    rm -rf "$dwork"; mkdir -p "$dwork/gpg" "$dwork/rt/files" "$dwork/rt/var" "$dwork/rt/usr/share"
    chmod 700 "$dwork/gpg"
    gpg --homedir "$dwork/gpg" --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "ruya-store-dl-test <test@example.org>" default default never >/dev/null 2>&1 || return 1
    dkey="$(gpg --homedir "$dwork/gpg" --list-keys --with-colons | awk -F: '/^pub/ {k=$5} END {print k}')"
    echo hello > "$dwork/rt/usr/share/hello"
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$drt" "$drt" "$drt" > "$dwork/rt/metadata"
    dsign="--gpg-sign=$dkey --gpg-homedir=$dwork/gpg"
    # shellcheck disable=SC2086
    flatpak build-export --runtime $dsign "$dwork/repo" "$dwork/rt" stable >/dev/null 2>&1 || return 1
    for spec in "$dapp:60" "$dapp2:40" "$dapp3:30"; do
        id="${spec%%:*}"; files="${spec##*:}"; dir="$dwork/app-$id"
        mkdir -p "$dir/files/bin" "$dir/files/share/payload" "$dir/var"
        i=0
        while [ "$i" -lt "$files" ]; do head -c 2000000 /dev/urandom > "$dir/files/share/payload/part$i.bin"; i=$((i + 1)); done
        ( cd "$dir/files/share/payload" && sha256sum part*.bin ) > "$dwork/$id.sha256"
        printf '#!/bin/sh\necho hello\n' > "$dir/files/bin/hello"; chmod 755 "$dir/files/bin/hello"
        printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=hello\n' "$id" "$drt" "$drt" > "$dir/metadata"
        flatpak build-finish --command=hello "$dir" >/dev/null 2>&1 || return 1
        # shellcheck disable=SC2086
        flatpak build-export $dsign "$dwork/repo" "$dir" stable >/dev/null 2>&1 || return 1
    done
    # shellcheck disable=SC2086
    flatpak build-update-repo $dsign "$dwork/repo" >/dev/null 2>&1 || true
    gpg --homedir "$dwork/gpg" --export "$dkey" > "$dwork/key.gpg"
}

dl_clean() {
    [ -n "${dserver:-}" ] && kill "$dserver" 2>/dev/null
    pkill -f "python3 - $dwork " 2>/dev/null
    [ -n "${dmon:-}" ] && kill "$dmon" 2>/dev/null
    uninstall_present "$dapp" "$dapp2" "$dapp3" "$drt"
    remote_delete_present "$dremote"
    rm -rf "$dwork"
}

# dl_serve <bytes per second>: the test repository built and served at that rate, its remote added, its apps in the Store, and
# the Store's signals written to $dwork/signals.log ($dmon). Exits when a step fails; dl_clean runs on every exit from here on.
dl_serve() {
    dl_clean
    dl_repo && ok "download test repository built (three apps, 120, 80 and 60 MB)" || { bad "cannot build the download test repository"; dl_clean; exit 1; }
    trap dl_clean EXIT
    rm -f "$dwork/served"
    dserver="$(serve_throttled "$dwork" "$dport" "$1" "$dwork/served" "$dwork/sent")" \
        || { bad "cannot serve the throttled remote on port $dport"; exit 1; }
    # AddRemote takes https: and file: only; the throttled remote is plain http on localhost, added by root.
    flatpak remote-add --system --gpg-import="$dwork/key.gpg" "$dremote" "http://127.0.0.1:$dport/repo" \
        && ok "the throttled remote is added" || { bad "flatpak remote-add of the throttled remote"; exit 1; }
    # The Store reads the remotes' apps at start: restart it so its catalogue has the test apps.
    systemctl restart ruya-store
    n=0
    until dl_call Search sa{sv} "TestDownload" 0 | grep -q "$dapp2" || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    dl_call Search sa{sv} "TestDownload" 0 | grep -q "$dapp2" && ok "the Store lists the test apps" || { bad "the Store never listed the test apps"; exit 1; }
    : > "$dwork/signals.log"
    busctl --system --json=short monitor "$svc" > "$dwork/signals.log" 2>&1 &
    dmon=$!
    sleep 2
}

# dl_install <app>: Install, and the job's id in $newjob; exits when it is refused.
dl_install() {
    local out
    out="$(dl_call Install sssas "$1" "" "" 0)"
    newjob="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$newjob" ] && ok "Install of $1 queued $newjob" || { bad "Install of $1: $out"; exit 1; }
}

# --- judge_jobs begin (test-vm-checks.sh sources these lines)
# judge_jobs <ListJobs answer> <job> <what it is> <state status reason> [<job> <what> <wanted>]...: each job is listed like that.
judge_jobs() {
    local answer="$1" got
    shift
    while [ "$#" -ge 3 ]; do
        got="$(printf '%s' "$answer" | listed_job "$1")"
        [ "$got" = "$3" ] && ok "$2 is listed '$3'" || bad "$2 ($1) is listed '${got:-not at all}', not '$3'"
        shift 3
    done
}
# --- judge_jobs end

dl_call() { as_shell busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }

# dl_wait <job> <seconds> <awk condition on the job_records columns>: waits until a JobChanged of the job
# matches ($1 state, $2 percent, $3 bytes_done, $4 rate_bps, $5 bytes_total, $6 status).
dl_wait() {
    n=0
    while [ "$n" -lt "$2" ]; do   # vmt-wait: RUY-2050 a counted poll
        job_records "$1" "$dwork/signals.log" | awk "$3 {found = 1} END {exit !found}" && return 0
        sleep 1; n=$((n + 1))
    done
    return 1
}

# --- perms (RUY-744): the console's permission overrides, seen from inside a real sandbox
papp=${fixture_ns}.TestPerms
prt=${fixture_ns}.TestPermsRuntime
premote=ruyaos-perms-test
pwork=/var/lib/ruya-store-perms-test

# A signed repository with a runtime that has bash (and the libraries it loads) and one app that asks for
# the network, all devices, sound and the session bus (the console's sandbox floor takes the last, RUY-1504).
# Its command prints what the sandbox has, one fact per line.
perms_repo() {
    rm -rf "$pwork"; mkdir -p "$pwork/gpg" "$pwork/rt/usr/bin" "$pwork/rt/usr/lib64" "$pwork/rt/files" "$pwork/rt/var" \
        "$pwork/app/files/bin" "$pwork/app/var"
    chmod 700 "$pwork/gpg"
    gpg --homedir "$pwork/gpg" --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "ruya-store-perms-test <test@example.org>" default default never >/dev/null 2>&1 || return 1
    pkey="$(gpg --homedir "$pwork/gpg" --list-keys --with-colons | awk -F: '/^pub/ {k=$5} END {print k}')"
    cp /usr/bin/bash "$pwork/rt/usr/bin/bash" && cp /usr/bin/bash "$pwork/rt/usr/bin/sh" || return 1
    for lib in $(ldd /usr/bin/bash | awk '/=> \//{print $3} /ld-linux/{print $1}' | sort -u); do
        cp "$lib" "$pwork/rt/usr/lib64/" || return 1
    done
    printf '[Runtime]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\n' "$prt" "$prt" "$prt" > "$pwork/rt/metadata"
    cat > "$pwork/app/files/bin/probe" <<'EOF'
#!/bin/sh
# Network interfaces other than lo: /proc/net is the sandbox's own network namespace.
n=0
while read -r line; do
    case "$line" in
        *:*) name="${line%%:*}"; name="${name// /}"; [ "$name" != lo ] && n=$((n + 1)) ;;
    esac
done < /proc/net/dev
echo "net=$n"
[ -e /dev/input ] && echo "input=yes" || echo "input=no"
[ -e /dev/dri ] && echo "dri=yes" || echo "dri=no"
[ -e /dev/bus/usb ] && echo "usb=yes" || echo "usb=no"
EOF
    chmod 755 "$pwork/app/files/bin/probe"
    printf '[Application]\nname=%s\nruntime=%s/x86_64/stable\nsdk=%s/x86_64/stable\ncommand=probe\n' "$papp" "$prt" "$prt" > "$pwork/app/metadata"
    psign="--gpg-sign=$pkey --gpg-homedir=$pwork/gpg"
    # shellcheck disable=SC2086
    flatpak build-export --runtime $psign "$pwork/repo" "$pwork/rt" stable >/dev/null 2>&1 || return 1
    flatpak build-finish --command=probe --share=network --device=all --socket=pulseaudio --socket=session-bus "$pwork/app" >/dev/null 2>&1 || return 1
    # shellcheck disable=SC2086
    flatpak build-export $psign "$pwork/repo" "$pwork/app" stable >/dev/null 2>&1 || return 1
    # shellcheck disable=SC2086
    flatpak build-update-repo $psign "$pwork/repo" >/dev/null 2>&1 || true
    {
        printf '[Flatpak Repo]\nTitle=Permissions check\nUrl=file://%s/repo\n' "$pwork"
        printf 'GPGKey=%s\n' "$(gpg --homedir "$pwork/gpg" --export "$pkey" | base64 -w0)"
    } > "$pwork/perms.flatpakrepo"
}

# What the app's sandbox has now: "net=N input=yes|no dri=yes|no usb=yes|no" (a new sandbox each time).
perms_probe() { flatpak run --system "$papp" 2>/dev/null | tr '\n' ' '; }
# The devices entries of an override keyfile on stdin, sorted, on one line ("!all dri input"): Flatpak
# writes them in its own order.
perms_devices_of() { sed -n 's/^devices=//p' | tr ';' '\n' | sed '/^$/d' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
perms_devices() { flatpak override --system --show "$papp" | perms_devices_of; }
perms_call() { busctl --system call "$svc" "$path" "$ifc" "$@" 2>&1; }
# The count GetWithdrawnCounts (busctl: `sa{su} "ok" 2 "<id>" 2 "<id>" 1`) gives the test app, on stdin; nothing when
# the app is not listed.
perms_count_of() { sed -n "s/^sa{su} \"ok\" [0-9][0-9]* .*\"$papp\" \([0-9][0-9]*\).*/\1/p"; }
# Whole milliseconds a command takes, wall clock (RUY-1190: the cost of a read under load).
perms_ms() { local t0 t1; t0="$(date +%s%N)"; "$@" >/dev/null 2>&1; t1="$(date +%s%N)"; echo $(( (t1 - t0) / 1000000 )); }
perms_clean() {
    uninstall_present "$papp" "$prt"
    flatpak override --system --reset "$papp" >/dev/null || echo "cleanup: flatpak override --reset $papp failed (its error above)"
    remote_delete_present "$premote"
    rm -rf "$pwork"
}

# --- playmanaged (RUY-1244): the Store leaves a .play app to Play1
# The console's own remote, where ruya-play installs every .play app from (`ruya_flatpak::PLAY_REMOTE`).
play_remote=ruyaos-play-local
# The status of a Store1 job call (busctl: `ss "play-managed" ""`), on stdin.
store_status_of() { sed -n 's/^ss "\([^"]*\)".*/\1/p'; }
# Whether the system installation has the remote already (a .play app was installed on this VM).
play_remote_exists() { flatpak remotes --system --columns=name 2>/dev/null | grep -qx "$play_remote"; }
# Whether the remote is the stand-in this check added: its URL is the test repository under $pwork.
playmanaged_remote_is_ours() { flatpak remotes --system --columns=name,url 2>/dev/null | grep -q "^$play_remote[[:space:]].*file://$pwork/repo"; }
playmanaged_clean() {
    uninstall_present "$papp" "$prt"
    remote_delete_present "$play_remote"
    rm -rf "$pwork"
}

# --- offline (RUY-2312): a start without a network keeps the catalogue
here="$(cd "$(dirname "$0")" && pwd)"
offline_unit=ruya-store-offline.service
offline_log="${STORE_OFFLINE_LOG:-/var/tmp/ruya-store-offline.log}"
# How long each of the four waits for a catalogue may take, in seconds by the clock: before networking goes off, without it,
# without the record too, and after it came back (a read of Flathub, with its AppStream data). With offline_quiet and a last
# poll each that hangs (busctl gives up after 25 s) they stay well inside the unit's RuntimeMaxSec (lib/vm-offline.sh), which
# test-vm-checks.sh holds them to.
offline_waits="${STORE_OFFLINE_WAITS:-120 60 120 240}"
offline_quiet="${STORE_OFFLINE_QUIET:-75}"        # longer than the first retry waits (reread.rs, RETRIES)
offline_work="${STORE_OFFLINE_WORK:-/var/tmp/ruya-store-offline}"
offline_least="${STORE_OFFLINE_LEAST:-1000}"      # Flathub has 3,600 apps
store_state="${STORE_STATE:-/var/lib/ruya-store}"
summaries="${STORE_SUMMARIES:-/var/lib/flatpak/repo/tmp/cache/summaries}"
offline_mon=""

# store_catalogue <file>: every app of the catalogue as "<id> <download size, 0 unknown> <name>", sorted.
store_catalogue() {
    busctl --system --json=short call "$svc" "$path" "$ifc" Search 'sa{sv}' "" 0 2>/dev/null | python3 -c '
import json, sys
try:
    apps = json.load(sys.stdin)["data"][0]
except ValueError:
    sys.exit(0)
of = lambda a, k, d: a.get(k, {}).get("data", d)
out = sorted("%s %d %s\n" % (of(a, "id", ""), of(a, "download_size", 0), of(a, "name", "")) for a in apps)
sys.stdout.buffer.write("".join(out).encode())
' > "$1"
}
# Of such a file: how many apps have a name of their own (not the last part of the id), and how many a size.
store_named() { awk '{ n = split($1, p, "."); name = $0; sub(/^[^ ]+ [^ ]+ /, "", name); if (name != p[n]) c++ } END { print c + 0 }' "$1"; }
store_sized() { awk '$2 > 0 { c++ } END { print c + 0 }' "$1"; }
store_enough() { store_catalogue "$1"; [ "$("store_$2" "$1")" -ge "$offline_least" ]; }
# store_settled <n> <file> named|sized: waits, as long as the n-th of offline_waits, until enough apps of the catalogue are;
# leaves the last one read in the file.
store_settled() { wait_for "$(echo "$offline_waits" | cut -d' ' -f"$1")" store_enough "$2" "$3"; }
store_said() { journalctl -u ruya-store --since "$1" -o cat --no-pager 2>/dev/null | grep -c "$2"; }
offline_clean() {
    [ -n "$offline_mon" ] && kill "$offline_mon" 2>/dev/null
    rm -rf "${offline_work:?}"
}

check_offline() {
    local w="$offline_work" since pid app said i
    rm -rf "${w:?}"; mkdir -p "$w"
    if store_settled 1 "$w/online" sized; then ok "with a network the catalogue has $(wc -l < "$w/online") apps, $(store_sized "$w/online") with a size"
    else bad "no catalogue to lose: $(wc -l < "$w/online") apps, $(store_sized "$w/online") with a size (needs the Internet)"; return; fi
    offline_begin || { bad "$offline_said"; return; }
    ok "networking is off"

    echo "--- a start without a network"
    systemctl stop ruya-store
    rm -f "$summaries"/flathub*
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    systemctl start ruya-store
    store_settled 2 "$w/offline" named || :
    if cmp -s "$w/online" "$w/offline"; then ok "the catalogue is the last known one, names and sizes"
    else bad "the catalogue has $(wc -l < "$w/offline") apps, $(store_named "$w/offline") with a name; first other line: $(diff "$w/online" "$w/offline" | sed -n 2p)"; fi
    active_role
    app="$(awk '$2 > 0 { print $1 }' "$w/online" | while read -r a; do [ -e "/var/lib/flatpak/app/$a" ] || { echo "$a"; break; }; done)"
    said="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0 2>&1)"
    if [ "$role" = admin ]; then echo "info: an admin is signed in, whom Install does not ask for a PIN: not looked at"
    else case "$said" in 'ss "permissions-unknown" ""'*) ok "Install of $app without an admin's PIN: permissions-unknown" ;; *) bad "Install of $app without an admin's PIN: $said" ;; esac; fi
    sleep "$offline_quiet"
    said="$(store_said "$since" 'not every remote can be read')"
    [ "$said" = 1 ] && ok "the journal says once that the remotes cannot be read" || bad "the journal says $said times that the remotes cannot be read"

    echo "--- and without the record of the last read"
    systemctl stop ruya-store
    rm -f "$store_state/last-read.json"
    systemctl start ruya-store
    if store_settled 3 "$w/bare" named; then ok "$(store_named "$w/bare") apps have the name their AppStream data gives"
    else bad "only $(store_named "$w/bare") of $(wc -l < "$w/bare") apps have a name"; fi
    said="$(store_sized "$w/bare")"
    [ "$said" = 0 ] && ok "no size is made up" || bad "$said apps have a size nobody has read"
    said="$(busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0 2>&1)"
    case "$said" in 'ss "unknown-app" ""'*) ok "Install of $app, which no remote has listed: unknown-app" ;; *) bad "Install of $app: $said" ;; esac

    echo "--- the network comes"
    pid="$(systemctl show -P MainPID ruya-store)"
    busctl --system --json=short monitor "$svc" > "$w/signals.log" 2>/dev/null &
    offline_mon=$!
    sleep 1
    since="$(date '+%Y-%m-%d %H:%M:%S')"
    i="$SECONDS"
    nmcli networking on
    if store_settled 4 "$w/again" sized; then ok "the remotes were read again $((SECONDS - i)) s after networking was turned on"
    else bad "$((SECONDS - i)) s after networking was turned on $(store_sized "$w/again") apps have a size"; fi
    for i in 1 2 3 4 5; do   # vmt-wait: RUY-2312 the monitor writes a moment after the catalogue is there
        grep -Eq '"member": ?"CatalogChanged"' "$w/signals.log" && break
        sleep 1
    done
    grep -Eq '"member": ?"CatalogChanged"' "$w/signals.log" && ok "CatalogChanged told it" || bad "no CatalogChanged"
    said="$(store_said "$since" 'the remotes are read again')"
    [ "$said" = 1 ] && ok "the journal says once that they are read again" || bad "the journal says $said times that they are read again"
    said="$(systemctl show -P MainPID ruya-store)"
    [ -n "$pid" ] && [ "$said" = "$pid" ] && ok "without a restart of the service" || bad "ruya-store's process was '$pid', is '$said'"
}

case "${1:-check}" in
offline|offline-run|offline-result)
    . "$here/lib/vm-offline.sh" && . "$here/lib/vm-wait.sh" \
        || { echo "FAIL: lib/vm-offline.sh and lib/vm-wait.sh must be next to this script"; exit 1; }
    ;;
esac

case "${1:-check}" in
offline) offline_start; exit ;;
offline-result) offline_result; exit ;;
offline-run)
    trap 'nmcli networking on; offline_clean' EXIT
    check_offline
    ;;
security)
    echo "unit hardening: scripts/vm-security-check.sh (one place, with a baseline)"
    ;;
clean)
    # RUY-708: a check that died while the install was held leaves the drop-in and the shim.
    # RUY-28: a check that died while the install was held leaves the test remote on the throttled URL.
    pkill -f "python3 - $work " 2>/dev/null
    flatpak remote-modify --system --url="file://$work/repo" "$remote" >/dev/null 2>&1
    uninstall_present "$app" "$rt" "$rapp" "$rrt"
    remote_delete_present "$remote"
    rm -rf "$work"
    perms_clean
    dl_clean
    # The stand-in remote of `playmanaged`, only when it is the one this check made, by its URL (the real
    # remote of a .play app is never removed here).
    playmanaged_remote_is_ours && playmanaged_clean
    ;;
downloads)
    # RUY-28: an install from a large local remote served at 3 MB/s shows bytes_done and rate_bps moving in
    # JobChanged; PauseJob stops it (paused, no JobFinished) and the queue goes on; a second install is
    # cancelled (cancelled, nothing installed); ResumeJob ends ok with every payload file as it was built. Then
    # ruya-store is killed (SIGKILL) mid-pull: the job is failed/interrupted, the reinstall pulls less than the
    # whole app (the staged objects survived and were reused), `ostree fsck` is clean and the installed commit
    # is the one built. Staged objects are not checked again on resume (decision (c), ADR-026): the integrity
    # boundary is OSTree's check at fetch. GetDownloadStats counts today's bytes; the service's RSS is printed
    # before and after three transactions.
    echo "flatpak: $(flatpak --version)"
    dl_serve 3000000
    rss_before="$(store_rss)"

    echo "--- bytes and rate"
    out="$(dl_call Install sssas "$dapp" "" "" 0)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job" ] && ok "Install queued $job" || { bad "Install: $out"; exit 1; }
    dl_wait "$job" 60 '$1 == "running" && $3 > 4000000 && $4 > 0 && $5 > 100000000' \
        && ok "JobChanged: running, bytes_done above 4 MB, rate_bps above 0, bytes_total known" \
        || bad "no running JobChanged with bytes and a rate: $(job_records "$job" "$dwork/signals.log" | tail -3 | tr '\n' ';')"
    job_records "$job" "$dwork/signals.log" | tail -4
    rate="$(job_records "$job" "$dwork/signals.log" | awk '$1 == "running" {r = $4} END {print r + 0}')"
    [ "$rate" -gt 1000000 ] && [ "$rate" -lt 6000000 ] && ok "the rate is about the server's 3 MB/s ($rate B/s)" || bad "the rate is $rate B/s, the server sends 3 MB/s"
    [ "$(job_records "$job" "$dwork/signals.log" | awk '$1 == "running"' | wc -l)" -ge 3 ] \
        && ok "JobChanged comes again while the bytes move" || bad "fewer than three JobChanged while running"

    echo "--- pause"
    case "$(dl_call PauseJob s "$job")" in 's "ok"') ok "PauseJob";; *) bad "PauseJob";; esac
    dl_wait "$job" 20 '$1 == "paused"' && ok "JobChanged: paused" || bad "the job never reported paused"
    paused_bytes="$(job_records "$job" "$dwork/signals.log" | awk '$1 == "paused" {b = $3} END {print b + 0}')"
    paused_line="$(wc -l < "$dwork/signals.log")"
    sleep 3
    grep -h '"member":"JobFinished"' "$dwork/signals.log" | grep -q "\"$job\"" && bad "a pause sent JobFinished" || ok "no JobFinished for the pause"
    flatpak list --system --app --columns=application | grep -qx "$dapp" && bad "the paused app is installed" || ok "the paused app is not installed"
    case "$(dl_call PauseJob s "$job")" in 's "wrong-state"') ok "PauseJob of a paused job: wrong-state";; *) bad "PauseJob again";; esac
    case "$(dl_call ResumeJob s job-999999)" in 's "unknown-job"') ok "ResumeJob of an unknown job: unknown-job";; *) bad "ResumeJob unknown";; esac
    case "$(dl_call MoveJob su "$job" 1)" in 's "wrong-state"') ok "MoveJob of a paused job: wrong-state";; *) bad "MoveJob paused";; esac


    echo "--- a paused job does not hold the queue; cancel another"
    out="$(dl_call Install sssas "$dapp2" "" "" 0)"
    job2="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job2" ] && ok "Install queued $job2" || bad "Install of the second app: $out"
    dl_wait "$job2" 60 '$1 == "running" && $3 > 0' && ok "the second job runs while the first is paused" || bad "the second job never ran"
    case "$(dl_call CancelJob s "$job2")" in 's "ok"') ok "CancelJob";; *) bad "CancelJob";; esac
    fin2="$(wait_job_in "$dwork/signals.log" "$job2" 30)" || fin2=""
    echo "$fin2" | grep -q '"cancelled"' && ok "JobFinished: cancelled" || bad "the cancelled job finished as: ${fin2:-nothing}"
    flatpak list --system --app --columns=application | grep -qx "$dapp2" && bad "the cancelled app is installed" || ok "nothing installed"
    case "$(dl_call CancelJob s "$job2")" in 's "wrong-state"') ok "CancelJob of a finished job: wrong-state";; *) bad "CancelJob again";; esac

    echo "--- resume to the end"
    case "$(dl_call ResumeJob s "$job")" in 's "ok"') ok "ResumeJob";; *) bad "ResumeJob";; esac
    fin="$(wait_job_in "$dwork/signals.log" "$job" 300)" || fin=""
    echo "$fin" | grep -q '"ok"' && ok "the resumed install finished ok" || bad "the resumed install finished as: ${fin:-nothing within 300 s}"
    job_records "$job" "$dwork/signals.log" | never_decreasing 2 && ok "percent never decreased" || bad "percent went down: $(job_records "$job" "$dwork/signals.log" | awk '{print $2}' | tr '\n' ' ')"
    job_records "$job" "$dwork/signals.log" | never_decreasing 3 && ok "bytes_done never decreased" || bad "bytes_done went down"
    last="$(job_records "$job" "$dwork/signals.log" | tail -1)"
    echo "last record: $last"
    case "$last" in "finished 100 "*" ok "*|"finished 100 "*" ok") ok "the last JobChanged is finished, 100, ok";; *) bad "the last JobChanged: $last";; esac
    total_bytes="$(echo "$last" | awk '{print $3}')"
    [ "$total_bytes" -gt "$paused_bytes" ] 2>/dev/null && ok "bytes_done grew after the resume ($paused_bytes -> $total_bytes)" || bad "bytes_done after the resume: $total_bytes (paused at $paused_bytes)"
    tail -n +"$paused_line" "$dwork/signals.log" | grep -q '"member":"JobChanged"' && ok "JobChanged after the resume" || bad "no JobChanged after the resume"
    deployed="$(flatpak info --system --show-location "$dapp" 2>/dev/null)/files/share/payload"
    if ( cd "$deployed" 2>/dev/null && sha256sum -c --quiet "$dwork/$dapp.sha256" ); then
        ok "every deployed payload file of the resumed install is the one built"
    else
        bad "the deployed payload of the resumed install differs from the built one"
    fi
    # Three transactions ran in the service (the paused run, the cancelled one, the resumed one): the lead
    # moves transactions to a bus-less helper if this grows from run to run.
    echo "INFO: ruya-store RSS before and after three transactions: ${rss_before} kB -> $(store_rss) kB"

    echo "--- SIGKILL mid-pull: the staged objects survive, nothing deployed is damaged"
    sent_before="$(served_bytes)"
    out="$(dl_call Install sssas "$dapp3" "" "" 0)"
    job3="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job3" ] && ok "Install queued $job3" || bad "Install of the third app: $out"
    dl_wait "$job3" 120 '$1 == "running" && $3 > 20000000' && ok "the third install is pulling (bytes_done above 20 MB)" || bad "the third install never pulled 20 MB"
    pid="$(systemctl show -p MainPID --value ruya-store)"
    kill -KILL "$pid" && ok "SIGKILL to ruya-store ($pid) while it pulls" || bad "could not kill ruya-store ($pid)"
    sent_killed=$(( $(served_bytes) - sent_before ))
    kill "$dmon" 2>/dev/null
    # The unit restarts on failure; the job table says what happened to the killed job.
    n=0
    until listed="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListJobs 2>/dev/null | listed_job "$job3")" \
        && [ -n "$listed" ] || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    [ "$(systemctl show -p MainPID --value ruya-store)" != "$pid" ] && ok "ruya-store came back with another PID" || bad "ruya-store did not restart"
    [ "$listed" = "finished failed interrupted" ] && ok "the killed job is listed finished, failed, interrupted" || bad "the killed job is listed as: '${listed:-nothing}'"
    flatpak list --system --app --columns=application | grep -qx "$dapp3" && bad "the killed install is installed" || ok "the killed install left nothing installed"
    busctl --system --json=short monitor "$svc" >> "$dwork/signals.log" 2>&1 &
    dmon=$!
    sleep 2
    sent_mark="$(served_bytes)"
    out="$(dl_call Install sssas "$dapp3" "" "" 0)"
    job4="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job4" ] && ok "Install queued $job4 again" || bad "the reinstall: $out"
    fin4="$(wait_job_in "$dwork/signals.log" "$job4" 300)" || fin4=""
    echo "$fin4" | grep -q '"ok"' && ok "the reinstall finished ok" || bad "the reinstall finished as: ${fin4:-nothing within 300 s}"
    sent_again=$(( $(served_bytes) - sent_mark ))
    total3="$(job_records "$job4" "$dwork/signals.log" | awk '$5 > 0 {t = $5} END {print t + 0}')"
    echo "the killed pull was sent $sent_killed bytes; the reinstall $sent_again of $total3"
    [ "$total3" -gt 0 ] && [ "$sent_again" -lt "$total3" ] \
        && ok "the reinstall pulled less than the whole app: the objects staged before the SIGKILL were reused" \
        || bad "the reinstall pulled $sent_again of $total3 bytes: nothing staged was reused"
    ostree fsck --repo=/var/lib/flatpak/repo > "$dwork/fsck.log" 2>&1 \
        && ok "ostree fsck --repo=/var/lib/flatpak/repo is clean" || bad "ostree fsck: $(tail -3 "$dwork/fsck.log" | tr '\n' ';')"
    built="$(ostree --repo="$dwork/repo" rev-parse "app/$dapp3/x86_64/stable" 2>/dev/null)"
    installed="$(flatpak info --system --show-commit "$dapp3" 2>/dev/null)"
    [ -n "$built" ] && [ "$installed" = "$built" ] && ok "the installed commit is the one built ($built)" || bad "the installed commit '$installed' is not the built '$built'"
    deployed="$(flatpak info --system --show-location "$dapp3" 2>/dev/null)/files/share/payload"
    ( cd "$deployed" 2>/dev/null && sha256sum -c --quiet "$dwork/$dapp3.sha256" ) \
        && ok "every deployed payload file of the reinstall is the one built" || bad "the deployed payload of the reinstall differs from the built one"

    echo "--- stats"
    stats="$(dl_call GetDownloadStats u 1)"
    echo "$stats" | head -c 300; echo
    case "$stats" in 'saa{sv} "ok" 1 '*) ok "GetDownloadStats: today has bytes";; *) bad "GetDownloadStats 1: $stats";; esac
    case "$(dl_call GetDownloadStats u 0)" in 'saa{sv} "invalid" 0') ok "GetDownloadStats 0: invalid";; *) bad "GetDownloadStats 0";; esac
    [ -s /var/lib/ruya-store/downloads.json ] && ok "the ledger is in the state directory" || bad "/var/lib/ruya-store/downloads.json is missing"
    private_files /var/lib/ruya-store/downloads.json
    trap - EXIT
    dl_clean
    ;;
reboot-jobs)
    # RUY-2118: before the reboot of `vm-reboot-check.ps1 -Jobs`: one install paused by the player, one that runs and one that
    # waits for it, from the throttled remote. The running one has 80 MB to fetch at 1 MB/s, so the system goes down under it.
    dl_serve 1000000
    dl_install "$dapp"; paused="$newjob"
    dl_wait "$paused" 60 '$1 == "running" && $3 > 2000000' && ok "the first install fetches" || bad "the first install never fetched 2 MB"
    case "$(dl_call PauseJob s "$paused")" in 's "ok"') ok "PauseJob";; *) bad "PauseJob";; esac
    dl_wait "$paused" 20 '$1 == "paused"' || bad "the job never reported paused"
    dl_install "$dapp2"; runs="$newjob"
    dl_wait "$runs" 60 '$1 == "running" && $3 > 2000000' && ok "the second install fetches" || bad "the second install never fetched 2 MB"
    dl_install "$dapp3"; waits="$newjob"
    dl_wait "$waits" 20 '$1 == "queued"' || bad "the third install was never queued"
    answer="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListJobs 2>/dev/null)"
    judge_jobs "$answer" "$paused" "the paused install" "paused - -" "$runs" "the running install" "running - -" "$waits" "the queued install" "queued - -"
    echo "$(cat /proc/sys/kernel/random/boot_id) $paused $runs $waits" > "$dwork/reboot-jobs"
    kill "$dmon" 2>/dev/null
    if [ "$fail" = 0 ]; then
        sync
        trap - EXIT             # the server goes down with the system, under the running install; the second half cleans up
    fi
    ;;
reboot-jobs-verify)
    # RUY-2118: on the next boot. The running and the queued install are over ("interrupted"), the paused one is still paused
    # (what it fetched went with the boot: "restarted"), nothing of the three is installed and Flatpak's repository is whole.
    read -r boot paused runs waits < "$dwork/reboot-jobs" 2>/dev/null
    [ -n "${waits:-}" ] || { bad "no $dwork/reboot-jobs: the first half (reboot-jobs) did not pass on the boot before this one"; dl_clean; exit 1; }
    trap dl_clean EXIT
    [ "$boot" != "$(cat /proc/sys/kernel/random/boot_id)" ] && ok "the system was restarted" || { bad "this is still the boot of the first half"; exit 1; }
    n=0
    until answer="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListJobs 2>/dev/null)" && [ -n "$answer" ] || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    judge_jobs "$answer" "$paused" "the paused install" "paused - restarted" "$runs" "the install that ran" "finished failed interrupted" \
        "$waits" "the install that was queued" "finished failed interrupted"
    for id in "$dapp" "$dapp2" "$dapp3"; do
        flatpak list --system --app --columns=application | grep -qx "$id" && bad "$id is installed" || ok "$id is not installed"
    done
    ostree fsck --repo=/var/lib/flatpak/repo > "$dwork/fsck.log" 2>&1 \
        && ok "ostree fsck --repo=/var/lib/flatpak/repo is clean" || bad "ostree fsck: $(tail -3 "$dwork/fsck.log" | tr '\n' ';')"
    case "$(dl_call CancelJob s "$paused")" in 's "ok"') ok "CancelJob of the paused install";; *) bad "CancelJob of the paused install";; esac
    trap - EXIT
    dl_clean
    ;;
playmanaged)
    # RUY-1244: Play1 owns a .play app's install, update, rollback and removal; Store1 answers play-managed to
    # Install, Update, Uninstall and Rollback of an app installed from the console's own remote and runs no
    # Flatpak command, so the app is still installed and still starts. The test app of the perms repository
    # stands in for a .play app: the rule is the Flatpak origin, not the id (a real package is installed by
    # vm-play-check.sh; the remote is the one thing the Store reads). The remote is added here, as ruya-play
    # does on its first install; a VM that has it already (a .play app was installed) is not touched.
    echo "flatpak: $(flatpak --version)"
    playmanaged_remote_is_ours && playmanaged_clean      # a killed run's stand-in
    if play_remote_exists; then
        echo "UNVERIFIED: this VM already has the remote $play_remote (a .play app was installed); the stand-in cannot use it. Run on a VM without one."
        exit 0
    fi
    perms_clean
    # The stand-in remote and the app go on every path out of here, a kill included (the remote is not there yet:
    # the check above ended otherwise).
    trap playmanaged_clean EXIT
    perms_repo && ok "test repository built" || { bad "cannot build the test repository"; exit 1; }
    # flatpak's stderr stays on the log (RUY-1316: a failed install said nothing).
    flatpak remote-add --system --noninteractive "$play_remote" "$pwork/perms.flatpakrepo" >/dev/null \
        && ok "the stand-in remote $play_remote is added" || { bad "cannot add the remote $play_remote (flatpak's error above)"; exit 1; }
    flatpak install --system -y --noninteractive "$play_remote" "$papp" >/dev/null \
        && ok "the test app is installed from $play_remote" || { bad "cannot install $papp from $play_remote (flatpak's error above)"; exit 1; }
    flatpak list --system --app --columns=application,origin | grep -q "^$papp.*$play_remote\$" \
        && ok "flatpak says the app's origin is $play_remote" || bad "flatpak origin of $papp: $(flatpak list --system --app --columns=application,origin | grep "$papp")"
    n=0
    until perms_call ListInstalled | grep -q "$papp" || [ "$n" -ge 60 ]; do sleep 1; n=$((n + 1)); done
    perms_call ListInstalled | grep -q "$papp" && ok "the Store lists the app" || { bad "the Store does not list $papp"; exit 1; }
    probe_before="$(perms_probe)"
    case "$probe_before" in *"net="*) ok "the app starts before the calls: $probe_before";; *) bad "the app does not start: '$probe_before'";; esac

    jobs_before="$(perms_call ListJobs | grep -o "$papp" | wc -l)"
    for call in "Uninstall sb $papp true" "Uninstall sb $papp false" "Update sssas $papp none none 0" "Install sssas $papp none none 0" "Rollback ss $papp abcdef123456"; do
        # shellcheck disable=SC2086
        got="$(perms_call $call | store_status_of)"
        [ "$got" = play-managed ] && ok "$call: play-managed" || bad "$call: '$got'"
    done
    sleep 2   # a job the refusal wrongly queued would be running by now
    [ "$(perms_call ListJobs | grep -o "$papp" | wc -l)" = "$jobs_before" ] && ok "no job was queued for the app" || bad "a job for $papp was queued"
    flatpak list --system --app --columns=application | grep -qx "$papp" && ok "the app is still installed" || bad "the app was removed"
    probe_after="$(perms_probe)"
    case "$probe_after" in *"net="*) ok "the app still starts: $probe_after";; *) bad "the app no longer starts: '$probe_after'";; esac
    # The other answers are the Store's own still.
    other="$(perms_call Update sssas "${fixture_ns}.NoSuchApp" "" "" 0 | store_status_of)"
    [ "$other" = unknown-app ] && ok "an unknown app is still unknown-app" || bad "Update of an unknown app: '$other'"
    # What Play1.Remove does: `flatpak uninstall`. The commit stays in the remote, so the catalogue still offers the
    # app and Install of it is still Play1's.
    flatpak uninstall --system -y --noninteractive "$papp" >/dev/null && ok "flatpak uninstall as Play1.Remove does" \
        || bad "flatpak uninstall $papp failed (its error above)"
    n=0
    while perms_call ListInstalled | grep -q "$papp" && [ "$n" -lt 30 ]; do sleep 1; n=$((n + 1)); done
    perms_call ListInstalled | grep -q "$papp" && bad "the Store still lists the removed app" || ok "the Store no longer lists the removed app"
    got="$(perms_call Install sssas "$papp" "" "" 0 | store_status_of)"
    [ "$got" = play-managed ] && ok "Install of the removed app: play-managed" || bad "Install of the removed app: '$got'"
    flatpak list --system --app --columns=application | grep -qx "$papp" && bad "the Store installed the removed app" || ok "the removed app stays removed"
    ;;
perms)
    # RUY-744: (a) a withdrawn network is gone inside the sandbox, (b) withdrawn devices keep /dev/input and
    # /dev/dri and lose the other device nodes (/dev/bus/usb), (c) a reset brings both back, (d) a caller that
    # is not an admin is refused; and the keys the console leaves alone are refused, and an uninstall drops
    # the override.
    echo "flatpak: $(flatpak --version)"
    perms_clean
    perms_repo && ok "permissions test repository built" || { bad "cannot build the permissions test repository"; exit 1; }
    case "$(perms_call AddRemote ss "$premote" "file://$pwork/perms.flatpakrepo")" in
        's "ok"') ok "AddRemote of the permissions repository";;
        *) bad "AddRemote of the permissions repository failed"; perms_clean; exit 1;;
    esac
    n=0
    until perms_call Search sa{sv} "TestPerms" 0 | grep -q "$papp" || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    # RUY-2315: it asks for all devices and the session bus.
    active_role
    if [ "$role" = admin ]; then echo "info: an admin is signed in, whom Install does not ask for a PIN: not looked at"
    else
        got="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$papp" "" "" 0 2>&1 | store_status_of)"
        [ "$got" = forbidden ] && ok "Install by the shell without an admin's PIN: forbidden" || bad "Install by the shell without an admin's PIN: '$got'"
    fi
    out="$(perms_call Install sssas "$papp" "" "" 2 all-devices session-bus)"
    case "$out" in 'ss "ok"'*) ok "Install queued";; *) bad "Install: $out";; esac
    n=0
    until perms_call ListInstalled | grep -q "$papp" || [ "$n" -ge 180 ]; do sleep 1; n=$((n + 1)); done
    perms_call ListInstalled | grep -q "$papp" && ok "the test app is installed" || { bad "the test app was not installed"; perms_clean; exit 1; }

    got="$(perms_call GetPermissions s "$papp")"
    echo "GetPermissions: $got"
    case "$got" in 'sasasasas "ok" 3 "network" "all-devices" "audio" 0 2 "network" "all-devices" 1 "session-bus"') ok "GetPermissions: effective network, all-devices, audio; nothing withdrawn; network and all-devices withdrawable; the session bus the console's";;
        *) bad "GetPermissions before any change: $got";; esac
    [ -e /dev/dri ] && host_dri=yes || host_dri=no
    [ -e /dev/input ] && host_input=yes || host_input=no
    [ -e /dev/bus/usb ] && host_usb=yes || host_usb=no
    echo "this VM: /dev/dri $host_dri, /dev/input $host_input, /dev/bus/usb $host_usb"
    before="$(perms_probe)"
    echo "sandbox before: $before"
    case "$before" in *"net=0 "*|"") bad "the sandbox has no network before any withdrawal: '$before'";; *) ok "the sandbox has a network interface before any withdrawal";; esac

    echo "--- (a) network"
    case "$(perms_call WithdrawPermission ss "$papp" network)" in 's "ok"') ok "WithdrawPermission network by root";; *) bad "WithdrawPermission network";; esac
    flatpak override --system --show "$papp" | grep -q '^shared=!network;' && ok "the override says shared=!network" || bad "override: $(flatpak override --system --show "$papp" | tr '\n' ' ')"
    perms_call GetPermissions s "$papp" | grep -q '^sasasasas "ok" 2 "all-devices" "audio" 1 "network" ' && ok "GetPermissions reports network withdrawn" || bad "GetPermissions after the withdrawal: $(perms_call GetPermissions s "$papp")"
    now="$(perms_probe)"; echo "sandbox: $now"
    case "$now" in *"net=0 "*) ok "(a) no network inside the sandbox";; *) bad "(a) the sandbox still has a network: '$now'";; esac

    echo "--- (b) all devices"
    case "$(perms_call WithdrawPermission ss "$papp" all-devices)" in 's "ok"') ok "WithdrawPermission all-devices by root";; *) bad "WithdrawPermission all-devices";; esac
    [ "$(perms_devices)" = '!all dri input' ] && ok "the override's devices are !all, input and dri" || bad "override: $(flatpak override --system --show "$papp" | tr '\n' ' ')"
    now="$(perms_probe)"; echo "sandbox: $now"
    if [ "$host_input" = yes ]; then
        case "$now" in *"input=yes"*) ok "(b) /dev/input is still reachable";; *) bad "(b) the controllers went with the devices: '$now'";; esac
    else
        echo "UNVERIFIED: (b) this VM has no /dev/input"
    fi
    if [ "$host_dri" = yes ]; then
        case "$now" in *"dri=yes"*) ok "(b) /dev/dri is still reachable";; *) bad "(b) the GPU went with the devices: '$now'";; esac
    else
        echo "UNVERIFIED: (b) this VM has no /dev/dri"
    fi
    if [ "$host_usb" = yes ]; then
        case "$now" in *"usb=no"*) ok "(b) /dev/bus/usb is not reachable";; *) bad "(b) /dev/bus/usb is still there: '$now'";; esac
    else
        echo "UNVERIFIED: (b) this VM has no /dev/bus/usb"
    fi

    echo "--- GetWithdrawnCounts (RUY-1190): the count of GetPermissions' withdrawn list, in one call"
    # a{su}: only apps with a withdrawn key are listed. The app has network and all-devices withdrawn now.
    got="$(perms_call GetWithdrawnCounts)"
    echo "GetWithdrawnCounts: $got"
    [ "$(echo "$got" | perms_count_of)" = 2 ] && ok "GetWithdrawnCounts counts 2 withdrawn for the test app" || bad "GetWithdrawnCounts after two withdrawals: $got"

    echo "--- cost (RUY-1190): reads do not queue behind each other"
    # 36 GetPermissions at once (the Privacy pane used to ask for every app twice), and in the middle of them
    # one more GetPermissions and the batch, each timed. Before the fix a read held the override lock across
    # three flatpak starts: 37 in parallel took 1.15 s on the Dell, the last one waited for all the others.
    # The limits are generous (a loaded VM starts processes slowly); they catch a queue, not a slow disk.
    limit_one=1500; limit_all=6000
    t0="$(date +%s%N)"
    for _ in $(seq 36); do perms_call GetPermissions s "$papp" >/dev/null & done
    t_get="$(perms_ms perms_call GetPermissions s "$papp")"
    t_batch="$(perms_ms perms_call GetWithdrawnCounts)"
    wait
    t_all=$(( ($(date +%s%N) - t0) / 1000000 ))
    echo "GetPermissions $t_get ms, GetWithdrawnCounts $t_batch ms among 36 more reads, all $t_all ms"
    [ "$t_get" -lt "$limit_one" ] && ok "a GetPermissions among 36 others answers in $t_get ms (limit $limit_one)" || bad "a GetPermissions among 36 others took $t_get ms (limit $limit_one)"
    [ "$t_batch" -lt "$limit_one" ] && ok "GetWithdrawnCounts among 36 reads answers in $t_batch ms (limit $limit_one)" || bad "GetWithdrawnCounts among 36 reads took $t_batch ms (limit $limit_one)"
    [ "$t_all" -lt "$limit_all" ] && ok "38 reads at once are all answered in $t_all ms (limit $limit_all)" || bad "38 reads at once took $t_all ms (limit $limit_all)"

    echo "--- refused keys"
    case "$(perms_call WithdrawPermission ss "$papp" audio)" in 's "not-withdrawable"') ok "audio is not-withdrawable";; *) bad "WithdrawPermission audio";; esac
    case "$(perms_call WithdrawPermission ss "$papp" session-bus)" in 's "console-withdrawn"') ok "WithdrawPermission of the session bus: console-withdrawn";; *) bad "WithdrawPermission session-bus";; esac
    case "$(perms_call RestorePermission ss "$papp" session-bus)" in 's "console-withdrawn"') ok "RestorePermission of the session bus: console-withdrawn (the floor stays)";; *) bad "RestorePermission session-bus";; esac
    case "$(perms_call WithdrawPermission ss "$papp" host-files)" in 's "invalid"') ok "a key the app does not ask for is invalid (an override never grants)";; *) bad "WithdrawPermission host-files";; esac
    case "$(perms_call WithdrawPermission ss "$papp" camera)" in 's "invalid"') ok "an unknown key is invalid";; *) bad "WithdrawPermission camera";; esac

    echo "--- RestorePermission keeps the other withdrawal"
    case "$(perms_call RestorePermission ss "$papp" network)" in 's "ok"') ok "RestorePermission network";; *) bad "RestorePermission network";; esac
    shown="$(flatpak override --system --show "$papp" | tr '\n' ' ')"
    if [ "$(perms_devices)" = '!all dri input' ]; then
        case "$shown" in *network*) bad "the restore left a network entry: $shown";; *) ok "the override holds only the device withdrawal";; esac
    else
        bad "the restore lost the device withdrawal: $shown"
    fi

    echo "--- (c) reset"
    case "$(perms_call ResetPermissions s "$papp")" in 's "ok"') ok "ResetPermissions";; *) bad "ResetPermissions";; esac
    [ -z "$(flatpak override --system --show "$papp")" ] && ok "no override left" || bad "an override is left: $(flatpak override --system --show "$papp" | tr '\n' ' ')"
    got="$(perms_call GetWithdrawnCounts)"
    case "$got" in 'sa{su} "ok" '*) [ -z "$(echo "$got" | perms_count_of)" ] && ok "GetWithdrawnCounts no longer lists the test app after the reset" || bad "GetWithdrawnCounts still lists the test app after the reset: $got";; *) bad "GetWithdrawnCounts after the reset: $got";; esac
    now="$(perms_probe)"; echo "sandbox: $now"
    case "$now" in *"net=0 "*) bad "(c) the network did not come back: '$now'";; *) ok "(c) the network is back";; esac
    if [ "$host_usb" = yes ]; then
        case "$now" in *"usb=yes"*) ok "(c) /dev/bus/usb is back";; *) bad "(c) /dev/bus/usb did not come back: '$now'";; esac
    fi

    echo "--- (d) a caller that is not an admin"
    active_role
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" WithdrawPermission ss "$papp" network 2>&1)"
    echo "as ruya-shell (active '${active:-none}', role '${role:-none}'): $out"
    if [ "$role" = admin ]; then
        case "$out" in 's "ok"') ok "(d) the shell may withdraw while the admin $active is signed in (not testable as a refusal now)";; *) bad "(d) the shell with an admin signed in: $out";; esac
        echo "UNVERIFIED: (d) the refusal needs no admin signed in; sign out and run perms again"
        perms_call ResetPermissions s "$papp" >/dev/null
    else
        case "$out" in 's "forbidden"') ok "(d) a caller that is not an admin is refused";; *) bad "(d) a caller that is not an admin: $out";; esac
    fi
    as_shell busctl --system call "$svc" "$path" "$ifc" GetPermissions s "$papp" | grep -q '^sasasasas "ok"' && ok "GetPermissions is open to the shell" || bad "GetPermissions as ruya-shell"
    [ -z "$(flatpak override --system --show "$papp")" ] && ok "the refused call wrote nothing" || bad "an override appeared: $(flatpak override --system --show "$papp" | tr '\n' ' ')"

    echo "--- an uninstall drops the override"
    perms_call WithdrawPermission ss "$papp" network >/dev/null
    [ -e "/var/lib/flatpak/overrides/$papp" ] && ok "the override file is there" || bad "no override file after a withdrawal"
    out="$(perms_call Uninstall sb "$papp" false)"
    case "$out" in 'ss "ok"'*) ok "Uninstall queued";; *) bad "Uninstall: $out";; esac
    pjob="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    n=0
    while perms_call ListInstalled | grep -q "$papp" && [ "$n" -lt 120 ]; do sleep 1; n=$((n + 1)); done
    perms_call ListInstalled | grep -q "$papp" && bad "the Store still lists $papp after its remove: $(job_said "$pjob")"
    [ -e "/var/lib/flatpak/overrides/$papp" ] && bad "the override outlived the app" || ok "the uninstall dropped the override"
    perms_clean
    ;;
check)
    echo "--- unit"
    systemctl is-active ruya-store && ok "ruya-store is active" || bad "ruya-store not active"
    systemctl status ruya-store --no-pager | head -8
    busctl --system status "$svc" | grep -E '^(UID|Comm)='

    # RUY-679: another check (vm-session-check) may have left its apps and the same test runtime
    # installed, maybe without their remote; the install of $app would resolve to that orphan.
    left="$(flatpak list --system --columns=application | grep -E "^${fixture_ns//./[.]}[.](Test|TestRuntime\$)" | grep -vx "$app" | tr '\n' ' ')"
    if [ -n "$left" ]; then
        echo "removing leftovers of other checks: $left"
        # shellcheck disable=SC2086
        flatpak uninstall --system -y --noninteractive --force-remove $left && ok "leftovers removed" || bad "could not remove the leftovers: $left"
    fi
    echo "--- build a signed test repository"
    build_repo && ok "repository built" || { bad "cannot build the test repository"; exit 1; }

    echo "--- remotes of the image"
    flatpak remotes --system --columns=name,options
    flatpak remotes --system --columns=name | grep -qx fedora && bad "the fedora remote is still there" || ok "no fedora remote"
    flatpak remotes --system --columns=name,options | grep '^flathub' | grep -q 'no-gpg-verify' && bad "flathub is unsigned" || { flatpak remotes --system --columns=name | grep -qx flathub && ok "flathub is present and signed" || bad "flathub is missing"; }

    echo "--- AddRemote"
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" AddRemote ss x "file://$work/test.flatpakrepo")"
    echo "as ruya-shell: $out"
    active_role
    echo "active profile: '$active', role: '$role'"
    case "$out" in
        's "forbidden"') [ -z "$active" ] || [ "$role" != admin ] && ok "AddRemote by the shell is forbidden (active '${active:-none}', role '${role:-none}')" || bad "AddRemote by the shell was forbidden although the admin $active is signed in: $out";;
        's "ok"') if [ "$role" = admin ]; then ok "AddRemote by the shell is allowed: the active profile $active is an admin"
                  else bad "AddRemote by the shell was accepted (active '${active:-none}', role '${role:-none}')"; fi
                  flatpak remote-delete --system --force x >/dev/null 2>&1;;
        *) bad "AddRemote by ruya-shell: $out";;
    esac
    out="$(busctl --system call "$svc" "$path" "$ifc" AddRemote ss "$remote" "file://$work/test.flatpakrepo")"
    echo "as root: $out"
    case "$out" in 's "ok"') ok "AddRemote of a signed repository by root";; *) bad "AddRemote by root: $out";; esac
    out="$(busctl --system call "$svc" "$path" "$ifc" AddRemote ss unsigned "file://$work/unsigned.flatpakrepo")"
    echo "unsigned: $out"
    case "$out" in 's "invalid"') ok "an unsigned remote is refused";; *) bad "unsigned remote: $out";; esac
    flatpak remotes --system --columns=name,options
    busctl --system call "$svc" "$path" "$ifc" ListRemotes

    # RUY-156: the console names its API level (os-release; /etc/os-release is a symlink to /usr/lib).
    for f in /usr/lib/os-release /etc/os-release; do
        grep -Eq '^RUYA_API_LEVEL=[0-9]+$' "$f" && ok "$f has RUYA_API_LEVEL" || bad "$f has no RUYA_API_LEVEL"
    done

    echo "--- catalogue"
    # AddRemote answers at once; the catalogue is read again in the background (it asks every remote).
    n=0
    until as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "TestApp" 0 | grep -q "$app" || [ "$n" -ge 90 ]; do sleep 1; n=$((n + 1)); done
    echo "the new source's apps were in the catalogue after about $n s"
    # remote-ls lists the app first; its AppStream record (name, min API level) lands with the
    # background refresh of the catalogue a little later.
    n=0
    until busctl --system call "$svc" "$path" "$ifc" GetApp s "$app" | grep -q '"name" s "Test App"' || [ "$n" -ge 90 ]; do sleep 1; n=$((n + 1)); done
    echo "the test app's AppStream record was read after about $n s"
    list="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 0)"
    echo "$list" | head -c 1500; echo
    echo "$list" | grep -q "$app" && ok "Search lists the test app" || bad "test app not in the catalogue"
    echo "$list" | grep -q '"installed" b false' && ok "not installed yet" || bad "installed flag"
    q="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "no-such-app-zzz" 0)"
    echo "$q" | grep -q "$app" && bad "a query that matches nothing found the app" || ok "Search filters"
    all_n="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 0 | grep -o '"id"' | wc -l)"
    pad_n="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 1 controller s gamepad | grep -o '"id"' | wc -l)"
    echo "apps without a filter: $all_n, with controller=gamepad: $pad_n"
    [ "$pad_n" -lt "$all_n" ] && ok "Search with controller=gamepad returns fewer apps" || bad "controller=gamepad did not filter ($pad_n of $all_n)"
    lim_n="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 1 limit u 1 | grep -o '"id"' | wc -l)"
    [ "$lim_n" = 1 ] && ok "Search with limit=1 returns one app" || bad "limit=1 returned $lim_n"
    got="$(busctl --system call "$svc" "$path" "$ifc" GetApp s "$app")"
    echo "$got" | head -c 800; echo
    # T-156: the record carries new_permissions, empty for an app with no update.
    echo "$got" | grep -q '"new_permissions" as 0' && ok "GetApp reports an empty new_permissions" || bad "GetApp new_permissions: $got"
    # RUY-523: the game page data. The test app's metainfo has a release, a screenshot, a licence
    # and a category; the download size comes from remote-ls.
    echo "$got" | grep -q '"version" s "1.2.3"' && ok "GetApp reports the newest release as version" || bad "GetApp version: $got"
    echo "$got" | grep -Eq '"download_size" t [1-9][0-9]*' && ok "GetApp reports a download_size above 0" || bad "GetApp download_size: $got"
    echo "$got" | grep -q '"license" s "MIT"' && ok "GetApp reports the licence" || bad "GetApp license: $got"
    echo "$got" | grep -q '"release_notes" s "Check release."' && ok "GetApp reports the release notes" || bad "GetApp release_notes: $got"
    echo "$got" | grep -q '"screenshots" aa{sv} [1-9]' && ok "GetApp reports at least one screenshot" || bad "GetApp screenshots: $got"
    echo "$got" | grep -q 'ruya-store-test.png' && ok "the screenshot carries its image URL" || bad "GetApp screenshot url: $got"
    lists="$(as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 0 | grep -Ec '"screenshots"|"release_notes"')"
    [ "$lists" = 0 ] && ok "Search records carry no screenshots or release_notes" || bad "Search carries $lists GetApp-only keys"
    # RUY-156: the future app asks for API level 99 (x-ruya-min-api-level), far above the console's;
    # the test app asks for none (RUY-634: Install refuses an app that does not fit).
    echo "$got" | grep -q '"compatible" b true' && ok "GetApp reports compatible=true for the test app" || bad "GetApp compatible: $got"
    echo "$got" | grep -q '"min_api_level" u 0' && ok "GetApp reports min_api_level 0 for the test app" || bad "GetApp min_api_level: $got"
    fgot="$(busctl --system call "$svc" "$path" "$ifc" GetApp s "$fut")"
    echo "$fgot" | grep -q '"compatible" b false' && ok "GetApp reports compatible=false for a minimum of 99" || bad "GetApp compatible of $fut: $fgot"
    echo "$fgot" | grep -q '"min_api_level" u 99' && ok "GetApp reports min_api_level 99" || bad "GetApp min_api_level of $fut: $fgot"
    # Only the future app's own record: the list holds every app of the remotes (Flathub has thousands).
    # (the dicts are sorted by key, so "compatible" precedes "id": read the JSON, pick the record by its id)
    rec="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" Search sa{sv} "" 0 | python3 -c '
import json, sys
for r in json.load(sys.stdin)["data"][0]:
    if r.get("id", {}).get("data") == sys.argv[1]:
        print("compatible=%s" % str(r.get("compatible", {}).get("data")).lower())
' "$fut")"
    [ "$rec" = "compatible=false" ] && ok "Search carries compatible=false for $fut" || bad "Search compatible of $fut: '$rec'"
    # RUY-634: the service, not the shell's button, refuses it; no job appears.
    case "$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$fut" "" "" 0)" in 'ss "incompatible" ""'*) ok "Install of $fut: incompatible";; *) bad "Install of $fut was not refused as incompatible";; esac
    as_shell busctl --system call "$svc" "$path" "$ifc" ListJobs | grep -q "$fut" && bad "the refused Install left a job" || ok "no job for the refused Install"
    case "$(busctl --system call "$svc" "$path" "$ifc" GetApp s org.nope.Missing)" in 'sa{sv} "unknown-app"'*) ok "GetApp of an unknown id";; *) bad "GetApp unknown";; esac

    echo "--- Install"
    busctl --system --json=short monitor "$svc" > "$work/signals.log" 2>&1 &
    mon=$!
    # The shell's own Store singleton (D-Bus backend) watches the same service meanwhile.
    cp /root/vm-store-probe.qml "$work/probe.qml" && chmod 755 "$work" && chmod 644 "$work/probe.qml"
    pkill -f "probe2?[.]qml" 2>/dev/null   # a probe left over from an earlier run
    : > "$work/probe.log"; chmod 666 "$work/probe.log"
    as_shell env XDG_RUNTIME_DIR="/run/user/$uid" QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 \
        timeout 170 ruya-shell --load "$work/probe.qml" > "$work/probe.log" 2>&1 &
    # Install only once the shell has read the catalogue (a slow VM: it can take many seconds).
    n=0
    until grep -a -q "available=true" "$work/probe.log" || [ "$n" -ge 90 ]; do sleep 1; n=$((n + 1)); done
    echo "the shell's Store was available after about $n s"
    # The start-up read and the AppStream refresh each send CatalogChanged; let them finish so that
    # the Install is the only thing that can send signals from here on.
    prev=-1; n=0
    while [ "$n" -lt 24 ]; do
        cur="$(grep -c '"member":"CatalogChanged"' "$work/signals.log")"
        [ "$cur" = "$prev" ] && break
        prev="$cur"; sleep 5; n=$((n + 1))
    done
    sig_before="$(wc -l < "$work/signals.log")"
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)"
    echo "$out"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job" ] && ok "Install queued $job" || bad "Install: $out"
    out2="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)"
    echo "second Install while the first runs: $out2"
    case "$out2" in 'ss "busy"'*|'ss "already-installed"'*) ok "a second Install is busy or already-installed";; *) bad "second Install: $out2";; esac
    fin="$(wait_job "$job" 180)" && ok "JobFinished arrived" || bad "no JobFinished within 180 s"
    echo "$fin" | head -c 400; echo
    echo "$fin" | grep -q '"ok"' && ok "JobFinished is ok" || bad "JobFinished is not ok"
    # The record v2 (RUY-28); the bytes and the rate of a slow download are `downloads`' to check.
    job_records "$job" "$work/signals.log" | head -8
    job_records "$job" "$work/signals.log" | grep -q '^queued ' && ok "JobChanged: queued" || bad "no queued JobChanged"
    job_records "$job" "$work/signals.log" | grep -q '^running ' && ok "JobChanged: running" || bad "no running JobChanged"
    job_records "$job" "$work/signals.log" | tail -1 | grep -q '^finished 100 .* ok ' && ok "the last JobChanged is finished, 100, ok" || bad "the last JobChanged: $(job_records "$job" "$work/signals.log" | tail -1)"
    job_records "$job" "$work/signals.log" | never_decreasing 2 && ok "percent never decreased" || bad "percent went down"
    grep -q '"member":"InstalledChanged"' "$work/signals.log" && ok "InstalledChanged sent" || bad "no InstalledChanged"
    if tail -n +"$((sig_before + 1))" "$work/signals.log" | grep -q '"member":"CatalogChanged"'; then
        bad "the Install sent CatalogChanged"
    else
        ok "the Install sent InstalledChanged but not CatalogChanged"
    fi
    # InstalledChanged comes before JobFinished
    first_ic="$(grep -n '"member":"InstalledChanged"' "$work/signals.log" | head -1 | cut -d: -f1)"
    first_jf="$(grep -n '"member":"JobFinished"' "$work/signals.log" | head -1 | cut -d: -f1)"
    [ -n "$first_ic" ] && [ -n "$first_jf" ] && [ "$first_ic" -lt "$first_jf" ] && ok "InstalledChanged before JobFinished" || bad "signal order ($first_ic, $first_jf)"
    inst="$(as_shell busctl --system call "$svc" "$path" "$ifc" ListInstalled)"
    echo "$inst" | grep -q "$app" && ok "ListInstalled shows the app" || bad "ListInstalled misses the app"
    flatpak list --system --app --columns=application,origin | grep "$app" && ok "flatpak agrees" || bad "flatpak does not list it"
    case "$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)" in 'ss "already-installed"'*) ok "Install again: already-installed";; *) bad "Install again";; esac
    case "$(as_shell busctl --system call "$svc" "$path" "$ifc" Update sssas "$app" "" "" 0)" in 'ss "no-update"'*) ok "Update: no-update";; *) bad "Update status";; esac

    # With Flathub's catalogue (thousands of apps) the shell needs a while to read it again after
    # every InstalledChanged: wait until it shows the app before it is uninstalled.
    n=0
    until grep -a -q "installed=1" "$work/probe.log" || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    echo "the shell showed the app installed after about $n s"

    echo "--- Uninstall with data"
    # A profile's home (ruya-p*) lives in /var/home; make one for a user without privileges, with a
    # symlink inside the app's data that points at a file the service must not delete.
    home=/var/home/ruya-storetest
    mkdir -p "$home" && chown nobody:nobody "$home"
    echo victim > "$work/victim"
    runuser -u nobody -- sh -c "mkdir -p $home/.var/app/$app/data && touch $home/.var/app/$app/data/save.dat && ln -s $work/victim $home/.var/app/$app/data/link"
    other="$home/.var/app/${fixture_ns}.OtherApp"
    runuser -u nobody -- mkdir -p "$other"
    # RUY-1316: the test app is on branch `stable`, as most apps are; libflatpak's lookup without a branch means
    # `master`, so this remove failed on image 0.0.110.
    branch="$(flatpak list --system --app --columns=application,branch | awk -v a="$app" '$1 == a {print $2}')"
    [ "$branch" = stable ] && ok "the app to remove is on branch stable" || bad "the app to remove is on branch '$branch', not stable"
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" Uninstall sb "$app" true)"
    echo "$out"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job" ] && ok "Uninstall queued $job" || bad "Uninstall: $out"
    fin="$(wait_job "$job" 120)" && echo "$fin" | grep -q '"ok"' && ok "uninstall of the stable ref JobFinished ok" \
        || bad "uninstall did not finish ok: $(job_said "$job")"
    as_shell busctl --system call "$svc" "$path" "$ifc" ListInstalled | grep -q "$app" && bad "still listed" || ok "ListInstalled is empty again"
    flatpak list --system --app | grep -q "$app" && bad "flatpak still has it" || ok "flatpak removed it"
    [ -e "$home/.var/app/$app" ] && bad "app data still there" || ok "the profile's app data was deleted"
    [ -e "$work/victim" ] && ok "a symlink in the data did not take its target along" || bad "the symlink target was deleted"
    [ -d "$other" ] && ok "another app's data is untouched" || bad "another app's data was deleted"
    rm -rf "$home"
    case "$(as_shell busctl --system call "$svc" "$path" "$ifc" Uninstall sb "$app" false)" in 'ss "not-installed"'*) ok "Uninstall again: not-installed";; *) bad "Uninstall status";; esac

    echo "--- a reserved runtime (RUY-1668, ADR-048 A15 amendment (l).6)"
    grep -qx "prefix org.fedoraproject.Platform.GL." /usr/share/ruyaos/flatpak/reserved-refs \
        && ok "the image reserves the prefix org.fedoraproject.Platform.GL." || bad "/usr/share/ruyaos/flatpak/reserved-refs has no 'prefix org.fedoraproject.Platform.GL.' line"
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$rapp" "" "" 0)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    if [ -z "$job" ]; then
        bad "Install of $rapp was not queued: $out"
    else
        fin="$(wait_job "$job" 120)" || fin=""
        said="$(job_said "$job")"
        echo "$fin" | grep -q '"failed"' && ok "the install of $rapp failed: $said" || bad "the install of $rapp did not fail: ${fin:-no JobFinished in 120 s}, $said"
        case "$said" in *"runtime/$rrt/"*"reserved for the image's own installation"*) ok "the failure names the reserved runtime runtime/$rrt" ;;
        *) bad "the failure does not name runtime/$rrt as reserved: $said" ;; esac
        flatpak info --system "$rapp" >/dev/null 2>&1 && bad "$rapp was deployed" || ok "$rapp was not deployed"
        flatpak info --system "$rrt" >/dev/null 2>&1 && bad "the reserved runtime $rrt was deployed" || ok "the reserved runtime $rrt was not deployed"
    fi

    echo "--- bad input and other users"
    case "$(as_shell busctl --system call -- "$svc" "$path" "$ifc" Install sssas "--user" "" "" 0)" in 'ss "invalid"'*) ok "an option as id is invalid";; *) bad "option id";; esac
    case "$(as_shell busctl --system call -- "$svc" "$path" "$ifc" Rollback ss "$app" "--x")" in 'ss "invalid"'*) ok "a bad commit is invalid";; *) bad "bad commit";; esac
    if out="$(runuser -u nobody -- busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "" 0 2>&1)"; then
        bad "nobody could call Search: $out"
    else
        echo "$out"; ok "call from nobody refused"
    fi
    kill "$mon" 2>/dev/null

    echo "--- the shell's Store singleton (DBusStoreBackend), probe output"
    sleep 6
    grep -a "store-probe" "$work/probe.log" | sed 's/ apps=.*//' | uniq | head -12
    grep -a -q "store-probe: mock=false available=true" "$work/probe.log" && ok "the shell uses the D-Bus backend and the service answered" || bad "the shell never reported available=true"
    grep -a -q "catalogue=[0-9]* installed=0 .*" "$work/probe.log" && grep -a "catalogue=" "$work/probe.log" | head -1 | grep -q "$app" && ok "the shell saw the catalogue with the test app" || bad "the shell did not see the catalogue"
    grep -a -q "installed=1" "$work/probe.log" && ok "the shell saw the app installed (InstalledChanged -> ListInstalled)" || bad "the shell never saw the installed app"
    grep -a "installed=1" "$work/probe.log" | head -1 | grep -q "$app(installed)" && ok "and its catalogue flag changed" || bad "catalogue flag did not change"
    grep -a "installed=" "$work/probe.log" | tail -1 | grep -q "installed=0" && ok "the shell saw it uninstalled again" || bad "the shell still shows it installed"
    echo "--- the service restarts during an install (T-171): the shell ends the job as failed"
    # RUY-708, RUY-28: hold the install deterministically. The local install ends in about a second,
    # faster than a restart can be planned, so the test remote is served over HTTP at 1 MB/s for this
    # install (the transaction runs in libflatpak inside the service: no command to hold). The 50 MB
    # payload then takes about a minute; the restart below lands mid-install. The marker appears
    # once an object is asked for.
    hold="$work/hold"
    rm -rf "$hold"; mkdir -p "$hold"
    hold_server="$(serve_throttled "$work" "$dport" 1000000 "$hold/served")"         || { bad "cannot serve the held remote on port $dport"; exit 1; }
    flatpak remote-modify --system --url="http://127.0.0.1:$dport/repo" "$remote"
    # The restart that cuts the install short; a FAIL or Ctrl-C must not leave the remote on the slow URL.
    unhold() {
        [ -n "${hold_server:-}" ] || return 0
        systemctl restart ruya-store
        kill "$hold_server" 2>/dev/null; hold_server=""
        flatpak remote-modify --system --url="file://$work/repo" "$remote"
    }
    trap unhold EXIT
    n=0
    until as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "TestApp" 0 | grep -q "$app" || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    # A fresh probe: the first one has used up its timeout by now.
    pkill -f "probe[.]qml" 2>/dev/null
    : > "$work/probe2.log"; chmod 666 "$work/probe2.log"
    # The probe's own Store must start the install: the shell's D-Bus backend only tracks jobs it
    # started (an Install by busctl would leave its job list empty and the test vacuous).
    sed -e "s/property string installApp: \"\"/property string installApp: \"$app\"/" \
        -e "s/property string futureApp: \"\"/property string futureApp: \"$fut\"/" "$work/probe.qml" > "$work/probe2.qml"
    chmod 644 "$work/probe2.qml"
    grep -q "installApp: \"$app\"" "$work/probe2.qml" || bad "could not set installApp in the probe copy"
    as_shell env XDG_RUNTIME_DIR="/run/user/$uid" QT_QPA_PLATFORM=offscreen QT_FORCE_STDERR_LOGGING=1 \
        timeout 240 ruya-shell --load "$work/probe2.qml" > "$work/probe2.log" 2>&1 &
    # Restart only once the job is in the shell's Store.jobs (from its own JobChanged): then a
    # cut-short install can end only through the service-lost path, not the Install error reply.
    n=0
    until grep -a -q "store-probe: jobsChanged {\"$app\"" "$work/probe2.log" || [ "$n" -ge 120 ]; do sleep 0.2; n=$((n + 1)); done
    grep -a -q "store-probe: install requested $app" "$work/probe2.log" && ok "the shell's Store requested the install" || bad "the probe never requested the install"
    # RUY-156: the shell's Store, over D-Bus, sees the future app (minimum level 99) as incompatible.
    grep -a -q "store-probe: compatible $fut false" "$work/probe2.log" && ok "the shell's Store reads compatible=false over D-Bus" || bad "the shell's Store did not read compatible=false"
    if grep -a -q "store-probe: jobsChanged {\"$app\"" "$work/probe2.log"; then
        ok "the job is in the shell's Store.jobs"
    else
        bad "the job never reached the shell's Store.jobs"; grep -a "store-probe" "$work/probe2.log" | tail -5
    fi
    # The slow install (the throttled remote above) is cut short by the restart; the remote goes back
    # to its file: URL after it.
    n=0
    until [ -e "$hold/served" ] || [ "$n" -ge 100 ]; do sleep 0.2; n=$((n + 1)); done
    [ -e "$hold/served" ] && ok "the install is fetching objects (the restart lands mid-install)" || bad "the install never asked the remote for an object"
    unhold
    n=0
    until grep -a -q "store-probe: jobFinished $app failed" "$work/probe2.log" || [ "$n" -ge 40 ]; do sleep 1; n=$((n + 1)); done
    grep -a -q "store-probe: jobFinished $app failed" "$work/probe2.log" && ok "the shell ended the cut-short install as failed" || bad "the shell never ended the job of the old service"
    grep -a -q "store-probe: jobFinished $app ok" "$work/probe2.log" && bad "the install finished ok before the restart; the test proved nothing" || ok "no ok for that install"
    sleep 4
    # T-191: the job table the shell reads once the service is back lists the same job as failed
    # (interrupted); the shell has said so already and must not say it twice.
    failed_n="$(grep -a -c "store-probe: jobFinished $app failed" "$work/probe2.log")"
    [ "$failed_n" = "1" ] && ok "the shell reported the cut-short install once; the job table did not repeat it" || bad "the shell reported the cut-short install $failed_n times"
    grep -a " jobs=" "$work/probe2.log" | tail -1 | grep -q 'jobs={}' && ok "the shell's job list is empty after the restart" || bad "the shell still shows a job of the old service"
    # Once at its start, once more when the restarted service took the name (ListJobs, T-188).
    [ "$(grep -a -c 'store-probe: jobsReconciled' "$work/probe2.log")" -ge 2 ] && ok "the shell read the restarted service's job table" || bad "the shell never applied the job table after the restart"
    grep -a 'store-probe: jobsReconciled' "$work/probe2.log" | tail -1 | grep -q 'jobs={}' && ok "and shows no running job from it" || bad "the shell shows a running job after the restart"
    echo "--- ListJobs after the restart (T-188): the cut-short install is settled, nothing runs"
    # --json=short, and python3 picks fields by name: the order of the keys inside a record is
    # not part of the contract (the service's dictionaries have no order).
    jl="$(as_shell busctl --system --json=short call "$svc" "$path" "$ifc" ListJobs)"
    echo "$jl" | head -c 1500; echo
    # Prints "key=value" lines: counts of queued/running and finished records, then the fields of
    # the last record whose app is $1 (the list is oldest first, so that is the install just cut
    # short). A record without that app prints found=0.
    summarize_jobs() { # app; reads the JSON of ListJobs on stdin
        python3 -c '
import json, sys
app = sys.argv[1]
jobs = [{k: v["data"] for k, v in rec.items()} for rec in json.load(sys.stdin)["data"][0]]
print("active=%d" % sum(1 for j in jobs if j.get("state") in ("queued", "running")))
print("finished=%d" % sum(1 for j in jobs if j.get("state") == "finished"))
mine = [j for j in jobs if j.get("app") == app]
if not mine:
    print("found=0")
else:
    j = mine[-1]
    print("found=1")
    for key in ("id", "kind", "state", "status", "reason"):
        print("%s=%s" % (key, j.get(key, "")))
    print("number=%s" % j.get("id", "").replace("job-", ""))
' "$1"
    }
    summary="$(echo "$jl" | summarize_jobs "$app")" || summary=""
    echo "$summary"
    jfield() { echo "$summary" | sed -n "s/^$1=//p" | head -1; }
    [ "$(jfield active)" = "0" ] && ok "ListJobs lists no running or queued job" || bad "ListJobs shows a job of the old service as running or queued (active=$(jfield active))"
    [ "$(jfield found)" = "1" ] && ok "ListJobs lists the cut-short install" || bad "ListJobs has no job for $app"
    [ "$(jfield kind)" = "install" ] && ok "its kind is install" || bad "its kind: $(jfield kind)"
    [ "$(jfield state)" = "finished" ] && ok "its state is finished" || bad "its state: $(jfield state)"
    if [ "$(jfield status)" = "failed" ] && [ "$(jfield reason)" = "interrupted" ]; then
        ok "ListJobs reports it as failed, interrupted"
    elif [ "$(jfield status)" = "ok" ] && [ -z "$(jfield reason)" ] && flatpak list --system --app | grep -q "$app"; then
        ok "Flatpak had finished the install: ListJobs reports ok and the app is installed"
    else
        bad "the settled job is neither failed/interrupted nor ok with the app installed: status=$(jfield status) reason=$(jfield reason)"
    fi
    old_job_num="$(jfield number)"
    case "$old_job_num" in
        ''|*[!0-9]*) bad "no job number in the job id '$(jfield id)'"; old_job_num="" ;;
        *) ok "the job is named job-$old_job_num" ;;
    esac
    [ -s /var/lib/ruya-store/jobs ] && ok "the job table is kept in the state directory" || bad "/var/lib/ruya-store/jobs is missing or empty"
    ls -l /var/lib/ruya-store/jobs 2>/dev/null
    private_files /var/lib/ruya-store/jobs
    [ "$(jfield finished)" -ge 1 ] 2>/dev/null && ok "ListJobs lists finished jobs" || bad "no finished job listed"
    pkill -f "probe2[.]qml" 2>/dev/null
    flatpak uninstall --system -y "$app" >/dev/null 2>&1 || true   # an install cut short may have left it
    grep -a -i "warn\|Store1.*failed" "$work/probe2.log" | grep -v "store-probe" | head -5
    echo "--- removed outside the Store (T-182): Install is accepted again"
    # The service was restarted above: wait until it has read the catalogue again.
    n=0
    until as_shell busctl --system call "$svc" "$path" "$ifc" Search sa{sv} "TestApp" 0 | grep -q "$app" || [ "$n" -ge 120 ]; do sleep 1; n=$((n + 1)); done
    # Read only the signals from here on.
    : > "$work/signals.log"
    busctl --system --json=short monitor "$svc" >> "$work/signals.log" 2>&1 &
    mon=$!
    sleep 2
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job" ] && ok "Install queued $job" || bad "Install before the outside removal: $out"
    new_job_num="${job#job-}"
    case "$new_job_num" in ''|*[!0-9]*) new_job_num=0 ;; esac
    [ -n "${old_job_num:-}" ] && [ "$new_job_num" -gt "$old_job_num" ] && ok "job names continue after the restart ($job follows job-$old_job_num)" || bad "job name $job after job-${old_job_num:-?}: names must not be reused"
    fin="$(wait_job "$job" 180)" && echo "$fin" | grep -q '"ok"' && ok "the install finished ok" || bad "the install did not finish ok"
    case "$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)" in 'ss "already-installed"'*) ok "Install of the installed app: already-installed";; *) bad "Install of the installed app";; esac
    # InstalledChanged signals the monitor has seen from line $1 of the log on. The monitor's
    # --json=short lines are parsed, not matched: the order of the keys is not part of the output.
    count_installed_changed() {
        python3 -c '
import json, sys
n = 0
for i, line in enumerate(open(sys.argv[1], encoding="utf-8", errors="replace")):
    if i < int(sys.argv[2]):
        continue
    try:
        msg = json.loads(line)
    except ValueError:
        continue
    if isinstance(msg, dict) and msg.get("member") == "InstalledChanged":
        n += 1
print(n)
' "$work/signals.log" "$1"
    }
    sleep 2   # the Install above has settled: its signals are in the log
    mark="$(wc -l < "$work/signals.log")"
    flatpak uninstall --system -y "$app" >/dev/null 2>&1 && ok "flatpak uninstall by hand" || bad "flatpak uninstall by hand failed"
    as_shell busctl --system call "$svc" "$path" "$ifc" ListInstalled | grep -q "$app" && bad "ListInstalled still lists the app removed by hand" || ok "ListInstalled follows Flatpak"
    # T-192: the correction announces itself, so a client does not show the removed app as
    # installed until its next read - and does so once.
    sleep 2
    seen="$(count_installed_changed "$mark")"
    [ "$seen" = 1 ] && ok "the correction after the outside removal sent InstalledChanged once" || bad "InstalledChanged seen $seen times after the outside removal (want 1)"
    as_shell busctl --system call "$svc" "$path" "$ifc" ListInstalled >/dev/null
    sleep 2
    seen="$(count_installed_changed "$mark")"
    [ "$seen" = 1 ] && ok "a second ListInstalled found nothing to correct and sent nothing" || bad "InstalledChanged seen $seen times after a second ListInstalled (want 1)"
    out="$(as_shell busctl --system call "$svc" "$path" "$ifc" Install sssas "$app" "" "" 0)"
    echo "Install after the outside removal: $out"
    job="$(echo "$out" | sed -n 's/^ss "ok" "\(.*\)"$/\1/p')"
    [ -n "$job" ] && ok "Install is accepted after flatpak uninstall (no restart)" || bad "Install after the outside removal: $out"
    fin="$(wait_job "$job" 180)" && echo "$fin" | grep -q '"ok"' && ok "the second install finished ok" || bad "the second install did not finish ok"
    flatpak list --system --app | grep -q "$app" && ok "flatpak has the app again" || bad "flatpak does not have the app"
    kill "$mon" 2>/dev/null
    flatpak uninstall --system -y "$app" >/dev/null 2>&1 || true
    ;;
esac
[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "SOME CHECKS FAILED"
exit "$fail"
