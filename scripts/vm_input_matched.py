"""The pads ruya-inputd makes like the player's own, checked from outside (RUY-2305, 06-input.md section 5.5): the steps
`matched` (vm-input-check.sh match runs it) and `cost` (vm-input-check.sh cost) of vm-input-probe.py.

A stand-in DualSense and a stand-in Switch Pro that root vouches for (vm_uhid_pad.py) play the player's pad, so the
service makes one of each. The "game" is vm-input-probe.py's Game: a process of the profile's user that keeps its
descriptor, as a game does. `matched` judges; everything it knows of the machine comes through a Console, which
test-vm-input-matched.py replaces. The shell and the compositor must be stopped: the step sets the route itself.
Motion, touch, clock and uniq are `motion`'s (vm_input_motion.py), what SDL sees is `seat`'s. Copy this file next to
vm-input-probe.py.
"""
import json
import os
import subprocess
import time

import vm_input_motion as motion

EV_KEY, EV_ABS = 1, 3
BTN_SOUTH, BTN_EAST = 0x130, 0x131
STICKS = (0, 1, 3, 4)           # ABS_X, ABS_Y, ABS_RX, ABS_RY of the pad's node
TURN = (3, 4, 5)                # ABS_RX, ABS_RY, ABS_RZ of a motion node: the turn rate
# What the driver of the player's Switch Pro sends it while nobody rumbles.
SWITCH_QUIET = "0001404000014040"
# For each family: what the service's pad is called (06 section 5.5), its ids, the nodes a game gets and the others.
KINDS = {
    "dualsense": {"name": "DualSense Wireless Controller", "ids": "054c:0ce6", "parts": ["motion", "pad", "touchpad"],
                  "closed": ["jack"], "module": "hid_playstation"},
    "switchpro": {"name": "Pro Controller", "ids": "057e:2009", "parts": ["motion", "pad"], "closed": [],
                  "module": "hid_nintendo"},
}

# ---- cost ---------------------------------------------------------------------------------------------------
# 06 section 5.5: a Switch Pro is never silent, 66 reports a second each, also while its game is held, and the
# stand-in of the player's pad costs the service something too. The budget is "nothing noticeable while held"; these
# are limits for a fault (a busy loop, a wake-up per report many times over), not the budget: the numbers are printed
# for the reader to judge.
PADS = (0, 1, 4)
SECONDS = 60
# CPU seconds in 60 s: 2 % of one core for the service itself and 2 % more for each pad (the Python stand-in that
# measured the design took 1.1 % for one pad).
CPU_LIMIT = (1.2, 1.2)
# Voluntary context switches in 60 s: 100 a second for the service and 200 a second for each pad (three times 66).
SWITCH_LIMIT = (6000, 12000)
# A pad that reports 66 times a second wakes its thread at least 30 times a second: fewer, and the count does not
# see the pads' threads.
SWITCH_FLOOR = 1800


def role(name, base):
    """Which node of a pad called `base` the input device `name` is; `name` itself for one of no pad of that name."""
    if base not in name:
        return name
    for word, what in (("Touchpad", "touchpad"), ("Motion", "motion"), ("IMU", "motion"), ("Headset Jack", "jack")):
        if word in name:
            return what
    return "pad"


def rumbled(outputs):
    """Whether what the player's pad was sent (vm_uhid_pad.py's words) moves a motor."""
    for line in outputs:
        said = line.split(") ", 1)[-1]
        if said.startswith("rumble ") and said.split()[1] != SWITCH_QUIET:
            return True
        for word in said.replace(",", " ").split():
            side, _, level = word.partition("=")
            if side in ("left", "right") and level.isdigit() and int(level):
                return True
    return False


def off_centre(event, ranges):
    """Whether an EV_ABS event of the pad's node is a stick a tenth of its way or more from its centre."""
    kind, code, value = event
    if kind != EV_ABS or code not in STICKS:
        return False
    low, high = ranges[str(code)][:2]
    return abs(value - (low + high) / 2) > (high - low) / 10


def turning(event):
    return event[0] == EV_ABS and event[1] in TURN and event[2] != 0


def presses(events):
    return [code for kind, code, value in events if kind == EV_KEY and value == 1]


