#!/usr/bin/env python3
"""Virtual DualSense and Switch Pro probes on the Dell (RUY-449). Run as root.

A prototype for docs/specs/06-input.md section 1b, not the product's code. The HID descriptors
are our own: they declare the reports the kernel's drivers and SDL read, no more. The pads are in
vm_uhid_pad.py, which the VM check shares: copy it next to this script.

  dell-pad-spike.py pad --family dualsense --bus usb --ctl /var/tmp/pad-spike/ctl
      Makes the pad through /dev/uhid, answers what the kernel driver and a program ask it, sends
      a report every 4 ms like a real pad, prints its nodes and every output report. Commands come
      through the FIFO --ctl, one per line: "set rx 255", "press r3", "release r3", "neutral",
      "gyro 100 0 0" (degrees a second), "touch 960 540", "touch off", "battery 5", "hold" (no
      reports), "stream", "quit". It ends by itself after --seconds.
  dell-pad-spike.py uinput --ids dualsense --ctl ...    the same pad's evdev node, through uinput
  dell-pad-spike.py nodes                               every node of the pads made here: owner, mode, ACL
  dell-pad-spike.py opentest --user ruya-p1             which event* and hidraw* nodes the user can open
  dell-pad-spike.py read --node /dev/hidrawN --seconds 5     counts and times what a reader gets
  dell-pad-spike.py latency --kind uhid|uinput --runs 500    write -> read of the event (and hidraw) node

What it changes on the machine: nothing that outlives it. The device goes when the program ends;
`pad --own USER` changes owner, mode and ACL of the made device's own nodes only. An image without
RUY-2301 reads the pad as a physical controller while this runs, so the commands that navigate the
shell (face buttons, D-pad, left stick, L1, R1, Options, PS) are refused without --any-button. It
writes only the FIFO and what the caller redirects.
"""
import argparse
import fcntl
import glob
import os
import pwd
import select
import signal
import statistics
import struct
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vm_uhid_pad import BUS, FAMILY, DualSense, Uhid, hid_devices, nodes_of  # noqa: E402

PHYS = "ruya-input/spike"
NEVER_IN_SHELL = {"r3", "l3", "l2", "r2", "touchpad", "mute", "capture"}


def show_nodes(phys=PHYS):
    for hid in hid_devices(phys):
        driver = os.path.basename(os.path.realpath(hid + "/driver")) if os.path.exists(hid + "/driver") else "none"
        print(f"{hid} driver={driver}")
        for node, name in nodes_of(hid):
            acl = subprocess.run(["getfacl", "-pcE", node], capture_output=True, text=True).stdout.split()
            st = os.stat(node)
            print(f"  {node:20s} {pwd.getpwuid(st.st_uid).pw_name}:{st.st_mode & 0o777:03o} {name:50s} {' '.join(acl)}")
        extra = [os.path.basename(p) for d in ("power_supply", "leds") for p in glob.glob(f"{hid}/{d}/*")]
        print("  also:", " ".join(extra + [os.path.basename(p) for p in glob.glob(hid + "/input/input*/input*::*")]))
    sys.stdout.flush()


def own(user, hidraw):
    """Gives the made nodes away as the udev rules of the proposal would: one user, nobody else."""
    for hid in hid_devices(PHYS):
        for node, name in nodes_of(hid):
            subprocess.run(["setfacl", "-b", node], check=True)
            os.chown(node, pwd.getpwnam("ruya-input").pw_uid, 0)
            os.chmod(node, 0o600)
            if name != "hidraw" or hidraw:
                subprocess.run(["setfacl", "-m", f"u:{user}:rw", node], check=True)


# ---- commands ----------------------------------------------------------------------------------
def command(pad, words, state, any_button):
    try:
        return run_command(pad, words, state, any_button)
    except (KeyError, ValueError, IndexError) as e:
        return f"not for this pad: {e!r}"


def run_command(pad, words, state, any_button):
    if words[0] in ("press", "release"):
        for b in words[1:]:
            if b not in NEVER_IN_SHELL and not any_button:
                return f"refused {b}: it would navigate the shell"
            pad.set_button(b, words[0] == "press")
    elif words[0] == "set":
        if words[1] in ("lx", "ly") and not any_button:
            return f"refused {words[1]}: it would navigate the shell"
        pad.set_axis(words[1], int(words[2]))
    elif words[0] == "gyro":
        pad.gyro = tuple(float(v) for v in words[1:4])
    elif words[0] == "touch":
        pad.touches[0] = None if words[1] == "off" else (int(words[1]), int(words[2]))
    elif words[0] == "battery":
        pad.battery = int(words[1])
    elif words[0] == "neutral":
        pad.neutral()
    elif words[0] in ("hold", "stream"):
        state["stream"] = words[0] == "stream"
    elif words[0] == "quit":
        state["run"] = False
    else:
        return "unknown command"
    return "ok"


