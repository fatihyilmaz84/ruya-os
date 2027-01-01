#!/usr/bin/env python3
"""Which game frame each flip holds, and how old it is when shown (RUY-2558, ADR-075 step 1). Driven by
scripts/dell-frame-latency.sh.

  dell-frame-latency.py record <seconds>   as root on the console: traces what is running and prints the
                                           trace with a few "#" header lines
  dell-frame-latency.py analyze <trace>    the figures (host or console); exit 1 on a broken chain
  dell-frame-latency.py cleanup            removes the probes and the trace instance a killed run left

The chain of one frame, each link "observed" (an event of its own) or "reasoned" (from the code):
  1 send    sys_enter_sendmsg of the Wayland client on its socket to ruya-shell            observed
  2 commit  uprobe on QWaylandView::bufferCommitted: the shell takes the buffer as the     observed; that the
            view's next one (GUI thread), with the buffer it holds: a frame is a commit    latest send before
            whose buffer differs from the view's last one                                  it carried it: reasoned
  3 latch   uprobe and uretprobe on QWaylandView::advance, true: the view makes its next  observed; that it takes
            buffer current (render thread, in sync)                                        the latest commit:
                                                                                           reasoned (Qt source)
  4 flip    the DRM page-flip ioctl of that same thread                                    observed; that it draws
                                                                                           that latch: reasoned
                                                                                           (sync, render, swap in
                                                                                           one thread)
  5 screen  drm_vblank_event_delivered, the one event between this flip and the next       observed; that it is
                                                                                           this flip's: reasoned
                                                                                           (one flip in flight)
An age is from the send to the vblank: the start of scanout, not the moment a line in the middle lights.
"""
import bisect
import os
import re
import signal
import struct
import subprocess
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # `python -I` leaves it out
from vm_stats import rank  # noqa: E402

GROUP = "ruya_lat"
TRACEFS = "/sys/kernel/tracing"
LIBRARY = "/usr/lib64/libQt6WaylandCompositor.so.6"
ADVANCE = "_ZN12QWaylandView7advanceEv"
COMMITTED = "_ZN12QWaylandView15bufferCommittedERK17QWaylandBufferRefRK7QRegion"
PAGE_FLIP = 0xc01864b0      # DRM_IOCTL_MODE_PAGE_FLIP
SKIP_S = 1.0                # the first second of a trace has gaps (RUY-783, cause not known)
SEND_WINDOW_S = 0.050       # a commit whose client sent nothing this long before it has no send
SENDER_SHARE = 0.9          # the sender of the game's surface sends before at least this share of its commits
MAX_BUFFERS = 16
HEADER = "# ruya frame latency trace 1"


class Broken(Exception):
    """The chain from a frame to the screen does not hold: no figures."""


# --- the console: who the clients are, where the symbols are, the trace ---------------------------------

def clients(ss_text):
    """`ss -xpn` to {pid: (name, {fds})} of the processes on the other end of ruya-shell's Wayland sockets."""
    rows, wanted = {}, set()
    for line in ss_text.splitlines():
        cols = line.split()
        if len(cols) < 8 or not cols[0].startswith("u_"):
            continue
        path, inode, peer = cols[4], cols[5], cols[7]
        users = re.findall(r'\("([^"]*)",pid=(\d+),fd=(\d+)\)', line)
        rows[inode] = users
        wayland = "/ruya-wayland/" in path or re.search(r"/run/user/\d+/ruya-\d+$", path)
        if wayland and any(name == "ruya-shell" for name, _, _ in users):
            wanted.add(peer)
    found = {}
    for inode in wanted:
        for name, pid, fd in rows.get(inode, []):
            if name != "ruya-shell":
                found.setdefault(int(pid), (name, set()))[1].add(int(fd))
    return found


def unix_sockets(pids, namespace, ss):
    """The socket lists of every network namespace: a sandbox without network has its own, and only there are
    both ends of its Wayland socket listed (RUY-2558, a .play game on the Dell)."""
    seen = {}
    for pid in pids:
        ns = namespace(pid)
        if ns and ns not in seen:
            try:
                seen[ns] = ss(pid)
            except subprocess.CalledProcessError:
                if namespace(pid):      # still there: a real failure
                    raise               # else it just ended, and the next one of its namespace is asked
    return "".join(seen.values())


def net_namespace(pid):
    try:
        return os.readlink(f"/proc/{pid}/ns/net")
    except OSError:     # gone, or a kernel thread
        return None


