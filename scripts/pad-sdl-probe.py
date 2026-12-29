#!/usr/bin/env python3
"""What an SDL program sees of the controllers (RUY-449). No window, no device of its own.

  python3 pad-sdl-probe.py sdl3|sdl2 [--seconds 6] [--rumble] [--led] [--trigger] [--seat libruya.so]

Run it in the sandbox a game has, as the profile's user (the script goes in through stdin):
  flatpak run --command=python3 --device=input org.freedesktop.Platform//26.08 - sdl3 < pad-sdl-probe.py
Prints each controller once with its type, name, path and parts, then what moved. With --rumble,
--led and --trigger it sends those to the controller it opened. With --seat it also prints the seat that the
SDK's ruya_input_seat gives for that path, and for every node that opens (RUY-2299). Nothing is changed on the machine.
"""
import argparse
import ctypes as C
import glob
import os
import time

SDL3_TYPES = "unknown standard xbox360 xboxone ps3 ps4 ps5 switch_pro joycon_l joycon_r joycon_pair gamecube".split()
SDL2_TYPES = ("unknown xbox360 xboxone ps3 ps4 switch_pro virtual ps5 amazon_luna google_stadia nvidia_shield "
              "joycon_l joycon_r joycon_pair").split()
LABELS = "unknown A B X Y cross circle square triangle".split()
# DualSense effects block: flags for both triggers, then "resistance from 0, full" on each.
TRIGGER = bytes([0x0C, 0]) + bytes(8) + bytes([1, 0, 255] + [0] * 8) * 2 + bytes(15)


def named(names, i):
    return names[i] if 0 <= i < len(names) else str(i)


def fn(lib, name, res, *args):
    f = getattr(lib, name)
    f.restype, f.argtypes = res, list(args)
    return f


def text(b):
    return (b or b"").decode(errors="replace")


class Sdl3:
    def __init__(self):
        L = self.L = C.CDLL("libSDL3.so.0")
        P, S, I, U, B = C.c_void_p, C.c_char_p, C.c_int, C.c_uint32, C.c_bool
        if not fn(L, "SDL_Init", B, U)(0x2000):
            raise SystemExit("SDL_Init: " + text(fn(L, "SDL_GetError", S)()))
        v = fn(L, "SDL_GetVersion", I)()
        self.version = f"SDL {v // 1000000}.{v // 1000 % 1000}.{v % 1000}"
        self.ids = fn(L, "SDL_GetGamepads", C.POINTER(U), C.POINTER(I))
        self.joys = fn(L, "SDL_GetJoysticks", C.POINTER(U), C.POINTER(I))
        self.open_ = fn(L, "SDL_OpenGamepad", P, U)
        self.pump = fn(L, "SDL_PumpEvents", None)
        self.S = lambda n, *a: fn(L, n, S, *a)
        self.P, self.I, self.B, self.U = P, I, B, U

    def pads(self):
        n = C.c_int()
        p = self.ids(C.byref(n))
        return [p[i] for i in range(n.value)]

    def joysticks(self):
        n = C.c_int()
        self.joys(C.byref(n))
        return n.value

    def open(self, i):
        L, P, I, B = self.L, self.P, self.I, self.B
        g = self.open_(i)
        q = {"type": named(SDL3_TYPES, fn(L, "SDL_GetRealGamepadType", I, P)(g)),
             "name": text(self.S("SDL_GetGamepadName", P)(g)), "path": text(self.S("SDL_GetGamepadPath", P)(g)),
             "ids": "%04x:%04x" % (fn(L, "SDL_GetGamepadVendor", C.c_uint16, P)(g),
                                   fn(L, "SDL_GetGamepadProduct", C.c_uint16, P)(g)),
             "south": named(LABELS, fn(L, "SDL_GetGamepadButtonLabel", I, P, I)(g, 0)),
             "gyro": fn(L, "SDL_GamepadHasSensor", B, P, I)(g, 2),
             "touchpads": fn(L, "SDL_GetNumGamepadTouchpads", I, P)(g)}
        pct = C.c_int(-1)
        fn(L, "SDL_GetGamepadPowerInfo", I, P, C.POINTER(I))(g, C.byref(pct))
        q["battery"] = pct.value
        props = fn(L, "SDL_GetGamepadProperties", self.U, P)(g)
        has = fn(L, "SDL_GetBooleanProperty", B, self.U, C.c_char_p, B)
        for k in ("rumble", "trigger_rumble", "rgb_led", "player_led"):
            q[k] = has(props, f"SDL.joystick.cap.{k}".encode(), False)
        if q["gyro"]:
            fn(L, "SDL_SetGamepadSensorEnabled", B, P, I, B)(g, 2, True)
        return g, q

    def state(self, g):
        L, P, I = self.L, self.P, self.I
        ax = [fn(L, "SDL_GetGamepadAxis", C.c_int16, P, I)(g, a) >> 8 for a in range(6)]
        bt = [b for b in range(26) if fn(L, "SDL_GetGamepadButton", self.B, P, I)(g, b)]
        gy = (C.c_float * 3)()
        fn(L, "SDL_GetGamepadSensorData", self.B, P, I, C.POINTER(C.c_float), I)(g, 2, gy, 3)
        d, x, y, pr = C.c_bool(), C.c_float(), C.c_float(), C.c_float()
        fn(L, "SDL_GetGamepadTouchpadFinger", self.B, P, I, I, P, P, P, P)(
            g, 0, 0, C.byref(d), C.byref(x), C.byref(y), C.byref(pr))
        return ax, bt, [round(v * 57.2958) for v in gy], (round(x.value, 2), round(y.value, 2)) if d.value else None

    def rumble(self, g):
        return fn(self.L, "SDL_RumbleGamepad", self.B, self.P, C.c_uint16, C.c_uint16, self.U)(g, 0x8000, 0x4000, 400)

    def led(self, g):
        return fn(self.L, "SDL_SetGamepadLED", self.B, self.P, C.c_uint8, C.c_uint8, C.c_uint8)(g, 255, 0, 64)

    def effect(self, g):
        return fn(self.L, "SDL_SendGamepadEffect", self.B, self.P, C.c_char_p, self.I)(g, TRIGGER, len(TRIGGER))


