"""Which player holds a controller, asked in a game's sandbox (RUY-2299): the step `seat` of vm-input-probe.py
(vm-input-check.sh seat runs it).

Two stand-in pads that root vouches for are seated as player 1 and 2, first uinput pads in a game that gets Xbox pads,
then DualSense and Switch Pro made through /dev/uhid in a game that gets matched ones (RUY-2305: SDL has each pad once). Player 1 keeps pressing South and player 2 East.
Meanwhile pad-sdl-probe.py runs in a Flatpak sandbox as the profile's user, with the path that SDL gives and the seat
that the SDK (libruya.so) reads there: the pad on which South is heard has to say seat 1, the one with East seat 2.
Then samples/two-players runs there, and player 2 leaves and joins again.
The shell and the compositor must be stopped: the step sets the route itself.
"""
import os
import re
import subprocess
import threading
import time

APP = "org.ruyaos.RomManager"   # its runtime is on every console, and has python3 and SDL 3
FILES = ("pad-sdl-probe.py", "libruya.so", "two-players")
FF_GAIN = 0x60     # EV_FF: below it the number of an effect that is played or stopped, from here on a setting
# The sample's screen is none, and its window may have no focus.
NO_SCREEN = {"SDL_VIDEO_DRIVER": "dummy", "SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS": "1"}
SOUTH, EAST = 0, 1              # SDL's numbers
SECONDS = 3
# What SDL names a button by, as every launch sets it (06 section 5.5): by its place, also on a Nintendo pad.
AS_LAUNCHED = {"SDL_GAMECONTROLLER_USE_BUTTON_LABELS": "0"}
# What SDL calls the pads, how many nodes of each the game can open, the stand-in's family (None: a uinput pad) and
# the word the game's route says for its pads.
KINDS = {"xbox": ("045e:028e", 1, None, "xbox"), "match": ("054c:0ce6", 3, "dualsense", "match"),
         "switch": ("057e:2009", 2, "switchpro", "match")}


def heard(text):
    """What pad-sdl-probe.py --seat printed: the pads ({path, ids, seat, buttons}), and the seat of each node."""
    pads, nodes = {}, {}
    for line in text.splitlines():
        found = re.match(r"\s+pad (\d+) .*\bpath='([^']*)' ids='([^']*)'.*\bseat=(-?\d+)$", line)
        if found:
            pads[found[1]] = {"path": found[2], "ids": found[3], "seat": int(found[4]), "buttons": set()}
        found = re.match(r"\s*[\d.]+ pad (\d+) axes=.* buttons=\[([\d, ]*)\]", line)
        if found and found[1] in pads:
            pads[found[1]]["buttons"] |= {int(b) for b in found[2].split(",") if b.strip()}
        found = re.match(r"\s+node (\S+) seat=(-?\d+)$", line)
        if found:
            nodes[found[1]] = int(found[2])
    return list(pads.values()), nodes


def judge(text, kind, expect):
    """Whether the game heard each player on the pad of that player's seat; `expect` prints one line."""
    ids, parts = KINDS[kind][:2]
    pads, nodes = heard(text)
    if not expect(len(pads) == 2 and all(p["ids"] == ids for p in pads), f"SDL has two pads {ids}",
                  f"SDL has {pads}, not two pads {ids}; it said: {text.strip()[-600:]!r}"):
        return
    counts = re.findall(r"joysticks=(\d+) gamepads=(\d+)$", text, re.M)
    expect(counts[-1:] == [("2", "2")], "SDL lists each pad once: two joysticks, two gamepads",
           f"SDL lists more or fewer than the two pads (joysticks, gamepads): {counts[-1:]}")
    paths = sorted(p["path"] for p in pads)
    expect(all(re.fullmatch(r"/dev/input/event\d+", p) for p in paths), f"their paths are event nodes: {paths}",
           f"the paths that SDL gives are not event nodes: {paths}")
    said = {p["seat"]: p["buttons"] for p in pads}
    expect(said == {1: {SOUTH}, 2: {EAST}}, "player 1's button is heard on the pad of seat 1, player 2's on that of seat 2",
           f"the buttons heard on the pad of each seat: {said}, want {SOUTH} on 1 and {EAST} on 2")
    expect(sorted(nodes.values()) == sorted([1, 2] * parts), f"every node that the game can open says its seat ({len(nodes)})",
           f"the seats of the nodes that the game can open: {nodes}, want {parts} of each")


def judge_sample(text, expect):
    """What two-players said while player 2 left and joined again: each on the place of the seat, and only player 1
    pressed the bottom button."""
    came = re.findall(r"player (\d) (joined|is back): .*, seat (\d), /dev/input/event\d+$", text, re.M)
    want = [("1", "joined", "1"), ("2", "joined", "2"), ("2", "is back", "2")]
    expect(sorted(came[:2]) + came[2:] == want and "player 2 has no controller" in text,
           "the sample has each player on the place of the seat; player 2 leaves and is back",
           f"the sample's players (place, how, seat): {came}, want {want}; it said: {text.strip()[-900:]!r}")
    pressed = sorted(set(re.findall(r"player (\d) pressed ", text)))
    expect(pressed == ["1"], "the sample hears the bottom button from player 1 only", f"the sample heard the bottom button of the players {pressed}")
    expect(text.endswith("two-players: bye\n"), "the sample ends when it is told to", f"the sample's end: {text[-200:]!r}")


class Uinput:
    """A player's uinput pad with the one button that player presses."""

    def __init__(self, probe, seat, name):
        self.probe, self.button = probe, (probe.BTN_SOUTH, probe.BTN_EAST)[seat - 1]
        self.pad = probe.FakePad(0x1234, 0x5670 + seat, f"vm-check/seat{seat}", name)
        self.close = self.pad.close

    def press(self, down):
        self.pad.emit(self.probe.EV_KEY, self.button, int(down))


