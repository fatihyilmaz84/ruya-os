#!/usr/bin/env python3
"""Probes for scripts/vm-input-check.sh (RUY-3 / T-367): Ruya Input's virtual pads and routing.

  python3 vm-input-probe.py check --user ruya-p1 --profile p1 --other ruya-p2
      As root. Creates a uinput "physical" pad, drives Input1.SetRoute over its own system-bus
      connection (busctl's would leave the bus at once, and a leaving caller locks the route),
      runs a game process as the profile user on the virtual pad, and prints PASS:/FAIL: lines.
  python3 vm-input-probe.py game <node>      (as the profile user; driven by `check` over stdin)
  python3 vm-input-probe.py uniq <node>...   prints as JSON the uniq each node gives, or "refused <errno name>" (RUY-2339)
  python3 vm-input-probe.py open <node>      prints "open ok" or "open refused <errno name>"
  python3 vm-input-probe.py restart          (root) kill -9 ruya-inputd; prints "<old> <new> <ms>"
  python3 vm-input-probe.py pad <seconds> [--join PROFILE]    (root) holds a uinput "physical" pad for that long
      (RUY-409: the shell's route makes its virtual pad); prints "pad ready <node>" once it has a node;
      --join seats it as that profile's player 1 first (only a seated pad has a virtual pad, RUY-121);
      then "pad id <its Input1 device id>" (or "pad not listed");
      --commands FILE taps a button for each new line "tap south|east" of FILE, printing "tapped <button>", seats it at
      a line "join PROFILE" as --join does (RUY-1936), and ends the pad at a line "quit" (RUY-1785)
  python3 vm-input-probe.py table <seconds> --commands FILE    (root; RUY-2362, vm-platform-check.sh players) test pads
      that come, go and join for each new line of FILE: "plug N", "unplug N", "join N PROFILE", "quit"
  python3 vm-input-probe.py confirm --profile p1
      (root; RUY-40, RUY-603) a uinput pad with Nintendo's vendor id: the Confirm button swaps Enter and
      Esc for BTN_EAST and BTN_SOUTH by mode; a second pad keeps its own mode (each pad confirms with
      its own choice), GetConfirmButtons lists them (vm-input-check.sh confirm stops the compositor first)
  python3 vm-input-probe.py hold --profile p1
      (root; RUY-479) StartTest(device_id, hold_left_stick): with the flag a pushed left stick sends
      no arrow key (the D-pad still does), a stick held when the test starts is released once, and
      after StopTest a stick still pushed stays quiet until it was neutral (vm-input-check.sh hold
      stops the compositor first)
  python3 vm-input-probe.py twoprofiles --user ruya-p1 --profile p1
      (root; RUY-545) two pads, a device's and a family's global slot: each virtual pad emits its own
      pad's profile, emptying one slot changes only that pad (vm-input-check.sh twopads runs it)
  python3 vm-input-probe.py nodes --profile p1 --user ruya-p1
      (root; RUY-446) the virtual pad nodes (phys ruya-input/pad<n>) are ruya-input's, user rw only, with no
      uaccess tag and no entry for ruya-shell, and the profile user's ACL entry; the navigation keyboard keeps
      uaccess, a ruya-input/kbm* node ruya-inputd did not make has none (RUY-1063; vm-input-check.sh nodes runs it)
  python3 vm-input-probe.py uinput --user ruya-p1 --profile p1 --other ruya-p2
      (root; RUY-1063) /dev/uinput opens for the signed-in profile's user only; a keyboard and a pad (phys
      ruya-input/pad1) that user makes are foreign (no tag that gives access, no ruya-shell entry, its ACL entry
      only while signed in, never read by ruya-inputd); a keyboard and a set of power, sleep and lid buttons it
      makes are never a power switch to logind, the same buttons vouched for by root and the console's own
      power button are (RUY-2313; the buttons are pressed under a logind inhibitor first); radio keys change
      nothing (RUY-2328; a VM gets a stand-in radio and a control step); after a restart the navigation keyboard and a virtual pad
      carry ruya-inputd's marker (vm-input-check.sh uinput runs it, with the shell up)
  python3 vm-input-probe.py mkdev keyboard|buttons|radio|pad [--send] [--seconds S] [--trusted]
      (a profile user; RUY-1063) makes a uinput keyboard (digits, arrows, Enter, KEY_POWER), buttons (KEY_POWER,
      KEY_SLEEP, the lid switch; --trusted: by root, which vouches for them, RUY-2313), radio keys (RUY-2328) or a pad with phys
      ruya-input/pad1 and holds it until the time ran out or its stdin closes (a caller gives it a stdin it holds open: a
      background job of a script has /dev/null, an end of file at once); --send presses each key once (the Dell's negative check),
      and so does each line "press" on stdin
  python3 vm-input-probe.py motion --profile p1
      (root; RUY-2332) a stand-in DualSense's motion, touch and click arrive on the virtual one, held and switched
      off nothing is read (vm_input_motion.py; vm-input-check.sh match runs it with the compositor stopped)
Root's stand-in devices are vouched for with vm_uinput_trust.py, which must be next to this script.
  python3 vm-input-probe.py navpad [--settle S] [--lefts N] [--rights M] [--start K] [--join PROFILE]
      (root; RUY-410) a uinput pad that, S seconds after it is ready, taps the D-pad left N times and
      right M times, then A (the emergency reader's keys: Left, Right, Return); prints "pad ready <node>"
      and then "sent". --join (RUY-38: after a sign-in only player 1's pad navigates) first seats it as
      PROFILE's player 1 with JoinPlayer and prints "joined <status> <slot>"
  python3 vm-input-probe.py owner --profile p1
      (root; RUY-38) who drives the shell: two pads; before the sign-in both navigate, after it (A signed in) B's
      BTN_SOUTH gives no key on RuyaOS Navigation and ForeignInput(B, "press"), B's Guide ForeignInput(B, "guide"),
      A's BTN_SOUTH KEY_ENTER; SetNavigator(B) flips who navigates (A's Guide included), SetNavigator("") flips it
      back (vm-input-check.sh owner stops the compositor first)
  python3 vm-input-probe.py players --user ruya-p1 --profile p1 --other p2
      (root; RUY-121) the players' seats: three uinput pads, A signs p1 in (seat 1), JoinPlayer(B, p2) is seat 2;
      in the route app pad1 is A and pad2 is B, the unseated C has none; LeavePlayer(2) removes pad2 only
      (vm-input-check.sh players runs it). Since RUY-121 only a seated pad gets a virtual pad, so every mode
      that needs one seats its pads with JoinPlayer (join_player) or a press before the sign-in.
  python3 vm-input-probe.py signals --user ruya-p1 --profile p1
      (root; RUY-594) Input1's broadcast signals reach only root and ruya-shell: listeners run as root and ruya-shell
      (they must hear UserActive while a pad is pressed) and as nobody, the profile user, ruya-link and
      ruya-library when they exist (they must hear none); `listen` is the listener (vm-security-check.sh signals runs it
      through vm-input-check.sh signals). TestInput reaches the test's caller alone (RUY-463): the probe's own
      connection must hear it, no listener may
"""
import argparse
import errno
import fcntl
import glob
import grp
import json
import os
import pwd
import re
import select
import socket
import struct
import subprocess
import sys
import threading
import time

# The check's fixture app id: under a prefix that is not org.ruyaos.* (RUY-1642), which is the image's namespace.
FIXTURE_NS = "test.ruyaos.fixture"
VM_CHECK_APP = FIXTURE_NS + ".VmCheck"
VM_CHECK_ITEM = f"flatpak:{VM_CHECK_APP}"

EV_SYN, EV_KEY, EV_ABS, EV_SW, EV_FF, EV_UINPUT = 0, 1, 3, 5, 0x15, 0x0101
SYN_DROPPED = 3
UI_FF_UPLOAD, UI_FF_ERASE = 1, 2
FF_RUMBLE = 0x50
BTN_SOUTH, BTN_EAST, BTN_MODE = 0x130, 0x131, 0x13C
BTN_TL = 0x136
BTN_START = 0x13B
KEYS = [0x130, 0x131, 0x133, 0x134, 0x136, 0x137, 0x13A, 0x13B, 0x13C, 0x13D, 0x13E]
ABS_X, ABS_Y, ABS_Z, ABS_RX, ABS_RY, ABS_RZ, ABS_HAT0X, ABS_HAT0Y = 0, 1, 2, 3, 4, 5, 0x10, 0x11
KEY_ENTER, KEY_ESC, KEY_HOMEPAGE = 28, 1, 172
KEY_SLEEP, SW_LID = 142, 0
KEY_BLUETOOTH, KEY_WLAN, KEY_UWB, KEY_WWAN, KEY_RFKILL, SW_RFKILL_ALL = 237, 238, 239, 246, 247, 3

UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT, UI_SET_FFBIT = 0x40045564, 0x40045565, 0x40045567, 0x4004556B
UI_SET_SWBIT = 0x4004556D
UI_DEV_SETUP, UI_ABS_SETUP, UI_SET_PHYS = 0x405C5503, 0x401C5504, 0x4008556C
UI_DEV_CREATE, UI_DEV_DESTROY = 0x5501, 0x5502
UI_BEGIN_FF_UPLOAD, UI_END_FF_UPLOAD = 0xC06855C8, 0x406855C9
UI_BEGIN_FF_ERASE, UI_END_FF_ERASE = 0xC00C55CA, 0x400C55CB
EVIOCGID, EVIOCSFF = 0x80084502, 0x40304580
EVENT = struct.Struct("llHHi")
FF_EFFECT = struct.Struct("HhHHHHH2xHH28x")  # type id direction trigger(2) replay(2) | rumble(2) pad
PHYS = "vm-check/pad0"
NAME = "Ruya VM Check Pad"
NAV = "RuyaOS Navigation"
SVC, PATH, IFC = "org.ruyaos.Input1", "/org/ruyaos/Input1", "org.ruyaos.Input1"


def ioc_read(nr, size):
    return (2 << 30) | (size << 16) | (ord("E") << 8) | nr


def eviocgname(fd):
    buf = bytearray(256)
    n = fcntl.ioctl(fd, ioc_read(0x06, 256), buf)
    return bytes(buf).split(b"\0", 1)[0].decode(errors="replace")