class Console(motion.Console):
    """The machine for one family: the player's stand-in of it, ruya-inputd's route, and the pad it makes."""

    def __init__(self, probe, args, family):
        super().__init__(probe, args.profile, family=family)
        self.user, self.other = f"ruya-{args.profile}", args.other

    def has_module(self, module):
        return os.path.isdir(f"/sys/module/{module}")

    def ours(self):
        """(node, name) of every node of the service's pad for player 1."""
        import vm_uhid_pad
        subprocess.run(["udevadm", "settle", "--timeout=10"])
        return [n for hid in vm_uhid_pad.hid_devices(motion.OUR_PHYS) for n in vm_uhid_pad.nodes_of(hid)]

    def state(self, node):
        return self.probe.match_state(node)

    def locked(self):
        return self.probe.MATCH_LOCKED

    def opens(self, user, node, write):
        return self.probe.opens_as(user, node, write)[0]

    def listed(self):
        return [d.get("name", "") for d in (self.probe.devices() or [])]

    def game(self, node):
        return self.probe.Game(self.user, node)

    def forget_outputs(self):
        self.stand_in.outputs.clear()

    def outputs(self):
        return list(self.stand_in.outputs)

    def kill_service(self):
        subprocess.run(["systemctl", "kill", "--signal=KILL", "ruya-inputd"], check=True)

    def service_back(self, before):
        """Whether another ruya-inputd than `before` answers and has seen the player's pad."""
        return self.probe.wait_for(lambda: self.service_pid() not in ("", "0", before) and motion.NAME in self.listed(), 15, 0.2)


