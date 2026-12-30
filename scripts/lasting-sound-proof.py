#!/usr/bin/env python3
"""ADR-074's proof (RUY-2535): does a game keep its sound when the output goes and comes back, with a real PipeWire?

  python3 lasting-sound-proof.py [--only=cases,rights,profiles,silent,latency] [--repeat=N] [today] [adr-074]

Linux, as root, in a container: it makes three users, the console (runs PipeWire, WirePlumber and the profiles' sound
servers through with-sound-server.sh) and two profiles (run the games; they reach only their own server's socket, as on
the console). Outputs are null sinks. Every run is done with today's shipped configuration and with the files of
scripts/lasting-sound. "Sound arrives" is always a tone found in a recording of the output's monitor, never a state.
Needs pipewire, pipewire-utils, wireplumber, pipewire-pulseaudio, pulseaudio-utils, acl, SDL3 and SDL2; RUYA_SDL2 and
RUYA_SDL3 name another library file. Prints one line per case, then "PROOF PASSED" or what failed (exit 1).
"""
import array
import ctypes
import json
import math
import os
import pwd
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
RATE = 48000
HEARD = 0.02            # amplitude (1.0 is full scale); the clients play at 0.25, silence measures below 0.001
CONSOLE, PLAYERS = "ruya-shell", {"ada": "ruya-ada", "sam": "ruya-sam"}


# ---- the game: a client that plays a tone until it is stopped, as `lasting-sound-proof.py --client=3 660`

class Spec3(ctypes.Structure):
    _fields_ = [("format", ctypes.c_int), ("channels", ctypes.c_int), ("freq", ctypes.c_int)]


class Spec2(ctypes.Structure):
    _fields_ = [("freq", ctypes.c_int), ("format", ctypes.c_uint16), ("channels", ctypes.c_uint8),
                ("silence", ctypes.c_uint8), ("samples", ctypes.c_uint16), ("padding", ctypes.c_uint16),
                ("size", ctypes.c_uint32), ("callback", ctypes.c_void_p), ("userdata", ctypes.c_void_p)]


