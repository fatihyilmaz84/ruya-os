#!/usr/bin/env python3
"""Host fixtures for the input udev rules (06-input.md section 3, RUY-1063, RUY-2301, RUY-2313, RUY-2442):
59-ruya-input-own.rules, 69-ruya-input-origin.rules, 70-ruya-input.rules, 71-ruya-input-pad.rules and
74-ruya-input-acl.rules, run in file order with stand-ins for systemd's 60-input-id.rules, 70-power-switch.rules and
70-uaccess.rules, by a small evaluator of the udev syntax these files use
(match, ATTR and parent-match keys, e"..." strings with their escapes, TEST with $id, ENV, TAG+= and TAG-=, OWNER, MODE, RUN, GOTO/LABEL).
71-ruya-xbox-adapter.rules (RUY-2333) runs alone, on USB devices.
Each fixture is one event on a device chain with the marker files that exist and what input_id would find; the outcome (origin,
owner, mode, tags, tags ever set, ID_INPUT_KEY and _SWITCH, LIBINPUT_IGNORE_DEVICE, static nodes, the RUN programs) is compared with what the spec says.
Prints PASS:/FAIL: lines and exits 1 on a failure. Run by test-vm-checks.sh.
"""
import fnmatch
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RULES = os.path.join(HERE, "..", "image", "rootfs", "usr", "lib", "udev", "rules.d")
# systemd's own rules these files sort around (the lines that matter here, as Fedora ships them).
POWER_SWITCH = ('SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_SWITCH}=="1", TAG+="power-switch"\n'
                'SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_KEY}=="1", TAG+="power-switch"')
UACCESS = 'SUBSYSTEM=="input", ENV{ID_INPUT_JOYSTICK}=="?*", TAG+="uaccess"'
# Opens the event node to find out what it is (input_id), which costs time (RUY-2442).
INPUT_ID = 'SUBSYSTEM=="input", ENV{ID_INPUT}=="", IMPORT{builtin}="input_id"'
PARENT_KEYS = {"SUBSYSTEMS", "KERNELS", "DRIVERS"}

fails = 0


def ok(msg):
    print(f"PASS: {msg}")


def bad(msg):
    global fails
    fails += 1
    print(f"FAIL: {msg}")


TOKEN = re.compile(r'\s*([A-Z_]+(?:\{[^}]*\})?)\s*(==|!=|\+=|-=|=)\s*(e?)"((?:[^"\\]|\\.)*)"\s*(?:,|$)')


def parse(text):
    """The rule lines of a file as lists of (key, op, value)."""
    lines = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        tokens, pos = [], 0
        while pos < len(line):
            m = TOKEN.match(line, pos)
            if not m:
                raise ValueError(f"cannot parse {line!r} at {pos}")
            # e"..." is udev's string with C escapes; a plain string keeps its backslashes.
            value = m.group(4).encode().decode("unicode_escape") if m.group(3) else m.group(4)
            tokens.append((m.group(1), m.group(2), value))
            pos = m.end()
        lines.append(tokens)
    return lines


def glob_match(value, pattern):
    return any(fnmatch.fnmatchcase(value, p) for p in pattern.split("|"))


