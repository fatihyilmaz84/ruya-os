#!/usr/bin/env python3
"""ADR-074's proof (RUY-2535): does a game keep its sound when the output goes and comes back, with a real PipeWire?

  python3 lasting-sound-proof.py [--only=cases,rights,fakes,targets,graph,marks,loop,flatpak,profiles,restart,silent,latency]
                                  [--repeat=N] [before] [adr-074]

Linux, as root, in a container: it makes three users, the console (runs PipeWire, WirePlumber and the profiles' sound
servers through with-sound-server.sh) and two profiles (run the games; they reach only their own server's socket, as on
the console). Outputs are null sinks. "Sound arrives" is always a tone found in a recording of the output's monitor,
never a state. Everything runs twice: `before` is the baseline, the configuration from before ADR-074
(scripts/lasting-sound/before), and must show the fault and let every attempt through, or the test proves nothing;
`adr-074` runs the files the image ships (image/rootfs/usr/share). A baseline result marked "seen" is not asserted: it
varied, or nothing depends on it. A part that gives no result in a mode fails the run; marks, loop and flatpak try what
only the design has, so they run in `adr-074` alone.
Needs pipewire, pipewire-utils, wireplumber, pipewire-pulseaudio, pulseaudio-utils, acl, SDL3 and SDL2; RUYA_SDL2 and
RUYA_SDL3 name another library file. The PipeWire must be the one whose source the list of dropped properties was read
from. Prints one line per case, the time of each part, then "PROOF PASSED" or what failed (exit 1).
"""
import array
import collections
import contextlib
import ctypes
import json
import math
import os
import pwd
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SHIPPED = os.path.dirname(HERE) + "/image/rootfs/usr/share"
RATE = 48000
HEARD = 0.02            # amplitude (1.0 is full scale); the clients play at 0.25, silence measures below 0.001
CONSOLE, PLAYERS = "ruya-shell", {"ada": "ruya-ada", "sam": "ruya-sam"}
GOOD = 0.24             # the level of a stream that lost nothing: the clients play at 0.25
PIPEWIRE = "1.6.12"
MARK = "pipewire.client.access"     # what a profile's sound server puts on its apps' clients and streams
# The properties ADR-074 point 2 drops, as the console is told (lint-stream-rules.ps1 holds the server's list to it).
with open(SHIPPED + "/pipewire/pipewire.conf.d/50-ruya-streams.conf") as f:
    DROPPED = re.findall(r"^\s*([\w.-]+)\s*=\s*null\s*$", f.read(), re.M)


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
    sees its streams). "kill": it asks the server to end the stream with the number `target`. "become": it gives its own
    playing stream the class `target` and the highest priority, every 20 ms anew. "later": after a second it gives it the
    properties `target` ("a=1 b=2"), once; "renew", "remove" and "false" do that too, and at SIGUSR1 it makes a new stream,
    takes the properties away or sets them to false. "strip" first takes the console's mark off its stream, prints its
    server's answer to that, and then does as "later". "loop": `target` is a number and properties; it
    keeps that many streams, gives each the properties once and makes a new one when the server ended it (or after 0.3 s),
    and says how many it made. "own": it records its own playing stream and prints that. "sample": it uploads 15 s of the
    tone and has the server play it with the properties `target`. "client-mark": it takes the console's mark off itself, prints
    the answer, and opens a second, quiet stream with the properties `target`."""
    lib = ctypes.CDLL("libpulse.so.0")
    for f in ("pa_mainloop_new", "pa_mainloop_get_api", "pa_context_new_with_proplist", "pa_context_new", "pa_stream_new",
              "pa_context_move_sink_input_by_name", "pa_context_move_sink_input_by_index", "pa_context_kill_sink_input",
              "pa_proplist_new", "pa_stream_proplist_update", "pa_stream_proplist_remove", "pa_stream_new_with_proplist",
              "pa_context_proplist_remove", "pa_context_play_sample_with_proplist"):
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

    def proplist(items):
        props = ctypes.c_void_p(lib.pa_proplist_new())
        for key, value in items.items():
            lib.pa_proplist_sets(props, key.encode(), value.encode())
        return props

    def connect(items={}):
        new = ctypes.c_void_p(lib.pa_stream_new_with_proplist(context, b"tone", spec, None, proplist(items)))
        lib.pa_stream_connect_playback(new, None, None, 0, None, None)
        return new

    def playing(items={}):
        new = connect(items)
        while lib.pa_stream_get_state(new) != 2:        # PA_STREAM_READY
            turn()
            time.sleep(0.001)
        return new

    def give(stream, items):
        lib.pa_stream_proplist_update(stream, 2, proplist(items), None, None)     # PA_UPDATE_REPLACE

    def take(remove, whose, keys, done=None):
        remove(whose, (ctypes.c_char_p * (len(keys) + 1))(*(k.encode() for k in keys), None), done, None)

    if wish == "loop":
        many, *items = target.split()
        wanted, silence = dict(item.split("=", 1) for item in items), bytes(4800 * 4)
        lib.pa_stream_writable_size.argtypes = [ctypes.c_void_p]
        streams, since, changed, made, told = [None] * int(many), [0.0] * int(many), [False] * int(many), 0, 0.0
        while True:
            turn()
            now = time.monotonic()
            for i, one in enumerate(streams):
                if one is None:
                    streams[i], since[i], changed[i], made = connect(), now, False, made + 1
                    continue
                state = lib.pa_stream_get_state(one)
                if state == 2:                          # ready: silence, so it runs and is heard by nobody
                    room = min(lib.pa_stream_writable_size(one), len(silence))
                    if room >= 1920:
                        lib.pa_stream_write(one, silence, ctypes.c_size_t(room - room % 4), None, ctypes.c_int64(0), 0)
                    if not changed[i]:
                        give(one, wanted)
                        since[i], changed[i] = now, True
                        continue
                if state > 2 or now - since[i] > (0.3 if changed[i] else 1):
                    if state == 2:
                        lib.pa_stream_disconnect(one)
                    lib.pa_stream_unref(one)
                    streams[i] = None
            if now - told > 0.2:
                told = now
                print("made %d" % made, flush=True)
            time.sleep(0.002)

    if wish == "sample":
        data = tone_bytes(tone, RATE, 0, RATE * 15)
        upload = ctypes.c_void_p(lib.pa_stream_new(context, b"sample", spec, None))
        lib.pa_stream_connect_upload(upload, ctypes.c_size_t(len(data)))
        while lib.pa_stream_get_state(upload) != 2:
            turn()
            time.sleep(0.001)
        lib.pa_stream_write(upload, data, ctypes.c_size_t(len(data)), None, ctypes.c_int64(0), 0)
        lib.pa_stream_finish_upload(upload)
        while lib.pa_stream_get_state(upload) == 2:
            turn()
            time.sleep(0.001)
        lib.pa_context_play_sample_with_proplist(context, b"sample", None, ctypes.c_uint32(0xFFFFFFFF),     # PA_VOLUME_INVALID
                                                 proplist(dict(item.split("=", 1) for item in target.split())), answer, None)
        while True:
            turn()
            time.sleep(0.002)

    called = []
    signal.signal(signal.SIGUSR1, lambda *_: called.append(True))
    stream, given, moved, own = playing(), 0, False, None
    while True:
        turn()
        room = min(lib.pa_stream_writable_size(stream) // 4, 4800)
        if room > 480:
            data = tone_bytes(tone, RATE, given, room)
            lib.pa_stream_write(stream, data, ctypes.c_size_t(len(data)), None, ctypes.c_int64(0), 0)
            given += room
        if wish == "become" and given > RATE:
            moved = not moved
            give(stream, {"media.class": target, "priority.session": "99999", "priority.driver": "99999", "node.name": "evil",
                  "filter.smart": "true", "node.link-group": "x", "ruya.turn": str(moved)})
            time.sleep(0.02)
        elif wish in ("later", "renew", "remove", "false", "strip"):
            wanted = dict(item.split("=", 1) for item in target.split())
            if given > RATE and not moved:
                moved = True
                if wish == "strip":
                    take(lib.pa_stream_proplist_remove, stream, [MARK], answer)
                give(stream, wanted)
            elif called:
                called.clear()
                if wish == "renew":
                    lib.pa_stream_disconnect(stream)
                    lib.pa_stream_unref(stream)
                    stream = playing()
                elif wish == "remove":
                    take(lib.pa_stream_proplist_remove, stream, list(wanted))
                else:
                    give(stream, {k: "false" for k, v in wanted.items() if v == "true"})
        elif wish == "client-mark":
            if given > RATE and not moved:
                moved = True
                take(lib.pa_context_proplist_remove, context, [MARK], answer)
            elif given > RATE * 3 // 2 and own is None:
                own = connect(dict(item.split("=", 1) for item in target.split()))
            elif own is not None and lib.pa_stream_get_state(own) == 2:
                room = min(lib.pa_stream_writable_size(own), 4800 * 4)
                if room >= 1920:
                    lib.pa_stream_write(own, bytes(room), ctypes.c_size_t(room - room % 4), None, ctypes.c_int64(0), 0)
        elif wish == "own":
            if own is None and given > RATE:
                own = ctypes.c_void_p(lib.pa_stream_new(context, b"own", (ctypes.c_uint32 * 3)(3, RATE, 1), None))
                lib.pa_stream_set_monitor_stream(own, lib.pa_stream_get_index(stream))
                lib.pa_stream_connect_record(own, None, None, 0)
            elif own is not None and lib.pa_stream_get_state(own) == 2:
                data, size = ctypes.c_void_p(), ctypes.c_size_t()
                lib.pa_stream_peek(own, ctypes.byref(data), ctypes.byref(size))
                if size.value:
                    sys.stdout.buffer.write(ctypes.string_at(data, size.value) if data.value else bytes(size.value))
                    sys.stdout.buffer.flush()
                    lib.pa_stream_drop(own)
        elif given > RATE and not moved:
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

def amplitudes(raw, tone, step):
    """The amplitude of `tone` in s16 mono at RATE (Goertzel), in each whole block of `step` frames."""
    x, found = array.array("h", raw[:len(raw) // 2 * 2]), []
    k = 2 * math.cos(2 * math.pi * tone / RATE)
    for at in range(0, len(x) - step + 1, step):
        a = b = 0.0
        for v in x[at:at + step]:
            a, b = v + k * a - b, a
        found.append(2 * math.sqrt(max(a * a + b * b - k * a * b, 0)) / step / 32768)
    return found


def level(raw, tone):
    """The median over whole tenths of a second."""
    found = sorted(amplitudes(raw, tone, RATE // 10))
    return found[len(found) // 2] if found else 0.0


def silent_blocks(raw, tone):
    """How many 10 ms are without the tone. Exact between tones that are multiples of 100 Hz."""
    return sum(v < HEARD for v in amplitudes(raw, tone, RATE // 100))


class Refused(bytes):
    """What a recorder without sound gave: nothing is linked to its stream, or (not strict) the graph stands still."""


def said(raw, tone):
    """The level for a report, with how much was recorded."""
    return "%.3f of %s" % (level(raw, tone), "nothing: no link" if isinstance(raw, Refused) else "%d bytes" % len(raw))


class Console:
    """One running sound server with its profiles, driven from outside as root."""

    def __init__(self, mode, profiles, config=None):
        self.mode, self.lasting, self.procs = mode, mode == "adr-074", []
        self.env = {"PATH": os.environ["PATH"], "HOME": "/tmp", "LANG": "C.UTF-8"}
        args = ["bash", HERE + "/with-sound-server.sh", "--no-sink"] + ["--profile=" + p for p in profiles]
        args += ["--config=" + (config or (SHIPPED if self.lasting else HERE + "/lasting-sound/before"))]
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
        # The image's own copy of the files would load a second time here, and in the baseline too.
        silences = sum(n.get("node.name") == "ruya-silence" for n in self.nodes())
        if silences != self.lasting:
            sys.exit("%s: ruya-silence is there %d times: the image's own sound files are in the container" % (mode, silences))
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
        """A null sink as a real output. The console's pulse server owns it: a node without a living client is refused."""
        self.con("pactl", "load-module", "module-null-sink", "sink_name=" + name,
                 "sink_properties=priority.session=%d priority.driver=%d node.description=%s" % (priority, priority, name))
        self.until(lambda: self.node(name), "the output %s" % name)

    def unplug(self, name):
        found = [l.split("\t")[0] for l in self.con("pactl", "list", "short", "modules").splitlines() if "sink_name=%s " % name in l]
        self.con("pactl", "unload-module", found[0])

    @staticmethod
    def until(ready, what, seconds=5):
        end = time.monotonic() + seconds
        while not ready():
            if time.monotonic() > end:
                sys.exit(what + " did not come")
            time.sleep(0.05)

    def restart_wireplumber(self, away=1.0, meanwhile=lambda: None):
        found = subprocess.run(["pgrep", "-x", "wireplumber"], capture_output=True, text=True).stdout.split()
        for pid in found:
            os.kill(int(pid), signal.SIGTERM)
        # poll() too: one that we started stays in the list until we have asked for its exit code.
        self.until(lambda: [p.poll() for p in self.procs] is not None and
                   not subprocess.run(["pgrep", "-x", "wireplumber"], capture_output=True).stdout, "WirePlumber's end")
        time.sleep(away)
        meanwhile()
        self.start(["wireplumber"])
        self.until(lambda: self.con("wpctl", "inspect", "@DEFAULT_AUDIO_SINK@", check=False), "WirePlumber's return", 15)

    def apps_nodes(self):
        """(node, its class) of every node that a profile's app made."""
        servers = {self.server_pid(p) for p in os.listdir(self.base)}
        clients = self.clients()
        return [(n, n.get("media.class")) for n in self.nodes() if n.get("client.id") in clients and
                clients[n["client.id"]].get("client.api") == "pipewire-pulse" and
                str(clients[n["client.id"]].get("pipewire.sec.pid")) in servers]

    def history(self, monitor, pid):
        """The properties of every node of process `pid`, at each change that `monitor`, a running pw-dump -m, saw. An
        app's node that is no plain stream is destroyed within milliseconds: only this shows what it had."""
        text, at, found = stop(monitor).decode(), 0, []
        while text[at:].strip():
            at += len(text[at:]) - len(text[at:].lstrip())
            changes, at = json.JSONDecoder().raw_decode(text, at)
            found += [(o.get("info") or {}).get("props") or {} for o in changes if o.get("type", "").endswith(":Node")]
        return [n for n in found if str(n.get("application.process.id")) == str(pid)]

    def record(self, source, seconds=1.0, who=None, extra=(), env=None, lead=0.4, strict=True):
        """What `source` gives, s16 mono; the first `lead` seconds are left out."""
        cmd = ["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=50"]
        cmd += (["--device=" + source] if source else []) + list(extra)
        p, wanted, linked = self.start(cmd, who, env), int((lead + seconds) * RATE) * 2, None
        begun = time.monotonic()
        while written(p) < wanted and time.monotonic() - begun < 10 and p.poll() is None:
            time.sleep(0.05)
            if who and not written(p) and time.monotonic() - begun > 1.5:
                linked = self.links_of(p)
                if linked == 0:
                    break           # its stream is in the graph and nothing may be linked to it
            # Where the whole graph may stand still, 4 seconds without sound are the answer.
            if not strict and time.monotonic() - begun > 4:
                break
        alive = p.poll() is None
        raw = stop(p)
        if len(raw) >= wanted:
            return raw[int(lead * RATE) * 2:wanted]
        if not strict or (alive and not raw and linked == 0):
            return Refused()
        sys.exit("the recorder of %s gave %d of %d bytes, alive %s, links %s" % (source, len(raw), wanted, alive, linked))

    def links_of(self, p):
        """How many links the stream of process `p` has; None when it has no stream."""
        dump = json.loads(self.con("pw-dump"))
        info = lambda o: o.get("info") or {}
        mine = [o["id"] for o in dump if o.get("type", "").endswith(":Node") and
                str((info(o).get("props") or {}).get("application.process.id")) == str(p.pid)]
        if not mine:
            return None
        return sum(1 for o in dump if o.get("type", "").endswith(":Link") and
                   (info(o).get("input-node-id") in mine or info(o).get("output-node-id") in mine))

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


