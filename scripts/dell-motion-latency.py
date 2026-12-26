#!/usr/bin/env python3
"""What the motion of a matched pad costs on the Dell (RUY-2332, 06-input.md section 9). Run as root there, next to
vm-input-probe.py and vm_*.py:

  python3 dell-motion-latency.py [profile, default p5]

About a minute, nobody needed, but nobody may play: it stops the shell (`ruya-compositor@tty1`) and restarts
ruya-inputd with matched pads (a drop-in in /run), and at its end takes the drop-in away and starts both again, also
when it is interrupted (SIGINT, SIGTERM, a closed connection). A stand-in DualSense that root makes (vm_uhid_pad.py)
sends 250 reports a second, as <profile>'s player 1.

Latency: every report has a turn rate of its own, so each frame of the stand-in's motion node is found again on the
virtual pad's; the added latency is the kernel's time stamp there minus the one here, on one clock. Measured with a
pad that only turns and with one whose button changes in every other report.
CPU: `usage_usec` of ruya-inputd's cgroup over 15 s each while the pad is played, held (`overlay`) and with matched
pads switched off, in percent of one core.

Prints one line per measurement, then PASS or FAIL for each limit of 06 section 9: added latency p99 at most 1 ms, at
most 3 % of one core while played, no measurable extra while held (0.3 %, below what the stand-in's own ups and downs
make). Exit code 1 when one fails or could not be measured."""
import importlib.util
import os
import signal
import subprocess
import sys
import time

sys.dont_write_bytecode = True
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
import vm_input_motion as motion  # noqa: E402

RATE, LATENCY_S, CPU_S = 250, 8, 15
LIMIT_MS, LIMIT_PLAYED, LIMIT_HELD = 1.0, 3.0, 0.3
CPU_STAT = "/sys/fs/cgroup/system.slice/ruya-inputd.service/cpu.stat"
ABS_RX = 3


def turn(n):
    """The turn rate of report `n` in degrees a second: no other of the last 4 minutes has it, and each step is 64 of
    the node's units, more than its noise filter (fuzz 16) touches."""
    return (n % 60000 - 30000) / 16


def pair(there, ours):
    """The added latency of each frame in ms, sorted, and how many of the pad's frames never came. `there` and `ours`
    are frames (when, clock, axes); the first and last tenth of a second of `there` are left out, whose partner may lie
    outside what was read."""
    when = {axes[ABS_RX]: t for t, _, axes in ours if ABS_RX in axes}
    if not there:
        return [], 0
    first, last = there[0][0] + 0.1, there[-1][0] - 0.1
    sent = [(axes[ABS_RX], t) for t, _, axes in there if ABS_RX in axes and first <= t <= last]
    found = sorted((when[v] - t) * 1000 for v, t in sent if v in when)
    return found, len(sent) - len(found)


def percentile(values, p):
    """The nearest rank of sorted `values`."""
    return values[max(0, -(-len(values) * p // 100) - 1)]


def verdict(latencies, cpu):
    """The lines of the limits. `latencies`: name -> (sorted ms, lost); `cpu`: name -> percent of one core."""
    lines = []

    def limit(cond, text):
        lines.append(("PASS: " if cond else "FAIL: ") + text)

    for name, (ms, lost) in latencies.items():
        enough = len(ms) >= RATE * LATENCY_S // 2
        limit(enough and not lost, f"{name}: every report arrived ({len(ms)} measured, {lost} lost)")
        if enough:
            limit(percentile(ms, 99) <= LIMIT_MS, f"{name}: added latency p99 {percentile(ms, 99):.3f} ms, at most {LIMIT_MS:g}")
    limit(cpu["played"] <= LIMIT_PLAYED, f"played: {cpu['played']:.2f} % of one core, at most {LIMIT_PLAYED:g}")
    extra = cpu["held"] - cpu["off"]
    limit(extra <= LIMIT_HELD, f"held: {extra:+.2f} % beside matched pads switched off, at most {LIMIT_HELD:g}")
    return lines


def usage():
    with open(CPU_STAT) as f:
        return next(int(line.split()[1]) for line in f if line.startswith("usage_usec "))


def core_percent(seconds):
    before, start = usage(), time.monotonic()
    time.sleep(seconds)
    return (usage() - before) / (time.monotonic() - start) / 1e4


def measure(probe, profile):
    count, buttons = 0, False

    def each(pad):
        nonlocal count
        count += 1
        pad.gyro = (turn(count), 0, 0)
        pad.set_button("r3", buttons and count % 2 == 0)

    console = motion.Console(probe, profile, period=1 / RATE, each=each)

    def play(matched):
        for step in (lambda: "ok" if console.restart(matched) else "ruya-inputd does not answer", console.seat, lambda: console.route("app")):
            said = step()
            if said != "ok":
                sys.exit(f"FAIL: not measured: {said}")

    latencies, cpu = {}, {}
    try:
        play(True)
        nodes = [(console.nodes(ours) or [None])[0] for ours in (False, True)]
        if None in nodes:
            sys.exit(f"FAIL: not measured: no motion node ({nodes})")
        time.sleep(1)
        cpu["played"] = core_percent(CPU_S)
        for buttons, name in ((False, "turning"), (True, "turning, a button in every other report")):
            ms, lost = latencies[name] = pair(*console.frames(nodes, LATENCY_S))
            if ms:
                print(f"{name}: added latency p50={percentile(ms, 50):.3f} p90={percentile(ms, 90):.3f} "
                      f"p99={percentile(ms, 99):.3f} max={ms[-1]:.3f} ms, n={len(ms)}, lost={lost}", flush=True)
        buttons = False
        said = console.route("overlay")
        if said != "ok":
            sys.exit(f"FAIL: not measured: overlay: {said}")
        time.sleep(1)
        cpu["held"] = core_percent(CPU_S)
        play(False)
        time.sleep(1)
        cpu["off"] = core_percent(CPU_S)
    finally:
        if os.path.exists(motion.DROP_IN):
            console.restart(False)
        console.close()
    print("ruya-inputd, percent of one core: " + ", ".join(f"{k} {v:.2f}" for k, v in cpu.items()), flush=True)
    return verdict(latencies, cpu)


def main():
    if len(sys.argv) > 2 or sys.argv[1:] and not sys.argv[1].isalnum():
        sys.exit(__doc__)
    spec = importlib.util.spec_from_file_location("vm_input_probe", os.path.join(here, "vm-input-probe.py"))
    probe = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(probe)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: sys.exit("FAIL: interrupted"))
    subprocess.run(["systemctl", "stop", "ruya-compositor@tty1"], check=True)
    try:
        lines = measure(probe, (sys.argv[1:] or ["p5"])[0])
    finally:
        subprocess.run(["systemctl", "start", "ruya-compositor@tty1"], check=False)
    print("\n".join(lines))
    sys.exit(1 if any(line.startswith("FAIL") for line in lines) else 0)


if __name__ == "__main__":
    main()