def eviocgbit(fd, ev, size):
    buf = bytearray(size)
    fcntl.ioctl(fd, ioc_read(0x20 + ev, size), buf)
    return [i for i in range(size * 8) if buf[i // 8] >> (i % 8) & 1]


def eviocgabs(fd, code):
    buf = bytearray(24)
    fcntl.ioctl(fd, ioc_read(0x40 + code, 24), buf)
    return struct.unpack("6i", bytes(buf))  # value min max fuzz flat res


# ---- the D-Bus client: vm_dbus.py, next to this script (RUY-157 moved it there) ------------

from vm_dbus import Bus  # noqa: E402  (re-exported: test-vm-input-probe.py uses probe.Bus)


# ---- the "physical" pad -------------------------------------------------------------------

def trusted_uinput():
    """vm_uinput_trust (next to this script): root vouches for its stand-in devices (RUY-1063)."""
    try:
        import vm_uinput_trust
    except ImportError:
        sys.exit("vm_uinput_trust.py is missing: copy it next to vm-input-probe.py (RUY-1063)")
    return vm_uinput_trust


class FakePad:
    """A uinput gamepad that ruya-inputd takes as physical (root vouches for it, RUY-1063); it answers
    rumble uploads. `trusted=False` leaves it foreign: a pad as a profile would make it."""

    def __init__(self, vendor=0x1234, product=0x5678, phys=PHYS, name=NAME, trusted=True):
        self.fd = os.open("/dev/uinput", os.O_RDWR | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, UI_SET_PHYS, phys.encode() + b"\0")
        for ev in (EV_KEY, EV_ABS, EV_FF):
            fcntl.ioctl(self.fd, UI_SET_EVBIT, ev)
        for code in KEYS:
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        for code, lo, hi in [(ABS_X, -32768, 32767), (ABS_Y, -32768, 32767), (ABS_RX, -32768, 32767),
                             (ABS_RY, -32768, 32767), (ABS_Z, 0, 255), (ABS_RZ, 0, 255),
                             (ABS_HAT0X, -1, 1), (ABS_HAT0Y, -1, 1)]:
            fcntl.ioctl(self.fd, UI_SET_ABSBIT, code)
            fcntl.ioctl(self.fd, UI_ABS_SETUP, struct.pack("HxxiiiiiI", code, 0, lo, hi, 0, 0, 0))
        fcntl.ioctl(self.fd, UI_SET_FFBIT, FF_RUMBLE)
        fcntl.ioctl(self.fd, UI_DEV_SETUP, struct.pack("HHHH80sI", 0x03, vendor, product, 1, name.encode(), 8))
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        self.trust = trusted_uinput() if trusted else None
        self.sysname = self.trust.trust(self.fd) if self.trust else None
        self.rumble = []  # (strong, weak) uploads
        self.played = []  # (effect id, value)
        self.alive = True
        threading.Thread(target=self._serve_ff, daemon=True).start()

    def _serve_ff(self):
        while self.alive:
            r, _, _ = select.select([self.fd], [], [], 0.2)
            if not r:
                continue
            try:
                data = os.read(self.fd, EVENT.size * 16)
            except OSError:
                continue
            for i in range(0, len(data), EVENT.size):
                _, _, t, c, v = EVENT.unpack_from(data, i)
                if t == EV_UINPUT and c == UI_FF_UPLOAD:
                    req = bytearray(struct.pack("Ii", v, 0) + bytes(96))
                    fcntl.ioctl(self.fd, UI_BEGIN_FF_UPLOAD, req)
                    kind, eid, _, _, _, _, _, strong, weak = FF_EFFECT.unpack_from(bytes(req), 8)
                    self.rumble.append((kind, strong, weak))
                    struct.pack_into("i", req, 4, 0)
                    fcntl.ioctl(self.fd, UI_END_FF_UPLOAD, bytes(req))
                elif t == EV_UINPUT and c == UI_FF_ERASE:
                    req = bytearray(struct.pack("IiI", v, 0, 0))
                    fcntl.ioctl(self.fd, UI_BEGIN_FF_ERASE, req)
                    fcntl.ioctl(self.fd, UI_END_FF_ERASE, bytes(req))
                elif t == EV_FF:
                    self.played.append((c, v))

    def emit(self, t, c, v):
        os.write(self.fd, EVENT.pack(0, 0, t, c, v) + EVENT.pack(0, 0, EV_SYN, 0, 0))

    def close(self):
        self.alive = False
        if self.trust:
            self.trust.untrust(self.sysname)
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)


def node_by(attr, value):
    """The event node of the input device whose sysfs `attr` is `value`."""
    for d in glob.glob("/sys/class/input/input*"):
        try:
            if open(os.path.join(d, attr)).read().strip() == value:
                ev = glob.glob(os.path.join(d, "event*"))
                if ev:
                    return "/dev/input/" + os.path.basename(ev[0]), os.path.basename(d)
        except OSError:
            pass
    return None, None


def wait_for(fn, timeout, step=0.02):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        v = fn()
        if v:
            return v
        time.sleep(step)
    return fn()


def pad_rows(names, timeout=10):
    """ListDevices rows of the check's own pads (by name), waiting until every one of them is listed (RUY-719: a
    wait that returns at the first non-empty list saw one pad of two under the queue's load). Whatever is listed
    at the end otherwise, so the caller reports it."""
    def own():
        return [d for d in (devices() or []) if d.get("name") in names]
    return wait_for(lambda: own() if {d["name"] for d in own()} >= set(names) else None, timeout) or own()


def acl_users(node):
    out = subprocess.run(["getfacl", "-p", node], capture_output=True, text=True).stdout
    named = [l.split(":")[1] for l in out.splitlines() if l.startswith("user:") and l.split(":")[1]]
    owner = next((l.split(": ", 1)[1] for l in out.splitlines() if l.startswith("# owner:")), "")
    return owner, named


def devices():
    out = subprocess.run(["busctl", "--system", "--json=short", "call", SVC, PATH, IFC, "ListDevices"],
                         capture_output=True, text=True)
    if out.returncode != 0:
        return None
    try:
        rows = json.loads(out.stdout)["data"][0]
    except (ValueError, KeyError, IndexError):
        return None
    return [{k: v["data"] for k, v in row.items()} for row in rows]


def rows_of(text):
    """The rows of a `busctl --json=short` reply whose first value is aa{sv} (ListDevices, ListPlayers), each as
    {key: value}; None when the text is not such a reply."""
    try:
        rows = json.loads(text)["data"][0]
        return [{k: v["data"] for k, v in row.items()} for row in rows]
    except (ValueError, KeyError, IndexError, TypeError, AttributeError):
        return None


def players():
    """Input1.ListPlayers (RUY-121) through busctl, the rows {slot, profile, device_id, held, held_secs}; None when
    the call failed."""
    out = subprocess.run(["busctl", "--system", "--json=short", "call", SVC, PATH, IFC, "ListPlayers"],
                         capture_output=True, text=True)
    return rows_of(out.stdout) if out.returncode == 0 else None


def seats_of(rows):
    """(slot, profile, device_id) of every player row, by slot."""
    return sorted((r.get("slot"), r.get("profile"), r.get("device_id")) for r in (rows or []))


def join_player(bus, device_id, profile):
    """RUY-121: Input1.JoinPlayer over the probe's own connection; (status, slot). Only a seated pad gets a virtual
    pad: JoinPlayer of the signed-in profile makes that pad seat 1 (pad1)."""
    bus.call(SVC, PATH, IFC, "JoinPlayer", [device_id, profile])
    return Bus.status_and_slot(bus.body)


def monitor_bodies(lines, member, out):
    """RUY-38: reads `busctl monitor` text; each message of `member` is appended to `out` as the tuple of its STRING
    arguments, in order."""
    current = None
    for line in lines:
        if f"Member={member}" in line or f"member={member}" in line:
            current = []
        elif current is not None:
            m = re.search(r'STRING "(.*)";', line)
            if m:
                current.append(m.group(1))
            elif line.strip() == "};":
                out.append(tuple(current))
                current = None


def signal_bodies(member):
    """A `busctl monitor` on Input1's signal `member`; `bodies()` gives the string arguments of each one seen so far."""
    mon = subprocess.Popen(["busctl", "--system", "monitor", "--match",
                            f"type='signal',interface='{IFC}',member='{member}'"],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    seen = []
    threading.Thread(target=monitor_bodies, args=(mon.stdout, member, seen), daemon=True).start()
    return mon, lambda: list(seen)


def device_id_by_name(name, timeout=5):
    """The stable id of the pad ListDevices calls `name`, waited for up to `timeout` s; "" when it is not listed."""
    row = wait_for(lambda: next((d for d in (devices() or []) if d.get("name") == name), None), timeout)
    return row["id"] if row else ""


def join_by_name(bus, name, profile, timeout=5):
    """join_player for the pad ListDevices calls `name`; ("no such pad", 0) when it is not listed."""
    device_id = device_id_by_name(name, timeout)
    if not device_id:
        return "no such pad", 0
    return join_player(bus, device_id, profile)


def follow_commands(path, seconds, do):
    """Gives each new line of the file `path` to `do(words)`, which prints its own answer (False: not a command it
    knows), until the line "quit" or `seconds` ran out; the file is read again every 0.1 s."""
    done = 0
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            lines = open(path).read().splitlines()
        except OSError:
            lines = []
        for line in lines[done:]:
            if line.split() == ["quit"]:
                print("quit", flush=True)
                return
            if not do(line.split()):
                print(f"unknown command {line!r}", flush=True)
        done = max(done, len(lines))
        time.sleep(0.1)


def print_join(profile, name=NAME):
    """Seats the probe's pad `name` as `profile` over a connection of its own; prints "joined <status> <slot>"."""
    bus = Bus()
    try:
        status, slot = join_by_name(bus, name, profile)
    finally:
        bus.close()
    print(f"joined {status} {slot}", flush=True)


def assigned_slots(profile):
    """The console profile's global slots now ({scope_id: profile id}), from ListProfiles; None when
    it cannot be read."""
    out = subprocess.run(["busctl", "--system", "--json=short", "call", SVC, PATH, IFC, "ListProfiles", "s", profile],
                         capture_output=True, text=True)
    if out.returncode != 0:
        return None
    try:
        status, rows = json.loads(out.stdout)["data"]
    except (ValueError, KeyError, TypeError):
        return None
    if status != "ok":
        return None
    rows = [{k: v["data"] for k, v in row.items()} for row in rows]
    return {r["slot"]: r["id"] for r in rows if r.get("assigned") and r.get("scope") != "game"}


def route_prop():
    out = subprocess.run(["busctl", "--system", "get-property", SVC, PATH, IFC, "Route"],
                         capture_output=True, text=True).stdout.strip()
    return out.split(" ", 1)[1].strip('"') if " " in out else out


class Nav:
    """Reads the RuyaOS Navigation keyboard (root)."""

    def __init__(self):
        node, _ = node_by("name", NAV)
        self.fd = os.open(node, os.O_RDONLY | os.O_NONBLOCK) if node else None

    def keys(self, seconds=0.3):
        out = []
        if self.fd is None:
            return out
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            r, _, _ = select.select([self.fd], [], [], max(0, end - time.monotonic()))
            if not r:
                break
            try:
                data = os.read(self.fd, EVENT.size * 64)
            except OSError:
                break
            for i in range(0, len(data), EVENT.size):
                _, _, t, c, v = EVENT.unpack_from(data, i)
                if t == EV_KEY:
                    out.append((c, v))
        return out


class Lines:
    """The lines of a pipe's descriptor, without reading ahead where `select` cannot see it: what is read and not
    taken yet is here, and `waiting` says whether that is a whole line. Both ends of a Game read with it."""

    def __init__(self, fd):
        self.fd, self.read_ahead, self.ended = fd, b"", False

    def waiting(self):
        return b"\n" in self.read_ahead or self.ended

    def fill(self):
        """Reads once; blocks only when the descriptor has nothing."""
        data = os.read(self.fd, 65536)
        self.ended = not data
        self.read_ahead += data

    def take(self):
        """The next line, waiting for it; "" when the pipe ended."""
        while not self.waiting():
            self.fill()
        line, _, self.read_ahead = self.read_ahead.partition(b"\n")
        return line.decode().strip()


class Game:
    """The game process, as the profile user, on the virtual pad."""

    ANSWER_S = 15   # this long without an answer, beyond the time the question itself reads, and the process hangs

    def __init__(self, user, node):
        self.p = subprocess.Popen(["runuser", "-u", user, "--", sys.executable, os.path.abspath(__file__), "game", node],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.answers = Lines(self.p.stdout.fileno())
        self.hello = self.answer("its start")

    def answer(self, asked, reading=0.0):
        """The next line of the process; a FAIL that ends the check when it does not come."""
        seconds = reading + self.ANSWER_S
        end = time.monotonic() + seconds
        while not self.answers.waiting():
            if not select.select([self.answers.fd], [], [], max(0, end - time.monotonic()))[0]:
                self.p.kill()
                self.p.wait()
                raise SystemExit(f"FAIL: the game's process did not answer {asked!r} within {seconds:g} s")
            self.answers.fill()
        return self.answers.take()

    def ask(self, line, reading=0.0):
        self.p.stdin.write(line.encode() + b"\n")
        self.p.stdin.flush()
        return self.answer(line, reading)

    @staticmethod
    def _events(answer):
        if answer.startswith("EVENTS "):
            return [tuple(e) for e in json.loads(answer[7:])]
        return answer

    def events(self, ms=300):
        return self._events(self.ask(f"read {ms}", ms / 1000))

    def watch(self):
        """Reads from now until `stop`, so that the kernel's queue never fills while the check acts."""
        self.ask("watch")

    def stop(self):
        """All that was read since `watch`, or the error; a (0, SYN_DROPPED, 0) says that events were lost."""
        return self._events(self.ask("stop"))

    def events_until(self, want, timeout_ms=2000):
        """Reads until `want(events so far)` holds or `timeout_ms` is up (so timing cannot fail a
        check), then 100 ms more to catch a surplus event; what was read, or the error."""
        got = []
        end = time.monotonic() + timeout_ms / 1000
        while True:
            ev = self.events(100)
            if not isinstance(ev, list):
                return ev
            got += ev
            if want(got) or time.monotonic() >= end:
                break
        more = self.events(100)
        return got + more if isinstance(more, list) else more

    def close(self):
        if self.p.returncode is not None:
            return   # `answer` killed it, and said so
        try:
            self.ask("quit")
        except (BrokenPipeError, OSError):
            pass
        self.p.wait(timeout=5)


def cmd_game(args):
    try:
        fd = os.open(args.node, os.O_RDWR | os.O_NONBLOCK)
    except OSError as e:
        print(f"OPEN refused {errno.errorcode.get(e.errno, e.errno)}", flush=True)
        return
    idbuf = bytearray(8)
    fcntl.ioctl(fd, EVIOCGID, idbuf)
    info = {
        "name": eviocgname(fd),
        "id": "%04x:%04x:%04x:%04x" % struct.unpack("4H", bytes(idbuf)),
        "keys": eviocgbit(fd, EV_KEY, 96),
        "abs": {str(c): eviocgabs(fd, c)[1:5] for c in eviocgbit(fd, EV_ABS, 8)},
        "ff": eviocgbit(fd, EV_FF, 16),
    }
    print("OPEN ok " + json.dumps(info), flush=True)

    asked = Lines(sys.stdin.fileno())

    def read(until=None):
        """What comes until the time `until`, or without one until the next line is asked."""
        out = []
        while time.monotonic() < until if until else not asked.waiting():
            r, _, _ = select.select([fd] if until else [fd, asked.fd], [], [],
                                    max(0, until - time.monotonic()) if until else None)
            if fd in r:
                try:
                    data = os.read(fd, EVENT.size * 64)
                except OSError as e:
                    return f"ERR {errno.errorcode.get(e.errno, e.errno)}"
                for i in range(0, len(data), EVENT.size):
                    _, _, t, c, v = EVENT.unpack_from(data, i)
                    if t != EV_SYN or c == SYN_DROPPED:
                        out.append((t, c, v))
            if asked.fd in r:
                asked.fill()
            if until and fd not in r:
                break
        return "EVENTS " + json.dumps(out)

    watched = None
    while True:
        cmd = asked.take().split()
        if not cmd or cmd[0] == "quit":
            break
        if cmd[0] == "read":
            print(read(time.monotonic() + int(cmd[1]) / 1000), flush=True)
        elif cmd[0] == "watch":
            print("WATCHING", flush=True)
            watched = read()
        elif cmd[0] == "stop":
            # What came since `watch` ended, too: the last events before this line.
            last = read(time.monotonic() + 0.1)
            if watched.startswith("EVENTS ") and last.startswith("EVENTS "):
                last = "EVENTS " + json.dumps(json.loads(watched[7:]) + json.loads(last[7:]))
            elif watched.startswith("ERR "):
                last = watched
            print(last, flush=True)
        elif cmd[0] == "rumble":
            effect = bytearray(FF_EFFECT.pack(FF_RUMBLE, -1, 0, 0, 0, 1000, 0, 40000, 20000))
            effect += bytes(48 - len(effect))
            try:
                fcntl.ioctl(fd, EVIOCSFF, effect)
                eid = struct.unpack_from("h", effect, 2)[0]
                os.write(fd, EVENT.pack(0, 0, EV_FF, eid, 1))
                print(f"RUMBLE {eid}", flush=True)
            except OSError as e:
                print(f"RUMBLE failed {errno.errorcode.get(e.errno, e.errno)}", flush=True)


def cmd_open(args):
    try:
        mode = os.O_RDWR if args.write else os.O_WRONLY if args.only_write else os.O_RDONLY
        os.close(os.open(args.node, mode | os.O_NONBLOCK))
        print("open ok")
    except OSError as e:
        print(f"open refused {errno.errorcode.get(e.errno, e.errno)}")


def cmd_pad(args):
    """Holds a "physical" test pad, so the shell's route (not this probe) decides its virtual pad."""
    pad = FakePad()
    try:
        node = wait_for(lambda: node_by("phys", PHYS)[0], 3)
        print(f"pad ready {node}" if node else "pad has no node", flush=True)
        # Its stable id as Input1 lists it (the id the shell's "Who's playing?" names in SetNavigator, RUY-1936).
        device_id = device_id_by_name(NAME)
        print(f"pad id {device_id}" if device_id else "pad not listed", flush=True)
        if args.join:
            # Only a seated pad gets a virtual pad (RUY-121): a pad plugged in after the sign-in is not.
            print_join(args.join)
        if not args.commands:
            time.sleep(args.seconds)
            return
        # RUY-1785 (vm-kit-check.sh): taps on request. Each new line "tap south" or "tap east" of the file taps that
        # button once and prints "tapped <button>"; "join <profile>" seats the pad as that profile's player 1 and prints
        # "joined <status> <slot>" (RUY-1936: after the check answered the shell's "Who's playing?" for it); "quit" ends
        # the pad (its device and root's marker go, as at the end of the seconds); the file is read again every 0.1 s
        # until the seconds ran out.
        buttons = {"south": BTN_SOUTH, "east": BTN_EAST}

        def do(word):
            if len(word) == 2 and word[0] == "join":
                print_join(word[1])
            elif len(word) == 2 and word[0] == "tap" and word[1] in buttons:
                pad.emit(EV_KEY, buttons[word[1]], 1)
                time.sleep(0.1)
                pad.emit(EV_KEY, buttons[word[1]], 0)
                print(f"tapped {word[1]}", flush=True)
            else:
                return False
            return True

        follow_commands(args.commands, args.seconds, do)
    finally:
        pad.close()


def cmd_table(args):
    """RUY-2362 (vm-platform-check.sh players): test pads that come, go and join on request, one line of the commands
    file each: "plug <n>" (prints "plugged <n> <stable id>"; the same n has the same id each time), "unplug <n>"
    ("unplugged <n>"), "join <n> <profile>" ("joined <status> <slot>"), "quit" (every pad goes)."""
    pads = {}

    def do(word):
        if len(word) == 2 and word[0] == "plug" and word[1] not in pads:
            n = word[1]
            pads[n] = FakePad(0x1234, 0x5678 + int(n), f"vm-check/table{n}", f"{NAME} {n}")
            print(f"plugged {n} {device_id_by_name(f'{NAME} {n}') or 'not listed'}", flush=True)
        elif len(word) == 2 and word[0] == "unplug" and word[1] in pads:
            pads.pop(word[1]).close()
            print(f"unplugged {word[1]}", flush=True)
        elif len(word) == 3 and word[0] == "join":
            print_join(word[2], f"{NAME} {word[1]}")
        else:
            return False
        return True

    try:
        follow_commands(args.commands, args.seconds, do)
    finally:
        for pad in pads.values():
            pad.close()


def cmd_navpad(args):
    """A "physical" pad that taps the D-pad and A once the shell's emergency reader has found it."""
    pad = FakePad()
    try:
        node = wait_for(lambda: node_by("phys", PHYS)[0], 3)
        print(f"pad ready {node}" if node else "pad has no node", flush=True)
        if args.join:
            # RUY-38: after a sign-in only player 1's pad reaches the shell.
            print_join(args.join)
        time.sleep(args.settle)

        def tap(kind, code, value):
            pad.emit(kind, code, value)
            time.sleep(0.15)
            pad.emit(kind, code, 0)
            time.sleep(0.3)

        for _ in range(args.lefts):
            tap(EV_ABS, ABS_HAT0X, -1)
        for _ in range(args.rights):
            tap(EV_ABS, ABS_HAT0X, 1)
        if args.start:
            # RUY-583: Start (Options) taps; the shell opens the Options menu on the first and closes it on the second.
            for _ in range(args.start):
                tap(EV_KEY, BTN_START, 1)
        else:
            tap(EV_KEY, BTN_SOUTH, 1)
        print("sent", flush=True)
        time.sleep(1)
    finally:
        pad.close()


def cmd_confirm(args):
    """RUY-40, per controller since RUY-603: a uinput pad announcing Nintendo's vendor id (0x057e)
    turns BTN_EAST into Enter and BTN_SOUTH into Esc; "south" swaps them back and "east" gives every
    family the right button. Each pad has its own choice: a second (generic) pad set to "south"
    while the first is "east" confirms with its bottom button, the first with its right one.
    ConfirmButton is the mode of the pad that pressed last. The probe holds the route `shell` for
    the profile on its own bus connection (the shell must not run, or its Home would act on the
    Enter); prints PASS:/FAIL: lines."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    pad = FakePad(vendor=0x057E, product=0x2009)
    other = FakePad(0x1234, 0x5679, "vm-check/pad1", NAME + " 2")
    bus = None
    try:
        def both():
            by_name = {r.get("name"): r for r in (devices() or [])}
            return by_name if NAME in by_name and NAME + " 2" in by_name else None

        rows = wait_for(both, 5)
        if not rows:
            bad("ListDevices does not list both pads")
            return fails
        row, row2 = rows[NAME], rows[NAME + " 2"]
        if row.get("family") == "nintendo":
            ok(f"the pad with vendor 0x057e is family nintendo ({row['id']})")
        else:
            bad(f"the pad with vendor 0x057e has family '{row.get('family')}'")
        ok(f"the second pad is family {row2.get('family')} ({row2['id']})")
        bus = Bus()
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        ok("route shell for the profile") if status == "ok" else bad(f"SetRoute answered {status}")
        nav = Nav()
        nav.keys(0.3)
        label = {KEY_ENTER: "KEY_ENTER", KEY_ESC: "KEY_ESC"}

        def tap(which, button):
            which.emit(EV_KEY, button, 1)
            time.sleep(0.1)
            which.emit(EV_KEY, button, 0)
            return nav.keys(0.4)

        def prop():
            out = subprocess.run(["busctl", "--system", "get-property", SVC, PATH, IFC, "ConfirmButton"],
                                 capture_output=True, text=True).stdout.strip()
            return out.split(" ", 1)[1].strip('"') if " " in out else out

        def choices():
            out = subprocess.run(["busctl", "--system", "--json=short", "call", SVC, PATH, IFC, "GetConfirmButtons",
                                  "s", args.profile], capture_output=True, text=True)
            try:
                status, buttons = json.loads(out.stdout)["data"]
            except (ValueError, KeyError, TypeError):
                return None
            return buttons if status == "ok" else None

        def set_mode(dev, mode):
            status = bus.call(SVC, PATH, IFC, "SetConfirmButton", [args.profile, dev["id"], mode])
            ok(f"SetConfirmButton {dev['name']} {mode}: ok") if status == "ok" else bad(
                f"SetConfirmButton {dev['name']} {mode} answered {status}")

        def expect(which, dev, mode, east_key, south_key):
            # RUY-38: after the sign-in only player 1's pad navigates, so the pad is player 1's first (a move).
            joined = join_player(bus, dev["id"], args.profile)
            if joined != ("ok", 1):
                bad(f"JoinPlayer {dev['name']} as player 1: {joined}")
            for name, button, want in (("BTN_EAST", BTN_EAST, east_key), ("BTN_SOUTH", BTN_SOUTH, south_key)):
                got = tap(which, button)
                if got == [(want, 1), (want, 0)]:
                    ok(f"{dev['name']} {mode}: {name} gives {label[want]}")
                else:
                    bad(f"{dev['name']} {mode}: {name} gave {got}, wanted {label[want]} down and up")
            # The pad just pressed is the active one: the property is its mode.
            ok(f"ConfirmButton reads {mode} after {dev['name']} pressed") if prop() == mode else bad(
                f"ConfirmButton reads '{prop()}' after {dev['name']} pressed, not {mode}")

        for mode, east_key, south_key in (("family", KEY_ENTER, KEY_ESC),   # a Nintendo pad: A (east) confirms
                                          ("south", KEY_ESC, KEY_ENTER),    # Bottom: the south button confirms
                                          ("east", KEY_ENTER, KEY_ESC)):    # Right
            set_mode(row, mode)
            expect(pad, row, mode, east_key, south_key)
        # Per pad (RUY-603): the first pad stays on "east", the second gets "south".
        set_mode(row2, "south")
        expect(other, row2, "south", KEY_ESC, KEY_ENTER)
        expect(pad, row, "east", KEY_ENTER, KEY_ESC)
        got = choices()
        want = {row["id"]: "east", row2["id"]: "south"}
        ok("GetConfirmButtons lists both pads' choices") if got == want else bad(f"GetConfirmButtons: {got}, wanted {want}")
        # Back to the default: "family" removes each pad's choice.
        set_mode(row, "family")
        set_mode(row2, "family")
        expect(pad, row, "family", KEY_ENTER, KEY_ESC)
        got = choices()
        ok("GetConfirmButtons is empty again") if got == {} else bad(f"GetConfirmButtons after the reset: {got}")
        status = bus.call(SVC, PATH, IFC, "SetConfirmButton", [args.profile, row["id"], "sideways"])
        ok("SetConfirmButton sideways: invalid") if status == "invalid" else bad(f"sideways answered {status}")
        status = bus.call(SVC, PATH, IFC, "SetConfirmButton", [args.profile, "Not An Id", "east"])
        ok("SetConfirmButton for a bad device id: invalid") if status == "invalid" else bad(f"a bad device id answered {status}")
        status = bus.call(SVC, PATH, IFC, "SetConfirmButton", ["root", row["id"], "east"])
        ok("SetConfirmButton for root: unknown-profile") if status == "unknown-profile" else bad(f"root answered {status}")
        try:
            status = bus.call(SVC, PATH, IFC, "SetConfirmButton", [args.profile, "east"])
            bad(f"the old SetConfirmButton(profile, mode) was answered {status}")
        except RuntimeError:
            ok("the old SetConfirmButton(profile, mode) is refused: the signature is (s, s, s)")
    finally:
        pad.close()
        other.close()
        if bus:
            bus.close()
    return fails


def cmd_hold(args):
    """RUY-479: Input1.StartTest(device_id, hold_left_stick). The probe holds the route `shell` and the
    test on its own bus connection (a leaving caller ends a test) and reads RuyaOS Navigation;
    prints PASS:/FAIL: lines."""
    fails = 0
    KEY_LEFT, KEY_RIGHT = 105, 106

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    def expect(got, want, label):
        ok(label) if got == want else bad(f"{label}: got {got}, wanted {want}")

    pad = FakePad()
    bus = None
    try:
        row = wait_for(lambda: next((d for d in (devices() or []) if d.get("name") == NAME), None), 5)
        if not row:
            bad("ListDevices does not list the pad")
            return fails
        did = row["id"]
        bus = Bus()
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        expect(status, "ok", "route shell for the profile")
        # RUY-38: after the sign-in only player 1's pad navigates.
        expect(join_player(bus, did, args.profile), ("ok", 1), "JoinPlayer: the pad is player 1")
        nav = Nav()
        nav.keys(0.3)

        def stick(value):
            pad.emit(EV_ABS, ABS_X, value)
            return nav.keys(0.4)

        def dpad_right():
            pad.emit(EV_ABS, ABS_HAT0X, 1)
            time.sleep(0.1)
            pad.emit(EV_ABS, ABS_HAT0X, 0)
            return nav.keys(0.4)

        expect(bus.call(SVC, PATH, IFC, "StartTest", [did, False]), "ok", "StartTest without the flag: ok")
        expect(stick(32767), [(KEY_RIGHT, 1)], "without the flag the left stick sends Right")
        expect(stick(0), [(KEY_RIGHT, 0)], "and lets go")
        expect(stick(32767), [(KEY_RIGHT, 1)], "pushed again, Right is down")
        expect(bus.call(SVC, PATH, IFC, "StopTest", [did]), "ok", "StopTest: ok")
        expect(bus.call(SVC, PATH, IFC, "StartTest", [did, True]), "ok", "StartTest with the flag: ok")
        expect(nav.keys(0.4), [(KEY_RIGHT, 0)], "the stick held when the hold starts is released once")
        expect(stick(0), [], "letting go sends nothing more")
        expect(stick(-32768), [], "with the flag the left stick sends no Left")
        expect(dpad_right(), [(KEY_RIGHT, 1), (KEY_RIGHT, 0)], "with the flag the D-pad still sends Right")
        expect(bus.call(SVC, PATH, IFC, "StopTest", [did]), "ok", "StopTest: ok")
        expect(nav.keys(0.4), [], "ending the test with the stick pushed sends no stray key")
        expect(stick(-30000), [], "the pushed stick stays quiet after the test")
        expect(stick(0), [], "back at neutral, still nothing")
        expect(stick(-32768), [(KEY_LEFT, 1)], "then it navigates again")
        expect(stick(0), [(KEY_LEFT, 0)], "and lets go")
    finally:
        pad.close()
        if bus:
            bus.close()
    return fails


def signal_counter():
    """A `busctl monitor` on Input1's UserActive; `count()` reads how many it has seen so far."""
    mon = subprocess.Popen(["busctl", "--system", "monitor", "--match",
                            "type='signal',interface='org.ruyaos.Input1',member='UserActive'"],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    seen = []
    threading.Thread(target=lambda: [seen.append(1) for line in mon.stdout if "Member=UserActive" in line or "member=UserActive" in line],
                     daemon=True).start()
    return mon, lambda: len(seen)


def cmd_useractive(args):
    """RUY-588: Input1.UserActive reaches the bus once for a press in `app`, not again within the gap, never for
    stick noise or in the shell route, and again after the gap (31 s; the service keeps its real 30 s here).
    Run with the shell stopped, as twopads."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    pad = FakePad()
    mon = None
    try:
        if not wait_for(lambda: node_by("phys", PHYS)[0], 3):
            bad("the uinput pad has no node")
            return fails
        bus = Bus()
        mon, count = signal_counter()
        time.sleep(1.0)
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        pad.emit(EV_KEY, BTN_SOUTH, 1)
        pad.emit(EV_KEY, BTN_SOUTH, 0)
        time.sleep(0.5)
        ok("no UserActive for a press in the shell route") if count() == 0 else bad(f"{count()} UserActive in the shell route")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-3", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        pad.emit(EV_ABS, ABS_X, 1000)  # a resting thumb: under a quarter of the range
        time.sleep(0.5)
        ok("no UserActive for stick noise") if count() == 0 else bad(f"{count()} UserActive for stick noise")
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        time.sleep(0.5)
        ok("one UserActive for a press in app") if count() == 1 else bad(f"{count()} UserActive after the first press, expected 1")
        for _ in range(5):
            pad.emit(EV_KEY, BTN_EAST, 1)
            pad.emit(EV_KEY, BTN_EAST, 0)
            time.sleep(1.0)
        ok("no second UserActive within the gap") if count() == 1 else bad(f"{count()} UserActive within 30 s, expected 1")
        time.sleep(26)
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        time.sleep(0.5)
        ok("another UserActive after the gap") if count() == 2 else bad(f"{count()} UserActive after the gap, expected 2")
    finally:
        if mon:
            mon.terminate()
        pad.close()
    return fails


BUS_LIVENESS = "NameOwnerChanged"           # the one bus signal that is a broadcast, so proof the listener hears broadcasts
BUS_UNICAST = ("NameAcquired", "NameLost")  # sent to the client itself whatever the policy says: proof of nothing (RUY-616)


def members_heard(bus, seconds):
    """The members of the signals that reach this connection within `seconds` (those that waited count)."""
    members = []
    end = time.monotonic() + seconds
    while True:
        message = bus.next_message(max(0.0, end - time.monotonic()))
        if message is None:
            return members
        kind, fields, _body = message
        if kind == 4:
            members.append(fields.get(3, ""))


def cmd_listen(args):
    """RUY-594: a plain bus client (what any app's user could run) that matches Input1's signals and the bus's
    NameOwnerChanged. Prints `ready`, then `heard <member>` for each Input1 signal it receives and `bus <member>`
    for the bus's own NameOwnerChanged (the control: this client does get broadcasts). The bus's NameAcquired and
    NameLost go to this client alone whatever the policy says, so they are dropped, not counted (RUY-616). `done` after --seconds."""
    bus = Bus()
    for rule in (f"type='signal',sender='{SVC}'", "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged'"):
        bus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "AddMatch", [rule])
    print("ready", flush=True)
    end = time.monotonic() + args.seconds
    while end - time.monotonic() > 0:
        bus.sock.settimeout(end - time.monotonic())
        try:
            kind, _reply, _body = bus._message()
        except (socket.timeout, TimeoutError):
            break
        if kind == 4 and bus.member and bus.member not in BUS_UNICAST:
            print(("bus " if bus.member == BUS_LIVENESS else "heard ") + bus.member, flush=True)
    print("done", flush=True)


def listen_as(user, seconds):
    """Starts `listen` as `user` (uid, gid, no supplementary groups); returns the process."""
    extra = {}
    if user != "root":
        entry = pwd.getpwnam(user)
        extra = {"user": entry.pw_uid, "group": entry.pw_gid, "extra_groups": []}
    return subprocess.Popen([sys.executable, os.path.abspath(__file__), "listen", "--seconds", str(seconds)],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd="/", **extra)


def cmd_signals(args):
    """RUY-594: Input1's broadcasts (UserActive, ...) reach root and ruya-shell and nobody else.
    Listeners as the receivers must hear UserActive; listeners as the others must hear no Input1 signal
    but must hear the bus's own NameOwnerChanged (so the silence is the policy's, not a dead listener). Run with the
    shell stopped, as useractive."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    def exists(name):
        try:
            pwd.getpwnam(name)
            return True
        except KeyError:
            return False

    receivers = ["root", "ruya-shell"]
    outsiders = [u for u in ("nobody", args.user, "ruya-link", "ruya-library") if exists(u)]
    for name in ("ruya-link", "ruya-library"):
        if name not in outsiders:
            print(f"note: no account {name} on this image, not tested", flush=True)
    seconds = 16
    procs = {}
    pad = None
    bus = None
    try:
        for u in receivers + outsiders:
            procs[u] = listen_as(u, seconds)
        for u, pr in procs.items():
            ready = select.select([pr.stdout], [], [], 8)[0] and pr.stdout.readline().strip()
            if ready != "ready":
                bad(f"the listener for {u} did not start: {ready!r}")
                return fails
        Bus().sock.close()  # the bus announces the name's coming and going to every listener
        pad = FakePad()
        row = wait_for(lambda: next((d for d in (devices() or []) if d.get("name") == NAME), None), 5)
        if not row:
            bad("ListDevices does not list the pad")
            return fails
        bus = Bus()
        if bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""]) != "ok":
            bad("SetRoute shell was refused")
            return fails
        if bus.call(SVC, PATH, IFC, "StartTest", [row["id"], False]) != "ok":
            bad("StartTest was refused")
            return fails
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        mine = members_heard(bus, 0.5)
        ok("the test's caller hears its TestInput") if "TestInput" in mine else bad(
            f"the caller of StartTest heard no TestInput ({', '.join(mine) or 'nothing'})")
        bus.call(SVC, PATH, IFC, "StopTest", [row["id"]])
        if bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-5", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"]) != "ok":
            bad("SetRoute app was refused")
            return fails
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        time.sleep(1.0)
    finally:
        if pad:
            pad.close()
        if bus:
            bus.close()
        heard = {}
        for u, pr in procs.items():
            try:
                out, _ = pr.communicate(timeout=seconds + 10)
            except subprocess.TimeoutExpired:
                pr.kill()
                out, _ = pr.communicate()
            heard[u] = [l.strip() for l in out.splitlines()]
    for u in receivers:
        members = sorted({l[6:] for l in heard[u] if l.startswith("heard ")})
        ok(f"{u} receives Input1's broadcasts ({', '.join(members)})") if "UserActive" in members else bad(
            f"{u} did not receive UserActive (heard: {', '.join(members) or 'nothing'})")
        ok(f"{u} hears nothing of another client's test") if not [m for m in members if m.startswith("Test")] else bad(
            f"{u} received another client's {', '.join(members)}")
    for u in outsiders:
        members = sorted({l[6:] for l in heard[u] if l.startswith("heard ")})
        control = sum(1 for l in heard[u] if l == "bus " + BUS_LIVENESS)
        ok(f"{u} receives no Input1 signal") if not members else bad(f"{u} received Input1's {', '.join(members)}")
        ok(f"{u}'s listener was alive (it heard the bus's own {control} NameOwnerChanged)") if control else bad(
            f"{u}'s listener heard nothing at all: its silence proves nothing")
    return fails


