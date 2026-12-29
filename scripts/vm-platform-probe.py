#!/usr/bin/env python3
"""The app side of vm-platform-check.sh (RUY-157): runs inside a Flatpak test app's sandbox (the image's
python3 through /run/host) or unsandboxed as a profile user, and talks to org.ruyaos.Platform1 with the
minimal client in vm_dbus.py (next to this script). Every line it writes is "<word> <details>":

  app LOG       Register; then what the instance holds, "held <status> <entry ids>" (Roms.ListRoms
                "held", a ROM its launch record gave it, RUY-1414; again after each Roms.HeldChanged,
                RUY-1455); then the calls an app must not reach (Manage, NotifyLifecycle, the shell-only
                services), each "refused <what> <error name>" or "REACHED <what> <reply>"; when roms.json is
                beside LOG, the ROM door's flow of vm-platform-check.sh roms (`roms` below, RUY-1307), and when
                covers.json is, its box art flows (`covers` below, RUY-2140), and when drive.json is, a game on a
                drive that goes and comes (`drive` below, RUY-2239), and when "players" is, who is playing (`players`
                below, RUY-2362) in the place of what follows; then
                "listening" and every message that arrives, "signal <interface>.<member> <value_ms>"; on
                Stopping it calls SaveDone ("savedone <status>"); when the check makes "askheld" beside LOG
                it removes it and lists what it holds again, "held ..." (its first call to a restarted
                Platform1, RUY-1640). When "match" is beside LOG, each of its lines is a match rule the app
                adds after Register ("match ok <rule>" or "match error <error name> <rule>"; RUY-1678: B hears
                what the bus lets it, and the check fences it). Runs until it is stopped, or 900 s.
  register      one Register, prints "register <status>" or "register error <error name>".
  manage SOCK WORD...  (RUY-1678) one connection to the system bus at SOCK ("-": this process's own), the
                calls of the manager door (org.ruyaos.Platform1.RomsManage) the words name, one every 0.6 s
                (the door's rate: a burst of 10, then 2 a second), each printed "manage <member> <status>"
                ("manage <member> error <error name>"; "manage connect <exception>" when SOCK takes no
                connection): `register` (Lifecycle.Register), a member without arguments by its name
                (ListSystems, ListJobs), `jobs` (ListJobs, "jobs <status> <records> <of its form>": a record of the
                form has the four counts of what an import did as u and a boolean mine, RUY-1960), `Delete=<id>` (also prints the request id after the status),
                `HasApp=<id>` ("manage HasApp <status> <has_app>") and `DefaultApp=<system>` ("manage DefaultApp
                <status> <chosen> <installed> <name>"), booleans as true or false (RUY-1817),
                `saves` and `saves-invalid` (every served member of the saves door, org.ruyaos.Platform1.SavesManage,
                with arguments of their form and with others, SAVES below; RUY-2208), `heard=<seconds>` (each signal of
                Platform1 that arrives, "signal <interface>.<member>", until a Lifecycle.Resume: "resume <value_ms>",
                or "resume none"; register first),
                `Move=<location>:<id>` (one entry, printed as Delete; RUY-2290),
                `response=<seconds>` (waits for ManageResponse of the last request: "response
                <request> <status>[ <job>]" or "response none"), `invalid` (every served member, INVALID below),
                `OpenArt=<id>[,<id>...]` (RUY-1834, a batch since ADR-048 A33: "art <ids> <answer>", the answer as
                `open_art` below writes it), `entries=<seconds>` (waits for the first EntriesChanged:
                "entries <added> <removed> <changed>", ids joined with |, "-" when empty, or "entries none").
  spawn SOCK FLAGS ARGV...  (RUY-1678) the Flatpak portal's Spawn over the session bus at SOCK: prints
                "spawn <pid>" or "spawn error <error name>".
  watch STOP RULE...  (RUY-1678) adds the match rules on this process's system bus, prints "watching", then
                each signal that arrives, "signal <interface>.<member> <first string argument>", until the
                file STOP exists (or 300 s); then one call to the bus (every signal routed to this connection
                before it has arrived by its reply) and the signals that came with it, then "end".
  helper SOCK UID  one request to the identity helper's socket (RUY-1129, ADR-022 decision 4) with this
                process's own pidfd, for UID: connects, holds the connection 2 s first (so the check can read
                the waiting helper's capabilities), then sends (a helper that refused the peer has already
                closed: the send fails and the queued refusal is read all the same), then prints "helper files pid <pid> info <code>",
                "helper refused <code>" or "helper error <exception>". The codes are the wire's
                (services/ruya-platform-identify/src/wire.rs).
"""

