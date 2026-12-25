"""The ROM fd probe (ADR-048 A4, A10), run by vm-roms-check.sh (the real ruya-gamedata, RUY-1153) and by
scripts/spikes/rom-fd/spike-check.sh (the RUY-1152 spike's stand-ins). Plain python3 of the image, no
bindings: a minimal D-Bus connection that negotiates unix fds (NEGOTIATE_UNIX_FD, SCM_RIGHTS, the `h`
type), also inside a Flatpak sandbox through /run/host. Roles of vm-roms-check.sh:
  gd-open <id> [<user>]   OpenEntry(id, "") of org.ruyaos.GameData1 as the caller (root), for no holder: the status and
                    members, each fd's flags, mode and owner, and whether /proc/self/fd/N reopens
                    read-only and for writing, first as the caller, then (with <user>) after dropping
                    to that user
  gd-art <id>[,<id>...]   OpenArt(ids) of org.ruyaos.GameData1 as the caller (root; RUY-1796, a batch since
                    ADR-048 A33; "" for no id): ART status=<s> covers=<records> fds=<fds>, then for each record
                    COVER id=<id> token=<token> kind=file|pipe|other flags=<access> mode=<mode> bytes=<what its
                    fd reads>, and for a reply of one record whether /proc/self/fd/N reopens read-only and for
                    writing (the member named `art`)
  gd-call <socket> <member>   one call without arguments to GameData1 over the bus at <socket> ("-" for
                    the system bus): prints CALL ok or CALL <error name>
  romimport <drive> <job> [<group>...]   one import job of the ROM import helper (RUY-1309, ADR-048 A11
                    point 4), as ruya-gamedata does it: makes <job> (2770), sends the request (every group, or
                    only the groups given, "-" for the entries that need a system; ADR-048 A16 point 6) with
                    the drive's and the job's folder descriptors to /run/ruya-romimport.sock and prints each
                    message (PROBLEM, ARCHIVE, PROGRESS, ENTRY, DONE, FAILED, REFUSED; the wire of
                    services/ruya-romimport-wire/src/wire.rs), then STAGED <name> <mode> <user> <group> <size>
                    for each file the job left in <job>; CONNECT <errno> when the socket refuses the caller
  romscan <drive>   one scan of the ROM import helper (ADR-048 A16 point 2): the request with the drive's
                    folder alone; prints each message (PROBLEM, ARCHIVE, SCANENTRY, INCOMPLETE, SCANDONE,
                    FAILED, REFUSED)
Roles of vm-roms-check.sh access (RUY-1449, ADR-048 A11.4 and A11.5), each as the caller's own user:
  media-list <dir>   LIST ok <n names> or LIST <errno>: whether the caller may list the folder
  media-open <dir> <file>   opens <dir> with O_DIRECTORY|O_NOFOLLOW, then <file> in it by descriptor:
                    OPEN ok <first 16 bytes> or OPEN <errno> (the way ruya-gamedata opens a drive's mount_point)
  stage-job <dir>   as ruya-gamedata makes a job folder: mkdir 0770 then fchmod 0770 (never a setgid mode, which
                    RestrictSUIDSGID refuses): JOB ok <mode> <user> <group> or JOB <errno>
  stage-write <dir> <name>   as the import helper stages a file (umask 0027): WROTE <mode> <user> <group> or WROTE <errno>
  stage-read <dir> <name>    as ruya-gamedata reads a staged file and removes the job folder: READ ok <bytes>
                    then REMOVED ok, or READ <errno>
Role of vm-roms-check.sh drive-move (RUY-2277), as root:
  pull-at-read <mount point> <part> <n> <delete>   the drive goes in the middle of the reading of one file: PULL ready
                    once it watches the drive, then the <n>th read of a file with <part> in its path waits while
                    "1" is written to <delete>: PULL done at read <n>, gone. PULL never when it was not read so often
                    in 300 s, PULL error=<errno> when the kernel does not let it watch
Roles of vm-roms-check.sh drive-access (RUY-2233, ADR-048 A42.3):
  drive-write <dir>   as ruya-gamedata changes a drive's folders (umask 0077): makes a folder and a file in it,
                    renames the file, removes both: FOLDER <mode> <user> <group>, FILE <mode> <user> <group>,
                    REOPEN ok|<errno> (the finished file opened for writing) and REMOVED ok, or ENDED <errno>
  drive-refuses <user> <group> <dir> <file>   as root: opens <dir>, becomes the user (names or numbers, no other
                    group) and tries on that descriptor to make a folder and a file and to open <file> for
                    writing, to remove it and to read it: HANDED mkdir=.. create=.. write=.. unlink=.. read=..,
                    each ok (read: ok and the first 16 bytes) or its errno
Roles of vm-romfetch-check.sh:
  romfetch <request>...   request lines (without their newline), one after the other on one connection to the ROM
                    fetch helper (RUY-1423, ADR-048 A14, A35) at /run/ruya-romfetch.sock, as ruya-gamedata sends
                    them: prints for each HEADER <the reply's header>, for `ok` BODY <received> of <announced>
                    table|webp|other (the body's magic), and SECONDS <its time>; last EOF (nothing follows), or
                    ENDED when the helper closed before an answer; CONNECT <errno> when the socket refuses the caller
Roles of the spike:
  gamedata <root>   owns org.ruyaos.SpikeGamedata: OpenRom(s id) -> (s status, a(sh) members), one
                    read-only fd per file of <root>/<id>/ (the stand-in for ruya-gamedata)
  door <root>       owns org.ruyaos.SpikeDoor: OpenRom(s id) forwarded to SpikeGamedata, the fds handed
                    on unchanged (the stand-in for ruya-platform); logs whether it can stat <root>
  facts <dest> <id> [<sha256 of the first MiB>]   what a receiver can and cannot do with the fds
  paths <path>...   whether the caller reaches each path (stat, list, open)
  bench <dest> <id> <n>   n calls on one connection: median, p95, min, max in ms
  cold <dest> <id>  one new connection and one call: connect ms, call ms
  call <dest> <iface> <member>   one call without arguments, prints ok or the error name
The id "__none__" answers ok with no members (the same chain without fds).
"""