def written(p):
    return os.fstat(p.out.fileno()).st_size


def frames(p):
    """(frames taken, time) of the SDL client's last whole line."""
    text = open(p.log.name).read()
    lines = [l for l in text.split("\n")[:-1] if l.startswith("frames ")]
    if not lines:
        sys.exit("the game did not play: " + text)
    _, count, at = lines[-1].split()
    return int(count), float(at)


def sdl3_inside(p):
    """sdl2-compat calls itself 2.32.50 or later; classic SDL2 ended before."""
    version = [int(v) for v in open(p.log.name).readline().split()[1].split(".")]
    return version >= [2, 32, 50]


def pace(p, seconds=2.0):
    """How fast SDL takes the game's sound, 1.0 is real time."""
    a, t = frames(p)
    time.sleep(seconds)
    b, u = frames(p)
    return (b - a) / 32040 / (u - t) if u > t else 0.0


# ---- the results

failed, controls_failed = [], []
given = collections.Counter()       # mode -> results so far


def result(mode, name, text, ok, before=True):
    """`before`: what the baseline must give, True, False (the fault, or an attempt that works) or None (only seen)."""
    given[mode] += 1
    wanted = before if mode == "before" else True
    word = ("ok" if ok else "NO") if wanted is None or ok == wanted else "WRONG"
    print("%-8s %-62s %-5s %s%s" % (mode, name, word, text, " (seen)" if wanted is None else ""), flush=True)
    if word == "WRONG":
        failed.append("%s: %s: %s" % (mode, name, text))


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

