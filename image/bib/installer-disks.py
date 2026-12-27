"""The RuyaOS installer: which one drive is erased (RUY-2404, spec 01-platform section 5.1).

The installer ISO's kickstart runs this file as its %pre script (scripts/bib-iso-config.py puts it
there) and includes the file it writes, OUTPUT. That file is the only place the installer gets a
command that touches a drive. It is written last, and only for a drive that somebody was shown and
confirmed with YES: the installer always asks, and it never looks at what is on a drive. In rescue
mode the file holds only `rescue --nomount`. In every other case nothing is written: the script waits
with a sentence on the screen, and if it dies, Anaconda finds no file to include and ends. When in
doubt it refuses: failing means erasing nothing.

Everything above gather() is pure (text in, text out) and tested on the host with fixtures
(scripts/test-installer-disks.py). Standard library only: it runs in the installer's Python.
No line of this file may start with a percent sign, which would end the kickstart section.
"""
import glob
import json
import os
import re
import shlex
import subprocess
import sys
import textwrap
import time

# The least drive RuyaOS is installed on (the number on the box: decimal bytes).
MIN_DISK_BYTES = 40 * 10**9
OUTPUT = "/tmp/ruya-disk.ks"

# NAME is what makes lsblk nest partitions under their drive (children); without it the list is flat.
# LABEL and MOUNTPOINTS are there to find the installer's own medium.
LSBLK = ["lsblk", "--json", "--bytes", "--output", "NAME,KNAME,TYPE,SIZE,RO,RM,TRAN,MODEL,SERIAL,LABEL,MOUNTPOINTS"]
# Every device's udev record: the only place that says which names each one claims.
UDEV = ["udevadm", "info", "--export-db"]
# The kernel command line, from the files Anaconda reads it from, in its order.
CMDLINE_FILES = ("/proc/cmdline", "/run/install/cmdline", "/run/install/cmdline.d/*.conf", "/etc/cmdline")
# Anaconda's rescue mode and nothing after it: it mounts nothing, opens a shell, and restarts.
RESCUE = "rescue --nomount\n"

# Only these names are drives. zram, loop, md, dm, sr, fd, nbd, ram and eMMC boot areas are not.
DISK_NAME = re.compile(r"(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+)")
EXTERNAL_TRANSPORTS = ("usb", "iscsi", "fc", "fcoe", "ieee1394")
# Where the installer mounts what it runs from.
MEDIUM_MOUNTS = ("/run/install/repo", "/run/install/isodir", "/run/install/source", "/run/initramfs/live")
# The stable names of a drive, best first; by-path is the fallback when no by-id name is its alone.
ID_PREFIXES = ("wwn-", "nvme-eui.", "nvme-uuid.", "nvme-", "ata-", "scsi-", "virtio-", "mmc-")
# A name outside this never reaches the kickstart.
SAFE_NAME = re.compile(r"[A-Za-z0-9._:+=@-]+")