import array
import errno
import fcntl
import hashlib
import mmap
import os
import re
import socket
import struct
import sys
import time

ALIGN = {"y": 1, "g": 1, "v": 1, "b": 4, "i": 4, "u": 4, "h": 4, "s": 4, "o": 4, "a": 4, "(": 8, "{": 8, "x": 8, "t": 8}
BUS = "org.freedesktop.DBus"
GD = "org.ruyaos.SpikeGamedata"
DOOR = "org.ruyaos.SpikeDoor"
PATH = "/org/ruyaos/Spike"
MAX_FD = 253


def end_of(sig, i):
    c = sig[i]
    if c == "a":
        return end_of(sig, i + 1)
    if c in "({":
        depth = 0
        for j in range(i, len(sig)):
            if sig[j] in "({":
                depth += 1
            elif sig[j] in ")}":
                depth -= 1
                if depth == 0:
                    return j + 1
    return i + 1


def split(sig):
    out, i = [], 0
    while i < len(sig):
        j = end_of(sig, i)
        out.append(sig[i:j])
        i = j
    return out


class W:
    def __init__(self):
        self.b = bytearray()

    def pad(self, n):
        self.b += b"\0" * ((-len(self.b)) % n)

    def put(self, t, v):
        c = t[0]
        if c == "y":
            self.b.append(v)
        elif c in "buh":
            self.pad(4)
            self.b += struct.pack("<I", int(v))
        elif c == "i":
            self.pad(4)
            self.b += struct.pack("<i", v)
        elif c in "xt":
            self.pad(8)
            self.b += struct.pack("<q" if c == "x" else "<Q", int(v))
        elif c in "so":
            e = v.encode()
            self.pad(4)
            self.b += struct.pack("<I", len(e)) + e + b"\0"
        elif c == "g":
            e = v.encode()
            self.b += bytes([len(e)]) + e + b"\0"
        elif c == "v":
            self.put("g", v[0])
            self.put(v[0], v[1])
        elif c == "a":
            self.pad(4)
            at = len(self.b)
            self.b += b"\0\0\0\0"
            self.pad(ALIGN[t[1]])
            start = len(self.b)
            for x in v:
                self.put(t[1:], x)
            struct.pack_into("<I", self.b, at, len(self.b) - start)
        elif c in "({":
            self.pad(8)
            for sub, x in zip(split(t[1:-1]), v):
                self.put(sub, x)
        else:
            raise ValueError(f"type {c} not supported")


class R:
    def __init__(self, b, p):
        self.b, self.p = b, p

    def al(self, n):
        self.p += (-self.p) % n

    def u32(self):
        self.al(4)
        v = struct.unpack_from("<I", self.b, self.p)[0]
        self.p += 4
        return v

    def get(self, t):
        c = t[0]
        if c == "y":
            self.p += 1
            return self.b[self.p - 1]
        if c in "buh":
            v = self.u32()
            return bool(v) if c == "b" else v
        if c == "i":
            self.al(4)
            self.p += 4
            return struct.unpack_from("<i", self.b, self.p - 4)[0]
        if c in "xt":
            self.al(8)
            self.p += 8
            return struct.unpack_from("<q" if c == "x" else "<Q", self.b, self.p - 8)[0]
        if c in "so":
            n = self.u32()
            v = self.b[self.p:self.p + n].decode()
            self.p += n + 1
            return v
        if c == "g":
            n = self.b[self.p]
            v = self.b[self.p + 1:self.p + 1 + n].decode()
            self.p += n + 2
            return v
        if c == "v":
            sig = self.get("g")
            return (sig, self.get(sig))
        if c == "a":
            n = self.u32()
            self.al(ALIGN[t[1]])
            end, out = self.p + n, []
            while self.p < end:
                out.append(self.get(t[1:]))
            return out
        if c in "({":
            self.al(8)
            return tuple(self.get(x) for x in split(t[1:-1]))
        raise ValueError(f"type {c} not supported")


class DBusError(RuntimeError):
    def __init__(self, name, text):
        super().__init__(f"{name}: {text}")
        self.name = name