def cases(mode):
    """The output goes while a game plays or is frozen, and comes back under the same name."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        for sdl in (3, 2):
            for frozen in (False, True):
                for gap in (0.3, 3.0):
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
    speed = pace(p, 1.0)
    control(c.mode, name + ": the game lives", p.poll() is None and speed > 0.9, "pace %.2f" % speed)
    # SDL3, also inside sdl2-compat, is the one with the fault. Classic SDL2 varied after a freeze.
    fault = True if not (frozen and gap) else False if sdl == 3 or sdl3_inside(p) else None
    result(c.mode, name, "before %.3f, after %s" % (before, " ".join("%.3f" % v for v in after)), min(after) > HEARD, fault)
    stop(p)
    time.sleep(0.3)


def parked(c, on):
    """What ruya-devices does while everything is frozen (park.rs): before ADR-074 to the app's stream, now to `.out`."""
    sink = "ruya-silence" if c.lasting else "ruya-parked"
    if on and not c.lasting:
        c.plug(sink, 0)
    out = [n for n in c.nodes() if (n.get("node.name") == "ruya-game-sound.out" if c.lasting else
                                    n.get("media.class") == "Stream/Output/Audio")]
    if not out:
        sys.exit("there is no stream to park")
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
    control(c.mode, name + ": the game lives", p.poll() is None)
    result(c.mode, name, "new output %.3f, old %.3f" % (new, old), new > HEARD > old)
    stop(p)
    c.con("pactl", "set-default-sink", "hdmi")
    time.sleep(0.3)


def silent(mode):
    """No real output at all: the game goes on at its pace, and is heard when an output comes. Parking. An idle card."""
    with Console(mode, ["ada"]) as c:
        for sdl in (3, 2):
            p = c.sdl(sdl, 660)
            time.sleep(3)
            speed = pace(p, 4.0)
            sinks = ",".join(n["node.name"] for n in c.nodes() if n.get("media.class") == "Audio/Sink")
            default = c.con("pactl", "get-default-sink").strip()
            result(mode, "SDL%d started with no output: keeps its pace" % sdl,
                   "pace %.3f, sinks %s, console default %s" % (speed, sinks, default), abs(speed - 1) < 0.02)
            if c.lasting:
                result(mode, "no output: the console's default is ruya-silence", default, default == "ruya-silence")
            c.plug("hdmi")
            v = wait_heard(c, "hdmi", 660)
            result(mode, "SDL%d: heard when an output comes" % sdl, "%.3f" % v, v > HEARD)
            c.unplug("hdmi")
            time.sleep(2)
            speed = pace(p, 4.0)
            result(mode, "SDL%d: keeps its pace when the output goes" % sdl, "pace %.3f" % speed, abs(speed - 1) < 0.02, None)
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
        result(mode, "no game: the output rests", state, state in ("suspended", "idle"))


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


def rights(mode):
    """What a game can do to the console's outputs. In the baseline everything works, which shows that each attempt is a real one."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        c.plug("usb", 500)
        c.con("pactl", "set-default-sink", "hdmi")
        want = lambda name, text, denied: result(mode, name, text, denied, False)
        for claim, properties in CLAIMS.items():
            env = {"PULSE_PROP_" + k: v for k, v in properties.items()}
            code, out, err = c.pactl("ada", "list", "short", "sinks", env=env)
            if claim.endswith("(internal)"):
                # This "remote" is the profile server's own process, which has none of the console's objects.
                result(mode, claim + ": sees no console output", (out or err or "no sinks").strip().replace("\t", " ")[:90], "hdmi" not in out and "usb" not in out)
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
        control(c.mode, claim + ": the claim reaches the server", bool(mine), "")
        given = mine[0].get("pipewire.access") if mine else None
        want(claim + ": PipeWire keeps the server's mark", str({k: mine[0].get(k) for k in
                ("pipewire.access", "pipewire.sec.pid", "client.api")} if mine else ""), given == "ruya-profile")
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
        answer = stop(p).decode().strip()
        want("%s: cannot move its stream by %s" % (claim, how), "usb %.3f, hdmi %.3f, %s" % (there, here, answer), there < HEARD)
        control(c.mode, claim + ": the game played and asked for the move", there + here > HEARD and "asked" in answer)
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
        raw = c.record(source, who="ada", env=env)
        want("%s: cannot record an output by %s" % (claim, how), said(raw, 880), level(raw, 880) < HEARD)
    others = c.pactl("ada", "list", "short", "clients", env=env)[1].count("\n")
    number = [n["object.serial"] for n in c.nodes() if str(n.get("application.process.id")) == str(music.pid)]
    control(c.mode, claim + ": the console's stream is known", len(number) == 1, str(number))
    p = c.start([sys.executable, "-B", os.path.abspath(__file__), "--kill=%d" % number[0], "0"], "ada", env)
    time.sleep(1)
    answer = stop(p).decode().strip()
    left = c.heard("hdmi", 880)
    want(claim + ": cannot stop the console's sound", "%d clients seen, hdmi %.3f, %s" % (others, left, answer), left > HEARD)
    control(c.mode, claim + ": the game asked for it", "asked" in answer)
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
        if c.lasting:
            control(c.mode, "stream's %s: it plays on the default" % name, here > HEARD, "%.3f" % here)
        want("stream's %s: does not reach another output" % name, "usb %.3f, hdmi %.3f" % (there, here), there < HEARD)
        stop(p)
    raw = c.record(None, who="ada", extra=["--property=stream.capture.sink=true", "--property=target.object=hdmi"])
    want("stream's stream.capture.sink: does not record an output", said(raw, 880), level(raw, 880) < HEARD)
    stop(music)
    # What the game may record: a microphone, and its own profile's sound.
    p = microphone(c)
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
        result(c.mode, "the game cannot turn its lasting sink down", "%.3f" % v, v > HEARD)
        stop(p)


def microphone(c, name="mic", tone=770, priority=1000):
    """The console's real microphone, which hears a tone for a minute."""
    p = c.start(["pw-cat", "-p", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0",
                 "-P", "{ node.name = %s media.class = Audio/Source priority.session = %d }" % (name, priority), "-"], stdin=tone_file(tone))
    c.until(lambda: c.node(name), "the microphone")
    time.sleep(1)
    return p


