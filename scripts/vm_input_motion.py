"""Motion and touch of a physical pad on the virtual DualSense (RUY-2332, 06-input.md section 5.5): the step
`motion` of vm-input-probe.py (vm-input-check.sh match runs it), and what dell-motion-latency.py shares with it.

A stand-in DualSense that root vouches for (vm_uhid_pad.py) plays the physical pad; ruya-inputd runs with
RUYA_MATCH_PADS=1 from a drop-in in /run meanwhile and is restarted without it at the end. `check` judges;
everything it knows of the machine comes through a Console, which test-vm-input-motion.py replaces. The shell and
the compositor must be stopped: the check sets the route itself. Copy this file next to vm-input-probe.py.
"""
import contextlib
import fcntl
import os
import select
import signal
import struct
import subprocess
import time

NAME = "RuyaOS Check Motion Pad"
PHYS = "vm-check/motion"
MAC = "02:52:59:23:32:01"
OUR_PHYS = "ruya-input/pad1"
DROP_IN = "/run/systemd/system/ruya-inputd.service.d/90-check-match-pads.conf"
INSTANCE = "vm-check-motion"

EV_SYN, EV_ABS, EV_MSC, MSC_TIMESTAMP, BTN_LEFT, ABS_MT_TRACKING_ID = 0, 3, 4, 5, 0x110, 0x39
KEY_BYTES = 96

# What the stand-in is told, and what every node then has to say: one g is 8192, one degree a second 1024.
GYRO, ACCEL = (100, -50, 7), (4096, 8192, -2048)
TURNED = [*ACCEL, *(g * 1024 for g in GYRO)]
REST = [0, 8192, 0, 0, 0, 0]
FINGERS = [(100, 200), (1919, 1079)]
UNTOUCHED = ([None, None], False)


STOPS = [getattr(signal, name) for name in ("SIGINT", "SIGTERM", "SIGHUP") if hasattr(signal, name)]


@contextlib.contextmanager
def putting_back():
    """Gives the block a list for the steps that undo what it does; they run last first when it is over, however it
    ends, and each also when another fails (it raises or returns False). A stop signal ends the block like an error;
    once the steps run it is ignored, by the programs they start too."""
    undo, over = [], False

    def stop(number, _frame):
        nonlocal over
        # Raised once: a second one would end the way out of the block before the steps.
        if not over:
            over = True
            raise SystemExit(f"FAIL: interrupted by signal {number}")

    before = [(s, signal.signal(s, stop)) for s in STOPS]
    failed = []
    try:
        try:
            yield undo
        finally:
            over = True
    finally:
        for s in STOPS:
            signal.signal(s, signal.SIG_IGN)
        for step in reversed(undo):
            try:
                if step() is False:
                    failed.append("a step says no")
            except Exception as err:  # noqa: BLE001 - the other steps still have to run
                failed.append(repr(err))
        for s, handler in before:
            signal.signal(s, handler)
        if failed:
            raise SystemExit(f"FAIL: not everything was put back: {'; '.join(failed)}")


