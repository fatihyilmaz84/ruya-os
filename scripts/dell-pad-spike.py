#!/usr/bin/env python3
"""Virtual DualSense and Switch Pro probes on the Dell (RUY-449). Run as root.

A prototype for docs/specs/06-input.md section 1b, not the product's code. The HID descriptors
below are our own: they declare the reports the kernel's drivers and SDL read, no more.

  dell-pad-spike.py pad --family dualsense --bus usb --ctl /var/tmp/pad-spike/ctl
      Makes the pad through /dev/uhid, answers what the kernel driver and a program ask it, sends
      a report every 4 ms like a real pad, prints its nodes and every output report. Commands come
      through the FIFO --ctl, one per line: "set rx 255", "press r3", "release r3", "neutral",
      "gyro 100 0 0" (degrees a second), "touch 960 540", "touch off", "battery 5", "hold" (no
      reports), "stream", "quit". It ends by itself after --seconds.
  dell-pad-spike.py uinput --ids dualsense --ctl ...    the same pad's evdev node, through uinput
  dell-pad-spike.py nodes                               every node of the pads made here: owner, mode, ACL
  dell-pad-spike.py opentest --user ruya-p1             which event* and hidraw* nodes the user can open
  dell-pad-spike.py read --node /dev/hidrawN --seconds 5     counts and times what a reader gets
  dell-pad-spike.py latency --kind uhid|uinput --runs 500    write -> read of the event (and hidraw) node

What it changes on the machine: nothing that outlives it. The device goes when the program ends;
`pad --own USER` changes owner, mode and ACL of the made device's own nodes only. While it runs,
ruya-inputd reads the pad as a physical controller (its rules do not know uhid yet): the commands
that navigate the shell (face buttons, D-pad, left stick, L1, R1, Options, PS) are refused without
--any-button. It writes only the FIFO and what the caller redirects.
"""
import argparse
import fcntl
import glob
import os
import pwd
import select
import signal
import statistics
import struct
import subprocess
import sys
import time
import zlib

DESTROY, START, STOP, OPEN, CLOSE, OUTPUT = 1, 2, 3, 4, 5, 6
GET_REPORT, GET_REPORT_REPLY, CREATE2, INPUT2, SET_REPORT, SET_REPORT_REPLY = 9, 10, 11, 12, 13, 14
UHID_EVENT_SIZE = 4380
BUS = {"usb": 3, "bt": 5}
PHYS = "ruya-input/spike"
NEVER_IN_SHELL = {"r3", "l3", "l2", "r2", "touchpad", "mute", "capture"}


# ---- descriptors, built from their fields -------------------------------------------------------
def item(tag, value=None):
    if value is None:
        return bytes([tag])
    if 0 <= value < 0x80:
        return bytes([tag | 1, value])
    return bytes([tag | 2]) + struct.pack("<H", value)


def fields(kind, size, count, flags):
    return item(0x74, size) + item(0x94, count) + item({"in": 0x80, "out": 0x90, "feat": 0xB0}[kind], flags)


def vendor(kind, usage, count, size=8):
    return (b"\x06\x00\xff" + item(0x08, usage) + item(0x14, 0) + b"\x26\xff\x00" + fields(kind, size, count, 2))


def sticks_hat_buttons(buttons, pad_bits):
    d = item(0x04, 1) + b"".join(item(0x08, u) for u in (0x30, 0x31, 0x32, 0x35, 0x33, 0x34))
    d += item(0x14, 0) + b"\x26\xff\x00" + fields("in", 8, 6, 2)
    d += vendor("in", 0x20, 1)
    d += item(0x04, 1) + item(0x08, 0x39) + item(0x14, 0) + item(0x24, 7) + fields("in", 4, 1, 0x42)
    d += item(0x04, 9) + item(0x18, 1) + item(0x28, buttons) + item(0x14, 0) + item(0x24, 1)
    d += fields("in", 1, buttons, 2)
    return d + vendor("in", 0x21, pad_bits, 1)