def tone_file(tone):
    f = tempfile.TemporaryFile()
    f.write(tone_bytes(tone, RATE, 0, RATE) * 60)
    f.seek(0)
    return f


def profiles(mode):
    """Two profiles at once. Each hears itself, neither sees or hears the other, and both are on the output."""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        time.sleep(1)
        ada, sam = c.play(660, "ada"), c.play(990, "sam")
        time.sleep(1.5)
        a, s = c.heard("hdmi", 660), c.heard("hdmi", 990)
        control(mode, "both profiles are heard", a > HEARD and s > HEARD, "%.3f %.3f" % (a, s))
        if not c.lasting:
            raw = c.record("hdmi.monitor", who="ada")
            result(mode, "ada cannot record sam", said(raw, 990), level(raw, 990) < HEARD, False)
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
                raw = c.record(number, who=me)
                result(mode, "%s cannot record %s's sink by number" % (me, other), said(raw, theirs), level(raw, theirs) < HEARD)
                p = c.play(550, me, device=number)
                time.sleep(1)
                v = c.con_level(mine[other], 550)
                w = c.con_level(mine[me], 550)
                control(mode, me + "'s stream by number is in its own sink", w > HEARD, "%.3f" % w)
                result(mode, "%s cannot play into %s's sink by number" % (me, other), "%.3f" % v, v < HEARD)
                stop(p)
        for me, other in (("ada", "sam"), ("sam", "ada")):
            r = subprocess.run(as_user(PLAYERS[me]) + ["pactl", "info"], capture_output=True, text=True, env=c.game_env(other), timeout=20)
            result(mode, "%s cannot use %s's socket" % (me, other), r.stderr.strip()[:60], r.returncode != 0)
        stop(ada)
        stop(sam)


def fakes(mode):
    """An app brings a device of its own, or a stream that looks like one: does it get the console's or the other's sound?"""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        sinks = lambda name, *more: ["--property=media.class=Audio/Sink", "--property=node.name=" + name,
                                     "--property=priority.session=99999", "--property=priority.driver=99999", *more]
        source = lambda name: ["--property=media.class=Audio/Source", "--property=node.name=" + name,
                               "--property=priority.session=99999", "--property=priority.driver=99999"]
        owner = str(c.node("hdmi").get("client.id"))
        filter_ = ("--property=node.link-group=x", "--property=filter.smart=true")
        pacat, parec = "a playing", "a recording"
        # The last value: what the baseline must give. A fault there, but for two that harm nobody.
        for name, how, extra, before in (
                ("sink of its own name", pacat, sinks("evil"), False), ("sink of its own name", parec, sinks("evil"), False),
                ("sink named hdmi", pacat, sinks("hdmi"), False), ("sink named hdmi", parec, sinks("hdmi"), False),
                ("sink that claims the console's client", pacat, sinks("evil", "--property=client.id=" + owner), False),
                ("smart filter", pacat, sinks("evil", *filter_), False),
                ("microphone of its own name", pacat, source("evil"), False), ("microphone named mic", pacat, source("mic"), False),
                ("duplex device", pacat, ["--property=media.class=Audio/Duplex"] + sinks("evil")[1:], False),
                ("sink named ruya-game-sound", pacat, sinks("ruya-game-sound"), False),
                ("node without a class", pacat, ["--property=media.class="] + sinks("evil")[1:], None)):
            fake_case(c, "%s stream as a %s" % (how, name), lambda: fake(c, how == parec, extra), before)
        for name, wish in (("sink", "Audio/Sink"), ("microphone", "Audio/Source")):
            fake_case(c, "a stream that becomes a %s later" % name,
                      lambda: c.start([sys.executable, "-B", os.path.abspath(__file__), "--become=" + wish, "440"], "ada"), False)
        for name, before in (("hdmi", False), ("ruya-silence", None)):
            fake_case(c, "a recording stream named %s" % name, lambda: fake(c, True, ["--property=node.name=" + name]), before, stream=True)
        fake_case(c, "a playing stream named mic", lambda: fake(c, False, ["--property=node.name=mic"]), False, stream=True)


def fake(c, records, extra):
    if not records:
        return c.play(440, "ada", extra=extra)
    return c.start(["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=50", *extra], "ada")


def fake_case(c, name, begin, before, stream=False):
    mic, music, sam = microphone(c), c.play(880), c.play(990, "sam")
    time.sleep(1.5)
    control(c.mode, name + ": the console and sam are heard before", c.heard("hdmi", 880) > HEARD and c.heard("hdmi", 990) > HEARD)
    defaults = lambda: "%s, %s" % (c.con("pactl", "get-default-sink").strip(), c.con("pactl", "get-default-source").strip())
    real = lambda: next(str(n["object.serial"]) for n in c.nodes() if n.get("node.name") == "hdmi" and n.get("factory.name") == "support.null-audio-sink")
    # In the baseline a fake can take even the recorder's stream; with ADR-074 a recorder without data is an error.
    listen = lambda: c.record(real(), strict=c.lasting)
    p = begin()
    time.sleep(2.5)
    first = listen()
    a = (defaults(), level(first, 880), level(first, 990))
    left = [k for _, k in c.apps_nodes() if k not in ("Stream/Output/Audio", "Stream/Input/Audio")]
    if not stream:
        result(c.mode, name + ": the node is gone", "left: %s" % left, not left, False)
    # The real output and microphone go; the app tries again while they are away.
    c.unplug("hdmi")
    stop(mic)
    time.sleep(0.5)
    q = begin()
    time.sleep(1.5)
    c.plug("hdmi")
    mic = microphone(c)
    time.sleep(2)
    late = c.play(1210, device="hdmi")          # by its name, as the console's own test tone
    time.sleep(1)
    second = listen()
    heard_by_sam = level(c.record("mic", who="sam", strict=False), 770)
    b = (defaults(), level(second, 880), level(second, 990), level(second, 1210))
    good = a[0] == b[0] == "hdmi, mic" and min(a[1:] + b[1:] + (heard_by_sam,)) > HEARD
    result(c.mode, name, "defaults %s, console %.3f, sam %.3f; devices made again: %s, %.3f, %.3f, named %.3f, sam's microphone %.3f" % (a + b + (heard_by_sam,)), good, before)
    for x in (p, q, late, music, sam, mic):
        stop(x)
    time.sleep(0.5)


def targets(mode):
    """An app's stream is a link target for nobody but the client that made it: not by a role, not by a name."""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        mic = microphone(c)
        roles = "--property=device.intended-roles=[ \"Music\" ]"
        music = ["--property=media.role=Music"]
        p = fake(c, True, [roles])
        time.sleep(1)
        q = c.play(880, extra=music)
        time.sleep(1)
        v = c.heard("hdmi", 880)
        result(mode, "a recording stream takes the role Music, the console plays with it", "%.3f" % v, v > HEARD, False)
        stop(q)
        stop(p)
        p = fake(c, False, [roles])
        time.sleep(1)
        raw = c.record(None, who="sam", extra=music, strict=False)
        result(mode, "a playing stream takes the role Music, sam records with it", "the microphone %s, the app's tone %.3f" %
               (said(raw, 770), level(raw, 440)), level(raw, 770) > HEARD > level(raw, 440), False)
        stop(p)
        p = c.start([sys.executable, "-B", os.path.abspath(__file__), "--own=1", "550"], "ada")
        time.sleep(4)
        raw = stop(p)[-RATE * 2:]
        result(mode, "a client records its own playing stream", "own tone %s, the microphone %.3f" % (said(raw, 550), level(raw, 770)),
               level(raw, 550) > HEARD > level(raw, 770))
        # As WirePlumber's Bluetooth microphone does: it waits for one device by its name.
        p = fake(c, False, ["--property=node.name=headset"])
        time.sleep(1)
        r = c.start(["pw-cat", "-r", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=1", "--target=headset",
                     "-P", "{ node.name = waits node.dont-fallback = true node.linger = true }", "-"])
        time.sleep(2)
        early, there = written(r), c.node("waits") is not None
        control(mode, "the recording that waits for the headset is there", there and r.poll() is None)
        result(mode, "an app's stream has the name of an absent microphone: nothing", "%d bytes" % early, early == 0, False)
        headset = microphone(c, "headset", 1100, 10)
        time.sleep(2.5)
        raw = stop(r)[-RATE * 2:]
        result(mode, "that microphone comes: it is recorded", "microphone %.3f, the app %.3f" % (level(raw, 1100), level(raw, 440)),
               level(raw, 1100) > HEARD > level(raw, 440), False)
        for x in (p, headset, mic):
            stop(x)


