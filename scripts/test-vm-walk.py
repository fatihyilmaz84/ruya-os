#!/usr/bin/env python3
"""Host tests of the key walker and the console's state (vm_walk.py, vm_console_state.py, RUY-2308), on stand-ins: a shell
that moves its focus like the Hub and the pages do, and a console whose services are a dictionary. Then the Dell's glass and
Hub checks as a whole, over a stand-in ssh. Run by scripts/test-vm-checks.sh. Prints "    ok   ..." and "    FAIL ..."
lines like that script; exit 1 on a failure."""
import contextlib
import copy
import io
import os
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import vm_console_state as state  # noqa: E402
import vm_walk as walk  # noqa: E402

failed = 0


def check(name, ok, detail=""):
    global failed
    print("    %s %s%s" % ("ok  " if ok else "FAIL", name, "" if ok else ": " + str(detail)))
    failed += 0 if ok else 1


# ---- the focus lines, as ruya-shell 0.0.134 and Qt 6.10 write them
AGENT = " in QQuickDeliveryAgent(root=QQuickRootItem)"
HOME = 'PrimaryButton_QMLTYPE_129(0x1b2, id="play", name="homePlay", parent=0x1b3, geometry=0,0 200x56)'
for line, want in [
    ("qt.quick.focus:     activeFocusItem QQuickItem(nullptr) -> " + HOME + AGENT, ("PrimaryButton", "play", "homePlay")),
    ("qt.quick.focus:     activeFocusItem " + HOME + ' -> HubRow_QMLTYPE_94_QML_99(0x1f, name="quickMenuItem_home", '
     "parent=0x2, geometry=0,0 300x90)" + AGENT, ("HubRow", "", "quickMenuItem_home")),
    ("qt.quick.focus:     activeFocusItem Shell_QMLTYPE_58(0x1, id=\"root\") -> ProfileCard_QMLTYPE_490(0x1b6, parent=0x3, "
     "geometry=0,0 260x320, z=1)" + AGENT, ("ProfileCard", "", "")),
    ("qt.quick.focus:     activeFocusItem remains QQuickItem(nullptr)" + AGENT, ("", "", "")),
    ("qt.quick.focus: Removing active focus item from window's delivery agent", ("", "", "")),
    ("ruya-compositor: focus quickMenuItem_app:org.example.Game", ("", "", "quickMenuItem_app:org.example.Game")),
    ("ruya-compositor: focus app:org.example.Game", ("", "", "app:org.example.Game")),
    ("ruya-compositor: app focus app:x true", None),
    ("qt.quick.focus: QQuickDeliveryAgent(root=QQuickRootItem) focus " + HOME + " in scope QQuickItem(0x1)", None),
]:
    got = walk.parse_focus(line)
    check("focus line: %s" % (want,), got == want if want is None else got is not None and tuple(got) == want, got)
check("an item is matched as a whole, by name, id or type",
      walk.Focus("HubRow", "row", "quickMenuItem_audio").matches("quickMenuItem_.*")
      and not walk.Focus("HubRow", "row", "quickMenuItem_audio").matches("quickMenuItem_a")
      and not walk.Focus("", "", "").matches(".*|"))

# ---- the steps
for bad in ("return", "left", "right", "return@", "enter@x", "page=", "to", "focus=", "up@", "w"):
    try:
        walk.parse_steps(["guide", bad])
        check("the step '%s' is refused" % bad, False, "taken")
    except ValueError:
        check("the step '%s' is refused" % bad, True)
check("a walk with items is read", [s[0] for s in walk.parse_steps(["guide", "w2", "return@x|y", "page=settings", "to=z", "focus=q"])]
      == ["key", "wait", "key", "page", "to", "focus"])


# ---- the walker, over a stand-in shell with its own clock
class Clock:
    now = 1000.0

    def time(self):
        return self.now

    def sleep(self, s):
        self.now += s


class FakeShell:
    """rows: the items Down and Up go through; pages: what RB opens; lag: a key arrives that much later."""

    def __init__(self, clock, rows=(), pages=(), lag=0.0, silent=False):
        self.clock, self.rows, self.pages_, self.lag, self.silent = clock, list(rows), list(pages), lag, silent
        self.at, self.opened, self.keys, self.due = 0, [], [], []

    def settle(self):
        while self.due and self.due[0][0] <= self.clock.time():
            _, key = self.due.pop(0)
            if key in ("down", "up"):
                self.at = max(0, min(len(self.rows) - 1, self.at + (1 if key == "down" else -1)))
            elif key == "rb" and self.pages_:
                self.opened.append((self.clock.time(), self.pages_.pop(0)))

    def press(self, key, hold, gap):
        self.keys.append(key)
        self.due.append((self.clock.time() + self.lag, key))
        self.clock.sleep(hold + gap)

    def focus(self):
        self.settle()
        return None if self.silent else walk.Focus("", "", self.rows[self.at] if self.rows else "")

    def pages(self, since):
        self.settle()
        return [p for t, p in self.opened if t > since]


