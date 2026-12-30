"""Virtual DualSense and Switch Pro made through /dev/uhid, for the VM and Dell checks (RUY-449, RUY-2301).

Not the product's code: a stand-in that answers what the kernel's hid-playstation and hid-nintendo ask
a pad, so they make its nodes. The HID descriptors are our own and declare the reports the drivers and
SDL read, no more. Root (or ruya-input) only. dell-pad-spike.py drives one by hand; vm-input-probe.py
holds one in a StandIn. Copy this file next to the script that imports it.
"""
import collections
import glob
import os
import select
import struct
import threading
import time
import zlib

DESTROY, START, STOP, OPEN, CLOSE, OUTPUT = 1, 2, 3, 4, 5, 6
GET_REPORT, GET_REPORT_REPLY, CREATE2, INPUT2, SET_REPORT, SET_REPORT_REPLY = 9, 10, 11, 12, 13, 14
UHID_EVENT_SIZE = 4380
BUS = {"usb": 3, "bt": 5}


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
        self.gyro = (0, 0, 0)  # deg/s
        self.accel = (0, 8192, 0)  # lies flat
        self.touches = [None, None]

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
        # The calibration below makes 16 units one deg/s and 8192 units one g: the driver's node has 64 and 1 of
        # its own units to one of these.
        struct.pack_into("<6h", body, 15, *[round(g * 16) for g in self.gyro], *self.accel)
        struct.pack_into("<I", body, 27, int(time.monotonic() * 3e6) & 0xFFFFFFFF)
        for i, finger in enumerate(self.touches):
            x, y = finger or (0, 0)
            head = i + 1 if finger else 0x80
            body[32 + 4 * i:36 + 4 * i] = bytes([head, x & 0xFF, (x >> 8) | (y & 0xF) << 4, y >> 4])
        body[52] = self.battery
        if self.bus == "usb":
            return bytes([1]) + bytes(body)
        data = bytes([0x31, (self.seq & 0xF) << 4]) + bytes(body) + bytes(9)
        return data + crc(0xA1, data)

    def feature(self, rnum):
        if rnum == 0x05:
            d = struct.pack("<B17h", 5, 0, 0, 0, *(8640, -8640) * 3, 540, 540, *(8192, -8192) * 3).ljust(41, b"\0")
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
    def __init__(self, pad, phys):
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
def hid_devices(phys):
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
    out += [("/dev/input/" + os.path.basename(m), "mouse") for m in glob.glob(hid + "/input/input*/mouse*")]
    return out + [("/dev/" + os.path.basename(h), "hidraw") for h in glob.glob(hid + "/hidraw/hidraw*")]


class StandIn:
    """A pad made through /dev/uhid and kept alive by a thread: it answers the driver's requests and sends
    a report every `period` seconds, neutral unless `pad` is told otherwise, so it navigates nothing. `each(pad)`
    is called before each report. `phys` is its HID_PHYS, `name` its HID_NAME. `outputs` holds the last things
    the driver sent it, in words (RUY-2305: what a rumble did)."""

    def __init__(self, phys, mac, bus="usb", name=None, family="dualsense", period=0.01, each=None):
        self.phys, self.period, self.each = phys, period, each
        pad = FAMILY[family](bus, bytes.fromhex(mac.replace(":", "")))
        pad.name = name or pad.name
        self.name = pad.name
        self.pad = pad
        self.dev = Uhid(pad, phys)
        self.outputs = collections.deque(maxlen=200)
        self.alive = True
        self.thread = threading.Thread(target=self._serve, args=(pad,), daemon=True)
        self.thread.start()

    def _serve(self, pad):
        nxt = time.monotonic()
        while self.alive:
            now = time.monotonic()
            if now >= nxt:
                if self.each:
                    self.each(pad)
                self.dev.send(pad.report())
                nxt = max(nxt + self.period, now)
            if select.select([self.dev.fd], [], [], max(0, nxt - time.monotonic()))[0]:
                while self.dev.handle(self.outputs.append):
                    pass

    def nodes(self):
        """(node, name) of every node of the device ("hidraw" for the hidraw node)."""
        return [n for hid in hid_devices(self.phys) for n in nodes_of(hid)]

    def close(self):
        self.alive = False
        self.thread.join(2)
        self.dev.destroy()