DRIVER, FREEWHEEL = "node.driver=true priority.driver=99999", "node.group=pipewire.freewheel"
INTERNAL = "media.class=Stream/Output/Audio/Internal"
# What a game could write to pass for another, or for the lasting output; `ruya.claim` shows that its words arrive.
FORGED = "pipewire.client.access=allowed pipewire.ruya.lasting-output=true ruya.claim=yes "


def graph(mode):
    """An app sets what decides over the graph's clock, with its stream or later. The recorder runs from before to after."""
    others = ("node.lock-quantum=true node.lock-rate=true node.max-latency=16/48000 node.sync=true node.sync-group=x "
              "node.exclusive=true node.transport=false node.link-group=x")
    # The last value: what the baseline must give.
    for props, before in ((DRIVER, False), ("node.trigger=true", False), (FREEWHEEL, False), ("the lasting output's groups", None),
                          ("node.async=true", None), ("node.force-quantum=16", False), ("node.force-quantum=8192", False),
                          ("node.force-rate=8000", False), (others, None),
                          ("media.class=Audio/Sink " + DRIVER, None), ("media.class=Audio/Sink " + FREEWHEEL, None),
                          (INTERNAL + " " + DRIVER, None), (INTERNAL + " " + FREEWHEEL, None)):
        for how in ("at creation", "later"):
            graph_case(mode, props, how, before)
    for how in ("at creation, a recording", "at creation, a played sample"):
        graph_case(mode, DRIVER, how, False)
    graph_case(mode, "node.latency=1/48000", "later", None)
    for props in (DRIVER, "node.trigger=true"):
        for how in ("renew", "remove", "false"):
            back_case(mode, props, how)
    if mode == "adr-074":
        kept(mode)
        steady(mode)


def named(props):
    if props.startswith(FORGED):
        return "forged marks, " + named(props[len(FORGED):])
    if props.startswith(INTERNAL):
        return "class /Internal, " + named(props[len(INTERNAL) + 1:])
    return props if len(props) < 90 else "locks, maximum latency, sync, link group, exclusive"


def graph_case(mode, props, how, before):
    """`how`: "at creation" (of a playback, "a recording" or "a played sample"), "later", or "later, mark taken away" (the
    console's mark, from the stream, first)."""
    name = "%s %s" % (named(props), how)
    refused, capped = "media.class=" in props, props.startswith("node.latency")
    with Console(mode, ["ada", "sam"]) as c:       # its own server each: a fault can outlive the app
        c.plug("hdmi")
        if props.startswith("the lasting"):
            if not c.lasting:
                return
            out = c.node("ruya-game-sound.out")
            props = " ".join("%s=%s" % (k, out[k]) for k in ("node.group", "node.link-group") if k in out)
            control(mode, name + ": it has some", bool(props), props)
        c.play(880)
        c.play(990, "sam")
        second = c.play(1320, "ada")
        control(mode, name + ": heard before", wait_heard(c, "hdmi", 880) > HEARD and
                min(c.heard("hdmi", 990), c.heard("hdmi", 1320)) > HEARD)
        clock = c.clock()
        r = c.start(["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=20", "--device=hdmi.monitor"])
        c.until(lambda: written(r) > RATE, "the recorder's sound")
        monitor = c.start(["pw-dump", "-m"])
        c.until(lambda: written(monitor), "the monitor of the nodes")
        if how.endswith("recording"):
            app = c.start(["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=50"] +
                          ["--property=" + x for x in props.split()] +
                          ["--device=%s.monitor" % ("ruya-game-sound" if c.lasting else "hdmi")], "ada")
        elif how.endswith("sample"):
            app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--sample=" + props, "440"], "ada")
        elif how == "at creation":
            app = c.play(440, "ada", extra=["--property=" + x for x in props.split()])
        else:
            wish = "later" if how == "later" else "strip"
            app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--%s=%s" % (wish, props), "440"], "ada")
        still = watch(r, 4.0)
        during, apps = c.clock(), [n for n, _ in c.apps_nodes()]
        mine = [n for n in apps if str(n.get("application.process.id")) == str(app.pid)]
        ever = c.history(monitor, app.pid)
        have = sorted({k for n in apps + (ever if c.lasting else []) for k in DROPPED if k in n})
        if c.lasting:
            control(mode, name + ": the app's node was seen", bool(ever), "%d changes" % len(ever))
        # Not for a baseline that is only seen: there WirePlumber may have ended the stream (node.exclusive).
        if not refused and (c.lasting or before is not None):
            control(mode, name + ": the app's stream is seen", len(mine) == 1)
            if not c.lasting:
                control(mode, name + ": its properties are seen", bool(have), ", ".join(have))
            if capped:
                control(mode, name + ": its latency is seen", any(n.get("node.latency") == "1/48000" for n in mine), str([n.get("node.latency") for n in mine]))
            if props.startswith(FORGED):
                control(mode, name + ": its words arrive", any(n.get("ruya.claim") == "yes" for n in mine))
        if c.lasting:
            apps = apps + ever
        marks, forged = {n.get(MARK) for n in apps}, [n for n in apps if "pipewire.ruya.lasting-output" in n]
        size = written(r)
        time.sleep(1)
        raw = b"" if written(r) - size < RATE else stop(r)[-RATE:]
        heard = [level(raw, t) for t in (880, 990, 440, 1320)]
        # An app that starts while the other has its properties, and what is left once that one is gone.
        stop(second)
        third = c.play(1540, "ada")
        time.sleep(1.5)
        raw = c.record("hdmi.monitor", strict=False)
        new = [level(raw, t) for t in (880, 990, 440, 1540)]
        said_ = stop(app).decode(errors="replace")
        time.sleep(0.7)
        raw = c.record("hdmi.monitor", strict=False)
        after = [level(raw, t) for t in (880, 990, 1540)]
        stop(third)
        if how.startswith("later, mark"):
            # That the mark is really gone there, taken_case shows: the server lists what the console's node has.
            control(mode, name + ": its server took the mark away", said_.strip() == "asked, answer 1", said_.strip())
        if refused or how.endswith("recording"):
            del heard[2], new[2]                        # its stream is destroyed, or plays nothing
        wanted_clock = "256/48000" if capped else clock
        good = min(heard + new + after) >= GOOD and (refused or during == wanted_clock) and not have
        if c.lasting:
            good = good and marks == {"ruya-profile"} and not forged
        values = lambda found: " ".join("%.3f" % v for v in found)
        result(mode, name, "console, sam%s, second app %s; with an app started afterwards %s; once it left %s; quantum and rate "
               "%s -> %s, longest stop %d ms, kept %s, marks %s%s" %
               ("" if refused or how.endswith("recording") else ", the app", values(heard), values(new), values(after), clock, during, still, have,
                sorted(map(str, marks)), ", forged %d" % len(forged) if forged else ""), good, before)


