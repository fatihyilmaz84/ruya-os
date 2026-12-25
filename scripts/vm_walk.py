"""Presses keys on a console only where the focus is known (RUY-2308): the one key walker of the VM and Dell checks.

A walk by a fixed number of keys ends on another row as soon as a screen changes, and an Accept there can change a setting
of the console (on 0.0.134 the Hub's sound output was the row under it). So a walk is a list of steps, and the keys that
change something (Accept, and Left/Right, which change the value of a settings row) must name the item they expect the
focus on. When it is somewhere else nothing is pressed and the walk stops: NotRun.
vm-inject-key.py is the command line of it.

Steps:
  <key>[@<item>]   press the key; with @ only while the focus is on the item. return, left and right need it.
  focus=<item>     only look: the focus must be on the item.
  page=<key>       RB until the shell opened that page (its "page-open <key>" line). Start on Home, which writes none.
  to=<item>        Down until the focus is on the item.
  w<seconds>       wait.
<item> is a regular expression that must match the whole objectName, QML id or type of the focused item.

Where the focus is, in the shell's own journal:
  - Qt says it on every change with its logging category qt.quick.focus ("activeFocusItem A -> B"). focus_log(True)
    restarts the shell with it switched on, for that one run of the shell.
  - Without it the shell's compositor says it only while an app is open ("ruya-compositor: focus <objectName>"). Nothing
    tells when the app left the front, so such a line counts only when it is not older than `since`.
"""
import collections
import fcntl
import os
import re
import struct
import subprocess
import time

import vm_uinput_trust  # root vouches for its keyboard (RUY-1063)

# menu is KEY_COMPOSE, which xkb turns into Qt.Key_Menu (RUY-583); guide is KEY_HOMEPAGE, the controller's Guide.
KEYS = {"guide": 172, "menu": 127, "home": 102, "meta": 125, "back": 1, "up": 103, "left": 105, "right": 106,
        "down": 108, "return": 28, "lb": 104, "rb": 109}
GUARDED = ("return", "left", "right")
MAX_PAGES = 10
MAX_ROWS = 40

COMPOSITOR = "ruya-compositor@tty1"
DROP_IN = "/run/systemd/system/%s.service.d/focus-log.conf" % COMPOSITOR
FOCUS_RULE = "qt.quick.focus.debug=true"

QT_LINE = re.compile(r"activeFocusItem (?:.* -> |remains )(.*) in QQuickDeliveryAgent\(")
QT_NONE = "Removing active focus item"
SHELL_LINE = re.compile(r"ruya-compositor: focus (.*)$")
FOCUS_GREP = "activeFocusItem|%s|ruya-compositor: focus " % QT_NONE
PAGE_LINE = re.compile(r"ruya-shell: page-open (\S+) create=")


class NotRun(Exception):
    """The console is not where the walk expects it. The key in question was not pressed."""


class Focus(collections.namedtuple("Focus", "type id name")):
    def matches(self, item):
        return any(part and re.fullmatch(item, part) for part in self)

    def __str__(self):
        return self.name or self.id or self.type or "nothing"


def parse_focus(line):
    """The Focus a journal line tells, None when it tells none."""
    m = QT_LINE.search(line)
    if m:
        item = m.group(1)
        # HubRow_QMLTYPE_94_QML_99(0x1f, id="row", name="quickMenuItem_resume", parent=...)
        kind = re.sub(r"_QML(TYPE)?_\d+", "", item.split("(", 1)[0])
        ident = re.search(r'\bid="([^"]*)"', item)
        name = re.search(r'\bname="((?:[^"\\]|\\.)*)"', item)
        if "(nullptr)" in item:
            return Focus("", "", "")
        return Focus(kind, ident.group(1) if ident else "", name.group(1) if name else "")
    if QT_NONE in line:
        return Focus("", "", "")
    m = SHELL_LINE.search(line)
    return Focus("", "", m.group(1).strip()) if m else None


def parse_steps(words):
    """[(verb, argument, item)] of a walk; ValueError for a step that does not exist or lacks its item."""
    steps = []
    for word in words:
        verb, eq, arg = word.partition("=")
        if eq and verb in ("focus", "page", "to") and arg:
            if verb != "page":
                re.compile(arg)
            steps.append((verb, arg, ""))
            continue
        if re.fullmatch(r"w\d+(\.\d+)?", word):
            steps.append(("wait", float(word[1:]), ""))
            continue
        key, at, item = word.partition("@")
        if key not in KEYS:
            raise ValueError("no such step: %s" % word)
        if (key in GUARDED or at) and not item:
            raise ValueError("'%s' can change a setting: say where the focus must be, %s@<item>" % (key, key))
        re.compile(item)
        steps.append(("key", key, item))
    return steps


class Shell:
    """The running shell, as its journal and its environment show it."""

    def __init__(self, since=None):
        out = subprocess.run(["pgrep", "-o", "-x", "ruya-shell"], capture_output=True, text=True).stdout.split()
        if not out:
            raise NotRun("ruya-shell is not running")
        self.pid = out[0]
        self.since = time.time() if since is None else since

    def says_all(self):
        """Qt's focus category is on: every change of the focus is in the journal."""
        with open("/proc/%s/environ" % self.pid, "rb") as f:
            return FOCUS_RULE.encode() in f.read()

    def journal(self, pattern, since=None, last=False):
        cmd = ["journalctl", "-b", "-q", "-o", "cat", "--no-pager", "_PID=" + self.pid, "--case-sensitive=true", "-g", pattern]
        if since is not None:
            cmd += ["--since", "@%.3f" % since]
        if last:
            cmd += ["-r", "-n", "1"]
        return subprocess.run(cmd, capture_output=True, text=True).stdout.splitlines()

    def focus(self):
        lines = self.journal(FOCUS_GREP, None if self.says_all() else self.since, last=True)
        return parse_focus(lines[0]) if lines else None

    def pages(self, since):
        return [m.group(1) for m in map(PAGE_LINE.search, self.journal("ruya-shell: page-open ", since))
                if m and m.group(1) != "hub"]