def step(c, expect, family):
    """One family on the console `c`; `expect(cond, good, wrong)` prints one line."""
    kind = KINDS[family]
    name, parts = kind["name"], kind["parts"]
    games = []

    def joined():
        said = c.seat()
        return expect(said == "ok", f"{name}: the player's stand-in is player 1", f"{name}: the stand-in could not be seated: {said}")

    def made():
        """The pad's nodes by what they are, once the route `app` made them; None with a FAIL."""
        said = c.route("app")
        nodes = c.ours()
        hidraw = [n for n, what in nodes if what == "hidraw"]
        found = [(role(what, name), n) for n, what in nodes if "/event" in n]
        events = dict(found)
        whole = said == "ok" and sorted(what for what, _ in found) == sorted(parts + kind["closed"]) and len(hidraw) == 1
        if not expect(whole, f"{name}: the service made it, {len(events)} event nodes and a hidraw node, called {sorted(w for _, w in nodes)}",
                      f"{name}: the route said {said}; its nodes are {nodes}, want {parts + kind['closed']} and one hidraw"):
            return None
        return nodes, events, hidraw[0]

    def game(node):
        games.append(c.game(node))
        return games[-1]

    def gone(open_games, what):
        said = [g.events(2000) for g in open_games]
        expect(all(s == "ERR ENODEV" for s in said), f"{name}: {what}: the game's descriptors end (ENODEV)",
               f"{name}: {what}: the game's descriptors read {said}, not ENODEV")
        expect(c.within(5, lambda: not c.ours()), f"{name}: {what}: its nodes are gone", f"{name}: {what}: nodes are left: {c.ours()}")

    try:
        if not joined():
            return
        c.pad.neutral()
        found = made()
        if not found:
            return
        nodes, events, hidraw = found

        locked = c.locked()
        entry = {**locked, "acl": sorted(locked["acl"] + [f"user:{c.user}:rw-", "mask::rw-"])}
        for node, what in nodes:
            want = entry if role(what, name) in parts and "/event" in node else locked
            c.within(3, lambda: c.state(node) == want)   # the entry comes a moment after the route
            have = c.state(node)
            expect(have == want, f"{name}: {node} ({what}) is ruya-input's, {'with the player only' if want is entry else 'with nobody'}",
                   f"{name}: {node} ({what}): {have}, want {want}")
        for user, barred in ((c.user, [hidraw]), (c.other, [n for n, _ in nodes])):
            for write in (False, True):
                opened = [n for n in barred if c.opens(user, n, write)]
                expect(not opened, f"{name}: {user} cannot open {len(barred)} of its nodes for {'writing' if write else 'reading'}",
                       f"{name}: {user} opens {opened} for {'writing' if write else 'reading'}")
        expect(c.within(3, lambda: not any(c.reads(n) for n, _ in nodes)), f"{name}: ruya-inputd holds none of its nodes open",
               f"{name}: ruya-inputd holds {[n for n, _ in nodes if c.reads(n)]} open")
        expect(not any(name in n for n in c.listed()), f"{name}: ruya-inputd does not list it as a controller", f"{name}: ruya-inputd lists its own pad: {c.listed()}")

        pad, sensors = game(events["pad"]), game(events["motion"])
        opened = all(g.hello.startswith("OPEN ok ") for g in (pad, sensors))
        if not expect(opened, f"{name}: the player's game opens its pad and motion nodes",
                      f"{name}: the player's game: {pad.hello!r}, {sensors.hello!r}"):
            return
        info = json.loads(pad.hello[8:])
        expect(info["id"].split(":")[:3] == ["0003"] + kind["ids"].split(":"), f"{name}: a USB pad {kind['ids']} ({info['id']})",
               f"{name}: the game reads the ids {info['id']}, want bus 0003 and {kind['ids']}")

        c.forget_outputs()
        said = pad.ask("rumble")
        expect(said.startswith("RUMBLE ") and "failed" not in said and c.within(3, lambda: rumbled(c.outputs())),
               f"{name}: the game's rumble reaches the player's pad", f"{name}: a rumble ({said}) did not reach the player's pad: {c.outputs()[-6:]}")

        # Held: what the player does now is not the game's, also not later from the descriptor it kept.
        said = c.route("overlay")
        c.sleep(0.5)
        for g in (pad, sensors):
            g.events(200)
        c.pad.set_button("east", True)
        c.pad.set_axis("lx", 255)
        c.pad.gyro = motion.GYRO
        c.sleep(1)
        c.pad.neutral()
        c.sleep(1)
        back = c.route("app")
        late, turned = pad.events(500), sensors.events(500)
        quiet = (said == back == "ok" and isinstance(late, list) and isinstance(turned, list) and not presses(late)
                 and not any(off_centre(e, info["abs"]) for e in late) and not any(map(turning, turned)))
        expect(quiet, f"{name}: after a hold the game reads nothing of what the player did meanwhile",
               f"{name}: held ({said}, back {back}), the game then read {late} on the pad and {turned if not isinstance(turned, list) else [e for e in turned if turning(e)][:8]} on the motion")

        # The same things in the game do arrive (so the silence above means something), the buttons by their place.
        for button, code in (("south", BTN_SOUTH), ("east", BTN_EAST)):
            c.pad.set_button(button, True)
            heard = pad.events_until(lambda got: code in presses(got))
            c.pad.set_button(button, False)
            expect(isinstance(heard, list) and presses(heard) == [code], f"{name}: the player's {button} button is {button} in the game",
                   f"{name}: the player's {button} button gives the game {heard}")
            pad.events(200)
        c.pad.set_axis("lx", 255)
        c.pad.gyro = motion.GYRO
        heard = pad.events_until(lambda got: any(off_centre(e, info["abs"]) for e in got))
        turned = sensors.events_until(lambda got: any(map(turning, got)))
        c.pad.neutral()
        expect(isinstance(heard, list) and any(off_centre(e, info["abs"]) for e in heard) and isinstance(turned, list) and any(map(turning, turned)),
               f"{name}: and its stick and turn arrive", f"{name}: in the game a stick gave {heard}, a turn {str(turned)[:300]}")

        c.home()
        gone([pad, sensors], "the game is over")

        found = made()
        if not found:
            return
        kept = game(found[1]["pad"])
        expect(kept.hello.startswith("OPEN ok "), f"{name}: the next game opens its pad", f"{name}: the next game: {kept.hello!r}")
        before = c.service_pid()
        c.kill_service()
        gone([kept], "ruya-inputd is killed")
        if not expect(c.service_back(before), f"{name}: ruya-inputd is back and has the player's pad",
                      f"{name}: ruya-inputd is not back with the player's pad: {c.listed()}"):
            return
        if joined():
            made()
    finally:
        for g in games:
            g.close()
        c.home()


def run(probe, args):
    """The step `matched`: its number of FAILs."""
    fails = 0

    def expect(cond, good, wrong):
        nonlocal fails
        fails += 0 if cond else 1
        print(f"PASS: {good}" if cond else f"FAIL: {wrong}", flush=True)
        return cond

    print("SKIPPED: player lights: ruya-inputd answers the driver and does not carry them to the player's pad (06 section 5.5)")
    for family, kind in KINDS.items():
        with motion.putting_back() as undo:
            c = Console(probe, args, family)
            undo.append(c.close)
            if c.has_module(kind["module"]):
                step(c, expect, family)
            else:
                print(f"SKIPPED: no {kind['module']} in this kernel: the {kind['name']} is not checked")
    return fails


def cpu_seconds(pid, proc="/proc"):
    """utime + stime of the process."""
    with open(f"{proc}/{pid}/stat") as f:
        after = f.read().rsplit(")", 1)[1].split()
    return (int(after[11]) + int(after[12])) / os.sysconf("SC_CLK_TCK")


