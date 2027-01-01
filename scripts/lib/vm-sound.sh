# vm-sound.sh: an app's sound in a VM check (sourced; vm-session-check.sh and vm-power-saving-check.sh, RUY-2536). Apps
# play through their profile's own sound server (ruya-pulse@<user>, ADR-010) into its lasting output (ADR-074); the
# console's PipeWire is ruya-shell's. vm-queue.ps1 copies this file to /root/lib/. Needs python3 and libpulse, as the
# image has them.

# A PulseAudio playback client (python3 + libpulse-simple) that plays a tone of <hz> at a tenth of full scale, or
# silence for 0, until it is killed. Its command line has the name ruya-check-tone.
tone_py='
import array, ctypes, math, sys
class Spec(ctypes.Structure):
    _fields_ = [("format", ctypes.c_int), ("rate", ctypes.c_uint32), ("channels", ctypes.c_uint8)]
pa = ctypes.CDLL("libpulse-simple.so.0")
pa.pa_simple_new.restype = ctypes.c_void_p
err = ctypes.c_int(0)
spec = Spec(3, 48000, 2)
s = pa.pa_simple_new(None, b"ruya-check-tone", 1, None, b"tone", ctypes.byref(spec), None, None, ctypes.byref(err))
if not s:
    sys.exit("pa_simple_new failed: %d" % err.value)
hz = int(sys.argv[1])
buf = array.array("h", [v for n in range(4800) for v in 2 * [int(3277 * math.sin(2 * math.pi * hz * n / 48000))]]).tobytes()
while pa.pa_simple_write(ctypes.c_void_p(s), buf, len(buf), ctypes.byref(err)) >= 0:
    pass
'
# as_sound_user <user> <command...>: as a profile's user, with the sound server ruya-session gives its apps.
as_sound_user() {
    local user="$1" id
    shift
    id="$(id -u "$user")"
    runuser -u "$user" -- env XDG_RUNTIME_DIR="/run/user/$id" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$id/bus" \
        PULSE_SERVER="unix:/run/ruya-pulse/$user/native" "$@"
}
# tone_client <user> <hz, a multiple of 10>: the client above, in the foreground.
tone_client() { as_sound_user "$1" python3 -I -c "$tone_py" "$2"; }
# tone_scope <user> <unit> [<hz>]: the client in scope <unit> of that user's manager, in the background.
tone_scope() {
    as_sound_user "$1" systemd-run --user --scope --quiet --unit="$2" python3 -I -c "$tone_py" "${3:-0}" </dev/null >/dev/null 2>&1 &
}

# as_sound_shell <command...>: as the console, whose PipeWire it reaches.
as_sound_shell() { runuser -u ruya-shell -- env XDG_RUNTIME_DIR="/run/user/$(id -u ruya-shell)" "$@"; }
# tone_level <hz>: how loud that tone is on the console's default output, in thousandths of full scale (the client above
# gives about 100): the last second of a recording of its monitor. 0 when nothing was recorded.
tone_level() {
    as_sound_shell timeout 2 pw-cat -r --raw --rate 48000 --channels 1 --format s16 -P '{ stream.capture.sink = true }' - 2>/dev/null \
        | python3 -I -c '
import array, cmath, math, sys
raw = sys.stdin.buffer.read()
x = array.array("h", raw[:len(raw) // 2 * 2])[-48000:]
turn = -2j * math.pi * int(sys.argv[1]) / 48000
print(round(2000 / 32768 * abs(sum(v * cmath.exp(turn * n) for n, v in enumerate(x))) / len(x)) if x else 0)
' "$1"
}
# tone_heard <hz>: whether that tone is on the console's default output.
tone_heard() { [ "$(tone_level "$1")" -ge 20 ]; }

# What an app sees of the console, and whether it can mute an output of it (python3 + libpulse, <output's node.name>):
# "sinks=<names> muted=yes|no".
app_view_py='
import ctypes, sys
pa, vp = ctypes.CDLL("libpulse.so.0"), ctypes.c_void_p
SINK = ctypes.CFUNCTYPE(None, vp, ctypes.POINTER(ctypes.c_char_p), ctypes.c_int, vp)
DONE = ctypes.CFUNCTYPE(None, vp, ctypes.c_int, vp)
for name, res, args in [
    ("pa_mainloop_new", vp, []), ("pa_mainloop_get_api", vp, [vp]),
    ("pa_mainloop_iterate", ctypes.c_int, [vp, ctypes.c_int, vp]),
    ("pa_context_new", vp, [vp, ctypes.c_char_p]),
    ("pa_context_connect", ctypes.c_int, [vp, ctypes.c_char_p, ctypes.c_int, vp]),
    ("pa_context_get_state", ctypes.c_int, [vp]),
    ("pa_operation_get_state", ctypes.c_int, [vp]),
    ("pa_context_get_sink_info_list", vp, [vp, SINK, vp]),
    ("pa_context_set_sink_mute_by_name", vp, [vp, ctypes.c_char_p, ctypes.c_int, DONE, vp]),
]:
    f = getattr(pa, name); f.restype = res; f.argtypes = args
m = pa.pa_mainloop_new()
c = pa.pa_context_new(pa.pa_mainloop_get_api(m), b"ruya-check-view")
pa.pa_context_connect(c, None, 0, None)
while pa.pa_context_get_state(c) not in (4, 5, 6):
    pa.pa_mainloop_iterate(m, 1, None)
if pa.pa_context_get_state(c) != 4:
    sys.exit("no connection")
names, done = [], []
on_sink = SINK(lambda _c, info, end, _d: names.append(info[0].decode()) if info and not end else None)
on_done = DONE(lambda _c, ok, _d: done.append(ok))
for op in (pa.pa_context_get_sink_info_list(c, on_sink, None),
           pa.pa_context_set_sink_mute_by_name(c, sys.argv[1].encode(), 1, on_done, None)):
    while pa.pa_operation_get_state(op) == 0:
        pa.pa_mainloop_iterate(m, 1, None)
print("sinks=%s muted=%s" % (",".join(names), "yes" if done and done[0] else "no"))
'
# app_view <user> <output's node.name>
app_view() { as_sound_user "$1" timeout 10 python3 -I -c "$app_view_py" "$2" 2>&1; }