def cmd_playing(args):
    """RUY-588: holds the route `app` and presses a button every `--every` s for `--seconds` s, like a game being
    played; the shell (running, with RUYA_IDLE_DIVISOR) must not start its saver meanwhile."""
    pad = FakePad()
    try:
        if not wait_for(lambda: node_by("phys", PHYS)[0], 3):
            print("FAIL: the uinput pad has no node", flush=True)
            sys.exit(1)
        bus = Bus()
        mon, count = signal_counter()
        time.sleep(0.5)
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-4", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        print(f"route app: {status}", flush=True)
        if status != "ok":
            print(f"FAIL: SetRoute app answered {status}", flush=True)
            sys.exit(1)
        end = time.monotonic() + args.seconds
        while time.monotonic() < end:
            pad.emit(EV_KEY, BTN_EAST, 1)
            pad.emit(EV_KEY, BTN_EAST, 0)
            time.sleep(args.every)
        print("stopped pressing", flush=True)
        mon.terminate()
        if count() < 1:
            print("FAIL: no UserActive was seen: the presses did not reach the app route", flush=True)
            sys.exit(1)
        print(f"UserActive seen {count()} time(s)", flush=True)
    finally:
        pad.close()


def cmd_scan(args):
    """A game's one look at /dev/input at its start (RUY-837): every event node it can open, as JSON."""
    opened = []
    for name in sorted(os.listdir("/dev/input")):
        if not name.startswith("event"):
            continue
        node = "/dev/input/" + name
        try:
            fd = os.open(node, os.O_RDONLY | os.O_NONBLOCK)
        except OSError:
            continue
        try:
            opened.append({"node": node, "name": eviocgname(fd)})
        finally:
            os.close(fd)
    print(json.dumps(opened), flush=True)


def cmd_uniq(args):
    """What a game reads as the uniq of each node (RUY-2339), as JSON; for a node that does not open, why."""
    import vm_input_motion

    def said(node):
        try:
            return vm_input_motion.uniq_of(sys.modules[__name__], node)
        except OSError as e:
            return f"refused {errno.errorcode.get(e.errno, e.errno)}"
    print(json.dumps([said(node) for node in args.nodes]), flush=True)


def answer_as(user, *command):
    """What this script's `command` prints as JSON when `user` runs it; its text when that is none."""
    out = subprocess.run(["runuser", "-u", user, "--", sys.executable, os.path.abspath(__file__), *command],
                         capture_output=True, text=True).stdout.strip()
    try:
        return json.loads(out)
    except ValueError:
        return out


def scan_as(user):
    return answer_as(user, "scan")


def cmd_startpad(args):
    """RUY-837: PreparePads makes the profile's pad, with its ACL, before the game starts and while the route
    is still `shell`; a game that looks at /dev/input once at its start (Neverball) sees exactly that pad, and
    the game's route `app` keeps the same device, so the descriptor it opened then hears the player."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    pad = FakePad(phys="vm-check/pad0", name=NAME)
    bus = None
    game = None
    try:
        if not wait_for(lambda: any(d.get("name") == NAME for d in (devices() or [])), 5):
            bad("ListDevices does not list the pad")
            return fails
        bus = Bus()
        if bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""]) != "ok":
            bad("SetRoute locked")
            return fails
        pad.emit(EV_KEY, BTN_SOUTH, 1)
        pad.emit(EV_KEY, BTN_SOUTH, 0)
        time.sleep(0.3)
        if bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""]) != "ok":
            bad("SetRoute shell")
            return fails
        before = scan_as(args.user)
        ok("before PreparePads the profile user opens no node") if before == [] else bad(f"before PreparePads: {before}")
        t = time.monotonic()
        status = bus.call(SVC, PATH, IFC, "PreparePads", [VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        took = time.monotonic() - t
        ok(f"PreparePads answered ok in {took:.2f} s") if status == "ok" and took < 1.0 else bad(
            f"PreparePads answered {status} in {took:.2f} s (the shell waits 1 s)")
        ok("the route is still shell") if route_prop() == "shell" else bad(f"the route is {route_prop()}")
        # The game's one look, right after the answer: exactly its pad, ruya-input/pad1.
        v1, _ = node_by("phys", "ruya-input/pad1")
        seen = scan_as(args.user)
        if isinstance(seen, list) and [s["node"] for s in seen] == [v1]:
            ok(f"the game's first look at /dev/input sees exactly its pad ({v1})")
        else:
            bad(f"the game's first look saw {seen}, its pad is {v1}")
        game = Game(args.user, v1) if v1 else None
        if not game or not game.hello.startswith("OPEN ok"):
            bad(f"{args.user} cannot open pad1 at the game's start: {game.hello if game else 'no pad1'}")
            return fails
        # The game's window: the route app takes the prepared pad, the descriptor stays live.
        if bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-startpad", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"]) != "ok":
            bad("SetRoute app")
            return fails
        same = node_by("phys", "ruya-input/pad1")[0]
        ok("the route app keeps the same pad1 node") if same == v1 else bad(f"pad1 is {same} now, was {v1}")
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        got = game.events_until(lambda ev: len(ev) >= 2)
        ok("the descriptor opened before the route hears the pad") if isinstance(got, list) and (EV_KEY, BTN_EAST, 1) in got \
            else bad(f"the game's descriptor got {got}")
    finally:
        if game:
            game.close()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        pad.close()
    return fails


def cmd_twopads(args):
    """RUY-540: two pads, one of them signs the profile in; on entry to `app` that pad is ruya-input/pad1 (SDL
    index 0). Run twice, once with each pad the active one, so the key order cannot decide it."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    pads = [FakePad(phys="vm-check/pad0", name=NAME), FakePad(0x1234, 0x5679, "vm-check/pad1", NAME + " 2")]
    bus = None
    game = None
    try:
        if not wait_for(lambda: len([d for d in (devices() or []) if d.get("name") in (NAME, NAME + " 2")]) == 2, 5):
            bad("ListDevices does not list both pads")
            return fails
        bus = Bus()
        for active in (1, 0, 1):
            expect_pad, other_pad = pads[active], pads[1 - active]
            # Locked (nobody signed in), the chosen pad gives the sign-in input, then the profile is signed in.
            status = bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""])
            if status != "ok":
                bad(f"SetRoute locked: {status}")
                return fails
            expect_pad.emit(EV_KEY, BTN_SOUTH, 1)
            expect_pad.emit(EV_KEY, BTN_SOUTH, 0)
            time.sleep(0.3)
            status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            if status != "ok":
                bad(f"SetRoute shell: {status}")
                return fails
            # A later press on the other pad does not move the profile's active controller.
            other_pad.emit(EV_KEY, BTN_SOUTH, 1)
            other_pad.emit(EV_KEY, BTN_SOUTH, 0)
            time.sleep(0.3)
            # RUY-121: only a seated pad gets a virtual pad; the other pad joins as the other profile (seat 2).
            joined = join_by_name(bus, NAME + " 2" if other_pad is pads[1] else NAME, args.other)
            if joined != ("ok", 2):
                bad(f"JoinPlayer of the other pad as {args.other}: {joined}")
                return fails
            status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-2", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
            if status != "ok":
                bad(f"SetRoute app: {status}")
                return fails
            v1 = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
            # pad2 is made with pad1 (RUY-681); its ACL waits until pad1's is set or its 2 s udev
            # fallback ran (RUY-541), seen by the service's 0.5 s tick, so wait up to 6 s.
            v2 = wait_for(lambda: node_by("phys", "ruya-input/pad2")[0], 6)
            if not v1 or not v2:
                bad(f"both virtual pads should exist (pad1 {v1}, pad2 {v2})")
                return fails
            n1 = int(os.path.basename(v1).replace("event", ""))
            n2 = int(os.path.basename(v2).replace("event", ""))
            # No PASS for the node order: it holds whichever pad was used. The two button checks
            # below are the assertion on which physical pad drives pad1.
            if n1 >= n2:
                bad(f"pad1 ({v1}) was created after pad2 ({v2})")
            wait_for(lambda: all(d.get("routed") for d in (devices() or []) if d.get("name") in (NAME, NAME + " 2")), 3)
            game = Game(args.user, v1)
            if not game.hello.startswith("OPEN ok"):
                bad(f"{args.user} cannot open pad1: {game.hello}")
                return fails
            expect_pad.emit(EV_KEY, BTN_EAST, 1)
            expect_pad.emit(EV_KEY, BTN_EAST, 0)
            got = game.events_until(lambda ev: len(ev) >= 2)
            ok("the pad the player used drives pad1 (SDL index 0)") if isinstance(got, list) and (EV_KEY, BTN_EAST, 1) in got else bad(f"pad1 did not get the used pad's button: {got}")
            other_pad.emit(EV_KEY, BTN_SOUTH, 1)
            other_pad.emit(EV_KEY, BTN_SOUTH, 0)
            got = game.events(300)
            ok("the idle pad does not reach pad1") if got == [] else bad(f"pad1 heard the idle pad: {got}")
            game.close()
            game = None
    finally:
        if game:
            game.close()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in pads:
            p.close()
    return fails