class Conn:
    def __init__(self, path=None):
        if path is None:
            addr = os.environ.get("DBUS_SYSTEM_BUS_ADDRESS", "unix:path=/run/dbus/system_bus_socket")
            path = addr.split("path=", 1)[1].split(",", 1)[0]
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.buf, self.fds, self.serial, self.pending = b"", [], 0, []
        self.sock.sendall(b"\0AUTH EXTERNAL " + str(os.getuid()).encode().hex().encode() + b"\r\n")
        if not self._line().startswith(b"OK"):
            raise RuntimeError("auth refused")
        self.sock.sendall(b"NEGOTIATE_UNIX_FD\r\n")
        line = self._line()
        if line != b"AGREE_UNIX_FD":
            raise RuntimeError(f"no unix fds: {line!r}")
        self.sock.sendall(b"BEGIN\r\n")
        self.name = self.call(BUS, "/org/freedesktop/DBus", BUS, "Hello")[0][0]

    def _line(self):
        while b"\r\n" not in self.buf:
            d = self.sock.recv(4096)
            if not d:
                raise EOFError("bus closed")
            self.buf += d
        line, self.buf = self.buf.split(b"\r\n", 1)
        return line

    def _more(self):
        data, anc, _flags, _addr = self.sock.recvmsg(65536, socket.CMSG_SPACE(MAX_FD * 4))
        for level, kind, raw in anc:
            if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                a = array.array("i")
                a.frombytes(raw[:len(raw) - len(raw) % 4])
                self.fds.extend(a)
        if not data:
            raise EOFError("bus closed")
        self.buf += data

    def _read(self):
        while len(self.buf) < 16:
            self._more()
        blen, = struct.unpack_from("<I", self.buf, 4)
        hlen, = struct.unpack_from("<I", self.buf, 12)
        body = 16 + hlen + ((-(16 + hlen)) % 8)
        while len(self.buf) < body + blen:
            self._more()
        raw, self.buf = self.buf[:body + blen], self.buf[body + blen:]
        fields = dict(R(raw, 12).get("a(yv)"))
        fields = {k: v[1] for k, v in fields.items()}
        n = fields.get(9, 0)
        fds, self.fds = self.fds[:n], self.fds[n:]
        r = R(raw, body)
        args = [r.get(t) for t in split(fields.get(8, ""))]
        return {"type": raw[1], "serial": struct.unpack_from("<I", raw, 8)[0], "f": fields, "args": args, "fds": fds}

    def _send(self, kind, fields, sig="", args=(), fds=()):
        body = W()
        for t, v in zip(split(sig), args):
            body.put(t, v)
        self.serial += 1
        hf = list(fields)
        if sig:
            hf.append((8, ("g", sig)))
        if fds:
            hf.append((9, ("u", len(fds))))
        h = W()
        h.b += struct.pack("<cBBBII", b"l", kind, 0, 1, len(body.b), self.serial)
        h.put("a(yv)", hf)
        h.pad(8)
        data = bytes(h.b + body.b)
        if fds:
            sent = self.sock.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))])
            if sent < len(data):
                self.sock.sendall(data[sent:])
        else:
            self.sock.sendall(data)
        return self.serial

    def send_call(self, dest, path, iface, member, sig="", args=(), fds=()):
        """Sends a method call and reads nothing; its serial."""
        return self._send(1, [(1, ("o", path)), (2, ("s", iface)), (3, ("s", member)), (6, ("s", dest))], sig, args, fds)

    def call(self, dest, path, iface, member, sig="", args=(), fds=()):
        serial = self.send_call(dest, path, iface, member, sig, args, fds)
        while True:
            m = self._read()
            if m["type"] in (2, 3) and m["f"].get(5) == serial:
                if m["type"] == 3:
                    for fd in m["fds"]:
                        os.close(fd)
                    raise DBusError(m["f"].get(4), m["args"][0] if m["args"] else "")
                return m["args"], m["fds"]
            self.pending.append(m)

    def reply(self, m, sig, args, fds=()):
        self._send(2, [(5, ("u", m["serial"])), (6, ("s", m["f"][7]))], sig, args, fds)

    def error(self, m, name, text):
        self._send(3, [(5, ("u", m["serial"])), (6, ("s", m["f"][7])), (4, ("s", name))], "s", (text,))

    def own(self, name):
        got = self.call(BUS, "/org/freedesktop/DBus", BUS, "RequestName", "su", (name, 4))[0][0]
        if got != 1:
            raise RuntimeError(f"RequestName {name}: {got}")

    def next(self):
        return self.pending.pop(0) if self.pending else self._read()


def log(*a):
    print(*a, file=sys.stderr, flush=True)


def serve(conn, handler):
    while True:
        m = conn.next()
        if m["type"] != 1:
            continue
        if m["f"].get(3) != "OpenRom" or m["f"].get(8) != "s":
            conn.error(m, "org.freedesktop.DBus.Error.UnknownMethod", "only OpenRom(s)")
            continue
        handler(m)


def role_gamedata(root):
    conn = Conn()
    conn.own(GD)
    log(f"gamedata {conn.name} serving {root}")

    def handle(m):
        rid = m["args"][0]
        if rid == "__none__":
            return conn.reply(m, "sa(sh)", ("ok", []))
        if not re.fullmatch(r"[a-z0-9_]{1,64}", rid):
            return conn.reply(m, "sa(sh)", ("invalid-argument", []))
        d = os.path.join(root, rid)
        try:
            names = sorted(os.listdir(d))
        except FileNotFoundError:
            return conn.reply(m, "sa(sh)", ("not-found", []))
        fds, members = [], []
        try:
            for i, name in enumerate(names):
                fd = os.open(os.path.join(d, name), os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NOCTTY)
                fds.append(fd)
                members.append((name, i))
            conn.reply(m, "sa(sh)", ("ok", members), fds)
        except OSError as e:
            log(f"OpenRom {rid}: {e}")
            conn.reply(m, "sa(sh)", ("failed", []))
        finally:
            for fd in fds:
                os.close(fd)
    serve(conn, handle)