class Event:
    def __init__(self, action, chain, env, files=(), found=()):
        self.action, self.chain, self.env, self.files = action, chain, dict(env), set(files)
        # What input_id finds, and whether a rule asked it.
        self.found, self.looked = dict(found), False
        # Every tag a rule set, one taken away again included: logind acts on the last tag of a device
        # also after TAG-= (udevd leaves it in the message's CURRENT_TAGS).
        self.ever = set()
        self.tags, self.owner, self.group, self.mode, self.run = set(), "root", None, None, []
        self.options, self.written = [], {}

    def run_file(self, lines):
        label = None
        for tokens in lines:
            if label is not None:
                if ("LABEL", "=", label) in tokens:
                    label = None
                continue
            if any(k == "LABEL" for k, _, _ in tokens):
                continue
            goto = self.apply(tokens)
            if goto:
                label = goto

    def apply(self, tokens):
        """Matches one line and applies it; its GOTO label when it matched."""
        dev = self.chain[0]
        subst = {}
        parent = [t for t in tokens if t[0] in PARENT_KEYS or t[0].startswith("ATTRS{")]
        for key, op, val in tokens:
            if op not in ("==", "!="):
                continue
            if key in PARENT_KEYS or key.startswith("ATTRS{") or key == "TEST":
                continue
            have = {"ACTION": self.action, "SUBSYSTEM": dev["subsystem"], "KERNEL": dev["kernel"],
                    "DEVPATH": dev["devpath"]}.get(key)
            if key.startswith("ENV{"):
                have = self.env.get(key[4:-1], "")
            elif key.startswith("ATTR{"):
                have = dev.get("attrs", {}).get(key[5:-1], "")
            if key == "TAG":
                have = None
                hit = val in self.tags
            else:
                hit = glob_match(have or "", val)
            if hit != (op == "=="):
                return None
        if parent:
            for node in self.chain:
                def one(key, val):
                    if key == "SUBSYSTEMS":
                        return glob_match(node["subsystem"], val)
                    if key == "KERNELS":
                        return glob_match(node["kernel"], val)
                    if key == "DRIVERS":
                        return glob_match(node.get("driver", ""), val)
                    return glob_match(node.get("attrs", {}).get(key[6:-1], ""), val)
                if all(one(k, v) for k, op, v in parent if op == "=="):
                    subst["id"] = node["kernel"]
                    break
            else:
                return None
        for key, op, val in tokens:
            if key == "TEST":
                path = val.replace("$id", subst.get("id", ""))
                if (path in self.files) != (op == "=="):
                    return None
        goto = None
        for key, op, val in tokens:
            if key.startswith("ENV{") and op == "=":
                self.env[key[4:-1]] = val
            elif key.startswith("ATTR{") and op == "=":
                self.written[key[5:-1]] = val
            elif key == "TAG" and op == "+=":
                self.tags.add(val)
                self.ever.add(val)
            elif key == "TAG" and op == "-=":
                self.tags.discard(val)
            elif (key, val) == ("IMPORT{builtin}", "input_id"):
                self.looked = True
                self.env.update(self.found)
            elif key == "OWNER":
                self.owner = val
            elif key == "GROUP":
                self.group = val
            elif key == "MODE":
                self.mode = val
            elif key.startswith("RUN"):
                self.run.append(val)
            elif key == "OPTIONS":
                self.options.append(val)
            elif key == "GOTO":
                goto = val
        return goto


def evaluate(action, chain, found, files=()):
    order = ["59-ruya-input-own.rules", INPUT_ID, "69-ruya-input-origin.rules", POWER_SWITCH, "70-ruya-input.rules", UACCESS, "71-ruya-input-pad.rules", "74-ruya-input-acl.rules"]
    ev = Event(action, chain, {}, files, found)
    for f in order:
        text = f if f.endswith('"') else open(os.path.join(RULES, f), encoding="utf-8").read()
        ev.run_file(parse(text))
    return ev


def chain_virtual(n, ev, phys=""):
    return [
        {"subsystem": "input", "kernel": f"event{ev}", "devpath": f"/devices/virtual/input/input{n}/event{ev}"},
        {"subsystem": "input", "kernel": f"input{n}", "devpath": f"/devices/virtual/input/input{n}",
         "attrs": {"phys": phys}},
    ]


def chain_usb(n, ev, driver="xpad"):
    return [
        {"subsystem": "input", "kernel": f"event{ev}", "devpath": f"/devices/pci0000:00/usb1/1-2/1-2:1.0/input/input{n}/event{ev}"},
        {"subsystem": "input", "kernel": f"input{n}", "devpath": f"/devices/pci0000:00/usb1/1-2/1-2:1.0/input/input{n}",
         "attrs": {"phys": "usb-0000:00:14.0-2/input0"}},
        {"subsystem": "usb", "kernel": "1-2:1.0", "devpath": "/devices/pci0000:00/usb1/1-2/1-2:1.0", "driver": driver},
    ]