class Keyboard:
    """A throw-away uinput keyboard: the shell sees the key events ruya-inputd would send."""

    def __init__(self, name=b"ruya-check-keyboard"):
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, 0x40045564, 1)                 # UI_SET_EVBIT, EV_KEY
        for code in KEYS.values():
            fcntl.ioctl(self.fd, 0x40045565, code)          # UI_SET_KEYBIT
        fcntl.ioctl(self.fd, 0x405C5503,                    # UI_DEV_SETUP
                    struct.pack("HHHH80sI", 0x03, 0x1209, 0x0001, 1, name.ljust(80, b"\0"), 0))
        fcntl.ioctl(self.fd, 0x5501)                        # UI_DEV_CREATE
        self.trusted = vm_uinput_trust.trust(self.fd)
        time.sleep(1.5)                                     # let the shell's libinput adopt the new device

    def _send(self, code, value):
        os.write(self.fd, struct.pack("llHHi", 0, 0, 1, code, value))
        os.write(self.fd, struct.pack("llHHi", 0, 0, 0, 0, 0))

    def press(self, key, hold=0.1, gap=0.4):
        self._send(KEYS[key], 1)
        time.sleep(hold)
        self._send(KEYS[key], 0)
        time.sleep(gap)

    def close(self):
        vm_uinput_trust.untrust(self.trusted)
        fcntl.ioctl(self.fd, 0x5502)                        # UI_DEV_DESTROY
        os.close(self.fd)


class Walker:
    def __init__(self, shell, keyboard, hold=0.1, gap=0.4, clock=time):
        self.shell, self.keyboard, self.hold, self.gap, self.clock = shell, keyboard, hold, gap, clock

    def look(self, item, seconds):
        """(is the focus on the item, the last focus seen). Two looks in a row must agree: a key may still be on its way."""
        end = self.clock.time() + seconds
        hits = 0
        while True:
            at = self.shell.focus()
            hits = hits + 1 if at is not None and at.matches(item) else 0
            if hits == 2:
                return True, at
            if self.clock.time() >= end and not hits:
                return False, at
            self.clock.sleep(0.2)

    def expect(self, item, before="", seconds=5):
        there, at = self.look(item, seconds)
        if there:
            return
        if at is None:
            raise NotRun("the shell does not say where the focus is (no app is open since the walk began, and its focus "
                         "log is off: vm-inject-key.py --focus-log on)%s" % before)
        raise NotRun("the focus is on '%s', not on '%s'%s" % (at, item, before))

    def page(self, key):
        """RB until the page is open. A page writes its line once it has settled; one that is passed too fast writes none."""
        seen = []
        while len(seen) < MAX_PAGES:
            since = self.clock.time()
            self.keyboard.press("rb", self.hold, self.gap)
            end = since + 15
            pages = []
            while not pages and self.clock.time() < end:
                self.clock.sleep(0.3)
                pages = self.shell.pages(since)
            if not pages:
                raise NotRun("RB opened no page on the way to '%s' (seen: %s)" % (key, " ".join(seen) or "none"))
            seen += pages
            if pages[-1] == key:
                return
        raise NotRun("no page '%s' after %d times RB (seen: %s)" % (key, MAX_PAGES, " ".join(seen)))

    def to(self, item):
        at = None
        for _ in range(MAX_ROWS):
            there, at = self.look(item, 0.6)
            if there:
                return
            self.keyboard.press("down", self.hold, self.gap)
        raise NotRun("'%s' was not reached with Down (the focus is on '%s')" % (item, at if at else "an unknown item"))

    def run(self, steps):
        for verb, arg, item in steps:
            if verb == "wait":
                self.clock.sleep(arg)
            elif verb == "focus":
                self.expect(arg)
            elif verb == "page":
                self.page(arg)
            elif verb == "to":
                self.to(arg)
            else:
                if item:
                    self.expect(item, ": %s was not pressed" % arg)
                self.keyboard.press(arg, self.hold, self.gap)


def focus_log(on, seconds=90):
    """Restarts the shell so that Qt logs every change of the focus, or without that. The switch is taken away as soon as
    the shell has started with it: nothing is left for a later restart, however the caller ends."""
    def systemctl(*args):
        subprocess.run(["systemctl"] + list(args), check=True)

    if on:
        os.makedirs(os.path.dirname(DROP_IN), exist_ok=True)
        with open(DROP_IN, "w") as f:
            f.write("[Service]\nEnvironment=QT_LOGGING_RULES=%s\n" % FOCUS_RULE)
    try:
        systemctl("daemon-reload")
        systemctl("restart", COMPOSITOR)
        end = time.time() + seconds
        while time.time() < end:
            try:
                shell = Shell()
                if shell.says_all() == on and (not on or shell.focus() is not None):
                    return
            except (NotRun, OSError):
                pass                                        # not started yet, or gone between two looks
            time.sleep(1)
        raise NotRun("the shell did not come back with its focus log %s in %d s" % ("on" if on else "off", seconds))
    finally:
        if on:
            os.unlink(DROP_IN)
            try:
                os.rmdir(os.path.dirname(DROP_IN))
            except OSError:
                pass                                        # another check's drop-in is there
            systemctl("daemon-reload")