def dualsense_descriptor(bus):
    d = item(0x04, 1) + item(0x08, 5) + item(0xA0, 1)
    if bus == "usb":
        d += item(0x84, 1) + sticks_hat_buttons(15, 13) + vendor("in", 0x22, 52)
        d += item(0x84, 2) + vendor("out", 0x23, 47)
    else:
        d += item(0x84, 1) + vendor("in", 0x24, 9)
        d += item(0x84, 0x31) + vendor("in", 0x25, 77)
        d += item(0x84, 0x31) + vendor("out", 0x26, 77)
    for rid, size in ((0x05, 40), (0x08, 47), (0x09, 19), (0x20, 63), (0x22, 63), (0x80, 63), (0x81, 63)):
        d += b"\x85" + bytes([rid]) + vendor("feat", 0x30 + (rid & 0x0F), size)
    return d + b"\xc0"


def switch_descriptor():
    d = item(0x04, 1) + item(0x08, 5) + item(0xA0, 1)
    for rid in (0x30, 0x21, 0x81):
        d += b"\x85" + bytes([rid]) + vendor("in", 0x20, 63)
    for rid in (0x01, 0x10, 0x80):
        d += b"\x85" + bytes([rid]) + vendor("out", 0x21, 63)
    return d + b"\xc0"


# ---- the pads ----------------------------------------------------------------------------------
def crc(seed, data):
    return struct.pack("<I", zlib.crc32(bytes([seed]) + data) & 0xFFFFFFFF)


class DualSense:
    name = "DualSense Wireless Controller"
    vid, pid = 0x054C, 0x0CE6
    module = "hid_playstation"
    BUTTONS = {"west": (0, 4), "south": (0, 5), "east": (0, 6), "north": (0, 7), "l1": (1, 0), "r1": (1, 1),
               "l2": (1, 2), "r2": (1, 3), "create": (1, 4), "options": (1, 5), "l3": (1, 6), "r3": (1, 7),
               "ps": (2, 0), "touchpad": (2, 1), "mute": (2, 2)}
    AXES = {"lx": 0, "ly": 1, "rx": 2, "ry": 3, "lt": 4, "rt": 5}

    def __init__(self, bus, mac):
        self.bus, self.mac, self.seq = bus, mac, 0
        # SDL picks its mapping by this number (with the driver's 0x8000): another one gives it the
        # mapping for hid-generic, whose right stick and triggers are swapped.
        self.version = 0x0111 if bus == "usb" else 0x0100
        self.neutral()
        self.battery = 8

    def neutral(self):
        self.axes = [128, 128, 128, 128, 0, 0]
        self.buttons = [8, 0, 0, 0]
        self.gyro = (0, 0, 0)
        self.touch = None

    def descriptor(self):
        return dualsense_descriptor(self.bus)

    def set_button(self, name, on):
        byte, bit = self.BUTTONS[name]
        self.buttons[byte] = self.buttons[byte] | 1 << bit if on else self.buttons[byte] & ~(1 << bit)

    def set_axis(self, name, value):
        self.axes[self.AXES[name]] = max(0, min(255, value))

    def report(self):
        self.seq = (self.seq + 1) & 0xFF
        body = bytearray(63)
        body[0:6] = bytes(self.axes)
        body[6] = self.seq
        body[7:11] = bytes(self.buttons)
        # The calibration below makes one unit 0.0611 deg/s and 8192 units one g.
        struct.pack_into("<6h", body, 15, *[int(g / 0.0611) for g in self.gyro], 0, 8192, 0)
        struct.pack_into("<I", body, 27, int(time.monotonic() * 3e6) & 0xFFFFFFFF)
        if self.touch:
            x, y = self.touch
            body[32:36] = bytes([1, x & 0xFF, (x >> 8) | (y & 0xF) << 4, y >> 4])
        else:
            body[32] = 0x80
        body[36] = 0x80
        body[52] = self.battery
        if self.bus == "usb":
            return bytes([1]) + bytes(body)
        data = bytes([0x31, (self.seq & 0xF) << 4]) + bytes(body) + bytes(9)
        return data + crc(0xA1, data)

    def feature(self, rnum):
        if rnum == 0x05:
            d = struct.pack("<B17h", 5, 0, 0, 0, *(8838, -8838) * 3, 540, 540, *(8192, -8192) * 3).ljust(41, b"\0")
        elif rnum == 0x09:
            d = (b"\x09" + self.mac[::-1] + b"\x08\x25\x00").ljust(20, b"\0")
        elif rnum == 0x20:
            d = bytearray(64)
            d[0] = 0x20
            d[1:20] = b"Jul  4 202510:00:00"
            struct.pack_into("<II", d, 24, 0x01000617, 0x01100030)
            struct.pack_into("<H", d, 44, 0x0630)
            d = bytes(d)
        else:
            return None
        return d if self.bus == "usb" else d[:-4] + crc(0xA3, d[:-4])

    def answer(self, data):
        return []

    def describe(self, data):
        if self.bus == "usb" and data[:1] == b"\x02":
            c = data[1:48]
        elif self.bus == "bt" and data[:1] == b"\x31" and len(data) >= 78:
            c = data[3:50] if data[2] == 0x10 else data[2:49]
        else:
            return "report " + data[:16].hex()
        c = c.ljust(47, b"\0")
        out = [f"flags {c[0]:02x} {c[1]:02x} {c[38]:02x}"]
        if c[0] & 3 or c[38] & 4:
            out.append(f"rumble left={c[3]} right={c[2]}")
        if c[0] & 4:
            out.append("right trigger " + c[10:21].hex())
        if c[0] & 8:
            out.append("left trigger " + c[21:32].hex())
        if c[1] & 4:
            out.append("lightbar #" + c[44:47].hex())
        if c[1] & 16:
            out.append(f"player leds {c[43]:05b}")
        return ", ".join(out)


