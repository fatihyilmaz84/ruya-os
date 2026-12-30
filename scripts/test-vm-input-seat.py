#!/usr/bin/env python3
"""Host test of scripts/vm_input_seat.py (RUY-2299): what it reads from pad-sdl-probe.py's lines, each of its FAILs
provoked, and that the route and the pads are put back however the step ends. Run by scripts/test-vm-checks.sh.
Prints "    ok   ..." and "    FAIL ..." lines like that script; exit 1 on a failure."""
import contextlib
import importlib.util
import io
import os
import sys
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import vm_input_seat as seat  # noqa: E402

fails = 0


def check(name, cond, detail=""):
    global fails
    fails += 0 if cond else 1
    print(f"    ok   {name}" if cond else f"    FAIL {name} {detail}")


# --- pad-sdl-probe.py --seat, on an SDL of our own: the lines that heard() reads are the ones it prints ---------
spec = importlib.util.spec_from_file_location("pad_sdl_probe", os.path.join(here, "pad-sdl-probe.py"))
sdl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sdl)
LABELS = {"/dev/input/event8": 1, "/dev/input/event9": 2}


class Sdl:
    """Two Xbox pads; player 1 holds South, player 2 East."""
    version = "SDL 3.4.18"
    PADS = {4: ("/dev/input/event8", [0]), 5: ("/dev/input/event9", [1])}

    def pump(self): pass
    def joysticks(self): return 2
    def pads(self): return list(self.PADS)
    def open(self, i): return i, {"type": "xbox360", "name": "Player's pad", "path": self.PADS[i][0], "ids": "045e:028e", "gyro": False}
    def state(self, i): return [0] * 6, self.PADS[i][1], [0, 0, 0], None


def printed(argv):
    out, real = io.StringIO(), (sys.argv, sdl.Sdl3, sdl.fn, sdl.C, sdl.glob, sdl.os)
    sys.argv = ["pad-sdl-probe.py", *argv]
    sdl.Sdl3, sdl.fn = Sdl, lambda lib, name, *types: lambda path: LABELS.get(path.decode(), 0) if (lib, name) == ("libruya.so", "ruya_input_seat") else None
    sdl.C = types.SimpleNamespace(CDLL=lambda name: name, c_int=None, c_char_p=None)
    sdl.glob = types.SimpleNamespace(glob=lambda _p: ["/dev/input/event0", *LABELS])
    sdl.os = types.SimpleNamespace(environ={}, R_OK=4, access=lambda node, _how: node in LABELS)
    try:
        with contextlib.redirect_stdout(out):
            sdl.main()
    finally:
        sys.argv, sdl.Sdl3, sdl.fn, sdl.C, sdl.glob, sdl.os = real
    return out.getvalue()


GOOD = printed(["sdl3", "--seconds", "0.01", "--seat", "libruya.so"])
check("the pads, their buttons and the nodes are read", seat.heard(GOOD) == (
    [{"path": "/dev/input/event8", "ids": "045e:028e", "seat": 1, "buttons": {0}},
     {"path": "/dev/input/event9", "ids": "045e:028e", "seat": 2, "buttons": {1}}], LABELS), GOOD)
check("without --seat it prints no seat", "seat" not in printed(["sdl3", "--seconds", "0.01"]))


# --- judge: each FAIL ------------------------------------------------------------------------------------------
def judged(text, kind="xbox"):
    wrong = []

    def expect(cond, _good, bad):
        if not cond:
            wrong.append(bad)
        return cond
    seat.judge(text, kind, expect)
    return wrong


check("a right answer passes", judged(GOOD) == [], judged(GOOD))
dualsense = GOOD.replace("045e:028e", "054c:0ce6") + "".join(f"  node /dev/input/event{n} seat={n % 2 + 1}\n" for n in range(20, 24))
check("a right answer with DualSense passes", judged(dualsense, "match") == [], judged(dualsense, "match"))
pro = GOOD.replace("045e:028e", "057e:2009") + "".join(f"  node /dev/input/event{n} seat={n % 2 + 1}\n" for n in range(20, 22))
check("a right answer with Switch Pro passes", judged(pro, "switch") == [], judged(pro, "switch"))
both = GOOD.replace("buttons=[0]", "buttons=[0, 1]")
for name, text, kind, want in (
    ("the sandbox did not start", "error: runtime not installed", "xbox", "it said: 'error: runtime not installed'"),
    ("one pad only", "\n".join(line for line in GOOD.splitlines() if " 5 " not in line), "xbox", "not two pads"),
    ("Xbox pads in a game that gets matched ones", GOOD, "match", "not two pads 054c:0ce6"),
    ("a hidraw path", GOOD.replace("path='/dev/input/event8'", "path='/dev/hidraw3'"), "xbox", "not event nodes"),
    ("the seats are swapped", GOOD.replace("seat=1", "seat=3").replace("seat=2", "seat=1").replace("seat=3", "seat=2"), "xbox", "the buttons heard"),
    ("no seat", GOOD.replace("seat=2", "seat=0"), "xbox", "the buttons heard"),
    ("a pad hears both players", both, "xbox", "the buttons heard"),
    ("nobody is heard", GOOD.replace("buttons=[0]", "buttons=[]"), "xbox", "the buttons heard"),
    ("a node without a seat", GOOD.replace("node /dev/input/event9 seat=2", "node /dev/input/event9 seat=0"), "xbox", "the nodes that the game can open"),
    ("a motion node too few", dualsense.replace("  node /dev/input/event20 seat=1\n", ""), "match", "want 3 of each"),
    ("SDL has a pad twice, once without a mapping", pro.replace("joysticks=2", "joysticks=3"), "switch", "more or fewer than the two pads"),
    ("SDL has a Switch Pro twice, both as pads", pro.replace("joysticks=2 gamepads=2", "joysticks=4 gamepads=4"), "switch", "more or fewer"),
):
    got = judged(text, kind)
    check(f"{name}: FAIL", got and want in got[0], got)