def role_door(root):
    try:
        os.stat(os.path.join(root, "small"))
        log(f"door: stat {root}/small WORKS (the door can see the collection)")
    except OSError as e:
        log(f"door: stat {root}/small -> {errno.errorcode[e.errno]}")
    conn = Conn()
    conn.own(DOOR)
    up = Conn()
    log(f"door {conn.name} forwarding to {GD} over {up.name}")

    def handle(m):
        rid = m["args"][0]
        try:
            args, fds = up.call(GD, PATH, GD, "OpenRom", "s", (rid,))
        except DBusError as e:
            return conn.error(m, e.name, str(e))
        try:
            conn.reply(m, "sa(sh)", args, fds)
        except OSError as e:
            log(f"door: reply with {len(fds)} fds: {e}")
            conn.reply(m, "sa(sh)", ("failed", []))
        finally:
            for fd in fds:
                os.close(fd)
    serve(conn, handle)


def err(fn):
    try:
        r = fn()
        return f"ok{'' if r is None else ' ' + str(r)}"
    except OSError as e:
        return errno.errorcode.get(e.errno, str(e.errno))
    except (ValueError, TypeError) as e:
        return f"{type(e).__name__}({e})"


def sha_first(fd):
    return hashlib.sha256(os.pread(fd, 1 << 20, 0)).hexdigest()


def role_facts(dest, rid, want=""):
    conn = Conn()
    t0 = time.perf_counter_ns()
    try:
        (status, members), fds = conn.call(dest, PATH, dest, "OpenRom", "s", (rid,))
    except DBusError as e:
        print(f"FACT call {e.name}")
        return
    print(f"FACT call status={status} members={len(members)} fds={len(fds)} ms={(time.perf_counter_ns() - t0) / 1e6:.3f}")
    if status != "ok":
        return
    tmp = os.path.join(os.environ.get("XDG_DATA_HOME") or "/var/tmp", "spike-link")
    for name, idx in members[:3]:
        fd = fds[idx]
        st = os.fstat(fd)
        acc = {os.O_RDONLY: "O_RDONLY", os.O_WRONLY: "O_WRONLY", os.O_RDWR: "O_RDWR"}[fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE]
        p = f"/proc/self/fd/{fd}"
        print(f"FACT member {name} fd={fd} size={st.st_size} uid={st.st_uid} mode={oct(st.st_mode & 0o7777)} flags={acc}")
        got = sha_first(fd)
        print(f"FACT read sha256(first MiB)={'match' if want and got == want else got}")
        print(f"FACT pread at end-4096: {err(lambda: len(os.pread(fd, 4096, max(0, st.st_size - 4096))))}")
        print(f"FACT write(fd): {err(lambda: os.write(fd, b'x'))}")
        print(f"FACT readlink {p}: {err(lambda: os.readlink(p))}")

        def reopen(flags):
            def f():
                n = os.open(p, flags)
                try:
                    return sha_first(n)[:12] if flags & os.O_ACCMODE != os.O_WRONLY else None
                finally:
                    os.close(n)
            return f
        print(f"FACT reopen O_RDONLY: {err(reopen(os.O_RDONLY))}")
        print(f"FACT reopen O_RDWR: {err(reopen(os.O_RDWR))}")
        print(f"FACT reopen O_WRONLY|O_APPEND: {err(reopen(os.O_WRONLY | os.O_APPEND))}")
        print(f"FACT reopen O_RDONLY|O_TRUNC: {err(reopen(os.O_RDONLY | os.O_TRUNC))}")

        def setfl():
            fcntl.fcntl(fd, fcntl.F_SETFL, os.O_RDWR)
            return {0: "O_RDONLY", 1: "O_WRONLY", 2: "O_RDWR"}[fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE]
        print(f"FACT fcntl(F_SETFL, O_RDWR) then access mode: {err(setfl)}")
        print(f"FACT ftruncate: {err(lambda: os.ftruncate(fd, 0))}")
        print(f"FACT fchmod 0666: {err(lambda: os.fchmod(fd, 0o666))}")
        print(f"FACT fchown self: {err(lambda: os.fchown(fd, os.getuid(), os.getgid()))}")
        print(f"FACT setxattr user.x: {err(lambda: os.setxattr(fd, 'user.x', b'1'))}")
        print(f"FACT ioctl FS_IOC_SETFLAGS: {err(lambda: fcntl.ioctl(fd, 0x40086602, struct.pack('l', 0)))}")
        print(f"FACT mmap MAP_SHARED|PROT_WRITE: {err(lambda: mmap.mmap(fd, min(4096, st.st_size), mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE).close())}")
        print(f"FACT mmap MAP_PRIVATE|PROT_READ: {err(lambda: mmap.mmap(fd, min(4096, st.st_size), mmap.MAP_PRIVATE, mmap.PROT_READ).close())}")
        print(f"FACT openat(fd, '..'): {err(lambda: os.close(os.open('..', os.O_RDONLY, dir_fd=fd)))}")
        print(f"FACT open {p}/..: {err(lambda: os.close(os.open(p + '/..', os.O_RDONLY)))}")

        def link():
            os.link(p, tmp, follow_symlinks=True)
            os.unlink(tmp)
        print(f"FACT link {p} into the app's data: {err(link)}")
    for fd in fds:
        os.close(fd)


