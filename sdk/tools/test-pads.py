#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""Two controllers for a Linux PC that has none: Xbox 360 pads as a game gets them on RuyaOS, made through /dev/uinput.

    sudo python3 test-pads.py              two controllers; then type commands, `help` lists them
    sudo python3 test-pads.py --seats      they also say player 1 and 2, as on RuyaOS (ruya_input_seat gives 1 and 2)
    sudo python3 test-pads.py "unplug 2" "wait 1" "plug 2"      runs these commands and ends

Needs Python 3 and nothing else. Your game runs as yourself, beside it. The controllers are gone when it ends.
It cannot make the DualSense that a game can also get on RuyaOS: the kernel makes that one from /dev/uhid.
"""
import argparse
import errno
import glob
import os
import select
import struct
import sys
import threading
import time

try:
    import fcntl
except ImportError:
    sys.exit("test-pads: Linux only: it makes the controllers through /dev/uinput")

HELP = """\
  plug 1            controller 1 is connected        (both are, at the start)
  unplug 1          it is gone
  press 1 south     a short press: south east west north l1 r1 l3 r3 back start up down left right
  move 1 left       the left stick, held: left right up down, or stop
  wait 2            seconds
  quit"""

# linux/input-event-codes.h: what the kernel's xpad driver declares for an Xbox 360 pad, and RuyaOS for its own.
EV_SYN, EV_KEY, EV_ABS, EV_FF, EV_UINPUT = 0, 1, 3, 0x15, 0x0101
FF_RUMBLE = 0x50
BUTTONS = {"south": 0x130, "east": 0x131, "west": 0x133, "north": 0x134, "l1": 0x136, "r1": 0x137, "back": 0x13A,
           "start": 0x13B, "l3": 0x13D, "r3": 0x13E}
GUIDE = 0x13C   # declared, since games count the buttons, and never pressed: it is the console's
STICK = (-32768, 32767, 16, 128)
AXES = {0: STICK, 1: STICK, 2: (0, 255, 0, 0), 3: STICK, 4: STICK, 5: (0, 255, 0, 0), 16: (-1, 1, 0, 0), 17: (-1, 1, 0, 0)}
WAYS = {"left": (0, -1), "right": (0, 1), "up": (1, -1), "down": (1, 1)}   # the axis, and which way
D_PAD = 16      # the first of its two axes

# linux/uinput.h
UI_DEV_CREATE, UI_DEV_DESTROY, UI_DEV_SETUP, UI_ABS_SETUP = 0x5501, 0x5502, 0x405C5503, 0x401C5504
UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT, UI_SET_FFBIT, UI_SET_PHYS = 0x40045564, 0x40045565, 0x40045567, 0x4004556B, 0x4008556C
UI_GET_SYSNAME = 0x8040552C
UI_BEGIN_FF_UPLOAD, UI_END_FF_UPLOAD, UI_BEGIN_FF_ERASE, UI_END_FF_ERASE = 0xC06855C8, 0x406855C9, 0xC00C55CA, 0x400C55CB
UI_FF_UPLOAD, UI_FF_ERASE = 1, 2
EVENT = struct.Struct("llHHi")


def say(text):
    print("test-pads: " + text, flush=True)


class Pad:
    """One controller, from its connection to its removal."""

    def __init__(self, number, phys):
        self.number = number
        self.fd = os.open("/dev/uinput", os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC)
        try:
            self._make(phys)
        except OSError:
            os.close(self.fd)
            raise
        self.strong = {}   # an uploaded effect's number: whether it moves a motor
        self.over = threading.Event()
        self.motors = threading.Thread(target=self._answer, daemon=True)
        self.motors.start()

    def _make(self, phys):
        def ask(request, value=0):
            fcntl.ioctl(self.fd, request, value)

        ask(UI_SET_PHYS, phys.encode() + b"\0")
        for kind in (EV_KEY, EV_ABS, EV_FF):
            ask(UI_SET_EVBIT, kind)
        for button in sorted([*BUTTONS.values(), GUIDE]):
            ask(UI_SET_KEYBIT, button)
        for axis, (low, high, fuzz, flat) in AXES.items():
            ask(UI_SET_ABSBIT, axis)
            ask(UI_ABS_SETUP, struct.pack("H2x6i", axis, 0, low, high, fuzz, flat, 0))
        ask(UI_SET_FFBIT, FF_RUMBLE)
        name = f"Test Controller {self.number}".encode()
        ask(UI_DEV_SETUP, struct.pack("4H80sI", 3, 0x045E, 0x028E, 0x0114, name, 16))
        ask(UI_DEV_CREATE)

    def node(self):
        """Its /dev/input/event<n>, as a game opens it."""
        name = bytearray(64)
        fcntl.ioctl(self.fd, UI_GET_SYSNAME, name)
        for _ in range(40):   # the first controller since the PC started waits for the kernel's evdev module
            found = glob.glob("/sys/devices/virtual/input/" + name.split(b"\0")[0].decode() + "/event*")
            if found:
                return "/dev/input/" + os.path.basename(found[0])
            time.sleep(0.05)
        return "no event node"

    def _answer(self):
        """The motors. A game that uploads a rumble waits until this has answered."""
        while not self.over.is_set():
            if not select.select([self.fd], [], [], 0.1)[0]:
                continue
            for _, _, kind, code, value in EVENT.iter_unpack(os.read(self.fd, EVENT.size * 16)):
                self.motor_event(kind, code, value)

    def motor_event(self, kind, code, value):
        if kind == EV_UINPUT and code == UI_FF_UPLOAD:
            effect = self._done(UI_BEGIN_FF_UPLOAD, UI_END_FF_UPLOAD, 104, value)
            number, = struct.unpack_from("h", effect, 10)
            self.strong[number] = any(struct.unpack_from("2H", effect, 24))
        elif kind == EV_UINPUT and code == UI_FF_ERASE:
            self._done(UI_BEGIN_FF_ERASE, UI_END_FF_ERASE, 12, value)
        elif kind == EV_FF and value and self.strong.get(code):   # SDL ends a rumble with an effect of strength 0
            say(f"controller {self.number} rumbles")

    def _done(self, begin, end, size, request):
        answer = bytearray(size)   # the request's number, then what we say of it: 0, it worked
        struct.pack_into("I", answer, 0, request)
        fcntl.ioctl(self.fd, begin, answer)
        struct.pack_into("i", answer, 4, 0)
        fcntl.ioctl(self.fd, end, bytes(answer))
        return answer

    def send(self, kind, code, value):
        os.write(self.fd, EVENT.pack(0, 0, kind, code, value) + EVENT.pack(0, 0, EV_SYN, 0, 0))

    def press(self, button):
        if button in WAYS:
            axis, way = WAYS[button]
            kind, code, value = EV_ABS, D_PAD + axis, way
        else:
            kind, code, value = EV_KEY, BUTTONS[button], 1
        self.send(kind, code, value)
        time.sleep(0.1)
        self.send(kind, code, 0)

    def move(self, way):
        axis, towards = WAYS.get(way, (None, 0))
        for each in (0, 1):
            self.send(EV_ABS, each, towards * 32767 if each == axis else 0)

    def unplug(self):
        self.over.set()
        self.motors.join()
        fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        os.close(self.fd)


class Pads:
    def __init__(self, seats):
        self.phys = "ruya-input/pad{}" if seats else "test-pads/{}"
        self.pads = {}

    def plug(self, number):
        if number in self.pads:
            say(f"controller {number} is connected already")
            return
        self.pads[number] = pad = Pad(number, self.phys.format(number))
        say(f"controller {number} is connected: {pad.node()}")

    def unplug(self, number):
        if number not in self.pads:
            say(f"controller {number} is not connected")
            return
        self.pads.pop(number).unplug()
        say(f"controller {number} is gone")

    def run(self, line):
        """One command: False when it was the last; ValueError for what is none."""
        do, *rest = line.lower().split() or [""]
        number = int(rest[0]) if rest and rest[0] in ("1", "2") else 0
        if (do, rest) == ("", []):
            return True
        if (do, rest) == ("quit", []):
            return False
        if (do, rest) == ("help", []):
            print(HELP, flush=True)
        elif do == "wait" and len(rest) == 1 and rest[0].replace(".", "", 1).isdecimal():
            time.sleep(float(rest[0]))
        elif do in ("plug", "unplug") and number and len(rest) == 1:
            getattr(self, do)(number)
        elif number and len(rest) == 2 and rest[1] in {"press": {**BUTTONS, **WAYS}, "move": {**WAYS, "stop": 0}}.get(do, ()):
            if number in self.pads:
                getattr(self.pads[number], do)(rest[1])
            else:
                say(f"controller {number} is not connected")
        else:
            raise ValueError(line)
        return True

    def close(self):
        for number in list(self.pads):
            self.unplug(number)


def why_not(error):
    if error.errno in (errno.ENOENT, errno.ENODEV):
        return "there is no /dev/uinput. Load the kernel's module: sudo modprobe uinput"
    if error.errno in (errno.EACCES, errno.EPERM):
        return "you may not open /dev/uinput. Run this script with sudo (your game runs as yourself)"
    return f"/dev/uinput: {error.strerror}"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], epilog="commands:\n" + HELP,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--seats", action="store_true", help="the controllers say player 1 and player 2, as on RuyaOS")
    ap.add_argument("commands", nargs="*", metavar="COMMAND", help="run these and end, instead of reading them")
    args = ap.parse_args()
    pads = Pads(args.seats)
    try:
        for number in (1, 2):
            pads.plug(number)
        if not args.commands:
            print(HELP, flush=True)
        for line in args.commands or sys.stdin:
            try:
                if not pads.run(line):
                    break
            except ValueError:
                say(f"no such command: {line.strip()} (try help)")
                if args.commands:
                    return 2
    except KeyboardInterrupt:
        pass
    except OSError as error:
        say(why_not(error))
        return 1
    finally:
        pads.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
