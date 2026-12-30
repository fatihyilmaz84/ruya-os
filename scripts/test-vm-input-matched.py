#!/usr/bin/env python3
"""Host test of scripts/vm_input_matched.py (RUY-2305): its judgments on a fake console and a fake /proc, each FAIL
provoked, and the words of the stand-ins that its rumble judgment reads. Run by scripts/test-vm-checks.sh.
Prints "    ok   ..." and "    FAIL ..." lines like that script; exit 1 on a failure."""
import contextlib
import io
import json
import os
import shutil
import sys
import tempfile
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
import vm_input_matched as matched  # noqa: E402
import vm_uhid_pad  # noqa: E402

if not hasattr(os, "sysconf"):
    os.sysconf = lambda _name: 100

fails = 0


def check(name, cond, detail=""):
    global fails
    fails += 0 if cond else 1
    print(f"    ok   {name}" if cond else f"    FAIL {name} {detail}")


# --- rumbled: on the words the stand-ins themselves say ----------------------------------------------------------
def told(pad, report):
    return f"output ({len(report)} bytes) {pad.describe(report)}"


dualsense, switch = vm_uhid_pad.DualSense("usb", bytes(6)), vm_uhid_pad.SwitchPro("usb", bytes(6))
quiet_ds = told(dualsense, bytes([2, 3, 0]) + bytes(45))
loud_ds = told(dualsense, bytes([2, 3, 0, 0, 80]) + bytes(43))
quiet_sw = told(switch, bytes([0x10, 1]) + bytes.fromhex(matched.SWITCH_QUIET))
loud_sw = told(switch, bytes([0x10, 1]) + bytes.fromhex("28884ea228884ea2"))
check("a DualSense rumble with a level is one", matched.rumbled(["start", loud_ds]), loud_ds)
check("a Switch Pro rumble that is not the quiet one is one", matched.rumbled([quiet_sw, loud_sw]), loud_sw)
check("a quiet DualSense, a quiet Switch Pro and a subcommand are none",
      not matched.rumbled([quiet_ds, quiet_sw, told(switch, bytes([1]) + bytes(20)), "open"]), [quiet_ds, quiet_sw])


# --- the stand-in keeps what the driver sent it ------------------------------------------------------------------
class Dev:
    """A uhid device whose kernel has two things to say."""
    def __init__(self, _pad, _phys): self.left, self.fd = ["one", "two"], 0
    def send(self, _data): pass
    def destroy(self): pass

    def handle(self, log):
        if not self.left:
            return False
        log(self.left.pop(0))
        return True


real = vm_uhid_pad.Uhid, vm_uhid_pad.select
vm_uhid_pad.Uhid, vm_uhid_pad.select = Dev, types.SimpleNamespace(select=lambda *_a: ([0], [], []))
try:
    stand_in = vm_uhid_pad.StandIn("p", "02:00:00:00:00:01")
    for _ in range(200):
        if len(stand_in.outputs) == 2:
            break
        vm_uhid_pad.time.sleep(0.01)
    check("a stand-in keeps what it was sent", list(stand_in.outputs) == ["one", "two"], list(stand_in.outputs))
    stand_in.close()
finally:
    vm_uhid_pad.Uhid, vm_uhid_pad.select = real


for what, bitmaps in (("pad", ("7fdb000000000000 0 0 0 0", "3003f", "0")), ("motion", ("0", "3f", "40")),
                      ("touchpad", ("2420 10000 0 0 0 0", "260800000000003", "5")), ("jack", ("0", "0", "0"))):
    check(f"the {what} is told by what it can do, as matched.rs tells it", matched.part_of(*bitmaps) == what, matched.part_of(*bitmaps))


# --- the real Console: what it passes on from the machine ---------------------------------------------------------
def real_console(**probe):
    c = object.__new__(matched.Console)
    c.probe = types.SimpleNamespace(**probe)
    return c