def switches(pid, proc="/proc"):
    """voluntary_ctxt_switches of each thread of the process."""
    out = {}
    for tid in os.listdir(f"{proc}/{pid}/task"):
        with open(f"{proc}/{pid}/task/{tid}/status") as f:
            out[tid] = next(int(l.split()[1]) for l in f if l.startswith("voluntary_ctxt_switches:"))
    return out


def judge_cost(pads, cpu, woken, expect):
    """One round: the numbers, and whether they are under the limits (above)."""
    print(f"cost with {pads} Switch Pro(s), a held game, {SECONDS} s: CPU {cpu:.2f} s (utime+stime), {woken} voluntary context switches", flush=True)
    cpu_limit = CPU_LIMIT[0] + pads * CPU_LIMIT[1]
    woken_limit = SWITCH_LIMIT[0] + pads * SWITCH_LIMIT[1]
    expect(cpu <= cpu_limit, f"{pads} pad(s): CPU under {cpu_limit:.1f} s", f"{pads} pad(s): {cpu:.2f} s of CPU, over {cpu_limit:.1f} s")
    expect(woken <= woken_limit, f"{pads} pad(s): under {woken_limit} wake-ups", f"{pads} pad(s): {woken} wake-ups, over {woken_limit}")
    if pads:
        expect(woken >= pads * SWITCH_FLOOR, f"{pads} pad(s): their reports are in the count",
               f"{pads} pad(s): {woken} wake-ups, fewer than the {pads * SWITCH_FLOOR} their reports alone make")


class Machine:
    """The players of `cost`: a stand-in Switch Pro each, and a game that is held."""

    def __init__(self, probe, args):
        self.probe, self.profiles = probe, [args.profile, *args.others.split(",")]
        self.bus, self.stand_ins = probe.Bus(), []

    def route(self, route, instance="", app="", pads=""):
        p = self.probe
        item = p.VM_CHECK_ITEM if app else ""
        return self.bus.call(p.SVC, p.PATH, p.IFC, "SetRoute", [route, instance, app, item, self.profiles[0], pads])

    def held(self, pads):
        """Whether a game is held with `pads` players, each with a Switch Pro."""
        import vm_uhid_pad
        if self.route("shell") != "ok":
            return False
        while len(self.stand_ins) < pads:
            n = len(self.stand_ins) + 1
            name = f"RuyaOS Check Cost {n}"
            self.stand_ins.append(self.probe.uhid_stand_in(f"vm-check/cost{n}", f"02:52:59:23:05:0{n}", name=name,
                                                           family="switchpro", period=0.015))
            said = self.probe.join_by_name(self.bus, name, self.profiles[n - 1], 10)
            if said != ("ok", n):
                print(f"{name} could not join as player {n}: {said}")
                return False
        run = ("vm-check-cost", self.probe.VM_CHECK_APP, "match")

        def there():
            return all(vm_uhid_pad.hid_devices(f"ruya-input/pad{n}") for n in range(1, pads + 1))
        return self.route("app", *run) == "ok" and self.probe.wait_for(there, 10) and self.route("overlay", *run) == "ok"

    def sample(self):
        pid = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "ruya-inputd"], capture_output=True, text=True).stdout.strip()
        return pid, cpu_seconds(pid), switches(pid)

    def sleep(self, seconds):
        time.sleep(seconds)

    def close(self):
        for stand_in in self.stand_ins:
            stand_in.close()
        self.route("shell")
        self.bus.close()


def measure(m, expect):
    for pads in PADS:
        if not expect(m.held(pads), f"a game is held with {pads} Switch Pro(s)", f"no held game with {pads} Switch Pro(s)"):
            return
        m.sleep(5)   # what making the pads costs is over
        pid, cpu, before = m.sample()
        m.sleep(SECONDS)
        now, cpu_after, after = m.sample()
        if not expect(pid == now, f"ruya-inputd ran through the {SECONDS} s", f"ruya-inputd was restarted meanwhile (pid {pid}, then {now})"):
            return
        judge_cost(pads, cpu_after - cpu, sum(n - before.get(tid, 0) for tid, n in after.items()), expect)


def cost(probe, args):
    """The step `cost`: its number of FAILs."""
    fails = 0

    def expect(cond, good, wrong):
        nonlocal fails
        fails += 0 if cond else 1
        print(f"PASS: {good}" if cond else f"FAIL: {wrong}", flush=True)
        return cond

    with motion.putting_back() as undo:
        m = Machine(probe, args)
        undo.append(m.close)
        measure(m, expect)
    return fails