# --- judge_sample: what samples/two-players prints (its own test runs it) --------------------------------------
SAMPLE = """two-players: player 2 joined: Player's pad, seat 2, /dev/input/event9
two-players: player 1 joined: Player's pad, seat 1, /dev/input/event8
two-players: player 1 pressed A
two-players: player 2 has no controller
two-players: player 2 is back: Player's pad, seat 2, /dev/input/event10
two-players: player 1 pressed A
two-players: bye
"""


def judged_sample(text):
    wrong = []
    seat.judge_sample(text, lambda cond, _good, bad: cond or wrong.append(bad))
    return wrong


check("the sample's right answer passes", judged_sample(SAMPLE) == [], judged_sample(SAMPLE))
for name, text, want in (
    ("the sample did not start", "two-players: SDL cannot start\n", "want [('1', 'joined', '1')"),
    ("a player on another place", SAMPLE.replace("player 2 joined", "player 3 joined"), "the sample's players"),
    ("no seat", SAMPLE.replace("seat 2", "seat 0"), "the sample's players"),
    ("player 2 never came back", SAMPLE.replace("is back", "is lost"), "the sample's players"),
    ("player 2 never left", SAMPLE.replace("has no controller", "stays"), "the sample's players"),
    ("both pads hear the button", SAMPLE.replace("player 1 pressed A\ntwo-players: bye", "player 2 pressed A\ntwo-players: bye"), "['1', '2']"),
    ("nobody is heard by the sample", SAMPLE.replace("pressed", "held"), "of the players []"),
    ("the sample was killed", SAMPLE.replace("two-players: bye\n", ""), "the sample's end"),
):
    got = judged_sample(text)
    check(f"{name}: FAIL", len(got) >= 1 and want in got[0], got)


# --- sample: player 2 leaves and is back, and whose pad rumbles -------------------------------------------------
class Ran:
    """The sample, which has said all of SAMPLE already."""
    def __init__(self, _command): pass
    def said(self): return SAMPLE
    def ended(self, _seconds): return SAMPLE


def sampled(first, second, kind=seat.Uinput):
    """What fails, and what the console was asked, when the pads of player 1 and 2 got these EV_FF events."""
    pads = [object.__new__(kind) for _ in range(2)]
    for pad, events in zip(pads, (first, second)):
        pad.pad = types.SimpleNamespace(played=events) if kind is seat.Uinput else None
    wrong, asked = [], []
    probe = types.SimpleNamespace(SVC="", PATH="", IFC="", wait_for=lambda fn, _timeout: fn(),
                                  join_by_name=lambda _bus, name, profile, _timeout: asked.append((name, profile)))
    bus = types.SimpleNamespace(call=lambda _svc, _path, _ifc, member, values: asked.append((member, values)))
    real, seat.Program = seat.Program, Ran
    try:
        seat.sample(probe, types.SimpleNamespace(other="p2"), [], bus, pads, "pad two", lambda cond, _good, bad: cond or wrong.append(bad))
    finally:
        seat.Program = real
    return wrong, asked


program = seat.Program([sys.executable, "-c", "import time; print('one', flush=True); time.sleep(1.5); print('two')"])
for _ in range(100):
    if program.said():
        break
    seat.time.sleep(0.05)
check("what a program said is there while it runs", program.said() == "one\n" and program.process.poll() is None, program.said())
check("and all of it when it has ended", program.ended(20) == "one\ntwo\n", program.said())
program = seat.Program([sys.executable, "-c", "import time; print('one', flush=True); time.sleep(60)"])
check("one that does not end is ended", program.ended(1) in ("one\n", "") and program.process.poll() is not None)