c = real_console(opens_as=lambda user, node, mode: (node == "/dev/null", "open ok" if node == "/dev/null" else f"open refused ENOENT {user} {mode}"),
                 REFUSED="open refused EACCES")
check("opens says what the open said, for the user, the node and the mode",
      (c.opens("u", "/dev/null", "r"), c.opens("u", "/x", "w"), c.refusal()) == ("open ok", "open refused ENOENT u w", "open refused EACCES"),
      (c.opens("u", "/dev/null", "r"), c.opens("u", "/x", "w")))
c = real_console(devices=lambda: [{"name": "one"}, {"name": "two"}])
check("listed has the names of ListDevices", c.listed() == ["one", "two"], c.listed())
c = real_console(devices=lambda: None)
check("and None when it did not answer", c.listed() is None, c.listed())
c = real_console(match_state=lambda node: {"of": node})
check("state is that node's", (c.state("a"), c.state("b")) == ({"of": "a"}, {"of": "b"}), (c.state("a"), c.state("b")))
sysfs = tempfile.mkdtemp()
try:
    os.makedirs(f"{sysfs}/class/input/event5/device/capabilities")
    for path, text in (("capabilities/key", "0\n"), ("capabilities/abs", "3f\n"), ("properties", "40\n")):
        with open(f"{sysfs}/class/input/event5/device/{path}", "w") as f:
            f.write(text)
    c = real_console()
    c.sys = sysfs
    check("part reads the node's bitmaps in sysfs", c.part("/dev/input/event5") == "motion", c.part("/dev/input/event5"))
finally:
    shutil.rmtree(sysfs)

# --- the step on a fake console ----------------------------------------------------------------------------------
class Held:
    """The player's stand-in: what it does reaches the games' descriptors while the route is `app`."""

    def __init__(self, console):
        self.c = console

    def neutral(self):
        pass

    def set_button(self, button, down):
        if button == "east" and "south is east" in self.c.broken:
            button = "east"
        code = {"south": matched.BTN_SOUTH, "east": matched.BTN_EAST}[button]
        if "south is east" in self.c.broken:
            code = matched.BTN_EAST if code == matched.BTN_SOUTH else matched.BTN_SOUTH
        if "buttons never arrive" not in self.c.broken:
            self.c.deliver("pad", (matched.EV_KEY, code, int(down)), "a held button leaks")

    def set_axis(self, _axis, _value):
        if "the stick never arrives" not in self.c.broken:
            self.c.deliver("pad", (matched.EV_ABS, 0, 32767), "a held stick leaks")

    @property
    def gyro(self):
        return (0, 0, 0)

    @gyro.setter
    def gyro(self, _value):
        if "the turn never arrives" not in self.c.broken:
            self.c.deliver("motion", (matched.EV_ABS, 3, 102400), "a held turn leaks")


class Game:
    def __init__(self, console, node_role):
        self.c, self.role, self.made, self.queue, self.watching = console, node_role, console.generation, [], False
        self.hung = False
        info = {"id": "0003:" + console.kind["ids"] + ":8111", "abs": {str(a): [-32767, 32767, 0, 0] for a in matched.STICKS}}
        if "wrong ids" in console.broken:
            info["id"] = "0003:045e:028e:0114"
        self.hello = "OPEN refused EACCES" if "the game cannot open" in console.broken else "OPEN ok " + json.dumps(info)
        console.games.append(self)

    def push(self, event):
        """As the kernel's queue of an evdev client: unread, it keeps only the newest and says that it lost the rest."""
        self.queue.append(event)
        if not self.watching and len(self.queue) > 16:
            self.queue = [(0, 3, 0)] + self.queue[-15:]

    def ask(self, _line):
        if "no rumble" not in self.c.broken:
            self.c.sent = [loud_ds]
        return "RUMBLE failed EPERM" if "rumble refused" in self.c.broken else "RUMBLE 0"

    def events(self, _ms=0):
        if self.made != self.c.generation or not self.c.made:
            broken = "a descriptor survives its pad" if not self.c.killed else "a descriptor survives the kill"
            return [] if broken in self.c.broken else "ERR ENODEV"
        out, self.queue = self.queue, []
        return out

    def events_until(self, _want, _timeout_ms=0):
        return self.events()

    def watch(self):
        self.watching = True

    def stop(self):
        if "the game hangs at stop" in self.c.broken and self.role == "pad":
            self.hung = True
            raise SystemExit("FAIL: the game's process did not answer 'stop' within 15 s")
        self.watching = False
        out = self.events()
        slow = "the reader is too slow" in self.c.broken or "the reader is slow once" in self.c.broken and not self.c.lost
        self.c.lost += slow
        return [(0, 3, 0), *out] if slow else out

    def close(self):
        if self.hung and "and at quit" in self.c.broken:
            raise SystemExit("FAIL: the game's process did not answer 'quit' within 15 s")
        self.c.games.remove(self)