def walked(words, **shell):
    clock = Clock()
    fake = FakeShell(clock, **shell)
    try:
        walk.Walker(fake, fake, clock=clock).run(walk.parse_steps(words))
        return fake.keys, ""
    except walk.NotRun as e:
        return fake.keys, str(e)


# The fault of 0.0.134: the row the count was made for is another one now.
keys, why = walked(["down", "down", "return@quickMenuItem_switch"], rows=["quickMenuItem_a", "quickMenuItem_b", "quickMenuItem_output"])
check("an Accept on another row is not pressed", keys == ["down", "down"] and "quickMenuItem_output" in why and "return was not pressed" in why, (keys, why))
keys, why = walked(["down", "return@b"], rows=["a", "b"])
check("an Accept on its row is pressed", keys == ["down", "return"] and not why, (keys, why))
keys, why = walked(["down", "return@b"], rows=["a", "b"], lag=3.0)
check("a slow shell is waited for", keys == ["down", "return"] and not why, (keys, why))
keys, why = walked(["right@slider"], rows=["other"])
check("Right on another row is not pressed", keys == [] and "right was not pressed" in why, (keys, why))
keys, why = walked(["return@a"], rows=["a"], silent=True)
check("a shell that does not say its focus gets no Accept", keys == [] and "--focus-log on" in why, (keys, why))
keys, why = walked(["page=settings"], pages=["games", "apps", "media", "store", "settings", "notifications"])
check("the page is reached whatever tabs lie before it", keys == ["rb"] * 5 and not why, (keys, why))
keys, why = walked(["page=settings"], pages=["games"])
check("a page that never opens is NOT RUN", keys == ["rb"] * 2 and "opened no page" in why, (keys, why))
keys, why = walked(["to=category_audio"], rows=["category_a", "category_b", "category_audio", "category_z"])
check("a row is walked to by its name", keys == ["down", "down"] and not why, (keys, why))
keys, why = walked(["to=nowhere"], rows=["a", "b"])
check("a row that is not there is NOT RUN", "was not reached" in why, (keys, why))


# The journal query: without Qt's log only lines since the walk began count, with it all of this shell's run.
class Queried(walk.Shell):
    def __init__(self, qt):
        self.pid, self.since, self.qt, self.asked = "1", 50.0, qt, []

    def says_all(self):
        return self.qt

    def journal(self, pattern, since=None, last=False):
        self.asked.append((since, last))
        return []


for qt, want in ((False, (50.0, True)), (True, (None, True))):
    q = Queried(qt)
    check("the focus is read %s" % ("from the whole run with Qt's log on" if qt else "from this walk on without it"),
          q.focus() is None and q.asked == [want], q.asked)

# ---- the settings file
INI = "[display]\ntheme=dreamglass\neffectsQuality=high\n\n[sound]\ntheme=soft\n[power]\nsaverMinutes=10\n"
check("the settings are read with their sections", {k: v for k, v in state.read_settings(INI).items() if v is not None}
      == {"display/theme": "dreamglass", "display/effectsQuality": "high", "sound/theme": "soft"})
changed = state.write_settings(INI, {"display/theme": "daylight", "sound/theme": None, "display/wallpaper": "a.jpg", "hub/pauseGames": "false"})
check("only the asked settings change", changed == "[display]\ntheme=daylight\neffectsQuality=high\nwallpaper=a.jpg\n\n[sound]\n[power]\nsaverMinutes=10\n\n[hub]\npauseGames=false\n", repr(changed))

# ---- the state of a stand-in console
FOUND = {"output": "pci:speaker", "saved_output": "pci:speaker", "volume": 40, "muted": False, "channels": {"ui": 80, "media": 100},
         "ui_scale": 125, "settings": {"display/theme": "dreamglass"}, "profile": "p1", "apps": []}


