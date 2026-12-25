#!/usr/bin/env python3
"""Host test of scripts/vm-platform-probe.py's `helper` command (RUY-1342): the identity helper refuses a peer
that is not ruya-platform without reading its request, and closes, so the probe's send, 2 s after it connected,
gets EPIPE while the refusal is already queued (SOCK_SEQPACKET keeps it). helper() must still read that
refusal. The sockets, the pidfd and the sleep are fakes, so this runs on a host without AF_UNIX
SOCK_SEQPACKET. Also (RUY-1307) the probe's `roms` flow and (RUY-2140) its `covers` flow over a fake
connection, (RUY-2239) its `drive` flow, and (RUY-1723) the 64-bit types of vm-roms-probe.py's codec. Run by scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..." lines like that
script; exit 1 on a failure."""
import hashlib
import importlib.util
import io
import json
import os
import shutil
import struct
import sys
import tempfile
import time
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("vm_platform_probe", os.path.join(here, "vm-platform-probe.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

fails = 0


def check(name, cond, detail=""):
    global fails
    if cond:
        print("    ok   " + name)
    else:
        fails += 1
        print("    FAIL %s %s" % (name, detail))


def run_helper(connect_error=None, send_error=None, reply=b""):
    """probe.helper("/sock", 65534) with a fake socket; returns (its answer, the order of the calls)."""
    calls = []

    class FakeSocket:
        def __init__(self, family, kind):
            pass

        def connect(self, path):
            calls.append("connect")
            if connect_error:
                raise connect_error

        def recv(self, size):
            calls.append("recv")
            return reply

    def send_fds(sock, buffers, fds):
        calls.append("send")
        if send_error:
            raise send_error

    probe.socket = types.SimpleNamespace(AF_UNIX=1, SOCK_SEQPACKET=5, socket=FakeSocket, send_fds=send_fds)
    probe.os = types.SimpleNamespace(getpid=lambda: 4242, pidfd_open=lambda pid: 99)
    probe.time = types.SimpleNamespace(sleep=lambda t: calls.append("sleep"))
    return probe.helper("/sock", 65534), calls


NOT_THE_DOOR = bytes([1, 2])  # version 1, refusal code 2: the wire's REFUSALS[2]
FILES = bytes([1, 0]) + struct.pack("<I", 4242) + bytes([1])  # version 1, files, pid 4242, info code 1 (missing)

got, calls = run_helper(reply=FILES)
check("an answered request prints the files answer", got == "helper files pid 4242 info missing", got)
check("it connects, waits, sends, then reads", calls == ["connect", "sleep", "send", "recv"], calls)

for err in (BrokenPipeError(32, "Broken pipe"), ConnectionResetError(104, "Connection reset by peer")):
    got, calls = run_helper(send_error=err, reply=NOT_THE_DOOR)
    check("%s on the send: the queued refusal is still read" % type(err).__name__, got == "helper refused not-the-door", got)
    check("%s on the send: it reads after the failed send" % type(err).__name__, calls == ["connect", "sleep", "send", "recv"], calls)

got, calls = run_helper(send_error=BrokenPipeError(32, "Broken pipe"), reply=b"")
check("a closed helper with nothing queued is malformed, not a crash", got == "helper malformed b''", got)

got, calls = run_helper(send_error=PermissionError(13, "Permission denied"), reply=NOT_THE_DOOR)
check("another send error is still an error (not read as an answer)", got == "helper error PermissionError", got)
check("another send error: nothing is read", "recv" not in calls, calls)

got, calls = run_helper(connect_error=PermissionError(13, "Permission denied"), reply=NOT_THE_DOOR)
check("a refused connect (a profile user) is still 'helper error PermissionError'", got == "helper error PermissionError", got)
check("a refused connect: nothing is sent", calls == ["connect"], calls)

# RUY-1307: the probe's `roms` flow (vm-platform-check.sh roms) over a fake connection, in the shape of
# vm-roms-probe.py's Conn: call() answers (args, fds) or raises the module's DBusError, next() the next message.
ONE, BIG, SET, GHOST = "1" * 32, "2" * 32, "3" * 32, "f" * 32


class FakeError(RuntimeError):
    def __init__(self, name):
        super().__init__(name)
        self.name = name


def fake_err(fn):
    """vm-roms-probe.py's err(): "ok" or the errno's word."""
    try:
        fn()
        return "ok"
    except OSError:
        return "EROFS"


rp = types.SimpleNamespace(DBusError=FakeError, err=fake_err, access_of=lambda fd: "O_RDONLY")


class FakeConn:
    """The door as the probe sees it: the request is allowed by the stored keys, ONE (until the withdrawal)
    and BIG open, SET and GHOST do not; OpenRomArt (RUY-1798, ADR-048 A33) gives each id of `covers` once."""

    covers = (ONE,)

    def __init__(self, withdrawn, request_error=None, answer=True):
        self.withdrawn, self.request_error, self.answer = withdrawn, request_error, answer
        self.calls, self.next_fd, self.timeouts = [], 100, []
        self.sock = types.SimpleNamespace(settimeout=self.timeouts.append)

    def call(self, dest, path, iface, member, sig="", args=()):
        self.calls.append((member, sig, args))
        if member == "RequestRomAccess":
            if self.request_error:
                raise FakeError(self.request_error)
            return ("ok", "req1"), []
        if member == "OpenRomArt":
            given = [i for i in dict.fromkeys(args[0]) if i in self.covers]
            fds = list(range(self.next_fd, self.next_fd + len(given)))
            self.next_fd += len(fds)
            return ("ok", [(eid, "c0ffee02", n) for n, eid in enumerate(given)]), fds
        rom = args[0]
        if rom in (ONE, BIG) and not (rom == ONE and os.path.exists(self.withdrawn)):
            count = 1 if rom == ONE else 3
            fds = list(range(self.next_fd, self.next_fd + count))
            self.next_fd += count
            return ("ok", [("m%d.bin" % n, n) for n in range(count)]), fds
        return ("not-allowed", []), []

    def next(self):
        if not self.answer:
            raise OSError("timed out")
        return {"type": 4, "f": {2: probe.ROMS, 3: "RomAccessResponse"}, "args": ["req1", "ok", [BIG, ONE]], "fds": []}


ART = ",".join((BIG, ONE, SET, GHOST, ONE))


def refuse_rdwr(path, flags):
    raise OSError(30, "Read-only file system")


# The real clock, and no pause between two calls.
NO_PACE = types.SimpleNamespace(monotonic=time.monotonic, sleep=lambda seconds: None)


def run_roms(**conn_args):
    """probe.roms over a FakeConn in a fresh data folder; returns (log lines, the conn, the fds closed)."""
    work = tempfile.mkdtemp()
    with open(os.path.join(work, "roms.json"), "w") as f:
        json.dump({"system": "nes", "sha1s": ["ab" * 20, "cd" * 20], "open": [ONE, BIG], "art": [ART, "%s,%s" % (BIG, GHOST)], "ungranted": SET,
                   "missing": GHOST}, f)
    open(os.path.join(work, "go"), "w").close()
    closed = []

    class Log(io.StringIO):
        """The probe's log; "opened" makes the check's withdrawal (the file `withdrawn`)."""

        def write(self, line):
            if line == "opened\n":
                open(os.path.join(work, "withdrawn"), "w").close()
            return super().write(line)

    probe.read_all = lambda fd: b"bytes %d" % fd
    probe.os = types.SimpleNamespace(path=os.path, close=closed.append, open=refuse_rdwr, O_RDWR=os.O_RDWR)
    probe.time = NO_PACE
    conn = FakeConn(os.path.join(work, "withdrawn"), **conn_args)
    log = Log()
    try:
        probe.roms(rp, conn, work, log)
    finally:
        probe.os = os
        shutil.rmtree(work)
    return log.getvalue().splitlines(), conn, closed


got, conn, closed = run_roms()
sha = lambda fd: hashlib.sha1(b"bytes %d" % fd).hexdigest()  # noqa: E731
want = [
    "request ok", "response ok %s,%s" % (ONE, BIG), "ready",
    "open %s ok 1 m0.bin=%s" % (ONE, sha(100)), "rdwr %s EROFS" % ONE,
    "open %s ok 3 m0.bin=%s,m1.bin=%s,m2.bin=%s" % (BIG, sha(101), sha(102), sha(103)), "rdwr %s EROFS" % BIG,
    "ungranted not-allowed", "missing not-allowed",
    "art %s ok 1 1 %s:c0ffee02:O_RDONLY:%s" % (ART, ONE, sha(104)), "art %s,%s ok 0 0" % (BIG, GHOST),
    "opened", "after not-allowed", "heldfd m0.bin=%s" % sha(100), "done",
]
check("roms: the request, the opens, the two refusals, the covers, the withdrawal and the kept fd, in order", got == want,
      "\n".join(got))
check("roms: the request is a hash of the given sha1s",
      conn.calls[0] == ("RequestRomAccess", "sa{sv}",
                        ("hash", [("system", ("s", "nes")), ("sha1s", ("as", ["ab" * 20, "cd" * 20]))])), conn.calls[0])
check("roms: every fd is closed, the cover's too, the kept one last", closed == [101, 102, 103, 104, 100], closed)
check("roms: the wait for the answer has a timeout, lifted after", conn.timeouts == [30, None], conn.timeouts)

# RUY-2140: the covers flow: one call of every id, then on the check's files the opens beside a stalled app; the stalled
# app sends its calls, reads nothing until `stall-end`, and then what it was sent.
COVERS = ["%032x" % n for n in range(32)]


class CoversConn(FakeConn):
    covers = tuple(COVERS)
    sent, cut = 0, 99

    def send_call(self, dest, path, iface, member, sig="", args=(), fds=()):
        if self.sent == self.cut:
            raise BrokenPipeError()
        self.calls.append((member, sig, args))
        self.sent += 1

    def next(self):
        if self.sent == 0:
            raise EOFError("bus closed")
        self.sent -= 1
        fds = [self.next_fd, self.next_fd + 1]
        self.next_fd += 2
        return {"type": 2, "f": {}, "args": [], "fds": fds}


def run_covers(files, cut=99, **config):
    work = tempfile.mkdtemp()
    with open(os.path.join(work, "covers.json"), "w") as f:
        json.dump({"ids": ",".join(COVERS), "open": BIG, **config}, f)
    for name in files:
        open(os.path.join(work, name), "w").close()
    closed = []
    probe.os = types.SimpleNamespace(path=os.path, close=closed.append)
    probe.time = NO_PACE
    conn, log = CoversConn(os.path.join(work, "none")), io.StringIO()
    conn.cut = cut
    try:
        probe.covers(rp, conn, work, log)
    finally:
        probe.os = os
        shutil.rmtree(work)
    return log.getvalue().splitlines(), conn, closed


got, conn, closed = run_covers(["open-1", "open-2"], stall=0)
arts = lambda first: "ok 32 32 " + " ".join("%s:c0ffee02:O_RDONLY:%s" % (eid, sha(first + n)) for n, eid in enumerate(COVERS))  # noqa: E731
opened = lambda first: "ok 3 " + ",".join("m%d.bin=%s" % (n, sha(first + n)) for n in range(3))  # noqa: E731
check("covers: the 32 in one call, then the set and the 32 for each of the check's files",
      got == ["covers " + arts(100), "open-1 " + opened(132), "covers-1 " + arts(135), "open-2 " + opened(167), "covers-2 " + arts(170)],
      "\n".join(got))
check("covers: the call's one argument is the list of ids", conn.calls[0] == ("OpenRomArt", "as", (COVERS,)), conn.calls[0])
check("covers: OpenRom takes the whole set in one message (max_fds, ADR-048 A34)",
      [c for c in conn.calls if c[0] == "OpenRom"] == [("OpenRom", "su", (BIG, 128))] * 2, conn.calls)
check("covers: every fd is closed", closed == list(range(100, 202)), closed)
got, conn, closed = run_covers(["stall-1", "stall-2", "stall-end"], stall=2)
check("covers: the stalled app sends its calls, and reads the replies only at the end",
      got == ["stall ready", "stalled-1 2 ok", "stalled-2 4 ok", "drained 4 8 ok"] and len(conn.calls) == 4 and closed == list(range(100, 108)),
      "\n".join(got))
got, conn, closed = run_covers(["stall-1", "stall-2", "stall-end"], stall=2, cut=1)
check("covers: a stalled app whose connection is cut says so and sends no more",
      got[:3] == ["stall ready", "stalled-1 1 BrokenPipeError", "stalled-2 1 BrokenPipeError"], "\n".join(got))

# RUY-2239: the drive flow: at each of the check's files the entry's record, an id no entry has, then the entry.


class DriveConn(FakeConn):
    """ONE is on a drive that is away at the second step; `granted` false: the app has no grant."""

    granted = True

    def call(self, dest, path, iface, member, sig="", args=()):
        self.calls.append((member, sig, args))
        step = sum(c[0] == "ListRoms" for c in self.calls)
        if not self.granted:
            return ("not-allowed", []), []
        if member == "ListRoms":
            record = lambda eid, here: [("title", ("s", "t")), ("id", ("s", eid)), ("available", ("b", here))]  # noqa: E731
            return ("ok", [record(BIG, True), record(ONE, step != 2)]), []
        if args[0] != ONE:
            return ("not-allowed", []), []
        if step == 2:
            return ("unavailable", []), []
        self.next_fd += 1
        return ("ok", [("drive.nes", 0)]), [self.next_fd - 1]


def run_drive(files, granted=True):
    work = tempfile.mkdtemp()
    with open(os.path.join(work, "drive.json"), "w") as f:
        json.dump({"system": "nes", "open": ONE, "missing": GHOST}, f)
    for name in files:
        open(os.path.join(work, name), "w").close()
    closed = []
    probe.os = types.SimpleNamespace(path=os.path, close=closed.append)
    ticks = iter(range(0, 10 ** 6, 100))
    probe.time = types.SimpleNamespace(monotonic=lambda: next(ticks), sleep=lambda seconds: None)
    conn, log = DriveConn(os.path.join(work, "none")), io.StringIO()
    conn.granted = granted
    try:
        probe.drive(rp, conn, work, log)
    finally:
        probe.os = os
        shutil.rmtree(work)
    return log.getvalue().splitlines(), conn, closed


got, conn, closed = run_drive(["step-1", "step-2", "step-3"])
KEYS = "available,id,title"
check("drive: the record, the missing id and the entry at each step",
      got == ["drive ready", "listed-1 ok true " + KEYS, "missing-1 not-allowed", "step-1 ok 1 drive.nes=" + sha(100),
              "listed-2 ok false " + KEYS, "missing-2 not-allowed", "step-2 unavailable 0 ",
              "listed-3 ok true " + KEYS, "missing-3 not-allowed", "step-3 ok 1 drive.nes=" + sha(101)], "\n".join(got))
check("drive: ListRoms is asked for the system's first page", conn.calls[0] == ("ListRoms", "suu", ("nes", 0, 500)), conn.calls[0])
check("drive: every fd is closed", closed == [100, 101], closed)
got, conn, closed = run_drive(["step-1"], granted=False)
check("drive: without a grant only the refusals, and a step that never comes ends it",
      got == ["drive ready", "listed-1 not-allowed", "missing-1 not-allowed", "step-1 not-allowed 0 ", "no step-2"], "\n".join(got))

got, conn, closed = run_roms(request_error="org.freedesktop.DBus.Error.AccessDenied")
check("roms: a refused request is logged and nothing waits for an answer",
      got == ["request error org.freedesktop.DBus.Error.AccessDenied", "response none"], got)

got, conn, closed = run_roms(answer=False)
check("roms: no answer within the timeout is 'response none', nothing opened",
      got == ["request ok", "response none"] and len(conn.calls) == 1, got)

# RUY-1723: vm-roms-probe.py's codec reads and writes the 64-bit types (RomsManage.ListSystems answers a(ssut)).
try:
    import fcntl  # noqa: F401
except ImportError:  # a Windows host: the probe imports it for its fd roles, the codec does not use it
    sys.modules["fcntl"] = types.ModuleType("fcntl")
rspec = importlib.util.spec_from_file_location("vm_roms_probe", os.path.join(here, "vm-roms-probe.py"))
roms = importlib.util.module_from_spec(rspec)
rspec.loader.exec_module(roms)
systems = [("nes", "Nintendo Entertainment System", 3, 2 ** 40 + 7), ("psx", "PlayStation", 0, 0)]
w = roms.W()
w.put("y", 1)  # an odd start: each struct and each x/t is aligned to 8
w.put("a(ssut)", systems)
w.put("x", -5)
got = (lambda r: (r.get("y"), r.get("a(ssut)"), r.get("x")))(roms.R(bytes(w.b), 0))
check("the codec: a(ssut) and x read back as written", got == (1, systems, -5), got)
check("the codec: an x is 8 little-endian bytes at an 8-aligned offset", bytes(w.b)[-8:] == struct.pack("<q", -5) and len(w.b) % 8 == 0,
      bytes(w.b).hex())


# RUY-1720: the watcher's line carries every argument of a strings-only signal (ManageClosed's request and reason),
# the first string of any other (ManageRequested's request).
def s_arg(text, at):
    """A D-Bus string at offset `at` of a body: its padding to 4, length, bytes and NUL."""
    raw = text.encode()
    return b"\0" * (-at % 4) + struct.pack("<I", len(raw)) + raw + b"\0"


closed_body = s_arg("req-1", 0)
closed_body += s_arg("root", len(closed_body))
iface = {2: "org.ruyaos.Platform1.Manage"}
got = probe.watched((4, {**iface, 3: "ManageClosed", 8: "ss"}, closed_body))
check("watch: ManageClosed prints its request and its reason", got == "signal org.ruyaos.Platform1.Manage.ManageClosed req-1 root",
      got)
got = probe.watched((4, {**iface, 3: "ManageRequested", 8: "ssssa{sv}"}, closed_body + b"\0" * 16))
check("watch: a signal with other arguments prints its first string", got == "signal org.ruyaos.Platform1.Manage.ManageRequested req-1",
      got)
check("watch: a method reply is no line", probe.watched((2, iface, closed_body)) is None)

sys.exit(1 if fails else 0)