def role_paths(paths):
    for p in paths:
        print(f"PATH {p} stat={err(lambda: oct(os.stat(p).st_mode))} list={err(lambda: len(os.listdir(p)))} "
              f"open={err(lambda: os.close(os.open(p, os.O_RDONLY)))}")


def one(conn, dest, rid):
    t0 = time.perf_counter_ns()
    (status, _members), fds = conn.call(dest, PATH, dest, "OpenRom", "s", (rid,))
    t = (time.perf_counter_ns() - t0) / 1e6
    for fd in fds:
        os.close(fd)
    if status != "ok":
        raise RuntimeError(f"OpenRom {rid}: {status}")
    return t, len(fds)


def role_bench(dest, rid, n):
    conn = Conn()
    one(conn, dest, rid)
    ts, nfd = [], 0
    for _ in range(n):
        t, nfd = one(conn, dest, rid)
        ts.append(t)
    ts.sort()
    p95 = ts[min(len(ts) - 1, int(round(0.95 * len(ts))) - 1)]
    print(f"BENCH dest={dest} id={rid} n={n} fds={nfd} median={ts[len(ts) // 2]:.3f} p95={p95:.3f} min={ts[0]:.3f} max={ts[-1]:.3f} ms")


def role_cold(dest, rid):
    t0 = time.perf_counter_ns()
    conn = Conn()
    c = (time.perf_counter_ns() - t0) / 1e6
    t, nfd = one(conn, dest, rid)
    print(f"COLD connect={c:.3f} call={t:.3f} fds={nfd} ms")


def role_call(dest, iface, member):
    conn = Conn()
    try:
        conn.call(dest, PATH, iface, member)
        print("CALL ok")
    except DBusError as e:
        print(f"CALL {e.name}")


GD1 = "org.ruyaos.GameData1"
GD1_PATH = "/org/ruyaos/GameData1"
ACCESS = {os.O_RDONLY: "O_RDONLY", os.O_WRONLY: "O_WRONLY", os.O_RDWR: "O_RDWR"}


def access_of(fd):
    """The access mode an fd was opened with, as its O_ word (O_RDONLY, O_WRONLY or O_RDWR)."""
    return ACCESS[fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE]


def reopen_lines(members, fds, who):
    """Whether each member's /proc/self/fd/N reopens read-only and for writing, as `who`."""
    for (name, idx) in members:
        p = f"/proc/self/fd/{fds[idx]}"
        for label, flags in (("O_RDONLY", os.O_RDONLY), ("O_RDWR", os.O_RDWR), ("O_WRONLY|O_APPEND", os.O_WRONLY | os.O_APPEND)):
            print(f"REOPEN {name} as {who} {label}: {err(lambda: os.close(os.open(p, flags)))}")


def role_pull_at_read(root, part, nth, out):
    """Pulls a drive out in the middle of the reading of one file: the kernel asks this program before each read of a
    file on the drive (fanotify's FAN_ACCESS_PERM), whoever reads it and through whichever mount. The <nth> read of a
    file with <part> in its path waits while "1" is written to <out>, the drive's `delete`, until that is gone."""
    import ctypes
    import select
    FAN_CLASS_CONTENT, FAN_ACCESS_PERM, FAN_ALLOW = 0x04, 0x00020000, 1
    FAN_MARK_ADD, FAN_MARK_FILESYSTEM = 0x01, 0x100
    event = struct.Struct("=IBBHQii")   # event_len, vers, reserved, metadata_len, mask, fd, pid
    libc = ctypes.CDLL(None, use_errno=True)
    group = libc.fanotify_init(FAN_CLASS_CONTENT, os.O_RDONLY)
    marked = group >= 0 and libc.fanotify_mark(group, FAN_MARK_ADD | FAN_MARK_FILESYSTEM, ctypes.c_uint64(FAN_ACCESS_PERM),
                                               -100, os.fsencode(root)) == 0
    if not marked:
        print(f"PULL error={errno.errorcode[ctypes.get_errno()]}")
        return
    print("PULL ready", flush=True)
    reads, end = 0, time.monotonic() + 300
    # Closing the group, also when this program is killed, lets every read go on.
    while reads < nth and select.select([group], [], [], max(0, end - time.monotonic()))[0]:
        data = os.read(group, 4096)
        while data:
            size, _, _, _, _, fd, _ = event.unpack_from(data)
            data = data[size:]
            reads += part in os.readlink(f"/proc/self/fd/{fd}")
            if reads == nth and out:
                with open(out, "w") as f:
                    f.write("1")
                gone = time.monotonic() + 60
                while os.path.exists(out) and time.monotonic() < gone:
                    time.sleep(0.01)
                print(f"PULL done at read {reads}, " + ("still there" if os.path.exists(out) else "gone"), flush=True)
                out = ""
            os.write(group, struct.pack("=iI", fd, FAN_ALLOW))
            os.close(fd)
    if out:
        print(f"PULL never: {reads} reads")