class Console:
    """The machine: a stand-in as the physical pad, ruya-inputd's route, and both pads' nodes."""

    def __init__(self, probe, profile, period=0.01, each=None):
        self.probe, self.profile = probe, profile
        self.bus = probe.Bus()
        self.make = lambda: probe.uhid_stand_in(PHYS, MAC, name=NAME, period=period, each=each)
        self.plug()

    def plug(self):
        self.stand_in = self.make()
        self.pad = self.stand_in.pad

    def unplug(self):
        """Whether ruya-inputd has seen the pad go."""
        self.pull()

        def gone():
            rows = self.probe.devices()
            return rows is not None and all(d.get("name") != NAME for d in rows)
        return self.probe.wait_for(gone, 5)

    def pull(self):
        stand_in, self.stand_in = self.stand_in, None
        if stand_in:
            stand_in.close()

    def close(self):
        self.pull()
        self.bus.close()

    def restart(self, matched):
        """ruya-inputd again, with matched pads or as the image has it; whether it answers."""
        if matched:
            os.makedirs(os.path.dirname(DROP_IN), exist_ok=True)
            with open(DROP_IN, "w") as f:
                f.write("[Service]\nEnvironment=RUYA_MATCH_PADS=1\n")
        else:
            with contextlib.suppress(FileNotFoundError):
                os.unlink(DROP_IN)
        subprocess.run(["systemctl", "daemon-reload"], check=True)
        subprocess.run(["systemctl", "restart", "ruya-inputd"], check=True)
        return self.probe.wait_for(lambda: self.probe.devices() is not None, 10)

    def seat(self):
        """The profile signs in and the stand-in is its player 1."""
        said = self.set_route("shell", "", "")
        return self.probe.join_by_name(self.bus, NAME, self.profile, 10)[0] if said == "ok" else said

    def set_route(self, route, instance, app):
        p = self.probe
        return self.bus.call(p.SVC, p.PATH, p.IFC, "SetRoute", [route, instance, app, self.profile])

    def route(self, route):
        """`app` or `overlay` over the check's one app; for `app` also until its pad is ready."""
        said = self.set_route(route, INSTANCE, self.probe.VM_CHECK_APP)
        if said == "ok" and route == "app":
            ready = lambda: any(d.get("name") == NAME and d.get("routed") for d in (self.probe.devices() or []))
            return "ok" if self.probe.wait_for(ready, 5) else "the pad is not ready"
        return said

    def nodes(self, ours):
        """The motion and touchpad nodes of our pad, or of the stand-in; None where there are none."""
        import vm_uhid_pad
        found = [n for hid in vm_uhid_pad.hid_devices(OUR_PHYS if ours else PHYS) for n in vm_uhid_pad.nodes_of(hid)]
        named = [next((node for node, name in found if name.endswith(end) and "/event" in node), None)
                 for end in ("Motion Sensors", "Touchpad")]
        return named if all(named) else None

    def motion(self, node):
        """Acceleration and turn rate, x y z each, as the node has them now."""
        with open(node, "rb", buffering=0) as f:
            return [self.probe.eviocgabs(f.fileno(), code)[0] for code in range(6)]

    def touch(self, node):
        """The position of the finger in each of the two slots (None: none), and whether the click is down."""
        with open(node, "rb", buffering=0) as f:
            slots = [mt_slots(self.probe, f.fileno(), code) for code in (ABS_MT_TRACKING_ID, 0x35, 0x36)]
            keys = bytearray(KEY_BYTES)
            fcntl.ioctl(f.fileno(), self.probe.ioc_read(0x18, KEY_BYTES), keys)
        fingers = [(x, y) if tracking >= 0 else None for tracking, x, y in zip(*slots)]
        return fingers, bool(keys[BTN_LEFT // 8] >> BTN_LEFT % 8 & 1)

    def frames(self, nodes, seconds):
        """For each node the frames of the next `seconds`: (when, the pad's clock or None, {axis: value})."""
        return read_frames(self.probe, nodes, time.monotonic() + seconds)

    def service_pid(self):
        return subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "ruya-inputd"],
                              capture_output=True, text=True).stdout.strip()

    def reads(self, node):
        """Whether ruya-inputd has the node open."""
        return self.probe.holds_open(self.service_pid(), node)

    def load(self):
        """How many threads and open descriptors ruya-inputd has."""
        pid = self.service_pid()
        return tuple(len(os.listdir(f"/proc/{pid}/{kind}")) for kind in ("task", "fd"))

    def close_to_service(self, node):
        """Takes ruya-input's entry away, as before udev has seen the node."""
        subprocess.run(["setfacl", "-x", "u:ruya-input", node], check=True)

    def udev(self, node):
        subprocess.run(["udevadm", "trigger", "--action=change", f"--name-match={node}"], check=True)

    def within(self, seconds, fn):
        return self.probe.wait_for(fn, seconds)

    def sleep(self, seconds):
        time.sleep(seconds)


