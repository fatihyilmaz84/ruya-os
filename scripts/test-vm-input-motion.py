#!/usr/bin/env python3
"""Host test of scripts/vm_input_motion.py (RUY-2332): its judgments on a fake console, each FAIL provoked, the bytes
its stand-in sends, and the numbers dell-motion-latency.py makes of what it reads. Run by scripts/test-vm-checks.sh.
Prints "    ok   ..." and "    FAIL ..." lines like that script; exit 1 on a failure."""
import contextlib
import importlib.util
import io
import os
import signal
import subprocess
import sys
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
# Linux-only modules that the parts tested here do not use.
for name in ("fcntl", "grp", "pwd"):
    if name not in sys.modules:
        try:
            __import__(name)
        except ImportError:
            sys.modules[name] = types.ModuleType(name)
import vm_input_motion as motion  # noqa: E402
import vm_uhid_pad  # noqa: E402

fails = 0


def check(name, cond, detail=""):
    global fails
    fails += 0 if cond else 1
    print(f"    ok   {name}" if cond else f"    FAIL {name} {detail}")


# --- the stand-in's report: what the kernel's driver reads where ------------------------------------------------
pad = vm_uhid_pad.DualSense("usb", bytes(6))
rest = pad.report()
check("the stand-in lies flat and untouched", rest[16:28].hex() == "000000000000000000200000" and (rest[33], rest[37]) == (0x80, 0x80), rest.hex())
pad.gyro, pad.accel, pad.touches = motion.GYRO, motion.ACCEL, motion.FINGERS
pad.set_button("touchpad", True)
turned = pad.report()
check("16 units are one degree a second, 8192 one g", turned[16:28].hex() == "4006e0fc7000" + "0010002000f8", turned.hex())
check("two fingers and the click", turned[33:41].hex() == "0164800c" + "027f7743" and turned[10] == 2, turned.hex())