class Uhid:
    """The same as a DualSense or a Switch Pro."""

    def __init__(self, probe, seat, name, family="dualsense"):
        self.button = ("south", "east")[seat - 1]
        self.stand_in = probe.uhid_stand_in(f"vm-check/seat{seat}", f"02:52:59:22:99:0{seat}", name=name, family=family)
        self.close = self.stand_in.close

    def press(self, down):
        self.stand_in.pad.set_button(self.button, down)


def presses(pads, over):
    down = False
    while not over.wait(0.1):
        down = not down
        for pad in pads:
            pad.press(down)


def sandboxed(user, folder, *command):
    """The command line that runs `command` in the sandbox of a game: `user`'s, with the controllers, `folder` read-only."""
    runtime = subprocess.run(["flatpak", "info", "--show-runtime", APP], capture_output=True, text=True).stdout.strip()
    return ["systemd-run", f"--machine={user}@.host", "--user", "--wait", "--pipe", "--quiet", "--collect", "--no-ask-password",
            "flatpak", "run", "--device=input", f"--filesystem={folder}:ro", *(f"--env={k}={v}" for k, v in (NO_SCREEN | AS_LAUNCHED).items()),
            f"--command={command[0]}", runtime, *command[1:]]


def output_of(command):
    return subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60).stdout


class Program:
    """A program that runs beside the step; what it said so far is in said()."""

    def __init__(self, command):
        # A pipe: the user's systemd may not take a file of root's as the program's output.
        self.process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        self.lines = []
        self.reader = threading.Thread(target=lambda: self.lines.extend(self.process.stdout), daemon=True)
        self.reader.start()

    def said(self):
        return "".join(self.lines)

    def ended(self, seconds):
        """All it said, once it ended by itself; it is ended after `seconds`."""
        try:
            self.process.wait(seconds)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.reader.join(5)
        return self.said()


def sample(probe, args, command, bus, pads, name, expect):
    """samples/two-players in the sandbox; `name` is player 2's pad, who leaves and joins again meanwhile."""
    program = Program(command)
    probe.wait_for(lambda: "player 2 joined" in program.said() and "player 1 pressed" in program.said(), 10)
    bus.call(probe.SVC, probe.PATH, probe.IFC, "LeavePlayer", [2])
    probe.wait_for(lambda: "player 2 has no controller" in program.said(), 5)
    probe.join_by_name(bus, name, args.other, 10)
    judge_sample(program.ended(30), expect)
    if isinstance(pads[0], Uinput):   # a uinput stand-in counts the rumbles that reach it
        plays = [sum(1 for code, value in p.pad.played if value and code < FF_GAIN) for p in pads]
        expect(plays[0] and not plays[1], "its rumble reaches player 1's pad only", f"the rumbles that reached player 1's and 2's pad: {plays}")


def played(probe, args, kind, expect, step):
    """Runs `step` while two players press, in a game that gets `kind` of pads."""
    names = [f"RuyaOS Check Seat {seat}" for seat in (1, 2)]
    pads, bus, over = [], None, threading.Event()
    pressing = threading.Thread(target=presses, args=(pads, over), daemon=True)
    try:
        family, word = KINDS[kind][2:]
        for seat, name in enumerate(names, 1):
            pads.append(Uhid(probe, seat, name, family) if family else Uinput(probe, seat, name))
        bus = probe.Bus()

        def route(name, instance="", app="", want=""):
            item = probe.VM_CHECK_ITEM if app else ""
            return bus.call(probe.SVC, probe.PATH, probe.IFC, "SetRoute", [name, instance, app, item, args.profile, want])

        said = [route("shell"), probe.join_by_name(bus, names[0], args.profile, 10), probe.join_by_name(bus, names[1], args.other, 10)]
        if not expect(said == ["ok", ("ok", 1), ("ok", 2)], f"{kind}: two pads are seated as player 1 and 2", f"{kind}: the pads are not seated: {said}"):
            return
        said = route("app", f"vm-check-seat-{kind}", probe.VM_CHECK_APP, word)
        ready = probe.wait_for(lambda: sum(d.get("name") in names and bool(d.get("routed")) for d in (probe.devices() or [])) == 2, 5)
        if expect(said == "ok" and ready, f"{kind}: both have their pad in the game", f"{kind}: the game's pads are not ready: {said}"):
            pressing.start()
            step(bus, pads, names)
    finally:
        over.set()
        if pressing.is_alive():
            pressing.join()
        if bus:
            route("shell")
            bus.close()
        for pad in pads:
            pad.close()


def run(probe, args):
    """The step `seat`: its number of FAILs."""
    fails = 0

    def expect(cond, good, wrong):
        nonlocal fails
        fails += 0 if cond else 1
        print(f"PASS: {good}" if cond else f"FAIL: {wrong}", flush=True)
        return cond

    folder = os.path.dirname(os.path.abspath(__file__))
    script, library, game = (os.path.join(folder, f) for f in FILES)
    user = f"ruya-{args.profile}"
    for kind in KINDS:
        def step(bus, pads, names):
            for api in ("sdl3", "sdl2"):
                print(f"--- {kind}, {api} in the sandbox", flush=True)
                judge(output_of(sandboxed(user, folder, "python3", script, api, "--seconds", str(SECONDS), "--seat", library)), kind, expect)
            print(f"--- {kind}, samples/two-players in the sandbox", flush=True)
            command = sandboxed(user, folder, "timeout", "-s", "TERM", "12", game, "--windowed")
            sample(probe, args, command, bus, pads, names[1], expect)

        played(probe, args, kind, expect, step)
    return fails
