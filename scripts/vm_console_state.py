#!/usr/bin/env python3
"""What a check must leave as it found it (RUY-2308): a console's sound, look, signed-in profile and running apps.

Run as root on the console, before the first key and at every end of the check, an aborted one included:
  vm_console_state.py save <file> [--idle]              writes the state; --idle: NOT RUN while an app is running (the
                                                        check would stop it, and nobody can put a game back)
  vm_console_state.py restore <file> [--ignore a,b]     puts back what differs, reads again, and says so. Exit 1 when
                                                        something stays different, or cannot be read.
RUYA_PIN in the environment signs a profile with a PIN in again. Without it such a profile stays signed out, which is
a difference. The keys of the state (for --ignore): output, saved_output, volume, muted, channels, ui_scale, settings,
profile, apps.
"""
import json
import os
import subprocess
import sys
import time

CONF = "/var/lib/ruya-shell/.config/ruyaos/shell.conf"
# What a key on the wrong row can change in the shell's own settings, "section/key" of shell.conf.
SETTINGS = ["display/theme", "display/effectsQuality", "display/wallpaper", "sound/theme", "sound/ambient", "hub/pauseGames"]
COMPOSITOR = "ruya-compositor@tty1"
DEVICES = ("org.ruyaos.Devices1", "/org/ruyaos/Devices1")
AUDIO, DISPLAY = "org.ruyaos.Devices1.Audio", "org.ruyaos.Devices1.Display"
PROFILES = ("org.ruyaos.Profiles1", "/org/ruyaos/Profiles1", "org.ruyaos.Profiles1")
SESSION = ("org.ruyaos.Session1", "/org/ruyaos/Session1", "org.ruyaos.Session1")
# In the order they are put back: the volume and the mute are the output's, so the output comes first.
ORDER = ["apps", "settings", "profile", "saved_output", "output", "volume", "muted", "channels", "ui_scale"]


class Unreadable(Exception):
    pass


def bus(*args):
    """The answer of a busctl call as Python values, without the type wrappers."""
    out = subprocess.run(["busctl", "--system", "--json=short"] + [str(a) for a in args], capture_output=True, text=True)
    if out.returncode != 0:
        raise Unreadable("%s: %s" % (" ".join(str(a) for a in args[:5]), out.stderr.strip() or "failed"))

    def plain(v):
        if isinstance(v, dict):
            return plain(v["data"]) if set(v) == {"type", "data"} else {k: plain(x) for k, x in v.items()}
        return [plain(x) for x in v] if isinstance(v, list) else v
    return plain(json.loads(out.stdout)["data"]) if out.stdout.strip() else None


def call(where, method, *args):
    return bus("call", *where, method, *args)


def prop(where, name):
    return bus("get-property", *where, name)


def read_settings(text):
    """{"section/key": value} of SETTINGS in an ini text; a key that is not there is None."""
    found, section = dict.fromkeys(SETTINGS), ""
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("[") and line.endswith("]"):
            section = line[1:-1]
        elif "=" in line:
            key, value = line.split("=", 1)
            if section + "/" + key.strip() in found:
                found[section + "/" + key.strip()] = value.strip()
    return found


def write_settings(text, wanted):
    """The ini text with the keys of `wanted` set (None: taken out), every other line as it was."""
    left, out, section = {k: v for k, v in wanted.items() if v is not None}, [], ""

    def rest_of(name):
        for full in [k for k in left if k.rsplit("/", 1)[0] == name]:
            out.append("%s=%s" % (full.rsplit("/", 1)[1], left.pop(full)))
    for line in text.splitlines():
        bare = line.strip()
        if bare.startswith("[") and bare.endswith("]"):
            blank = []
            while out and not out[-1].strip():
                blank.append(out.pop())
            rest_of(section)
            out += blank
            section = bare[1:-1]
        elif "=" in bare:
            full = section + "/" + bare.split("=", 1)[0].strip()
            if full in wanted:
                if full in left:
                    out.append("%s=%s" % (full.rsplit("/", 1)[1], left.pop(full)))
                continue
        out.append(line)
    rest_of(section)
    for name in sorted({k.rsplit("/", 1)[0] for k in left}):
        out += ["", "[%s]" % name]
        rest_of(name)
    return "\n".join(out) + "\n"