import hashlib
import importlib.util
import json
import os
import re
import socket
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vm_dbus import Bus, DBusError  # noqa: E402

# The fixture apps of vm-platform-check.sh live under a prefix that is not org.ruyaos.* (RUY-1642), the image's namespace.
FIXTURE_NS = "test.ruyaos.fixture"

DEST = "org.ruyaos.Platform1"
PATH = "/org/ruyaos/Platform1"
LIFECYCLE = "org.ruyaos.Platform1.Lifecycle"
MANAGE = "org.ruyaos.Platform1.Manage"
BUS = "org.freedesktop.DBus"
BUS_PATH = "/org/freedesktop/DBus"

# What a sandboxed app must not reach: (label, destination, path, interface, member, arguments).
FORBIDDEN = [
    ("Manage.ListCapabilities", DEST, PATH, MANAGE, "ListCapabilities", []),
    ("Manage.ListPermissions", DEST, PATH, MANAGE, "ListPermissions", ["p1"]),
    ("Manage.SetPermission", DEST, PATH, MANAGE, "SetPermission", ["p1", FIXTURE_NS + ".TestPlatformA", "lifecycle", True]),
    ("Manage.NotifyLifecycle", DEST, PATH, MANAGE, "NotifyLifecycle", ["p1", "x.scope", "resume", 0]),
    ("Profiles1.ListProfiles", "org.ruyaos.Profiles1", "/org/ruyaos/Profiles1", "org.ruyaos.Profiles1", "ListProfiles", []),
    ("Session1.ListRunning", "org.ruyaos.Session1", "/org/ruyaos/Session1", "org.ruyaos.Session1", "ListRunning", []),
    ("Input1.ListPads", "org.ruyaos.Input1", "/org/ruyaos/Input1", "org.ruyaos.Input1", "ListPads", []),
]


def register(bus):
    try:
        return bus.call(DEST, PATH, LIFECYCLE, "Register", [])
    except DBusError as e:
        return "error " + e.name


ROMS = "org.ruyaos.Platform1.Roms"
# A record's "id" key and its string value in a ListRoms reply (aa{sv}): the key, the variant's signature
# "s", the padding to 4, the length 32 and the entry id (RUY-1414).
ENTRY_ID = re.compile(rb"\x02\x00\x00\x00id\x00\x01s\x00\x00*\x20\x00\x00\x00([0-9a-f]{32})\x00")


def held(bus):
    """ListRoms("held", 0, 500): "<status> <entry ids, comma-separated>" (what a launch grant gave this
    instance, RUY-1414), or "error <error name>"."""
    try:
        status = bus.call(DEST, PATH, ROMS, "ListRoms", ["held", 0, 500])
    except DBusError as e:
        return "error " + e.name
    return "%s %s" % (status, ",".join(m.decode() for m in ENTRY_ID.findall(bus.body)))


def u64(body):
    return struct.unpack_from("<Q", body, 0)[0] if len(body) >= 8 else -1


def wait_file(path, seconds):
    """True once `path` exists (the check's signal), False after `seconds`."""
    end = time.monotonic() + seconds
    while not os.path.exists(path):
        if time.monotonic() >= end:
            return False
        time.sleep(0.1)
    return True


def read_all(fd):
    """The bytes behind `fd`, from its start (pread: its offset is left alone)."""
    out, off = b"", 0
    while True:
        chunk = os.pread(fd, 1 << 20, off)
        if not chunk:
            return out
        out, off = out + chunk, off + len(chunk)