def cmd_guide(args):
    """RUY-11, changed by RUY-38: before a sign-in the Guide button of either pad gives KEY_HOMEPAGE on RuyaOS
    Navigation; in route `app` with pad 0 as player 1 and pad 1 as player 2 only pad 0's Guide does (press, a long
    hold, release), pad 1's is a ForeignInput "player-guide", and neither ever gives a BTN_MODE on a game's virtual
    pad. A BTN_SOUTH pressed while Guide is held must reach one of the virtual pads (the positive control: a dead pad
    would read nothing)."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    pads = [FakePad(phys="vm-check/pad0", name=NAME), FakePad(0x1234, 0x5679, "vm-check/pad1", NAME + " 2")]
    bus = None
    game = None
    mon = None
    try:
        if not wait_for(lambda: len([d for d in (devices() or []) if d.get("name") in (NAME, NAME + " 2")]) == 2, 5):
            bad("ListDevices does not list both pads")
            return fails
        bus = Bus()
        nav = Nav()
        if nav.fd is None:
            bad("RuyaOS Navigation is not there")
            return fails
        mon, bodies = signal_bodies("ForeignInput")
        # Before a sign-in every pad's Guide is the shell's (RUY-38: the picker, its PIN pad, first boot).
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""])
        if status != "ok":
            bad(f"SetRoute locked: {status}")
            return fails
        nav.keys(0.3)
        for i, pad in enumerate(pads):
            pad.emit(EV_KEY, BTN_MODE, 1)
            time.sleep(0.1)
            pad.emit(EV_KEY, BTN_MODE, 0)
            keys = nav.keys(0.4)
            if keys == [(KEY_HOMEPAGE, 1), (KEY_HOMEPAGE, 0)]:
                ok(f"before a sign-in pad {i}'s Guide gives KEY_HOMEPAGE down and up")
            else:
                bad(f"before a sign-in pad {i}'s Guide gave {keys}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-guide", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        # RUY-121: only seated pads get a virtual pad: pad0 is player 1, pad1 joins as the other profile.
        for name, profile, want in ((NAME, args.profile, ("ok", 1)), (NAME + " 2", args.other, ("ok", 2))):
            joined = join_by_name(bus, name, profile)
            if joined != want:
                bad(f"JoinPlayer {name} as {profile}: {joined}")
                return fails
        v1 = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
        # pad2 is made only once pad1's ACL is set or its 2 s udev fallback ran (RUY-541),
        # seen by the service's 0.5 s tick: up to about 2.5 s after pad1, so wait 6 s.
        v2 = wait_for(lambda: node_by("phys", "ruya-input/pad2")[0], 6)
        if not v1 or not v2:
            bad(f"both virtual pads should exist (pad1 {v1}, pad2 {v2})")
            return fails
        games = [Game(args.user, v1), Game(args.user, v2)]
        game = games
        for g in games:
            if not g.hello.startswith("OPEN ok"):
                bad(f"{args.user} cannot open a virtual pad: {g.hello}")
                return fails
        if not wait_for(lambda: all(d.get("routed") for d in (devices() or []) if d.get("name") in (NAME, NAME + " 2")), 3):
            bad("the pads are not routed to the virtual pads")
            return fails
        ids = {d.get("name"): d["id"] for d in (devices() or []) if d.get("name") in (NAME, NAME + " 2")}
        nav.keys(0.3)
        for i, pad in enumerate(pads):
            for g in games:
                g.events(100)
            nav.keys(0.1)
            pad.emit(EV_KEY, BTN_MODE, 1)
            time.sleep(0.6)                      # a long hold: the shell times it, the service just passes it
            pad.emit(EV_KEY, BTN_SOUTH, 1)       # positive control: a live pad must carry this while Guide is held
            pad.emit(EV_KEY, BTN_SOUTH, 0)
            pad.emit(EV_KEY, BTN_MODE, 0)
            keys = nav.keys(0.4)
            if i == 0 and (KEY_HOMEPAGE, 1) in keys and (KEY_HOMEPAGE, 0) in keys:
                ok("pad 0 (player 1): Guide gives KEY_HOMEPAGE down and up on RuyaOS Navigation")
            elif i == 1 and not keys:
                ok("pad 1 (player 2): Guide gives nothing on RuyaOS Navigation")
            else:
                bad(f"pad {i}: Guide gave {keys} on RuyaOS Navigation")
            if i == 1:
                pid = ids.get(NAME + " 2", "?")
                if wait_for(lambda: (pid, "player-guide") in bodies(), 2):
                    ok(f"pad 1 (player 2): its Guide is ForeignInput({pid}, player-guide)")
                else:
                    bad(f"pad 1 (player 2): no ForeignInput player-guide; seen {bodies()}")
            reads = [g.events(300) for g in games]
            if not any(isinstance(ev, list) and (EV_KEY, BTN_SOUTH, 1) in ev for ev in reads):
                bad(f"pad {i}: BTN_SOUTH reached no virtual pad (dead pad?): {reads}")
            else:
                ok(f"pad {i}: BTN_SOUTH reaches a virtual pad while Guide is held")
            for j, ev in enumerate(reads):
                if isinstance(ev, list) and not any(c == BTN_MODE for _, c, _ in ev):
                    ok(f"pad {i}: no BTN_MODE on virtual pad {j + 1}")
                else:
                    bad(f"pad {i}: virtual pad {j + 1} read {ev}")
    finally:
        if mon:
            mon.terminate()
        for g in (game or []):
            g.close()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in pads:
            p.close()
    return fails


def cmd_owner(args):
    """RUY-38 (06 section 11.3): who drives the shell. Two pads, A and B. While the route is locked both navigate;
    B presses, then A, and the probe signs the profile in (route shell on its own connection), so A is player 1.
    Then B's BTN_SOUTH gives no key on RuyaOS Navigation and a ForeignInput(B, "press"), B's Guide no KEY_HOMEPAGE
    and a ForeignInput(B, "guide"), A's BTN_SOUTH gives KEY_ENTER. SetNavigator(B): B's BTN_SOUTH gives KEY_ENTER,
    A's BTN_SOUTH and Guide nothing. SetNavigator(""): A navigates again, B does not."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    def expect(got, want, label):
        ok(label) if got == want else bad(f"{label}: got {got}, wanted {want}")

    a = FakePad(phys="vm-check/pad0", name=NAME)
    b = FakePad(0x1234, 0x5679, "vm-check/pad1", NAME + " 2")
    bus = None
    mon = None
    try:
        def both():
            by_name = {r.get("name"): r for r in (devices() or [])}
            return by_name if NAME in by_name and NAME + " 2" in by_name else None

        rows = wait_for(both, 5)
        if not rows:
            bad("ListDevices does not list both pads")
            return fails
        aid, bid = rows[NAME]["id"], rows[NAME + " 2"]["id"]
        bus = Bus()
        nav = Nav()
        if nav.fd is None:
            bad("RuyaOS Navigation is not there")
            return fails
        mon, bodies = signal_bodies("ForeignInput")
        enter = [(KEY_ENTER, 1), (KEY_ENTER, 0)]
        home = [(KEY_HOMEPAGE, 1), (KEY_HOMEPAGE, 0)]

        def tap(pad, button):
            pad.emit(EV_KEY, button, 1)
            time.sleep(0.1)
            pad.emit(EV_KEY, button, 0)
            return nav.keys(0.4)

        expect(bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""]), "ok", "route locked")
        nav.keys(0.3)
        expect(tap(b, BTN_SOUTH), enter, "before the sign-in B's BTN_SOUTH gives KEY_ENTER")
        expect(tap(a, BTN_SOUTH), enter, "before the sign-in A's BTN_SOUTH gives KEY_ENTER")
        expect(bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""]), "ok",
               "route shell for the profile (A pressed last: player 1)")
        seat1 = next((r for r in (players() or []) if r.get("slot") == 1), {})
        expect(seat1.get("device_id"), aid, "ListPlayers: seat 1 is A")
        expect(tap(b, BTN_SOUTH), [], "after the sign-in B's BTN_SOUTH gives no key")
        expect(tap(a, BTN_SOUTH), enter, "A's BTN_SOUTH gives KEY_ENTER")
        expect(tap(b, BTN_MODE), [], "B's Guide gives no KEY_HOMEPAGE")
        expect(tap(a, BTN_MODE), home, "A's Guide gives KEY_HOMEPAGE")
        if wait_for(lambda: (bid, "press") in bodies() and (bid, "guide") in bodies(), 2):
            ok(f"busctl monitor saw ForeignInput({bid}, press) and ForeignInput({bid}, guide)")
        else:
            bad(f"ForeignInput of B: seen {bodies()}")
        if any(body and body[0] == aid for body in bodies()):
            bad(f"player 1's pad sent a ForeignInput: {bodies()}")
        expect(bus.call(SVC, PATH, IFC, "SetNavigator", [bid]), "ok", "SetNavigator(B): ok")
        expect(tap(b, BTN_SOUTH), enter, "the navigator B's BTN_SOUTH gives KEY_ENTER")
        expect(tap(a, BTN_SOUTH), [], "A's BTN_SOUTH gives nothing while B navigates")
        expect(tap(a, BTN_MODE), [], "A's Guide gives nothing while B navigates")
        expect(bus.call(SVC, PATH, IFC, "SetNavigator", [""]), "ok", "SetNavigator(\"\"): ok")
        expect(tap(a, BTN_SOUTH), enter, "A navigates again")
        expect(tap(b, BTN_SOUTH), [], "B does not")
        expect(bus.call(SVC, PATH, IFC, "SetNavigator", ["usb-0000-0000-gone"]), "unknown-device",
               "SetNavigator of a pad that is not there: unknown-device")
    finally:
        if mon:
            mon.terminate()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        a.close()
        b.close()
    return fails


# The only tag that gives nobody access: systemd's 71-seat.rules sets it on every hidraw node.
HARMLESS_TAGS = {"seat"}


def udev_tags(node, ever=False):
    """The tags of `node` in udev's database: those it has now (CURRENT_TAGS), or with `ever` also those a rule set
    and took away again (TAGS)."""
    out = subprocess.run(["udevadm", "info", "-q", "property", "-n", node], capture_output=True, text=True).stdout
    tags = set()
    for line in out.splitlines():
        if line.startswith("TAGS=" if ever else "CURRENT_TAGS="):
            tags |= {t for t in line.split("=", 1)[1].split(":") if t}
    return tags


def shell_running():
    """The shell (user ruya-shell) is up; the compositor and the shell are one process."""
    return subprocess.run(["pgrep", "-u", "ruya-shell", "-x", "ruya-shell"], capture_output=True).returncode == 0


def cmd_nodes(args):
    """RUY-446: a virtual pad node is ruya-input's with user rw and no group or other access, carries no
    uaccess tag and no ACL entry for ruya-shell; the navigation keyboard keeps uaccess, a ruya-input/kbm* node
    root made without vouching for it is foreign and has none (RUY-1063). RUY-581: it runs
    with the shell UP (the seat's active session is ruya-shell's, so logind would give it an entry on a
    node that still carried uaccess); with the shell stopped "no ruya-shell entry" could not fail."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    if not shell_running():
        bad("the shell is not running: the check of the ruya-shell ACL entry would pass on any node")
        return fails
    ok("the shell is running (the seat's session that logind would give an ACL entry)")
    pad = FakePad(phys="vm-check/pad0", name=NAME)
    kbm = None
    bus = None
    try:
        if not wait_for(lambda: len([d for d in (devices() or []) if d.get("name") == NAME]) == 1, 5):
            bad("ListDevices does not list the pad")
            return fails
        bus = Bus()
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-446", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        joined = join_by_name(bus, NAME, args.profile)
        if joined != ("ok", 1):
            bad(f"JoinPlayer of the pad as {args.profile} (RUY-121: only a seated pad gets a virtual pad): {joined}")
            return fails
        node = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
        if not node:
            bad("no virtual pad exists in the route app")
            return fails
        # The service's ACL entry comes after the add event; wait for it before reading the node.
        wait_for(lambda: args.user in acl_users(node)[1], 3)
        nodes = [node]
        for n in nodes:
            owner, named = acl_users(n)
            acl = subprocess.run(["getfacl", "-p", n], capture_output=True, text=True).stdout.splitlines()
            owner_ok = owner == "ruya-input"
            base_ok = "user::rw-" in acl and "group::---" in acl and "other::---" in acl
            ok(f"{n} is owned by ruya-input, user rw, group and other nothing") if owner_ok and base_ok else bad(
                f"{n}: owner {owner}, getfacl {[l for l in acl if l.startswith(('user::', 'group::', 'other::'))]}")
            tags = udev_tags(n)
            ok(f"{n} has no uaccess tag") if "uaccess" not in tags else bad(f"{n} carries the uaccess tag: {sorted(tags)}")
            ok(f"{n} has no ACL entry for ruya-shell (named: {named})") if "ruya-shell" not in named else bad(
                f"{n} has an ACL entry for ruya-shell: {named}")
            ok(f"{n} has the profile user's ACL entry") if args.user in named else bad(f"{n}: no entry for {args.user}: {named}")
        # ruya-inputd's other devices keep uaccess (the shell reads them): its navigation keyboard (06 section 3).
        nav_node = node_by("name", "RuyaOS Navigation")[0]
        ok(f"{nav_node} (the navigation keyboard, ruya-inputd's own) keeps the uaccess tag") if nav_node and             "uaccess" in udev_tags(nav_node) else bad(f"the navigation keyboard {nav_node}: tags {sorted(udev_tags(nav_node)) if nav_node else []}")
        # A ruya-input/ phys proves nothing (RUY-1063): a device ruya-inputd did not make is foreign, no uaccess.
        kbm = FakePad(0x1234, 0x567A, "ruya-input/kbm-check", NAME + " kbm", trusted=False)
        knode = wait_for(lambda: node_by("phys", "ruya-input/kbm-check")[0], 3)
        if not knode:
            bad("the ruya-input/kbm stand-in has no node")
        else:
            subprocess.run(["udevadm", "settle", "--timeout=10"])
            ok(f"{knode} (phys ruya-input/kbm*, not ruya-inputd's) has no uaccess tag") if "uaccess" not in udev_tags(knode)                 else bad(f"{knode} (phys ruya-input/kbm*, not ruya-inputd's) carries uaccess: {sorted(udev_tags(knode))}")
    finally:
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        if kbm:
            kbm.close()
        pad.close()
        # Leave no device behind: a later check in the same boot counts the pads ListDevices lists.
        wait_for(lambda: not [d for d in (devices() or []) if d.get("name", "").startswith(NAME)]
                 and not node_by("phys", "vm-check/pad0")[0] and not node_by("phys", "ruya-input/kbm-check")[0], 5)
        time.sleep(1.5)
    return fails


KEY_1, KEY_0, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_POWER = 2, 11, 103, 108, 105, 106, 116
FOREIGN_KEYS = list(range(KEY_1, KEY_0 + 1)) + [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_ENTER, KEY_POWER]
FOREIGN_KBD = "RuyaOS Check Foreign Keyboard"
FOREIGN_BUTTONS = "RuyaOS Check Foreign Buttons"
FOREIGN_PAD = "RuyaOS Check Foreign Pad"
RADIO_KBD = "RuyaOS Check Radio Keys"
RADIO_KEYS = [KEY_BLUETOOTH, KEY_WLAN, KEY_UWB, KEY_WWAN, KEY_RFKILL]


def press_keys(fd, keys, switches):
    """Presses and releases every key, then closes and opens every switch."""
    for kind, codes in ((EV_KEY, keys), (EV_SW, switches)):
        for code in codes:
            for v in (1, 0):
                os.write(fd, EVENT.pack(0, 0, kind, code, v) + EVENT.pack(0, 0, EV_SYN, 0, 0))
                time.sleep(0.05)


def cmd_mkdev(args):
    """As a profile user (RUY-1063): makes a uinput keyboard (digits, arrows, Enter, KEY_POWER), a set of buttons
    (KEY_POWER, KEY_SLEEP and the lid switch, RUY-2313), the radio keys and switch (RUY-2328) or a pad with phys ruya-input/pad1 through /dev/uinput,
    prints "made <sysname> <node>" (or "refused <errno>"), with --send presses every key of the keyboard once
    after --settle seconds and prints "sent", does the same at each line "press" on stdin (with codes behind it only
    those keys and switches), and holds the device until
    --seconds ran out or stdin closes. --trusted (root): root vouches for the device, so it is hardware."""
    trust = trusted_uinput() if args.trusted else None
    vouched, dev, keys, switches = None, None, [], []
    try:
        if args.kind == "pad":
            dev = FakePad(0x1234, 0x567B, "ruya-input/pad1", FOREIGN_PAD, trusted=False)
            fd = dev.fd
        else:
            name, keys, switches = {"keyboard": (FOREIGN_KBD, FOREIGN_KEYS, []),
                                    "buttons": (FOREIGN_BUTTONS, [KEY_POWER, KEY_SLEEP], [SW_LID]),
                                    "radio": (RADIO_KBD, RADIO_KEYS, [SW_RFKILL_ALL])}[args.kind]
            fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
            for ev, setbit, codes in ((EV_KEY, UI_SET_KEYBIT, keys), (EV_SW, UI_SET_SWBIT, switches)):
                if codes:
                    fcntl.ioctl(fd, UI_SET_EVBIT, ev)
                for code in codes:
                    fcntl.ioctl(fd, setbit, code)
            fcntl.ioctl(fd, UI_SET_PHYS, b"ruya-input/kbm1\0")
            name = (name.replace("Foreign", "Trusted") if trust else name).encode().ljust(80, b"\0")
            fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("HHHH80sI", 0x03, 0x1209, 0x0003, 1, name, 0))
            fcntl.ioctl(fd, UI_DEV_CREATE)
    except OSError as e:
        print(f"refused {errno.errorcode.get(e.errno, e.errno)}", flush=True)
        return
    try:
        if trust:
            vouched = trust.trust(fd)
        buf = bytearray(64)
        fcntl.ioctl(fd, 0x8040552C, buf)  # UI_GET_SYSNAME
        sysname = bytes(buf).split(b"\0", 1)[0].decode()
        ev = glob.glob(f"/sys/devices/virtual/input/{sysname}/event*")
        print(f"made {sysname} /dev/input/{os.path.basename(ev[0]) if ev else '?'}", flush=True)
        if args.send and dev is None:
            time.sleep(args.settle)
            press_keys(fd, keys, switches)
            print("sent", flush=True)
        end = time.monotonic() + args.seconds
        while select.select([sys.stdin], [], [], max(0, end - time.monotonic()))[0]:
            line = sys.stdin.readline()
            if not line:
                break
            word, *only = line.split() or [""]
            if word == "press":
                press_keys(fd, *([c for c in codes if not only or str(c) in only] for codes in (keys, switches)))
                print("sent", flush=True)
    finally:
        if vouched:
            trust.untrust(vouched)
        if dev:
            dev.close()
        else:
            fcntl.ioctl(fd, UI_DEV_DESTROY)
            os.close(fd)


class HeldDevice:
    """A `mkdev` in a process of its own, as `user` (None: root, which vouches for it). `node` is None when it
    could not be made, and `said` tells why."""

    def __init__(self, kind, user=None, seconds=120):
        run = [sys.executable, os.path.abspath(__file__), "mkdev", kind, "--seconds", str(seconds)]
        self.proc = subprocess.Popen(["runuser", "-u", user, "--", *run] if user else [*run, "--trusted"],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.said = self.proc.stdout.readline().strip()
        made = self.said.split() if self.said.startswith("made ") else [None] * 3
        self.sysname, self.node = made[1], made[2]

    def press(self, *codes):
        """Every key and switch once, or only `codes`; back when the kernel has them."""
        try:
            self.proc.stdin.write(" ".join(["press", *map(str, codes)]) + "\n")
            self.proc.stdin.flush()
        except (OSError, ValueError):
            return False
        return self.proc.stdout.readline().strip() == "sent"

    def close(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(5)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


# The only way an open is refused; any other failure of it says nothing about who may open the node.
REFUSED = "open refused EACCES"
OPEN_MODES = {"rw": ["--write"], "r": [], "w": ["--only-write"]}


def opens_as(user, node, mode="rw"):
    """Whether `user` can open `node` (`mode` of OPEN_MODES), and what the open said."""
    out = subprocess.run(["runuser", "-u", user, "--", sys.executable, os.path.abspath(__file__), "open", *OPEN_MODES[mode], node],
                         capture_output=True, text=True).stdout.strip()
    return out == "open ok", out


def udev_props(node):
    out = subprocess.run(["udevadm", "info", "-q", "property", "-n", node], capture_output=True, text=True).stdout
    return dict(l.split("=", 1) for l in out.splitlines() if "=" in l)


def journal_since(since, unit="ruya-inputd"):
    return subprocess.run(["journalctl", "-u", unit, "--since", since, "--no-pager", "-o", "cat"],
                          capture_output=True, text=True).stdout


LOGIND = ("org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager")
# What logind (systemd 259) logs when it takes KEY_POWER, KEY_SLEEP and a closing lid, also while it is inhibited.
LOGIND_TAKES = ("Power key pressed", "Suspend key pressed", "Lid closed")
HANDLE_KEYS = "handle-power-key:handle-suspend-key:handle-lid-switch"


def logind_property(name):
    return subprocess.run(["busctl", "get-property", *LOGIND, name], capture_output=True, text=True).stdout.strip()


def holds_open(pid, node):
    """Whether the process `pid` has `node` open."""
    try:
        return any(os.path.realpath(f"/proc/{pid}/fd/{f}") == node for f in os.listdir(f"/proc/{pid}/fd"))
    except OSError:
        return False


def logind_holds(node):
    pid = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "systemd-logind"],
                         capture_output=True, text=True).stdout.strip()
    return holds_open(pid, node)


class KeysInhibited:
    """While it is up logind logs the power key, the sleep key and the lid but does not act on them."""

    def __init__(self):
        self.proc = subprocess.Popen(["systemd-inhibit", f"--what={HANDLE_KEYS}", "--mode=block", "--who=vm-input-check",
                                      "--why=the check presses the power key", "cat"], stdin=subprocess.PIPE)

    def up(self):
        return bool(wait_for(lambda: set(HANDLE_KEYS.split(":")) <= set(re.findall("[a-z-]+", logind_property("BlockInhibited"))), 5))

    def close(self):
        self.proc.stdin.close()
        self.proc.wait(5)


def check_power_keys(expect, user):
    """RUY-2313 (06 section 3 rule 1): no device `user` makes is the console's power, sleep or lid switch. A keyboard
    with KEY_POWER and a set of buttons (KEY_POWER, KEY_SLEEP, the lid) never get udev's ID_INPUT_KEY,
    ID_INPUT_SWITCH or the tag power-switch, at add, at a replayed add (coldplug) and at change, and logind does not
    open them. The console's own power button, and the same buttons when root vouches for them, are open: so the
    check can fail. Then the keys are pressed, the foreign ones first: logind's journal must name each key once,
    for root's buttons. First with logind inhibited, so an image that takes them says so and stays up; only when it
    did not, once more without the inhibitor."""
    since = time.strftime("%Y-%m-%d %H:%M:%S")

    def settle():
        subprocess.run(["udevadm", "settle", "--timeout=10"])

    def taken():
        log = journal_since(since, "systemd-logind")
        return {t: log.count(t) for t in LOGIND_TAKES}

    own = node_by("name", "Power Button")[0]
    expect(own and "power-switch" in udev_tags(own) and logind_holds(own),
           f"the console's own power button {own} is logind's",
           f"the console's own power button {own}: tags {sorted(udev_tags(own)) if own else []}, or logind does not hold it open")
    clean = True

    def judge(cond, good, wrong):
        nonlocal clean
        clean = clean and bool(cond)
        expect(cond, good, wrong)

    def press(d):
        if not d.press():
            judge(False, "", f"the keys of {d.node} were not pressed: the counts below prove nothing")

    held, guard = [], None
    try:
        for kind in ("keyboard", "buttons"):
            d = HeldDevice(kind, user)
            held.append(d)
            if not d.node:
                expect(False, "", f"{user} could not make a uinput {kind}: {d.said!r}")
                return
            for action in ("add", "a second add", "change"):
                if action != "add":
                    subprocess.run(["udevadm", "trigger", f"--action={action.split()[-1]}", f"--name-match={d.node}"])
                settle()
                pr, tags = udev_props(d.node), udev_tags(d.node, ever=True)
                left = sorted({"ID_INPUT_KEY", "ID_INPUT_SWITCH"} & set(pr))
                judge(pr.get("RUYA_INPUT_ORIGIN") == "foreign" and not left and "power-switch" not in tags,
                      f"{action}: the foreign {kind} {d.node} was never a power switch to udev",
                      f"{action}: the foreign {kind} {d.node}: origin {pr.get('RUYA_INPUT_ORIGIN')!r}, {left}, tags ever set {sorted(tags)}")
        foreign = list(held)
        # Made last: when logind has it, it has seen the events of the foreign ones.
        control = HeldDevice("buttons")
        held.append(control)
        seen = control.node and wait_for(lambda: logind_holds(control.node), 5)
        judge(seen, f"logind opens the same buttons when root vouches for them ({control.node})",
              f"logind does not open root's own buttons ({control.said!r}): the checks on the foreign ones prove nothing")
        if not control.node:
            return
        for d in foreign:
            judge(not logind_holds(d.node), f"logind does not open the foreign {d.node}", f"logind holds the foreign {d.node} open")
        for inhibited in (True, False):
            if not inhibited:
                if not clean:
                    print("the keys are not pressed without the inhibitor: a check above failed", flush=True)
                    return
                guard.close()
                freed = wait_for(lambda: "handle-power-key" not in logind_property("BlockInhibited"), 5)
                expect(freed, "the inhibitor is gone", "handle-power-key is still inhibited: the second round proves less")
                for d in foreign:
                    press(d)
            guard = KeysInhibited()
            if not guard.up():
                expect(False, "", f"logind is not inhibited ({logind_property('BlockInhibited')}): no key pressed")
                return
            if inhibited:
                for d in foreign:
                    press(d)
            press(control)
            want = 1 if inhibited else 2
            wait_for(lambda: all(n >= want for n in taken().values()), 5)
            for text, n in taken().items():
                judge(n == want, f"logind takes {text!r} from root's buttons only ({'inhibited' if inhibited else 'not inhibited'})",
                      f"logind logged {text!r} {n} times, not {want}: " + ("it takes the foreign one" if n > want else "it misses root's"))
        going = [logind_property(p) for p in ("PreparingForShutdown", "PreparingForSleep")]
        expect(going == ["b false"] * 2, "the console neither sleeps nor shuts down", f"PreparingForShutdown, PreparingForSleep: {going}")
    finally:
        for d in held:
            d.close()
        if guard:
            guard.close()


RADIO_SOCKET, RADIO_SERVICE = "ruya-radio-keys.socket", "ruya-radio-keys.service"
SYS_RFKILL = "/sys/class/rfkill"
RFKILL_EVENT = struct.Struct("IBBBB")  # idx type op soft hard
RFKILL_OP_CHANGE = 2
# The kernel acts on radio keys at most once per 200 ms; twice that also covers a slow VM.
RADIO_SETTLE = 0.4
RADIO_DROPIN = f"/run/systemd/system/{RADIO_SERVICE}.d/90-vm-input-check.conf"
# What the kernel logs when the last file that keeps radio keys off closes.
RADIO_KEYS_ON = "rfkill: input handler enabled"


def radios():
    """Every radio's soft block, by its rfkill name."""
    found = {}
    for path in glob.glob(f"{SYS_RFKILL}/*/soft"):
        try:
            with open(path) as f:
                found[path.split("/")[-2]] = f.read().strip()
        except OSError:
            pass  # gone since the listing
    return found