class Fake:
    """ruya-inputd as it should be, unless `broken` names what is wrong."""

    def __init__(self, broken=(), family="dualsense"):
        self.broken, self.family, self.kind = set(broken), family, matched.KINDS[family]
        self.user, self.other = "ruya-p1", "ruya-p2"
        self.at, self.made, self.generation, self.killed, self.games, self.sent, self.routes = "shell", False, 0, False, [], [], []
        self.pad, self.pending, self.ticks, self.lost = Held(self), [], 0, 0
        name, self.all = self.kind["name"], []
        names = {"pad": name, "motion": name + (" Motion Sensors" if family == "dualsense" else " (IMU)"),
                 "touchpad": name + " Touchpad", "jack": name + " Headset Jack"}
        self.roles = {}
        for n, what in enumerate(self.kind["parts"] + self.kind["closed"]):
            node = f"/dev/input/event{20 + n}"
            self.roles[node] = what
            self.all.append((node, f"Some {what}" if "renamed" in self.broken else names[what]))
        self.all.append(("/dev/hidraw3", "hidraw"))
        if "an extra node" in self.broken:
            self.all.append(("/dev/input/event30", name + " Keyboard"))
            self.roles["/dev/input/event30"] = "jack"
        if "no hidraw node" in self.broken:
            self.all.remove(("/dev/hidraw3", "hidraw"))

    def push(self, to, event):
        for g in self.games:
            if g.role == to and g.made == self.generation:
                g.push(event)

    def deliver(self, to, event, leak):
        if "only in the first hold" in self.broken and self.routes.count("overlay") > 1:
            leak = ""
        if self.at == "app" or leak in self.broken:
            self.push(to, event)
        elif leak.replace("leaks", "comes at the return") in self.broken:
            self.pending.append((to, event))

    def seat(self):
        return "no-such-pad" if "not seated" in self.broken else "ok"

    def route(self, route, *_a):
        self.routes.append(route)
        if route == "app" and "no route" in self.broken:
            return "invalid"
        self.at = route
        if route == "app" and not self.made:
            self.generation, self.made = self.generation + 1, True
        if route == "app":
            for to, event in self.pending:
                self.push(to, event)
            self.pending = []
        return "ok"

    def home(self):
        self.routes.append("shell")
        self.at = "shell"
        if "nodes stay" not in self.broken:
            self.made = False
        return "ok"

    def ours(self):
        return list(self.all) if self.made else []

    def locked(self):
        return {"owner": "ruya-input", "acl": ["group::---", "other::---", "user::rw-"], "origin": "own"}

    def part(self, node):
        return self.roles[node]

    def state(self, node):
        what = self.roles.get(node)
        have = self.locked()
        given = what in self.kind["parts"]
        if "a part without the entry" in self.broken and what == "motion":
            given = False
        if "the jack has the entry" in self.broken and what == "jack" or "hidraw has the entry" in self.broken and node == "/dev/hidraw3":
            given = True
        if given:
            have["acl"] = sorted(have["acl"] + ["user:ruya-p1:rw-", "mask::rw-"])
        return have

    def opens(self, user, node, mode):
        if node == "/dev/null":
            return "" if f"{user} opens nothing" in self.broken else "open ok"
        if "an open fails otherwise" in self.broken:
            return "open refused ENOENT"
        if user == "ruya-p1" and node == "/dev/hidraw3":
            if "the player reads hidraw" in self.broken and mode == "r" or "the player writes hidraw" in self.broken and mode == "w":
                return "open ok"
        if user == "ruya-p2" and "another profile opens" in self.broken and node == "/dev/input/event20":
            return "open ok"
        return "open refused EACCES"

    def refusal(self):
        return "open refused EACCES"

    def reads(self, node):
        return "the service holds a node" in self.broken and node == "/dev/input/event20"

    def listed(self):
        if "ListDevices does not answer" in self.broken:
            return None
        if "ListDevices is empty" in self.broken:
            return []
        return ["RuyaOS Check Motion Pad"] + ([self.kind["name"]] if "the service lists it" in self.broken else [])

    def game(self, node):
        return Game(self, self.roles[node])

    def forget_outputs(self):
        self.sent = []

    def outputs(self):
        return self.sent

    def service_pid(self):
        return "100"

    def kill_service(self):
        self.killed, self.made = True, False
        if "nodes survive the kill" in self.broken:
            self.made = True
            self.generation += 1

    def service_back(self, _before):
        return "the service stays down" not in self.broken

    def within(self, _seconds, fn):
        return fn()

    def sleep(self, seconds):
        # The motion node streams: a Switch Pro's always, a DualSense's while it leaks or plays.
        for _ in range(int(seconds * 40)):
            self.ticks += 1
            self.push("motion", (matched.EV_ABS, 0, self.ticks))