class SwitchPro:
    name = "Pro Controller"
    vid, pid = 0x057E, 0x2009
    module = "hid_nintendo"
    BUTTONS = {"west": (0, 0), "north": (0, 1), "south": (0, 2), "east": (0, 3), "r1": (0, 6), "r2": (0, 7),
               "minus": (1, 0), "options": (1, 1), "r3": (1, 2), "l3": (1, 3), "ps": (1, 4), "capture": (1, 5),
               "down": (2, 0), "up": (2, 1), "right": (2, 2), "left": (2, 3), "l1": (2, 6), "l2": (2, 7)}
    AXES = {"lx": 0, "ly": 1, "rx": 2, "ry": 3}
    # Centre 0x800, 0x600 each way. The order of the three pairs differs between the two sticks.
    CENTRE, REACH = 0x800, 0x600

    def __init__(self, bus, mac):
        self.bus, self.mac, self.seq = bus, mac, 0
        self.version = 0x0111 if bus == "usb" else 0x0001  # as for the DualSense
        self.neutral()
        self.battery = 8

    def neutral(self):
        self.axes = [self.CENTRE] * 4
        self.buttons = [0, 0, 0]
        self.gyro = (0, 0, 0)

    def descriptor(self):
        return switch_descriptor()

    set_button = DualSense.set_button

    def set_axis(self, name, value):
        self.axes[self.AXES[name]] = self.CENTRE + (value - 128) * self.REACH // 128

    @staticmethod
    def pair(x, y):
        return bytes([x & 0xFF, (x >> 8) | (y & 0xF) << 4, y >> 4])

    def head(self, rid):
        self.seq = (self.seq + 1) & 0xFF
        return (bytes([rid, self.seq, self.battery << 4 | (1 if self.bus == "usb" else 0)]) + bytes(self.buttons)
                + self.pair(*self.axes[0:2]) + self.pair(*self.axes[2:4]) + b"\x0c")

    def report(self):
        # Without the pad's own calibration: 4096 units one g, 14.247 units one deg/s.
        one = struct.pack("<6h", 0, 0, 4096, *[int(g * 14.247) for g in self.gyro])
        return (self.head(0x30) + one * 3).ljust(64, b"\0")

    def flash(self, addr, size):
        c, r = self.CENTRE, self.REACH
        areas = {0x603D: self.pair(r, r) + self.pair(c, c) + self.pair(r, r),
                 0x6046: self.pair(c, c) + self.pair(r, r) + self.pair(r, r),
                 0x6020: struct.pack("<12h", 0, 0, 0, *(16384,) * 3, 0, 0, 0, *(13371,) * 3)}
        out = bytearray(b"\xff" * size)
        for start, data in areas.items():
            for i, b in enumerate(data):
                if addr <= start + i < addr + size:
                    out[start + i - addr] = b
        return bytes(out)

    def feature(self, _rnum):
        return None

    def answer(self, data):
        if data[:1] == b"\x80" and len(data) > 1:
            if data[1] == 1:
                return [(b"\x81\x01\x00\x03" + self.mac[::-1]).ljust(64, b"\0")]
            return [] if data[1] in (4, 5) else [(b"\x81" + data[1:2]).ljust(64, b"\0")]
        if data[:1] != b"\x01" or len(data) < 11:
            return []
        cmd, args = data[10], data[11:]
        ack, body = 0x80, b""
        if cmd == 0x02:
            ack, body = 0x82, b"\x04\x21\x03\x02" + self.mac + b"\x01\x01"
        elif cmd == 0x10:
            addr, size = struct.unpack_from("<IB", args)
            ack, body = 0x90, args[:5] + self.flash(addr, size)
        return [(self.head(0x21) + bytes([ack, cmd]) + body).ljust(64, b"\0")]

    def describe(self, data):
        if data[:1] == b"\x80":
            return f"usb command {data[1]:02x}"
        if data[:1] == b"\x01":
            return f"subcommand {data[10]:02x} {data[11:17].hex()}"
        if data[:1] == b"\x10":
            return "rumble " + data[2:10].hex()
        return "report " + data[:16].hex()