def mt_slots(probe, fd, code):
    buf = bytearray(struct.pack("3i", code, 0, 0))
    fcntl.ioctl(fd, probe.ioc_read(0x0A, len(buf)), buf)
    return struct.unpack("3i", bytes(buf))[1:]


def read_frames(probe, nodes, end):
    fds = [os.open(n, os.O_RDONLY | os.O_NONBLOCK) for n in nodes]
    out, open_frames = [[] for _ in nodes], [{"axes": {}, "clock": None} for _ in nodes]
    try:
        while (left := end - time.monotonic()) > 0:
            for fd in select.select(fds, [], [], left)[0]:
                i, data = fds.index(fd), os.read(fd, probe.EVENT.size * 256)
                for sec, usec, kind, code, value in probe.EVENT.iter_unpack(data):
                    frame = open_frames[i]
                    if kind == EV_ABS:
                        frame["axes"][code] = value
                    elif kind == EV_MSC and code == MSC_TIMESTAMP:
                        frame["clock"] = value & 0xFFFFFFFF
                    elif kind == EV_SYN and code == 0:
                        out[i].append((sec + usec / 1e6, frame["clock"], frame["axes"]))
                        open_frames[i] = {"axes": {}, "clock": None}
    finally:
        for fd in fds:
            os.close(fd)
    return out


def steps(clocks):
    """How far the pad's clock goes from each to the next, in microseconds; a step back is one of over an hour."""
    return [(b - a) & 0xFFFFFFFF for a, b in zip(clocks, clocks[1:])]