# --- vm_input_motion.check on a fake console -------------------------------------------------------------------
class Fake:
    """ruya-inputd as it should be, unless `broken` names what is wrong."""
    THEIRS, OURS = ["/dev/input/event1", "/dev/input/event2"], ["/dev/input/event11", "/dev/input/event12"]

    def __init__(self, broken):
        self.broken, self.run, self.kind, self.at, self.now = broken, None, None, "shell", 0.0
        self.pad = vm_uhid_pad.DualSense("usb", bytes(6))
        self.entry = self.entry_at_start = True
        self.old, self.old_click, self.plugged, self.left = [], False, True, 0

    def home(self):
        self.run, self.kind, self.at = None, None, "shell"
        return "ok"

    def seat(self):
        return "full" if self.broken == "no seat" else self.home()

    def gets(self, pads):
        self.kind = {"always matched": "match", "never matched": "xbox"}.get(self.broken, pads)

    def prepare(self, pads):
        self.gets("xbox" if self.broken == "prepares Xbox" else pads)
        self.run = "prepared"
        return "failed" if self.broken == "not prepared" else "ok", 1.2 if self.broken == "slow to prepare" else 0.1

    def route(self, name, run=motion.MATCHED):
        instance, pads = run
        if self.run != "prepared" and self.run != instance or self.broken == "the last word counts":
            self.gets(pads)
        self.run = instance
        if name == "app" and self.at != "app":
            self.old = [] if self.broken == "old touches" else [t for t in self.pad.touches if t]
            self.old_click = self.pad.buttons[2] & 2 and self.broken != "old touches"
            self.entry_at_start = self.entry
        self.at = name
        return "the pad is not ready" if name == "app" and self.broken == "not ready" else "ok"

    def nodes(self, ours):
        if ours:
            return self.OURS if self.matched() else None
        return None if self.broken == "no sensors" else self.THEIRS

    def matched(self):
        return self.kind == "match"

    def xbox_pad(self):
        return self.kind == "xbox" or self.broken == "both"

    def uniqs(self):
        name = "02:52:01:00:00:07"
        return {"no uniq": [""] * 3, "a node without uniq": [name, name, ""], "another player": [name.replace(":01:", ":02:")] * 3,
                "two uniqs": [name, name, name[:-1] + "8"], "not our uniq": ["7a:52:01:00:00:07"] * 3,
                "a node refused": [name, name, "refused EACCES"], "no answer": "runuser: no such user"}.get(self.broken, [name] * 3)

    def live(self):
        return self.at == "app" or self.broken == "held moves"

    def motion(self, node):
        if node in self.OURS and not (self.live() and self.reads(self.THEIRS[0])):
            return motion.REST
        said = [*self.pad.accel, *(g * 1024 for g in self.pad.gyro)]
        if node in self.OURS and self.broken == "scale":
            said[3] = said[3] * 540 // 551
        return said

    def touch(self, node):
        fingers, click = list(self.pad.touches), bool(self.pad.buttons[2] & 2)
        if node in self.THEIRS:
            return fingers, click
        if not self.live():
            return ([None, None], self.broken == "held click" and click)
        if not any(self.pad.touches):
            self.old = []
        if not click:
            self.old_click = False
        if self.broken == "no touch":
            fingers = [None, None]
        return [None if f in self.old else f for f in fingers], click and not self.old_click and self.broken != "no click"

    def frames(self, nodes, seconds):
        n, out = int(seconds * 100), []
        for node in nodes:
            count = n
            if node in self.OURS:
                count = n if self.live() and node == self.OURS[0] else 0
                count = {"every other": n // 2, "twice": 2 * n}.get(self.broken, count) if count else count
                count = 5 if self.broken == "chatter" and self.at == "overlay" else count
            step = {"half": 5000, "stands": 0}.get(self.broken, 10000) if node in self.OURS else 10000
            base = int((self.now + (1500 if self.broken == "leaps" and self.at == "app" and self.now > 1 else 0)) * 1e6)
            clocks = [(0xFFFFF000 + base + i * step) & 0xFFFFFFFF for i in range(count)]
            if self.broken == "back" and node in self.OURS and count > 20:
                clocks[20] = (clocks[19] - 500) & 0xFFFFFFFF
            if self.broken == "no time":
                clocks = [None] * count
            out.append([(self.now + i * seconds / max(count, 1), clock, {}) for i, clock in enumerate(clocks)])
        self.now += seconds
        return out

    def reads(self, node):
        if self.broken == "reads always":
            return True
        if self.broken == "never closes" and self.at == "overlay":
            return True
        if self.broken == "one node" and node == self.THEIRS[1]:
            return False
        if self.broken == "not read again" and self.left:
            return False
        found = self.entry or self.broken == "entry stays"
        if self.broken == "looks once":
            found = found and self.entry_at_start
        return self.at == "app" and self.matched() and (found or node != self.THEIRS[0])

    def unplug(self):
        self.plugged = False
        self.left += 1
        return self.broken != "stays listed"

    def plug(self):
        self.plugged = True

    def load(self):
        return (9 + self.left * (self.broken == "leaves a thread"), 30 + self.left * (self.broken == "leaves a descriptor"))

    def close_to_service(self, node):
        assert node == self.THEIRS[0]
        self.entry = False

    def udev(self, node):
        self.entry = True

    def within(self, _seconds, fn):
        return fn()

    def sleep(self, _seconds):
        # What the service sees while the check waits.
        self.touch(self.OURS[1])


def run(broken=None):
    lines = []

    def expect(cond, good, wrong):
        lines.append(f"PASS: {good}" if cond else f"FAIL: {wrong}")
        return cond

    motion.check(Fake(broken), expect)
    return lines


lines = run()
check("motion passes where the service does as 06 section 5.5 says", len(lines) >= 18 and not [l for l in lines if l.startswith("FAIL")], lines)
for broken, needle in (
        ("no seat", "could not be seated: full"),
        ("no sensors", "the stand-in has no motion node"),
        ("not ready", "no virtual DualSense: the pad is not ready"),
        ("never matched", "no virtual DualSense: ok"),
        ("both", "a DualSense and an Xbox pad"),
        ("no uniq", "has to name player 1: ['', '', '']"),
        ("a node without uniq", "has to name player 1"),
        ("another player", "has to name player 1"),
        ("two uniqs", "has to name player 1"),
        ("not our uniq", "has to name player 1"),
        ("a node refused", "refused EACCES"),
        ("no answer", "has to name player 1: runuser"),
        ("reads always", "reads the sensors outside a game"),
        ("scale", "our motion node says"),
        ("no touch", "our touchpad says"),
        ("no click", "our touchpad says"),
        ("one node", "holds not both nodes open"),
        ("every other", "50 reports for 100"),
        ("twice", "200 reports for 100"),
        ("no time", "frames without a time"),
        ("half", "its clock went"),
        ("stands", "its clock went"),
        ("back", "the longest step"),
        ("held moves", "held (ok)"),
        ("held click", "held (ok)"),
        ("chatter", "frames in 1 s"),
        ("never closes", "held: ruya-inputd still reads"),
        ("leaps", "over a pause of seconds"),
        ("old touches", "touches from before the game was back"),
        ("looks once", "a motion node that opens late: never read"),
        ("entry stays", "it was open before its entry"),
        ("stays listed", "went, read again, went: [False, True, False]"),
        ("not read again", "went, read again, went: [True, False, True]"),
        ("leaves a thread", "(10, 30) threads and descriptors, (11, 30)"),
        ("leaves a descriptor", "(9, 31) threads and descriptors, (9, 32)"),
        ("always matched", "a game that gets Xbox pads: ok, an Xbox pad: False"),
        ("reads always", "with an Xbox pad ruya-inputd reads"),
        ("not prepared", "prepared as matched: failed"),
        ("slow to prepare", "prepared as matched: ok after 1.20 s"),
        ("prepares Xbox", "prepared as matched: ok after 0.10 s"),
        ("the last word counts", "the game's route changed its prepared pad")):
    lines = run(broken)
    check(f"motion FAILS with '{broken}'", any(l.startswith("FAIL") and needle in l for l in lines), [l for l in lines if l.startswith("FAIL")])

# --- dell-motion-latency.py: pairing, percentiles, the limits ---------------------------------------------------
spec = importlib.util.spec_from_file_location("dell_motion_latency", os.path.join(here, "dell-motion-latency.py"))
dell = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dell)