def stepped(broken=(), family="dualsense"):
    c, wrong = Fake(broken, family), []

    def expect(cond, _good, bad):
        if not cond:
            wrong.append(bad)
        return cond
    matched.step(c, expect, family)
    return wrong, c


for family in matched.KINDS:
    wrong, c = stepped(family=family)
    check(f"{family}: a right service passes, and the game is left with no descriptor and on the shell",
          not wrong and not c.games and c.routes[-1] == "shell" and c.killed, (wrong, c.routes))
for broken, needle, family in (
        ("not seated", "could not be seated", "dualsense"),
        ("no route", "the route said invalid", "dualsense"),
        ("an extra node", "its nodes are", "dualsense"),
        ("no hidraw node", "and one hidraw", "switchpro"),
        ("a part without the entry", "event20 (DualSense Wireless Controller Motion Sensors)", "dualsense"),
        ("the jack has the entry", "Headset Jack): ", "dualsense"),
        ("hidraw has the entry", "/dev/hidraw3 (hidraw): ", "switchpro"),
        ("the player reads hidraw", "ruya-p1 is not refused for reading: {'/dev/hidraw3': 'open ok'}", "switchpro"),
        ("the player writes hidraw", "ruya-p1 is not refused for writing: {'/dev/hidraw3': 'open ok'}", "dualsense"),
        ("another profile opens", "ruya-p2 is not refused for reading: {'/dev/input/event20': 'open ok'}", "switchpro"),
        ("an open fails otherwise", "open refused ENOENT", "dualsense"),
        ("ruya-p1 opens nothing", "ruya-p1 cannot even open /dev/null", "switchpro"),
        ("ruya-p2 opens nothing", "ruya-p2 cannot even open /dev/null", "dualsense"),
        ("ListDevices does not answer", "ListDevices did not answer", "switchpro"),
        ("ListDevices is empty", "ruya-inputd lists [], want", "dualsense"),
        ("the service holds a node", "ruya-inputd holds ['/dev/input/event20'] open", "dualsense"),
        ("the service lists it", "and no pad of its own", "switchpro"),
        ("the game cannot open", "the player's game: 'OPEN refused", "dualsense"),
        ("wrong ids", "the game reads the ids 0003:045e", "switchpro"),
        ("no rumble", "did not reach the player's pad", "dualsense"),
        ("rumble refused", "a rumble (RUMBLE failed EPERM)", "switchpro"),
        ("a held button leaks", ": held (ok", "dualsense"),
        ("a held stick leaks", ": held (ok", "switchpro"),
        ("a held turn leaks", ": held (ok", "switchpro"),
        ("a held turn leaks", ": held (ok", "dualsense"),
        ("a held button comes at the return", ": held (ok", "switchpro"),
        ("a held turn comes at the return", ": held (ok", "dualsense"),
        ("the reader is too slow", "the hold is not proven twice", "switchpro"),
        ("the stick never arrives, the reader is too slow", "a stick and a turn arrive is not proven twice", "dualsense"),
        ("south is east", "the player's south button gives", "switchpro"),
        ("buttons never arrive", "the player's east button gives", "dualsense"),
        ("the stick never arrives", "in the game a stick gave", "dualsense"),
        ("the turn never arrives", "in the game a stick gave", "switchpro"),
        ("a descriptor survives its pad", "the game is over: the game's descriptors read", "dualsense"),
        ("nodes stay", "the game is over: nodes are left", "switchpro"),
        ("a descriptor survives the kill", "ruya-inputd is killed: the game's descriptors read", "dualsense"),
        ("nodes survive the kill", "ruya-inputd is killed: nodes are left", "switchpro"),
        ("the service stays down", "is not back", "dualsense")):
    wrong, c = stepped(broken.split(", "), family)
    check(f"{family}, {broken}: FAIL, and all is put back", any(needle in w for w in wrong) and not c.games and c.routes[-1:] in ([], ["shell"]),
          (needle, wrong))