class Sdl2:
    def __init__(self):
        L = self.L = C.CDLL(os.environ.get("PAD_SDL2", "libSDL2-2.0.so.0"))
        P, S, I, U = C.c_void_p, C.c_char_p, C.c_int, C.c_uint32
        if fn(L, "SDL_Init", I, U)(0x2000) < 0:
            raise SystemExit("SDL_Init: " + text(fn(L, "SDL_GetError", S)()))
        v = (C.c_uint8 * 3)()
        fn(L, "SDL_GetVersion", None, P)(v)
        self.version = "SDL %d.%d.%d" % tuple(v)
        self.joysticks = fn(L, "SDL_NumJoysticks", I)
        self.is_gc = fn(L, "SDL_IsGameController", I, I)
        self.pump = fn(L, "SDL_PumpEvents", None)
        self.P, self.I, self.S_ = P, I, S

    def pads(self):
        return [i for i in range(self.joysticks()) if self.is_gc(i)]

    def open(self, i):
        L, P, I, S = self.L, self.P, self.I, self.S_
        g = fn(L, "SDL_GameControllerOpen", P, I)(i)
        q = {"type": named(SDL2_TYPES, fn(L, "SDL_GameControllerGetType", I, P)(g)),
             "name": text(fn(L, "SDL_GameControllerName", S, P)(g)),
             "path": text(fn(L, "SDL_GameControllerPath", S, P)(g)),
             "ids": "%04x:%04x" % (fn(L, "SDL_GameControllerGetVendor", C.c_uint16, P)(g),
                                   fn(L, "SDL_GameControllerGetProduct", C.c_uint16, P)(g)),
             "gyro": bool(fn(L, "SDL_GameControllerHasSensor", I, P, I)(g, 2)),
             "touchpads": fn(L, "SDL_GameControllerGetNumTouchpads", I, P)(g),
             "rumble": bool(fn(L, "SDL_GameControllerHasRumble", I, P)(g)),
             "rgb_led": bool(fn(L, "SDL_GameControllerHasLED", I, P)(g))}
        if q["gyro"]:
            fn(L, "SDL_GameControllerSetSensorEnabled", I, P, I, I)(g, 2, 1)
        return g, q

    def state(self, g):
        L, P, I = self.L, self.P, self.I
        ax = [fn(L, "SDL_GameControllerGetAxis", C.c_int16, P, I)(g, a) >> 8 for a in range(6)]
        bt = [b for b in range(21) if fn(L, "SDL_GameControllerGetButton", C.c_uint8, P, I)(g, b)]
        gy = (C.c_float * 3)()
        fn(L, "SDL_GameControllerGetSensorData", I, P, I, P, I)(g, 2, gy, 3)
        d, x, y, pr = C.c_uint8(), C.c_float(), C.c_float(), C.c_float()
        fn(L, "SDL_GameControllerGetTouchpadFinger", I, P, I, I, P, P, P, P)(
            g, 0, 0, C.byref(d), C.byref(x), C.byref(y), C.byref(pr))
        return ax, bt, [round(v * 57.2958) for v in gy], (round(x.value, 2), round(y.value, 2)) if d.value else None

    def rumble(self, g):
        return fn(self.L, "SDL_GameControllerRumble", self.I, self.P, C.c_uint16, C.c_uint16,
                  C.c_uint32)(g, 0x8000, 0x4000, 400) == 0

    def led(self, g):
        return fn(self.L, "SDL_GameControllerSetLED", self.I, self.P, C.c_uint8, C.c_uint8, C.c_uint8)(g, 255, 0, 64) == 0

    def effect(self, g):
        return fn(self.L, "SDL_GameControllerSendEffect", self.I, self.P, C.c_char_p, self.I)(g, TRIGGER, len(TRIGGER)) == 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("api", choices=("sdl2", "sdl3"))
    ap.add_argument("--seconds", type=float, default=6)
    for o in ("rumble", "led", "trigger"):
        ap.add_argument("--" + o, action="store_true")
    ap.add_argument("--seat", metavar="LIBRUYA")
    a = ap.parse_args()
    os.environ.setdefault("SDL_VIDEODRIVER", "dummy")
    os.environ.setdefault("SDL_VIDEO_DRIVER", "dummy")
    os.environ.setdefault("SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS", "1")
    s = Sdl3() if a.api == "sdl3" else Sdl2()
    print(s.version, flush=True)
    seat_of = fn(C.CDLL(a.seat), "ruya_input_seat", C.c_int, C.c_char_p) if a.seat else None
    t0, opened, last = time.monotonic(), {}, {}
    count = None
    while time.monotonic() - t0 < a.seconds:
        s.pump()
        now = (s.joysticks(), len(s.pads()))
        if now != count:
            count = now
            print(f"{time.monotonic() - t0:6.2f} joysticks={now[0]} gamepads={now[1]}", flush=True)
            opened = {}
            for i in s.pads():
                g, q = s.open(i)
                if seat_of:
                    q["seat"] = seat_of(q["path"].encode())
                opened[i] = g
                print("  pad", i, " ".join(f"{k}={v!r}" for k, v in q.items()), flush=True)
                if a.rumble:
                    print("  rumble", s.rumble(g))
                if a.led:
                    print("  led", s.led(g))
                if a.trigger:
                    print("  trigger effect", s.effect(g))
            for node in sorted(glob.glob("/dev/input/event*")) if seat_of else []:
                if os.access(node, os.R_OK):
                    print(f"  node {node} seat={seat_of(node.encode())}", flush=True)
        for i, g in opened.items():
            st = s.state(g)
            if st != last.get(i):
                last[i] = st
                print(f"{time.monotonic() - t0:6.2f} pad {i} axes={st[0]} buttons={st[1]} gyro={st[2]} touch={st[3]}", flush=True)
        time.sleep(0.05)


if __name__ == "__main__":
    main()