def open_ctl(path):
    if not path:
        return None
    if os.path.exists(path):
        os.unlink(path)
    os.mkfifo(path, 0o600)
    return os.open(path, os.O_RDWR | os.O_NONBLOCK)


def cmd_pad(args):
    t0 = time.monotonic()

    def log(msg):
        print(f"{time.monotonic() - t0:9.4f} {msg}", flush=True)

    mac = bytes.fromhex(args.mac.replace(":", ""))
    pad = FAMILY[args.family](args.bus, mac)
    dev = Uhid(pad, args.phys)
    ctl = open_ctl(args.ctl)
    state = {"run": True, "stream": True}
    signal.signal(signal.SIGTERM, lambda *_: state.update(run=False))
    shown, nxt = False, time.monotonic()
    end = t0 + args.seconds
    while state["run"] and time.monotonic() < end:
        now = time.monotonic()
        if state["stream"] and now >= nxt:
            dev.send(pad.report())
            nxt = max(nxt + 1 / args.rate, now)
        if not shown and now - t0 > 2.5:
            shown = True
            if args.own:
                own(args.own, args.hidraw)
            show_nodes(args.phys)
        wait = max(0, nxt - time.monotonic()) if state["stream"] else 0.05
        ready, _, _ = select.select([dev.fd] + ([ctl] if ctl else []), [], [], wait)
        if dev.fd in ready:
            while dev.handle(log):
                pass
        if ctl in ready:
            for line in os.read(ctl, 4096).decode().splitlines():
                if line.split():
                    log(f"> {line}: {command(pad, line.split(), state, args.any_button)}")
    dev.destroy()
    log("destroyed")
    if args.ctl:
        os.unlink(args.ctl)


def spike1():
    """scripts/dell-input-spike.py beside this file: its uinput helpers."""
    import importlib.util
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dell-input-spike.py")
    spec = importlib.util.spec_from_file_location("spike1", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def uinput_dualsense(s):
    """The evdev node hid-playstation makes, from uinput: same ids, keys and axes."""
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, s.UI_SET_PHYS, PHYS.encode() + b"\0")
    for ev in (s.EV_KEY, s.EV_ABS):
        fcntl.ioctl(fd, s.UI_SET_EVBIT, ev)
    for code in list(s.BTN.values()) + [0x138, 0x139]:
        fcntl.ioctl(fd, s.UI_SET_KEYBIT, code)
    for code in (0, 1, 2, 3, 4, 5, 0x10, 0x11):
        lo, hi = (-1, 1) if code >= 0x10 else (0, 255)
        fcntl.ioctl(fd, s.UI_SET_ABSBIT, code)
        fcntl.ioctl(fd, s.UI_ABS_SETUP, struct.pack("HxxiiiiiI", code, 0, lo, hi, 0, 0, 0))
    fcntl.ioctl(fd, s.UI_DEV_SETUP, struct.pack("HHHH80sI", 3, 0x054C, 0x0CE6, 0x8111, DualSense.name.encode(), 0))
    fcntl.ioctl(fd, s.UI_DEV_CREATE)
    buf = bytearray(64)
    fcntl.ioctl(fd, s.UI_GET_SYSNAME_64, buf)
    sysname = buf.split(b"\0", 1)[0].decode()
    time.sleep(0.5)
    return fd, "/dev/input/" + os.path.basename(glob.glob(f"/sys/devices/virtual/input/{sysname}/event*")[0])


def cmd_uinput(args):
    s = spike1()
    fd, node = uinput_dualsense(s) if args.ids == "dualsense" else s.make_pad(PHYS)
    time.sleep(1)
    if args.own:
        subprocess.run(["setfacl", "-m", f"u:{args.own}:rw", node], check=True)
    print(f"uinput {args.ids} at {node}", flush=True)
    end, on = time.monotonic() + args.seconds, 0
    while time.monotonic() < end:  # the right stick swings, nothing else moves
        on ^= 1
        s.emit(fd, s.EV_ABS, 3, 255 * on if args.ids == "dualsense" else 32767 * on)
        time.sleep(0.5)


def cmd_opentest(args):
    nodes = sorted(glob.glob("/dev/input/event*") + glob.glob("/dev/hidraw*") + ["/dev/uhid", "/dev/uinput"])
    code = ("import os,sys\nfor n in sys.argv[1:]:\n  try:\n    os.close(os.open(n,os.O_RDWR|os.O_NONBLOCK)); r='OPEN'\n"
            "  except OSError as e: r=e.strerror\n  print(n,r)")
    out = subprocess.run(["runuser", "-u", args.user, "--", "python3", "-c", code] + nodes,
                         capture_output=True, text=True).stdout
    print("\n".join(line for line in out.splitlines() if args.all or line.endswith("OPEN")) or "nothing opens")