FAMILY = {"dualsense": DualSense, "switchpro": SwitchPro}


class Uhid:
    def __init__(self, pad, phys=PHYS):
        self.pad = pad
        self.fd = os.open("/dev/uhid", os.O_RDWR | os.O_NONBLOCK | os.O_CLOEXEC)
        rd = pad.descriptor()
        mac = ":".join(f"{b:02x}" for b in pad.mac)
        os.write(self.fd, struct.pack("<I128s64s64sHHIIII", CREATE2, pad.name.encode(), phys.encode(), mac.encode(),
                                      len(rd), BUS[pad.bus], pad.vid, pad.pid, pad.version, 0) + rd)

    def send(self, data):
        os.write(self.fd, struct.pack("<IH", INPUT2, len(data)) + data)

    def handle(self, log):
        """Serves one event of the kernel; returns False when there is none."""
        try:
            ev = os.read(self.fd, UHID_EVENT_SIZE)
        except BlockingIOError:
            return False
        kind = struct.unpack_from("<I", ev)[0]
        if kind == OUTPUT:
            size, _rtype = struct.unpack_from("<HB", ev, 4 + 4096)
            data = ev[4:4 + size]
            log(f"output ({size} bytes) {self.pad.describe(data)}")
            for reply in self.pad.answer(data):
                self.send(reply)
        elif kind == GET_REPORT:
            rid, rnum, _ = struct.unpack_from("<IBB", ev, 4)
            data = self.pad.feature(rnum)
            log(f"get_report {rnum:#04x} -> {'EIO' if data is None else len(data)}")
            os.write(self.fd, struct.pack("<IIHH", GET_REPORT_REPLY, rid, 5 if data is None else 0, len(data or b""))
                     + (data or b""))
        elif kind == SET_REPORT:
            rid, rnum, _, size = struct.unpack_from("<IBBH", ev, 4)
            log(f"set_report {rnum:#04x} ({size} bytes)")
            os.write(self.fd, struct.pack("<IIH", SET_REPORT_REPLY, rid, 0))
        else:
            log({START: "start", STOP: "stop", OPEN: "open", CLOSE: "close"}.get(kind, str(kind)))
        return True

    def destroy(self):
        os.close(self.fd)


# ---- the made device in sysfs ------------------------------------------------------------------
def hid_devices(phys=PHYS):
    out = []
    for path in glob.glob("/sys/bus/hid/devices/*"):
        try:
            if f"HID_PHYS={phys}" in open(path + "/uevent").read().splitlines():
                out.append(os.path.realpath(path))
        except OSError:
            pass
    return out