def ss_in(pid):
    return subprocess.run(["nsenter", f"--net=/proc/{pid}/ns/net", "ss", "-xpn"], capture_output=True, text=True,
                          check=True).stdout


def symbol_offsets(data, names):
    """The file offsets of dynamic symbols of a 64-bit little-endian ELF, for uprobes."""
    if data[:6] != b"\x7fELF\x02\x01":
        raise Broken("not a 64-bit ELF file")
    shoff, = struct.unpack_from("<Q", data, 40)
    shent, shnum = struct.unpack_from("<HH", data, 58)
    sections = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shent) for i in range(shnum)]
    phoff, = struct.unpack_from("<Q", data, 32)
    phent, phnum = struct.unpack_from("<HH", data, 54)
    loads = [p for p in (struct.unpack_from("<IIQQQQQQ", data, phoff + i * phent) for i in range(phnum)) if p[0] == 1]
    found = {}
    for sec in sections:
        if sec[1] != 11:    # SHT_DYNSYM
            continue
        strings = sections[sec[6]][4]
        for at in range(sec[4], sec[4] + sec[5], 24):
            name_at, _, _, shndx, value, _ = struct.unpack_from("<IBBHQQ", data, at)
            name = data[strings + name_at:data.index(b"\0", strings + name_at)].decode()
            if name in names and shndx:
                for p in loads:     # (type, flags, offset, vaddr, paddr, filesz, memsz, align)
                    if p[3] <= value < p[3] + p[5]:
                        found[name] = value - p[3] + p[2]
    missing = [n for n in names if n not in found]
    if missing:
        raise Broken(f"no symbol {', '.join(missing)} in the library: a uprobe is not possible")
    return found


def put(path, text, append=False):
    """One write to a tracefs file. Appending must not truncate (uprobe_events holds others' probes) and must
    not seek (tracefs refuses it, so no open(path, "a"))."""
    fd = os.open(path, os.O_WRONLY | (os.O_APPEND if append else os.O_TRUNC))
    try:
        os.write(fd, text.encode())
    finally:
        os.close(fd)


def cleanup():
    """Turns the instance off, removes it and the probes. Safe to call when nothing is there."""
    t = TRACEFS
    inst = f"{t}/instances/{GROUP}"
    if os.path.isdir(inst):
        put(f"{inst}/tracing_on", "0")
        put(f"{inst}/events/enable", "0")
        os.rmdir(inst)
    with open(f"{t}/uprobe_events") as f:
        defined = re.findall(rf"^[pr]\d*:{GROUP}/(\w+)", f.read(), re.M)
    for name in defined:
        put(f"{t}/uprobe_events", f"-:{GROUP}/{name}\n", append=True)


def threads(pid):
    try:
        return sorted(int(t) for t in os.listdir(f"/proc/{pid}/task"))
    except FileNotFoundError:
        return []


