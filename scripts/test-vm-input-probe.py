#!/usr/bin/env python3
"""Host test of scripts/vm-input-probe.py's signal listener (RUY-594) and of its players helpers (RUY-121:
JoinPlayer's (su) reply, a u argument, ListPlayers' busctl JSON) and its seathold helpers (RUY-627: a seat's
row, the removes in udevadm monitor's output) and its `match` step and `uinput`'s power and radio keys with each FAIL provoked (RUY-2301, RUY-2313, RUY-2328): Bus reads a signal's member from the
header, and `listen` prints "heard <member>" for Input1's signals and "bus <member>" for the bus's own, and
nothing for a method reply. The VM check (vm-input-check.sh signals) relies on that split. Run by
scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..." lines like that script; exit 1 on a failure."""
import contextlib
import importlib.util
import io
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import types

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
# The probe imports Linux-only modules at the top; the parts tested here do not use them.
for name in ("fcntl", "grp", "pwd"):
    if name not in sys.modules:
        try:
            __import__(name)
        except ImportError:
            sys.modules[name] = types.ModuleType(name)
spec = importlib.util.spec_from_file_location("vm_input_probe", os.path.join(here, "vm-input-probe.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

fails = 0


def check(name, cond, detail=""):
    global fails
    if cond:
        print("    ok   " + name)
    else:
        fails += 1
        print("    FAIL %s %s" % (name, detail))


def pad(b, n):
    while len(b) % n:
        b.append(0)


def message(kind, member=None, reply_to=None):
    """A little-endian D-Bus message with the header fields the bus puts on a signal (path, interface, member,
    sender) or on a method return (reply serial), and no body."""
    fields = bytearray()

    def string_field(code, sig, value):
        pad(fields, 8)
        fields.append(code)
        fields.extend(bytes([1]) + sig.encode() + b"\0")
        pad(fields, 4)          # strings align to 4 inside the array, which itself starts at offset 16 (a multiple of 8)
        e = value.encode()
        fields.extend(struct.pack("<I", len(e)) + e + b"\0")

    if kind == 4:
        string_field(1, "o", "/org/ruyaos/Input1")
        string_field(2, "s", "org.ruyaos.Input1")
        string_field(3, "s", member)
        string_field(7, "s", ":1.7")
    else:
        pad(fields, 8)
        fields.append(5)
        fields.extend(bytes([1]) + b"u\0")
        pad(fields, 4)
        fields.extend(struct.pack("<I", reply_to))
    head = b"l" + bytes([kind, 0, 1]) + struct.pack("<II", 0, 1) + struct.pack("<I", len(fields))
    out = bytearray(head) + fields
    pad(out, 8)
    return bytes(out)


bus_peers = []


def fake_bus(messages):
    """A probe.Bus that skips the connection and AUTH and reads `messages` from a socket pair."""
    a, b = socket.socketpair()
    for m in messages:
        b.sendall(m)
    bus_peers.append(b)   # stays open: the listener ends on its timeout, as on the real bus
    bus = probe.Bus.__new__(probe.Bus)
    bus.sock, bus.buf, bus.serial, bus.name, bus.member = a, b"", 0, ":1.9", None
    bus.matches = []
    bus.call = lambda dest, path, iface, member, args: bus.matches.append(args[0]) or ""
    return bus


bus = fake_bus([message(4, "TestInput"), message(2, reply_to=5), message(4, "NameOwnerChanged")])
kind, _reply, _body = bus._message()
check("a signal is kind 4", kind == 4)
check("its member is read from the header", bus.member == "TestInput", bus.member)
kind, reply_to, _body = bus._message()
check("a method return has no member", kind != 4 and bus.member is None, (kind, bus.member))
check("and still names the call it answers", reply_to == 5, reply_to)
kind, _reply, _body = bus._message()
check("the next signal's member replaces the old one", kind == 4 and bus.member == "NameOwnerChanged", bus.member)

# --- RUY-121: JoinPlayer's (su) reply, a u argument (LeavePlayer) and ListPlayers' busctl JSON -----------------

def reply_su(reply_to, status, slot):
    """A method return with the body (su), as JoinPlayer answers."""
    body = bytearray()
    e = status.encode()
    body.extend(struct.pack("<I", len(e)) + e + b"\0")
    pad(body, 4)
    body.extend(struct.pack("<I", slot))
    fields = bytearray()
    pad(fields, 8)
    fields.append(5)
    fields.extend(bytes([1]) + b"u\0")
    pad(fields, 4)
    fields.extend(struct.pack("<I", reply_to))
    pad(fields, 8)
    fields.append(8)
    fields.extend(bytes([1]) + b"g\0")
    fields.extend(bytes([2]) + b"su\0")
    head = b"l" + bytes([2, 0, 1]) + struct.pack("<II", len(body), 1) + struct.pack("<I", len(fields))
    out = bytearray(head) + fields
    pad(out, 8)
    return bytes(out) + bytes(body)


def real_bus(messages):
    """A probe.Bus with its own call(), past AUTH and Hello, reading `messages`; the peer socket is returned too."""
    a, b = socket.socketpair()
    for m in messages:
        b.sendall(m)
    bus = probe.Bus.__new__(probe.Bus)
    bus.sock, bus.buf, bus.serial, bus.name, bus.member = a, b"", 0, ":1.9", None
    return bus, b


check("status_and_slot reads (su)", probe.Bus.status_and_slot(reply_su(1, "ok", 2)[-12:]) == ("ok", 2),
      probe.Bus.status_and_slot(reply_su(1, "ok", 2)[-12:]))
check("status_and_slot of a short body is empty", probe.Bus.status_and_slot(b"") == ("", 0))
bus, peer = real_bus([reply_su(1, "ok", 2), reply_su(2, "full", 0)])
got = probe.join_player(bus, "usb-1234-5679-0123456789ab", "p2")
check("join_player gives JoinPlayer's status and slot", got == ("ok", 2), got)
got = probe.join_player(bus, "usb-1234-567a-0123456789ab", "p3")
check("... and a refusal with slot 0", got == ("full", 0), got)
sent = peer.recv(65536)
check("JoinPlayer is sent with the signature ss", b"\x08\x01g\x00\x02ss\x00" in sent, sent[:120])
bus, peer = real_bus([reply_su(1, "ok", 0)])
bus.call("org.ruyaos.Input1", "/org/ruyaos/Input1", "org.ruyaos.Input1", "LeavePlayer", [2])
sent = peer.recv(65536)
check("an int argument is sent as u (LeavePlayer)", b"\x08\x01g\x00\x01u\x00" in sent and sent.endswith(struct.pack("<I", 2)),
      sent[-24:])
listed = ('{"type":"aa{sv}","data":[[{"slot":{"type":"u","data":2},"profile":{"type":"s","data":"p7"},'
          '"device_id":{"type":"s","data":"usb-1234-5679-0123456789ab"},"held":{"type":"b","data":false},'
          '"held_secs":{"type":"u","data":0}},{"slot":{"type":"u","data":1},"profile":{"type":"s","data":"p1"},'
          '"device_id":{"type":"s","data":"usb-1234-5678-0123456789ab"},"held":{"type":"b","data":false},'
          '"held_secs":{"type":"u","data":0}}]]}')
rows = probe.rows_of(listed)
check("rows_of reads ListPlayers' busctl JSON", rows is not None and rows[0]["profile"] == "p7" and rows[0]["held"] is False, rows)
check("seats_of sorts the players by slot",
      probe.seats_of(rows) == [(1, "p1", "usb-1234-5678-0123456789ab"), (2, "p7", "usb-1234-5679-0123456789ab")],
      probe.seats_of(rows))
check("rows_of of something else is None", probe.rows_of("Call failed: no such method") is None
      and probe.rows_of('{"data": []}') is None)
# RUY-627 (seathold): the seat 2 row, and the udevadm monitor removes of pad2's input device.
check("player_row finds a seat and None for an empty one",
      probe.player_row(rows, 2)["profile"] == "p7" and probe.player_row(rows, 3) is None
      and probe.player_row(None, 1) is None)
monitor = """monitor will print the received events for:
KERNEL - the kernel uevent

KERNEL[812.120] add      /devices/virtual/input/input230 (input)
KERNEL[812.130] remove   /devices/virtual/input/input23/event17 (input)
UDEV  [812.140] remove   /devices/virtual/input/input23 (input)
KERNEL[812.150] remove   /devices/virtual/input/input230/event18 (input)
KERNEL[812.160] change   /devices/virtual/input/input23/event17 (input)
"""
removes = probe.udev_removes(monitor, "input23")
check("udev_removes finds KERNEL and UDEV removes of the device and its node",
      len(removes) == 2 and removes[0].startswith("KERNEL[812.130]") and removes[1].startswith("UDEV"), removes)
check("udev_removes ignores another device with a longer name and other actions",
      probe.udev_removes(monitor, "input2") == [] and probe.udev_removes("", "input23") == [],
      probe.udev_removes(monitor, "input2"))

# RUY-38 (owner, guide): the ForeignInput bodies read from `busctl monitor` text.
monitored = """Monitoring bus message stream.
‣ Type=signal  Endian=l  Flags=1  Version=1 Cookie=41  Timestamp="Sun 2026-11-15 10:00:00.000000 UTC"
  Sender=:1.3  Path=/org/ruyaos/Input1  Interface=org.ruyaos.Input1  Member=ForeignInput
  UniqueName=:1.3
  MESSAGE "ss" {
          STRING "usb-1234-5679-0123456789ab";
          STRING "press";
  };

‣ Type=signal  Endian=l  Flags=1  Version=1 Cookie=42
  Sender=:1.3  Path=/org/ruyaos/Input1  Interface=org.ruyaos.Input1  Member=ActiveInputChanged
  MESSAGE "ss" {
          STRING "usb-1234-5678-0123456789ab";
          STRING "xbox";
  };

‣ Type=signal  Endian=l  Flags=1  Version=1 Cookie=43
  Sender=:1.3  Path=/org/ruyaos/Input1  Interface=org.ruyaos.Input1  Member=ForeignInput
  MESSAGE "ss" {
          STRING "usb-1234-5679-0123456789ab";
          STRING "player-guide";
  };
"""
seen = []
probe.monitor_bodies(monitored.splitlines(True), "ForeignInput", seen)
check("monitor_bodies reads each ForeignInput's strings and skips other members",
      seen == [("usb-1234-5679-0123456789ab", "press"), ("usb-1234-5679-0123456789ab", "player-guide")], seen)

# RUY-463: the signals that reach the probe's own connection, also those that waited while it called.
bus = probe.Bus.__new__(probe.Bus)
waiting = [(4, {3: "TestInput"}, b""), (2, {}, b""), (4, {3: "UserActive"}, b"")]
bus.next_message = lambda timeout: waiting.pop(0) if waiting else None
got = probe.members_heard(bus, 0.1)
check("members_heard lists the signals and skips a reply", got == ["TestInput", "UserActive"], got)

real_bus_class = probe.Bus
bus = fake_bus([message(4, "TestInput"), message(4, "NameOwnerChanged"), message(2, reply_to=2), message(4, "UserActive")])
probe.Bus = lambda: bus
args = types.SimpleNamespace(seconds=1)
out = io.StringIO()
with contextlib.redirect_stdout(out):
    probe.cmd_listen(args)
lines = out.getvalue().split()
got = [" ".join(lines[i:i + 2]) for i in range(1, len(lines) - 1, 2)]
check("listen says ready first and done last", lines[:1] == ["ready"] and lines[-1:] == ["done"], lines)
check("listen sorts Input1's signals from the bus's own and drops a method reply",
      got == ["heard TestInput", "bus NameOwnerChanged", "heard UserActive"], got)
check("listen matches Input1's signals and NameOwnerChanged",
      len(bus.matches) == 2 and "sender='org.ruyaos.Input1'" in bus.matches[0] and "NameOwnerChanged" in bus.matches[1], bus.matches)
# RUY-616: NameAcquired and NameLost reach the client itself whatever the policy says, so they prove nothing
probe.Bus = real_bus_class
bus = fake_bus([message(4, "NameAcquired"), message(4, "NameLost"), message(4, "NameOwnerChanged")])
probe.Bus = lambda: bus
out = io.StringIO()
with contextlib.redirect_stdout(out):
    probe.cmd_listen(args)
check("listen counts only NameOwnerChanged as the bus's own broadcast, not NameAcquired or NameLost",
      out.getvalue().split() == ["ready", "bus", "NameOwnerChanged", "done"], out.getvalue().split())

# RUY-679 (stale since RUY-643): cmd_twoprofiles saves, assigns and gives back the family's profile
# in pad B's player's book (args.other), the device profile in pad A's (args.profile). A fake bus
# records the calls; the run stops at the games (the hello of the fake game fails) and runs its cleanup.
calls = []


class RecBus:
    def __init__(self):
        self.closed = False

    def call(self, svc, path, ifc, member, args_=None, *rest):
        calls.append((member, list(args_ or [])))
        # the service refuses a slot the profile's match does not name (here: an empty slot)
        return "invalid" if member == "AssignProfile" and args_[2] == "" and args_[3] else "ok"

    def close(self):
        self.closed = True


class StubPad:
    def __init__(self, *a, **k):
        pass

    def emit(self, *a):
        pass

    def close(self):
        pass


class StubGame:
    """A game on a virtual pad: pad1 gets East (A's device profile); pad2 gets LB (B's family profile)
    until the family slot of args.other is emptied, then South again."""

    def __init__(self, user, node):
        self.node = node
        self.hello = "OPEN ok"

    def events_until(self, want, timeout_ms=2000):
        emptied = ("p2", "global", "family:nintendo", "") in [tuple(c[1]) for c in calls if c[0] == "AssignProfile"]
        code = probe.BTN_EAST if self.node.endswith("pad1") else (probe.BTN_SOUTH if emptied else probe.BTN_TL)
        return [(probe.EV_KEY, code, 1), (probe.EV_KEY, code, 0)]

    def close(self):
        pass


saved_probe = {n: getattr(probe, n) for n in ("Bus", "FakePad", "devices", "assigned_slots", "wait_for",
                                              "node_by", "Game", "join_by_name")}
probe.Bus = RecBus
probe.FakePad = StubPad
probe.devices = lambda: [{"id": "dev-a", "name": probe.NAME, "family": "xbox"},
                         {"id": "dev-b", "name": probe.NAME + " N", "family": "nintendo", "routed": True}]
before_slots = {"p1": {"device:dev-a": "old-a"}, "p2": {"family:nintendo": "old-fam"}}
probe.assigned_slots = lambda owner: before_slots[owner]
probe.wait_for = lambda fn, timeout, step=0.02: fn()
probe.node_by = lambda attr, value: (value,)
probe.Game = StubGame
probe.join_by_name = lambda bus, name, profile, timeout=5: ("ok", 2)
real_sleep = probe.time.sleep
probe.time.sleep = lambda s: None
out = io.StringIO()
try:
    with contextlib.redirect_stdout(out):
        probe.cmd_twoprofiles(types.SimpleNamespace(profile="p1", other="p2", user="u"))
finally:
    probe.time.sleep = real_sleep
    for n, v in saved_probe.items():
        setattr(probe, n, v)
saves = [(c[1][0], json.loads(c[1][1])["id"]) for c in calls if c[0] == "SaveProfile"]
check("twoprofiles saves the device profile for pad A's player and the family profile for pad B's",
      saves == [("p1", "vm-check-own"), ("p2", "vm-check-family")], saves)
assigns = [tuple(c[1]) for c in calls if c[0] == "AssignProfile"]
check("twoprofiles assigns the family slot in the other player's book",
      ("p2", "global", "family:nintendo", "vm-check-family") in assigns
      and ("p1", "global", "device:dev-a", "vm-check-own") in assigns, assigns)
check("twoprofiles gives each owner back what it held, and deletes the saved profiles per owner",
      ("p1", "global", "device:dev-a", "old-a") in assigns and ("p2", "global", "family:nintendo", "old-fam") in assigns
      and ("DeleteProfile", ["p2", "vm-check-family"]) in calls and ("DeleteProfile", ["p1", "vm-check-own"]) in calls,
      (assigns, calls))
check("twoprofiles runs through: every step passes, none fails", "FAIL:" not in out.getvalue()
      and out.getvalue().count("PASS:") >= 6, out.getvalue())
empties = [i for i, c in enumerate(calls) if c[0] == "AssignProfile" and tuple(c[1]) == ("p2", "global", "family:nintendo", "")]
check("twoprofiles empties the family's slot under the other player's book, before the restore",
      len(empties) >= 1, calls)

# RUY-581: cmd_nodes runs with the shell up, so "no ruya-shell ACL entry" can fail. Canned getfacl /
# pgrep / udevadm output goes through the probe's own parsing; the stubs replace only the bus and pads.
# RUY-1063: the navigation keyboard (event7, ruya-inputd's own) must keep uaccess; the kbm stand-in (event9, phys
# ruya-input/kbm-check, made by root without vouching) is foreign and must have none.
class NodesProc:
    def __init__(self, shell_up, named, nav_uaccess, kbm_uaccess):
        self.shell_up, self.named = shell_up, named
        self.nav_uaccess, self.kbm_uaccess = nav_uaccess, kbm_uaccess

    def run(self, cmd, **kw):
        out, rc = "", 0
        if cmd[0] == "pgrep":
            rc = 0 if self.shell_up else 1
        elif cmd[0] == "getfacl":
            out = "\n".join(["# file: n", "# owner: ruya-input", "# group: input", "user::rw-"]
                            + ["user:%s:rw-" % u for u in self.named]
                            + ["group::---", "mask::rw-", "other::---", ""])
        elif cmd[0] == "udevadm":
            tagged = (cmd[-1].endswith("event9") and self.kbm_uaccess) or (cmd[-1].endswith("event7") and self.nav_uaccess)
            out = "CURRENT_TAGS=:seat:uaccess:\n" if tagged else "CURRENT_TAGS=:seat:\n"
        return types.SimpleNamespace(stdout=out, returncode=rc)


def run_nodes(shell_up=True, named=("u",), nav_uaccess=True, kbm_uaccess=False):
    proc = NodesProc(shell_up, list(named), nav_uaccess, kbm_uaccess)
    saved = {n: getattr(probe, n) for n in ("subprocess", "FakePad", "Bus", "devices", "node_by", "join_by_name", "time")}
    probe.subprocess = types.SimpleNamespace(run=proc.run)
    probe.FakePad = StubPad
    probe.Bus = RecBus
    probe.devices = lambda: [{"name": probe.NAME}]
    probe.node_by = lambda key, val: ("/dev/input/" + ("event7" if key == "name" else "event9" if "kbm" in val else "event8"), None)
    probe.join_by_name = lambda bus, name, profile: ("ok", 1)
    sleeps = []
    clock = [0.0]      # a fake clock: sleep() advances it, so a bounded wait ends at once
    probe.time = types.SimpleNamespace(monotonic=lambda: clock[0],
                                       sleep=lambda t: (sleeps.append(t), clock.__setitem__(0, clock[0] + t)))
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            n = probe.cmd_nodes(types.SimpleNamespace(profile="p1", user="u"))
    finally:
        for k, v in saved.items():
            setattr(probe, k, v)
    return n, buf.getvalue(), sleeps


n, text, _ = run_nodes()
check("nodes passes on a node with only the profile user's entry, shell up", n == 0 and "FAIL:" not in text, text)
n, text, _ = run_nodes(named=("u", "ruya-shell"))
check("nodes FAILS when the node has a ruya-shell ACL entry", n >= 1 and "has an ACL entry for ruya-shell" in text, text)
n, text, _ = run_nodes(shell_up=False)
check("nodes FAILS when the shell is not running (the check would be vacuous)",
      n == 1 and "the shell is not running" in text and "PASS:" not in text, text)
n, text, _ = run_nodes(kbm_uaccess=True)
check("nodes FAILS when a ruya-input/kbm* node ruya-inputd did not make carries uaccess (RUY-1063)",
      n == 1 and "not ruya-inputd's) carries uaccess" in text, text)
n, text, _ = run_nodes(nav_uaccess=False)
check("nodes FAILS when the navigation keyboard (ruya-inputd's own) has no uaccess",
      n == 1 and "FAIL: the navigation keyboard /dev/input/event7" in text, text)

# --- pad_rows (RUY-719): wait for every one of the check's own pads, not the first listed -----------------------
# RUY-2301: cmd_match on a fake console. One dictionary holds what the console answers; each case breaks one answer and
# names the FAIL it must give. The stubs replace what reads the console, not a judgment.
OWN_NODES = [("/dev/input/event20", "pad"), ("/dev/input/event21", "motion"), ("/dev/input/event22", "touchpad"),
             ("/dev/input/event23", "headset jack"), ("/dev/input/mouse0", "mouse"), ("/dev/hidraw3", "hidraw")]
HARDWARE = {"owner": "root", "acl": ["user:ruya-input:rw-", "user:ruya-shell:rw-"], "tags": ["uaccess"], "libinput": ""}


NULL = {(user, "/dev/null") for user in ("ruya-p1", "ruya-p2", "ruya-shell")}


def match_world(**broken):
    world = {
        "shell": True, "modules": {"uhid", "hid_playstation", "hid_nintendo"},
        "uhid": {"owner": "root", "group": "ruya-input", "mode": "0o660", "named": [], "others in the group": []},
        "opens": {("ruya-input", "/dev/uhid")} | NULL, "said": {}, "own nodes": OWN_NODES, "add": {}, "change": {},
        "root pad": dict(HARDWARE, origin="trusted"), "le pad": dict(HARDWARE, origin=""),
        "listed": [probe.MATCH_ROOT, probe.MATCH_LE], "inputd log": "", "logind log": "", "left": [],
    }
    world.update(broken)
    return world


def run_match(world):
    triggered = [False]
    clock = [0.0]

    class Pad:
        def __init__(self, phys, mac, bus="usb", name=None):
            self.made = {probe.MATCH_OWN: world["own nodes"],
                         probe.MATCH_ROOT: [("/dev/input/event3%d" % i, "n") for i in range(4)] + [("/dev/hidraw4", "hidraw")],
                         probe.MATCH_LE: [("/dev/input/event4%d" % i, "n") for i in range(3)] + [("/dev/hidraw5", "hidraw")]}[name]

        def nodes(self):
            return self.made

        def close(self):
            self.made = world["left"]

    def state(node):
        if node.startswith("/dev/input/event3"):
            return world["root pad"]
        if node.startswith("/dev/input/event4"):
            return world["le pad"]
        return dict(probe.MATCH_LOCKED, **world["change" if triggered[0] else "add"].get(node, {}))

    def run(cmd, **kw):
        triggered[0] = triggered[0] or cmd[:2] == ["udevadm", "trigger"]
        return types.SimpleNamespace(stdout="", returncode=0)

    stubs = {
        "shell_running": lambda: world["shell"], "uhid_node": lambda: world["uhid"], "uhid_stand_in": Pad,
        "opens_as": lambda user, node: ((user, node) in world["opens"],
                                       world["said"].get((user, node), "open ok" if (user, node) in world["opens"] else probe.REFUSED)),
        "match_state": state,
        "devices": lambda: [{"name": n, "battery": world.get("battery", 80)} for n in world["listed"]],
        "journal_since": lambda since, unit="ruya-inputd": world["logind log" if unit == "systemd-logind" else "inputd log"],
        "subprocess": types.SimpleNamespace(run=run),
        "time": types.SimpleNamespace(monotonic=lambda: clock[0], sleep=lambda t: clock.__setitem__(0, clock[0] + t),
                                      strftime=lambda f: "now"),
    }
    saved = {k: getattr(probe, k) for k in stubs}
    isdir = os.path.isdir
    buf = io.StringIO()
    try:
        for k, v in stubs.items():
            setattr(probe, k, v)
        os.path.isdir = lambda p: os.path.basename(p) in world["modules"]
        with contextlib.redirect_stdout(buf):
            n = probe.cmd_match(types.SimpleNamespace(user="ruya-p1", other="ruya-p2"))
    finally:
        os.path.isdir = isdir
        for k, v in saved.items():
            setattr(probe, k, v)
    return n, buf.getvalue()


n, text = run_match(match_world())
check("match passes on a console with the rules of RUY-2301", n == 0 and "FAIL:" not in text and text.count("PASS:") > 20, text)
open_uhid = {("ruya-input", "/dev/uhid")} | NULL
for case, broken, needle in (
        ("the shell is not running", {"shell": False}, "FAIL: the shell is not running"),
        ("a driver is not loaded", {"modules": {"uhid", "hid_playstation"}}, "FAIL: module hid_nintendo is not loaded"),
        ("/dev/uhid is world-accessible", {"uhid": dict(match_world()["uhid"], mode="0o666")}, "FAIL: /dev/uhid: "),
        ("/dev/uhid belongs to ruya-input", {"uhid": dict(match_world()["uhid"], owner="ruya-input")}, "FAIL: /dev/uhid: "),
        ("a user joined the group", {"uhid": dict(match_world()["uhid"], **{"others in the group": ["ruya-p1"]})}, "FAIL: /dev/uhid: "),
        ("ruya-input cannot open /dev/uhid", {"opens": set()}, "FAIL: ruya-input on /dev/uhid"),
        ("the profile opens /dev/uhid", {"opens": open_uhid | {("ruya-p1", "/dev/uhid")}}, "FAIL: ruya-p1 on /dev/uhid"),
        ("the shell opens /dev/uhid", {"opens": open_uhid | {("ruya-shell", "/dev/uhid")}}, "FAIL: ruya-shell on /dev/uhid"),
        ("the driver made too few nodes", {"own nodes": OWN_NODES[:3]}, "'RuyaOS Check Own Pad': only "),
        ("the hidraw node is root's", {"add": {"/dev/hidraw3": {"owner": "root"}}}, "FAIL: add: /dev/hidraw3 (hidraw)"),
        ("the pad has the shell's entry", {"add": {"/dev/input/event20": {"acl": HARDWARE["acl"]}}}, "FAIL: add: /dev/input/event20 (pad)"),
        ("the jack is a power switch after a change", {"change": {"/dev/input/event23": {"tags": ["power-switch"]}}},
         "FAIL: change: /dev/input/event23 (headset jack)"),
        ("the touchpad is for libinput", {"add": {"/dev/input/event22": {"libinput": ""}}}, "FAIL: add: /dev/input/event22 (touchpad)"),
        ("udev looks into the touchpad", {"add": {"/dev/input/event22": {"kinds": ["ID_INPUT_TOUCHPAD"]}}}, "FAIL: add: /dev/input/event22 (touchpad)"),
        ("a node is not judged ours", {"add": {"/dev/input/event21": {"origin": ""}}}, "FAIL: add: /dev/input/event21 (motion)"),
        ("a profile opens our hidraw node", {"opens": open_uhid | {("ruya-p2", "/dev/hidraw3")}}, "FAIL: ruya-p2 on our pad's nodes: {'/dev/hidraw3': 'open ok'}"),
        ("an open of /dev/uhid that fails otherwise", {"said": {("ruya-p1", "/dev/uhid"): "open refused ENOENT"}}, "FAIL: ruya-p1 on /dev/uhid: 'open refused ENOENT'"),
        ("an open of our node that fails otherwise", {"said": {("ruya-p2", "/dev/hidraw3"): "open refused ENXIO"}}, "open refused ENXIO"),
        ("an open that says nothing", {"said": {("ruya-shell", "/dev/input/event20"): ""}}, "FAIL: ruya-shell on our pad's nodes"),
        ("a user who can open nothing", {"opens": {("ruya-input", "/dev/uhid")}}, "FAIL: ruya-p1 on /dev/null"),
        ("root's stand-in is not hardware", {"root pad": dict(probe.MATCH_LOCKED)}, "FAIL: 'RuyaOS Check Root Pad': "),
        ("a Bluetooth pad's name makes it ours", {"le pad": dict(probe.MATCH_LOCKED)}, "HID_PHYS=ruya-input/le': {"),
        ("a stand-in without a battery", {"battery": -1}, "no battery in"),
        ("ruya-inputd does not read a stand-in", {"listed": [probe.MATCH_ROOT]}, "FAIL: ListDevices has no 'RuyaOS Check LE Pad"),
        ("ruya-inputd lists our pad", {"listed": [probe.MATCH_ROOT, probe.MATCH_LE, probe.MATCH_OWN]}, "FAIL: ruya-inputd reads our pad"),
        ("ruya-inputd's journal has our pad", {"inputd log": "ruya-inputd: using RuyaOS Check Own Pad (x)"}, "FAIL: ruya-inputd reads our pad"),
        ("logind watches the jack", {"logind log": "Watching system buttons on /dev/input/event23 (x)"},
         "FAIL: logind watches ['/dev/input/event23']"),
        ("a node stays behind", {"left": [("/dev/hidraw3", "hidraw")]}, "FAIL: nodes left")):
    n, text = run_match(match_world(**broken))
    check("match FAILS when " + case, n >= 1 and any(needle in l for l in text.splitlines() if l.startswith("FAIL:")), text)


# The tags of a node: `seat` gives nobody access, any other tag counts, one a rule took away again included.
def tags_of(text, part="tags"):
    saved = probe.subprocess
    probe.subprocess = types.SimpleNamespace(run=lambda cmd, **k: types.SimpleNamespace(stdout=text, returncode=0))
    try:
        return probe.udev_tags("/dev/hidraw3"), probe.match_state("/dev/hidraw3")[part]
    finally:
        probe.subprocess = saved


now, state = tags_of("TAGS=:seat:\nCURRENT_TAGS=:seat:\n")
check("a node with the tag seat alone has no tag that gives access", now == {"seat"} and state == [], (now, state))
now, state = tags_of("TAGS=:seat:security-device:\nCURRENT_TAGS=:seat:security-device:\n")
check("a tag the probe does not know counts as one that gives access", state == ["security-device"], (now, state))
now, state = tags_of("TAGS=:seat:power-switch:\nCURRENT_TAGS=:seat:\n")
check("a tag a rule set and took away is not a current one, and match still names it", now == {"seat"} and state == ["power-switch"], (now, state))
_, state = tags_of("ID_INPUT=1\nID_INPUT_TOUCHPAD=1\nID_INPUT_KEY=\n", "kinds")
check("match names the kinds udev found, not ID_INPUT and not an emptied one", state == ["ID_INPUT_TOUCHPAD"], state)


# RUY-2313: check_power_keys on a fake console, like run_match. `takes`: the nodes logind opens; `tagged`: the (node, action)
# that udev made a power switch; the journal lines follow from who presses what while logind holds it.
KBD_NODE, BTN_NODE, ROOT_NODE, OWN_NODE = ("/dev/input/event%d" % n for n in (40, 41, 42, 0))


def power_world(**broken):
    world = {"own": OWN_NODE, "own tags": {"power-switch", "uaccess"}, "takes": {OWN_NODE, ROOT_NODE}, "props": {}, "tags": {},
             "refused": None, "inhibits": True, "origin": "foreign", "deaf to": None, "going": "b false",
             "stuck": None}
    world.update(broken)
    return world


def run_power(world):
    clock, action, inhibited = [0.0], ["add"], [False]
    journal, pressed = [], []

    class Held:
        def __init__(self, kind, user=None, seconds=0):
            self.kind, self.said = kind, "refused EACCES"
            self.node = None if world["refused"] == (kind, user) else ROOT_NODE if user is None else \
                KBD_NODE if kind == "keyboard" else BTN_NODE

        def press(self):
            if self.node is None:
                raise OSError("no device")
            if self.node == world["stuck"]:
                return False
            pressed.append((self.node, inhibited[0]))
            if self.node in world["takes"]:
                journal.extend(t for t in probe.LOGIND_TAKES[:1 if self.kind == "keyboard" else 3] if t != world["deaf to"])
            return True

        def close(self):
            pass

    class Inhibited:
        def __init__(self):
            inhibited[0] = world["inhibits"]

        def up(self):
            return inhibited[0]

        def close(self):
            inhibited[0] = False

    def run(cmd, **kw):
        if cmd[:2] == ["udevadm", "trigger"]:
            action[0] = cmd[2].split("=")[1]
        return types.SimpleNamespace(stdout="", returncode=0)

    stubs = {
        "HeldDevice": Held, "KeysInhibited": Inhibited,
        "node_by": lambda attr, value: (world["own"], "input0") if value == "Power Button" else (None, None),
        "logind_holds": lambda node: node in world["takes"],
        "logind_property": lambda name: world["going"] if name.startswith("Preparing") else 's "sleep%s"' % (":" + probe.HANDLE_KEYS if inhibited[0] else ""),
        "udev_tags": lambda node, ever=False: world["own tags"] if node == OWN_NODE else world["tags"].get((node, action[0]), set()),
        "udev_props": lambda node: dict({"RUYA_INPUT_ORIGIN": world["origin"]}, **world["props"].get(node, {})),
        "journal_since": lambda since, unit="ruya-inputd": "\n".join(journal),
        "subprocess": types.SimpleNamespace(run=run),
        "time": types.SimpleNamespace(monotonic=lambda: clock[0], sleep=lambda t: clock.__setitem__(0, clock[0] + t),
                                      strftime=lambda f: "now"),
    }
    saved = {k: getattr(probe, k) for k in stubs}
    lines = []
    try:
        for k, v in stubs.items():
            setattr(probe, k, v)
        with contextlib.redirect_stdout(io.StringIO()):
            probe.check_power_keys(lambda cond, good, wrong: lines.append("PASS: " + good if cond else "FAIL: " + wrong), "ruya-p1")
    finally:
        for k, v in saved.items():
            setattr(probe, k, v)
    return lines, pressed


lines, pressed = run_power(power_world())
check("the power keys pass on a console where only its own and root's buttons are logind's",
      len(lines) > 15 and not [l for l in lines if l.startswith("FAIL:")], lines)
check("the foreign keys are pressed with and without the inhibitor, root's only with it",
      sorted(set(pressed)) == [(KBD_NODE, False), (KBD_NODE, True), (BTN_NODE, False), (BTN_NODE, True), (ROOT_NODE, True)], pressed)
own_only = {OWN_NODE, ROOT_NODE}
for case, broken, needle in (
        ("the console's own power button has no tag", {"own tags": {"uaccess"}}, "FAIL: the console's own power button"),
        ("logind does not hold the console's own power button", {"takes": {ROOT_NODE}}, "FAIL: the console's own power button"),
        ("there is no power button", {"own": None}, "FAIL: the console's own power button None"),
        ("the profile cannot make the buttons", {"refused": ("buttons", "ruya-p1")}, "FAIL: ruya-p1 could not make a uinput buttons"),
        ("root's buttons cannot be made", {"refused": ("buttons", None)}, "FAIL: logind does not open root's own buttons"),
        ("a foreign keyboard's keys are never pressed", {"stuck": KBD_NODE}, "FAIL: the keys of " + KBD_NODE + " were not pressed"),
        ("root's keys are never pressed", {"stuck": ROOT_NODE}, "FAIL: the keys of " + ROOT_NODE + " were not pressed"),
        ("a foreign keyboard keeps ID_INPUT_KEY", {"props": {KBD_NODE: {"ID_INPUT_KEY": "1"}}}, "FAIL: add: the foreign keyboard"),
        ("foreign buttons keep ID_INPUT_SWITCH", {"props": {BTN_NODE: {"ID_INPUT_SWITCH": "1"}}}, "FAIL: add: the foreign buttons"),
        ("foreign buttons had the tag at change", {"tags": {(BTN_NODE, "change"): {"power-switch"}}}, "FAIL: change: the foreign buttons"),
        ("a foreign device is not judged foreign", {"origin": ""}, "FAIL: add: the foreign keyboard"),
        ("logind holds a foreign keyboard", {"takes": own_only | {KBD_NODE}}, "FAIL: logind holds the foreign " + KBD_NODE),
        ("logind takes a foreign lid", {"takes": own_only | {BTN_NODE}}, "FAIL: logind logged 'Lid closed' 2 times, not 1: it takes"),
        ("logind misses root's sleep key", {"deaf to": "Suspend key pressed"}, "FAIL: logind logged 'Suspend key pressed' 0 times, not 1: it misses"),
        ("logind cannot be inhibited", {"inhibits": False}, "FAIL: logind is not inhibited"),
        ("the console is going to sleep", {"going": "b true"}, "FAIL: PreparingForShutdown, PreparingForSleep")):
    lines, pressed = run_power(power_world(**broken))
    check("the power keys FAIL when " + case, any(l.startswith(needle) for l in lines), lines)
    if "foreign" in case or "inhibited" in case:
        check("... and no key is pressed without the inhibitor", all(i for _, i in pressed), pressed)


# RUY-2328: check_radio_keys on a fake kernel. `radios`: name -> soft; a radio key acts (toggles every radio) while the
# socket is down, or when the world says so.
def radio_world(**broken):
    world = {"vm": True, "radios": {"rfkill0": "0"}, "stand-in": True, "units": "active", "refused": None, "stuck": False,
             "acts on": None, "acts during": None, "comes back": True, "control works": True, "exit": 0,
             "gap during": None, "logs": True, "inputd starts": True, "gives up": True, "back after": 3, "sticks": None}
    world.update(broken)
    return world


def run_radio(world):
    held, changed, pressed, commands = [True], [], [], []
    failed, log, starts = [False], ["rfkill: input handler enabled"], [0]
    tmp = tempfile.mkdtemp()
    dropin = os.path.join(tmp, "unit.d", "check.conf")

    def let_go():
        if held[0] and world["logs"]:
            log.append("rfkill: input handler enabled")
        held[0] = False
    state = {} if world["vm"] and not world["stand-in"] else dict(world["radios"])
    during = [None]

    def toggle():
        for name in state:
            state[name] = "0" if state[name] == "1" else "1"
            changed.append((name, int(state[name]), 0))

    class Held:
        def __init__(self, kind, user=None, seconds=0):
            assert kind == "radio"
            self.user, self.said = user, "refused EACCES"
            self.node = None if world["refused"] == (user or "root") else "/dev/input/event50"
            if world["acts on"] == "appears":
                toggle()

        def press(self, *codes):
            if world["stuck"]:
                return False
            pressed.append((self.user, codes, held[0], during[0]))
            if codes[0] in (probe.KEY_BLUETOOTH,) and not held[0] and world["control works"]:
                toggle()
            if held[0] and (world["acts on"] in codes or (during[0] and world["acts during"] and world["acts during"] in during[0])):
                toggle()
            return True

        def close(self):
            pass

    class Watch:
        def changes(self):
            seen, changed[:] = list(changed), []
            return seen

        def close(self):
            pass

    class StandIn:
        def __init__(self):
            if world["stand-in"] == "refused":
                raise OSError("no /dev/vhci")

        def close(self):
            pass

    class Popen:
        """A command that runs while two presses go by."""

        def __init__(self, cmd):
            during[0], self.polls, self.returncode = cmd[-1], 0, None
            if world["gap during"] and world["gap during"] in cmd[-1]:
                log.append("rfkill: input handler enabled")
            commands.append(cmd[-1])

        def poll(self):
            self.polls += 1
            if self.polls > 2:
                self.returncode, during[0] = world["exit"], None
            return self.returncode

        def wait(self):
            during[0] = None

    def run(cmd, **kw):
        commands.append(" ".join(cmd))
        if cmd[0] == "journalctl":
            return types.SimpleNamespace(stdout="\n".join(log), returncode=0)
        if cmd[1:3] == ["stop", probe.RADIO_SOCKET]:
            let_go()
        elif cmd[1:3] == ["start", probe.RADIO_SERVICE]:
            # After the failing service the socket's limit is spent for a few starts.
            starts[0] += failed[0]
            held[0] = world["comes back"] and (not failed[0] or starts[0] >= world["back after"])
        elif cmd[1:3] == ["start", "ruya-inputd"] and os.path.exists(dropin):
            with open(dropin) as f:
                assert "ExecStart=\nExecStart=/usr/bin/false\n" in f.read()
            failed[0] = world["gives up"]
            if not world["inputd starts"]:
                raise subprocess.TimeoutExpired(cmd, kw["timeout"])
        return types.SimpleNamespace(stdout=world["units"] if held[0] else "failed" if failed[0] else "inactive", returncode=0)

    def set_radio(name, soft):
        if world["sticks"] == name:
            raise OSError("no such device")
        state[name] = soft

    stubs = {
        "HeldDevice": Held, "RadioWatch": Watch, "StandInRadio": StandIn, "radios": lambda: dict(state),
        "set_radio": set_radio, "in_a_vm": lambda: world["vm"], "RADIO_DROPIN": dropin,
        "wait_for": lambda fn, timeout, step=0.02: fn(),
        "subprocess": types.SimpleNamespace(run=run, Popen=Popen, TimeoutExpired=subprocess.TimeoutExpired),
        "time": types.SimpleNamespace(sleep=lambda t: None),
    }
    saved = {k: getattr(probe, k) for k in stubs}
    lines = []
    try:
        for k, v in stubs.items():
            setattr(probe, k, v)
        with contextlib.redirect_stdout(io.StringIO()):
            probe.check_radio_keys(lambda cond, good, wrong: lines.append("PASS: " + good if cond else "FAIL: " + wrong), "ruya-p1")
        check("... and no drop-in stays behind", not os.path.exists(dropin))
    finally:
        shutil.rmtree(tmp)
        for k, v in saved.items():
            setattr(probe, k, v)
    return lines, pressed, commands, state


def radio_fails(lines):
    return [l for l in lines if l.startswith("FAIL:")]


lines, pressed, commands, state = run_radio(radio_world())
check("the radio keys pass where they change nothing", len(lines) > 20 and not radio_fails(lines), lines)
every = {(c,) for c in (*probe.RADIO_KEYS, probe.SW_RFKILL_ALL)}
check("every radio key and the switch are pressed on the profile's device and on root's",
      all(every <= {codes for user, codes, held, _ in pressed if user == who and held} for who in ("ruya-p1", None)), pressed)
check("keys are pressed while the service, ruya-inputd and systemd restart",
      all(any(during and what in during for *_, during in pressed)
          for what in (probe.RADIO_SERVICE, "restart ruya-inputd", "daemon-reexec")), pressed)
check("the control step presses twice without the socket and leaves the radio on",
      [codes for _, codes, held, _ in pressed if not held] == [(probe.KEY_BLUETOOTH,)] * 2 and state == {"rfkill0": "0"}, (pressed, state))
for case, broken, needle in (
        ("the units are not active", {"units": "inactive"}, "FAIL: ruya-radio-keys.socket, ruya-radio-keys.service"),
        ("no stand-in radio can be made", {"stand-in": "refused"}, "FAIL: no stand-in radio"),
        ("there is no radio", {"stand-in": False}, "FAIL: there is no radio"),
        ("the profile cannot make the device", {"refused": "ruya-p1"}, "FAIL: ruya-p1 could not make a device"),
        ("root cannot make the device", {"refused": "root"}, "FAIL: root could not make a device"),
        ("no key is ever pressed", {"stuck": True}, "FAIL: the radio keys of /dev/input/event50 were not pressed"),
        ("a radio changes when the device appears", {"acts on": "appears"}, "FAIL: ruya-p1's /dev/input/event50 appears"),
        ("the WLAN key works", {"acts on": probe.KEY_WLAN}, "FAIL: ruya-p1's /dev/input/event50, key 238"),
        ("the switch works", {"acts on": probe.SW_RFKILL_ALL}, "FAIL: ruya-p1's /dev/input/event50, switch 3"),
        # Two presses go by: the radio is back as it was, and only the kernel's events tell.
        ("a key works while the service restarts", {"acts during": probe.RADIO_SERVICE}, "FAIL: while ruya-radio-keys.service restarts"),
        ("a key works while ruya-inputd restarts", {"acts during": "ruya-inputd"}, "FAIL: while ruya-inputd restarts"),
        ("a key works over a daemon-reexec", {"acts during": "daemon-reexec"}, "FAIL: over systemctl daemon-reexec"),
        ("a restart fails", {"exit": 1}, "FAIL: while ruya-radio-keys.service restarts: exit 1"),
        ("radio keys work for a moment while the service restarts", {"gap during": probe.RADIO_SERVICE + "; done"},
         "FAIL: while ruya-radio-keys.service restarts: the kernel said 1 times"),
        ("radio keys work for a moment while ruya-inputd restarts", {"gap during": "ruya-inputd"}, "FAIL: while ruya-inputd restarts: the kernel said"),
        ("radio keys work for a moment over a daemon-reexec", {"gap during": "daemon-reexec"}, "FAIL: over systemctl daemon-reexec: the kernel said"),
        ("the control step sees no change", {"control works": False}, "FAIL: control: without the socket"),
        ("the kernel does not log what the control step does", {"logs": False}, "FAIL: control: the kernel log has no new"),
        ("the VM has a second radio", {"radios": {"rfkill0": "0", "rfkill1": "0"}}, "FAIL: the VM has a radio beside the stand-in"),
        ("ruya-inputd waits for ever on the failing service", {"inputd starts": False}, "FAIL: ruya-inputd does not start when"),
        ("the service made to fail was never given up", {"gives up": False}, "FAIL: the service was made to fail, but"),
        ("the units do not come back after the failing service", {"back after": 99}, "FAIL: after the failing service"),
        ("the units do not come back", {"comes back": False}, "FAIL: control: ruya-radio-keys.socket")):
    lines, pressed, commands, state = run_radio(radio_world(**broken))
    check("the radio keys FAIL when " + case, any(l.startswith(needle) for l in lines), lines)
    check("... and the radios are as they were", set(state.values()) <= {"0"}, state)
lines, pressed, commands, state = run_radio(radio_world(units="inactive"))
check("no radio key is pressed while the units are not active", pressed == [], pressed)
real = {"vm": False, "radios": {"rfkill0": "0", "rfkill1": "1"}}
lines, pressed, commands, state = run_radio(radio_world(**real))
check("on hardware the radio keys pass and the socket is never stopped",
      not radio_fails(lines) and not [c for c in commands if " stop " in c] and all(held for *_, held, _ in pressed), (lines, commands))
lines, pressed, commands, state = run_radio(radio_world(**real, **{"acts on": probe.KEY_BLUETOOTH}))
check("on hardware the first change ends the check and is put back", len(pressed) == 1 and state == real["radios"], (pressed, state))
check("a key that worked asks for a restart of the console", any("restart the console" in l for l in radio_fails(lines)), lines)
lines, pressed, commands, state = run_radio(radio_world(vm=False, radios={"rfkill0": "0", "rfkill1": "0"}, sticks="rfkill0",
                                                        **{"acts on": probe.KEY_BLUETOOTH}))
check("a radio that cannot be put back is a FAIL and the next one still is", state == {"rfkill0": "1", "rfkill1": "0"}
      and any("rfkill0 could not be set back" in l for l in radio_fails(lines)), (lines, state))


# RUY-2305: the three ways to open, and the game that reads while the check acts
def opened_with(mode):
    seen = []
    saved = probe.subprocess
    probe.subprocess = types.SimpleNamespace(run=lambda cmd, **kw: seen.extend(cmd) or types.SimpleNamespace(stdout="open ok\n"))
    try:
        probe.opens_as("u", "/n", mode)
    finally:
        probe.subprocess = saved
    return seen[seen.index("open") + 1:]


for mode, args in (("rw", ["--write", "/n"]), ("r", ["/n"]), ("w", ["--only-write", "/n"])):
    check(f"opens_as {mode} asks for {args}", opened_with(mode) == args, opened_with(mode))


def open_flags(write, only_write):
    flags, saved = [], probe.os
    probe.os = types.SimpleNamespace(open=lambda _n, f: flags.append(f) or 1, close=lambda _fd: None,
                                     O_RDWR=2, O_WRONLY=1, O_RDONLY=0, O_NONBLOCK=64)
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            probe.cmd_open(types.SimpleNamespace(node="/n", write=write, only_write=only_write))
    finally:
        probe.os = saved
    return flags


check("open reads, writes or both", [open_flags(False, False), open_flags(False, True), open_flags(True, False)] == [[64], [65], [66]],
      [open_flags(False, False), open_flags(False, True), open_flags(True, False)])


def gamed(ready, chunks, asked):
    """cmd_game on a node whose reads give `chunks` and a stdin whose reads give `asked`, with select answering as
    `ready` says ("fd", "in", "both", ""). Its answers."""
    def select(_r, _w, _x, _t=None):
        what = ready.pop(0)
        return ([7] if what in ("fd", "both") else []) + ([0] if what in ("in", "both") else []), [], []

    out = io.StringIO()
    stubs = {"os": types.SimpleNamespace(open=lambda *_a: 7, read=lambda fd, _n: (chunks if fd == 7 else asked).pop(0), O_RDWR=2, O_NONBLOCK=64),
             "fcntl": types.SimpleNamespace(ioctl=lambda *_a: 0), "eviocgname": lambda _fd: "n", "eviocgbit": lambda *_a: [],
             "select": types.SimpleNamespace(select=select)}
    saved = {k: getattr(probe, k) for k in stubs}
    real_stdin, sys.stdin = sys.stdin, types.SimpleNamespace(fileno=lambda: 0)
    try:
        for k, v in stubs.items():
            setattr(probe, k, v)
        with contextlib.redirect_stdout(out):
            probe.cmd_game(types.SimpleNamespace(node="/n"))
    finally:
        sys.stdin = real_stdin
        for k, v in saved.items():
            setattr(probe, k, v)
    return [json.loads(l[7:]) if l.startswith("EVENTS ") else l for l in out.getvalue().splitlines()[1:]]


def packed(*events):
    return b"".join(probe.EVENT.pack(0, 0, *e) for e in events)


# The node streams: it is ready also when the stop line comes. The read ends all the same, with what came in both halves.
got = gamed(["fd", "both", "fd", ""], [packed((1, 304, 1), (0, 0, 0)), packed((0, 3, 0)), packed((3, 3, 9))], [b"watch\n", b"stop\n", b""])
check("watch and stop: all of it, the lost events said, the report ends left out, also from a node that streams",
      got == ["WATCHING", [[1, 304, 1], [0, 3, 0], [3, 3, 9]]], got)
got = gamed(["fd", "in", "in", "fd", ""], [packed((1, 304, 1)), packed((1, 304, 0))], [b"watch\n", b"st", b"op\n", b""])
check("half a line does not end the watch", got == ["WATCHING", [[1, 304, 1], [1, 304, 0]]], got)

# The real Game with the real cmd_game over real pipes; only the node is a pipe of the child's own, and no evdev.
CHILD = """
import importlib.util, os, sys, types
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(sys.argv[1]))
spec = importlib.util.spec_from_file_location("probe", sys.argv[1])
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)
node, _write = os.pipe()
probe.fcntl = types.SimpleNamespace(ioctl=lambda *_a: 0)
probe.eviocgname, probe.eviocgbit = lambda _fd: "n", lambda *_a: []
probe.os.open = lambda *_a: node
probe.cmd_game(types.SimpleNamespace(node="/n"))
"""


def child_game(code):
    """A Game whose process runs `code`."""
    saved = probe.subprocess
    probe.subprocess = types.SimpleNamespace(PIPE=subprocess.PIPE, Popen=lambda _cmd, **kw: subprocess.Popen(
        [sys.executable, "-c", code, probe.__file__], **kw))
    try:
        return probe.Game("u", "/n")
    finally:
        probe.subprocess = saved


def outcome(do):
    try:
        return do()
    except SystemExit as err:
        return str(err)


def real_pipes():
    game = child_game(CHILD)
    game.ANSWER_S = 30
    game.p.stdin.write(b"watch\nstop\nread 0\n")   # all three before the first is taken
    game.p.stdin.flush()
    got = outcome(lambda: [game.answer("watch"), game.answer("stop"), game.answer("read 0")])
    check("lines that arrive together are each answered", got == ["WATCHING", "EVENTS []", "EVENTS []"], got)
    got = outcome(lambda: (game.watch(), game.stop()))
    check("watch waits for its answer, so stop's is its own", got == (None, []), got)
    outcome(game.close)

    # As under runuser: the game is a child of the process that is killed and holds its pipes on. It ends with its stdin.
    game = child_game("print('OPEN ok {}', flush=True)\nimport subprocess, sys\n"
                      "subprocess.run([sys.executable, '-c', 'import sys; sys.stdin.read()'])")
    game.ANSWER_S = 0.5
    got = outcome(lambda: game.ask("stop"))
    check("a game that does not answer ends the check with a FAIL", got == "FAIL: the game's process did not answer 'stop' within 0.5 s", got)
    check("and its process is ended", game.p.returncode not in (None, 0), game.p.returncode)
    got = outcome(game.close)
    check("closing it then asks it nothing, so the FAIL stays the one of the question that hung", got is None, got)
    game.p.stdin.close()


if os.name == "nt":
    print("    not run here: `select` takes no pipes on Windows (test-vm-checks.sh runs the real-pipe checks on Linux)")
else:
    real_pipes()


def run_pad_rows(listing_by_call):
    """listing_by_call(n) is ListDevices' rows at the n-th call; returns pad_rows' answer."""
    saved = {k: getattr(probe, k) for k in ("devices", "time")}
    calls = [0]
    clock = [0.0]

    def fake_devices():
        calls[0] += 1
        return listing_by_call(calls[0])
    probe.devices = fake_devices
    probe.time = types.SimpleNamespace(monotonic=lambda: clock[0],
                                       sleep=lambda t: clock.__setitem__(0, clock[0] + t))
    try:
        return probe.pad_rows(["Pad", "Pad B"])
    finally:
        for k, v in saved.items():
            setattr(probe, k, v)


rows = run_pad_rows(lambda n: [{"name": "Pad", "id": "a"}] + ([{"name": "Pad B", "id": "b"}] if n > 40 else [])
                    + [{"name": "Other", "id": "z"}])
check("pad_rows waits until both own pads are listed, ignoring other devices",
      sorted(d["name"] for d in rows) == ["Pad", "Pad B"], rows)
rows = run_pad_rows(lambda n: [{"name": "Pad", "id": "a"}])
check("pad_rows returns what is listed when the second pad never comes (the caller reports it)",
      [d["name"] for d in rows] == ["Pad"], rows)
rows = run_pad_rows(lambda n: [{"name": "Pad", "id": "a"}, {"name": "Pad", "id": "a2"}]
                    + ([{"name": "Pad B", "id": "b"}] if n > 40 else []))
check("pad_rows does not take a duplicate-named pad for the missing second pad",
      "Pad B" in [d["name"] for d in rows], rows)

# RUY-2362: the pads of `table` come, go and join by the lines of a file, one answer each; `quit` lets every pad go.
class TablePad:
    held = []

    def __init__(self, vendor, product, phys, name):
        self.phys = phys
        TablePad.held.append(phys)

    def close(self):
        TablePad.held.remove(self.phys)


saved = probe.FakePad, probe.device_id_by_name, probe.print_join
probe.FakePad = TablePad
probe.device_id_by_name = lambda name, timeout=5: "id of " + name
probe.print_join = lambda profile, name=probe.NAME: print("joined", name, "as", profile)
with tempfile.TemporaryDirectory() as folder:
    file = os.path.join(folder, "do")
    with open(file, "w") as f:
        f.write("plug 1\nplug 2\nplug 2\njoin 2 p7\nunplug 1\nunplug 1\nquit\nplug 3\n")
    said = io.StringIO()
    with contextlib.redirect_stdout(said):
        argv, sys.argv = sys.argv, ["vm-input-probe.py", "table", "30", "--commands", file]
        probe.main()
        sys.argv = argv
probe.FakePad, probe.device_id_by_name, probe.print_join = saved
name = probe.NAME
check("table answers each line once, names a line it cannot do and ends at quit",
      said.getvalue().splitlines() == [f"plugged 1 id of {name} 1", f"plugged 2 id of {name} 2", "unknown command 'plug 2'",
                                       f"joined {name} 2 as p7", "unplugged 1", "unknown command 'unplug 1'", "quit"],
      said.getvalue())
check("table lets every pad go at the end", TablePad.held == [], TablePad.held)

sys.exit(1 if fails else 0)