values = [round(dell.turn(n) * 16) for n in range(60000)]
check("every report of 4 minutes has a turn rate of its own that the pad can say",
      len(set(values)) == 60000 and min(values) >= -32768 and max(values) <= 32767)
there = [(i / 250, None, {3: i * 64}) for i in range(250)]
ours = [(t + 0.0002 + (0.003 if i == 100 else 0), None, axes) for i, (t, _, axes) in enumerate(there)]
ms, lost = dell.pair(there, ours)
check("each frame is paired by its turn rate, the edges left out",
      195 <= len(ms) <= 201 and lost == 0 and abs(ms[0] - 0.2) < 1e-6 and abs(ms[-1] - 3.2) < 1e-6, (len(ms), lost, ms[:1], ms[-1:]))
check("a frame that never comes is counted", dell.pair(there, ours[:60] + ours[61:])[1] == 1)
check("nothing read, nothing measured", dell.pair([], []) == ([], 0))
check("p99 is the nearest rank", [dell.rank(list(range(1, 101)), p) for p in (0.5, 0.99, 1)] == [50, 99, 100])
fine = [0.2] * 1900
good = {"a": 1.5, "held": 0.3, "xbox": 0.2}
check("the limits hold", [l[:4] for l in dell.verdict({"a": (fine, 0)}, good)] == ["PASS"] * 4)
for case, latency, cpu, needle in (
        ("slow", ([0.2] * 1800 + [1.2] * 100, 0), good, "FAIL: a: added latency p99 1.200"),
        ("a lost report", (fine, 1), good, "1 lost"),
        ("too few reports", (fine[:900], 0), good, "FAIL: a: every report arrived (900"),
        ("busy while played", (fine, 0), dict(good, a=3.1), "FAIL: a: 3.10"),
        ("busy while held", (fine, 0), dict(good, held=0.6), "FAIL: held: +0.40")):
    said = [l for l in dell.verdict({"a": latency}, cpu) if l.startswith("FAIL")]
    check(f"the measurement FAILS when {case}", len(said) == 1 and needle in said[0], said)