def record(seconds):
    t = TRACEFS
    inst = f"{t}/instances/{GROUP}"
    with open(f"{t}/uprobe_events") as f:
        if os.path.isdir(inst) or f"{GROUP}/" in f.read():
            raise Broken("a trace runs now, or a killed one left its probes (dell-frame-latency.py cleanup)")
    lib = os.path.realpath(LIBRARY)
    with open(lib, "rb") as f:
        offs = symbol_offsets(f.read(), [ADVANCE, COMMITTED])
    found = clients(unix_sockets([p for p in os.listdir("/proc") if p.isdigit()], net_namespace, ss_in))
    before = {pid: threads(pid) for pid in found}

    def stop(signum, frame):
        raise SystemExit(128 + signum)
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGPIPE):
        signal.signal(s, stop)
    try:
        # buf: QWaylandBufferRef (%si) is one pointer to its private, whose one member is the client buffer
        for kind, name, symbol, args in (("p", "commit", COMMITTED, "view=%di:x64 buf=+0(+0(%si)):x64"),
                                         ("p", "advance", ADVANCE, "view=%di:x64"),
                                         ("r", "latched", ADVANCE, "ok=$retval:u8")):
            try:
                put(f"{t}/uprobe_events", f"{kind}:{GROUP}/{name} {lib}:0x{offs[symbol]:x} {args}\n", append=True)
            except OSError as e:
                raise Broken(f"the kernel refused the uprobe {name} on {lib} ({e}; lockdown?)")
        os.mkdir(inst)
        put(f"{inst}/trace_clock", "mono")
        put(f"{inst}/buffer_size_kb", "4096")
        fds = sorted({fd for _, owned in found.values() for fd in owned})
        if fds:     # by fd only: the analysis keeps the clients' own threads
            put(f"{inst}/events/syscalls/sys_enter_sendmsg/filter", " || ".join(f"fd == {fd}" for fd in fds))
            put(f"{inst}/events/syscalls/sys_enter_sendmsg/enable", "1")
        put(f"{inst}/events/syscalls/sys_enter_ioctl/filter", f"cmd == {PAGE_FLIP:#x}")
        put(f"{inst}/events/syscalls/sys_enter_ioctl/enable", "1")
        put(f"{inst}/events/drm/drm_vblank_event_delivered/enable", "1")
        put(f"{inst}/events/{GROUP}/enable", "1")
        put(f"{inst}/tracing_on", "1")
        time.sleep(seconds)
        put(f"{inst}/tracing_on", "0")
        lost = 0
        for cpu in os.listdir(f"{inst}/per_cpu"):
            with open(f"{inst}/per_cpu/{cpu}/stats") as f:
                lost += sum(int(n) for n in re.findall(r"^(?:overrun|commit overrun|dropped events): (\d+)", f.read(), re.M))
        with open(f"{inst}/trace") as f:
            trace = f.read()
    finally:
        for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGPIPE):
            signal.signal(s, signal.SIG_IGN)
        cleanup()
    print(HEADER)
    print(f"# lost {lost}")
    for pid, (name, owned) in sorted(found.items()):
        tids = sorted(set(before[pid]) | set(threads(pid)))
        print(f"# client pid={pid} name={name.replace(' ', '_')} fds={','.join(map(str, sorted(owned)))} "
              f"tids={','.join(map(str, tids))}")
    sys.stdout.write("".join(line for line in trace.splitlines(True) if not line.startswith("#")))


# --- the figures --------------------------------------------------------------------------------------

EVENT = re.compile(r"^\s*.*?-(\d+)\s+(?:\([^)]*\)\s+)?\[\d+\]\s+\S+\s+(\d+\.\d+): (\w+):?(.*)$")


def parse(text):
    """The trace to (clients, events): events are (time, tid, kind, value), in time order."""
    if not text.startswith(HEADER):
        raise Broken("not a trace of this script (no header line)")
    who, events = {}, []
    for line in text.splitlines():
        if line.startswith("#"):
            lost = re.match(r"# lost (\d+)", line)
            if lost and int(lost.group(1)):
                raise Broken(f"the kernel dropped {lost.group(1)} events: the trace has holes")
            c = re.match(r"# client pid=(\d+) name=(\S+) fds=([\d,]+) tids=([\d,]+)", line)
            if c:
                who[int(c.group(1))] = (c.group(2), {int(f) for f in c.group(3).split(",")},
                                        {int(i) for i in c.group(4).split(",")})
            continue
        if "LOST" in line:
            raise Broken(f"the trace has a hole: {line.strip()}")
        m = EVENT.match(line)
        if not m:
            continue
        tid, t, name, rest = int(m.group(1)), float(m.group(2)), m.group(3), m.group(4)
        if name == "sys_sendmsg":
            fd = re.search(r"fd: (\w+)", rest)
            events.append((t, tid, "send", int(fd.group(1), 0)))
        elif name == "sys_ioctl":
            if int(re.search(r"cmd: (\w+)", rest).group(1), 0) == PAGE_FLIP:
                events.append((t, tid, "flip", None))
        elif name == "drm_vblank_event_delivered":
            v = re.search(r"crtc=(-?\d+), seq=(\d+)", rest)
            events.append((t, tid, "vblank", (int(v.group(1)), int(v.group(2)))))
        elif name == "commit":
            v = re.search(r"view=(\w+) buf=(\S+)", rest)
            events.append((t, tid, name, (v.group(1), v.group(2))))
        elif name == "advance":
            events.append((t, tid, name, re.search(r"view=(\w+)", rest).group(1)))
        elif name == "latched":
            events.append((t, tid, "latched", int(re.search(r"ok=(\w+)", rest).group(1), 0) & 1))
    events.sort(key=lambda e: e[0])
    return who, events


def latest(times, t):
    """The last of the sorted times that is not after t, or None."""
    at = bisect.bisect_right(times, t)
    return times[at - 1] if at else None