def role_gd_open(rid, user=""):
    conn = Conn()
    try:
        (status, members), fds = conn.call(GD1, GD1_PATH, GD1, "OpenEntry", "ss", (rid, ""))
    except DBusError as e:
        print(f"OPEN error={e.name}")
        return
    print(f"OPEN status={status} members={len(members)} fds={len(fds)} names={','.join(n for n, _ in members)}")
    for name, idx in members:
        st = os.fstat(fds[idx])
        acc = ACCESS[fcntl.fcntl(fds[idx], fcntl.F_GETFL) & os.O_ACCMODE]
        print(f"FD {name} flags={acc} mode={st.st_mode & 0o7777:04o} uid={st.st_uid} size={st.st_size}")
    reopen_lines(members, fds, "root" if os.getuid() == 0 else str(os.getuid()))
    if user and members:
        import pwd
        pw = pwd.getpwnam(user)
        os.setgroups([])
        os.setgid(pw.pw_gid)
        os.setuid(pw.pw_uid)
        reopen_lines(members, fds, user)
    for fd in fds:
        os.close(fd)


def role_gd_art(ids):
    import stat

    conn = Conn()
    try:
        (status, covers), fds = conn.call(GD1, GD1_PATH, GD1, "OpenArt", "as", ([i for i in ids.split(",") if i],))
    except DBusError as e:
        print(f"ART error={e.name}")
        return
    print(f"ART status={status} covers={len(covers)} fds={len(fds)}")
    for eid, token, idx in covers:
        fd = fds[idx]
        st = os.fstat(fd)
        kind = "file" if stat.S_ISREG(st.st_mode) else "pipe" if stat.S_ISFIFO(st.st_mode) else "other"
        size = 0
        while True:
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            size += len(chunk)
        print(f"COVER id={eid} token={token} kind={kind} flags={access_of(fd)} mode={st.st_mode & 0o7777:04o} bytes={size}")
    if len(covers) == 1:
        reopen_lines([("art", covers[0][2])], fds, "root" if os.getuid() == 0 else str(os.getuid()))
    for f in fds:
        os.close(f)


def role_gd_call(sock, member):
    try:
        conn = Conn(None if sock == "-" else sock)
        conn.call(GD1, GD1_PATH, GD1, member)
        print("CALL ok")
    except DBusError as e:
        print(f"CALL {e.name}")
    except (OSError, RuntimeError, EOFError) as e:
        print(f"CALL failed {type(e).__name__}: {e}")


# The ROM import helper's wire, version 6 (services/ruya-romimport-wire/src/wire.rs) and its codes
# (services/ruya-romimport-wire/src/problem.rs; services/ruya-romimport/tests/probe_codes.rs holds
# these tables and the version to the crate's).
ROMIMPORT_VERSION = 6
ROMIMPORT_SOCKET = "/run/ruya-romimport.sock"
PROBLEMS = {
    1: "unreadable",
    2: "walk-incomplete",
    3: "too-many-files",
    4: "too-deep",
    5: "path-too-long",
    6: "bad-name",
    7: "unsafe-path",
    8: "link-or-device",
    9: "archive-too-many-entries",
    10: "member-too-large",
    11: "archive-too-large",
    12: "ratio-bomb",
    13: "nested-archive",
    14: "dictionary-too-large",
    15: "bad-archive",
    16: "unsupported-archive",
    17: "set-bad",
    18: "set-empty",
    19: "member-missing",
    20: "member-not-sibling",
    21: "member-link",
    22: "member-not-file",
    23: "member-duplicate",
    24: "member-shared",
    25: "member-ambiguous",
    26: "set-nested",
    27: "too-many-members",
    29: "too-many-sets",
    30: "not-one-game",
}
FAILURES = {
    1: "stage-failed",
    2: "no-space",
    3: "drive-unreadable",
}
REFUSALS = {
    1: "bad-request",
    2: "not-the-peer",
    3: "no-systems",
}
ENTRY_KINDS = {0: "file", 1: "cue", 2: "gdi", 3: "m3u"}


class Wire:
    """One message of the helper's wire, read front to back."""

    def __init__(self, b):
        self.b, self.at = b, 0

    def take(self, n):
        if self.at + n > len(self.b):
            raise ValueError("cut short")
        v = self.b[self.at:self.at + n]
        self.at += n
        return v

    def u8(self):
        return self.take(1)[0]

    def num(self, fmt, n):
        return struct.unpack("<" + fmt, self.take(n))[0]

    def str(self):
        return self.take(self.num("H", 2)).decode("utf-8")