def nodes_of(hid):
    out = []
    for ev in sorted(glob.glob(hid + "/input/input*/event*"), key=lambda p: int(p.rsplit("event", 1)[1])):
        name = open(os.path.dirname(ev) + "/name").read().strip()
        out.append(("/dev/input/" + os.path.basename(ev), name))
    return out + [("/dev/" + os.path.basename(h), "hidraw") for h in glob.glob(hid + "/hidraw/hidraw*")]


def show_nodes(phys=PHYS):
    for hid in hid_devices(phys):
        driver = os.path.basename(os.path.realpath(hid + "/driver")) if os.path.exists(hid + "/driver") else "none"
        print(f"{hid} driver={driver}")
        for node, name in nodes_of(hid):
            acl = subprocess.run(["getfacl", "-pcE", node], capture_output=True, text=True).stdout.split()
            st = os.stat(node)
            print(f"  {node:20s} {pwd.getpwuid(st.st_uid).pw_name}:{st.st_mode & 0o777:03o} {name:50s} {' '.join(acl)}")
        extra = [os.path.basename(p) for d in ("power_supply", "leds") for p in glob.glob(f"{hid}/{d}/*")]
        print("  also:", " ".join(extra + [os.path.basename(p) for p in glob.glob(hid + "/input/input*/input*::*")]))
    sys.stdout.flush()


def own(user, hidraw):
    """Gives the made nodes away as the udev rules of the proposal would: one user, nobody else."""
    for hid in hid_devices():
        for node, name in nodes_of(hid):
            subprocess.run(["setfacl", "-b", node], check=True)
            os.chown(node, pwd.getpwnam("ruya-input").pw_uid, 0)
            os.chmod(node, 0o600)
            if name != "hidraw" or hidraw:
                subprocess.run(["setfacl", "-m", f"u:{user}:rw", node], check=True)


# ---- commands ----------------------------------------------------------------------------------
def command(pad, words, state, any_button):
    try:
        return run_command(pad, words, state, any_button)
    except (KeyError, ValueError, IndexError) as e:
        return f"not for this pad: {e!r}"


def run_command(pad, words, state, any_button):
    if words[0] in ("press", "release"):
        for b in words[1:]:
            if b not in NEVER_IN_SHELL and not any_button:
                return f"refused {b}: it would navigate the shell"
            pad.set_button(b, words[0] == "press")
    elif words[0] == "set":
        if words[1] in ("lx", "ly") and not any_button:
            return f"refused {words[1]}: it would navigate the shell"
        pad.set_axis(words[1], int(words[2]))
    elif words[0] == "gyro":
        pad.gyro = tuple(float(v) for v in words[1:4])
    elif words[0] == "touch":
        pad.touch = None if words[1] == "off" else (int(words[1]), int(words[2]))
    elif words[0] == "battery":
        pad.battery = int(words[1])
    elif words[0] == "neutral":
        pad.neutral()
    elif words[0] in ("hold", "stream"):
        state["stream"] = words[0] == "stream"
    elif words[0] == "quit":
        state["run"] = False
    else:
        return "unknown command"
    return "ok"


def open_ctl(path):
    if not path:
        return None
    if os.path.exists(path):
        os.unlink(path)
    os.mkfifo(path, 0o600)
    return os.open(path, os.O_RDWR | os.O_NONBLOCK)


def cmd_pad(args):
    t0 = time.monotonic()

    def log(msg):
        print(f"{time.monotonic() - t0:9.4f} {msg}", flush=True)

    mac = bytes.fromhex(args.mac.replace(":", ""))
    pad = FAMILY[args.family](args.bus, mac)
    dev = Uhid(pad, args.phys)
    ctl = open_ctl(args.ctl)
    state = {"run": True, "stream": True}
    signal.signal(signal.SIGTERM, lambda *_: state.update(run=False))
    shown, nxt = False, time.monotonic()
    end = t0 + args.seconds
    while state["run"] and time.monotonic() < end:
        now = time.monotonic()
        if state["stream"] and now >= nxt:
            dev.send(pad.report())
            nxt = max(nxt + 1 / args.rate, now)
        if not shown and now - t0 > 2.5:
            shown = True
            if args.own:
                own(args.own, args.hidraw)
            show_nodes(args.phys)
        wait = max(0, nxt - time.monotonic()) if state["stream"] else 0.05
        ready, _, _ = select.select([dev.fd] + ([ctl] if ctl else []), [], [], wait)
        if dev.fd in ready:
            while dev.handle(log):
                pass
        if ctl in ready:
            for line in os.read(ctl, 4096).decode().splitlines():
                if line.split():
                    log(f"> {line}: {command(pad, line.split(), state, args.any_button)}")
    dev.destroy()
    log("destroyed")
    if args.ctl:
        os.unlink(args.ctl)