def chain_hid(hid, uevent, node="event20", sub="input", driver="playstation"):
    """A node of the HID device at the devpath `hid`; the driver leaves the input device's phys empty."""
    chain = [{"subsystem": sub, "kernel": node, "devpath": f"{hid}/{'input/input30' if sub == 'input' else 'hidraw'}/{node}"}]
    if sub == "input":
        chain.append({"subsystem": "input", "kernel": "input30", "devpath": f"{hid}/input/input30", "attrs": {"phys": ""}})
    return chain + [{"subsystem": "hid", "kernel": hid.rsplit("/", 1)[1], "devpath": hid, "driver": driver,
                     "attrs": {"uevent": uevent}}]


def hid_uevent(ident, name, phys, uniq):
    """The uevent file of a HID device, as hid-core writes it."""
    return (f"DRIVER=playstation\nHID_ID={ident}\nHID_NAME={name}\nHID_PHYS={phys}\nHID_UNIQ={uniq}\n"
            f"MODALIAS=hid:b{ident[:4]}g0001v0000054Cp00000CE6")


OWN = "/run/ruya-input/own/"
TRUSTED = "/run/ruya-input-trusted/"
PAD = {"ID_INPUT": "1", "ID_INPUT_JOYSTICK": "1"}
KBD = {"ID_INPUT": "1", "ID_INPUT_KEY": "1", "ID_INPUT_KEYBOARD": "1"}
LID = {"ID_INPUT": "1", "ID_INPUT_SWITCH": "1"}
SETFACL = "/usr/bin/setfacl -m u:ruya-input:rw $devnode"


def expect(name, ev, origin, owner, mode, tags_in=(), tags_out=(), libinput_ignore=False, run=None):
    problems = []
    if ev.env.get("RUYA_INPUT_ORIGIN", "") != origin:
        problems.append(f"origin {ev.env.get('RUYA_INPUT_ORIGIN', '')!r}, not {origin!r}")
    if ev.owner != owner:
        problems.append(f"owner {ev.owner}, not {owner}")
    if ev.mode != mode:
        problems.append(f"mode {ev.mode}, not {mode}")
    for t in tags_in:
        if t not in ev.tags:
            problems.append(f"no {t} tag")
    for t in tags_out:
        if t in ev.tags:
            problems.append(f"a {t} tag")
    if (ev.env.get("LIBINPUT_IGNORE_DEVICE") == "1") != libinput_ignore:
        problems.append(f"LIBINPUT_IGNORE_DEVICE {ev.env.get('LIBINPUT_IGNORE_DEVICE')!r}")
    if run is not None and ev.run != run:
        problems.append(f"RUN {ev.run}, not {run}")
    ok(name) if not problems else bad(f"{name}: {'; '.join(problems)}")


def never_a_switch(name, ev, ever=()):
    """logind takes no power, sleep or lid switch from the device: no rule ever gave it the tag, and nothing
    that asks for the tag is left. `ever`: the other tags a rule may have set on the way."""
    left = [k for k in ("ID_INPUT_KEY", "ID_INPUT_SWITCH") if ev.env.get(k)]
    ok(f"{name}: never a power switch") if not left and ev.ever == set(ever) else bad(
        f"{name}: {left} left, tagged {sorted(ev.ever)} on the way, not {sorted(ever)}")


