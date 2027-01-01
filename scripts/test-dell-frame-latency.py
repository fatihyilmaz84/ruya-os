#!/usr/bin/env python3
"""Host test of scripts/dell-frame-latency.py (RUY-2558): a trace to figures, a missed flip, a repeat, a frame
never shown, and every broken link an error. Most traces are made here, in the line format the Dell's kernel 7.3
prints (its uprobe, syscall and drm events), so the figures are known; test-dell-frame-latency.trace is 0.3 s
recorded on the Dell (SuperTuxKart, image 0.0.138), cut to that game's sends. Run by scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..." lines; exit 1 on a failure."""
import importlib.util
import os
import struct
import sys

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("frame_latency", os.path.join(here, "dell-frame-latency.py"))
lat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lat)

failed = 0
P = 1.0 / 60
FRAMES = 180


def check(name, ok, detail=""):
    global failed
    print(f"    {'ok  ' if ok else 'FAIL'} {name}{'' if ok else ': ' + str(detail)}")
    failed += 0 if ok else 1


def line(comm, tid, t, text):
    return f"{comm:>16}-{tid:<7} [003] .....  {t:.6f}: {text}"


def trace(gap_at=None, quiet=(), double=(), header=True, send_fd=5):
    """The pipe the architect reasoned: the game sends 5 ms after vblank k, the shell latches it just after
    vblank k+1, calls the flip after vblank k+2 and it is on screen at vblank k+3 (60 Hz). gap_at: from that
    frame on everything is one refresh later (a missed flip). quiet: frames the game does not draw.
    double: frames after which the game sends a second one before the shell latches."""
    rows = []
    buf = 0

    def at(j):
        return 1000 + (j + (1 if gap_at is not None and j >= gap_at else 0)) * P

    def game(t):
        nonlocal buf
        buf += 1
        rows.append((t, line("supertuxkart", 900, t, f"sys_sendmsg(fd: {send_fd}, msg: 0x7ffe0000, flags: 0x4040)")))
        rows.append((t + 0.0003, line("QSGRender", 100, t + 0.0003,
                                      f"commit: (0x7f0000044190) view=0x55aa buf=0x{0x1000 + buf % 3:x}")))

    for j in range(FRAMES):
        if j not in quiet:
            game(at(j) + 0.005)
        if j in double:
            game(at(j) + 0.009)
        if j >= 1:
            t = at(j - 1) + 0.0003
            fresh = (j - 2) >= 0 and (j - 2) not in quiet
            rows.append((t, line("QSGRenderThread", 200, t, "advance: (0x7f0000047e20) view=0x55aa")))
            rows.append((t + 0.00005, line("QSGRenderThread", 200, t + 0.00005,
                                          f"latched: (0x7f0000112233 <- 0x7f0000047e20) ok={1 if fresh else 0}")))
        f = at(j) + 0.0002
        rows.append((f, line("QSGRenderThread", 200, f, "sys_ioctl(fd: 12, cmd: 0xc01864b0, arg: 0x7f00)")))
        v = at(j + 1)
        rows.append((v, line("<idle>", 0, v, f"drm_vblank_event_delivered: file=000000001, crtc=0, "
                                               f"seq={j + (2 if gap_at is not None and j + 1 >= gap_at else 1)}")))
    head = [lat.HEADER, "# lost 0"]
    if header:
        head.append("# client pid=900 name=supertuxkart fds=5,9 tids=900,901")
    return "\n".join(head + [row for _, row in sorted(rows, key=lambda r: r[0])]) + "\n"


def broken(name, text, says):
    try:
        r = lat.analyze(text)
    except lat.Broken as e:
        check(name, says in str(e), e)
    else:
        check(name, False, f"figures: {r['age_on_screen']}")


def near(a, b, tolerance=0.05):
    return abs(a - b) <= tolerance