def romimport_line(msg):
    """The probe's line for one message, and whether it ends the connection."""
    w = Wire(msg)
    if w.u8() != ROMIMPORT_VERSION:
        return "BADWIRE version", True
    kind = w.u8()
    if kind == 1:
        code = w.u8()
        return f"PROBLEM {PROBLEMS.get(code, code)} path={w.str()} inner={w.str()}", False
    if kind == 2:
        return f"ARCHIVE {w.str()}", False
    if kind == 3:
        return f"PROGRESS files={w.num('I', 4)} bytes={w.num('Q', 8)} copied={w.num('Q', 8)}", False
    if kind == 4:
        ek = ENTRY_KINDS.get(w.u8(), "?")
        path, inner = w.str(), w.str()
        primary, boot, boot_at = w.num("H", 2), w.num("H", 2), w.num("Q", 8)
        discs, count = w.num("H", 2), w.num("H", 2)
        members = []
        for _ in range(count):
            staged, name, size = w.num("I", 4), w.str(), w.num("Q", 8)
            sha1 = w.take(20).hex()
            w.take(4 + 16)
            members.append((staged, name, size, sha1))
        names = ",".join(m[1] for m in members)
        staged = ",".join(str(m[0]) for m in members)
        return f"ENTRY {ek} path={path} inner={inner} members={count} discs={discs} primary={members[primary][3]} names={names} staged={staged} boot={boot}@{boot_at}", False
    if kind == 5:
        walked, entries, problems, size = w.num("I", 4), w.num("I", 4), w.num("I", 4), w.num("Q", 8)
        not_games = w.num("I", 4)
        return f"DONE walked={walked} entries={entries} problems={problems} bytes={size} not_games={not_games}", True
    if kind == 6:
        code = w.u8()
        return f"FAILED {FAILURES.get(code, code)}", True
    if kind == 7:
        code = w.u8()
        return f"REFUSED {REFUSALS.get(code, code)}", True
    if kind == 8:
        group = w.str() or "-"
        ek = ENTRY_KINDS.get(w.u8(), "?")
        unchecked = w.u8()
        discs, count = w.num("H", 2), w.num("H", 2)
        members = [(w.str(), w.num("Q", 8)) for _ in range(count)]
        names = ",".join(m[0] for m in members)
        size = sum(m[1] for m in members)
        return f"SCANENTRY {ek} group={group} members={count} discs={discs} unchecked={unchecked} bytes={size} names={names}", False
    if kind == 9:
        title = w.str()
        missing = [w.str() for _ in range(w.u8())]
        return f"INCOMPLETE title={title} missing={','.join(missing)}", False
    if kind == 10:
        files, folders, not_games, incomplete, problems = (w.num("I", 4) for _ in range(5))
        return f"SCANDONE files={files} folders={folders} not_games={not_games} incomplete={incomplete} problems={problems}", True
    return f"BADWIRE kind {kind}", True


def romimport_request(op, groups=None):
    """The request bytes: an import of every group, of the groups given ("-" is ""), or a scan;
    each of the whole drive (its byte leave_out 0)."""
    if op == "scan":
        return bytes([ROMIMPORT_VERSION, 2, 0])
    if not groups:
        return bytes([ROMIMPORT_VERSION, 1, 0, 0])
    out = bytearray([ROMIMPORT_VERSION, 1, 0, 1, len(groups)])
    for g in groups:
        b = b"" if g == "-" else g.encode()
        out += struct.pack("<H", len(b)) + b
    return bytes(out)


def romimport_talk(request, fds):
    """Send one request with its descriptors and print every message until the last; False when the
    socket refused the caller."""
    s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    try:
        s.connect(ROMIMPORT_SOCKET)
    except OSError as e:
        print(f"CONNECT {errno.errorcode.get(e.errno, e.errno)}")
        return False
    socket.send_fds(s, [request], fds)
    for fd in fds:
        os.close(fd)
    s.settimeout(600)
    while True:
        msg = s.recv(65536)
        if not msg:
            print("EOF")
            break
        line, last = romimport_line(msg)
        print(line)
        if last:
            break
    s.close()
    return True