def cmd_read(args):
    fd = os.open(args.node, os.O_RDONLY | os.O_NONBLOCK)
    print("open", flush=True)
    end, n, last, gap = time.monotonic() + args.seconds, 0, None, 0.0
    while time.monotonic() < end:
        r, _, _ = select.select([fd], [], [], 0.2)
        if not r:
            continue
        try:
            data = os.read(fd, 4096)
        except OSError as e:
            print(f"{n} reads, then: {e.strerror}")
            return
        now = time.monotonic()
        if not data:
            print(f"{n} reads, then end of file")
            return
        if last and now - last > 0.3:
            print(f"  {now - last:.2f} s of silence after read {n}", flush=True)
        gap, last, n = max(gap, now - (last or now)), now, n + 1
    print(f"{n} reads in {args.seconds} s, longest gap {gap * 1000:.1f} ms")


def cmd_latency(args):
    s = spike1()
    if args.kind == "uinput":
        fd, node = s.make_pad(PHYS)
        raw = None
        time.sleep(1)
    else:
        pad = FAMILY[args.family](args.bus, bytes.fromhex("025259554c01"))
        dev = Uhid(pad, PHYS)
        end = time.monotonic() + 4
        while time.monotonic() < end:
            select.select([dev.fd], [], [], 0.05)
            while dev.handle(lambda _m: None):
                pass
            if args.family == "switchpro":
                dev.send(pad.report())
        found = nodes_of(hid_devices(PHYS)[0])
        node = next(n for n, name in found if n.startswith("/dev/input/"))  # the driver makes the pad's own node first
        raw = os.open(next(n for n, name in found if name == "hidraw"), os.O_RDONLY | os.O_NONBLOCK)
    src = s.open_reader(node)
    ev, hr, cpu0, t_all = [], [], time.process_time(), time.monotonic()
    for i in range(args.runs):
        high = i % 2 == 0
        t0 = time.monotonic()
        if args.kind == "uinput":
            s.emit(fd, s.EV_ABS, 3, 20000 if high else 0)
        else:
            pad.set_axis("rx", 250 if high else 128)
            dev.send(pad.report())
        select.select([src], [], [], 0.5)
        ev.append((time.monotonic() - t0) * 1e6)
        os.read(src, 4096)
        if raw is not None:
            select.select([raw], [], [], 0.5)
            hr.append((time.monotonic() - t0) * 1e6)
            os.read(raw, 4096)
        time.sleep(0.004)
    spent = time.process_time() - cpu0
    for label, v in (("event node", ev), ("hidraw node", hr)):
        if v:
            v.sort()
            print(f"{args.kind:7s} {label:12s} n={len(v)} median={statistics.median(v):6.0f} us "
                  f"p90={v[int(len(v) * .9)]:6.0f} us max={v[-1]:6.0f} us")
    print(f"cpu of this program per report {spent / args.runs * 1e6:.0f} us, {args.runs / (time.monotonic() - t_all):.0f} reports/s")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("pad")
    p.add_argument("--family", choices=FAMILY, default="dualsense")
    p.add_argument("--bus", choices=BUS, default="usb")
    p.add_argument("--mac", default="02:52:59:55:41:01", help="locally administered; never a real pad's")
    p.add_argument("--phys", default=PHYS)
    p.add_argument("--rate", type=float, default=250)
    p.add_argument("--seconds", type=float, default=60)
    p.add_argument("--ctl")
    p.add_argument("--own", metavar="USER", help="nodes to ruya-input, one ACL entry for USER")
    p.add_argument("--hidraw", action="store_true", help="with --own: the hidraw node too")
    p.add_argument("--any-button", action="store_true")
    u = sub.add_parser("uinput")
    u.add_argument("--ids", choices=("dualsense", "xbox"), default="dualsense")
    u.add_argument("--own")
    u.add_argument("--seconds", type=float, default=30)
    sub.add_parser("nodes")
    o = sub.add_parser("opentest")
    o.add_argument("--user", required=True)
    o.add_argument("--all", action="store_true")
    r = sub.add_parser("read")
    r.add_argument("--node", required=True)
    r.add_argument("--seconds", type=float, default=5)
    lat = sub.add_parser("latency")
    lat.add_argument("--kind", choices=("uhid", "uinput"), default="uhid")
    lat.add_argument("--family", choices=FAMILY, default="dualsense")
    lat.add_argument("--bus", choices=BUS, default="usb")
    lat.add_argument("--runs", type=int, default=500)
    args = ap.parse_args()
    {"pad": cmd_pad, "uinput": cmd_uinput, "nodes": lambda _a: show_nodes(), "opentest": cmd_opentest,
     "read": cmd_read, "latency": cmd_latency}[args.cmd](args)


if __name__ == "__main__":
    main()