good = lat.analyze(trace())
ms = P * 1000
check("age on screen is three refreshes less the 5 ms", near(good["age_on_screen"]["mean"], 3 * ms - 5), good["age_on_screen"])
check("latch to screen is two refreshes", near(good["latch_to_screen"]["mean"], 2 * ms - 0.3), good["latch_to_screen"])
check("age at the flip call", near(good["age_at_flip_call"]["mean"], 2 * ms + 0.2 - 5), good["age_at_flip_call"])
check("the links: send, commit, latch, flip call",
      near(good["send_to_commit"]["mean"], 0.3) and near(good["commit_to_latch"]["mean"], ms + 0.3 - 5.3)
      and near(good["latch_to_flip_call"]["mean"], ms - 0.1), good)
check("60 flips and frames a second, none missed, repeated or lost",
      near(good["flips_per_s"], 60) and near(good["commits_per_s"], 60) and good["missed"] == 0
      and good["repeats"] == 0 and good["never_shown"] == 0 and good["buffers"] == 3, good)
check("the first second is left out", good["flips"] < FRAMES - 55, good["flips"])
check("the sender is named", good["sender"] == "supertuxkart" and good["sender_share"] == 1.0, good["sender"])

r = lat.analyze(trace(gap_at=120))
check("a missed flip is counted", r["missed"] == 1, r["missed"])
r = lat.analyze(trace(quiet=(120,)))
check("a refresh without a new frame repeats the last one, older by a refresh",
      r["repeats"] == 1 and near(r["age_every_flip"]["max"], 4 * ms - 5), r)
r = lat.analyze(trace(double=(120,)))
check("a frame the next one overtakes is never shown", r["never_shown"] == 1 and r["repeats"] == 0, r)
report = lat.report(good)
check("the report says refreshes of latch to screen", "= 1.98 refreshes" in report, report)
x11 = lat.report(dict(good, sender="xwayland-satell"))
check("an X11 game's report says where its age starts",
      "an X11 game" in x11 and "an X11 game" not in report, x11)


def without(text, pick, n=100):
    """The trace without the n-th line that holds pick."""
    rows = text.split("\n")
    where = [i for i, row in enumerate(rows) if pick in row]
    del rows[where[n]]
    return "\n".join(rows)


broken("a flip without its vblank", without(trace(), "drm_vblank_event_delivered"), "0 vblank events")
broken("a flip with two vblanks", trace().replace("sys_ioctl", "sys_other", 100).replace("sys_other", "sys_ioctl", 99),
       "2 vblank events")
broken("a latch without a new commit", without(trace(), ": commit:"), "no commit brought one")
broken("a commit without its send", without(trace(), "sys_sendmsg"), "no send of its own")
broken("no client known", trace(header=False), "no client's send")
broken("the client's sends are on another socket", trace(send_fd=7), "no client's send")
broken("no flip at all", trace().replace("sys_ioctl", "sys_read"), "no page-flip")
broken("the uprobe on advance never fires", trace().replace("latched:", "other:"), "never answered true")
broken("no commit", trace().replace(": commit:", ": other:"), "no frame was committed")
broken("a buffer that is read wrong", "\n".join(
    row.replace("buf=0x1", f"buf=0x{i + 1}") for i, row in enumerate(trace().split("\n"))), "not being read")
broken("events dropped by the kernel", trace().replace("# lost 0", "# lost 12"), "holes")
broken("another file", "hello\n", "no header")

ss = """u_str LISTEN 0 128 /run/ruya-wayland/.staging/ruya-p5 20939 * 0 users:(("ruya-shell",pid=2280,fd=48))
u_str ESTAB 0 0 /run/ruya-wayland/.staging/ruya-p5 500 * 501 users:(("ruya-shell",pid=2280,fd=60))
u_str ESTAB 0 0 * 501 * 500 users:(("supertuxkart",pid=900,fd=5),("supertuxkart",pid=900,fd=9))
u_str ESTAB 0 0 /run/user/972/ruya-0 600 * 601 users:(("ruya-shell",pid=2280,fd=61))
u_str ESTAB 0 0 * 601 * 600 users:(("xwayland-satell",pid=950,fd=7))
u_str ESTAB 0 0 /run/ruya-pulse/ruya-p5/native 700 * 701 users:(("pipewire",pid=11,fd=3))
u_str ESTAB 0 0 * 701 * 700 users:(("supertuxkart",pid=900,fd=30))
"""
got = lat.clients(ss)
check("the Wayland clients of ruya-shell, their sockets only",
      got == {900: ("supertuxkart", {5, 9}), 950: ("xwayland-satell", {7})}, got)


