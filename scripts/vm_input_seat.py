"""Which player holds a controller, asked in a game's sandbox (RUY-2299): the step `seat` of vm-input-probe.py
(vm-input-check.sh seat runs it).

Two stand-in pads that root vouches for are seated as player 1 and 2, first uinput pads in a game that gets Xbox pads,
then DualSense made through /dev/uhid in a game that gets matched ones. Player 1 keeps pressing South and player 2 East.
Meanwhile pad-sdl-probe.py runs in a Flatpak sandbox as the profile's user, with the path that SDL gives and the seat
that the SDK (libruya.so) reads there: the pad on which South is heard has to say seat 1, the one with East seat 2.
The shell and the compositor must be stopped: the step sets the route itself.
"""
import os
import re
import subprocess
import threading
import time

APP = "org.ruyaos.RomManager"   # its runtime is on every console, and has python3 and SDL 3
FILES = ("pad-sdl-probe.py", "libruya.so")
SOUTH, EAST = 0, 1              # SDL's numbers
SECONDS = 3
# What SDL calls the pads, and how many nodes of each the game can open.
KINDS = {"xbox": ("045e:028e", 1), "match": ("054c:0ce6", 3)}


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
    ids, parts = KINDS[kind]
    pads, nodes = heard(text)
    if not expect(len(pads) == 2 and all(p["ids"] == ids for p in pads), f"SDL has two pads {ids}",
                  f"SDL has {pads}, not two pads {ids}; it said: {text.strip()[-600:]!r}"):
        return
    paths = sorted(p["path"] for p in pads)
    expect(all(re.fullmatch(r"/dev/input/event\d+", p) for p in paths), f"their paths are event nodes: {paths}",
           f"the paths that SDL gives are not event nodes: {paths}")
    said = {p["seat"]: p["buttons"] for p in pads}
    expect(said == {1: {SOUTH}, 2: {EAST}}, "player 1's button is heard on the pad of seat 1, player 2's on that of seat 2",
           f"the buttons heard on the pad of each seat: {said}, want {SOUTH} on 1 and {EAST} on 2")
    expect(sorted(nodes.values()) == sorted([1, 2] * parts), f"every node that the game can open says its seat ({len(nodes)})",
           f"the seats of the nodes that the game can open: {nodes}, want {parts} of each")


class Uinput:
    """A player's uinput pad with the one button that player presses."""

    def __init__(self, probe, seat, name):
        self.probe, self.button = probe, (probe.BTN_SOUTH, probe.BTN_EAST)[seat - 1]
        self.pad = probe.FakePad(0x1234, 0x5670 + seat, f"vm-check/seat{seat}", name)
        self.close = self.pad.close

    def press(self, down):
        self.pad.emit(self.probe.EV_KEY, self.button, int(down))


class Uhid:
    """The same as a DualSense."""

    def __init__(self, probe, seat, name):
        self.button = ("south", "east")[seat - 1]
        self.stand_in = probe.uhid_stand_in(f"vm-check/seat{seat}", f"02:52:59:22:99:0{seat}", name=name)
        self.close = self.stand_in.close

    def press(self, down):
        self.stand_in.pad.set_button(self.button, down)


def presses(pads, over):
    down = False
    while not over.wait(0.1):
        down = not down
        for pad in pads:
            pad.press(down)


def in_sandbox(user, folder, *command):
    """What `command` prints in the sandbox of a game: `user`'s, with the controllers, and `folder` read-only."""
    runtime = subprocess.run(["flatpak", "info", "--show-runtime", APP], capture_output=True, text=True).stdout.strip()
    done = subprocess.run(["systemd-run", f"--machine={user}@.host", "--user", "--wait", "--pipe", "--quiet", "--collect",
                           "--no-ask-password", "flatpak", "run", "--device=input", f"--filesystem={folder}:ro",
                           f"--command={command[0]}", runtime, *command[1:]],
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60)
    return done.stdout


def played(probe, args, kind, expect, step):
    """Runs `step` while two players press, in a game that gets `kind` of pads."""
    names = [f"RuyaOS Check Seat {seat}" for seat in (1, 2)]
    pads, bus, over = [], None, threading.Event()
    pressing = threading.Thread(target=presses, args=(pads, over), daemon=True)
    try:
        for seat, name in enumerate(names, 1):
            pads.append((Uhid if kind == "match" else Uinput)(probe, seat, name))
        bus = probe.Bus()

        def route(name, instance="", app="", want=""):
            return bus.call(probe.SVC, probe.PATH, probe.IFC, "SetRoute", [name, instance, app, args.profile, want])

        said = [route("shell"), probe.join_by_name(bus, names[0], args.profile, 10), probe.join_by_name(bus, names[1], args.other, 10)]
        if not expect(said == ["ok", ("ok", 1), ("ok", 2)], f"{kind}: two pads are seated as player 1 and 2", f"{kind}: the pads are not seated: {said}"):
            return
        said = route("app", f"vm-check-seat-{kind}", probe.VM_CHECK_APP, kind)
        ready = probe.wait_for(lambda: sum(d.get("name") in names and bool(d.get("routed")) for d in (probe.devices() or [])) == 2, 5)
        if expect(said == "ok" and ready, f"{kind}: both have their pad in the game", f"{kind}: the game's pads are not ready: {said}"):
            pressing.start()
            step()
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
    script, library = (os.path.join(folder, f) for f in FILES)
    user = f"ruya-{args.profile}"
    for kind in KINDS:
        def step():
            for api in ("sdl3", "sdl2"):
                print(f"--- {kind}, {api} in the sandbox", flush=True)
                judge(in_sandbox(user, folder, "python3", script, api, "--seconds", str(SECONDS), "--seat", library), kind, expect)

        played(probe, args, kind, expect, step)
    return fails
