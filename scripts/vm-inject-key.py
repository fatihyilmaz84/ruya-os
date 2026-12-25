#!/usr/bin/env python3
"""Presses keys on the console from inside it, only where the focus is known (T-120, RUY-2308).

`sendkey` reaches the guest as a USB keyboard, which has no consumer-page keys, so the Guide
key (KEY_HOMEPAGE, what ruya-inputd emits for the controller's Guide button) is out of reach.
This creates a throw-away uinput keyboard on the console, so the shell sees the same key
events the daemon would produce. Run it as root in the VM (the Dell's scripts do it through lib/dell-common.sh):

  scp -i ~/.ssh/ruyaos_dev -P 2222 scripts/vm-inject-key.py scripts/vm_walk.py scripts/vm_uinput_trust.py root@127.0.0.1:/root/
  ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 python3 /root/vm-inject-key.py guide [--hold 2.5]
  ssh -i ~/.ssh/ruyaos_dev -p 2222 root@127.0.0.1 python3 /root/vm-inject-key.py guide return@quickMenuItem_resume

The steps are in vm_walk.py: keys (guide, menu, home, meta, back, up, down, left, right, return, lb, rb), focus=, page=,
to= and w<seconds>. return, left and right name the item they are for (return@<objectName>): with the focus elsewhere
nothing is pressed, the line starts with NOT RUN and the exit code is 2.

--focus-log on restarts the shell with Qt's focus log, for a walk with no app open (Home, a page, the Hub over Home, the
picker, the wizard); --focus-log off restarts it without. Over an app the shell tells the focus itself; --since <epoch>
then says how old its line may be when an earlier call opened the Hub (default: from this call on).
--hold N keeps each key down for N seconds (the Guide long press); the console's key repeat applies as for a real key.
Several keys in one call are pressed one after the other on one device (the device takes 1.5 s to be adopted).
"""
import argparse
import sys

import vm_walk


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("step", nargs="*", help="a key or another step of vm_walk.py")
    ap.add_argument("--hold", type=float, default=0.1, help="seconds to keep a key down")
    ap.add_argument("--since", type=float, help="epoch seconds: how old the compositor's focus line may be")
    ap.add_argument("--focus-log", choices=["on", "off"], help="restart the shell with or without Qt's focus log")
    args = ap.parse_args()
    if not args.step and not args.focus_log:
        ap.error("no step given")
    try:
        steps = vm_walk.parse_steps(args.step)
    except ValueError as e:
        ap.error(str(e))
    try:
        if args.focus_log:
            vm_walk.focus_log(args.focus_log == "on")
        # A key that names no item is for a console in any state, also one whose shell does not run.
        looks = any(verb in ("focus", "page", "to") or item for verb, _, item in steps)
        shell = vm_walk.Shell(args.since) if looks else None
        presses = any(verb not in ("focus", "wait") for verb, _, _ in steps)
        keyboard = vm_walk.Keyboard() if presses else None
        try:
            vm_walk.Walker(shell, keyboard, args.hold).run(steps)
        finally:
            if keyboard:
                keyboard.close()
    except vm_walk.NotRun as e:
        print("NOT RUN: %s" % e)
        return 2
    if steps:
        print("injected %s (hold %ss)" % (" ".join(args.step), args.hold))
    return 0


if __name__ == "__main__":
    sys.exit(main())