def conf_text():
    try:
        with open(CONF, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return ""


def read():
    audio = DEVICES + (AUDIO,)
    outputs = call(audio, "ListOutputs")[0]
    return {
        "output": next((o["id"] for o in outputs if o["is_default"]), ""),
        "saved_output": next((o["id"] for o in outputs if o["is_saved"]), ""),
        "volume": prop(audio, "MasterVolume"),
        "muted": prop(audio, "Muted"),
        "channels": prop(audio, "ChannelVolumes"),
        "ui_scale": prop(DEVICES + (DISPLAY,), "UiScale"),
        "settings": read_settings(conf_text()),
        "profile": prop(PROFILES, "ActiveProfile"),
        "apps": sorted(a["instance"] for a in call(SESSION, "ListRunning")[0]),
    }


def choose_output(output):
    """An output chosen for good: without the KeepOutput the service goes back by itself (RUY-1626)."""
    audio = DEVICES + (AUDIO,)
    call(audio, "SetOutput", "s", output)
    call(audio, "KeepOutput")                                # "no-pending" when it was in use already


def put_back(key, was, now):
    """One difference put back; what comes of it is read again by the caller."""
    audio = DEVICES + (AUDIO,)
    if key == "apps":
        for instance in set(now) - set(was):
            call(SESSION, "Stop", "s", instance)
    elif key == "settings":
        # A running shell holds its settings and would write them back over the file.
        subprocess.run(["systemctl", "stop", COMPOSITOR], check=True)
        try:
            text = write_settings(conf_text(), {k: v for k, v in was.items() if now[k] != v})
            with open(CONF, "r+", encoding="utf-8") as f:    # in place: the owner and the mode stay
                f.truncate()
                f.write(text)
        finally:
            subprocess.run(["systemctl", "start", COMPOSITOR], check=True)
    elif key == "profile":
        if not was:
            call(PROFILES, "Lock")
            return
        has_pin = {p["id"]["data"]: p["has_pin"]["data"] for p in call(PROFILES, "ListProfiles")[0]}.get(was, False)
        pin = os.environ.get("RUYA_PIN", "") if has_pin else ""
        if has_pin and not pin:                              # an empty PIN would only count as a wrong one
            print("the profile %s has a PIN and RUYA_PIN is not set" % was)
            return
        call(PROFILES, "SwitchTo", "ss", was, pin)
    elif key == "saved_output":
        choose_output(was) if was else call(audio, "ResetOutputChoice")
    elif key == "output":
        if was:
            choose_output(was)
    elif key == "volume":
        bus("set-property", *audio, "MasterVolume", "u", was)
    elif key == "muted":
        bus("set-property", *audio, "Muted", "b", "true" if was else "false")
    elif key == "channels":
        for channel, value in was.items():
            if now.get(channel) != value:
                call(audio, "SetChannelVolume", "su", channel, value)
    elif key == "ui_scale":
        call(DEVICES + (DISPLAY,), "SetUiScale", "u", was)


def differences(was, now, ignore=()):
    return [k for k in ORDER if k not in ignore and was[k] != now[k]]


def show(value):
    return json.dumps(value) if not isinstance(value, str) else value or "none"


def restore(was, ignore=(), wait=15):
    """Puts the differences back. True when nothing stays different."""
    first = read()
    changed = differences(was, first, ignore)
    if not changed:
        print("the console is as it was found")
        return True
    for key in ORDER:                                        # read again each time: one may have brought another back
        now = read()
        if key in differences(was, now, ignore):
            try:
                put_back(key, was[key], now[key])
            except (Unreadable, OSError, subprocess.CalledProcessError) as e:
                print("%s: %s" % (key, e))
    end = time.time() + wait                                 # an app takes a while to stop, a sink to come up
    while True:
        now = read()
        left = differences(was, now, ignore)
        if not left or time.time() >= end:
            break
        time.sleep(1)
    for key in sorted(set(changed) | set(left), key=ORDER.index):
        if key in left:
            print("LEFT DIFFERENT: %s was %s, is %s" % (key, show(was[key]), show(now[key])))
        else:
            print("PUT BACK: %s to %s (the check had made it %s)" % (key, show(was[key]), show(first[key])))
    return not left


def main(argv):
    if len(argv) < 2 or argv[0] not in ("save", "restore"):
        print(__doc__.strip())
        return 2
    path, rest = argv[1], argv[2:]
    try:
        if argv[0] == "save":
            state = read()
            if "--idle" in rest and state["apps"]:
                print("NOT RUN: %s is running and this check would stop it: close it first" % ", ".join(state["apps"]))
                return 2
            with open(path, "w", encoding="utf-8") as f:
                json.dump(state, f)
            print("as found: " + ", ".join("%s %s" % (k, show(state[k])) for k in ("output", "volume", "muted", "ui_scale", "profile")))
            return 0
        ignore = rest[rest.index("--ignore") + 1].split(",") if "--ignore" in rest else ()
        with open(path, encoding="utf-8") as f:
            was = json.load(f)
        return 0 if restore(was, ignore) else 1
    except (Unreadable, OSError) as e:
        print("%s: the console's state cannot be read: %s" % ("NOT RUN" if argv[0] == "save" else "LEFT UNKNOWN", e))
        return 2 if argv[0] == "save" else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