wrong, c = stepped(["renamed"], "switchpro")
check("renamed nodes: FAIL with their names, and the rest of the family is still checked",
      len(wrong) == 3 and all("named differently: ['Some motion', 'Some pad']" in w for w in wrong) and c.killed, wrong)

with contextlib.redirect_stdout(io.StringIO()) as said:
    wrong, c = stepped(["the reader is slow once"], "switchpro")
check("a queue that dropped once is read a second time and passes, said in the output",
      not wrong and c.routes.count("overlay") == 2 and "NOTE: Pro Controller: the hold is not proven" in said.getvalue(), (wrong, said.getvalue()))

# What the first try read stands: a leak is not tried away because the kernel dropped other events of that hold.
for leak in ("button", "stick", "turn"):
    wrong, c = stepped(["the reader is slow once", "only in the first hold", f"a held {leak} leaks"], "switchpro")
    check(f"a held {leak} in a hold that also dropped events: FAIL at once",
          any(": held (ok" in w for w in wrong) and c.routes.count("overlay") == 1, (wrong, c.routes))

with contextlib.redirect_stdout(io.StringIO()) as said:
    wrong, c = stepped(["the reader is too slow"], "switchpro")
check("a stick and a turn that were read have arrived, also when other events were dropped",
      len(wrong) == 1 and "that a stick" not in said.getvalue(), (wrong, said.getvalue()))


def ended(broken):
    try:
        stepped_on = Fake(broken, "switchpro")
        matched.step(stepped_on, lambda cond, _good, _bad: cond, "switchpro")
    except SystemExit as err:
        return str(err), [g.role for g in stepped_on.games], stepped_on.routes[-1]
    return "", [g.role for g in stepped_on.games], stepped_on.routes[-1]


got = ended(["the game hangs at stop"])
check("a game that hangs at stop: its FAIL, both games closed, the route back",
      got == ("FAIL: the game's process did not answer 'stop' within 15 s", [], "shell"), got)
got = ended(["the game hangs at stop", "and at quit"])
check("also when closing it fails: the other game is closed and the route is back",
      "'quit'" in got[0] and got[1:] == (["pad"], "shell"), got)