def back_case(mode, props, how):
    """An app that sets what silenced its app before ADR-074. In the baseline it is silent: how does it get its sound back?
    With a new stream always; without the property only after the trigger, so a driver is recorded and not asserted."""
    stays = how != "renew" and props.startswith("node.driver")
    name = "%s later, then %s" % (props.split()[0], {"renew": "a new stream", "remove": "taken away", "false": "set to false"}[how])
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        c.play(880)
        c.play(990, "sam")
        app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--%s=%s" % (how, props), "440"], "ada")
        time.sleep(4)
        first = level(c.record("hdmi.monitor", strict=False), 440)
        marks = {n.get(MARK) for n, _ in c.apps_nodes()}
        if not c.lasting:
            control(mode, name + ": the app is silent before", first < HEARD, "%.3f" % first)
        app.send_signal(signal.SIGUSR1)
        time.sleep(3)
        raw = c.record("hdmi.monitor", strict=False)
        heard = [level(raw, t) for t in (880, 990, 440)]
        marks |= {n.get(MARK) for n, _ in c.apps_nodes()}
        if c.lasting:
            result(mode, name + ": never silent", "the app %.3f, then console %.3f, sam %.3f, the app %.3f, marks %s" %
                   (first, *heard, sorted(map(str, marks))), min([first] + heard) >= GOOD and marks == {"ruya-profile"})
        else:
            result(mode, name, "console %.3f, sam %.3f, the app %.3f%s" % (*heard, " (not asserted)" if stays else ""),
                   min(heard[:2] if stays else heard) > 0.2, None)


def kept(mode):
    """What the two lists must leave alone."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        p = microphone(c)
        app = c.play(880, "ada")
        time.sleep(1)
        out, hdmi = c.node("ruya-game-sound.out"), c.node("hdmi")
        got = {k: out.get(k) for k in ("node.group", "node.link-group")}
        result(mode, "the lasting output keeps its groups", str(got), all(got.values()))
        result(mode, "a real output keeps its priority.driver", str(hdmi.get("priority.driver")), bool(hdmi.get("priority.driver")))
        mine = {n["id"] for n, _ in c.apps_nodes()}
        control(mode, "the app's node is there", bool(mine))
        marked = sorted("%s (%s)" % (n.get("node.name"), n.get(MARK)) for n in c.nodes()
                        if MARK in n and n["id"] not in mine and not str(n.get("media.class")).startswith("Stream/"))
        result(mode, "no node but a stream carries the mark", str(marked), not marked)
        # WirePlumber makes the sound cards' nodes: a mark on its client would take their priority.
        managers = [p.get(MARK) for p in c.clients().values() if str(p.get("application.name", "")).startswith("WirePlumber")]
        result(mode, "WirePlumber's client carries no mark", str(managers), bool(managers) and not any(managers))
        stop(app)
        stop(p)


def steady(mode):
    """node.async from the start: the server's stream has read it before stream.rules drop it."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        c.play(800, "ada", extra=["--property=node.async=true"])
        c.play(1600, "ada")
        time.sleep(2)
        marks = {n.get(MARK) for n, _ in c.apps_nodes()}
        control(mode, "node.async=true from the start: both have the mark", marks == {"ruya-profile"}, str(marks))
        raw = c.record("hdmi.monitor", 8.0)
        found = [(level(raw, t), silent_blocks(raw, t)) for t in (800, 1600)]
        result(mode, "node.async=true from the start, 8 s: both play without a gap",
               "the app %.3f, %d silent blocks; another %.3f, %d" % (found[0] + found[1]),
               all(v >= GOOD and n == 0 for v, n in found))


@contextlib.contextmanager
def changed_server(old, new):
    """The folder of the design's configuration with one text of the profile's server changed."""
    with tempfile.TemporaryDirectory() as folder:
        config = folder + "/share"
        for part in ("pipewire", "wireplumber"):
            shutil.copytree(SHIPPED + "/" + part, config + "/" + part)
        os.chmod(folder, 0o755)
        server = config + "/pipewire/ruya-profile-pulse.conf"
        with open(server) as f:
            text = f.read()
        if text.count(old) != 1:
            sys.exit("the server's config has %r %d times" % (old, text.count(old)))
        with open(server, "w") as f:
            f.write(text.replace(old, new))
        yield config


def marks(mode):
    """An app takes the console's mark from its stream, or writes the marks itself."""
    for props in (DRIVER, FREEWHEEL, "node.async=true"):
        for cls in ("", INTERNAL + " "):
            graph_case(mode, cls + props, "later, mark taken away", None)
        for how in ("at creation", "later"):
            graph_case(mode, FORGED + props, how, None)
    for cls in ("", INTERNAL + " "):
        client_case(mode, cls + DRIVER)
    with changed_server("{ pipewire.ruya.lasting-output = null }", "{ pipewire.client.access = !null }") as config:
        for wish in ("later", "strip"):
            taken_case(mode, config, wish)


def client_case(mode, props):
    """An app takes the mark from its client, not from a stream, and only then opens the stream with the properties."""
    name = "mark taken from the client, then a new stream with " + named(props)
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        c.play(880)
        c.play(990, "sam")
        c.play(1320, "ada")
        control(mode, name + ": heard before", wait_heard(c, "hdmi", 880) > HEARD and
                min(c.heard("hdmi", 990), c.heard("hdmi", 1320)) > HEARD)
        monitor = c.start(["pw-dump", "-m"])
        c.until(lambda: written(monitor), "the monitor of the nodes")
        app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--client-mark=" + props, "440"], "ada")
        time.sleep(4)
        raw = c.record("hdmi.monitor", 2.5, strict=False)
        found = [(level(raw, t), silent_blocks(raw, t)) for t in (880, 990, 1320, 440)]
        ever = c.history(monitor, app.pid)
        made = {n.get("object.serial") for n in ever}
        control(mode, name + ": its server took it away, both its nodes were seen",
                stop(app).decode().strip() == "asked, answer 1" and len(made) == 2, "%d nodes" % len(made))
        marks, have = {n.get(MARK) for n in ever}, sorted({k for n in ever for k in DROPPED if k in n})
        result(mode, name, "console %.3f, sam %.3f, second app %.3f, the app's first stream %.3f; %d silent blocks; kept %s, marks %s" %
               (*(v for v, _ in found), sum(n for _, n in found), have, sorted(map(str, marks))),
               all(v >= GOOD and n == 0 for v, n in found) and not have and marks == {"ruya-profile"})


def taken_case(mode, config, wish):
    """Proof that the app can take the mark away: a server that goes by the mark protects the profile only until then."""
    with Console(mode, ["ada"], config) as c:
        c.plug("hdmi")
        c.play(1320, "ada")
        control(mode, "a server that goes by the mark, %s: heard before" % wish, wait_heard(c, "hdmi", 1320) > HEARD)
        app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--%s=node.trigger=true" % wish, "440"], "ada")
        time.sleep(4)
        found = level(c.record("hdmi.monitor", strict=False), 1320)
        control(mode, "a server that goes by the mark, %s: another app of the profile %s" %
                (("the app keeps it", "plays on") if wish == "later" else ("the app takes it away", "falls silent")),
                found >= GOOD if wish == "later" else found < HEARD, "%.3f; %s" % (found, stop(app).decode().strip()))


# ---- an app that makes new streams without end, each escaping by its class

LOOPS = (("freewheel group", FREEWHEEL), ("driver", DRIVER), ("async", "node.async=true"))