# Why a drive cannot be chosen, and what the person can do about it.
TOO_SMALL = "too small, RuyaOS needs %d GB" % (MIN_DISK_BYTES // 10**9)
NAMELESS = "the installer cannot name it safely and might erase another drive"
DO_SIZE = "Put in a drive of at least %d GB." % (MIN_DISK_BYTES // 10**9)
DO_PORT = "Connect it to another port in the computer and start again."
NO_KEYBOARD = "The installer cannot read the keyboard. Connect one, then turn the computer off and on."


class Stop(Exception):
    """Nothing is installed and nothing is erased. `code` goes to the serial port, the text to the screen."""

    def __init__(self, code, sentence):
        super().__init__(sentence)
        self.code = code


class Disk:
    def __init__(self, name):
        self.name = name
        self.size = 0
        self.model = ""
        self.serial = ""
        self.path = None      # "disk/by-id/...", as the kickstart names it
        self.refusal = None   # why it cannot be chosen; None: it can
        self.action = None    # what the person can do about that
        self.twin = False     # another drive's serial number ends the same

    def serial_end(self):
        return self.serial[-6:]


def clean(text, limit=40):
    """A string from a drive, safe to print: printable ASCII only, one line, short."""
    printable = "".join(c if " " <= c <= "~" else " " for c in (text or ""))
    return " ".join(printable.split())[:limit]


def medium_label(cmdline):
    """The label of the installer's own file system, from the kernel command line."""
    match = re.search(r"inst\.(?:stage2|repo)=hd:LABEL=([^\s:]+)", cmdline)
    if not match:
        return None
    return re.sub(r"\\x([0-9a-fA-F]{2})", lambda m: chr(int(m.group(1), 16)), match.group(1))


def rescue_asked(cmdline):
    """Whether Anaconda starts its rescue mode. `rescue` counts as `inst.rescue` does, the last one wins."""
    try:
        words = shlex.split(cmdline)
    except ValueError:  # an unmatched quote
        words = cmdline.split()
    asked = False
    for word in words:
        key, _, value = word.partition("=")
        if key in ("rescue", "inst.rescue"):
            asked = value not in ("0", "no", "off")
    return asked


def nodes(device):
    """A device and everything on it: partitions, volumes, arrays."""
    yield device
    for child in device.get("children") or []:
        yield from nodes(child)


def flag(value):
    return value in (True, 1, "1")


def mounts(node):
    return [m for m in (node.get("mountpoints") or []) if m]


def under(path, folders):
    return any(path == f or path.startswith(f + "/") for f in folders)


def claimed_names(export):
    """`udevadm info --export-db`: each name under /dev/disk and the block devices whose record claims it.
    The link on disk points at only one of them; Anaconda takes every one that claims the name."""
    claims = {}
    for block in re.split(r"\n\s*\n", export):
        values = dict(line[3:].split("=", 1) for line in block.splitlines() if line.startswith("E: ") and "=" in line)
        if values.get("SUBSYSTEM") == "block" and values.get("DEVNAME"):
            for link in values.get("DEVLINKS", "").split():
                claims.setdefault(link, set()).add(values["DEVNAME"].rsplit("/", 1)[-1])
    return claims


def stable_path(name, claims):
    """A name that this drive alone claims: by-id, else by-path, else None."""
    by_id, by_path = [], []
    for link, claimants in claims.items():
        folder, _, leaf = link.rpartition("/")
        if claimants != {name} or not SAFE_NAME.fullmatch(leaf) or re.search(r"-part\d+$", leaf):
            continue
        if folder == "/dev/disk/by-id" and leaf.startswith(ID_PREFIXES):
            rank = next(i for i, prefix in enumerate(ID_PREFIXES) if leaf.startswith(prefix))
            by_id.append((rank, leaf))
        elif folder == "/dev/disk/by-path":
            by_path.append(leaf)
    if by_id:
        return "disk/by-id/" + min(by_id)[1]
    if by_path:
        return "disk/by-path/" + min(by_path)
    return None


def is_internal(device, sd_cards, external):
    name = device.get("kname") or ""
    return bool(device.get("type") == "disk" and DISK_NAME.fullmatch(name)
                and not flag(device.get("ro")) and not flag(device.get("rm"))
                and (device.get("tran") or "") not in EXTERNAL_TRANSPORTS
                and name not in sd_cards and name not in external and int(device.get("size") or 0))


def serial_of(device):
    return re.sub(r"[^A-Za-z0-9._-]", "", clean(device.get("serial"), 64))


def analyse(facts):
    """The computer's internal drives, from what gather() read."""
    try:
        tree = json.loads(facts["lsblk"])["blockdevices"]
    except (ValueError, KeyError, TypeError):
        raise Stop("unreadable", "The installer could not read the drives. Restart to try again.")
    label = medium_label(facts["cmdline"])
    medium, identified = set(), False
    for device in tree:
        for node in nodes(device):
            labelled = label is not None and node.get("label") == label
            if labelled or any(under(m, MEDIUM_MOUNTS) for m in mounts(node)):
                identified = True
            if labelled or any(under(m, ("/run/install", "/run/initramfs")) for m in mounts(node)):
                medium.add(device.get("kname"))
    if not identified:
        raise Stop("no-medium", "The installer cannot tell which drive it is running from. Restart to try again.")

    # The computer's internal drives, without the one the installer runs from.
    internal = [device for device in tree
                if is_internal(device, facts["sd_cards"], facts["external"]) and device["kname"] not in medium]
    internal.sort(key=lambda d: (len(d["kname"]), d["kname"]))
    claims = claimed_names(facts["udev"])

    disks = []
    for device in internal:
        disk = Disk(device["kname"])
        disk.size = int(device["size"])
        disk.model = clean(device.get("model"))
        disk.serial = serial_of(device)
        disk.path = stable_path(disk.name, claims)
        if disk.size < MIN_DISK_BYTES:
            disk.refusal, disk.action = TOO_SMALL, DO_SIZE
        elif disk.path is None:
            disk.refusal, disk.action = NAMELESS, DO_PORT
        disks.append(disk)
    for disk in disks:
        disk.twin = bool(disk.serial) and sum(d.serial_end() == disk.serial_end() for d in disks) > 1
    return disks


def candidates(disks):
    if not disks:
        raise Stop("no-disk", "No internal drive was found for RuyaOS. Turn the computer off and check\n"
                              "that the drive is connected.")
    offered = [d for d in disks if d.refusal is None]
    if not offered:
        raise Stop("no-disk", "RuyaOS cannot use any drive in this computer. USB drives are not used.\n" +
                              "\n".join(refused_entry(d) for d in disks))
    return offered


def size_text(size):
    if size >= 10**12:
        return "%.1f TB" % (size / 10**12)
    return "%d GB" % round(size / 10**9)


def title(disk):
    return "%s  %s" % (size_text(disk.size), disk.model or "drive with no model name")


def wrap(text, indent="      "):
    """Lines that fit the 80 columns of the console."""
    return textwrap.fill(text, width=78, initial_indent=indent, subsequent_indent=indent)


def details(disk):
    """What tells one drive from another."""
    if not disk.serial:
        return wrap("No serial number. The installer calls it %s." % disk.name)
    call = ". The installer calls it %s." % disk.name if disk.twin else ""
    return wrap("Serial number ends in " + disk.serial_end() + call)


def entry(disk, number=None):
    lead = "  %d)  " % number if number else "  "
    return "%s%s\n%s" % (lead, title(disk), details(disk))


def refused_entry(disk):
    return "\n".join(("  Cannot be chosen, stays as it is:", wrap(title(disk)), details(disk),
                      wrap("Why: %s." % disk.refusal), wrap("What you can do: " + disk.action)))


def kickstart(disk):
    """The drive commands for the one chosen drive. ignoredisk hides every other drive from Anaconda."""
    path = disk.path
    if not path or not SAFE_NAME.fullmatch(path.rsplit("/", 1)[-1]):
        raise Stop("no-name", "The drive has no stable name. Restart to try again.")
    return "".join(line + "\n" for line in (
        "ignoredisk --only-use=" + path,
        "clearpart --all --initlabel --disklabel=gpt --drives=" + path,
        "bootloader --boot-drive=" + path,
        "reqpart --add-boot",
        "part /boot --fstype=xfs --size=2048 --ondisk=" + path,
        "part / --fstype=xfs --grow --ondisk=" + path,
    ))


NOT_YES = "That was not YES in capital letters. Nothing was erased."
WARNING = ("Everything on it will be erased. This cannot be undone.\n"
           "If it works together with another drive (RAID), the files on both are lost.")


def choose(disks, console):
    """Asks until somebody has typed YES for a drive. There is no default and no time limit."""
    offered = candidates(disks)
    others = [d for d in disks if d.refusal is not None]
    while True:
        console.show("\n\nRuyaOS installer\n")
        number = 1
        if len(disks) > 1:
            console.show("RuyaOS goes on one drive. USB drives are not listed.\n"
                         "To stop now, turn the computer off.\n")
            for position, disk in enumerate(offered, 1):
                console.show(entry(disk, position))
            for disk in others:
                console.show(refused_entry(disk))
            mark = " ".join("%d=%s" % (n, d.serial_end() or d.name) for n, d in enumerate(offered, 1))
            answer = console.ask("\nType the number of the drive for RuyaOS, then press Enter: ", "ask " + mark)
            if answer not in [str(n) for n in range(1, len(offered) + 1)]:
                console.show("There is no drive with that number.")
                continue
            number = int(answer)
        disk = offered[number - 1]
        console.show("RuyaOS will be installed on this drive.\n\n" + entry(disk) + "\n\n" + WARNING)
        answer = console.ask("Type YES in capital letters to install, or turn the computer off to stop: ",
                             "confirm %d %s" % (number, disk.serial_end() or disk.name))
        if answer == "YES":
            return disk
        if answer:
            console.show(NOT_YES)


def check_again(chosen, disks):
    """The drive the kickstart will name is still the one that was chosen (sda and sdb can swap)."""
    # analyse() names a drive only by a name it alone claims, so a twin that turned up changes the path.
    now = [d for d in disks if d.path == chosen.path and d.refusal is None]
    if len(now) != 1 or (now[0].size, now[0].serial, now[0].model) != (chosen.size, chosen.serial, chosen.model):
        raise Stop("changed", "The drives changed while the installer was working. Do not plug in or unplug "
                              "drives. Restart to try again.")


def write(output, text):
    with open(output + ".new", "w", encoding="ascii", newline="\n") as out:
        out.write(text)
    os.replace(output + ".new", output)


def run(cmdline, read_facts, console, output):
    """Decides and writes `output`. Raises Stop, with `output` absent, when nothing may be erased."""
    if os.path.exists(output):
        os.remove(output)
    if rescue_asked(cmdline):
        # No drive is read or asked for. The kickstart needs the file, and this line is why no
        # installation can follow.
        write(output, RESCUE)
        console.show("\nRescue mode: no drive is chosen and RuyaOS is not installed.")
        console.mark("rescue")
        return
    chosen = choose(analyse(read_facts()), console)
    check_again(chosen, analyse(read_facts()))
    write(output, kickstart(chosen))
    console.mark("chosen " + (chosen.serial_end() or chosen.name))


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as file:
            return file.read().strip()
    except OSError:
        return ""


def is_external(name):
    """A parent the kernel calls removable (Thunderbolt and the like, ADR-071 point 1)."""
    folder = os.path.realpath("/sys/block/" + name)
    while folder.startswith("/sys/devices/"):
        if read_text(folder + "/removable") == "removable":
            return True
        folder = os.path.dirname(folder)
    return False


def read_cmdline():
    return " ".join(read_text(path) for pattern in CMDLINE_FILES for path in sorted(glob.glob(pattern)))


def output_of(command):
    return subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace", check=True).stdout


def gather():
    """What analyse() needs, read from the running installer. Reads only."""
    subprocess.run(["udevadm", "settle", "--timeout=60"], check=False)
    lsblk = output_of(LSBLK)
    udev = output_of(UDEV)
    names = os.listdir("/sys/block")
    return {
        "lsblk": lsblk,
        "udev": udev,
        "cmdline": read_cmdline(),
        "sd_cards": {n for n in names if read_text("/sys/block/%s/device/type" % n) == "SD"},
        "external": {n for n in names if is_external(n)},
    }


class Console:
    """The terminal Anaconda runs on (its tmux pane on the first console), and markers on the serial port."""

    def __init__(self):
        try:
            self.input = open("/dev/tty", encoding="utf-8", errors="replace")
            self.output = open("/dev/tty", "w", encoding="utf-8", errors="replace")
        except OSError:
            self.input = None
            self.output = None

    def show(self, text):
        print(text)  # the script's log
        if self.output:
            self.output.write(text + "\n")
            self.output.flush()

    def mark(self, text):
        """One line for scripts/vm-iso-check.ps1. No serial port: no line."""
        try:
            port = os.open("/dev/ttyS0", os.O_WRONLY | os.O_NOCTTY | os.O_NONBLOCK)
            try:
                os.write(port, ("\r\nRUYA_DISK %s\r\n" % text).encode("ascii", "replace"))
            finally:
                os.close(port)
        except OSError:
            pass

    def read(self, prompt, mark=None):
        """A typed line; "" when there is no keyboard to read."""
        if not self.input:
            return ""
        import termios  # Linux only: the functions above are tested on any host
        # What was typed before the question was on the screen answers nothing.
        termios.tcflush(self.input.fileno(), termios.TCIFLUSH)
        self.output.write(prompt)
        self.output.flush()
        if mark:
            self.mark(mark)
        return self.input.readline()

    def ask(self, prompt, mark):
        line = self.read(prompt, mark)
        if not line:
            raise Stop("no-keyboard", NO_KEYBOARD)
        return line.strip()


def halt(console, stop):
    """Says why, and never returns to Anaconda: the computer is restarted or turned off."""
    console.mark("stop " + stop.code)
    text = str(stop)
    if "\n" not in text:
        text = wrap(text, "")
    console.show("\n\nRuyaOS was not installed. Nothing was erased.\n\n%s\n" % text)
    try:
        # With no keyboard there is nothing to press.
        if stop.code != "no-keyboard" and console.read(
                "Press Enter to restart, or turn the computer off.\n"
                "Remove the USB stick if you do not want the installer to start again.\n"):
            subprocess.run(["systemctl", "reboot"], check=False)
    except (OSError, KeyboardInterrupt):
        pass
    while True:
        time.sleep(3600)


def main():
    console = Console()
    try:
        run(read_cmdline(), gather, console, OUTPUT)
    except Stop as stop:
        halt(console, stop)
    except BaseException as error:  # whatever went wrong: say so and erase nothing
        text = "The installer failed while looking at the drives: " + clean(repr(error), 200)
        halt(console, Stop("error", text + ". Restart to try again."))
    return 0


if __name__ == "__main__":
    sys.exit(main())