def switch_checks():
    """RUY-2313: a foreign device is never the console's power, sleep or lid switch; the console's own and its remotes are."""
    both = {**KBD, **LID}
    # At add (also the replayed one of a device that was there before udevd: coldplug) and at change.
    for action in ("add", "change"):
        for what, env in (("keyboard", KBD), ("lid", LID), ("device with keys and a lid", both)):
            ev = evaluate(action, chain_virtual(46, 36, "ruya-input/kbm1"), env)
            name = f"a foreign {what} at {action}"
            expect(f"{name}: ruya-input's, 0600, no tag, not for libinput", ev, "foreign", "ruya-input", "0600",
                   tags_out=("uaccess", "power-switch"), libinput_ignore=True, run=[])
            never_a_switch(name, ev)
        ev = evaluate(action, chain_virtual(47, 37), {**PAD, **both})
        never_a_switch(f"a foreign pad with keys and a lid at {action}", ev, ever=("uaccess",))
        ok(f"a foreign pad at {action} loses uaccess and is still a joystick to a game") if (
            not ev.tags and ev.env.get("ID_INPUT_JOYSTICK") == "1") else bad(f"a foreign pad at {action}: {sorted(ev.tags)}, {ev.env}")
    ev = evaluate("change", chain_virtual(48, 38), both, {TRUSTED + "input48"})
    expect("keys and a lid root vouched for are the console's", ev, "trusted", "root", None, tags_in=("uaccess", "power-switch"))

    # Hardware has a parent device, so it does not sit in /devices/virtual/input.
    acpi = "/devices/LNXSYSTM:00/"
    for what, parent, env in (
            ("the ACPI power button (fixed)", acpi + "LNXPWRBN:00", KBD),
            ("the ACPI power button (control method)", acpi + "LNXSYBUS:00/PNP0C0C:00", KBD),
            ("a laptop's lid", acpi + "LNXSYBUS:00/PNP0C0D:00", LID),
            ("a power button on a platform device", "/devices/platform/PNP0C0C:00", KBD),
            ("an HDMI-CEC adapter's remote", "/devices/pci0000:00/0000:00:14.0/usb1/1-3/1-3:1.0/tty/ttyACM0/serio0/rc/rc0", KBD),
            ("an infrared receiver", "/devices/pci0000:00/0000:00:1f.0/PNP0C32:00/rc/rc1", KBD),
            ("a USB remote", "/devices/pci0000:00/0000:00:14.0/usb1/1-4/1-4:1.0/0003:1915:1025.0004", KBD),
            ("a Bluetooth LE remote", UHID + "0005:2B54:1600.0005", KBD)):
        for action in ("add", "change"):
            dev = f"{parent}/input/input7"
            ev = evaluate(action, [{"subsystem": "input", "kernel": "event6", "devpath": f"{dev}/event6"},
                                   {"subsystem": "input", "kernel": "input7", "devpath": dev}], env)
            expect(f"{what} at {action} keeps power-switch", ev, "", "root", None, tags_in=("uaccess", "power-switch"), run=[])


UHID = "/devices/virtual/misc/uhid/"
USB_DS = "/devices/pci0000:00/0000:00:14.0/usb1/1-2/1-2:1.3/0003:054C:0CE6.0009"
DS = "0003:0000054C:00000CE6"
# The nodes hid-playstation and hidraw make for one DualSense, with what 60-input-id.rules finds.
DS_NODES = [
    ("pad", "event20", "input", PAD),
    ("motion", "event21", "input", {"ID_INPUT": "1", "ID_INPUT_ACCELEROMETER": "1"}),
    ("touchpad", "event22", "input", {"ID_INPUT": "1", "ID_INPUT_TOUCHPAD": "1"}),
    ("headset jack", "event23", "input", {"ID_INPUT": "1", "ID_INPUT_SWITCH": "1"}),
    ("keys", "event24", "input", KBD),
    ("touchpad's mouse", "mouse0", "input", {"ID_INPUT": "1", "ID_INPUT_TOUCHPAD": "1"}),
    ("hidraw", "hidraw3", "hidraw", {}),
]