def set_radio(name, soft):
    with open(f"{SYS_RFKILL}/{name}/soft", "w") as f:
        f.write(soft)


class RadioWatch:
    """The kernel's own record of radio changes, so one that was undone again is seen too."""

    def __init__(self):
        self.fd = os.open("/dev/rfkill", os.O_RDONLY | os.O_NONBLOCK)
        self.changes()

    def changes(self):
        """(radio, soft, hard) of every change since the last call."""
        found = []
        while True:
            try:
                event = os.read(self.fd, RFKILL_EVENT.size)
            except BlockingIOError:
                return found
            idx, _type, op, soft, hard = RFKILL_EVENT.unpack(event)
            if op == RFKILL_OP_CHANGE:
                found.append((f"rfkill{idx}", soft, hard))

    def close(self):
        os.close(self.fd)


class StandInRadio:
    """A Bluetooth radio of the kernel's virtual driver. Raw (0x80): BlueZ makes no adapter of it."""

    def __init__(self):
        subprocess.run(["modprobe", "hci_vhci"], check=False)
        self.fd = os.open("/dev/vhci", os.O_RDWR | os.O_NONBLOCK)
        os.write(self.fd, bytes([0xFF, 0x80]))

    def close(self):
        os.close(self.fd)


def radio_keys_on_count():
    """How often this boot's kernel log says that radio keys work again."""
    subprocess.run(["journalctl", "--sync"], check=False)
    return subprocess.run(["journalctl", "-k", "--no-pager", "-o", "cat"], capture_output=True, text=True).stdout.count(RADIO_KEYS_ON)


def in_a_vm():
    return subprocess.run(["systemd-detect-virt", "--vm", "--quiet"]).returncode == 0


def check_radio_keys(expect, user):
    """RUY-2328 (01 section 3 item 20): radio keys change nothing, whoever made the device they are on. Every key and
    the switch, from a device of `user` and from one root vouches for: when the device appears, at each press, while
    ruya-radio-keys.service restarts (eight times, past systemd's usual start limit) and while ruya-inputd does, and after systemd
    re-executed itself. The kernel log must not say in between that radio keys work again: a gap too short for a press
    shows there. In a VM a stand-in radio is made, which must be the only one; a control step stops the socket and must
    see the Bluetooth key work and the kernel say so: so the check can fail. Then the service is made to fail:
    ruya-inputd must start without it. On hardware its own radios are watched, nothing is pressed unless the units are
    active, the first change ends the check, and the two last steps are left out."""
    def active():
        return [subprocess.run(["systemctl", "is-active", u], capture_output=True, text=True).stdout.strip()
                for u in (RADIO_SOCKET, RADIO_SERVICE)]

    now = active()
    expect(now == ["active"] * 2, f"{RADIO_SOCKET} and {RADIO_SERVICE} are active",
           f"{RADIO_SOCKET}, {RADIO_SERVICE}: {now}; no radio key pressed")
    if now != ["active"] * 2:
        return
    virtual = in_a_vm()
    before, held, watch, stand_in = {}, [], None, None
    on_count = radio_keys_on_count()

    def systemctl(*args, timeout=None):
        return subprocess.run(["systemctl", *args], check=False, timeout=timeout).returncode

    def restore(name, soft):
        try:
            set_radio(name, soft)
        except OSError as e:
            expect(False, "", f"{name} could not be set back to soft={soft}: {e}")

    def unchanged(what):
        time.sleep(RADIO_SETTLE)
        now, changes, on = radios(), watch.changes(), radio_keys_on_count()
        same = now == before and not changes
        expect(same, f"radio keys change nothing: {what}", f"{what}: the radios were {before}, are {now}, changes {changes}; "
               "restart the console, the kernel keeps what the key did")
        expect(on == on_count, f"radio keys stayed off: {what}", f"{what}: the kernel said {on - on_count} times that radio keys work again")
        return same and on == on_count

    def press(d, *codes):
        if d.press(*codes):
            return True
        expect(False, "", f"the radio keys of {d.node} were not pressed: the check proves nothing")
        return False

    def during(d, what, script):
        run = subprocess.Popen(["sh", "-ec", script])
        going = True
        while going:
            going = run.poll() is None  # one more press after the end
            if not press(d, KEY_BLUETOOTH):
                run.wait()
                return False
        expect(run.returncode == 0, f"{what}: done", f"{what}: exit {run.returncode}")
        return unchanged(what)

    def control(d):
        name = next(iter(before))
        try:
            systemctl("stop", RADIO_SOCKET)
            for _ in range(2):  # a toggle: the second press puts the kernel's own state back
                if not press(d, KEY_BLUETOOTH):
                    return
                time.sleep(RADIO_SETTLE)
            seen = watch.changes()
            expect((name, 1, 0) in seen, "control: without the socket the Bluetooth key works, so this check can fail",
                   f"control: without the socket the Bluetooth key changed nothing ({seen}): the check proves nothing")
            on = radio_keys_on_count()
            expect(on > on_count, "control: the kernel said that radio keys work again",
                   f"control: the kernel log has no new {RADIO_KEYS_ON!r}: a short gap above would not have shown")
        finally:
            systemctl("start", RADIO_SERVICE)
            restore(name, "0")
            now = active()
            expect(now == ["active"] * 2 and radios() == before, "control: the units are active and the radio is on again",
                   f"control: {RADIO_SOCKET}, {RADIO_SERVICE}: {now}, the radios {radios()}, want {before}")
        off_again(d, "a press after the control step")

    def off_again(d, what):
        nonlocal on_count
        watch.changes()
        on_count = radio_keys_on_count()
        if press(d, KEY_BLUETOOTH):
            unchanged(what)

    def failing_service(d):
        """The service cannot start: ruya-inputd, which waits for it, starts once systemd has given it up."""
        try:
            os.makedirs(os.path.dirname(RADIO_DROPIN), exist_ok=True)
            with open(RADIO_DROPIN, "w") as f:
                f.write("[Service]\nExecStart=\nExecStart=/usr/bin/false\n")
            systemctl("daemon-reload")
            systemctl("stop", "ruya-inputd")
            systemctl("stop", RADIO_SOCKET)
            try:
                rc = systemctl("start", "ruya-inputd", timeout=30)
            except subprocess.TimeoutExpired:
                rc = "none after 30 s"
            expect(rc == 0, "ruya-inputd starts when the radio keys service cannot",
                   f"ruya-inputd does not start when the radio keys service fails: systemctl's answer {rc}")
            now = active()
            expect(now == ["failed"] * 2, "systemd gave the failing service up",
                   f"the service was made to fail, but {RADIO_SOCKET}, {RADIO_SERVICE} are {now}: the step proves nothing")
        finally:
            if os.path.exists(RADIO_DROPIN):
                os.remove(RADIO_DROPIN)
            systemctl("daemon-reload")
            # The socket's limit (5 tries in 60 s) is spent: a start holds only once that window has passed.
            for _ in range(25):
                systemctl("stop", RADIO_SOCKET)
                systemctl("reset-failed", RADIO_SOCKET, RADIO_SERVICE)
                systemctl("start", RADIO_SERVICE)
                time.sleep(1)
                if active() == ["active"] * 2:
                    break
                time.sleep(2)
            systemctl("start", "ruya-inputd")
            now = active()
            expect(now == ["active"] * 2, "the units are active again after the failing service",
                   f"after the failing service {RADIO_SOCKET}, {RADIO_SERVICE} are {now}: restart the console")
        if now == ["active"] * 2:
            off_again(d, "a press after the failing service")

    try:
        if virtual:
            try:
                stand_in = StandInRadio()
            except OSError as e:
                expect(False, "", f"no stand-in radio: {e}")
                return
            wait_for(radios, 5)
            time.sleep(1)  # systemd-rfkill puts back what it saved for this radio
            for name in radios():
                restore(name, "0")
        before = radios()
        expect(before, f"radios: {before}", "there is no radio: the check proves nothing")
        if not before:
            return
        if virtual and len(before) != 1:
            expect(False, "", f"the VM has a radio beside the stand-in: {sorted(before)}; the control step needs it to be the only one")
            return
        watch = RadioWatch()
        for who in (user, None):
            d = HeldDevice("radio", who, seconds=300)
            held.append(d)
            if not d.node:
                expect(False, "", f"{who or 'root'} could not make a device with radio keys: {d.said!r}")
                return
            owner = f"{who or 'root'}'s {d.node}"
            if not unchanged(f"{owner} appears"):
                return
            for code in [*RADIO_KEYS, SW_RFKILL_ALL]:
                if not press(d, code) or not unchanged(f"{owner}, {'switch' if code == SW_RFKILL_ALL else 'key'} {code}"):
                    return
        d = held[0]
        for what, script in (
                (f"while {RADIO_SERVICE} restarts", f"for i in 1 2 3 4 5 6 7 8; do systemctl restart {RADIO_SERVICE}; done"),
                ("while ruya-inputd restarts", "systemctl restart ruya-inputd"),
                ("over systemctl daemon-reexec", "systemctl daemon-reexec; for i in $(seq 50); do "
                 f"systemctl is-active -q {RADIO_SERVICE} && exit 0; sleep 0.1; done; exit 1")):
            if not during(d, what, script):
                return
        if virtual:
            control(d)
            failing_service(d)
        else:
            print("the control step and the failing service are left out: they are for a VM only", flush=True)
    finally:
        for d in held:
            d.close()
        for name, soft in radios().items():
            if before.get(name, soft) != soft:
                restore(name, before[name])
        if watch:
            watch.close()
        if stand_in:
            stand_in.close()