# --- everything is put back, wherever it is interrupted: at each call to the machine before it does its work, after
# it, at every one from there on (a second signal while things are put back), and when it fails --------------------
class Machine:
    """A console whose shell runs, and vm-input-probe.py on it where every call goes well; `how` happens at call number
    `at`: one of systemctl, of the bus, of the probe's join, or the end of the stand-in."""
    SVC = PATH = IFC = VM_CHECK_APP = ""

    def __init__(self, at, how):
        self.at, self.how, self.calls = at, how, 0
        self.shell, self.stand_ins = True, 0

    def called(self, act=lambda: None, said=None):
        self.calls += 1
        now = self.calls == self.at or self.how == "again and again" and self.calls > self.at > 0
        if now and self.how == "fails":
            raise OSError("the call failed")
        if now and self.how != "after":
            signal.raise_signal(signal.SIGTERM)
        act()
        if now and self.how == "after":
            signal.raise_signal(signal.SIGTERM)
        return said

    def systemctl(self, argv, check=False, **_kw):
        assert argv[0] == "systemctl" and check and argv[1] in ("stop", "start") and argv[2] == "ruya-compositor@tty1", argv
        self.called(lambda: setattr(self, "shell", argv[1] == "start"))

    def as_before(self):
        return (self.shell, self.stand_ins) == (True, 0)

    def Bus(self):  # noqa: N802 - the probe's class
        return types.SimpleNamespace(call=lambda *_a: self.called(said="ok"), close=lambda: None)

    def uhid_stand_in(self, *_a, **_kw):
        self.stand_ins += 1
        return types.SimpleNamespace(pad=None, close=lambda: self.called(lambda: setattr(self, "stand_ins", 0)))

    def join_by_name(self, *_a):
        return self.called(said=("ok", 1))

    def devices(self):
        return [{"name": motion.NAME, "routed": True}]

    def wait_for(self, fn, _seconds):
        return fn()


def played(c, _expect):
    c.seat()
    c.route("app")
    c.route("app", motion.XBOX)


def measured(machine):
    with motion.putting_back() as undo:
        dell.measure(machine, "p5", undo)


real = subprocess.run
motion.Console.nodes = lambda self, ours: ["ours" if ours else "theirs"] * 2
motion.Console.frames = lambda self, nodes, seconds: ([], [])
motion.check, dell.core_percent, dell.time = played, lambda _s: 1.0, types.SimpleNamespace(sleep=lambda _s: None)
for name, act, undone in (("dell-motion-latency.py", measured, 2),
                          ("the step motion", lambda machine: motion.run(machine, types.SimpleNamespace(profile="p1")), 1)):
    def play(at, how):
        machine = Machine(at, how)
        subprocess.run = machine.systemctl
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                act(machine)
            return machine, None
        except (SystemExit, OSError) as err:
            return machine, err
        finally:
            subprocess.run = real
    whole, err = play(0, "")
    check(f"{name}: a whole run puts everything back", err is None and whole.as_before() and whole.calls >= 5, (err, whole.__dict__))
    undoing = whole.calls - undone   # the last calls are the putting back itself
    for how in ("before", "after", "again and again", "fails"):
        bad = []
        for at in range(1, (undoing if how == "fails" else whole.calls) + 1):
            machine, err = play(at, how)
            if not machine.as_before() or (err is None) == (at <= undoing):
                bad.append((at, repr(err), machine.__dict__))
        check(f"{name}: put back when interrupted at any of its calls ({how})", not bad, bad)
    _, err = play(whole.calls, "fails")
    check(f"{name}: says so when something could not be put back", "not everything was put back" in str(err), err)

# A signal in the moment between the end of the block and the steps.
done, set_handler = [], signal.signal


def late(number, handler):
    if handler is signal.SIG_IGN and not done:
        done.append("signal")
        signal.raise_signal(signal.SIGTERM)
    return set_handler(number, handler)


signal.signal = late
try:
    with motion.putting_back() as undo:
        undo.append(lambda: done.append("step"))
except SystemExit as err:
    done.append(err)
finally:
    signal.signal = set_handler
check("a signal just before the steps does not keep them from running", done == ["signal", "step"], done)

print("some checks FAILED" if fails else "all checks passed")
sys.exit(1 if fails else 0)