# A sandbox without network has its own network namespace, and only its socket list holds its Wayland socket.
spaces = {1: "net:[1]", 5: "net:[1]", 9: "net:[2]", 11: None}
host = "".join(row + "\n" for row in ss.splitlines() if "xwayland" not in row and "601" not in row)
sandbox = """u_str ESTAB 0 0 /run/ruya-wayland/.staging/ruya-p5 800 * 801 users:(("ruya-shell",pid=2280,fd=76))
u_str ESTAB 0 0 * 801 * 800 users:(("SuperMarioWorld",pid=19979,fd=14))
"""
asked = []
listed = lat.unix_sockets([1, 5, 9, 11], spaces.get, lambda pid: asked.append(pid) or {1: host, 9: sandbox}[pid])
got = lat.clients(listed)
check("a game in its own network namespace is found, each namespace read once",
      asked == [1, 9] and got == {900: ("supertuxkart", {5, 9}), 19979: ("SuperMarioWorld", {14})}, (asked, got))

alive = {1: "net:[1]", 5: "net:[1]"}


def ends_first(pid):
    if pid == 1:
        del alive[1]
        raise lat.subprocess.CalledProcessError(1, "nsenter")
    return host


check("a process that ends while it is asked: the next one of its namespace answers",
      lat.unix_sockets([1, 5], alive.get, ends_first) == host)

with open(os.path.join(here, "test-dell-frame-latency.trace"), encoding="utf-8") as f:
    recorded = f.read()
r = lat.analyze(recorded, skip=0.05)
check("the recorded trace: 60 Hz, none missed, its game named",
      r["flips"] == 14 and r["new"] == 14 and r["missed"] == 0 and r["buffers"] == 3 and r["sender"] == "supertuxkart", r)
check("the recorded trace: 48.6 ms on screen, two refreshes of them after the latch",
      near(r["age_on_screen"]["mean"], 48.6) and near(r["latch_to_screen"]["mean"], 32.6), r)
try:
    lat.analyze(without(recorded, ": commit:", 8), skip=0.05)
    check("the recorded trace without one commit is an error", False)
except lat.Broken as e:
    check("the recorded trace without one commit is an error", "no commit brought one" in str(e), e)


def elf():
    """A 64-bit ELF with one load segment (vaddr 0x1000 at offset 0x200) and one dynamic symbol."""
    strings = b"\0_Zsym\0"
    syms = bytes(24) + struct.pack("<IBBHQQ", 1, 0x12, 0, 1, 0x1040, 8)
    phoff, stroff, symoff, shoff = 64, 0x100, 0x120, 0x180
    head = bytearray(b"\x7fELF\x02\x01\x01" + bytes(9))
    head += struct.pack("<HHIQQQIHHHHHH", 3, 62, 1, 0, phoff, shoff, 0, 64, 56, 1, 64, 3, 0)
    data = bytearray(shoff + 3 * 64)
    data[:64] = head
    data[phoff:phoff + 56] = struct.pack("<IIQQQQQQ", 1, 5, 0x200, 0x1000, 0x1000, 0x1000, 0x1000, 0x1000)
    data[stroff:stroff + len(strings)] = strings
    data[symoff:symoff + len(syms)] = syms
    data[shoff + 64:shoff + 128] = struct.pack("<IIQQQQIIQQ", 0, 11, 0, 0, symoff, len(syms), 2, 1, 8, 24)
    data[shoff + 128:shoff + 192] = struct.pack("<IIQQQQIIQQ", 0, 3, 0, 0, stroff, len(strings), 0, 0, 1, 0)
    return bytes(data)


got = lat.symbol_offsets(elf(), ["_Zsym"])
check("a uprobe offset is the symbol's place in the file", got == {"_Zsym": 0x240}, got)
try:
    lat.symbol_offsets(elf(), ["_Zmissing"])
    check("a missing symbol is an error", False)
except lat.Broken as e:
    check("a missing symbol is an error", "_Zmissing" in str(e), e)

sys.exit(1 if failed else 0)