def check(c, expect):
    """Runs the step on the console `c`; `expect(cond, good, wrong)` prints one line."""
    if not expect(c.restart(True), "ruya-inputd runs with matched pads", "ruya-inputd does not answer after its restart"):
        return
    said = c.seat()
    if not expect(said == "ok", "the stand-in is player 1", f"the stand-in could not be seated: {said}"):
        return
    theirs = c.nodes(ours=False)
    if not expect(theirs, f"the stand-in has a motion node and a touchpad: {theirs}", "the stand-in has no motion node or touchpad"):
        return
    expect(not any(map(c.reads, theirs)), "outside a game ruya-inputd reads no sensors", "ruya-inputd reads the sensors outside a game")
    c.pad.gyro, c.pad.accel, c.pad.touches = GYRO, ACCEL, [None, None]
    said = c.route("app")
    ours = c.nodes(ours=True)
    if not expect(said == "ok" and ours, f"the game has a DualSense with both nodes: {ours}", f"no virtual DualSense: {said}, {ours}"):
        return

    def shows(want, seconds=3):
        return c.within(seconds, lambda: c.motion(ours[0]) == want)

    def touched(want):
        return c.within(3, lambda: c.touch(ours[1]) == want)

    expect(shows(TURNED), f"our motion node says what the pad's does: {TURNED}",
           f"our motion node says {c.motion(ours[0])}, the pad's {c.motion(theirs[0])}, not {TURNED}")
    c.pad.touches = list(FINGERS)
    c.pad.set_button("touchpad", True)
    expect(touched((FINGERS, True)), f"our touchpad has both fingers {FINGERS} and the click",
           f"our touchpad says {c.touch(ours[1])}, the pad's {c.touch(theirs[1])}")
    expect(all(map(c.reads, theirs)), "ruya-inputd reads both nodes in a game", "a touch arrived, but ruya-inputd holds not both nodes open")

    pads, games = c.frames([theirs[0], ours[0]], 1)
    clocks = [clock for _, clock, _ in games]
    expect(len(pads) >= 50 and abs(len(pads) - len(games)) <= 3, f"one report for each of the pad's ({len(games)} for {len(pads)} in 1 s)",
           f"{len(games)} reports for {len(pads)} of the pad in 1 s")
    if expect(len(clocks) > 1 and None not in clocks, "each frame has the pad's time", f"frames without a time: {clocks[:5]}"):
        real = (games[-1][0] - games[0][0]) * 1e6
        went = steps(clocks)
        expect(max(went) < 1e6 and 0.8 * real < sum(went) < 1.2 * real, f"its clock goes on as time does ({sum(went) / 1e3:.0f} ms in {real / 1e3:.0f} ms)",
               f"its clock went {sum(went)} us in {real:.0f} us, the longest step {max(went)}")

    said = c.route("overlay")
    expect(said == "ok" and shows(REST) and touched(UNTOUCHED), "held: the pad lies still and nobody touches it",
           f"held ({said}): {c.motion(ours[0])}, {c.touch(ours[1])}")
    quiet = c.frames(ours, 1)
    expect(not any(quiet), "held: silence, also while the player moves the pad", f"held: {[len(q) for q in quiet]} frames in 1 s")
    expect(not any(map(c.reads, theirs)), "held: ruya-inputd has closed the pad's sensors", "held: ruya-inputd still reads the pad's sensors")

    said = c.route("app")
    expect(said == "ok" and shows(TURNED), "back in the game the motion is there again", f"back in the game ({said}): {c.motion(ours[0])}")
    after = [clock for _, clock, _ in c.frames([ours[0]], 0.3)[0]]
    jump = steps([clocks[-1], after[0]])[0] if clocks and after and None not in (clocks[-1], after[0]) else None
    expect(jump is not None and jump < 60e6, "its clock did not jump over the pause", f"its clock went {jump} us over a pause of seconds")
    expect(c.touch(ours[1]) == UNTOUCHED, "fingers that were down before are not the game's", f"touches from before the game was back: {c.touch(ours[1])}")
    c.pad.set_button("touchpad", False)
    c.pad.touches = [None, None]
    c.sleep(0.2)
    c.pad.touches = [FINGERS[0], None]
    expect(touched(([FINGERS[0], None], False)), "a finger that is lifted and set down again is the game's", f"a new touch is {c.touch(ours[1])}")

    c.route("overlay")
    shows(REST)
    c.close_to_service(theirs[0])
    c.route("app")
    c.sleep(1)
    closed = not c.reads(theirs[0]) and c.motion(ours[0]) == REST
    c.udev(theirs[0])
    expect(closed and shows(TURNED, 5), "a motion node that opens late is read as soon as it does",
           f"a motion node that opens late: {'never read' if closed else 'it was open before its entry, so this proves nothing'}, {c.motion(ours[0])}")

    # The pad goes in the game, twice: with its threads and descriptors gone each time, both leave the same behind.
    seen = [c.unplug()]
    c.sleep(1)
    first = c.load()
    c.plug()
    seen.append(c.route("app") == "ok" and c.within(5, lambda: all(map(c.reads, c.nodes(ours=False) or [None]))))
    seen.append(c.unplug())
    same = c.within(3, lambda: c.load() == first)
    expect(all(seen) and same, f"a pad that goes in the game leaves nothing behind (threads, descriptors: {first})",
           f"a pad that goes in the game (went, read again, went: {seen}): {first} threads and descriptors, {c.load()} after the second time")
    c.plug()

    c.restart(False)
    said = c.seat()
    said = c.route("app") if said == "ok" else said
    expect(said == "ok" and not c.nodes(ours=True), "switched off the game has the Xbox pad", f"switched off: {said}, {c.nodes(ours=True)}")
    expect(not any(map(c.reads, theirs)), "switched off ruya-inputd opens no sensor node", "switched off ruya-inputd reads the pad's sensors")


def run(probe, args):
    """The step `motion`: its number of FAILs."""
    fails = 0

    def expect(cond, good, wrong):
        nonlocal fails
        fails += 0 if cond else 1
        print(f"PASS: {good}" if cond else f"FAIL: {wrong}", flush=True)
        return cond

    with putting_back() as undo:
        c = Console(probe, args.profile)
        undo += [c.close, lambda: c.restart(False)]
        check(c, expect)
    return fails
