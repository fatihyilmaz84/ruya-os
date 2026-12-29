#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""tools/test-pads.py on a /dev/uinput of the test's own, so it runs on any system and as any user: what it declares and
sends, that a rumble is answered, what it says when it cannot start, and that no controller is left behind."""
import contextlib
import errno
import importlib.util
import io
import os
import struct
import sys
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
fcntl = sys.modules["fcntl"] = types.ModuleType("fcntl")
spec = importlib.util.spec_from_file_location("test_pads", os.path.join(here, "..", "tools", "test-pads.py"))
tool = importlib.util.module_from_spec(spec)
fcntl.ioctl = None
spec.loader.exec_module(tool)
failed = 0


def check(what, cond, detail=""):
    global failed
    if not cond:
        failed += 1
        print(f"check-test-pads: {what}: {detail}", file=sys.stderr)


class Uinput:
    """What the kernel is told: {fd: [(request, argument)]}, and the events, those that end a frame left out."""

    def __init__(self, refuses=0):
        self.refuses, self.asked, self.sent, self.open_fds, self.slept = refuses, {}, [], set(), []
        self.effect = (0, 0, 0)     # the next upload's number, strong and weak motor
        self.late = 0   # looks at /sys before the event node is there

    def open(self, path, _flags):
        assert path == "/dev/uinput"
        if self.refuses:
            raise OSError(self.refuses, os.strerror(self.refuses))
        fd = 100 + len(self.asked)
        self.asked[fd] = []
        self.open_fds.add(fd)
        return fd

    def ioctl(self, fd, request, value=0):
        assert fd in self.open_fds
        self.asked[fd].append((request, bytes(value) if isinstance(value, (bytes, bytearray)) else value))
        if request == tool.UI_GET_SYSNAME:
            value[:8] = b"input%d" % fd
        if request == tool.UI_BEGIN_FF_UPLOAD:
            struct.pack_into("H", value, 8, tool.FF_RUMBLE)
            struct.pack_into("h", value, 10, self.effect[0])
            struct.pack_into("2H", value, 24, *self.effect[1:])

    def glob(self, pattern):
        self.late -= 1
        return [] if self.late >= 0 else [pattern.replace("*", "7")]

    def write(self, fd, data):
        first, end = tool.EVENT.iter_unpack(data)
        assert end[2:] == (0, 0, 0)
        self.sent.append((fd, *first[2:]))


def run(*argv, stdin="", refuses=0, late=0):
    """The kernel, what the script printed and its exit code."""
    kernel, out, real = Uinput(refuses), io.StringIO(), (sys.argv, sys.stdin, tool.os, tool.select, tool.time, tool.glob)
    fcntl.ioctl = kernel.ioctl
    kernel.late = late
    sys.argv, sys.stdin = ["test-pads.py", *argv], io.StringIO(stdin)
    tool.os = types.SimpleNamespace(open=kernel.open, write=kernel.write, close=kernel.open_fds.remove, path=os.path,
                                    O_RDWR=2, O_NONBLOCK=0, O_CLOEXEC=0)
    tool.select = types.SimpleNamespace(select=lambda *_a: ([], [], []))
    tool.time = types.SimpleNamespace(sleep=kernel.slept.append)
    tool.glob = types.SimpleNamespace(glob=kernel.glob)
    try:
        with contextlib.redirect_stdout(out):
            code = tool.main()
    finally:
        sys.argv, sys.stdin, tool.os, tool.select, tool.time, tool.glob = real
    check(f"{argv} leaves no controller open", not kernel.open_fds, kernel.open_fds)
    return kernel, out.getvalue(), code


FIRST, SECOND = 100, 101

kernel, said, code = run("quit")
asked = kernel.asked[FIRST]
values = lambda request: [v for r, v in asked if r == request]  # noqa: E731
check("both are connected and gone", code == 0 and said.count("is connected: /dev/input/event7") == 2 and said.count("is gone") == 2, said)
# SDL counts the buttons in the order of their numbers, so each is declared, Guide too.
check("the buttons of an Xbox 360 pad", values(tool.UI_SET_KEYBIT) == [0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x13A, 0x13B, 0x13C, 0x13D, 0x13E], asked)
check("its axes", values(tool.UI_SET_ABSBIT) == [0, 1, 2, 3, 4, 5, 16, 17], asked)
check("the left stick's range", struct.unpack("H2x6i", values(tool.UI_ABS_SETUP)[0]) == (0, 0, -32768, 32767, 16, 128, 0), asked)
setup = struct.unpack("4H80sI", values(tool.UI_DEV_SETUP)[0])
check("its identity", setup[:4] == (3, 0x045E, 0x028E, 0x0114) and setup[4].rstrip(b"\0") == b"Test Controller 1", setup)
check("it is made last and removed", [r for r, _ in asked][-3:] == [tool.UI_DEV_CREATE, tool.UI_GET_SYSNAME, tool.UI_DEV_DESTROY], asked)

_, said, _ = run("quit", late=3)
check("an event node that comes late is waited for", said.count("/dev/input/event7") == 2, said)
_, said, code = run("quit", late=1000)
check("no event node: it says so and goes on", code == 0 and said.count("no event node") == 2, said)

phys = lambda k: [v for calls in k.asked.values() for r, v in calls if r == tool.UI_SET_PHYS]  # noqa: E731
check("a PC's controllers have no seat", phys(kernel) == [b"test-pads/1\0", b"test-pads/2\0"], phys(kernel))
with open(os.path.join(here, "seats.txt"), encoding="utf-8") as f:
    console = [line.split()[2].encode() + b"\0" for line in f if line.split()[1:2] == ["phys"]]
seated = phys(run("--seats", "quit")[0])
check("--seats writes what the console writes", len(console) == 4 and seated == console[:2], (seated, console))

kernel, said, code = run("press 1 south", "press 2 left", "move 2 up", "move 2 stop", "unplug 2", "press 2 south", "unplug 2", "plug 2", "plug 2", "wait 0.5")
check("a button, the D-pad and the stick", kernel.sent == [
    (FIRST, 1, 0x130, 1), (FIRST, 1, 0x130, 0), (SECOND, 3, 16, -1), (SECOND, 3, 16, 0),
    (SECOND, 3, 0, 0), (SECOND, 3, 1, -32767), (SECOND, 3, 0, 0), (SECOND, 3, 1, 0)], kernel.sent)
check("unplugged and plugged in again", len(kernel.asked) == 3 and said.count("controller 2 is not connected") == 2
      and said.count("controller 2 is connected already") == 1 and code == 0 and kernel.slept[-1] == 0.5, said)

for line in ("press 1 guide", "press 3 south", "press 1", "move 1 south", "plug", "plug 3", "plug 1 2", "wait", "wait -1", "wait nan", "wait x", "jump 1", "quit now"):
    kernel, said, code = run(line)
    check(f"'{line}' is no command", code == 2 and f"no such command: {line}" in said and not kernel.sent, (code, said))
kernel, said, code = run(stdin="\nnonsense\npress 1 east\nquit\npress 1 west\n")
check("typed commands: a wrong one does not end it, quit does", code == 0 and "no such command: nonsense" in said
      and [e[2] for e in kernel.sent] == [0x131, 0x131], (code, said, kernel.sent))

for number, want in ((errno.EACCES, "with sudo"), (errno.ENOENT, "modprobe uinput"), (errno.EIO, "/dev/uinput: ")):
    _, said, code = run("quit", refuses=number)
    check(f"/dev/uinput is closed ({errno.errorcode[number]})", code == 1 and want in said and len(said.splitlines()) == 1, (code, said))

# The motors: a game waits in its upload until the kernel has our answer, 0.
kernel, out = Uinput(), io.StringIO()
fcntl.ioctl = kernel.ioctl
pad = types.SimpleNamespace(number=1, fd=FIRST, strong={})
pad._done = lambda *a: tool.Pad._done(pad, *a)
kernel.asked[FIRST] = []
kernel.open_fds.add(FIRST)
LOUD, STILL = (3, 0x6000, 0), (3, 0, 0)
with contextlib.redirect_stdout(out):
    for effect, event in ((LOUD, (tool.EV_UINPUT, tool.UI_FF_UPLOAD, 5)), (LOUD, (tool.EV_FF, 3, 1)), (LOUD, (tool.EV_FF, 3, 0)), (LOUD, (tool.EV_FF, 0x60, 9)),
                          (STILL, (tool.EV_UINPUT, tool.UI_FF_UPLOAD, 6)), (STILL, (tool.EV_FF, 3, 1)), (STILL, (tool.EV_UINPUT, tool.UI_FF_ERASE, 7))):
        kernel.effect = effect
        tool.Pad.motor_event(pad, *event)
check("an upload and an erase are answered", [(r, len(v), struct.unpack_from("Ii", v)) for r, v in kernel.asked[FIRST]] == [
    (0xC06855C8, 104, (5, 0)), (0x406855C9, 104, (5, 0)), (0xC06855C8, 104, (6, 0)), (0x406855C9, 104, (6, 0)),
    (0xC00C55CA, 12, (7, 0)), (0x400C55CB, 12, (7, 0))], kernel.asked)
check("a rumble is said once, its end (strength 0) is not", out.getvalue() == "test-pads: controller 1 rumbles\n", out.getvalue())

print("check-test-pads: " + ("FAILED" if failed else "ok"))
sys.exit(failed != 0)