def uhid_checks():
    """RUY-2301: /dev/uhid and what is made through it."""
    misc = [{"subsystem": "misc", "kernel": "uhid", "devpath": "/devices/virtual/misc/uhid"}]
    for action in ("add", "change"):
        ev = evaluate(action, misc, {})
        expect(f"/dev/uhid is root's, 0660 ({action})", ev, "", "root", "0660")
        ok(f"/dev/uhid's group is ruya-input ({action})") if ev.group == "ruya-input" else bad(f"/dev/uhid's group: {ev.group}")
        # The node devtmpfs makes before the module is loaded has the same owner and mode.
        ok(f"/dev/uhid is a static node ({action})") if ev.options == ["static_node=uhid"] else bad(f"/dev/uhid's options: {ev.options}")

    # Ours, every node, at add and at change. The tags are never set, not set and taken away.
    ours = hid_uevent(DS, "DualSense Wireless Controller", "ruya-input/pad1", "02:52:59:55:41:01")
    for action in ("add", "change"):
        for what, node, sub, env in DS_NODES:
            ev = evaluate(action, chain_hid(UHID + "0003:054C:0CE6.0001", ours, node, sub), env)
            name = f"our uhid pad's {what} node at {action}"
            expect(f"{name}: own, ruya-input's, 0600, no setfacl", ev, "own", "ruya-input", "0600",
                   tags_out=("uaccess", "power-switch"), libinput_ignore=True, run=[])
            ok(f"{name}: no tag was ever set") if not ev.ever else bad(f"{name}: tagged {sorted(ev.ever)}")
            # Nor does a helper for touchpads run: no property says that it is one (RUY-2442).
            kinds = sorted(k for k in ev.env if k.startswith("ID_INPUT_") and ev.env[k])
            ok(f"{name}: udev does not look into it") if not ev.looked and not kinds else bad(
                f"{name}: input_id {'ran' if ev.looked else 'did not run'}, {kinds}")

    # Root's stand-in for a USB pad, also one whose name spells the phys: hardware.
    for name in ("DualSense Wireless Controller", "HID_PHYS=ruya-input/pad1"):
        ev = evaluate("add", chain_hid(UHID + "0003:054C:0CE6.0002", hid_uevent(DS, name, "vm-check/pad0", "x")), PAD)
        expect(f"root's uhid pad named {name!r} is trusted: hardware", ev, "trusted", "root", None,
               tags_in=("uaccess",), run=[SETFACL])
        ok(f"udev looks into root's uhid pad named {name!r}") if ev.looked else bad(f"root's uhid pad named {name!r}: input_id did not run")

    # What a remote device chooses is its name (and, over USB, its serial), a line break included: hardware all the same.
    fake = "x\nHID_PHYS=ruya-input/pad1"
    for what, hid, uevent in (
            ("a Bluetooth LE pad (bluetoothd's uhid device)", UHID + "0005:054C:0CE6.0003",
             hid_uevent("0005:0000054C:00000CE6", fake, "aa:bb:cc:dd:ee:ff", "11:22:33:44:55:66")),
            ("a USB DualSense", USB_DS, hid_uevent(DS, fake, "usb-0000:00:14.0-2/input3", fake))):
        ev = evaluate("add", chain_hid(hid, uevent), PAD)
        expect(f"{what} whose name spells our phys is hardware", ev, "", "root", None, tags_in=("uaccess",), run=[SETFACL])
        ok(f"udev looks into {what}") if ev.looked else bad(f"{what}: input_id did not run")
        ev = evaluate("add", chain_hid(hid, uevent, "hidraw3", "hidraw"), {})
        expect(f"{what} whose name spells our phys: its hidraw node is untouched", ev, "", "root", None, run=[])

    # A profile's own uinput device gains nothing: it has no HID parent and no place under misc/uhid.
    chain = chain_virtual(45, 35, "ruya-input/pad1")
    chain[1]["attrs"]["uevent"] = 'NAME="' + fake + '"\nPHYS="ruya-input/pad1"'
    ev = evaluate("add", chain, PAD)
    expect("a profile's uinput pad with our phys in its name and phys is foreign", ev, "foreign", "ruya-input", "0600",
           tags_out=("uaccess", "power-switch"), libinput_ignore=True, run=[])