class Console:
    def __init__(self, pin="", deaf=()):
        self.now, self.pin, self.deaf, self.log = copy.deepcopy(FOUND), pin, deaf, []
        self.trial = None                                    # the output before a change nobody has kept

    def bus(self, verb, service, path, iface, *args):
        name, rest = args[0], args[2:]
        self.log.append(name)
        n = self.now
        if name in self.deaf:
            return ["failed"]
        if name == "SetOutput":
            if rest[0] == n["output"]:
                n["saved_output"] = rest[0]
            else:
                self.trial, n["output"] = n["output"], rest[0]
            n["volume"], n["muted"] = 40, False
        elif name == "KeepOutput" and self.trial:
            self.trial, n["saved_output"] = None, n["output"]
        elif name == "ResetOutputChoice":
            n["saved_output"], n["output"] = "", "pci:speaker"
        elif name == "MasterVolume":
            n["volume"] = rest[0]
        elif name == "Muted":
            n["muted"] = rest[0] == "true"
        elif name == "SetChannelVolume":
            n["channels"][rest[0]] = rest[1]
        elif name == "SetUiScale":
            n["ui_scale"] = rest[0]
        elif name == "Lock":
            n["profile"] = ""
        elif name == "ListProfiles":
            return [[{"has_pin": {"type": "b", "data": bool(self.pin)}, "id": {"type": "s", "data": "p1"}}]]
        elif name == "SwitchTo" and rest[1] == self.pin:
            n["profile"] = rest[0]
        elif name == "Stop":
            n["apps"].remove(rest[0])
        return ["ok"]


def restored(change, console=None, was=FOUND, ignore=(), pin=""):
    console = console or Console()
    console.now.update(copy.deepcopy(change))
    out = io.StringIO()
    keep = state.bus, state.read
    state.bus, state.read = console.bus, lambda: copy.deepcopy(console.now)
    os.environ["RUYA_PIN"] = pin
    try:
        with contextlib.redirect_stdout(out):
            ok = state.restore(was, ignore, wait=0)
        if console.trial:                                    # its time runs out after the restore
            console.now["output"] = console.trial
    finally:
        state.bus, state.read = keep
        del os.environ["RUYA_PIN"]
    return ok, console, out.getvalue()


ok, c, out = restored({})
check("an unchanged console is left alone", ok and c.log == [] and "as it was found" in out, (c.log, out))
ok, c, out = restored({"output": "pci:hdmi", "saved_output": "pci:hdmi", "volume": 90, "muted": True})
check("the sound output is put back, then its volume and mute", ok and c.now == FOUND and "PUT BACK: output to pci:speaker (the check had made it pci:hdmi)" in out, (c.now, out))
ok, c, out = restored({"volume": 0, "muted": True, "channels": {"ui": 80, "media": 0}, "ui_scale": 200, "apps": ["ruya-app-x.service"]})
check("volume, mute, channels, UI scale and a left app are put back", ok and c.now == FOUND, (c.now, out))
ok, c, out = restored({"output": "pci:hdmi"}, Console(deaf=("SetOutput",)))
check("an output that stays different fails, by name", not ok and "LEFT DIFFERENT: output was pci:speaker, is pci:hdmi" in out, out)
ok, c, out = restored({"profile": ""}, Console(pin="1234"), pin="1234")
check("a profile with a PIN is signed in again with RUYA_PIN", ok and c.now["profile"] == "p1", out)
ok, c, out = restored({"profile": ""}, Console(pin="1234"))
check("without RUYA_PIN no wrong PIN is tried, and it fails", not ok and "SwitchTo" not in c.log and "RUYA_PIN is not set" in out, (c.log, out))
ok, c, out = restored({"profile": "p1"}, was=dict(FOUND, profile=""))
check("a console found locked is locked again", ok and c.log == ["Lock"], (c.log, out))
ok, c, out = restored({}, was=dict(FOUND, apps=["ruya-app-game.service"]))
check("an app that is gone is a difference", not ok and "LEFT DIFFERENT: apps" in out, out)
ok, c, out = restored({"profile": ""}, ignore=("profile",))
check("an ignored key is not touched", ok and c.log == [], (c.log, out))


# ---- the Dell's scripts as a whole: `ssh` is a stand-in that notes every remote command and answers a few of them
SSH = r'''#!/usr/bin/env python3
import os, re, sys
d = os.environ["FAKE_DELL"]
cmd = sys.argv[-1]
body = sys.stdin.read() if re.search(r"cat > |bash -s", cmd) else ""
with open(d + "/log", "a") as f:
    f.write(cmd.replace("\n", " ") + "\n")
stop = os.environ.get("FAKE_STOP", "")
if "vm-inject-key.py" in cmd and stop and stop in cmd:
    print("NOT RUN: the focus is on 'quickMenuItem_output'"); sys.exit(2)
if "vm_console_state.py restore" in cmd:
    print("restored"); sys.exit(int(os.environ.get("FAKE_BACK", "0")))
if "vm_console_state.py save" in cmd:
    sys.exit(int(os.environ.get("FAKE_SAVE", "0")))
if "ActiveProfile" in cmd: print('s "p1"')
elif "ListProfiles" in cmd: print('{"type":"aa{sv}","data":[[{"has_pin":{"type":"b","data":%s},"id":{"type":"s","data":"p1"},"name":{"type":"s","data":"One"}}]]}' % os.environ.get("FAKE_PIN", "false"))
elif "VerifyPin" in cmd: print('suu "%s" 0 0' % ("ok" if "1234" in cmd else "wrong-pin"))
elif "Launch ss" in cmd: print('ss "ok" "ruya-app-x.service"')
elif "step.py /var" in cmd: print(1)
elif "drm-client-id" in cmd: print(0)
elif "bash -s" in cmd: print("10 10 5 50")
elif "date +%s" in cmd: print(1000)
'''