def roms_probe():
    """vm-roms-probe.py (next to this script): its D-Bus connection that passes fds (`Conn`, the one such
    client of the VM checks) and its errno words (`err`)."""
    spec = importlib.util.spec_from_file_location(
        "vm_roms_probe", os.path.join(os.path.dirname(os.path.abspath(__file__)), "vm-roms-probe.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def open_rom(rp, conn, rom):
    """OpenRom(rom, 128): (status, [(member name, fd)]); the fds are the caller's to close."""
    try:
        (status, members), fds = conn.call(DEST, PATH, ROMS, "OpenRom", "su", (rom, 128))
    except rp.DBusError as e:
        return "error %s" % e.name, []
    return status, [(name, fds[i]) for name, i in members if i < len(fds)]


def members_line(members):
    """name=sha1 of each member, comma-separated, in OpenRom's order."""
    return ",".join("%s=%s" % (name, hashlib.sha1(read_all(fd)).hexdigest()) for name, fd in members)


def art_line(rp, reply, fds):
    """An art call's answer (OpenRomArt or the manager door's OpenArt, ADR-048 A33): "<status> <records> <fds>", then
    each record, "<id>:<token>:<its fd's access mode, an O_ word>:<sha1 of its bytes>", as vm-roms-check.sh seedart
    names a planted cover; every fd received is closed."""
    status, art = reply
    words = [status, str(len(art)), str(len(fds))]
    for entry, token, i in art:
        opened = "%s:%s" % (rp.access_of(fds[i]), hashlib.sha1(read_all(fds[i])).hexdigest()) if i < len(fds) else "no-such-fd"
        words.append("%s:%s:%s" % (entry, token, opened))
    close_all([(None, fd) for fd in fds])
    return " ".join(words)


def open_art(rp, conn, ids, iface=ROMS, member="OpenRomArt"):
    """One art call for the entry ids in `ids` (comma-separated), PACE after the call before it: its `art_line`."""
    time.sleep(PACE)
    try:
        reply, fds = conn.call(DEST, PATH, iface, member, "as", (ids.split(","),))
    except rp.DBusError as e:
        return "error %s" % e.name
    return art_line(rp, reply, fds)


def close_all(members):
    for _, fd in members:
        os.close(fd)


def roms(rp, conn, data, log):
    """vm-platform-check.sh roms (RUY-1307), on `conn` (a connection of vm-roms-probe.py's `rp`): what roms.json in
    the app's data folder names. A `hash` request the stored keys allow ("request <status>", "response <status>
    <ids, sorted>"), then "ready"; once the check made the file `go`: OpenRom of each `open` id ("open <id> <status>
    <count> <name=sha1,...>", and "rdwr <id> <errno>" for a reopen of its first member's /proc/self/fd/N for
    writing, "ok" when it opened), of the `ungranted` and the `missing` id ("ungranted <status>", "missing
    <status>"); one OpenRomArt (RUY-1798) for each `art` item, ids joined with commas ("art <ids> <answer>", see
    `open_art`), then "opened"; once the check made
    `withdrawn`: OpenRom of the first id again ("after <status>") and what the fds of its first OpenRom, kept
    open, read now ("heldfd <name=sha1,...>"), "done"."""
    args = json.load(open(os.path.join(data, "roms.json")))
    sha1s = [("system", ("s", args["system"])), ("sha1s", ("as", args["sha1s"]))]
    try:
        (status, request), _ = conn.call(DEST, PATH, ROMS, "RequestRomAccess", "sa{sv}", ("hash", sha1s))
    except rp.DBusError as e:
        status, request = "error %s" % e.name, ""
    log.write("request %s\n" % status)
    answer = None
    conn.sock.settimeout(30)
    try:
        while request and answer is None:
            m = conn.next()
            close_all([(None, fd) for fd in m["fds"]])
            if (m["type"] == 4 and m["f"].get(2) == ROMS and m["f"].get(3) == "RomAccessResponse"
                    and m["args"][0] == request):
                answer = m["args"]
    except OSError:
        pass  # no answer in 30 s
    conn.sock.settimeout(None)
    if answer is None:
        log.write("response none\n")
        return
    log.write("response %s %s\n" % (answer[1], ",".join(sorted(answer[2]))))
    log.write("ready\n")
    if not wait_file(os.path.join(data, "go"), 120):
        log.write("no go\n")
        return
    kept = []
    for rom in args["open"]:
        status, members = open_rom(rp, conn, rom)
        log.write("open %s %s %d %s\n" % (rom, status, len(members), members_line(members)))
        if members:
            path = "/proc/self/fd/%d" % members[0][1]
            log.write("rdwr %s %s\n" % (rom, rp.err(lambda: os.close(os.open(path, os.O_RDWR)))))
        if rom == args["open"][0]:
            kept = members
        else:
            close_all(members)
    for word in ("ungranted", "missing"):
        status, members = open_rom(rp, conn, args[word])
        log.write("%s %s\n" % (word, status))
        close_all(members)
    for ids in args.get("art", []):
        log.write("art %s %s\n" % (ids, open_art(rp, conn, ids)))
    log.write("opened\n")
    if not wait_file(os.path.join(data, "withdrawn"), 120):
        log.write("no withdrawn\n")
        return
    status, members = open_rom(rp, conn, args["open"][0])
    log.write("after %s\n" % status)
    close_all(members)
    log.write("heldfd %s\n" % members_line(kept))
    close_all(kept)
    log.write("done\n")


def covers(rp, conn, data, log):
    """vm-platform-check.sh roms, the covers (RUY-2140, ADR-048 A33), on `conn`: what covers.json in the app's data
    folder names. Without `stall`: one OpenRomArt of all `ids` ("covers <answer>"), then for each file `open-1` and
    `open-2` the check makes, OpenRom of `open` ("open-<n> <status> <count> <name=sha1,...>") and OpenRomArt of `ids`
    again ("covers-<n> <answer>"). With `stall`, a reader that stalls: for each file `stall-1` and `stall-2`, `stall`
    more OpenRomArt calls of all `ids` sent and no reply read ("stalled-<n> <calls sent so far> <errno, or ok>");
    once the check made `stall-end` it reads what it was sent, up to 5 s after the last message ("drained <replies>
    <fds> <how it ended: ok, or the exception>")."""
    args = json.load(open(os.path.join(data, "covers.json")))
    stall = args.get("stall", 0)
    if not stall:
        log.write("covers %s\n" % open_art(rp, conn, args["ids"]))
        for n in ("1", "2"):
            if not wait_file(os.path.join(data, "open-" + n), 300):
                log.write("no open-%s\n" % n)
                return
            status, members = open_rom(rp, conn, args["open"])
            log.write("open-%s %s %d %s\n" % (n, status, len(members), members_line(members)))
            close_all(members)
            log.write("covers-%s %s\n" % (n, open_art(rp, conn, args["ids"])))
        return
    log.write("stall ready\n")
    sent, how = 0, "ok"
    conn.sock.settimeout(5)
    for n in ("1", "2"):
        if not wait_file(os.path.join(data, "stall-" + n), 300):
            log.write("no stall-%s\n" % n)
            return
        for _ in range(stall if how == "ok" else 0):
            time.sleep(PACE)
            try:
                conn.send_call(DEST, PATH, ROMS, "OpenRomArt", "as", (args["ids"].split(","),))
                sent += 1
            except OSError as e:
                how = type(e).__name__
                break
        log.write("stalled-%s %d %s\n" % (n, sent, how))
    wait_file(os.path.join(data, "stall-end"), 300)
    replies = got = 0
    how = "ok"
    try:
        while replies < sent:
            m = conn.next()
            replies += m["type"] in (2, 3)
            got += len(m["fds"])
            close_all([(None, fd) for fd in m["fds"]])
    except (OSError, EOFError) as e:
        how = type(e).__name__
    log.write("drained %d %d %s\n" % (replies, got, how))


def drive(rp, conn, data, log):
    """vm-roms-check.sh drive-door (RUY-2239, ADR-048 A42.1), on `conn`: what drive.json in the app's data folder names.
    "drive ready", then for each file `step-1` to `step-3` the check makes: the first page of ListRoms of `system`
    ("listed-<n> <status>", and for the entry `open` in it " <available, true or false> <its record's keys, sorted>"),
    OpenRom of `missing` ("missing-<n> <status>") and of `open` ("step-<n> <status> <count> <name=sha1,...>")."""
    args = json.load(open(os.path.join(data, "drive.json")))
    log.write("drive ready\n")
    for n in "123":
        if not wait_file(os.path.join(data, "step-" + n), 300):
            log.write("no step-%s\n" % n)
            return
        try:
            (status, records), _ = conn.call(DEST, PATH, ROMS, "ListRoms", "suu", (args["system"], 0, 500))
        except rp.DBusError as e:
            status, records = "error %s" % e.name, []
        words = [status]
        for record in map(dict, records):
            if record["id"][1] == args["open"]:
                words += [str(record["available"][1]).lower(), ",".join(sorted(record))]
        log.write("listed-%s %s\n" % (n, " ".join(words)))
        status, members = open_rom(rp, conn, args["missing"])
        log.write("missing-%s %s\n" % (n, status))
        close_all(members)
        status, members = open_rom(rp, conn, args["open"])
        log.write("step-%s %s %d %s\n" % (n, status, len(members), members_line(members)))
        close_all(members)


PLAYERS = DEST + ".Players"
PLAYER_FORM = {"slot": "u", "away": "b", "color": "u", "name": "s", "shared": "b", "id": "s", "avatar": "s"}
OWNER_RULE = ("type='signal',sender='%s',interface='%s',member='NameOwnerChanged',arg0='%s'" % (BUS, BUS, DEST))


def players_line(rp, conn):
    """One GetPlayers: "players <status> <slot>#<rrggbb>[-away],..." ("-" for none); a record that is not exactly the
    contract's keys, or that says more than "Player <slot>", is "players BAD <record>"."""
    try:
        status, records = conn.call(DEST, PATH, PLAYERS, "GetPlayers")[0]
    except rp.DBusError as e:
        return "players error %s" % e.name
    words = []
    for record in records:
        value = {key: v[1] for key, v in record}
        if ({key: v[0] for key, v in record} != PLAYER_FORM or value["name"] != "Player %d" % value["slot"]
                or value["shared"] or value["id"] or value["avatar"]):
            return "players BAD %s" % json.dumps(record)
        words.append("%d#%06x%s" % (value["slot"], value["color"], "-away" if value["away"] else ""))
    return "players %s %s" % (status, ",".join(words) or "-")


def players(rp, conn, log):
    """RUY-2362: GetPlayers, then again after each PlayersChanged ("signal ..." first) and when the door's name has a
    new owner ("owner"), as the "Who is playing" chapter tells a game to. What an app must not reach first. Runs until it
    is stopped, or 900 s ("over": nothing more comes)."""
    for member in ("ListPlayers", "JoinPlayer"):
        sig, args = ("", ()) if member == "ListPlayers" else ("ss", ("usb-0000-0000", "p1"))
        try:
            conn.call("org.ruyaos.Input1", "/org/ruyaos/Input1", "org.ruyaos.Input1", member, sig, args)
            log.write("REACHED Input1.%s\n" % member)
        except rp.DBusError as e:
            log.write("refused Input1.%s %s\n" % (member, e.name))
    conn.call(BUS, BUS_PATH, BUS, "AddMatch", "s", (OWNER_RULE,))
    log.write("%s\n" % players_line(rp, conn))
    end = time.monotonic() + 900
    while time.monotonic() < end:
        conn.sock.settimeout(max(0.1, end - time.monotonic()))
        try:
            m = conn.next()
        except TimeoutError:
            break
        member = m["f"].get(3)
        if m["type"] != 4:
            continue
        if m["f"].get(2) == PLAYERS and member == "PlayersChanged":
            log.write("signal %s %s\n" % (member, json.dumps(m["args"])))
        elif member == "NameOwnerChanged" and m["args"][0] == DEST and m["args"][2]:
            log.write("owner\n")
        else:
            continue
        time.sleep(PACE)  # the door's rate: a burst of 10, then 2 a second
        conn.sock.settimeout(None)
        log.write("%s\n" % players_line(rp, conn))
    log.write("over\n")


def app(log_path):
    log = open(log_path, "a", buffering=1)
    data = os.path.dirname(log_path)
    bus = Bus()
    log.write("register %s\n" % register(bus))
    match = os.path.join(data, "match")
    if os.path.exists(match):
        for rule in open(match).read().splitlines():
            try:
                bus.call(BUS, BUS_PATH, BUS, "AddMatch", [rule])
                log.write("match ok %s\n" % rule)
            except DBusError as e:
                log.write("match error %s %s\n" % (e.name, rule))
    log.write("held %s\n" % held(bus))
    for label, dest, path, iface, member, args in FORBIDDEN:
        try:
            reply = bus.call(dest, path, iface, member, args)
            log.write("REACHED %s %s\n" % (label, reply))
        except DBusError as e:
            log.write("refused %s %s\n" % (label, e.name))
        except RuntimeError as e:
            log.write("refused %s %s\n" % (label, e))
    if os.path.exists(os.path.join(data, "roms.json")):
        rp = roms_probe()
        roms(rp, rp.Conn(), data, log)
    if os.path.exists(os.path.join(data, "covers.json")):
        rp = roms_probe()
        covers(rp, rp.Conn(), data, log)
    if os.path.exists(os.path.join(data, "drive.json")):
        rp = roms_probe()
        drive(rp, rp.Conn(), data, log)
    if os.path.exists(os.path.join(data, "players")):
        rp = roms_probe()
        players(rp, rp.Conn(), log)
        return
    log.write("listening\n")
    ask = os.path.join(data, "askheld")
    end = time.monotonic() + 900
    while time.monotonic() < end:
        msg = bus.next_message(1)
        if os.path.exists(ask):
            os.remove(ask)
            log.write("held %s\n" % held(bus))
        if msg is None:
            continue
        kind, fields, body = msg
        if kind != 4:  # only signals
            continue
        iface, member = fields.get(2, ""), fields.get(3, "")
        if iface.startswith("org.freedesktop.DBus"):
            continue  # the bus's own NameAcquired and the like
        log.write("signal %s.%s %d\n" % (iface, member, u64(body)))
        if iface == ROMS and member == "HeldChanged":
            # The launch record bound after the first call (RUY-1455): what the instance holds now.
            log.write("held %s\n" % held(bus))
        if iface == LIFECYCLE and member == "Stopping":
            try:
                log.write("savedone %s\n" % bus.call(DEST, PATH, LIFECYCLE, "SaveDone", []))
            except DBusError as e:
                log.write("savedone error %s\n" % e.name)


# The wire's codes (ruya-platform-identify wire.rs): a part's code, a refusal's code.
FILE_CODES = ["bytes", "missing", "denied", "not-owned", "not-regular", "too-large", "failed"]
REFUSALS = ["files", "bad-request", "not-the-door", "not-a-pidfd", "process-gone"]


def name_of(names, code):
    return names[code] if code < len(names) else "unknown-%d" % code


def helper(sock_path, uid):
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        s.connect(sock_path)
        time.sleep(2)
        try:
            socket.send_fds(s, [struct.pack("<BI", 1, uid)], [os.pidfd_open(os.getpid())])
        except (BrokenPipeError, ConnectionResetError):
            # The helper refuses a peer that is not ruya-platform without reading its request, and closes
            # (ruya-platform-identify serve.rs, ADR-047): after the 2 s above the send meets a closed peer.
            # The refusal was queued first and a SOCK_SEQPACKET socket keeps it: read it below.
            pass
        r = s.recv(1 << 17)
    except OSError as e:
        return "helper error %s" % type(e).__name__
    if len(r) < 2 or r[0] != 1:
        return "helper malformed %r" % r[:8]
    if r[1] != 0:
        return "helper refused %s" % name_of(REFUSALS, r[1])
    if len(r) < 7:
        return "helper malformed %r" % r[:8]
    return "helper files pid %d info %s" % (struct.unpack_from("<I", r, 2)[0], name_of(FILE_CODES, r[6]))


ROMS_MANAGE = "org.ruyaos.Platform1.RomsManage"
# Longer than every string cap of the manager door (texts 256 bytes, a job id 64).
TOO_LONG = "x" * 300
# Every served member of RomsManage (api/dbus/org.ruyaos.Platform1.xml without any planned one) with arguments that
# are not of their form, or none: (member, signature, arguments). test-vm-checks.sh holds the members and signatures
# to the XML; vm-platform-check.sh manage holds what each answers.
INVALID = [
    ("ListEntries", "a{sv}uu", ([("zzz", ("s", ""))], 0, 0)),
    ("ListSystems", "", ()),
    ("Candidates", "ss", (TOO_LONG, TOO_LONG)),
    ("FixMatch", "sa{sv}", (TOO_LONG, [])),
    ("SetSystem", "ass", ([], TOO_LONG)),
    ("Delete", "as", ([],)),
    ("Move", "a{sv}sa{sv}", ([], "x", [])),
    ("StartImport", "a{sv}", ([("zzz", ("s", ""))],)),
    ("ListLocations", "", ()),
    ("AddLocation", "a{sv}", ([("zzz", ("s", ""))],)),
    ("RemoveLocation", "sa{sv}", ("internal", [])),
    ("GetSettings", "", ()),
    ("SetSetting", "sv", (TOO_LONG, ("s", ""))),
    ("ListJobs", "", ()),
    ("CancelJob", "s", (TOO_LONG,)),
    ("ImportAvailable", "", ()),
    ("Play", "s", (TOO_LONG,)),
    ("HasApp", "s", (TOO_LONG,)),
    ("DefaultApp", "s", (TOO_LONG,)),
    ("ChooseDefaultApp", "s", (TOO_LONG,)),
    ("OpenArt", "as", ([TOO_LONG],)),
    ("DeleteArtwork", "", ()),
]
PACE = 0.6
SAVES_MANAGE = "org.ruyaos.Platform1.SavesManage"
NO_ID = "f" * 32   # of the form of a game's and a version's id, and nobody's
# Every served member of SavesManage, held to the XML by test-vm-checks.sh: (member, signature, arguments of their form,
# arguments that are not; the same when it takes none).
SAVES = [
    ("ListGames", "uu", (0, 40), (0, 4000)),
    ("ListSlots", "suu", (NO_ID, 0, 40), (TOO_LONG, 0, 4000)),
    ("ListVersions", "suu", (NO_ID, 0, 40), (TOO_LONG, 0, 4000)),
    ("ListDamaged", "suu", ("org.example.Nobody", 0, 40), (TOO_LONG, 0, 4000)),
    ("ListJobs", "", (), ()),
    ("Keep", "s", (NO_ID,), (TOO_LONG,)),
    ("SetKept", "sb", (NO_ID, True), (TOO_LONG, True)),
]


def manage_call(rp, conn, iface, member, sig, args):
    """One call, paced: its reply's values, or "error <error name>"."""
    time.sleep(PACE)
    try:
        return conn.call(DEST, PATH, iface, member, sig, args)[0]
    except rp.DBusError as e:
        return "error %s" % e.name


def manage_line(member, reply):
    return "manage %s %s" % (member, reply if isinstance(reply, str) else reply[0])


def app_values(reply):
    """HasApp's and DefaultApp's values behind the status: the booleans in their order, then the name (it may have spaces)."""
    flags = [str(v).lower() for v in reply[1:] if isinstance(v, bool)]
    return " " + " ".join(flags + [v for v in reply[1:] if isinstance(v, str)])


def jobs_line(reply):
    if isinstance(reply, str):
        return "jobs %s" % reply
    status, records = reply
    want = {"added": "u", "bytes_added": "t", "duplicates": "u", "not_games": "u", "problems": "u", "moved": "u", "bytes_moved": "t", "location": "s", "mine": "b"}
    formed = [r for r in records if want.items() <= {key: value[0] for key, value in r}.items()]
    return "jobs %s %d %d" % (status, len(records), len(formed))


def manage(sock, words):
    rp = roms_probe()
    try:
        conn = rp.Conn(None if sock == "-" else sock)
    except (OSError, RuntimeError, EOFError) as e:
        print("manage connect %s" % type(e).__name__, flush=True)
        return
    request = ""
    for word in words:
        if word == "register":
            print(manage_line("Register", manage_call(rp, conn, LIFECYCLE, "Register", "", ())), flush=True)
        elif word == "invalid":
            for member, sig, args in INVALID:
                print(manage_line(member, manage_call(rp, conn, ROMS_MANAGE, member, sig, args)), flush=True)
        elif word.startswith(("Delete=", "Play=", "Move=")):
            # A request of one entry: Delete takes its id in a list, Play the id alone, Move a filter with it.
            member, entry = word.split("=", 1)
            to, _, moved = entry.partition(":")
            sig, args = {"Delete": ("as", ([entry],)), "Play": ("s", (entry,)),
                         "Move": ("a{sv}sa{sv}", ([("ids", ("as", [moved]))], to, []))}[member]
            reply = manage_call(rp, conn, ROMS_MANAGE, member, sig, args)
            if isinstance(reply, str):
                print(manage_line(member, reply), flush=True)
            else:
                request = reply[1] if reply[0] == "ok" else ""
                print("manage %s %s%s" % (member, reply[0], " " + request if request else ""), flush=True)
        elif word.startswith(("HasApp=", "DefaultApp=")):
            member, arg = word.split("=", 1)
            reply = manage_call(rp, conn, ROMS_MANAGE, member, "s", (arg,))
            print(manage_line(member, reply) + ("" if isinstance(reply, str) else app_values(reply)), flush=True)
        elif word == "jobs":
            print(jobs_line(manage_call(rp, conn, ROMS_MANAGE, "ListJobs", "", ())), flush=True)
        elif word.startswith("OpenArt="):
            ids = word.split("=", 1)[1]
            print("art %s %s" % (ids, open_art(rp, conn, ids, ROMS_MANAGE, "OpenArt")), flush=True)
        elif word in ("saves", "saves-invalid"):
            for member, sig, good, other in SAVES:
                args = good if word == "saves" else other
                print(manage_line(member, manage_call(rp, conn, SAVES_MANAGE, member, sig, args)), flush=True)
        elif word.startswith("heard="):
            heard(conn, float(word[len("heard="):]))
        elif word.startswith("response="):
            print(response(conn, request, float(word[len("response="):])), flush=True)
        elif word.startswith("entries="):
            print(entries_changed(conn, float(word[len("entries="):])), flush=True)
        else:
            print(manage_line(word, manage_call(rp, conn, ROMS_MANAGE, word, "", ())), flush=True)


def response(conn, request, seconds):
    """ManageResponse of `request` on `conn`: "response <request> <status>[ <job>]", or "response none"."""
    end = time.monotonic() + seconds
    try:
        while request and time.monotonic() < end:
            conn.sock.settimeout(max(0.1, end - time.monotonic()))
            m = conn.next()
            if (m["type"] == 4 and m["f"].get(2) == ROMS_MANAGE and m["f"].get(3) == "ManageResponse"
                    and m["args"][0] == request):
                return " ".join(["response", request, *filter(None, m["args"][1:3])])
    except OSError:
        pass  # nothing more within the time
    return "response none"


def heard(conn, seconds):
    """Prints every signal of Platform1 that arrives on `conn` until a Resume, the fence of who asked, or the time is up."""
    end = time.monotonic() + seconds
    try:
        while time.monotonic() < end:
            conn.sock.settimeout(max(0.1, end - time.monotonic()))
            m = conn.next()
            if m["type"] != 4 or not str(m["f"].get(2)).startswith(DEST + "."):
                continue
            if m["f"][2] == LIFECYCLE and m["f"].get(3) == "Resume":
                print("resume %s" % m["args"][0], flush=True)
                return
            print("signal %s.%s" % (m["f"][2], m["f"].get(3)), flush=True)
    except OSError:
        pass  # nothing more within the time
    print("resume none", flush=True)


def entries_changed(conn, seconds):
    """The first RomsManage.EntriesChanged on `conn` (RUY-1834): "entries <added> <removed> <changed>", each
    list joined with | ("-" when empty), or "entries none"."""
    end = time.monotonic() + seconds
    try:
        while time.monotonic() < end:
            conn.sock.settimeout(max(0.1, end - time.monotonic()))
            m = conn.next()
            if m["type"] == 4 and m["f"].get(2) == ROMS_MANAGE and m["f"].get(3) == "EntriesChanged":
                return "entries " + " ".join("|".join(ids) or "-" for ids in m["args"][:3])
    except OSError:
        pass  # nothing more within the time
    return "entries none"


PORTAL = "org.freedesktop.portal.Flatpak"


def spawn(sock, flags, argv):
    rp = roms_probe()
    try:
        conn = rp.Conn(sock)
        cwd = list(b"/\0")
        args = [list(a.encode() + b"\0") for a in argv]
        reply = conn.call(PORTAL, "/org/freedesktop/portal/Flatpak", PORTAL, "Spawn", "ayaaya{uh}a{ss}ua{sv}",
                          (cwd, args, [], [], flags, []))[0]
    except rp.DBusError as e:
        return "spawn error %s" % e.name
    except (OSError, RuntimeError, EOFError) as e:
        return "spawn error %s" % type(e).__name__
    return "spawn %d" % reply[0]


def strings(body, n):
    """The n string arguments of a body whose signature is n s's (each one aligned to 4)."""
    out, off = [], 0
    for _ in range(n):
        off = (off + 3) & ~3
        size = struct.unpack_from("<I", body, off)[0]
        out.append(body[off + 4:off + 4 + size].decode(errors="replace"))
        off += 4 + size + 1
    return out


def watched(msg):
    """A signal's line, or None for anything else (the bus's own signals too): its first string, or every
    argument of a signal that carries strings only (ManageClosed's request and reason, RUY-1720)."""
    kind, fields, body = msg
    iface = fields.get(2, "")
    if kind != 4 or iface.startswith("org.freedesktop.DBus"):
        return None
    sig = fields.get(8, "")
    args = strings(body, len(sig)) if sig and set(sig) == {"s"} else [Bus._first_string(body)]
    return "signal %s.%s %s" % (iface, fields.get(3, ""), " ".join(args))


def watch(stop, rules):
    bus = Bus()
    for rule in rules:
        bus.call(BUS, BUS_PATH, BUS, "AddMatch", [rule])
    print("watching", flush=True)
    end = time.monotonic() + 300
    while time.monotonic() < end and not os.path.exists(stop):
        msg = bus.next_message(0.5)
        line = msg and watched(msg)
        if line:
            print(line, flush=True)
    bus.call(BUS, BUS_PATH, BUS, "GetId", [])
    while True:
        msg = bus.next_message(0)
        if msg is None:
            break
        line = watched(msg)
        if line:
            print(line, flush=True)
    print("end", flush=True)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "app":
        app(sys.argv[2])
    elif len(sys.argv) == 2 and sys.argv[1] == "register":
        print("register %s" % register(Bus()))
    elif len(sys.argv) == 4 and sys.argv[1] == "helper":
        print(helper(sys.argv[2], int(sys.argv[3])))
    elif len(sys.argv) >= 4 and sys.argv[1] == "manage":
        manage(sys.argv[2], sys.argv[3:])
    elif len(sys.argv) >= 5 and sys.argv[1] == "spawn":
        print(spawn(sys.argv[2], int(sys.argv[3]), sys.argv[4:]))
    elif len(sys.argv) >= 4 and sys.argv[1] == "watch":
        watch(sys.argv[2], sys.argv[3:])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