def usb_adapter_checks():
    """RUY-2333: the two models of the Xbox Wireless Adapter lose their configuration; nothing else does."""
    rules = parse(open(os.path.join(RULES, "71-ruya-xbox-adapter.rules"), encoding="utf-8").read())

    def written(vendor, product, action="add", devtype="usb_device"):
        kernel = "1-9" if devtype == "usb_device" else "1-9:1.0"
        ev = Event(action, [{"subsystem": "usb", "kernel": kernel, "devpath": f"/devices/pci0000:00/usb1/{kernel}",
                             "attrs": {"idVendor": vendor, "idProduct": product}}], {"DEVTYPE": devtype})
        ev.run_file(rules)
        return ev.written

    off = {"authorized": "0"}
    for what, want, args in (
            ("the Xbox adapter 045e:02e6 (at plug-in and at the replayed add of a boot)", off, ("045e", "02e6")),
            ("the Xbox adapter 045e:02fe", off, ("045e", "02fe")),
            ("its remove", {}, ("045e", "02e6", "remove")),
            ("an MT7612U Wi-Fi adapter (MediaTek 0e8d:7612)", {}, ("0e8d", "7612")),
            ("an MT7612U Wi-Fi adapter (ASUS 0b05:17eb)", {}, ("0b05", "17eb")),
            ("another maker's 02e6", {}, ("0b05", "02e6")),
            ("a wired Xbox pad (045e:02ea)", {}, ("045e", "02ea")),
            ("the Xbox 360 receiver (045e:0719)", {}, ("045e", "0719")),
            ("an interface", {}, ("045e", "02e6", "add", "usb_interface"))):
        got = written(*args)
        ok(f"{what}: {'unauthorized' if want else 'untouched'}") if got == want else bad(f"{what}: wrote {got}, not {want}")