# the fault the fake has: a motion node read only afterwards has forgotten a turn
c = Fake(family="switchpro")
c.route("app")
unread = Game(c, "motion")
c.push("motion", (matched.EV_ABS, 3, 102400))
c.sleep(1)
late = unread.events()
check("read only afterwards, the fake's motion node has dropped the turn and says so", matched.dropped(late) and not any(map(matched.turning, late)), late)

# --- run: a kernel without a driver is said, not passed over -----------------------------------------------------
def ran(modules):
    said, checked = io.StringIO(), []

    def console(_probe, _args, family):
        return types.SimpleNamespace(close=lambda: None, has_module=lambda m: m in modules, family=family)
    saved = matched.Console, matched.step
    matched.Console, matched.step = console, lambda c, _expect, family: checked.append(family)
    try:
        with contextlib.redirect_stdout(said):
            n = matched.run(None, None)
    finally:
        matched.Console, matched.step = saved
    return n, checked, said.getvalue()


n, checked, text = ran({"hid_playstation", "hid_nintendo"})
check("both kinds are checked, player lights said as a NOTE", n == 0 and checked == ["dualsense", "switchpro"] and "NOTE: the service does not carry player lights" in text
      and "SKIPPED" not in text, text)
n, checked, text = ran({"hid_playstation"})
check("without hid_nintendo the Switch Pro is SKIPPED with the reason", checked == ["dualsense"] and "SKIPPED: no hid_nintendo" in text, text)

# --- cost --------------------------------------------------------------------------------------------------------
proc = tempfile.mkdtemp()
try:
    os.makedirs(f"{proc}/7/task/7")
    os.makedirs(f"{proc}/7/task/8")
    with open(f"{proc}/7/stat", "w") as f:
        f.write("7 (ruya inputd) x) S " + " ".join(["0"] * 10) + " 150 50 9 9 " + " ".join(["0"] * 30))
    for tid, n in (("7", 12), ("8", 30)):
        with open(f"{proc}/7/task/{tid}/status", "w") as f:
            f.write(f"Name:\tx\nvoluntary_ctxt_switches:\t{n}\nnonvoluntary_ctxt_switches:\t99\n")
    ticks = os.sysconf("SC_CLK_TCK")
    check("CPU time is utime and stime, also with a ')' in the name", matched.cpu_seconds(7, proc) == 200 / ticks, matched.cpu_seconds(7, proc))
    check("the voluntary switches of each thread", matched.switches(7, proc) == {"7": 12, "8": 30}, matched.switches(7, proc))
finally:
    shutil.rmtree(proc)


def costed(pads, cpu, woken):
    wrong = []
    with contextlib.redirect_stdout(io.StringIO()) as said:
        matched.judge_cost(pads, cpu, woken, lambda cond, _good, bad: cond or wrong.append(bad))
    return wrong, said.getvalue()


wrong, text = costed(4, 1.5, 16000)
check("the numbers are printed and pass under the limits", not wrong and "CPU 1.50 s" in text and "16000 voluntary" in text, (wrong, text))
check("an idle service with no pad passes", not costed(0, 0.01, 20)[0])
for name, pads, cpu, woken, needle in (("CPU over the limit", 1, 2.5, 4000, "s of CPU, over 2.4 s"),
                                       ("a busy loop's wake-ups", 0, 0.1, 6001, "wake-ups, over 6000"),
                                       ("the pads' threads are not counted", 4, 1.0, 900, "fewer than the 7200")):
    wrong, _ = costed(pads, cpu, woken)
    check(f"{name}: FAIL", len(wrong) == 1 and needle in wrong[0], wrong)


class Rounds:
    def __init__(self, broken=""):
        self.broken, self.asked, self.samples, self.slept = broken, [], 0, []

    def held(self, pads):
        self.asked.append(pads)
        return not (self.broken == "not held" and pads == 4)

    def sample(self):
        self.samples += 1
        pid = "2" if self.broken == "restarted" and self.samples == 2 else "1"
        pads = self.asked[-1]
        later = self.samples % 2 == 0
        return pid, 0.5 * later, {"1": 100 * later, "2": pads * 4000 * later}

    def there(self, pads):
        return not (self.broken == "gone" and pads == 4)

    def sleep(self, seconds):
        self.slept.append(seconds)