def spike1():
    """scripts/dell-input-spike.py beside this file: its uinput helpers."""
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dell-input-spike.py")
    spec = importlib.util.spec_from_file_location("spike1", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def uinput_dualsense(s):
    """The evdev node hid-playstation makes, from uinput: same ids, keys and axes."""
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, s.UI_SET_PHYS, PHYS.encode() + b"\0")
    for ev in (s.EV_KEY, s.EV_ABS):
        fcntl.ioctl(fd, s.UI_SET_EVBIT, ev)
    for code in list(s.BTN.values()) + [0x138, 0x139]:
        fcntl.ioctl(fd, s.UI_SET_KEYBIT, code)
    for code in (0, 1, 2, 3, 4, 5, 0x10, 0x11):
        lo, hi = (-1, 1) if code >= 0x10 else (0, 255)
        fcntl.ioctl(fd, s.UI_SET_ABSBIT, code)
        fcntl.ioctl(fd, s.UI_ABS_SETUP, struct.pack("HxxiiiiiI", code, 0, lo, hi, 0, 0, 0))
    fcntl.ioctl(fd, s.UI_DEV_SETUP, struct.pack("HHHH80sI", 3, 0x054C, 0x0CE6, 0x8111, DualSense.name.encode(), 0))
    fcntl.ioctl(fd, s.UI_DEV_CREATE)
    buf = bytearray(64)
    fcntl.ioctl(fd, s.UI_GET_SYSNAME_64, buf)
    sysname = buf.split(b"\0", 1)[0].decode()
    time.sleep(0.5)
    return fd, "/dev/input/" + os.path.basename(glob.glob(f"/sys/devices/virtual/input/{sysname}/event*")[0])


def cmd_uinput(args):
    s = spike1()
    fd, node = uinput_dualsense(s) if args.ids == "dualsense" else s.make_pad(PHYS)
    time.sleep(1)
    if args.own:
        subprocess.run(["setfacl", "-m", f"u:{args.own}:rw", node], check=True)
    print(f"uinput {args.ids} at {node}", flush=True)
    end, on = time.monotonic() + args.seconds, 0
    while time.monotonic() < end:  # the right stick swings, nothing else moves
        on ^= 1
        s.emit(fd, s.EV_ABS, 3, 255 * on if args.ids == "dualsense" else 32767 * on)
        time.sleep(0.5)


def cmd_opentest(args):
    nodes = sorted(glob.glob("/dev/input/event*") + glob.glob("/dev/hidraw*") + ["/dev/uhid", "/dev/uinput"])
    code = ("import os,sys\nfor n in sys.argv[1:]:\n  try:\n    os.close(os.open(n,os.O_RDWR|os.O_NONBLOCK)); r='OPEN'\n"
            "  except OSError as e: r=e.strerror\n  print(n,r)")
    out = subprocess.run(["runuser", "-u", args.user, "--", "python3", "-c", code] + nodes,
                         capture_output=True, text=True).stdout
    print("\n".join(line for line in out.splitlines() if args.all or line.endswith("OPEN")) or "nothing opens")


def cmd_read(args):
    fd = os.open(args.node, os.O_RDONLY | os.O_NONBLOCK)
    print("open", flush=True)
    end, n, last, gap = time.monotonic() + args.seconds, 0, None, 0.0
    while time.monotonic() < end:
        r, _, _ = select.select([fd], [], [], 0.2)
        if not r:
            continue
        try:
            data = os.read(fd, 4096)
        except OSError as e:
            print(f"{n} reads, then: {e.strerror}")
            return
        now = time.monotonic()
        if not data:
            print(f"{n} reads, then end of file")
            return
        if last and now - last > 0.3:
            print(f"  {now - last:.2f} s of silence after read {n}", flush=True)
        gap, last, n = max(gap, now - (last or now)), now, n + 1
    print(f"{n} reads in {args.seconds} s, longest gap {gap * 1000:.1f} ms")