def main():
    # 1. /dev/uinput: ruya-input's, 0600, no group (ruya-inputd gives the signed-in profile's user its one entry).
    misc = [{"subsystem": "misc", "kernel": "uinput", "devpath": "/devices/virtual/misc/uinput"}]
    ev = evaluate("add", misc, {})
    expect("/dev/uinput is ruya-input's, mode 0600", ev, "", "ruya-input", "0600")
    text = open(os.path.join(RULES, "70-ruya-input.rules"), encoding="utf-8").read()
    uinput = [l for l in parse(text) if ("KERNEL", "==", "uinput") in l]
    ok("/dev/uinput is a static node") if ev.options == ["static_node=uinput"] else bad(f"/dev/uinput's options: {ev.options}")
    ok("the uinput line sets no GROUP") if uinput and not any(k == "GROUP" for k, _, _ in uinput[0]) else bad(
        f"the uinput line: {uinput}")

    # 2. ruya-inputd's own devices (marked): the navigation keyboard keeps uaccess, a virtual pad does not.
    ev = evaluate("add", chain_virtual(12, 3), KBD, {OWN + "input12"})
    expect("the marked navigation keyboard is own and keeps uaccess", ev, "own", "root", None,
           tags_in=("uaccess",))
    ev = evaluate("add", chain_virtual(29, 14, "ruya-input/pad1"), PAD, {OWN + "input29"})
    expect("a marked virtual pad is own: ruya-input's, 0600, no uaccess, no ruya-input setfacl", ev, "own",
           "ruya-input", "0600", tags_out=("uaccess",), run=[])

    # 3. Foreign: parentless and unmarked, whatever its phys.
    for phys, what in (("ruya-input/pad1", "a profile's pad with phys ruya-input/pad1"),
                       ("", "Steam's virtual pad"), ("ruya-input/kbm1", "a profile's keyboard with phys ruya-input/kbm1")):
        env = KBD if "kbm" in phys else PAD
        ev = evaluate("add", chain_virtual(40, 30, phys), env, {OWN + "input12"})
        expect(f"{what} is foreign: ruya-input's, 0600, no uaccess or power-switch, LIBINPUT_IGNORE_DEVICE, no setfacl",
               ev, "foreign", "ruya-input", "0600", tags_out=("uaccess", "power-switch"), libinput_ignore=True, run=[])
    # Another device's marker does not count; a stale marker of another number neither.
    ev = evaluate("add", chain_virtual(41, 31), KBD, {OWN + "input4", TRUSTED + "input4"})
    expect("a device whose number no marker names is foreign", ev, "foreign", "ruya-input", "0600",
           tags_out=("uaccess", "power-switch"), libinput_ignore=True)

    # 4. Foreign at add, own at the next event once the marker is there (an own device is briefly foreign).
    ev = evaluate("add", chain_virtual(42, 32), KBD, set())
    expect("before its marker: foreign at add", ev, "foreign", "ruya-input", "0600", tags_out=("uaccess",),
           libinput_ignore=True)
    ev = evaluate("change", chain_virtual(42, 32), KBD, {OWN + "input42"})
    expect("after its marker: own at the change", ev, "own", "root", None, tags_in=("uaccess",))

    # 5. Root's vouched-for stand-ins are hardware: uaccess, and a pad gets ruya-input's ACL.
    ev = evaluate("add", chain_virtual(43, 33, "vm-check/pad0"), PAD, {TRUSTED + "input43"})
    expect("a pad root vouched for is hardware: uaccess and ruya-input's setfacl", ev, "trusted", "root", None,
           tags_in=("uaccess",), run=[SETFACL])
    ev = evaluate("add", chain_virtual(44, 34), KBD, {TRUSTED + "input44"})
    expect("a keyboard root vouched for keeps uaccess and power-switch", ev, "trusted", "root", None,
           tags_in=("uaccess", "power-switch"))

    # 6. Hardware is unchanged: a USB pad and keyboard.
    ev = evaluate("add", chain_usb(5, 4), PAD)
    expect("a USB pad: uaccess and ruya-input's setfacl, no origin", ev, "", "root", None, tags_in=("uaccess",),
           run=[SETFACL])
    ev = evaluate("add", chain_usb(6, 5, "usbhid"), KBD)
    expect("a USB keyboard: uaccess and power-switch", ev, "", "root", None, tags_in=("uaccess", "power-switch"))
    uhid_checks()
    switch_checks()
    usb_adapter_checks()
    # A uhid device (a Bluetooth LE pad through BlueZ) has a parent: hardware.
    uhid = [
        {"subsystem": "input", "kernel": "event20", "devpath": "/devices/virtual/misc/uhid/0005:045E:0B13.0001/input/input30/event20"},
        {"subsystem": "input", "kernel": "input30", "devpath": "/devices/virtual/misc/uhid/0005:045E:0B13.0001/input/input30",
         "attrs": {"phys": "aa:bb:cc:dd:ee:ff"}},
        {"subsystem": "hid", "kernel": "0005:045E:0B13.0001", "devpath": "/devices/virtual/misc/uhid/0005:045E:0B13.0001",
         "driver": "microsoft"},
    ]
    ev = evaluate("add", uhid, PAD)
    expect("a uhid pad (BLE through BlueZ) is hardware", ev, "", "root", None, tags_in=("uaccess",), run=[SETFACL])

    # 7. No rule trusts a ruya-input/ phys outside the marked branch.
    for f in ("70-ruya-input.rules", "71-ruya-input-pad.rules", "74-ruya-input-acl.rules"):
        lines = parse(open(os.path.join(RULES, f), encoding="utf-8").read())
        loose = [l for l in lines if any(k == "ATTRS{phys}" and "ruya-input" in v for k, _, v in l)
                 and not any(k == "ENV{RUYA_INPUT_ORIGIN}" and op == "==" and v == "own" for k, op, v in l)]
        if f == "70-ruya-input.rules":
            # In 70 the phys line sits under LABEL ruya_input_own: the evaluator proved it above; check its place.
            text = open(os.path.join(RULES, f), encoding="utf-8").read()
            own_at = text.find('LABEL="ruya_input_own"')
            phys_at = text.find('ATTRS{phys}=="ruya-input/pad*"')
            ok(f"{f}: the phys rule is inside the marked branch") if 0 <= own_at < phys_at else bad(
                f"{f}: the phys rule is outside LABEL ruya_input_own")
        else:
            ok(f"{f}: no phys trust outside ENV{{RUYA_INPUT_ORIGIN}}==own") if not loose else bad(f"{f}: {loose}")

    print("ALL PASSED" if not fails else f"{fails} FAILED")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