def measured(broken=""):
    m, wrong = Rounds(broken), []

    def expect(cond, _good, bad):
        if not cond:
            wrong.append(bad)
        return cond
    with contextlib.redirect_stdout(io.StringIO()) as said:
        matched.measure(m, expect)
    return wrong, m, said.getvalue()


wrong, m, text = measured()
check("0, 1 and 4 Switch Pros, 60 s each, what each thread did meanwhile",
      not wrong and m.asked == [0, 1, 4] and m.slept == [5, 60] * 3 and "with 4 Switch Pro(s), a held game, 60 s: CPU 0.50 s" in text
      and "16100 voluntary" in text, (wrong, text))
check("a game that is not held: FAIL", measured("not held")[0] == ["no held game with 4 Switch Pro(s)"], measured("not held")[0])
check("a pad gone during the 60 s: FAIL, though the numbers would pass",
      measured("gone")[0] == ["not all 4 pad(s) are there after the 60 s: the numbers count fewer"], measured("gone")[0])
check("the printed numbers say what they are", "estimates for a fault" in text and "stand-ins" in text, text)
check("a service that restarted meanwhile: FAIL", any("was restarted meanwhile" in w for w in measured("restarted")[0]), measured("restarted")[0])


class CostProbe:
    SVC = PATH = IFC = "Input1"
    VM_CHECK_APP, VM_CHECK_ITEM = "test.App", "flatpak:test.App"

    def __init__(self, broken=""):
        self.broken, self.routes, self.made, self.joined, self.closed = broken, [], [], [], 0

    def Bus(self):
        return types.SimpleNamespace(call=lambda _s, _p, _i, _m, args: self.routes.append(args) or "ok", close=lambda: None)

    def uhid_stand_in(self, phys, mac, name, family, period):
        self.made.append((phys, mac, name, family))
        return types.SimpleNamespace(close=lambda: setattr(self, "closed", self.closed + 1))

    def join_by_name(self, _bus, name, profile, _timeout):
        self.joined.append(profile)
        return ("full", 0) if self.broken == "join" else ("ok", len(self.joined))

    def wait_for(self, fn, _timeout):
        return fn()


real = vm_uhid_pad.hid_devices
vm_uhid_pad.hid_devices = lambda phys: [phys]
try:
    p = CostProbe()
    m = matched.Machine(p, types.SimpleNamespace(profile="p1", others="p2,p3,p4"))
    ok = m.held(0) and m.held(1) and m.held(4)
    check("the players of cost: four Switch Pros as the four profiles, the game held at the end",
          ok and p.joined == ["p1", "p2", "p3", "p4"] and {f for *_x, f in p.made} == {"switchpro"} and len(p.made) == 4
          and p.routes[-1][0] == "overlay" and p.routes[-2][0] == "app" and p.routes[-2][-1] == "match", (p.joined, p.routes[-3:]))
    m.close()
    check("and its pads are taken away", p.closed == 4 and p.routes[-1][0] == "shell", (p.closed, p.routes[-1]))
    with contextlib.redirect_stdout(io.StringIO()):
        check("a pad that cannot join holds no game", not matched.Machine(CostProbe("join"), types.SimpleNamespace(profile="p1", others="p2,p3,p4")).held(1))
    check("there looks at every player's pad", m.there(4))
    vm_uhid_pad.hid_devices = lambda phys: [] if phys.endswith("pad3") else [phys]
    check("one pad of four gone is seen", not m.there(4) and m.there(2))
    vm_uhid_pad.hid_devices = lambda phys: []
    check("a player without a pad holds no game", not matched.Machine(CostProbe(), types.SimpleNamespace(profile="p1", others="p2,p3,p4")).held(1))
finally:
    vm_uhid_pad.hid_devices = real

print("some checks FAILED" if fails else "all checks passed")
sys.exit(1 if fails else 0)