def cmd_uinput(args):
    """RUY-1063 (06 section 3 rule 1), with the shell UP (the ruya-shell ACL entry could not fail without it):
    /dev/uinput opens for the signed-in profile's user only, for the other after a switch, for neither after a
    lock; a keyboard and a pad (phys ruya-input/pad1) that profile makes are foreign: ruya-input's, its user's
    ACL entry only while it is signed in, no ruya-shell entry, no tag that gives access,
    LIBINPUT_IGNORE_DEVICE=1, and ruya-inputd never reads them; none of its devices is a power, sleep or lid switch
    (check_power_keys); radio keys change nothing (check_radio_keys); after a restart of ruya-inputd its navigation
    keyboard and a virtual pad carry its marker (own) and the shell holds the new navigation node open."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    def expect(cond, good, wrong):
        ok(good) if cond else bad(wrong)

    if not shell_running():
        bad("the shell is not running: the check of the ruya-shell ACL entry would pass on any node")
        return fails
    me, other = args.user, args.other
    uinput = "/dev/uinput"
    other_profile = other[len("ruya-"):] if other.startswith("ruya-") else other
    since = time.strftime("%Y-%m-%d %H:%M:%S")
    bus = Bus()
    held = []
    pad = None
    try:
        # 1. Criterion 6: the signed-in profile only, the other after a switch, neither when locked.
        expect(bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""]) == "ok", "SetRoute shell me",
               "SetRoute shell me failed")
        a, b = opens_as(me, uinput), opens_as(other, uinput)
        expect(a[0] and not b[0], f"/dev/uinput opens for {me}, not for {other} ({b[1]})", f"signed in {me}: {me} {a[1]}, {other} {b[1]}")
        bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", other_profile, ""])
        a, b = opens_as(me, uinput), opens_as(other, uinput)
        expect(b[0] and not a[0], f"after the switch /dev/uinput opens for {other}, not for {me}", f"switched: {me} {a[1]}, {other} {b[1]}")
        bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""])
        a, b = opens_as(me, uinput), opens_as(other, uinput)
        expect(not a[0] and not b[0], "locked: /dev/uinput opens for neither", f"locked: {me} {a[1]}, {other} {b[1]}")
        owner, named = acl_users("/dev/uinput")
        expect(owner == "ruya-input" and not named, "locked: /dev/uinput is ruya-input's with no named entry",
               f"locked: /dev/uinput owner {owner}, named {named}")
        bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        # A device that appears within 2 s of a profile change is nobody's (it may be the last profile's).
        time.sleep(2.2)
        # 2. Criteria 3 and 7: what the profile makes is foreign.
        for kind, name in (("keyboard", FOREIGN_KBD), ("pad", FOREIGN_PAD)):
            d = HeldDevice(kind, me)
            held.append(d)
            if not d.node:
                bad(f"{me} could not make a uinput {kind}: {d.said!r}")
                continue
            sysname, node = d.sysname, d.node
            subprocess.run(["udevadm", "settle", "--timeout=10"])
            wait_for(lambda: acl_users(node)[1] == [me], 3)
            owner, named = acl_users(node)
            pr = udev_props(node)
            tags = udev_tags(node) - HARMLESS_TAGS
            expect(pr.get("RUYA_INPUT_ORIGIN") == "foreign", f"{kind} {sysname}: RUYA_INPUT_ORIGIN=foreign",
                   f"{kind} {sysname}: origin {pr.get('RUYA_INPUT_ORIGIN')!r}")
            expect(owner == "ruya-input", f"{kind} {node} is ruya-input's", f"{kind} {node}: owner {owner}")
            expect(named == [me], f"{kind} {node}: the ACL names {me} only", f"{kind} {node}: named {named}")
            expect("ruya-shell" not in named, f"{kind} {node}: no ruya-shell entry", f"{kind} {node}: ruya-shell entry")
            expect(not tags, f"{kind} {node}: no tag that gives access",
                   f"{kind} {node}: tags {sorted(tags)}")
            expect(pr.get("LIBINPUT_IGNORE_DEVICE") == "1", f"{kind} {node}: LIBINPUT_IGNORE_DEVICE=1",
                   f"{kind} {node}: LIBINPUT_IGNORE_DEVICE {pr.get('LIBINPUT_IGNORE_DEVICE')!r}")
            # The switch closes it, the way back opens it again.
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", other_profile, ""])
            expect(acl_users(node)[1] == [], f"{kind} {node}: no entry while {other} is signed in",
                   f"{kind} {node}: named {acl_users(node)[1]} while {other} is signed in")
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            expect(acl_users(node)[1] == [me], f"{kind} {node}: {me}'s again after the way back",
                   f"{kind} {node}: named {acl_users(node)[1]} after the way back")
            time.sleep(2.2)
        time.sleep(2.5)  # one rescan of ruya-inputd (2 s): it must not pick the pad up
        log = journal_since(since)
        expect(f"using {FOREIGN_PAD}" not in log and f"using {FOREIGN_KBD}" not in log,
               "ruya-inputd did not read the foreign pad (phys ruya-input/pad1) or keyboard",
               "ruya-inputd logged 'using' for a foreign device")
        names = [d.get("name") for d in (devices() or [])]
        expect(FOREIGN_PAD not in names, "ListDevices does not list the foreign pad", f"ListDevices lists {names}")
        for d in held:
            d.close()
        held = []
        check_power_keys(expect, me)
        check_radio_keys(expect, me)
        # 3. Criterion 8: after a restart the navigation keyboard and a virtual pad are ruya-inputd's own.
        restarted = time.strftime("%Y-%m-%d %H:%M:%S")
        subprocess.run(["systemctl", "restart", "ruya-inputd"], check=False)
        nav = wait_for(lambda: node_by("name", "RuyaOS Navigation")[1], 5)
        nav_node = node_by("name", "RuyaOS Navigation")[0]
        if not nav or not nav_node:
            bad("no navigation keyboard after the restart")
            return fails
        subprocess.run(["udevadm", "settle", "--timeout=10"])
        expect(os.path.isfile(f"/run/ruya-input/own/{nav}"), f"the navigation keyboard {nav} has its marker",
               f"no /run/ruya-input/own/{nav}: {os.listdir('/run/ruya-input/own') if os.path.isdir('/run/ruya-input/own') else 'no dir'}")
        expect(udev_props(nav_node).get("RUYA_INPUT_ORIGIN") == "own" and "uaccess" in udev_tags(nav_node),
               f"{nav_node}: RUYA_INPUT_ORIGIN=own with the uaccess tag", f"{nav_node}: {udev_props(nav_node).get('RUYA_INPUT_ORIGIN')!r}, tags {sorted(udev_tags(nav_node))}")
        spid = subprocess.run(["pgrep", "-u", "ruya-shell", "-x", "ruya-shell"], capture_output=True, text=True).stdout.split()
        held_open = spid and wait_for(lambda: holds_open(spid[0], nav_node), 5)
        expect(held_open, f"the shell holds the new navigation node {nav_node} open (it navigates)",
               f"the shell does not hold {nav_node} open")
        # The shell sends its route again to the new service; the probe's route must come after it.
        wait_for(lambda: f"profile '{args.profile}'" in journal_since(restarted), 5)
        pad = FakePad(phys="vm-check/pad0", name=NAME)
        if not wait_for(lambda: NAME in [d.get("name") for d in (devices() or [])], 5):
            bad("ListDevices does not list the trusted stand-in pad")
            return fails
        ok("the stand-in pad root vouched for is read as hardware")
        bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-1063", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        join_by_name(bus, NAME, args.profile)
        wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
        vnode, vsys = node_by("phys", "ruya-input/pad1")
        if not vnode:
            bad("no virtual pad in the route app")
            return fails
        subprocess.run(["udevadm", "settle", "--timeout=10"])
        expect(os.path.isfile(f"/run/ruya-input/own/{vsys}") and udev_props(vnode).get("RUYA_INPUT_ORIGIN") == "own",
               f"the virtual pad {vsys} has its marker and RUYA_INPUT_ORIGIN=own",
               f"the virtual pad {vsys}: marker {os.path.isfile(f'/run/ruya-input/own/{vsys}')}, origin {udev_props(vnode).get('RUYA_INPUT_ORIGIN')!r}")
    finally:
        for d in held:
            d.close()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        if pad:
            pad.close()
    return fails


MATCH_MODULES = ("uhid", "hid_playstation", "hid_nintendo")
MATCH_OWN, MATCH_ROOT = "RuyaOS Check Own Pad", "RuyaOS Check Root Pad"
# What a Bluetooth LE pad may call itself: our HID_PHYS on a line of its own.
MATCH_LE = "RuyaOS Check LE Pad\nHID_PHYS=ruya-input/le"
MATCH_LOCKED = {"owner": "ruya-input", "acl": ["group::---", "other::---", "user::rw-"], "origin": "own",
                "tags": [], "libinput": "1", "kinds": []}


def match_state(node):
    """What udev and the ACL say about one node: the parts the rules of RUY-2301 set, and what kinds of input device
    udev found it to be: none of ours, whose nodes it leaves alone because that takes long (RUY-2442)."""
    acl = [l for l in subprocess.run(["getfacl", "-pcE", node], capture_output=True, text=True).stdout.splitlines() if l]
    pr = udev_props(node)
    return {"owner": acl_users(node)[0], "acl": sorted(acl), "origin": pr.get("RUYA_INPUT_ORIGIN", ""),
            "tags": sorted(udev_tags(node, ever=True) - HARMLESS_TAGS), "libinput": pr.get("LIBINPUT_IGNORE_DEVICE", ""),
            "kinds": sorted(k for k in pr if k.startswith("ID_INPUT_") and pr[k])}


def uhid_node():
    """Owner, group, mode and named ACL entries of /dev/uhid, and who else is in its group."""
    st = os.stat("/dev/uhid")
    group = grp.getgrgid(st.st_gid)
    others = sorted(set(group.gr_mem) | {p.pw_name for p in pwd.getpwall() if p.pw_gid == st.st_gid} - {"ruya-input"})
    return {"owner": pwd.getpwuid(st.st_uid).pw_name, "group": group.gr_name, "mode": oct(st.st_mode & 0o777),
            "named": acl_users("/dev/uhid")[1], "others in the group": others}


def uhid_stand_in(*args, **kw):
    try:
        import vm_uhid_pad
    except ImportError:
        sys.exit("vm_uhid_pad.py is missing: copy it next to vm-input-probe.py (RUY-2301)")
    return vm_uhid_pad.StandIn(*args, **kw)


def cmd_match(args):
    """RUY-2301 (06 section 3), with the shell UP: /dev/uhid is root:ruya-input 0660 and opens for ruya-input
    only, the drivers of the matched pads are loaded, and every node (pad, motion, touchpad, headset jack,
    mouse, hidraw) of a USB DualSense made through it with HID_PHYS ruya-input/... is ruya-input's, 0600, own,
    without a tag that gives access and not looked into by udev (no ID_INPUT_*, RUY-2442), at add and after a change; no profile and not the shell opens one, ruya-inputd does not read it
    and logind does not watch it. Two pads show that this can fail: root's USB one with another phys, and one
    as bluetoothd makes it whose name spells our phys, are hardware and ruya-inputd reads them."""
    fails = 0

    def expect(cond, good, wrong):
        nonlocal fails
        fails += 0 if cond else 1
        print(f"PASS: {good}" if cond else f"FAIL: {wrong}", flush=True)

    if not shell_running():
        expect(False, "", "the shell is not running: the checks of its ACL entry and of logind's would pass on any node")
        return fails
    for m in MATCH_MODULES:
        expect(os.path.isdir(f"/sys/module/{m}"), f"module {m} is loaded", f"module {m} is not loaded (modules-load.d/ruyaos-input.conf)")
    have = uhid_node()
    want = {"owner": "root", "group": "ruya-input", "mode": "0o660", "named": [], "others in the group": []}
    expect(have == want, "/dev/uhid is root:ruya-input 0660, no named entry, nobody else in the group", f"/dev/uhid: {have}")
    for user, may in (("ruya-input", True), (args.user, False), (args.other, False), ("ruya-shell", False)):
        said = opens_as(user, "/dev/uhid")[1]
        expect(said == ("open ok" if may else REFUSED), f"{user} {'opens' if may else 'cannot open'} /dev/uhid", f"{user} on /dev/uhid: {said!r}")

    since = time.strftime("%Y-%m-%d %H:%M:%S")
    held = []

    def make(phys, mac, bus, name):
        pad = uhid_stand_in(phys, mac, bus, name)
        held.append(pad)
        # The driver's four input devices (Bluetooth: no headset jack), hidraw, and what mousedev adds.
        n = 5 if bus == "usb" else 4
        made = wait_for(lambda: len([k for _, k in pad.nodes() if k != "mouse"]) >= n, 10)
        subprocess.run(["udevadm", "settle", "--timeout=10"])
        nodes = pad.nodes()
        expect(made, f"{name!r}: the kernel's driver made its nodes ({len(nodes)})", f"{name!r}: only {nodes}")
        return nodes

    try:
        own = make("ruya-input/check", "02:52:59:23:01:01", "usb", MATCH_OWN)
        for action in ("add", "change"):
            if action == "change":
                for node, _ in own:
                    subprocess.run(["udevadm", "trigger", "--action=change", f"--name-match={node}"])
                subprocess.run(["udevadm", "settle", "--timeout=10"])
            for node, name in own:
                state = match_state(node)
                expect(state == MATCH_LOCKED, f"{action}: {node} ({name}) is ruya-input's, 0600, own, no tag that gives access, not looked into", f"{action}: {node} ({name}): {state}")
        for user in (args.user, args.other, "ruya-shell"):
            control = opens_as(user, "/dev/null")[1]
            expect(control == "open ok", f"{user} can open something (/dev/null), so a refusal below is one", f"{user} on /dev/null: {control!r}")
            answers = {node: opens_as(user, node)[1] for node, _ in own}
            others = {node: said for node, said in answers.items() if said != REFUSED}
            expect(own and not others, f"{user} opens no node of our pad", f"{user} on our pad's nodes: {others or 'there was no node'}")

        hardware = [(MATCH_ROOT, "trusted", make("vm-check/uhid0", "02:52:59:23:01:02", "usb", MATCH_ROOT)),
                    (MATCH_LE, "", make("02:00:00:00:00:01", "02:52:59:23:01:03", "bt", MATCH_LE))]

        def listed():
            return [d.get("name", "") for d in (devices() or [])]

        for name, origin, nodes in hardware:
            node = next((n for n, _ in nodes if n.startswith("/dev/input/event")), None)  # the driver makes the pad first
            if not node:
                continue
            state = match_state(node)
            expect(state["origin"] == origin and state["tags"] == ["uaccess"] and "user:ruya-input:rw-" in state["acl"],
                   f"{name!r} is hardware (origin {origin!r}, uaccess, ruya-input's entry)", f"{name!r}: {state}")
            word = name.split("\n")[0]
            expect(wait_for(lambda: any(word in n for n in listed()), 6), f"ruya-inputd reads {name!r}", f"ListDevices has no {name!r}: {listed()}")
            # RUY-463: the kernel's driver made this pad a power supply, and ruya-inputd reads it in its sandbox.
            row = next((d for d in (devices() or []) if word in d.get("name", "")), {})
            expect(0 <= row.get("battery", -1) <= 100, f"{name!r}: ListDevices has its battery ({row.get('battery')} %)",
                   f"{name!r}: no battery in {row}")
        # Both stand-ins were read, so the scanner has been by: ours must not be among them.
        expect(MATCH_OWN not in " ".join(listed()) and f"using {MATCH_OWN}" not in journal_since(since),
               "ruya-inputd did not read our pad", f"ruya-inputd reads our pad: {listed()}")
        watched = [n for n, _ in own if f"Watching system buttons on {n} " in journal_since(since, "systemd-logind")]
        expect(not watched, "logind watches no node of our pad for a power key", f"logind watches {watched}")
    finally:
        for pad in held:
            pad.close()
    left = wait_for(lambda: not [p for p in held if p.nodes()], 5)
    expect(left, "the nodes are gone with their maker", f"nodes left: {[p.nodes() for p in held]}")
    return fails


def cmd_motion(args):
    """RUY-2332: the physical pad's motion and touch on our DualSense (vm_input_motion.py, next to this script)."""
    import vm_input_motion
    return vm_input_motion.run(sys.modules[__name__], args)


def cmd_matched(args):
    """RUY-2305: the pads ruya-inputd makes like the player's own (vm_input_matched.py, next to this script)."""
    import vm_input_matched
    return vm_input_matched.run(sys.modules[__name__], args)


def cmd_cost(args):
    """RUY-2305: what a held game with Switch Pros costs ruya-inputd (vm_input_matched.py)."""
    import vm_input_matched
    return vm_input_matched.cost(sys.modules[__name__], args)


def cmd_seat(args):
    """RUY-2299: a game's program reads which player holds each pad (vm_input_seat.py, next to this script)."""
    import vm_input_seat
    return vm_input_seat.run(sys.modules[__name__], args)


def cmd_twoprofiles(args):
    """RUY-545: two pads, two global slots assigned over Input1: pad A's own device profile (South as
    East) and the Nintendo family's (South as LB) for pad B, a pad with Nintendo's vendor id. In `app`
    each virtual pad emits its own pad's profile; emptying the family's slot gives B South again and
    leaves A's. A slot that the profile's match does not name is refused."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    names = (NAME, NAME + " N")
    pads = [FakePad(phys="vm-check/pad0", name=names[0]), FakePad(0x057E, 0x2009, "vm-check/pad1", names[1])]
    pad_a, pad_b = pads
    bus = None
    games = []
    slots = []      # (owner, slot) this check assigned; the cleanup gives each back what it held before
    before = {}     # owner -> its slots before the check
    saved = []      # (owner, profile id)
    try:
        rows = wait_for(lambda: (lambda r: r if len(r) == 2 else None)(
            [d for d in (devices() or []) if d.get("name") in names]), 5)
        if not rows:
            bad("ListDevices does not list both pads")
            return fails
        a_id = next(d["id"] for d in rows if d["name"] == names[0])
        b_row = next(d for d in rows if d["name"] == names[1])
        if b_row.get("family") != "nintendo":
            bad(f"the pad with vendor 0x057e has family '{b_row.get('family')}'")
            return fails
        # RUY-643: a seat uses its own player's profiles. Pad A is seat 1 (args.profile), pad B joins
        # as args.other, so the family's profile is saved and assigned in args.other's book.
        for owner in (args.profile, args.other):
            before[owner] = assigned_slots(owner)
            if before[owner] is None:
                bad(f"ListProfiles of {owner} cannot be read: the slots could not be restored afterwards")
                return fails
        bus = Bus()

        def south_as(pid, code, match):
            return json.dumps({"schema_version": 1, "id": pid, "name": "VM check " + pid, "scope": {"type": "global"},
                               "match": match, "mappings": [{"from": "south", "to": {"type": "button", "code": code}}]})

        for owner, text, pid in ((args.profile, south_as("vm-check-own", "east", {"device": a_id}), "vm-check-own"),
                                 (args.other, south_as("vm-check-family", "l1", {"family": "nintendo"}), "vm-check-family")):
            status = bus.call(SVC, PATH, IFC, "SaveProfile", [owner, text])
            if status != "ok":
                bad(f"SaveProfile {owner} {pid}: {status}")
                return fails
            saved.append((owner, pid))
        status = bus.call(SVC, PATH, IFC, "AssignProfile", [args.profile, "global", "", "vm-check-own"])
        ok("AssignProfile of a device's profile to all controllers' slot: invalid") if status == "invalid" \
            else bad(f"AssignProfile to the wrong slot answered {status}")
        for owner, slot, pid in ((args.profile, f"device:{a_id}", "vm-check-own"),
                                 (args.other, "family:nintendo", "vm-check-family")):
            status = bus.call(SVC, PATH, IFC, "AssignProfile", [owner, "global", slot, pid])
            if status != "ok":
                bad(f"AssignProfile {owner} {slot} {pid}: {status}")
                return fails
            slots.append((owner, slot))
        ok(f"two slots assigned: device:{a_id}, family:nintendo")
        # Pad A signs the profile in, so it is ruya-input/pad1 (RUY-540); pad B joins as the other profile
        # (RUY-121: only a seated pad gets a virtual pad), so it is pad2.
        for route in (["locked", "", "", "", "", ""], None, ["shell", "", "", "", args.profile, ""], "join",
                      ["app", "vm-check-3", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"]):
            if route is None:
                pad_a.emit(EV_KEY, BTN_SOUTH, 1)
                pad_a.emit(EV_KEY, BTN_SOUTH, 0)
                time.sleep(0.3)
                continue
            if route == "join":
                joined = join_by_name(bus, names[1], args.other)
                if joined != ("ok", 2):
                    bad(f"JoinPlayer of pad B as {args.other}: {joined}")
                    return fails
                continue
            status = bus.call(SVC, PATH, IFC, "SetRoute", route)
            if status != "ok":
                bad(f"SetRoute {route[0]}: {status}")
                return fails
        v1 = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
        # pad2 is made only once pad1's ACL is set or its 2 s udev fallback ran (RUY-541),
        # seen by the service's 0.5 s tick: up to about 2.5 s after pad1, so wait 6 s.
        v2 = wait_for(lambda: node_by("phys", "ruya-input/pad2")[0], 6)
        if not v1 or not v2:
            bad(f"both virtual pads should exist (pad1 {v1}, pad2 {v2})")
            return fails
        wait_for(lambda: all(d.get("routed") for d in (devices() or []) if d.get("name") in names), 3)
        game_a, game_b = Game(args.user, v1), Game(args.user, v2)
        games += [game_a, game_b]
        if not (game_a.hello.startswith("OPEN ok") and game_b.hello.startswith("OPEN ok")):
            bad(f"{args.user} cannot open both pads: {game_a.hello} / {game_b.hello}")
            return fails

        def tap(pad, game, want, label):
            pad.emit(EV_KEY, BTN_SOUTH, 1)
            pad.emit(EV_KEY, BTN_SOUTH, 0)
            got = game.events_until(lambda ev: (EV_KEY, want, 0) in ev)
            if isinstance(got, list) and (EV_KEY, want, 1) in got and not any(
                    c in (BTN_SOUTH, BTN_EAST, BTN_TL) and c != want for _, c, _ in got):
                ok(label)
            else:
                bad(f"{label}: read {got}")

        tap(pad_a, game_a, BTN_EAST, "pad A's South reaches its virtual pad as East (its device's profile)")
        tap(pad_b, game_b, BTN_TL, "pad B's South reaches its virtual pad as LB (its family's profile)")
        status = bus.call(SVC, PATH, IFC, "AssignProfile", [args.other, "global", "family:nintendo", ""])
        ok("the family's slot emptied") if status == "ok" else bad(f"emptying the family's slot answered {status}")
        tap(pad_b, game_b, BTN_SOUTH, "pad B's South is South again")
        tap(pad_a, game_a, BTN_EAST, "pad A keeps its own profile")
    finally:
        for g in games:
            g.close()
        if bus:
            for owner, slot in slots:
                bus.call(SVC, PATH, IFC, "AssignProfile", [owner, "global", slot, (before.get(owner) or {}).get(slot, "")])
            for owner, pid in saved:
                bus.call(SVC, PATH, IFC, "DeleteProfile", [owner, pid])
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in pads:
            p.close()
    return fails


def cmd_players(args):
    """RUY-121: the players' seats. Pad A presses while nobody is signed in and the profile signs in: ListPlayers
    (busctl --json=short) has seat 1 = A. JoinPlayer(B, the second profile) answers "ok" 2. In the route `app`
    ruya-input/pad1 is A and pad2 is B (each pad's button reaches its own virtual pad, read as the profile user). A
    third pad, C, that never joined is no player and, with the seat gate on (RUY-122), has no virtual pad at all
    (no pad3, no pad5): its button reaches neither player's pad. LeavePlayer(2): pad2 is gone (ENODEV), pad1 stays,
    and B, unseated now, gets none either (no pad6)."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    names = [NAME, NAME + " 2", NAME + " 3"]
    pads = [FakePad(phys="vm-check/pad0", name=names[0]), FakePad(0x1234, 0x5679, "vm-check/pad1", names[1]),
            FakePad(0x1234, 0x567A, "vm-check/pad2", names[2])]
    pad_a, pad_b, pad_c = pads
    bus = None
    games = []
    try:
        rows = pad_rows(names)
        if len(rows) != 3:
            bad(f"ListDevices does not list the three pads: {rows}")
            return fails
        ids = {d["name"]: d["id"] for d in rows}
        a_id, b_id, c_id = ids[names[0]], ids[names[1]], ids[names[2]]
        bus = Bus()
        for route in (["locked", "", "", "", "", ""], None, ["shell", "", "", "", args.profile, ""]):
            if route is None:
                pad_a.emit(EV_KEY, BTN_SOUTH, 1)
                pad_a.emit(EV_KEY, BTN_SOUTH, 0)
                time.sleep(0.3)
                continue
            status = bus.call(SVC, PATH, IFC, "SetRoute", route)
            if status != "ok":
                bad(f"SetRoute {route[0]}: {status}")
                return fails
        seated = players()
        want = [(1, args.profile, a_id)]
        ok(f"ListPlayers: seat 1 is {args.profile} on pad A ({a_id})") if seats_of(seated) == want \
            else bad(f"ListPlayers after A signed {args.profile} in: {seated}, want {want}")
        status, slot = join_player(bus, b_id, args.other)
        ok(f"JoinPlayer(B, {args.other}) answers ok 2") if (status, slot) == ("ok", 2) \
            else bad(f"JoinPlayer(B, {args.other}) answered {status} {slot}")
        want = [(1, args.profile, a_id), (2, args.other, b_id)]
        seated = players()
        ok("ListPlayers: seat 2 is the second profile on pad B") if seats_of(seated) == want \
            else bad(f"ListPlayers after the join: {seated}, want {want}")
        slots = {d["id"]: (d.get("slot"), d.get("profile")) for d in (devices() or [])}
        ok("the device records name the seats (A 1, B 2, C 0)") \
            if (slots.get(a_id), slots.get(b_id), slots.get(c_id)) == ((1, args.profile), (2, args.other), (0, "")) \
            else bad(f"device records' slot and profile: {slots}")
        owners = {d["id"]: d.get("owner") for d in (devices() or [])}
        ok("the device records name the owners (A the first profile, B the second; RUY-124)") \
            if (owners.get(a_id), owners.get(b_id)) == (args.profile, args.other) \
            else bad(f"device records' owner: {owners}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-players", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        v1 = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3)
        # pad2 is made only once pad1's ACL is set or its 2 s udev fallback ran (RUY-541): wait 6 s.
        v2 = wait_for(lambda: node_by("phys", "ruya-input/pad2")[0], 6)
        if not v1 or not v2:
            bad(f"pad1 and pad2 should exist (pad1 {v1}, pad2 {v2})")
            return fails
        # The seat gate (RUY-122): the unseated C gets no virtual pad. Wait as long as a pad5 took before.
        v5 = wait_for(lambda: node_by("phys", "ruya-input/pad5")[0], 3)
        v3 = node_by("phys", "ruya-input/pad3")[0]
        ok("the unseated pad C has no seat's number (no ruya-input/pad3)") if not v3 \
            else bad(f"a pad3 exists, but only two players joined: {v3}")
        ok("seat gate on: the unseated pad C has no virtual pad (no ruya-input/pad5)") if not v5 \
            else bad(f"seat gate on, but the unseated pad C has a virtual pad: ruya-input/pad5 ({v5})")
        wait_for(lambda: all(d.get("routed") for d in (devices() or []) if d["id"] in (a_id, b_id)), 3)
        game1, game2 = Game(args.user, v1), Game(args.user, v2)
        games += [game1, game2]
        if not all(g.hello.startswith("OPEN ok") for g in (game1, game2)):
            bad(f"{args.user} cannot open pad1 and pad2: {game1.hello} / {game2.hello}")
            return fails
        for who, pad, mine, other in (("A", pad_a, game1, game2), ("B", pad_b, game2, game1)):
            pad.emit(EV_KEY, BTN_EAST, 1)
            pad.emit(EV_KEY, BTN_EAST, 0)
            got = mine.events_until(lambda ev: len(ev) >= 2)
            heard = other.events(200)
            n = 1 if who == "A" else 2
            ok(f"pad {who}'s button reaches pad{n} only") \
                if isinstance(got, list) and (EV_KEY, BTN_EAST, 1) in got and heard == [] \
                else bad(f"pad {who}: pad{n} read {got}, the other read {heard}")
        pad_c.emit(EV_KEY, BTN_EAST, 1)
        pad_c.emit(EV_KEY, BTN_EAST, 0)
        heard = (game1.events(200), game2.events(200))
        ok("pad C's button reaches no player's pad") if heard == ([], []) \
            else bad(f"pad C: pad1 and pad2 read {heard}")
        status = bus.call(SVC, PATH, IFC, "LeavePlayer", [2])
        ok("LeavePlayer(2) answers ok") if status == "ok" else bad(f"LeavePlayer(2) answered {status}")
        ok("pad2 is gone") if wait_for(lambda: not node_by("phys", "ruya-input/pad2")[0], 2) \
            else bad("pad2 survived LeavePlayer(2)")
        got = game2.events(200)
        ok("the game's descriptor of pad2 reads ENODEV") if got == "ERR ENODEV" else bad(f"pad2 read {got} after the leave")
        ok("pad1 stays, the same node") if node_by("phys", "ruya-input/pad1")[0] == v1 \
            else bad(f"pad1 is {node_by('phys', 'ruya-input/pad1')[0]}, before {v1}")
        later = [n for n in ("pad5", "pad6") if wait_for(lambda n=n: node_by("phys", "ruya-input/" + n)[0], 1)]
        ok("seat gate on: B, unseated now, and C have no virtual pad (no pad5, no pad6)") if not later \
            else bad(f"seat gate on, but unseated pads have virtual pads: {later}")
        seated = players()
        want = [(1, args.profile, a_id)]
        ok("ListPlayers: only seat 1 is left") if seats_of(seated) == want else bad(f"ListPlayers after the leave: {seated}")
        # RUY-124: the owners are kept in the state directory and survive a restart of the service. The route and
        # the seats do not (RUY-121); the pads come back with their stable ids.
        pid = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "ruya-inputd"],
                             capture_output=True, text=True).stdout.strip()
        subprocess.run(["systemctl", "restart", "ruya-inputd"], check=False)
        back = wait_for(lambda: {d["id"]: d.get("owner") for d in (devices() or []) if d["id"] in (a_id, b_id)}
                        if len([d for d in (devices() or []) if d["id"] in (a_id, b_id)]) == 2 else None, 8)
        ok(f"after restarting ruya-inputd (was pid {pid}) pad B still names {args.other} as its owner, A {args.profile}") \
            if back == {a_id: args.profile, b_id: args.other} \
            else bad(f"owners after the restart: {back}")
    finally:
        for g in games:
            try:
                g.close()
            except (OSError, ValueError, subprocess.TimeoutExpired):
                g.p.kill()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in pads:
            p.close()
    return fails