def role_romscan(drive):
    dfd = os.open(drive, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    romimport_talk(romimport_request("scan"), [dfd])


def role_romimport(drive, job, groups=None):
    import grp
    import pwd
    os.mkdir(job, 0o2770)
    os.chmod(job, 0o2770)
    dfd = os.open(drive, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    jfd = os.open(job, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    if not romimport_talk(romimport_request("import", groups), [dfd, jfd]):
        return
    for name in sorted(os.listdir(job), key=lambda n: (len(n), n)):
        st = os.lstat(os.path.join(job, name))
        user = pwd.getpwuid(st.st_uid).pw_name
        group = grp.getgrgid(st.st_gid).gr_name
        print(f"STAGED {name} {st.st_mode & 0o7777:o} {user} {group} {st.st_size}")


# The ROM fetch helper's reply (services/ruya-romfetch-wire/src/reply.rs, RUY-1423): one header line
# `ok table <len>`, `ok webp <len>` or `error <word>`, then the body in messages of at most CHUNK bytes.
ROMFETCH_SOCKET = "/run/ruya-romfetch.sock"
ROMFETCH_CHUNK = 64 * 1024


def role_romfetch(requests):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    try:
        s.connect(ROMFETCH_SOCKET)
    except OSError as e:
        print(f"CONNECT {errno.errorcode.get(e.errno, e.errno)}")
        return
    s.settimeout(300)
    for request in requests:
        started = time.monotonic()
        try:
            s.send(request.encode("utf-8") + b"\n")
            header = s.recv(64).decode("ascii", "replace").rstrip("\n")
        except (BrokenPipeError, ConnectionResetError):
            header = ""
        if not header:
            print("ENDED before an answer")
            return
        print(f"HEADER {header}")
        words = header.split(" ")
        if words[0] == "ok":
            want, body = int(words[2]), bytearray()
            while len(body) < want:
                msg = s.recv(ROMFETCH_CHUNK)
                if not msg:
                    break
                body += msg
            head = bytes(body[:12])
            kind = "table" if head[:4] == b"RFTB" else "webp" if head[:4] == b"RIFF" and head[8:12] == b"WEBP" else "other"
            print(f"BODY {len(body)} of {want} {kind}")
        print(f"SECONDS {time.monotonic() - started:.2f}")
    # No more requests: the helper ends a session it would keep open, and nothing follows the last answer.
    try:
        s.shutdown(socket.SHUT_WR)
    except OSError:
        pass  # it closed first
    try:
        print("EOF" if not s.recv(ROMFETCH_CHUNK) else "EXTRA after the last answer")
    except ConnectionResetError:
        print("EOF")


def code(e):
    return errno.errorcode.get(e.errno, str(e.errno))


def names(uid, gid):
    import grp
    import pwd

    return pwd.getpwuid(uid).pw_name, grp.getgrgid(gid).gr_name


def role_media_list(path):
    try:
        print("LIST ok", len(os.listdir(path)))
    except OSError as e:
        print("LIST", code(e))


def role_media_open(path, name):
    try:
        dfd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
        print("OPEN ok", os.read(fd, 16).decode("ascii", "replace"))
    except OSError as e:
        print("OPEN", code(e))


def role_stage_job(path):
    try:
        os.umask(0o077)  # the unit's UMask
        os.mkdir(path, 0o770)
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        os.fchmod(fd, 0o770)
        st = os.fstat(fd)
        print("JOB ok", oct(st.st_mode & 0o7777)[2:], *names(st.st_uid, st.st_gid))
    except OSError as e:
        print("JOB", code(e))


def role_stage_write(path, name):
    try:
        os.umask(0o027)
        dfd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640, dir_fd=dfd)
        os.write(fd, b"staged")
        st = os.fstat(fd)
        print("WROTE", oct(st.st_mode & 0o7777)[2:], *names(st.st_uid, st.st_gid))
    except OSError as e:
        print("WROTE", code(e))


def role_stage_read(path, name):
    try:
        dfd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
        print("READ ok", len(os.read(fd, 4096)))
    except OSError as e:
        print("READ", code(e))
        return
    try:
        os.unlink(name, dir_fd=dfd)
        os.rmdir(path)
        print("REMOVED ok")
    except OSError as e:
        print("REMOVED", code(e))


def shown(fd):
    st = os.fstat(fd)
    return " ".join([oct(st.st_mode & 0o7777)[2:], *names(st.st_uid, st.st_gid)])


def role_drive_write(path):
    try:
        os.umask(0o077)  # the unit's UMask
        root = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        os.mkdir("ruya-check-write", 0o700, dir_fd=root)
        folder = os.open("ruya-check-write", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root)
        print("FOLDER", shown(folder))
        fd = os.open("new", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
        os.write(fd, b"drive")
        os.fsync(fd)
        os.close(fd)
        os.rename("new", "named", src_dir_fd=folder, dst_dir_fd=folder)
        fd = os.open("named", os.O_RDONLY | os.O_NOFOLLOW, dir_fd=folder)
        print("FILE", shown(fd))
        os.close(fd)
        print("REOPEN", err(lambda: os.close(os.open("named", os.O_WRONLY | os.O_NOFOLLOW, dir_fd=folder))))
        os.unlink("named", dir_fd=folder)
        os.close(folder)
        os.rmdir("ruya-check-write", dir_fd=root)
        print("REMOVED ok")
    except OSError as e:
        print("ENDED", code(e))


def role_drive_refuses(user, group, path, name):
    import grp
    import pwd

    uid = int(user) if user.isdigit() else pwd.getpwnam(user).pw_uid
    gid = int(group) if group.isdigit() else grp.getgrnam(group).gr_gid
    root = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    os.setgroups([])
    os.setgid(gid)
    os.setuid(uid)
    tries = (
        ("mkdir", lambda: os.mkdir("refused", dir_fd=root)),
        ("create", lambda: os.open("refused.nes", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644, dir_fd=root)),
        ("write", lambda: os.open(name, os.O_WRONLY, dir_fd=root)),
        ("unlink", lambda: os.unlink(name, dir_fd=root)),
        ("read", lambda: os.read(os.open(name, os.O_RDONLY, dir_fd=root), 16)),
    )
    print("HANDED", " ".join(f"{word}={err(call)}" for word, call in tries))


def main(a):
    if a[0] == "media-list":
        role_media_list(a[1])
    elif a[0] == "media-open":
        role_media_open(a[1], a[2])
    elif a[0] == "stage-job":
        role_stage_job(a[1])
    elif a[0] == "stage-write":
        role_stage_write(a[1], a[2])
    elif a[0] == "stage-read":
        role_stage_read(a[1], a[2])
    elif a[0] == "drive-write":
        role_drive_write(a[1])
    elif a[0] == "drive-refuses":
        role_drive_refuses(*a[1:5])
    elif a[0] == "romimport":
        role_romimport(a[1], a[2], a[3:])
    elif a[0] == "romscan":
        role_romscan(a[1])
    elif a[0] == "romfetch":
        role_romfetch(a[1:])
    elif a[0] == "gd-open":
        role_gd_open(a[1], a[2] if len(a) > 2 else "")
    elif a[0] == "pull-at-read":
        role_pull_at_read(a[1], a[2], int(a[3]), a[4])
    elif a[0] == "gd-art":
        role_gd_art(a[1])
    elif a[0] == "gd-call":
        role_gd_call(a[1], a[2])
    elif a[0] == "gamedata":
        role_gamedata(a[1])
    elif a[0] == "door":
        role_door(a[1])
    elif a[0] == "facts":
        role_facts(a[1], a[2], a[3] if len(a) > 3 else "")
    elif a[0] == "paths":
        role_paths(a[1:])
    elif a[0] == "bench":
        role_bench(a[1], a[2], int(a[3]))
    elif a[0] == "cold":
        role_cold(a[1], a[2])
    elif a[0] == "call":
        role_call(a[1], a[2], a[3])
    else:
        raise SystemExit(f"unknown role {a[0]}")


if __name__ == "__main__":
    main(sys.argv[1:])