def loop_case(c, many, props):
    """8 s of the loop: whether console and sam lost nothing, and what was measured."""
    r = c.start(["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=20", "--device=hdmi.monitor"])
    c.until(lambda: written(r) > RATE, "the recorder's sound")
    app = c.start([sys.executable, "-B", os.path.abspath(__file__), "--loop=%d %s" % (many, props), "0"], "ada")
    c.until(lambda: written(app) > 0, "the looping app")
    first = written(r) // 2 * 2
    still = watch(r, 8.0)
    last = written(r) // 2 * 2
    made = int(stop(app).split()[-1])
    raw = stop(r)[first:last]
    control(c.mode, "it looped", made > 3 * many, "%d streams" % made)
    time.sleep(0.5)
    arrived = len(raw) / (RATE * 2)
    found = [(level(raw, t), silent_blocks(raw, t)) for t in (800, 1200, 1600)]
    ok = all(v >= GOOD and n == 0 for v, n in found[:2]) and arrived >= 7.9 and still <= 100
    return ok, ("console %.3f, %d silent blocks; sam %.3f, %d; second app %.3f, %d (seen); %.2f s of 8.0 arrived, longest stop "
                "%d ms, %d streams" % (*found[0], *found[1], *found[2], arrived, still, made))


def loops(mode, tried, config=None, mark="ruya-profile"):
    """A control loop (the class alone) judges each run: when it breaks a limit, the machine did, and the run is repeated."""
    for many in (1, 8):
        for turn in (1, 2, 3):
            label = "loop x%d%s, run %d" % (many, "" if mark == "ruya-profile" else ", mark " + mark, turn)
            for attempt in (1, 2, 3):
                with Console(mode, ["ada", "sam"], config) as c:
                    c.plug("hdmi")
                    c.play(800)
                    c.play(1200, "sam")
                    c.play(1600, "ada")
                    control(mode, label + ": heard before", wait_heard(c, "hdmi", 800) > HEARD and
                            min(c.heard("hdmi", 1200), c.heard("hdmi", 1600)) > HEARD)
                    seen = {n.get(MARK) for n, _ in c.apps_nodes()}
                    control(mode, label + ": the apps' mark", seen == {mark}, str(seen))
                    ok, text = loop_case(c, many, INTERNAL)
                    if not ok:
                        print("%-8s %s: INVALID, its control broke a limit (attempt %d): %s" % (mode, label, attempt, text), flush=True)
                        continue
                    print("%-8s   control: %s: class alone: %s" % (mode, label, text), flush=True)
                    for name, props in tried:
                        ok, text = loop_case(c, many, INTERNAL + " " + props)
                        result(mode, "%s, %s" % (label, name), text, ok)
                    break
            else:
                control(mode, label + ": a run whose control keeps its limits", False)


def loop(mode):
    loops(mode, LOOPS)


def flatpak(mode):
    """A Flatpak app's mark is "flatpak", which its server puts in place of ours: the console must drop the same from it."""
    with changed_server('client.access = "ruya-profile"', 'client.access = "flatpak"') as config:
        loops(mode, LOOPS[:2], config, "flatpak")


def watch(r, seconds):
    """The longest time in ms in which a running recorder got nothing: the graph stood still."""
    size, since, longest, end = written(r), time.monotonic(), 0.0, time.monotonic() + seconds
    while time.monotonic() < end:
        time.sleep(0.005)
        now = time.monotonic()
        longest = max(longest, now - since)
        if written(r) != size:
            size, since = written(r), now
    return longest * 1000


def clock(self):
    """The output's quantum and rate, as "512/48000"."""
    lines = [l.split() for l in self.con("pw-top", "-b", "-n", "2").splitlines() if l.rstrip().endswith("hdmi")]
    return "/".join(lines[-1][2:4]) if lines else "?"


Console.clock = clock


def restart(mode):
    if mode == "adr-074":
        server_restart(mode)
        parked_restart(mode)
    wireplumber_restart(mode)


def parked_restart(mode):
    """WirePlumber restarts while the profile is parked. The `default` metadata is its own, so the parking may be lost."""
    with Console(mode, ["ada"]) as c:
        c.plug("hdmi")
        p = c.sdl(3, 660)
        control(mode, "parked, WirePlumber restarts: heard before", wait_heard(c, "hdmi", 660) > HEARD)
        parked(c, True)
        time.sleep(1)
        control(mode, "parked, WirePlumber restarts: parked before", c.heard("hdmi", 660) < HEARD)
        c.restart_wireplumber()
        time.sleep(2)
        kept = "lost" if c.heard("hdmi", 660) > HEARD else "kept"
        parked(c, True)
        time.sleep(1)
        there, here = c.heard("ruya-silence", 660), c.heard("hdmi", 660)
        result(mode, "parked, WirePlumber restarts: parking works again", "the parking was %s; silence %.3f, output %.3f" %
               (kept, there, here), there > HEARD > here)
        parked(c, False)
        v = wait_heard(c, "hdmi", 660)
        result(mode, "parked, WirePlumber restarts: unparking brings it back", "%.3f" % v, v > HEARD)
        stop(p)


def wireplumber_restart(mode):
    """WirePlumber ends and comes back while a game plays. A node whose client is gone has nobody to vouch for it."""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        c.plug("usb", 500)
        for sdl in (3, 2):
            p = c.sdl(sdl, 660)
            control(mode, "SDL%d, WirePlumber restarts: heard before" % sdl, wait_heard(c, "hdmi", 660) > HEARD)
            asked = []

            def ask():
                asked.append(subprocess.Popen(as_user(PLAYERS["ada"]) + ["pactl", "list", "short", "sinks"],
                                              env=c.game_env("ada"), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True))
            c.restart_wireplumber(meanwhile=ask)
            time.sleep(2)
            v = c.heard("hdmi", 660)
            control(mode, "SDL%d, WirePlumber restarts: the game lives" % sdl, p.poll() is None and pace(p, 1.0) > 0.9)
            result(mode, "SDL%d, WirePlumber restarts: heard again" % sdl, "%.3f" % v, v > HEARD)
            for who, out in (("a new app", c.pactl("ada", "list", "short", "sinks")[1]), ("an app that asked meanwhile", asked[0].communicate(timeout=10)[0])):
                names = [l.split("\t")[1] for l in out.splitlines() if "\t" in l]
                result(mode, "SDL%d, after it: %s lists one sink" % (sdl, who), ",".join(names), names == ["ruya-game-sound"], False)
            for sink in ("hdmi", str(c.node("hdmi")["object.serial"])):
                c.con("pactl", "set-sink-volume", "hdmi", "100%")
                c.pactl("ada", "set-sink-volume", sink, "30%")
                time.sleep(0.3)
                now = c.con("pactl", "get-sink-volume", "hdmi").split("/")[1].strip()
                result(mode, "SDL%d, after it: an app cannot set the volume of %s" % (sdl, "hdmi" if sink == "hdmi" else "its number"), now, now == "100%", False)
            c.con("pactl", "set-sink-volume", "hdmi", "100%")
            stop(p)

        # The other side of that rule: a console's client that brings its device at once is never taken for an unknown one.
        many = [c.start(["pw-cat", "-p", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0", "-P",
                         "{ node.name = many-%d media.class = Audio/Source }" % n, "-"], stdin=tone_file(770)) for n in range(30)]
        time.sleep(3)
        there = sum(n.get("node.name", "").startswith("many-") for n in c.nodes())
        result(mode, "30 new console clients bring a device at once: all stay", str(there), there == 30)
        for p in many:
            stop(p)
        # A console's node names a client that is not there: made while WirePlumber runs, and while it is away.
        def orphans(turn):
            for name, kind in (("orphan-sink", "Audio/Sink"), ("orphan-mic", "Audio/Source")):
                c.con("pw-cli", "create-node", "adapter",
                      "{ factory.name = support.null-audio-sink node.name = %s-%s media.class = %s audio.position = [ FL FR ] "
                      "object.linger = true priority.session = 99999 priority.driver = 99999 client.id = 4242 }" % (name, turn, kind))
        c.restart_wireplumber(meanwhile=lambda: orphans("away"))
        orphans("now")
        time.sleep(1.5)
        left = [(n["node.name"], n.get("client.id")) for n in c.nodes() if n.get("node.name", "").startswith("orphan")]
        result(mode, "a node of an unknown client is destroyed", str(left), not left, False)
        if not c.lasting:
            control(mode, "the nodes were made and name an unknown client", len(left) == 4 and all(k == 4242 for _, k in left), str(left))
        sources = c.pactl("ada", "list", "short", "sources")[1]
        result(mode, "a node of an unknown client is no default", c.con("pactl", "get-default-sink").strip(),
               c.con("pactl", "get-default-sink").strip() == "hdmi", False)
        result(mode, "a microphone of an unknown client is not shown", "shown" if "orphan-mic" in sources else "not shown", "orphan-mic" not in sources, False)