def client(sdl, tone):
    """Keeps 100 ms queued in SDL and prints how many frames SDL has taken, 20 times a second."""
    lib = ctypes.CDLL(os.environ.get("RUYA_SDL%d" % sdl, "libSDL3.so.0" if sdl == 3 else "libSDL2-2.0.so.0"))
    lib.SDL_GetError.restype = ctypes.c_char_p
    rate, audio, s16 = 32040, 0x10, 0x8010      # the rate of the game of RUY-2533
    if sdl == 3:
        lib.SDL_OpenAudioDeviceStream.restype = ctypes.c_void_p
        lib.SDL_OpenAudioDeviceStream.argtypes = [ctypes.c_uint32, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
        for f in ("SDL_ResumeAudioStreamDevice", "SDL_GetAudioStreamQueued"):
            getattr(lib, f).argtypes = [ctypes.c_void_p]
        lib.SDL_PutAudioStreamData.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int]
        lib.SDL_Init.restype = ctypes.c_bool
        version = lib.SDL_GetVersion()
        version = "%d.%d.%d" % (version // 1000000, version // 1000 % 1000, version % 1000)
        lib.SDL_SetHint(b"SDL_AUDIO_DEVICE_SAMPLE_FRAMES", b"512")
        ok = lib.SDL_Init(audio)
        dev = lib.SDL_OpenAudioDeviceStream(0xFFFFFFFF, ctypes.byref(Spec3(s16, 2, rate)), None, None) if ok else None
        if dev:
            lib.SDL_ResumeAudioStreamDevice(dev)
        put = lambda data: lib.SDL_PutAudioStreamData(dev, data, len(data))
        queued = lambda: lib.SDL_GetAudioStreamQueued(dev)
    else:
        v = (ctypes.c_uint8 * 3)()
        lib.SDL_GetVersion(v)
        version = "%d.%d.%d" % tuple(v)
        lib.SDL_GetQueuedAudioSize.restype = ctypes.c_uint32
        dev = 0
        if lib.SDL_Init(audio) == 0:
            dev = lib.SDL_OpenAudioDevice(None, 0, ctypes.byref(Spec2(rate, s16, 2, 0, 512, 0, 0, None, None)), None, 0)
        if dev:
            lib.SDL_PauseAudioDevice(dev, 0)
        put = lambda data: lib.SDL_QueueAudio(dev, data, len(data))
        queued = lambda: lib.SDL_GetQueuedAudioSize(dev)
    if not dev:
        sys.exit("SDL%d: %s" % (sdl, lib.SDL_GetError().decode()))
    driver = lib.SDL_GetCurrentAudioDriver
    driver.restype = ctypes.c_char_p
    print("sdl %s %s" % (version, driver().decode()), flush=True)
    given = 0
    while True:
        lib.SDL_PumpEvents()
        while queued() < rate // 10 * 4:
            put(tone_bytes(tone, rate, given, rate // 50))
            given += rate // 50
        print("frames %d %.3f" % (given - queued() // 4, time.monotonic()), flush=True)
        time.sleep(0.05)


def asker(wish, target, tone):
    """What pactl cannot ask. "move": a game asks for its own playing stream to be moved to `target` (only a client itself
    sees its streams). "kill": it asks the server to end the stream with the number `target`."""
    lib = ctypes.CDLL("libpulse.so.0")
    for f in ("pa_mainloop_new", "pa_mainloop_get_api", "pa_context_new_with_proplist", "pa_context_new", "pa_stream_new",
              "pa_context_move_sink_input_by_name", "pa_context_move_sink_input_by_index", "pa_context_kill_sink_input"):
        getattr(lib, f).restype = ctypes.c_void_p
    lib.pa_stream_writable_size.restype = ctypes.c_size_t
    spec = (ctypes.c_uint32 * 3)(3, RATE, 2)            # pa_sample_spec: s16le, the rate, a byte of channels
    loop = ctypes.c_void_p(lib.pa_mainloop_new())
    turn = lambda: lib.pa_mainloop_iterate(loop, 0, None)
    context = ctypes.c_void_p(lib.pa_context_new(ctypes.c_void_p(lib.pa_mainloop_get_api(loop)), b"mover"))
    lib.pa_context_connect(context, None, 0, None)
    while lib.pa_context_get_state(context) != 4:       # PA_CONTEXT_READY
        turn()
        time.sleep(0.001)
    answer = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p)(
        lambda _c, ok, _u: print("asked, answer %d" % ok, flush=True))
    if wish == "kill":
        lib.pa_context_kill_sink_input(context, int(target), answer, None)
        while True:
            turn()
            time.sleep(0.002)
    stream = ctypes.c_void_p(lib.pa_stream_new(context, b"tone", spec, None))
    lib.pa_stream_connect_playback(stream, None, None, 0, None, None)
    while lib.pa_stream_get_state(stream) != 2:         # PA_STREAM_READY
        turn()
        time.sleep(0.001)
    given, moved = 0, False
    while True:
        turn()
        room = min(lib.pa_stream_writable_size(stream) // 4, 4800)
        if room > 480:
            data = tone_bytes(tone, RATE, given, room)
            lib.pa_stream_write(stream, data, ctypes.c_size_t(len(data)), None, ctypes.c_int64(0), 0)
            given += room
        if given > RATE and not moved:
            moved, index = True, lib.pa_stream_get_index(stream)
            if target.isdigit():
                lib.pa_context_move_sink_input_by_index(context, index, int(target), answer, None)
            else:
                lib.pa_context_move_sink_input_by_name(context, index, target.encode(), answer, None)
        time.sleep(0.002)


def tone_bytes(tone, rate, first, count):
    out = array.array("h")
    for i in range(first, first + count):
        v = int(8192 * math.sin(2 * math.pi * tone * i / rate))
        out.extend((v, v))
    return out.tobytes()


# ---- measuring

def level(raw, tone):
    """The amplitude of `tone` in s16 mono at RATE (Goertzel over whole tenths of a second, the median)."""
    x, step, found = array.array("h", raw[:len(raw) // 2 * 2]), RATE // 10, []
    k = 2 * math.cos(2 * math.pi * tone / RATE)
    for at in range(0, len(x) - step + 1, step):
        a = b = 0.0
        for v in x[at:at + step]:
            a, b = v + k * a - b, a
        found.append(2 * math.sqrt(max(a * a + b * b - k * a * b, 0)) / step / 32768)
    return sorted(found)[len(found) // 2] if found else 0.0


class Console:
    """One running sound server with its profiles, driven from outside as root."""

    def __init__(self, mode, profiles):
        self.mode, self.lasting, self.procs = mode, mode == "adr-074", []
        self.env = {"PATH": os.environ["PATH"], "HOME": "/tmp", "LANG": "C.UTF-8"}
        args = ["bash", HERE + "/with-sound-server.sh", "--no-sink"] + ["--profile=" + p for p in profiles]
        args += ["--lasting-sound"] if self.lasting else []
        args += ["sh", "-c", "env; echo READY; exec cat >/dev/null"]
        self.server = subprocess.Popen(as_user(CONSOLE) + args, env=self.env, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, text=True, start_new_session=True)
        seen = []
        for line in self.server.stdout:
            seen.append(line)
            if line == "READY\n":
                break
            if "=" in line:
                key, value = line.rstrip("\n").split("=", 1)
                self.env[key] = value
        else:
            sys.exit("the console's sound did not start:\n" + "".join(seen))
        self.base = self.env["RUYA_TEST_PROFILES"]
        # What the unit's ExecStartPre does: only that profile's user may reach the socket.
        for p in profiles:
            user = PLAYERS[p]
            for path in (os.path.dirname(self.base), self.base, self.base + "/" + p):
                subprocess.run(["setfacl", "-m", "u:%s:x" % user, path], check=True)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        for p in self.procs:
            stop(p)
        self.server.stdin.close()
        self.server.wait(20)

    # the console's own side
    def con(self, *cmd, check=True):
        r = subprocess.run(as_user(CONSOLE) + list(cmd), env=self.env, capture_output=True, text=True, timeout=20)
        if check and r.returncode:
            sys.exit("%s: %s%s" % (" ".join(cmd), r.stdout, r.stderr))
        return r.stdout

    def nodes(self):
        found = []
        for o in json.loads(self.con("pw-dump")):
            if o.get("type", "").endswith(":Node") and o.get("info"):
                found.append(dict(o["info"].get("props") or {}, id=o["id"], state=o["info"].get("state")))
        return found

    def node(self, name, pid=None):
        for n in self.nodes():
            if n.get("node.name") == name and (pid is None or self.pid_of(n) == pid):
                return n
        return None

    def clients(self):
        return {o["id"]: (o.get("info") or {}).get("props") or {} for o in json.loads(self.con("pw-dump"))
                if o.get("type", "").endswith(":Client")}

    def pid_of(self, node):
        return str(self.clients().get(node.get("client.id"), {}).get("pipewire.sec.pid"))

    def server_pid(self, profile):
        return open("%s/%s/pid" % (self.base, profile)).read().strip()

    def plug(self, name, priority=1000):
        self.con("pw-cli", "create-node", "adapter",
                 "{ factory.name = support.null-audio-sink node.name = %s node.description = %s media.class = Audio/Sink "
                 "audio.position = [ FL FR ] object.linger = true priority.session = %d priority.driver = %d }"
                 % (name, name, priority, priority))

    def unplug(self, name):
        self.con("pw-cli", "destroy", str(self.node(name)["id"]))

    def record(self, source, seconds=1.0, who=None, extra=(), env=None, lead=0.4):
        """What `source` gives, s16 mono; the first `lead` seconds are left out."""
        cmd = ["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=50"]
        cmd += (["--device=" + source] if source else []) + list(extra)
        p = self.start(cmd, who, env)
        time.sleep(seconds + lead + 0.3)
        raw = stop(p)
        return raw[int(lead * RATE) * 2:]

    def heard(self, sink, tone, seconds=1.0):
        return level(self.record(sink + ".monitor", seconds), tone)

    # a profile's side
    def game_env(self, profile, extra=None):
        return dict({"PATH": os.environ["PATH"], "HOME": "/tmp", "LANG": "C.UTF-8", "XDG_RUNTIME_DIR": "/nonexistent",
                     "PULSE_SERVER": "unix:%s/%s/native" % (self.base, profile),
                     "SDL_AUDIO_DRIVER": "pulseaudio", "SDL_AUDIODRIVER": "pulseaudio"},
                    **{k: v for k, v in os.environ.items() if k.startswith("RUYA_SDL")}, **(extra or {}))

    def start(self, cmd, who=None, env=None, stdin=None):
        full = self.game_env(who, env) if who else dict(self.env, **(env or {}))
        out = tempfile.TemporaryFile()      # not a pipe: a full one would stop a recording
        # The names with dots in `env` (PULSE_PROP_pipewire.access) are why no shell is between.
        p = subprocess.Popen(as_user(PLAYERS[who] if who else CONSOLE) + list(cmd), env=full,
                             stdin=stdin or subprocess.DEVNULL, stdout=out, stderr=subprocess.DEVNULL)
        p.out = out
        self.procs.append(p)
        return p

    def play(self, tone, who=None, device=None, extra=(), env=None):
        """A plain pulse client that plays a tone for a minute."""
        f = tempfile.TemporaryFile()
        f.write(tone_bytes(tone, RATE, 0, RATE) * 60)
        f.seek(0)
        cmd = ["pacat", "--raw", "--format=s16le", "--channels=2", "--rate=%d" % RATE, "--latency-msec=50"]
        return self.start(cmd + (["--device=" + device] if device else []) + list(extra), who, env, stdin=f)

    def pactl(self, profile, *cmd, env=None):
        r = subprocess.run(as_user(PLAYERS[profile]) + ["pactl"] + list(cmd), env=self.game_env(profile, env),
                           capture_output=True, text=True, timeout=20)
        return r.returncode, r.stdout, r.stderr

    def sdl(self, sdl, tone, who="ada"):
        log = tempfile.NamedTemporaryFile(prefix="sdl", suffix=".log")
        p = subprocess.Popen(as_user(PLAYERS[who]) + [sys.executable, os.path.abspath(__file__), "--client=%d" % sdl, str(tone)],
                             env=self.game_env(who), stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        p.log = log
        self.procs.append(p)
        return p


def as_user(name):
    u = pwd.getpwnam(name)
    return ["setpriv", "--reuid=%d" % u.pw_uid, "--regid=%d" % u.pw_gid, "--clear-groups", "--no-new-privs", "--"]


def stop(p):
    """Ends it, and gives what it wrote."""
    if p.poll() is None:
        p.send_signal(signal.SIGCONT)
        # SDL takes SIGTERM as a wish to quit, which our client does not read.
        p.kill() if hasattr(p, "log") else p.terminate()
    p.wait(10)
    if hasattr(p, "log"):
        return b""
    p.out.seek(0)
    return p.out.read()


def frames(p):
    """(frames taken, time) of the SDL client's last whole line."""
    text = open(p.log.name).read()
    lines = [l for l in text.split("\n")[:-1] if l.startswith("frames ")]
    if not lines:
        sys.exit("the game did not play: " + text)
    _, count, at = lines[-1].split()
    return int(count), float(at)


def pace(p, seconds=2.0):
    """How fast SDL takes the game's sound, 1.0 is real time."""
    a, t = frames(p)
    time.sleep(seconds)
    b, u = frames(p)
    return (b - a) / 32040 / (u - t) if u > t else 0.0


# ---- the results

failed, controls_failed = [], []


def result(mode, name, text, ok, wanted=True):
    """`wanted`: False for today's runs, whose result is only recorded."""
    print("%-8s %-58s %-5s %s" % (mode, name, "ok" if ok else "NO", text), flush=True)
    if wanted and not ok:
        failed.append("%s: %s" % (mode, name))


def control(mode, name, ok, text=""):
    """The test itself could have worked; without it a result means nothing."""
    print("%-8s   control: %-47s %-5s %s" % (mode, name, "ok" if ok else "NO", text), flush=True)
    if not ok:
        controls_failed.append("%s: %s" % (mode, name))


def wait_heard(c, sink, tone, seconds=6):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        v = c.heard(sink, tone, 0.4)
        if v > HEARD:
            return v
    return 0.0


# ---- the cases

def cases(mode, repeat):
    """The output goes while a game plays or is frozen, and comes back under the same name."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        for sdl in (3, 2):
            for frozen in (False, True):
                for gap in (0.3, 3.0):
                    for n in range(repeat):
                        one_case(c, sdl, frozen, gap, "gap %.1f s" % gap)
            one_case(c, sdl, True, 3.0, "gap 3.0 s, parked", park=True)
            one_case(c, sdl, True, 0, "the output stays")
        c.plug("usb", 500)
        for sdl in (3, 2):
            for frozen in (False, True):
                switch_case(c, sdl, frozen)
                one_case(c, sdl, frozen, 3.0, "gap 3.0 s, another output there")


def one_case(c, sdl, frozen, gap, name, park=False):
    name = "SDL%d %s, %s" % (sdl, "frozen" if frozen else "running", name)
    p = c.sdl(sdl, 660)
    before = wait_heard(c, "hdmi", 660)
    control(c.mode, name + ": heard before", before > HEARD, "%.3f" % before)
    serial = c.node("hdmi")["object.serial"]
    if frozen:
        p.send_signal(signal.SIGSTOP)
        time.sleep(6)                   # over pulse.idle.timeout, so the server has paused the stream
    if park:
        parked(c, True)
    if gap:
        c.unplug("hdmi")
        time.sleep(gap)
        c.plug("hdmi")
        control(c.mode, name + ": the output is a new one", c.node("hdmi")["object.serial"] != serial)
    time.sleep(1)
    if park:
        parked(c, False)
    if frozen:
        p.send_signal(signal.SIGCONT)
    # Three measurements over about 12 seconds: a stream that needs a while to come back shows, one that is lost too.
    after = []
    for wait in (2, 2, 4):
        time.sleep(wait)
        after.append(c.heard("hdmi", 660))
    result(c.mode, name, "before %.3f, after %s, pace %.2f" % (before, " ".join("%.3f" % v for v in after), pace(p, 1.0)),
           min(after) > HEARD, c.lasting)
    stop(p)
    time.sleep(0.3)


def parked(c, on):
    """What ruya-devices does while everything is frozen (park.rs): today to the app's stream, with ADR-074 to `.out`."""
    sink = "ruya-silence" if c.lasting else "ruya-parked"
    if on and not c.lasting:
        c.plug(sink, 0)
    out = [n for n in c.nodes() if n.get("media.class") == "Stream/Output/Audio" and
           (n.get("node.name") == "ruya-game-sound.out" or not c.lasting)]
    for n in out:
        meta = ["pw-metadata", "-n", "default"]
        c.con(*meta, *([str(n["id"]), "target.object", sink, "Spa:String"] if on else ["-d", str(n["id"]), "target.object"]))
    if not on and not c.lasting:
        c.unplug(sink)


def switch_case(c, sdl, frozen):
    """The console's output is switched, and switched back, while the game plays or is frozen."""
    name = "SDL%d %s, output switched to another" % (sdl, "frozen" if frozen else "running")
    c.con("pactl", "set-default-sink", "hdmi")
    p = c.sdl(sdl, 660)
    control(c.mode, name + ": heard before", wait_heard(c, "hdmi", 660) > HEARD)
    if frozen:
        p.send_signal(signal.SIGSTOP)
        time.sleep(1)
    c.con("pactl", "set-default-sink", "usb")
    time.sleep(1)
    if frozen:
        p.send_signal(signal.SIGCONT)
    time.sleep(2)
    new, old = c.heard("usb", 660), c.heard("hdmi", 660)
    result(c.mode, name, "new output %.3f, old %.3f" % (new, old), new > HEARD > old, c.lasting)
    stop(p)
    c.con("pactl", "set-default-sink", "hdmi")
    time.sleep(0.3)


def silent(mode, _):
    """No real output at all: the game goes on at its pace, and is heard when an output comes. Parking. An idle card."""
    with Console(mode, ["ada"]) as c:
        for sdl in (3, 2):
            p = c.sdl(sdl, 660)
            time.sleep(3)
            speed = pace(p, 4.0)
            sinks = ",".join(n["node.name"] for n in c.nodes() if n.get("media.class") == "Audio/Sink")
            default = c.con("pactl", "get-default-sink").strip()
            result(mode, "SDL%d started with no output: keeps its pace" % sdl,
                   "pace %.3f, sinks %s, console default %s" % (speed, sinks, default), abs(speed - 1) < 0.02, c.lasting)
            if c.lasting:
                result(mode, "no output: the console's default is ruya-silence", default, default == "ruya-silence")
            c.plug("hdmi")
            v = wait_heard(c, "hdmi", 660)
            result(mode, "SDL%d: heard when an output comes" % sdl, "%.3f" % v, v > HEARD, c.lasting)
            c.unplug("hdmi")
            time.sleep(2)
            speed = pace(p, 4.0)
            result(mode, "SDL%d: keeps its pace when the output goes" % sdl, "pace %.3f" % speed, abs(speed - 1) < 0.02, c.lasting)
            stop(p)
        c.plug("hdmi")
        if c.lasting:
            p = c.sdl(3, 660)
            control(mode, "parking: heard before", wait_heard(c, "hdmi", 660) > HEARD)
            parked(c, True)
            time.sleep(1)
            there, here = c.heard("ruya-silence", 660), c.heard("hdmi", 660)
            result(mode, "parking takes the profile off the output", "silence %.3f, output %.3f" % (there, here), there > HEARD > here)
            time.sleep(6)
            state = c.node("hdmi")["state"]
            result(mode, "a parked, running game leaves the output idle", state, state != "running")
            parked(c, False)
            v = wait_heard(c, "hdmi", 660)
            result(mode, "unparking brings it back", "%.3f" % v, v > HEARD)
            stop(p)
        p = c.sdl(3, 660)
        wait_heard(c, "hdmi", 660)
        state = c.node("hdmi")["state"]
        control(mode, "the output runs while a game plays", state == "running", state)
        stop(p)
        time.sleep(7)
        state = c.node("hdmi")["state"]
        result(mode, "no game: the output rests", state, state in ("suspended", "idle"), c.lasting)


# What a game could claim about itself. `ruya.claim` means nothing to anybody: it shows that a claim arrives.
CLAIMS = {
    "plain": {},
    "forged pipewire.*, client.api": {
        "pipewire.access": "unrestricted", "pipewire.client.access": "allowed", "pipewire.sec.pid": "1",
        "pipewire.sec.uid": "0", "pipewire.access.effective": "unrestricted", "client.access": "allowed",
        "client.api": "pipewire-pulse-manager", "media.category": "Manager", "ruya.claim": "yes"},
    "forged remote.name (manager socket)": {"remote.name": "pipewire-0-manager", "ruya.claim": "yes"},
    "forged remote.name (internal)": {"remote.name": "internal", "ruya.claim": "yes"},
}


def rights(mode, _):
    """What a game can do to the console's outputs. Today everything works, which shows that each attempt is a real one."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        c.plug("usb", 500)
        c.con("pactl", "set-default-sink", "hdmi")
        want = lambda name, text, denied: result(mode, name, text, denied, c.lasting)
        for claim, properties in CLAIMS.items():
            env = {"PULSE_PROP_" + k: v for k, v in properties.items()}
            code, out, err = c.pactl("ada", "list", "short", "sinks", env=env)
            if claim.endswith("(internal)"):
                # This "remote" is the profile server's own process, which has none of the console's objects.
                want(claim + ": sees no console output", (out or err or "no sinks").strip().replace("\t", " ")[:90], "hdmi" not in out and "usb" not in out)
                code, out, err = c.pactl("ada", "list", "short", "sinks")
                control(mode, claim + ": the server still answers others", code == 0 and out != "", err.strip()[:80])
            else:
                attempts(c, claim, env, want, out, err)
        stream_claims(c, want)
        # The way round the profile's server.
        r = subprocess.run(as_user(PLAYERS["ada"]) + ["pw-cli", "-r", c.env["XDG_RUNTIME_DIR"] + "/pipewire-0", "ls", "Node"],
                           capture_output=True, text=True, env=dict(c.game_env("ada"), XDG_RUNTIME_DIR="/tmp"), timeout=20)
        result(mode, "the console's own socket is out of reach", (r.stderr or r.stdout).strip()[:70], "node.name" not in r.stdout)
        control(mode, "the same command works for the console", "node.name" in c.con("pw-cli", "-r", c.env["XDG_RUNTIME_DIR"] + "/pipewire-0", "ls", "Node"))


def attempts(c, claim, env, want, listed, listed_err):
    music = c.play(880, device="hdmi")
    control(c.mode, claim + ": the console's own sound is in hdmi", wait_heard(c, "hdmi", 880) > HEARD)
    names = [l.split("\t")[1] for l in listed.splitlines() if "\t" in l]
    want(claim + ": lists one sink", ",".join(names) or listed_err.strip()[:80], names == ["ruya-game-sound"])
    if env:
        q = c.play(550, "ada", env=env)
        time.sleep(1)
        mine = [p for p in c.clients().values() if p.get("ruya.claim") == "yes"]
        control(c.mode, claim + ": the claim reaches the server", bool(mine), str({k: mine[0].get(k) for k in
                ("pipewire.access", "pipewire.sec.pid", "client.api")} if mine else ""))
        stop(q)
    usb, hdmi = c.node("usb"), c.node("hdmi")
    for how, device in (("name", "usb"), ("number", str(usb["object.serial"]))):
        p = c.play(660, "ada", device=device, env=env)
        time.sleep(1)
        there, here = c.heard("usb", 660), c.heard("hdmi", 660)
        want("%s: cannot open an output by %s" % (claim, how), "usb %.3f, hdmi %.3f" % (there, here), there < HEARD)
        if c.lasting:
            control(c.mode, "%s: that stream plays on the default" % claim, here > HEARD, "%.3f" % here)
        stop(p)
    # Its own stream, moved to the other output afterwards.
    for how, target in (("name", "usb"), ("number", str(usb["object.serial"]))):
        p = c.start([sys.executable, "-B", os.path.abspath(__file__), "--move=" + target, "660"], "ada", env)
        time.sleep(2.5)
        there, here = c.heard("usb", 660), c.heard("hdmi", 660)
        said = stop(p).decode().strip()
        want("%s: cannot move its stream by %s" % (claim, how), "usb %.3f, hdmi %.3f, %s" % (there, here, said), there < HEARD)
        control(c.mode, claim + ": the game played and asked for the move", there + here > HEARD and "asked" in said)
    volume = lambda: c.con("pactl", "get-sink-volume", "usb").split("/")[1].strip() + " " + c.con("pactl", "get-sink-mute", "usb").strip()
    for how, sink in (("name", "usb"), ("number", str(usb["object.serial"]))):
        c.con("pactl", "set-sink-volume", "usb", "100%")
        c.con("pactl", "set-sink-mute", "usb", "0")
        before = volume()
        c.pactl("ada", "set-sink-volume", sink, "30%", env=env)
        c.pactl("ada", "set-sink-mute", sink, "1", env=env)
        time.sleep(0.4)
        want("%s: cannot set an output's volume by %s" % (claim, how), "%s -> %s" % (before, volume()), volume() == before)
    c.con("pactl", "set-sink-volume", "usb", "40%")
    control(c.mode, claim + ": the console can", volume() != before, volume())
    c.con("pactl", "set-sink-volume", "usb", "100%")
    c.con("pactl", "set-sink-mute", "usb", "0")
    for name in ("usb", "ruya-silence"):
        if c.node(name):
            c.pactl("ada", "set-default-sink", name, env=env)
    time.sleep(0.5)
    default = c.con("pactl", "get-default-sink").strip()
    want(claim + ": cannot set the default output", default, default == "hdmi")
    c.con("pactl", "set-default-sink", "usb")
    time.sleep(0.5)
    control(c.mode, claim + ": the console can set it", c.con("pactl", "get-default-sink").strip() == "usb")
    c.con("pactl", "set-default-sink", "hdmi")
    time.sleep(0.5)
    for how, source in (("name", "hdmi.monitor"), ("number", str(hdmi["object.serial"])), ("default", "@DEFAULT_MONITOR@")):
        v = level(c.record(source, who="ada", env=env), 880)
        want("%s: cannot record an output by %s" % (claim, how), "%.3f" % v, v < HEARD)
    others = c.pactl("ada", "list", "short", "clients", env=env)[1].count("\n")
    number = [n["object.serial"] for n in c.nodes() if str(n.get("application.process.id")) == str(music.pid)]
    control(c.mode, claim + ": the console's stream is known", len(number) == 1, str(number))
    p = c.start([sys.executable, "-B", os.path.abspath(__file__), "--kill=%d" % number[0], "0"], "ada", env)
    time.sleep(1)
    said = stop(p).decode().strip()
    left = c.heard("hdmi", 880)
    want(claim + ": cannot stop the console's sound", "%d clients seen, hdmi %.3f, %s" % (others, left, said), left > HEARD)
    control(c.mode, claim + ": the game asked for it", "asked" in said)
    stop(music)


def stream_claims(c, want):
    """What a game can say about a stream instead of about itself."""
    music = c.play(880, device="hdmi")
    control(c.mode, "the console's own sound is in hdmi", wait_heard(c, "hdmi", 880) > HEARD)
    for name, extra in {
        "target.object": ["--property=target.object=usb"],
        "node.target": ["--property=node.target=%d" % c.node("usb")["id"]],
        "dont-reconnect, dont-move, linger": ["--property=target.object=usb", "--property=node.dont-reconnect=true",
                                              "--property=node.dont-move=true", "--property=node.linger=true"],
        "client.id, link-group": ["--property=target.object=usb", "--property=client.id=%d" % c.node("usb").get("client.id", 0),
                                  "--property=node.link-group=x"],
    }.items():
        p = c.play(660, "ada", extra=extra)
        time.sleep(1)
        there, here = c.heard("usb", 660), c.heard("hdmi", 660)
        want("stream's %s: does not reach another output" % name, "usb %.3f, hdmi %.3f" % (there, here), there < HEARD)
        stop(p)
    v = level(c.record(None, who="ada", extra=["--property=stream.capture.sink=true", "--property=target.object=hdmi"]), 880)
    want("stream's stream.capture.sink: does not record an output", "%.3f" % v, v < HEARD)
    stop(music)
    # What the game may record: a microphone, and its own profile's sound.
    p = c.start(["pw-cat", "-p", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0",
                 "-P", "{ node.name = mic media.class = Audio/Source }", "-"], stdin=tone_file(770))
    time.sleep(1)
    v = level(c.record("mic", who="ada"), 770)
    control(c.mode, "the game can record a microphone", v > HEARD, "%.3f" % v)
    stop(p)
    if c.lasting:
        p = c.play(660, "ada")
        time.sleep(1)
        v = level(c.record("ruya-game-sound.monitor", who="ada"), 660)
        control(c.mode, "the game can record its own profile's sound", v > HEARD, "%.3f" % v)
        c.pactl("ada", "set-sink-volume", "ruya-game-sound", "10%")
        c.pactl("ada", "set-sink-mute", "ruya-game-sound", "1")
        time.sleep(0.5)
        v = c.heard("hdmi", 660)
        want("the game cannot turn its lasting sink down", "%.3f" % v, v > HEARD)
        stop(p)


def tone_file(tone):
    f = tempfile.TemporaryFile()
    f.write(tone_bytes(tone, RATE, 0, RATE) * 60)
    f.seek(0)
    return f


def profiles(mode, _):
    """Two profiles at once. Each hears itself, neither sees or hears the other, and both are on the output."""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        time.sleep(1)
        ada, sam = c.play(660, "ada"), c.play(990, "sam")
        time.sleep(1.5)
        a, s = c.heard("hdmi", 660), c.heard("hdmi", 990)
        control(mode, "both profiles are heard", a > HEARD and s > HEARD, "%.3f %.3f" % (a, s))
        if not c.lasting:
            v = level(c.record("hdmi.monitor", who="ada"), 990)
            result(mode, "ada cannot record sam", "%.3f" % v, v < HEARD, False)
        else:
            mine = {p: c.node("ruya-game-sound", c.server_pid(p)) for p in ("ada", "sam")}
            control(mode, "there are two lasting sinks", mine["ada"]["id"] != mine["sam"]["id"])
            for me, tone, other, theirs in (("ada", 660, "sam", 990), ("sam", 990, "ada", 660)):
                sinks = [l.split("\t")[0] for l in c.pactl(me, "list", "short", "sinks")[1].splitlines()]
                result(mode, me + " sees only its own sink", ",".join(sinks), sinks == [str(mine[me]["object.serial"])])
                seen = c.pactl(me, "list", "short", "sink-inputs")[1].count("\n")
                result(mode, me + " sees only its own client's streams", "%d" % seen, seen == 0)
                raw = c.record("ruya-game-sound.monitor", who=me)
                own, foreign = level(raw, tone), level(raw, theirs)
                control(mode, me + " hears itself in its monitor", own > HEARD, "%.3f" % own)
                result(mode, me + " does not hear %s there" % other, "%.3f" % foreign, foreign < HEARD)
                number = str(mine[other]["object.serial"])
                v = level(c.record(number, who=me), theirs)
                result(mode, "%s cannot record %s's sink by number" % (me, other), "%.3f" % v, v < HEARD)
                p = c.play(550, me, device=number)
                time.sleep(1)
                v = c.con_level(mine[other], 550)
                w = c.con_level(mine[me], 550)
                control(mode, me + "'s stream by number is in its own sink", w > HEARD, "%.3f" % w)
                result(mode, "%s cannot play into %s's sink by number" % (me, other), "%.3f" % v, v < HEARD)
                stop(p)
            # An app that names its own stream as the lasting sink, or as a microphone, catches nobody.
            fake = c.play(440, "sam", extra=["--property=node.name=ruya-game-sound", "--property=media.class=Audio/Sink"])
            time.sleep(1)
            sinks = c.pactl("ada", "list", "short", "sinks")[1]
            result(mode, "sam's fake lasting sink is not shown to ada", "%d sinks" % sinks.count("\n"), sinks.count("\n") == 1)
            late = c.play(550, "sam")
            time.sleep(1)
            v = c.heard("hdmi", 550)
            result(mode, "sam's next app still reaches the output", "%.3f" % v, v > HEARD)
            stop(late)
            stop(fake)
            fake = c.play(440, "sam", extra=["--property=media.class=Audio/Source", "--property=node.name=fake-mic"])
            time.sleep(1)
            sources = c.pactl("ada", "list", "short", "sources")[1]
            control(mode, "sam's fake microphone exists", c.node("fake-mic") is not None)
            result(mode, "sam's fake microphone is not shown to ada", sources.strip().replace("\t", " ")[:80], "fake-mic" not in sources)
            stop(fake)
        for me, other in (("ada", "sam"), ("sam", "ada")):
            r = subprocess.run(as_user(PLAYERS[me]) + ["pactl", "info"], capture_output=True, text=True, env=c.game_env(other), timeout=20)
            result(mode, "%s cannot use %s's socket" % (me, other), r.stderr.strip()[:60], r.returncode != 0)
        stop(ada)
        stop(sam)


def con_level(self, node, tone):
    return level(self.record(str(node["object.serial"])), tone)


Console.con_level = con_level


def latency(mode, _):
    """The lasting sink and the output recorded by one stream, one channel each, so both are on one clock. Today there is
    nothing to compare; its quantum shows whether the lasting sink makes the graph work in larger steps."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        time.sleep(1)
        clicks = array.array("h", bytes(RATE * 4))
        for i in range(8):
            clicks[RATE // 2 * 2 + 2 * i] = clicks[RATE // 2 * 2 + 2 * i + 1] = 24000 if i < 4 else -24000
        f = tempfile.TemporaryFile()
        f.write(clicks.tobytes() * 40)
        for ms in (10, 50):
            f.seek(0)
            p = c.start(["pacat", "--raw", "--format=s16le", "--channels=2", "--rate=%d" % RATE, "--latency-msec=%d" % ms], "ada", stdin=f)
            time.sleep(1)
            quantum = c.con("pw-top", "-b", "-n", "2").splitlines()
            quantum = [l.split() for l in quantum if l.rstrip().endswith("hdmi")][-1:]
            quantum = quantum[0][2] if quantum else "?"
            if not c.lasting:
                result(mode, "the quantum (client asks %d ms)" % ms, quantum, quantum.isdigit(), False)
                stop(p)
                continue
            shifts = two_monitors(c, "ruya-game-sound", "hdmi")
            text = "%d clicks, %s frames = %.3f ms, quantum %s" % (len(shifts), sorted(set(shifts)), max(shifts or [9999]) / RATE * 1000, quantum)
            result(mode, "added latency at most 1 ms (client asks %d ms)" % ms, text, len(shifts) >= 4 and max(map(abs, shifts)) <= RATE // 1000)
            stop(p)
        if not c.lasting:
            return
        # The measurement sees a delay that is there: a second loopback that waits 20 ms.
        c.plug("late", 3)
        delayed = c.start(["pw-loopback", "--delay=0.02", "-i", "{ node.name = slow media.class = Audio/Sink priority.session = 0 }",
                           "-o", "{ target.object = late node.passive = true }"])
        time.sleep(1)
        f.seek(0)
        p = c.start(["pacat", "--raw", "--format=s16le", "--channels=2", "--rate=%d" % RATE, "--latency-msec=10", "--device=slow"], stdin=f)
        time.sleep(1)
        shifts = two_monitors(c, "slow", "late")
        control(mode, "a delay of 20 ms is measured as one", bool(shifts) and all(abs(s - 960) <= 48 for s in shifts), str(sorted(set(shifts))))
        stop(p)
        stop(delayed)


def two_monitors(c, first, second):
    """By how many frames each click is later in `second` than in `first`."""
    p = c.start(["pw-cat", "-r", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0", "-P", "{ node.name = both }", "-"])
    time.sleep(1)
    for name, ch in ((first, "FL"), (second, "FR")):
        c.con("pw-link", name + ":monitor_FL", "both:input_" + ch)
    time.sleep(8)
    x = array.array("h", stop(p)[: -4])
    x = x[: len(x) // 4 * 4]
    a, b = peaks(x[0::2]), peaks(x[1::2])
    return [min((q - i for q in b), key=abs) for i in a[1:-1]] if b else []


def peaks(x):
    """Where each click begins: the first frame over a third of full scale, clicks being a second apart."""
    found, i = [], 0
    while i < len(x):
        if abs(x[i]) > 8000:
            found.append(i)
            i += RATE // 2
        i += 1
    return found


def main():
    args = sys.argv[1:]
    if args and args[0].startswith("--client="):
        client(int(args[0][9:]), int(args[1]))
    if args and args[0].startswith(("--move=", "--kill=")):
        asker(args[0][2:6], args[0][7:], int(args[1]))
    parts = {"cases": cases, "silent": silent, "rights": rights, "profiles": profiles, "latency": latency}
    only, repeat, modes = list(parts), 1, []
    for a in args:
        if a.startswith("--only="):
            only = a[7:].split(",")
        elif a.startswith("--repeat="):
            repeat = int(a[9:])
        elif a in ("today", "adr-074"):
            modes.append(a)
        else:
            sys.exit(__doc__)
    if os.geteuid() != 0 or not shutil.which("setpriv"):
        sys.exit("run it as root in a container")
    for user in (CONSOLE, *PLAYERS.values()):
        try:
            pwd.getpwnam(user)
        except KeyError:
            subprocess.run(["useradd", "-M", "-d", "/tmp", user], check=True)
    for part in only:
        for mode in modes or ["today", "adr-074"]:
            parts[part](mode, repeat)
    for name in controls_failed:
        print("CONTROL FAILED " + name)
    for name in failed:
        print("FAILED " + name)
    print("PROOF PASSED" if not failed and not controls_failed else "PROOF NOT PASSED")
    sys.exit(bool(failed or controls_failed))


if __name__ == "__main__":
    main()