def sender(who, events, commits):
    """The client whose sends precede the game surface's commits: (pid, name, sorted send times, share)."""
    best = None
    for pid, (name, fds, tids) in who.items():
        sends = [t for t, tid, kind, fd in events if kind == "send" and tid in tids and fd in fds]
        with_send, delays = 0, []
        for c in commits:
            s = latest(sends, c)
            if s is not None and c - s <= SEND_WINDOW_S:
                with_send += 1
                delays.append(c - s)
        if not with_send:
            continue
        key = (with_send / len(commits), -sorted(delays)[len(delays) // 2])
        if best is None or key > best[0]:
            best = (key, pid, name, sends)
    if best is None or best[0][0] < SENDER_SHARE:
        share = 0 if best is None else best[0][0]
        raise Broken(f"no client's send precedes the game surface's commits ({share:.0%} at best)")
    return best[1], best[2], best[3], best[0][0]


def analyze(text, skip=SKIP_S):
    who, events = parse(text)
    if not events:
        raise Broken("the trace has no events")
    start = events[0][0] + skip
    commits, buffers, last = {}, {}, {}    # view: the times of its frames, its buffers, its last buffer
    for t, _, kind, value in events:
        if kind == "commit":
            view, buf = value
            commits.setdefault(view, [])
            if buf != last.get(view) and buf != "0x0":
                commits[view].append(t)
                buffers.setdefault(view, set()).add(buf)
            last[view] = buf
    if not any(commits.values()):
        raise Broken("no frame was committed (nothing runs, or the game is frozen: the Hub pauses it)")
    view = max(commits, key=lambda v: len(commits[v]))
    game = commits[view]
    if len(buffers[view]) > MAX_BUFFERS:    # a swapchain has a few; many: buf= does not read the buffer
        raise Broken(f"{len(buffers[view])} different buffers on one surface: the buffer is not being read")

    flips, vblanks = [], []     # flips: [time, advance time of the newest latch it draws, or None]
    pending, latch = {}, {}     # per thread
    for t, tid, kind, value in events:
        if kind == "advance":
            pending[tid] = (t, value)
        elif kind == "latched":
            entry = pending.pop(tid, None)
            if value and entry and entry[1] == view:
                latch[tid] = entry[0]
        elif kind == "flip":
            flips.append([t, latch.pop(tid, None)])
        elif kind == "vblank":
            vblanks.append((t, value))
    if not flips:
        raise Broken("no page-flip ioctl: the shell draws nothing, or flips another way")
    if not any(f[1] for f in flips):
        raise Broken("no frame of the game was latched (QWaylandView::advance never answered true)")

    frames = []     # per flip from the first that holds a known frame: (flip, latch, send, commit, vblank, seq, crtc, new)
    held = None     # (send, commit, latch) of the picture on screen
    pid, name, sends, share = sender(who, events, [c for c in game if c >= start] or game)
    v = 0
    for i, (t, advanced) in enumerate(flips):
        upto = flips[i + 1][0] if i + 1 < len(flips) else float("inf")
        while v < len(vblanks) and vblanks[v][0] < t:
            v += 1
        mine = []
        while v < len(vblanks) and vblanks[v][0] < upto:
            mine.append(vblanks[v])
            v += 1
        new = False
        if advanced is not None:
            commit = latest(game, advanced)
            if commit is None:
                if t >= start:
                    raise Broken(f"a latched frame at {advanced:.6f} has no commit in the trace")
            else:
                send = latest(sends, commit)
                earlier = latest(game, commit - 1e-9)     # the send of the frame before is not this one's
                if send is None or commit - send > SEND_WINDOW_S or (earlier and send == latest(sends, earlier)):
                    if t >= start:
                        raise Broken(f"the commit at {commit:.6f} has no send of its own from {name} before it")
                else:
                    new = held is None or held[1] != commit
                    if not new and t >= start:
                        raise Broken(f"a new frame was latched at {advanced:.6f}, but no commit brought one")
                    held = (send, commit, advanced)
        if t < start:
            continue
        if not mine and i == len(flips) - 1:
            break       # the trace ended before it reached the screen
        if len(mine) != 1:
            raise Broken(f"the flip at {t:.6f} has {len(mine)} vblank events before the next one, not 1")
        if held is None:
            raise Broken(f"the flip at {t:.6f} holds no frame the trace saw")
        when, (crtc, seq) = mine[0]
        frames.append((t, held[2], held[0], held[1], when, seq, crtc, new))

    if len(frames) < 10:
        raise Broken(f"only {len(frames)} flips after the first {skip} s")
    if len({f[6] for f in frames}) != 1:
        raise Broken("flips on more than one screen (crtc)")
    steps = [(b[5] - a[5], b[4] - a[4]) for a, b in zip(frames, frames[1:])]
    if any(n < 1 for n, _ in steps):
        raise Broken("the vblank sequence does not rise from flip to flip")
    periods = sorted(dt / n for n, dt in steps)
    period = periods[len(periods) // 2]
    fresh = [f for f in frames if f[7]]
    if not fresh:
        raise Broken("no flip after the first second holds a new frame")
    span = frames[-1][4] - frames[0][4]
    shown = {f[3] for f in fresh}
    committed = [c for c in game if fresh[0][3] <= c <= fresh[-1][3]]

    def ms(values):
        s = sorted(x * 1000 for x in values)
        return {"mean": sum(s) / len(s), "p95": rank(s, 0.95), "max": s[-1]}

    return {
        "sender": name, "sender_pid": pid, "sender_share": share,
        "seconds": span, "flips": len(frames), "new": len(fresh), "repeats": len(frames) - len(fresh),
        "missed": sum(n - 1 for n, _ in steps),
        "never_shown": len(committed) - len(shown),
        "flips_per_s": (len(frames) - 1) / span,
        "commits_per_s": (len(committed) - 1) / (committed[-1] - committed[0]) if len(committed) > 1 else 0.0,
        "period_ms": period * 1000,
        "other_views": len(commits) - 1, "buffers": len(buffers[view]),
        "send_to_commit": ms(f[3] - f[2] for f in fresh),
        "commit_to_latch": ms(f[1] - f[3] for f in fresh),
        "latch_to_flip_call": ms(f[0] - f[1] for f in fresh),
        "age_at_flip_call": ms(f[0] - f[2] for f in fresh),
        "latch_to_screen": ms(f[4] - f[1] for f in fresh),
        "age_on_screen": ms(f[4] - f[2] for f in fresh),
        "age_every_flip": ms(f[4] - f[2] for f in frames),
    }


def report(r):
    def line(label, key, extra=""):
        v = r[key]
        return f"  {label:<34} mean {v['mean']:6.1f}  p95 {v['p95']:6.1f}  max {v['max']:6.1f} ms{extra}"
    refreshes = r["latch_to_screen"]["mean"] / r["period_ms"]
    out = [f"sender {r['sender']} (pid {r['sender_pid']}), a send before {r['sender_share']:.0%} of the commits",
           f"{r['seconds']:.1f} s after the first second, refresh {r['period_ms']:.2f} ms: {r['flips_per_s']:.1f} flips/s, "
           f"{r['commits_per_s']:.1f} frames/s committed in {r['buffers']} buffers",
           f"{r['flips']} flips: {r['new']} with a new frame, {r['repeats']} repeat one; missed flips {r['missed']} "
           f"(refreshes without one: a game slower than the screen has many); frames never shown {r['never_shown']}",
           line("age on screen (send to vblank)", "age_on_screen"),
           line("age on screen, every flip", "age_every_flip"),
           line("age at the flip call", "age_at_flip_call"),
           line("latch to screen", "latch_to_screen", f"  = {refreshes:.2f} refreshes"),
           line("  send to commit (link reasoned)", "send_to_commit"),
           line("  commit to latch", "commit_to_latch"),
           line("  latch to flip call", "latch_to_flip_call")]
    if r["sender"].lower().startswith("xwayland"):   # ss cuts the name at 15 characters
        out.append("  an X11 game: the age starts at this process's send, not at the game's")
    if r["other_views"]:
        out.append(f"  {r['other_views']} other surface view(s) committed too and are not counted")
    return "\n".join(out)


def main(argv):
    try:
        if len(argv) == 2 and argv[0] == "record":
            record(float(argv[1]))
        elif len(argv) == 2 and argv[0] == "analyze":
            with open(argv[1], encoding="utf-8", errors="replace") as f:
                print(report(analyze(f.read())))
        elif argv == ["cleanup"]:
            cleanup()
        else:
            print("usage: dell-frame-latency.py record <seconds> | analyze <trace> | cleanup")
            return 2
    except Broken as e:
        print(f"BROKEN CHAIN: {e}" if argv[0] == "analyze" else f"NOT RUN: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