def cmd_restart(args):
    """kill -9 the service; prints the ms until a new RuyaOS Navigation device exists."""
    _, before = node_by("name", NAV)
    out = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", "ruya-inputd"],
                         capture_output=True, text=True).stdout.strip()
    pid = int(out or 0)
    if not pid:
        print("no-pid")
        return
    start = time.monotonic()
    os.kill(pid, 9)
    while time.monotonic() - start < 5:
        _, now = node_by("name", NAV)
        if now and now != before:
            print(f"{before} {now} {int((time.monotonic() - start) * 1000)}")
            return
        time.sleep(0.005)
    print(f"{before} none 5000")


def cmd_check(args):
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    def expect(cond, good, failed):
        ok(good) if cond else bad(failed)

    pad = FakePad()
    bus = None
    game = None
    try:
        phys_node, _ = wait_for(lambda: node_by("phys", PHYS)[0] and node_by("phys", PHYS), 3) or (None, None)
        expect(phys_node, f"the uinput 'physical' pad is {phys_node}", "the uinput pad has no event node")
        row = wait_for(lambda: next((d for d in (devices() or []) if d.get("name") == NAME), None), 5)
        if not row:
            bad("ListDevices does not list the pad (ruya-inputd did not take it)")
            return fails
        ok(f"ListDevices lists it: id {row['id']} instance {row['instance']} connection {row['connection']}")
        rid = row["id"]
        expect(rid.startswith("usb-1234-5678-") and len(rid.rsplit("-", 1)[1]) == 12,
               "stable id is <bus>-<vid>-<pid>-<12 hex>", f"stable id has the wrong form: {rid}")
        owner, named = acl_users(phys_node)
        expect("ruya-input" in named, f"the physical pad's ACL names ruya-input ({named})",
               f"no ruya-input entry on the physical pad: {named}")
        subprocess.run(["udevadm", "trigger", "--action=change", phys_node])
        subprocess.run(["udevadm", "settle"])
        _, named = acl_users(phys_node)
        expect("ruya-input" in named, f"... and after a udev change event ({named})",
               f"a change event dropped ruya-input from the physical pad: {named}")
        expect(not node_by("phys", "ruya-input/pad1")[0], "no virtual pad while the route is shell",
               "a virtual pad exists before any SetRoute app")

        bus = Bus()
        nav = Nav()
        expect(nav.fd is not None, "the RuyaOS Navigation keyboard exists", "no RuyaOS Navigation node")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "", "", "", args.profile, ""])
        expect(status == "invalid", "SetRoute app without an instance is invalid", f"SetRoute app without instance: {status}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-1", VM_CHECK_APP, VM_CHECK_ITEM, "shell", "xbox"])
        expect(status == "unknown-profile", "SetRoute for ruya-shell is unknown-profile", f"SetRoute for shell: {status}")
        t_route = time.monotonic()
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-1", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        expect(status == "ok", f"SetRoute app for {args.profile}: ok", f"SetRoute app: {status}")
        # RUY-121: only a seated pad gets a virtual pad; the probe's pad is player 1.
        joined = join_player(bus, rid, args.profile)
        expect(joined == ("ok", 1), "JoinPlayer: the pad is player 1", f"JoinPlayer answered {joined}")
        expect(route_prop() == "app", "the Route property reads app", f"Route reads {route_prop()}")
        vnode, vsys = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0] and node_by("phys", "ruya-input/pad1"), 3) or (None, None)
        if not vnode:
            bad("no virtual pad (phys ruya-input/pad1) within 3 s of SetRoute app")
            return fails
        ok(f"virtual pad ruya-input/pad1 is {vnode} ({vsys})")
        routed = wait_for(lambda: any(d.get("routed") for d in (devices() or [])), 3)
        ms = int((time.monotonic() - t_route) * 1000)
        expect(routed, f"ListDevices says routed after the ACL is set ({ms} ms after SetRoute app, busctl polling included)",
               "the pad never became routed")
        owner, named = acl_users(vnode)
        expect(owner == "ruya-input", "the virtual node is owned by ruya-input", f"virtual node owner: {owner}")
        expect(named == [args.user], f"its ACL names only {args.user}", f"its ACL names {named}")

        # No legacy joystick API (06 section 3): joydev would make world-readable js nodes.
        js = sorted(glob.glob("/dev/input/js*"))
        expect(not js, "no /dev/input/js* node with a physical and a virtual pad up", f"js nodes exist: {js}")
        for node in js:
            out = subprocess.run(["runuser", "-u", args.other, "--", sys.executable, os.path.abspath(__file__), "open", node],
                                 capture_output=True, text=True).stdout.strip()
            expect(out.startswith("open refused"), f"{args.other} cannot open {node}", f"{args.other} opens {node}: {out}")

        for who in (args.other, "ruya-shell"):
            out = subprocess.run(["runuser", "-u", who, "--", sys.executable, os.path.abspath(__file__), "open", vnode],
                                 capture_output=True, text=True).stdout.strip()
            expect(out.startswith("open refused"), f"{who} cannot open the virtual pad ({out})", f"{who}: {out}")

        game = Game(args.user, vnode)
        expect(game.hello.startswith("OPEN ok"), f"{args.user} opens the virtual pad", f"{args.user}: {game.hello}")
        if not game.hello.startswith("OPEN ok"):
            return fails
        info = json.loads(game.hello[8:])
        # Conformance (the public format, docs/developers/controller-input.md).
        expect(info["name"] == "Ruya Xbox 360 Pad", "conformance: name Ruya Xbox 360 Pad", f"name {info['name']}")
        expect(info["id"] == "0003:045e:028e:0114", "conformance: id 0003:045e:028e:0114", f"id {info['id']}")
        expect(info["keys"] == KEYS, "conformance: the 11 xpad keys (BTN_MODE declared)", f"keys {info['keys']}")
        want_abs = {str(ABS_X): [-32768, 32767, 16, 128], str(ABS_Y): [-32768, 32767, 16, 128], str(ABS_Z): [0, 255, 0, 0],
                    str(ABS_RX): [-32768, 32767, 16, 128], str(ABS_RY): [-32768, 32767, 16, 128], str(ABS_RZ): [0, 255, 0, 0],
                    str(ABS_HAT0X): [-1, 1, 0, 0], str(ABS_HAT0Y): [-1, 1, 0, 0]}
        expect(info["abs"] == want_abs, "conformance: sticks, triggers 0..255 and the hat", f"abs {info['abs']}")
        expect(FF_RUMBLE in info["ff"], "conformance: FF_RUMBLE", f"ff {info['ff']}")

        game.events(100)
        nav.keys(0.1)
        pad.emit(EV_KEY, BTN_SOUTH, 1)
        ev = game.events()
        keys = nav.keys(0.2)
        expect(isinstance(ev, list) and (EV_KEY, BTN_SOUTH, 1) in ev, "app route: South reaches the virtual pad", f"virtual pad read {ev}")
        expect(not any(c == KEY_ENTER for c, _ in keys), "app route: no Enter on the navigation keyboard", f"nav keys {keys}")
        pad.emit(EV_KEY, BTN_MODE, 1)
        pad.emit(EV_KEY, BTN_MODE, 0)
        ev = game.events()
        keys = nav.keys(0.2)
        expect((KEY_HOMEPAGE, 1) in keys, "app route: Guide reaches the shell as KEY_HOMEPAGE", f"nav keys {keys}")
        expect(isinstance(ev, list) and not any(c == BTN_MODE for _, c, _ in ev), "app route: Guide never reaches the virtual pad", f"virtual pad read {ev}")

        # Controller profiles (RUY-42, 06 section 7). South is still held: a global profile that
        # sends South as East takes effect at once, a new press follows it, and removing the
        # assignment gives South back (still held, as the overlay check below expects).
        swap = json.dumps({"schema_version": 1, "id": "vm-check-swap", "name": "VM check swap",
                           "scope": {"type": "global"},
                           "mappings": [{"from": "south", "to": {"type": "button", "code": "east"}}]})
        status = bus.call(SVC, PATH, IFC, "SaveProfile", [args.profile, swap])
        expect(status == "ok", "profiles: SaveProfile of a South-to-East profile: ok", f"profiles: SaveProfile answered {status}")
        game.events(100)
        status = bus.call(SVC, PATH, IFC, "AssignProfile", [args.profile, "global", "", "vm-check-swap"])
        expect(status == "ok", "profiles: AssignProfile global: ok", f"profiles: AssignProfile answered {status}")
        ev = game.events_until(lambda ev: (EV_KEY, BTN_SOUTH, 0) in ev and (EV_KEY, BTN_EAST, 1) in ev)
        expect(isinstance(ev, list) and (EV_KEY, BTN_SOUTH, 0) in ev and (EV_KEY, BTN_EAST, 1) in ev,
               "profiles: the held South turns into East on the virtual pad at once", f"profiles: virtual pad read {ev}")
        pad.emit(EV_KEY, BTN_SOUTH, 0)
        pad.emit(EV_KEY, BTN_SOUTH, 1)
        ev = game.events_until(lambda ev: (EV_KEY, BTN_EAST, 0) in ev and (EV_KEY, BTN_EAST, 1) in ev)
        expect(isinstance(ev, list) and (EV_KEY, BTN_EAST, 0) in ev and (EV_KEY, BTN_EAST, 1) in ev
               and not any(c == BTN_SOUTH for _, c, _ in ev),
               "profiles: a press of South reaches the game as East (the remap changes the pad's output)",
               f"profiles: virtual pad read {ev}")
        status = bus.call(SVC, PATH, IFC, "AssignProfile", [args.profile, "global", "", ""])
        ev = game.events_until(lambda ev: (EV_KEY, BTN_EAST, 0) in ev and (EV_KEY, BTN_SOUTH, 1) in ev)
        expect(status == "ok" and isinstance(ev, list) and (EV_KEY, BTN_EAST, 0) in ev and (EV_KEY, BTN_SOUTH, 1) in ev,
               "profiles: without the assignment the held button is South again", f"profiles: {status}, virtual pad read {ev}")
        status = bus.call(SVC, PATH, IFC, "DeleteProfile", [args.profile, "vm-check-swap"])
        expect(status == "ok", "profiles: DeleteProfile: ok", f"profiles: DeleteProfile answered {status}")

        # Controls for one game (RUY-2452, 06 section 7.1): the same run and the same pad, another game. The held
        # South goes up and stays silent until it is let go; a press is then what that game's controls say.
        rom = "rom:0123456789abcdef0123456789abcdef"
        own = json.dumps({"schema_version": 1, "id": "vm-check-game", "name": "VM check game",
                          "scope": {"type": "game", "game_id": rom},
                          "mappings": [{"from": "south", "to": {"type": "button", "code": "east"}}]})
        said = [bus.call(SVC, PATH, IFC, "SaveProfile", [args.profile, own]),
                bus.call(SVC, PATH, IFC, "AssignProfile", [args.profile, rom, "", "vm-check-game"])]
        expect(said == ["ok", "ok"] and game.events(200) == [], "game controls: another game's change nothing here",
               f"game controls: {said}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-1", VM_CHECK_APP, rom, args.profile, "xbox"])
        ev = game.events_until(lambda ev: (EV_KEY, BTN_SOUTH, 0) in ev)
        expect(status == "ok" and isinstance(ev, list) and [e for e in ev if e[0] == EV_KEY] == [(EV_KEY, BTN_SOUTH, 0)],
               "game controls: with the other game the held South goes up, once", f"game controls: {status}, virtual pad read {ev}")
        pad.emit(EV_KEY, BTN_SOUTH, 0)
        pad.emit(EV_KEY, BTN_SOUTH, 1)
        ev = game.events_until(lambda ev: (EV_KEY, BTN_EAST, 1) in ev)
        expect(isinstance(ev, list) and [e for e in ev if e[0] == EV_KEY] == [(EV_KEY, BTN_EAST, 1)],
               "game controls: the next press follows them, on the same open pad", f"game controls: virtual pad read {ev}")
        status = bus.call(SVC, PATH, IFC, "ForgetItemControls", [args.profile, rom])
        ev = game.events_until(lambda ev: (EV_KEY, BTN_SOUTH, 1) in ev)
        expect(status == "ok" and isinstance(ev, list) and (EV_KEY, BTN_EAST, 0) in ev and (EV_KEY, BTN_SOUTH, 1) in ev,
               "game controls: reset, the held button is South again", f"game controls: {status}, virtual pad read {ev}")

        answer = game.ask("rumble")
        got = wait_for(lambda: pad.played, 2)
        expect(answer.startswith("RUMBLE ") and "failed" not in answer, f"the app uploads rumble ({answer})", f"rumble upload: {answer}")
        expect(pad.rumble and pad.rumble[0][1:] == (40000, 20000), f"rumble reaches the physical pad ({pad.rumble})", f"physical pad uploads: {pad.rumble}")
        expect(got, f"the app's play reaches the physical pad ({pad.played})", "no EV_FF play on the physical pad")

        subprocess.run(["udevadm", "trigger", "--action=change", vnode])
        subprocess.run(["udevadm", "settle"])
        time.sleep(0.3)
        owner, named = acl_users(vnode)
        expect(named == [args.user], f"after a udev change event the ACL names only {args.user} again", f"after change: {named}")

        status = bus.call(SVC, PATH, IFC, "SetRoute", ["overlay", "vm-check-1", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        expect(status == "ok", "SetRoute overlay: ok", f"SetRoute overlay: {status}")
        ev = game.events()
        expect(isinstance(ev, list) and (EV_KEY, BTN_SOUTH, 0) in ev, "overlay: the held South is released (neutral)", f"virtual pad read {ev}")
        pad.emit(EV_KEY, BTN_SOUTH, 0)
        nav.keys(0.1)
        pad.emit(EV_KEY, BTN_EAST, 1)
        pad.emit(EV_KEY, BTN_EAST, 0)
        ev = game.events()
        keys = nav.keys(0.2)
        expect(ev == [], "overlay: nothing reaches the app", f"virtual pad read {ev}")
        expect((KEY_ESC, 1) in keys, "overlay: East navigates (Esc)", f"nav keys {keys}")

        status = bus.call(SVC, PATH, IFC, "SetRoute", ["locked", "", "", "", "", ""])
        expect(status == "ok", "SetRoute locked: ok", f"SetRoute locked: {status}")
        ev = game.events()
        expect(ev == "ERR ENODEV", "lock: the app's open descriptor reads ENODEV", f"after lock the app read {ev}")
        expect(wait_for(lambda: not node_by("phys", "ruya-input/pad1")[0], 2), "lock: the virtual pad is gone", "the virtual pad survived the lock")
        game.close()
        game = None

        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-2", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        # The lock emptied the seats (RUY-121): the pad joins again.
        joined = join_player(bus, rid, args.profile)
        expect(status == "ok" and joined == ("ok", 1) and wait_for(lambda: node_by("phys", "ruya-input/pad1")[0], 3),
               "a new app route makes a new virtual pad", f"second SetRoute app: {status}, JoinPlayer {joined}")
        bus.close()
        bus = None
        expect(wait_for(lambda: route_prop() == "locked", 3), "the route caller left the bus: Route is locked", f"Route reads {route_prop()}")
        expect(wait_for(lambda: not node_by("phys", "ruya-input/pad1")[0], 2), "... and the virtual pad is destroyed", "the virtual pad survived its caller")
    finally:
        if game:
            game.p.kill()
        if bus:
            bus.close()
        pad.close()
    return fails


def udev_removes(text, sysname):
    """The `remove` lines of `udevadm monitor` output (KERNEL or UDEV) for the input device `sysname` (input23) or
    an event node under it; a longer name (input230) does not count."""
    out = []
    for line in text.splitlines():
        parts = line.split()
        # "KERNEL[12.3] remove /devices/..." and "UDEV  [12.3] remove /devices/...".
        if "remove" not in parts[:3]:
            continue
        i = parts.index("remove")
        if i + 1 >= len(parts):
            continue
        path = parts[i + 1].rstrip("/") + "/"
        if "/" + sysname + "/" in path:
            out.append(line.strip())
    return out


def player_row(rows, slot):
    """The ListPlayers row of seat `slot`, or None."""
    return next((r for r in (rows or []) if r.get("slot") == slot), None)


def cmd_seathold(args):
    """RUY-627: a seat is held while its pad is gone, under RUYA_SEAT_HOLD_SECS=5 (vm-input-check.sh seathold sets
    it). Pad A signs the profile in (seat 1), pad B joins as the second profile (seat 2), and in the route `app`
    B has ruya-input/pad2. B's uinput device is destroyed: ListPlayers has seat 2 held, with B's id, and pad2 stays.
    B is made again with the same phys (its stable id, as a Bluetooth pad's address would be) within the hold:
    seat 2 is B's again (held false), pad2 has the same sysname, and `udevadm monitor` saw no `remove` of it (the
    game would have seen its pad go). B is destroyed again and the hold runs out (6 s): seat 2 is gone, pad2 stays (the
    same sysname, RUY-681); B made again then stays unseated. A is destroyed and its hold runs out: seat 1 keeps the
    profile with no pad; A made again with the same phys is seat 1's again with no JoinPlayer, on the same pad1 with
    no `remove` of it (ADR-017 point 9, RUY-1547). pad2 stays until the route leaves the game, and is gone then."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    names = [NAME, NAME + " B"]
    b_phys = "vm-check/hold-b"
    pad_a = FakePad(phys="vm-check/pad0", name=names[0])
    pad_b = FakePad(0x1234, 0x5679, b_phys, names[1])
    bus = None
    monitor = None
    try:
        rows = pad_rows(names)
        if len(rows) != 2:
            bad(f"ListDevices does not list the two pads: {rows}")
            return fails
        ids = {d["name"]: d["id"] for d in rows}
        a_id, b_id = ids[names[0]], ids[names[1]]
        bus = Bus()
        for route in (["locked", "", "", "", "", ""], None, ["shell", "", "", "", args.profile, ""]):
            if route is None:
                pad_a.emit(EV_KEY, BTN_SOUTH, 1)
                pad_a.emit(EV_KEY, BTN_SOUTH, 0)
                time.sleep(0.3)
                continue
            status = bus.call(SVC, PATH, IFC, "SetRoute", route)
            if status != "ok":
                bad(f"SetRoute {route[0]}: {status}")
                return fails
        status, slot = join_player(bus, b_id, args.other)
        if (status, slot) != ("ok", 2):
            bad(f"JoinPlayer(B, {args.other}) answered {status} {slot}")
            return fails
        ok(f"B ({b_id}) is seat 2")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-seathold", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        wait_for(lambda: node_by("phys", "ruya-input/pad2")[0], 6)
        node2, sys2 = node_by("phys", "ruya-input/pad2")
        if not node2:
            bad("B has no ruya-input/pad2 in the route app")
            return fails
        ok(f"B is ruya-input/pad2 ({sys2}, {node2})")
        monitor = subprocess.Popen(["udevadm", "monitor", "--kernel", "--udev", "--subsystem-match=input"],
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        time.sleep(0.5)
        pad_b.close()
        row = wait_for(lambda: (r := player_row(players(), 2)) and r.get("held") and r, 3)
        if row and row.get("device_id") == b_id and 1 <= row.get("held_secs", 0) <= 5:
            ok(f"B gone: seat 2 is held with B's id, {row.get('held_secs')} s left")
        else:
            bad(f"B gone: seat 2 should be held with {b_id} and 1-5 s left: {players()}")
        ok("pad2 stays while B is gone") if node_by("phys", "ruya-input/pad2")[1] == sys2 \
            else bad(f"pad2 is {node_by('phys', 'ruya-input/pad2')} while B is gone, before {sys2}")
        time.sleep(1)
        pad_b = FakePad(0x1234, 0x5679, b_phys, names[1])
        row = wait_for(lambda: (r := player_row(players(), 2)) and not r.get("held") and r, 4)
        if row and row.get("device_id") == b_id and row.get("held_secs") == 0:
            ok("B back within the hold: seat 2 is B's again, held false")
        else:
            bad(f"B back: seat 2 should be B's, not held: {players()}")
        time.sleep(0.5)
        ok(f"pad2 is the same device ({sys2})") if node_by("phys", "ruya-input/pad2")[1] == sys2 \
            else bad(f"pad2 is {node_by('phys', 'ruya-input/pad2')} after B came back, before {sys2}")
        monitor.terminate()
        seen = monitor.communicate(timeout=5)[0]
        monitor = None
        removes = udev_removes(seen, sys2)
        ok(f"udevadm monitor saw no remove of pad2 ({sys2})") if not removes \
            else bad(f"pad2 was removed and made again: {removes}")
        pad_b.close()
        freed = wait_for(lambda: player_row(players(), 2) is None, 8)
        ok("B gone again for 6 s: seat 2 is free, pad2 stays quiet (RUY-681)") \
            if freed and node_by("phys", "ruya-input/pad2")[1] == sys2 \
            else bad(f"after the hold: ListPlayers {players()}, pad2 {node_by('phys', 'ruya-input/pad2')} (was {sys2})")
        seat1 = player_row(players(), 1)
        ok("seat 1 stays A's") if seat1 and seat1.get("device_id") == a_id and not seat1.get("held") \
            else bad(f"seat 1: {seat1}")
        # Seats 2-4 are not remembered: B back after its hold is unseated (ADR-017 point 9, RUY-1547).
        pad_b = FakePad(0x1234, 0x5679, b_phys, names[1])
        time.sleep(1)
        ok("B back after its hold: seat 2 stays free") if player_row(players(), 2) is None \
            else bad(f"B back after its hold took a seat: {players()}")
        pad_b.close()
        # Seat 1 remembers its pad (RUY-1547): A gone past its hold, then back, is player 1 again on the same pad1.
        node1, sys1 = node_by("phys", "ruya-input/pad1")
        if not node1:
            bad("A has no ruya-input/pad1 in the route app")
            return fails
        monitor = subprocess.Popen(["udevadm", "monitor", "--kernel", "--udev", "--subsystem-match=input"],
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        time.sleep(0.5)
        pad_a.close()
        padless = wait_for(lambda: (r := player_row(players(), 1)) and r.get("device_id") == "" and not r.get("held")
                           and r, 8)
        ok("A gone for 6 s: seat 1 keeps its profile with no pad") if padless \
            else bad(f"A gone: seat 1 should have no pad, not held: {players()}")
        pad_a = FakePad(phys="vm-check/pad0", name=names[0])
        row = wait_for(lambda: (r := player_row(players(), 1)) and r.get("device_id") == a_id and r, 4)
        ok("A back after the hold: seat 1 is A's again, with no JoinPlayer") if row and not row.get("held") \
            else bad(f"A back after the hold: seat 1 should be A's: {players()}")
        time.sleep(0.5)
        ok(f"pad1 is the same device ({sys1})") if node_by("phys", "ruya-input/pad1")[1] == sys1 \
            else bad(f"pad1 is {node_by('phys', 'ruya-input/pad1')} after A came back, before {sys1}")
        monitor.terminate()
        seen = monitor.communicate(timeout=5)[0]
        monitor = None
        removes = udev_removes(seen, sys1)
        ok(f"udevadm monitor saw no remove of pad1 ({sys1})") if not removes \
            else bad(f"pad1 was removed and made again: {removes}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        ok("the game's route ends: pad2 is gone") \
            if status == "ok" and wait_for(lambda: not node_by("phys", "ruya-input/pad2")[0], 3) \
            else bad(f"after SetRoute shell ({status}): pad2 {node_by('phys', 'ruya-input/pad2')}")
    finally:
        if monitor:
            monitor.kill()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in (pad_a, pad_b):
            try:
                p.close()
            except OSError:
                pass
    return fails


def cmd_coop(args):
    """RUY-681: split-screen co-op under one game, under RUYA_SEAT_HOLD_SECS=5 (vm-input-check.sh coop sets it). Pad A
    signs the profile in (seat 1), pad B joins as the second profile (seat 2); in the route `app` both virtual pads
    exist. A test client (Game, as the profile user) opens pad2 and hears B's press, not A's. B's device is destroyed
    for 7 s, past the hold: seat 2 ends, pad2 stays (the same sysname) and the client's descriptor still reads. B
    made again and joined as player 2 is pad2 again, and the open descriptor hears it. The game ends (route `shell`):
    pad2 is gone and the descriptor reads ENODEV."""
    fails = 0

    def ok(msg):
        print(f"PASS: {msg}", flush=True)

    def bad(msg):
        nonlocal fails
        fails += 1
        print(f"FAIL: {msg}", flush=True)

    names = [NAME, NAME + " B"]
    b_phys = "vm-check/coop-b"
    pad_a = FakePad(phys="vm-check/pad0", name=names[0])
    pad_b = FakePad(0x1234, 0x5679, b_phys, names[1])
    bus = None
    game = None
    try:
        rows = pad_rows(names)
        if len(rows) != 2:
            bad(f"ListDevices does not list the two pads: {rows}")
            return fails
        b_id = {d["name"]: d["id"] for d in rows}[names[1]]
        bus = Bus()
        for route in (["locked", "", "", "", "", ""], None, ["shell", "", "", "", args.profile, ""]):
            if route is None:
                pad_a.emit(EV_KEY, BTN_SOUTH, 1)
                pad_a.emit(EV_KEY, BTN_SOUTH, 0)
                time.sleep(0.3)
                continue
            status = bus.call(SVC, PATH, IFC, "SetRoute", route)
            if status != "ok":
                bad(f"SetRoute {route[0]}: {status}")
                return fails
        status, slot = join_player(bus, b_id, args.other)
        if (status, slot) != ("ok", 2):
            bad(f"JoinPlayer(B, {args.other}) answered {status} {slot}")
            return fails
        ok(f"B ({b_id}) is seat 2 ({args.other})")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["app", "vm-check-coop", VM_CHECK_APP, VM_CHECK_ITEM, args.profile, "xbox"])
        if status != "ok":
            bad(f"SetRoute app: {status}")
            return fails
        both = wait_for(lambda: node_by("phys", "ruya-input/pad1")[0] and node_by("phys", "ruya-input/pad2")[0], 6)
        node2, sys2 = node_by("phys", "ruya-input/pad2")
        if not both or not node2:
            bad(f"pad1 {node_by('phys', 'ruya-input/pad1')} and pad2 {node_by('phys', 'ruya-input/pad2')} should exist")
            return fails
        ok(f"in the route app pad1 and pad2 exist (pad2 {sys2}, {node2})")
        wait_for(lambda: all(d.get("routed") for d in (devices() or []) if d.get("name") in names), 3)
        game = Game(args.user, node2)
        if not game.hello.startswith("OPEN ok"):
            bad(f"{args.user} cannot open pad2: {game.hello}")
            return fails
        pad_b.emit(EV_KEY, BTN_SOUTH, 1)
        pad_b.emit(EV_KEY, BTN_SOUTH, 0)
        got = game.events_until(lambda ev: (EV_KEY, BTN_SOUTH, 0) in ev)
        ok("B's press reaches pad2") if isinstance(got, list) and (EV_KEY, BTN_SOUTH, 1) in got \
            else bad(f"pad2 did not get B's press: {got}")
        pad_a.emit(EV_KEY, BTN_EAST, 1)
        pad_a.emit(EV_KEY, BTN_EAST, 0)
        got = game.events(300)
        ok("A's press does not reach pad2") if got == [] else bad(f"pad2 heard A: {got}")
        pad_b.close()
        time.sleep(7)
        ok("B gone for 7 s: seat 2 has ended") if player_row(players(), 2) is None \
            else bad(f"seat 2 should have ended after the 5 s hold: {players()}")
        ok(f"pad2 is still there, the same device ({sys2})") if node_by("phys", "ruya-input/pad2")[1] == sys2 \
            else bad(f"pad2 is {node_by('phys', 'ruya-input/pad2')} after the hold, before {sys2}")
        got = game.events(200)
        ok("the game's descriptor on pad2 still reads (no ENODEV)") if isinstance(got, list) \
            else bad(f"the game's descriptor on pad2: {got}")
        pad_b = FakePad(0x1234, 0x5679, b_phys, names[1])
        joined = join_by_name(bus, names[1], args.other)
        if joined == ("ok", 2):
            ok("B back joins as player 2 again")
        else:
            bad(f"JoinPlayer of B back as {args.other}: {joined}")
        time.sleep(0.5)
        ok(f"pad2 is the same device again ({sys2})") if node_by("phys", "ruya-input/pad2")[1] == sys2 \
            else bad(f"pad2 is {node_by('phys', 'ruya-input/pad2')} after B came back, before {sys2}")
        pad_b.emit(EV_KEY, BTN_SOUTH, 1)
        pad_b.emit(EV_KEY, BTN_SOUTH, 0)
        got = game.events_until(lambda ev: (EV_KEY, BTN_SOUTH, 0) in ev)
        ok("B's press reaches the game's open pad2 again") if isinstance(got, list) and (EV_KEY, BTN_SOUTH, 1) in got \
            else bad(f"the open pad2 did not get B's press after the rejoin: {got}")
        status = bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
        gone = wait_for(lambda: not node_by("phys", "ruya-input/pad2")[0], 3)
        got = game.events(200)
        ok("the game ends: pad2 is gone and its descriptor reads ENODEV") if status == "ok" and gone and got == "ERR ENODEV" \
            else bad(f"after the game: SetRoute {status}, pad2 {node_by('phys', 'ruya-input/pad2')}, read {got}")
    finally:
        if game:
            game.close()
        if bus:
            bus.call(SVC, PATH, IFC, "SetRoute", ["shell", "", "", "", args.profile, ""])
            bus.close()
        for p in (pad_a, pad_b):
            try:
                p.close()
            except OSError:
                pass
    return fails


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check")
    c.add_argument("--user", required=True)
    c.add_argument("--profile", required=True)
    c.add_argument("--other", required=True)
    g = sub.add_parser("game")
    g.add_argument("node")
    o = sub.add_parser("open")
    o.add_argument("node")
    o.add_argument("--write", action="store_true", help="open read-write (uinput)")
    o.add_argument("--only-write", action="store_true", help="open for writing only")
    md = sub.add_parser("mkdev")
    md.add_argument("kind", choices=["keyboard", "buttons", "radio", "pad"])
    md.add_argument("--seconds", type=float, default=60)
    md.add_argument("--send", action="store_true", help="press every key once (keyboard)")
    md.add_argument("--settle", type=float, default=1.5)
    md.add_argument("--trusted", action="store_true", help="root vouches for the device (root)")
    ui = sub.add_parser("uinput")
    ui.add_argument("--user", required=True)
    ui.add_argument("--profile", required=True)
    ui.add_argument("--other", required=True, help="the other profile's user (ruya-p2)")
    mo = sub.add_parser("motion")
    mo.add_argument("--profile", required=True)
    md2 = sub.add_parser("matched")
    md2.add_argument("--user", required=True)
    md2.add_argument("--other", required=True, help="the other profile's user (ruya-p2)")
    md2.add_argument("--profile", required=True)
    cs = sub.add_parser("cost")
    cs.add_argument("--profile", required=True)
    cs.add_argument("--others", required=True, help="the profiles that are players 2 to 4, comma separated")
    se = sub.add_parser("seat")
    se.add_argument("--profile", required=True)
    se.add_argument("--other", required=True, help="the profile that is player 2")
    ma = sub.add_parser("match")
    ma.add_argument("--user", required=True)
    ma.add_argument("--other", required=True, help="the other profile's user (ruya-p2)")
    sub.add_parser("restart")
    p = sub.add_parser("pad")
    p.add_argument("seconds", type=float)
    p.add_argument("--join", default="", help="seat the pad as this profile's player 1 first (RUY-121)")
    p.add_argument("--commands", default="", help="a file whose new lines 'tap south|east' tap that button, 'join PROFILE' seats the pad, 'quit' ends it (RUY-1785, RUY-1936)")
    ta = sub.add_parser("table")
    ta.add_argument("seconds", type=float)
    ta.add_argument("--commands", required=True, help="a file of 'plug N', 'unplug N', 'join N PROFILE' and 'quit' lines (RUY-2362)")
    cf = sub.add_parser("confirm")
    cf.add_argument("--profile", required=True)
    hd = sub.add_parser("hold")
    hd.add_argument("--profile", required=True)
    sub.add_parser("scan")
    uq = sub.add_parser("uniq")
    uq.add_argument("nodes", nargs="+")
    sp = sub.add_parser("startpad")
    sp.add_argument("--user", required=True)
    sp.add_argument("--profile", required=True)
    tp = sub.add_parser("twopads")
    tp.add_argument("--user", required=True)
    tp.add_argument("--profile", required=True)
    tp.add_argument("--other", required=True, help="the profile the second pad joins as (RUY-121)")
    gd = sub.add_parser("guide")
    gd.add_argument("--user", required=True)
    gd.add_argument("--profile", required=True)
    gd.add_argument("--other", required=True, help="the profile the second pad joins as (RUY-121)")
    tw = sub.add_parser("twoprofiles")
    tw.add_argument("--user", required=True)
    tw.add_argument("--profile", required=True)
    tw.add_argument("--other", required=True, help="the profile pad B joins as (RUY-121)")
    py = sub.add_parser("players")
    py.add_argument("--user", required=True)
    py.add_argument("--profile", required=True)
    py.add_argument("--other", required=True, help="the profile that joins as player 2")
    sh = sub.add_parser("seathold")
    sh.add_argument("--user", required=True)
    sh.add_argument("--profile", required=True)
    sh.add_argument("--other", required=True, help="the profile that joins as player 2")
    co = sub.add_parser("coop")
    co.add_argument("--user", required=True)
    co.add_argument("--profile", required=True)
    co.add_argument("--other", required=True, help="the profile that joins as player 2")
    ua = sub.add_parser("useractive")
    ua.add_argument("--profile", required=True)
    ls = sub.add_parser("listen")
    ls.add_argument("--seconds", type=float, default=10)
    sg = sub.add_parser("signals")
    sg.add_argument("--user", required=True)
    sg.add_argument("--profile", required=True)
    pl = sub.add_parser("playing")
    pl.add_argument("--profile", required=True)
    pl.add_argument("--seconds", type=float, default=30)
    pl.add_argument("--every", type=float, default=2)
    nd = sub.add_parser("nodes")
    nd.add_argument("--user", required=True)
    nd.add_argument("--profile", required=True)
    n = sub.add_parser("navpad")
    n.add_argument("--settle", type=float, default=2.5)
    n.add_argument("--lefts", type=int, default=0)
    n.add_argument("--rights", type=int, default=0)
    n.add_argument("--start", type=int, default=0, help="tap BTN_START this many times instead of BTN_SOUTH")
    n.add_argument("--join", default="", help="seat the pad as this profile's player 1 first (RUY-38)")
    ow = sub.add_parser("owner")
    ow.add_argument("--profile", required=True)
    args = ap.parse_args()
    if args.cmd == "check":
        sys.exit(1 if cmd_check(args) else 0)
    if args.cmd == "confirm":
        sys.exit(1 if cmd_confirm(args) else 0)
    if args.cmd == "useractive":
        sys.exit(1 if cmd_useractive(args) else 0)
    if args.cmd == "signals":
        sys.exit(1 if cmd_signals(args) else 0)
    if args.cmd == "twopads":
        sys.exit(1 if cmd_twopads(args) else 0)
    if args.cmd == "startpad":
        sys.exit(1 if cmd_startpad(args) else 0)
    if args.cmd == "guide":
        sys.exit(1 if cmd_guide(args) else 0)
    if args.cmd == "twoprofiles":
        sys.exit(1 if cmd_twoprofiles(args) else 0)
    if args.cmd == "players":
        sys.exit(1 if cmd_players(args) else 0)
    if args.cmd == "seathold":
        sys.exit(1 if cmd_seathold(args) else 0)
    if args.cmd == "coop":
        sys.exit(1 if cmd_coop(args) else 0)
    if args.cmd == "nodes":
        sys.exit(1 if cmd_nodes(args) else 0)
    if args.cmd == "uinput":
        sys.exit(1 if cmd_uinput(args) else 0)
    if args.cmd == "motion":
        sys.exit(1 if cmd_motion(args) else 0)
    if args.cmd == "matched":
        sys.exit(1 if cmd_matched(args) else 0)
    if args.cmd == "cost":
        sys.exit(1 if cmd_cost(args) else 0)
    if args.cmd == "seat":
        sys.exit(1 if cmd_seat(args) else 0)
    if args.cmd == "match":
        sys.exit(1 if cmd_match(args) else 0)
    if args.cmd == "hold":
        sys.exit(1 if cmd_hold(args) else 0)
    if args.cmd == "owner":
        sys.exit(1 if cmd_owner(args) else 0)
    {"listen": cmd_listen, "scan": cmd_scan, "uniq": cmd_uniq, "game": cmd_game, "open": cmd_open, "mkdev": cmd_mkdev, "restart": cmd_restart, "pad": cmd_pad, "table": cmd_table, "navpad": cmd_navpad, "playing": cmd_playing}[args.cmd](args)


if __name__ == "__main__":
    main()