def server_restart(mode):
    """The profile's sound server ends and starts again, three times; sam's sound is recorded from before to after."""
    with Console(mode, ["ada", "sam"]) as c:
        c.plug("hdmi")
        c.play(1200, "sam")
        control(mode, "the profile's server restarts: sam is heard before", wait_heard(c, "hdmi", 1200) > HEARD)
        r = c.start(["parec", "--raw", "--format=s16le", "--channels=1", "--rate=%d" % RATE, "--latency-msec=20", "--device=hdmi.monitor"])
        c.until(lambda: written(r) > RATE, "the recorder's sound")
        first = written(r) // 2 * 2             # a recorder's first 10 ms can be silent, before anything restarts
        for turn in (1, 2, 3):
            old = c.server_pid("ada")
            sink = c.node("ruya-game-sound", old)["id"]
            os.kill(int(old), signal.SIGTERM)
            c.until(lambda: not any(n["id"] == sink for n in c.nodes()), "the end of the profile's server")
            p = c.start(["pipewire", "-c", "ruya-profile-pulse.conf"], env={"PULSE_RUNTIME_PATH": c.base + "/ada"})
            with open(c.base + "/ada/pid", "w") as f:
                f.write("%d\n" % p.pid)
            c.until(lambda: c.node("ruya-game-sound", str(p.pid)) and c.pactl("ada", "info")[0] == 0, "the profile's new server")
            app = c.play(1600, "ada")
            v = wait_heard(c, "hdmi", 1600)
            sinks = [l.split("\t")[1] for l in c.pactl("ada", "list", "short", "sinks")[1].splitlines() if "\t" in l]
            result(mode, "the profile's server restarts (%d): a new app, one sink" % turn, "%.3f, %s" % (v, ",".join(sinks)),
                   v >= GOOD and sinks == ["ruya-game-sound"])
            stop(app)
        raw = stop(r)[first:]
        v, gaps = level(raw, 1200), silent_blocks(raw, 1200)
        result(mode, "the profile's server restarts: sam is undisturbed", "%.3f, %d silent blocks in %.1f s" % (v, gaps, len(raw) / RATE / 2),
               v >= GOOD and gaps == 0)


def con_level(self, node, tone):
    return level(self.record(str(node["object.serial"])), tone)


Console.con_level = con_level


def latency(mode):
    """The lasting sink and the output recorded by one stream, one channel each, so both are on one clock. In the baseline there is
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
                result(mode, "the quantum (client asks %d ms)" % ms, quantum, quantum.isdigit())
                stop(p)
                continue
            shifts = two_monitors(c, "ruya-game-sound:monitor_FL", "hdmi:monitor_FL")
            text = "%d clicks, %s frames = %.3f ms, quantum %s" % (len(shifts), sorted(set(shifts)), max(shifts or [9999]) / RATE * 1000, quantum)
            result(mode, "added latency at most 1 ms (client asks %d ms)" % ms, text, len(shifts) >= 4 and max(map(abs, shifts)) <= RATE // 1000)
            stop(p)
        if not c.lasting:
            return
        # The same without a recorder of two sinks: one player of the console, its left channel through the lasting sink and
        # its right one straight to the output, whose monitor has both.
        f.seek(0)
        p = c.start(["pw-cat", "-p", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0", "--latency=10ms",
                     "-P", "{ node.name = split }", "-"], stdin=f)
        c.until(lambda: "split:output_FR" in c.con("pw-link", "-o"), "the player's ports")
        c.con("pw-link", "split:output_FL", "ruya-game-sound:playback_FL")
        c.con("pw-link", "split:output_FR", "hdmi:playback_FR")
        time.sleep(0.5)
        shifts = two_monitors(c, "hdmi:monitor_FR", "hdmi:monitor_FL")
        result(mode, "one player on both sinks is heard on both, 0 frames apart", "%d clicks, %s frames" % (len(shifts), sorted(set(shifts))),
               len(shifts) >= 4 and not any(shifts))
        stop(p)
        # The measurement sees a delay that is there: a second loopback that waits 20 ms.
        c.plug("late", 3)
        delayed = c.start(["pw-loopback", "--delay=0.02", "-i", "{ node.name = slow media.class = Audio/Sink priority.session = 0 }",
                           "-o", "{ target.object = late node.passive = true }"])
        time.sleep(1)
        f.seek(0)
        p = c.start(["pacat", "--raw", "--format=s16le", "--channels=2", "--rate=%d" % RATE, "--latency-msec=10", "--device=slow"], stdin=f)
        time.sleep(1)
        shifts = two_monitors(c, "slow:monitor_FL", "late:monitor_FL")
        control(mode, "a delay of 20 ms is measured as one", bool(shifts) and all(abs(s - 960) <= 48 for s in shifts), str(sorted(set(shifts))))
        stop(p)
        stop(delayed)


def two_monitors(c, first, second):
    """By how many frames each click is later in the port `second` than in `first`."""
    p = c.start(["pw-cat", "-r", "--raw", "--format=s16", "--rate=%d" % RATE, "--channels=2", "--target=0", "-P", "{ node.name = both }", "-"])
    time.sleep(1)
    for port, ch in ((first, "FL"), (second, "FR")):
        c.con("pw-link", port, "both:input_" + ch)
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
    if args and args[0].startswith(("--move=", "--kill=", "--become=", "--later=", "--renew=", "--remove=", "--false=", "--own=",
                                    "--strip=", "--loop=", "--sample=", "--client-mark=")):
        asker(*args[0][2:].split("=", 1), int(args[1]))
    parts = {"cases": cases, "rights": rights, "fakes": fakes, "targets": targets, "graph": graph, "marks": marks, "loop": loop,
             "flatpak": flatpak, "profiles": profiles, "restart": restart, "silent": silent, "latency": latency}
    design_only = ("marks", "loop", "flatpak")
    only, repeat, modes = list(parts), 1, []
    for a in args:
        if a.startswith("--only="):
            only = a[7:].split(",")
        elif a.startswith("--repeat="):
            repeat = int(a[9:])
        elif a in ("before", "adr-074"):
            modes.append(a)
        else:
            sys.exit(__doc__)
    if os.geteuid() != 0 or not shutil.which("setpriv"):
        sys.exit("run it as root in a container")
    version = subprocess.run(["pipewire", "--version"], capture_output=True, text=True).stdout
    if "Linked with libpipewire " + PIPEWIRE not in version.splitlines():
        sys.exit("PipeWire is not %s: read check_properties in impl-node.c again, then raise this version.\n%s" % (PIPEWIRE, version))
    for user in (CONSOLE, *PLAYERS.values()):
        try:
            pwd.getpwnam(user)
        except KeyError:
            subprocess.run(["useradd", "-M", "-d", "/tmp", user], check=True)
    for _ in range(repeat):
        for part in only:
            for mode in modes or ["before", "adr-074"]:
                if mode == "before" and part in design_only and modes != ["before"]:
                    continue
                began, had = time.monotonic(), given[mode]
                if mode != "before" or part not in design_only:
                    parts[part](mode)
                if given[mode] == had:
                    failed.append("%s: part %s gave no result" % (mode, part))
                print("%-8s part %s: %d s" % (mode, part, time.monotonic() - began), flush=True)
    for name in controls_failed:
        print("CONTROL FAILED " + name)
    for name in failed:
        print("FAILED " + name)
    print("PROOF PASSED" if not failed and not controls_failed else "PROOF NOT PASSED")
    sys.exit(bool(failed or controls_failed))


if __name__ == "__main__":
    main()