def cmd_latency(args):
    s = spike1()
    if args.kind == "uinput":
        fd, node = s.make_pad(PHYS)
        raw = None
        time.sleep(1)
    else:
        pad = FAMILY[args.family](args.bus, bytes.fromhex("025259554c01"))
        dev = Uhid(pad)
        end = time.monotonic() + 4
        while time.monotonic() < end:
            select.select([dev.fd], [], [], 0.05)
            while dev.handle(lambda _m: None):
                pass
            if args.family == "switchpro":
                dev.send(pad.report())
        found = nodes_of(hid_devices()[0])
        node = next(n for n, name in found if n.startswith("/dev/input/"))  # the driver makes the pad's own node first
        raw = os.open(next(n for n, name in found if name == "hidraw"), os.O_RDONLY | os.O_NONBLOCK)
    src = s.open_reader(node)
    ev, hr, cpu0, t_all = [], [], time.process_time(), time.monotonic()
    for i in range(args.runs):
        high = i % 2 == 0
        t0 = time.monotonic()
        if args.kind == "uinput":
            s.emit(fd, s.EV_ABS, 3, 20000 if high else 0)
        else:
            pad.set_axis("rx", 250 if high else 128)
            dev.send(pad.report())
        select.select([src], [], [], 0.5)
        ev.append((time.monotonic() - t0) * 1e6)
        os.read(src, 4096)
        if raw is not None:
            select.select([raw], [], [], 0.5)
            hr.append((time.monotonic() - t0) * 1e6)
            os.read(raw, 4096)
        time.sleep(0.004)
    spent = time.process_time() - cpu0
    for label, v in (("event node", ev), ("hidraw node", hr)):
        if v:
            v.sort()
            print(f"{args.kind:7s} {label:12s} n={len(v)} median={statistics.median(v):6.0f} us "
                  f"p90={v[int(len(v) * .9)]:6.0f} us max={v[-1]:6.0f} us")
    print(f"cpu of this program per report {spent / args.runs * 1e6:.0f} us, {args.runs / (time.monotonic() - t_all):.0f} reports/s")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("pad")
    p.add_argument("--family", choices=FAMILY, default="dualsense")
    p.add_argument("--bus", choices=BUS, default="usb")
    p.add_argument("--mac", default="02:52:59:55:41:01", help="locally administered; never a real pad's")
    p.add_argument("--phys", default=PHYS)
    p.add_argument("--rate", type=float, default=250)
    p.add_argument("--seconds", type=float, default=60)
    p.add_argument("--ctl")
    p.add_argument("--own", metavar="USER", help="nodes to ruya-input, one ACL entry for USER")
    p.add_argument("--hidraw", action="store_true", help="with --own: the hidraw node too")
    p.add_argument("--any-button", action="store_true")
    u = sub.add_parser("uinput")
    u.add_argument("--ids", choices=("dualsense", "xbox"), default="dualsense")
    u.add_argument("--own")
    u.add_argument("--seconds", type=float, default=30)
    sub.add_parser("nodes")
    o = sub.add_parser("opentest")
    o.add_argument("--user", required=True)
    o.add_argument("--all", action="store_true")
    r = sub.add_parser("read")
    r.add_argument("--node", required=True)
    r.add_argument("--seconds", type=float, default=5)
    lat = sub.add_parser("latency")
    lat.add_argument("--kind", choices=("uhid", "uinput"), default="uhid")
    lat.add_argument("--family", choices=FAMILY, default="dualsense")
    lat.add_argument("--bus", choices=BUS, default="usb")
    lat.add_argument("--runs", type=int, default=500)
    args = ap.parse_args()
    {"pad": cmd_pad, "uinput": cmd_uinput, "nodes": lambda _a: show_nodes(), "opentest": cmd_opentest,
     "read": cmd_read, "latency": cmd_latency}[args.cmd](args)


if __name__ == "__main__":
    main()