PLAY, STOP, GAIN = (0, 1), (0, 0), (0x60, 0xFFFF)
wrong, asked = sampled([GAIN, PLAY, STOP], [GAIN, STOP])
check("rumble on player 1's pad only passes; a stop and the gain are no rumble", not wrong, wrong)
check("player 2 leaves, then joins again with the same pad", asked == [("LeavePlayer", [2]), ("pad two", "p2")], asked)
for name, first, second, want in (("rumble on both pads", [PLAY], [PLAY], "[1, 1]"), ("rumble on player 2's pad", [], [PLAY], "[0, 1]"), ("no rumble", [GAIN, STOP], [], "[0, 0]")):
    wrong, _ = sampled(first, second)
    check(f"{name}: FAIL", len(wrong) == 1 and want in wrong[0], wrong)
check("DualSense stand-ins count no rumble", not sampled([], [], seat.Uhid)[0])


# --- played: seated, routed, pressed, and all put back ---------------------------------------------------------
class Probe:
    SVC = PATH = IFC = "Input1"
    VM_CHECK_APP, VM_CHECK_ITEM, EV_KEY, BTN_SOUTH, BTN_EAST = "test.App", "flatpak:test.App", 1, 0x130, 0x131

    def __init__(self, broken=""):
        self.broken, self.routes, self.open, self.pressed, self.families = broken, [], [], set(), []

    def Bus(self):
        self.open.append("bus")
        return types.SimpleNamespace(call=self.call, close=lambda: self.open.remove("bus"))

    def call(self, _svc, _path, _ifc, _member, args):
        self.routes.append(args)
        return "no-such-profile" if self.broken == args[0] else "ok"

    def FakePad(self, _vendor, _product, phys, name):
        if self.broken == name[-1]:
            raise OSError("no /dev/uinput")
        self.open.append(name)
        return types.SimpleNamespace(emit=lambda _kind, code, down: self.pressed.add((name[-1], code, down)), close=lambda: self.open.remove(name))

    def uhid_stand_in(self, phys, mac, name, family):
        self.families.append(family)
        self.open.append(name)
        return types.SimpleNamespace(close=lambda: self.open.remove(name), pad=types.SimpleNamespace(
            set_button=lambda button, down: self.pressed.add((name[-1], button, down))))

    def join_by_name(self, _bus, name, profile, _timeout):
        return ("ok", {"p1": 1, "p2": 2}[profile]) if self.broken != "join" else ("full", 0)

    def devices(self):
        return [{"name": n, "routed": self.broken != "ready"} for n in self.open]

    def wait_for(self, fn, _timeout):
        return fn()


args = types.SimpleNamespace(profile="p1", other="p2")
for kind, buttons, families, word in (("xbox", (0x130, 0x131), [], "xbox"), ("match", ("south", "east"), ["dualsense"] * 2, "match"),
                                      ("switch", ("south", "east"), ["switchpro"] * 2, "match")):
    probe, wrong, ran = Probe(), [], []

    def step(_bus, pads, names, probe=probe, ran=ran):
        check(f"{kind}: the step gets both pads and their names", len(pads) == 2 and names == [n for n in probe.open if n != "bus"], (names, probe.open))
        want = {(n, b, d) for n, b in zip("12", buttons) for d in (0, 1)}
        for _ in range(100):
            if probe.pressed == want:
                break
            seat.time.sleep(0.05)
        ran.append(probe.pressed == want)
    seat.played(probe, args, kind, lambda cond, _g, bad: cond or wrong.append(bad), step)
    check(f"{kind}: each player presses the own button, down and up, while the step runs", ran == [True] and not wrong, (ran, wrong, probe.pressed))
    check(f"{kind}: the game asks for these pads", probe.routes[1] == ["app", f"vm-check-seat-{kind}", "test.App", "flatpak:test.App", "p1", word], probe.routes)
    check(f"{kind}: the stand-ins of its family", probe.families == families, probe.families)
    check(f"{kind}: the route and the pads are put back", probe.routes[-1][0] == "shell" and len(probe.routes) == 3 and not probe.open, (probe.routes, probe.open))
for broken, want in (("join", "not seated"), ("app", "not ready"), ("ready", "not ready")):
    probe, wrong = Probe(broken), []
    seat.played(probe, args, "xbox", lambda cond, _g, bad: cond or wrong.append(bad), lambda *_a: wrong.append("the step ran"))
    check(f"{want} ({broken}): one FAIL, no step, all put back", len(wrong) == 1 and want in wrong[0] and not probe.open and probe.routes[-1][0] == "shell", (wrong, probe.open))
for broken in ("2", "step"):
    probe = Probe(broken)
    try:
        seat.played(probe, args, "xbox", lambda cond, _g, _b: cond, lambda *_a: 1 / 0)
        ended = "went on"
    except (OSError, ZeroDivisionError):
        ended = "raised"
    check(f"an error ({broken}) puts all back", ended == "raised" and not probe.open, (ended, probe.open))

print("some checks FAILED" if fails else "all checks passed")
sys.exit(1 if fails else 0)
