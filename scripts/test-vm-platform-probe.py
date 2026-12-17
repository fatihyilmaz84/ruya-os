#!/usr/bin/env python3
"""Host test of scripts/vm-platform-probe.py's `helper` command (RUY-1342): the identity helper refuses a peer
that is not ruya-platform without reading its request, and closes, so the probe's send, 2 s after it connected,
gets EPIPE while the refusal is already queued (SOCK_SEQPACKET keeps it). helper() must still read that
refusal. The sockets, the pidfd and the sleep are fakes, so this runs on a host without AF_UNIX
SOCK_SEQPACKET. Also (RUY-1307) the probe's `roms` flow over a fake
connection, and (RUY-1723) the 64-bit types of vm-roms-probe.py's codec. Run by scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..." lines like that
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
    and BIG open, SET and GHOST do not; OpenRomArt (RUY-1798) gives ONE's cover, BIG has none."""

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
        rom = args[0]
        if member == "OpenRomArt":
            if rom == ONE:
                self.next_fd += 1
                return ("ok", [0]), [self.next_fd - 1]
            return ("no-art" if rom == BIG else "not-allowed", []), []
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


def refuse_rdwr(path, flags):
    raise OSError(30, "Read-only file system")


def run_roms(**conn_args):
    """probe.roms over a FakeConn in a fresh data folder; returns (log lines, the conn, the fds closed)."""
    work = tempfile.mkdtemp()
    with open(os.path.join(work, "roms.json"), "w") as f:
        json.dump({"system": "nes", "sha1s": ["ab" * 20, "cd" * 20], "open": [ONE, BIG], "art": [ONE, BIG], "ungranted": SET,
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
    probe.time = __import__("time")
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
    "art %s ok 1 O_RDONLY %s" % (ONE, sha(104)), "art %s no-art 0" % BIG,
    "art-ungranted not-allowed 0", "art-missing not-allowed 0",
    "opened", "after not-allowed", "heldfd m0.bin=%s" % sha(100), "done",
]
check("roms: the request, the opens, the two refusals, the covers, the withdrawal and the kept fd, in order", got == want,
      "\n".join(got))
check("roms: the request is a hash of the given sha1s",
      conn.calls[0] == ("RequestRomAccess", "sa{sv}",
                        ("hash", [("system", ("s", "nes")), ("sha1s", ("as", ["ab" * 20, "cd" * 20]))])), conn.calls[0])
check("roms: every fd is closed, the cover's too, the kept one last", closed == [101, 102, 103, 104, 100], closed)
check("roms: the wait for the answer has a timeout, lifted after", conn.timeouts == [30, None], conn.timeouts)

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