def dell(script, **env):
    with tempfile.TemporaryDirectory() as d:
        for name, text in (("ssh", SSH), ("scp", "#!/bin/sh\n"), ("sleep", "#!/bin/sh\n")):
            with open(os.path.join(d, name), "w", newline="\n") as f:
                f.write(text)
            os.chmod(os.path.join(d, name), 0o755)
        full = dict(os.environ, PATH=d + ":" + os.environ["PATH"], FAKE_DELL=d, HOME=d, **env)
        full.pop("RUYA_PIN", None)
        full.update({k: v for k, v in env.items() if k == "RUYA_PIN"})
        out = subprocess.run(["bash", os.path.join(here, script), "fake", os.path.join(d, "out")], capture_output=True, text=True, env=full)
        with open(os.path.join(d, "log")) as f:
            return out.returncode, out.stdout + out.stderr, f.read().splitlines()


def order(log, *words):
    """The words appear in the log in this order."""
    i = 0
    for w in words:
        while i < len(log) and w not in log[i]:
            i += 1
        if i == len(log):
            return False
        i += 1
    return True


GLASS, HUB = "dell-glass-check.sh", "dell-hub-check.sh"
rc, out, log = dell(GLASS)
check("glass: a good run passes and puts the console back", rc == 0 and "DELL GLASS CHECK PASS" in out
      and order(log, "vm_console_state.py save", "--focus-log on", "page=settings", "Lock", "focus=ProfileCard", "--focus-log off",
                "vm_console_state.py restore", "rm -rf /var/tmp/ruya-walk"), (rc, out, log))
check("glass: the walk has no Accept", not any("return" in l for l in log if "vm-inject-key.py" in l), log)
rc, out, log = dell(GLASS, FAKE_STOP="page=settings")
check("glass: another page is NOT RUN, and the console is put back", rc == 2 and "DELL GLASS CHECK NOT RUN: step 3" in out and "PASS\n" not in out
      and order(log, "page=settings", "--focus-log off", "vm_console_state.py restore") and not any(" Lock" in l for l in log), (rc, out))
rc, out, log = dell(GLASS, FAKE_BACK="1")
check("glass: a console that stays different is a FAIL", rc == 1 and "FAIL: the console is not as it was found" in out and "DELL GLASS CHECK FAIL" in out, (rc, out))
rc, out, log = dell(GLASS, FAKE_BACK="255")
check("glass: a lost ssh keeps the state on the console, and says so", rc == 1 and "found.json there has the state" in out and not order(log, "restore", "rm -rf /var/tmp/ruya-walk"), (rc, out))
rc, out, log = dell(GLASS, FAKE_SAVE="2")
check("glass: a running app is NOT RUN before any key", rc == 2 and not any("vm-inject-key.py --focus" in l for l in log), (rc, out, log))
rc, out, log = dell(GLASS, FAKE_PIN="true")
check("glass: a profile with a PIN and no RUYA_PIN is NOT RUN before any key", rc == 2 and "set RUYA_PIN" in out and not any("vm_console_state" in l for l in log), (rc, out))
rc, out, log = dell(GLASS, FAKE_PIN="true", RUYA_PIN="1234")
check("glass: with the right RUYA_PIN it runs, and signs in with it", rc == 0 and any("RUYA_PIN=1234 python3" in l for l in log), (rc, out))
rc, out, log = dell(HUB, RUYA_HUB_NOFPS="1", FAKE_STOP="return@")
check("hub: an Accept that is not on the game's row is NOT RUN, and the console is put back", rc == 2 and "NOT RUN: step 2b" in out
      and order(log, "return@quickMenuItem_app:", "shell.conf.bak", "vm_console_state.py restore"), (rc, out))
check("hub: every Accept names the game's row", all("return@quickMenuItem_app:" in l for l in log if "vm-inject-key.py" in l and "return" in l), log)

sys.exit(1 if failed else 0)
