"""The RuyaOS installer: which one drive is erased (RUY-2404, spec 01-platform section 5.1).

The installer ISO's kickstart runs this file as its %pre script (scripts/bib-iso-config.py puts it
there) and includes the file it writes, OUTPUT. That file is the only place the installer gets a
command that touches a drive. It is written last, and only for a drive that is the computer's one
internal drive or that somebody chose and confirmed. In every other case nothing is written: the
script waits with a sentence on the screen, and if it dies, Anaconda finds no file to include and
ends. Failing means erasing nothing.

Everything above gather() is pure (text in, text out) and tested on the host with fixtures
(scripts/test-installer-disks.py). Standard library only: it runs in the installer's Python.
No line of this file may start with a percent sign, which would end the kickstart section.
"""
import json
import os
import re
import subprocess
import sys
import textwrap
import time

# The least drive RuyaOS is installed on (the number on the box: decimal bytes).
MIN_DISK_BYTES = 40 * 10**9
# The partition type of a RuyaOS storage drive (ADR-071 point 1).
GAMES_PARTTYPE = "75494720-88c0-4794-821b-fe31c915e6c1"
OUTPUT = "/tmp/ruya-disk.ks"

# NAME is what makes lsblk nest partitions and volumes under their drive (children); without it the list is flat.
LSBLK = ["lsblk", "--json", "--bytes", "--output",
         "NAME,KNAME,TYPE,SIZE,RO,RM,TRAN,MODEL,SERIAL,FSTYPE,LABEL,UUID,PARTTYPE,MOUNTPOINTS"]
BLKID = ["blkid", "--cache-file", "/dev/null", "--output", "export"]

# Only these names are drives. zram, loop, md, dm, sr, fd, nbd, ram and eMMC boot areas are not.
DISK_NAME = re.compile(r"(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme\d+n\d+|mmcblk\d+)")
EXTERNAL_TRANSPORTS = ("usb", "iscsi", "fc", "fcoe", "ieee1394")
# Where the installer mounts what it runs from.
MEDIUM_MOUNTS = ("/run/install/repo", "/run/install/isodir", "/run/install/source", "/run/initramfs/live")
# The stable names of a drive, best first; by-path is the fallback for a drive without a serial number.
ID_PREFIXES = ("wwn-", "nvme-eui.", "nvme-uuid.", "nvme-", "ata-", "scsi-", "virtio-", "mmc-")
# A name outside this never reaches the kickstart.
SAFE_NAME = re.compile(r"[A-Za-z0-9._:+=@-]+")

LINUX_FILESYSTEMS = ("ext2", "ext3", "ext4", "xfs", "btrfs", "LVM2_member", "crypto_LUKS", "swap")
WINDOWS_FILESYSTEMS = ("ntfs", "BitLocker", "ReFS")
# Microsoft reserved and Windows recovery.
WINDOWS_PARTTYPES = ("e3c9e316-0b5c-4db8-817d-f92df00215ae", "de94bba4-06d1-4d40-a16a-bfd50179d6ac")
ESP_PARTTYPES = ("c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "0xef")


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
        self.contents = ""
        self.path = None      # "disk/by-id/...", as the kickstart names it
        self.refusal = None   # why it cannot be chosen; None: it can

    def serial_end(self):
        return self.serial[-6:]


def clean(text, limit=40):
    """A string from a drive, safe to print: printable ASCII only, one line, short."""
    printable = "".join(c if " " <= c <= "~" else " " for c in (text or ""))
    return " ".join(printable.split())[:limit]


def parse_blkid(text):
    """`blkid --output export`: blocks of KEY=value lines, keyed by the device's name."""
    found = {}
    for block in re.split(r"\n\s*\n", text):
        values = dict(line.split("=", 1) for line in block.splitlines() if "=" in line)
        if "DEVNAME" in values:
            found[values["DEVNAME"].rsplit("/", 1)[-1]] = values
    return found


def medium_label(cmdline):
    """The label of the installer's own file system, from the kernel command line."""
    match = re.search(r"inst\.(?:stage2|repo)=hd:LABEL=([^\s:]+)", cmdline)
    if not match:
        return None
    return re.sub(r"\\x([0-9a-fA-F]{2})", lambda m: chr(int(m.group(1), 16)), match.group(1))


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


def stable_path(name, links):
    by_id, by_path = [], []
    for link, target in links.items():
        folder, _, leaf = link.rpartition("/")
        if target != name or not SAFE_NAME.fullmatch(leaf) or re.search(r"-part\d+$", leaf):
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


def describe(device, probed):
    """What is on a drive, in the words of the list."""
    words = []

    def add(word):
        if word not in words:
            words.append(word)

    everything = list(nodes(device))
    esp_only = False
    for node in everything:
        extra = probed.get(node.get("kname"), {})
        fstype = node.get("fstype") or extra.get("TYPE") or ""
        parttype = (node.get("parttype") or extra.get("PART_ENTRY_TYPE") or "").lower()
        if parttype == GAMES_PARTTYPE:
            add("RuyaOS games drive")
        elif parttype in ESP_PARTTYPES:
            esp_only = True
        elif fstype in WINDOWS_FILESYSTEMS or parttype in WINDOWS_PARTTYPES:
            add("Windows or Windows files")
        elif fstype.endswith("_raid_member"):
            add("part of a RAID set")
        elif fstype in LINUX_FILESYSTEMS:
            add("Linux")
        elif fstype or node.get("type") == "part":
            add("other data")
    if not words:
        return "other data" if esp_only else "nothing found"
    return ", ".join(words)


def shared_storage(devices):
    """The drives that hold one volume between them: erasing one of them loses the other's part too."""
    owners = {}
    for device in devices:
        for node in nodes(device):
            if node.get("type") not in ("disk", "part"):
                owners.setdefault(("volume", node.get("kname")), set()).add(device["kname"])
            if node.get("fstype") == "btrfs" and node.get("uuid"):
                owners.setdefault(("btrfs", node.get("uuid")), set()).add(device["kname"])
    return set().union(*[names for names in owners.values() if len(names) > 1])


def analyse(facts):
    """The computer's internal drives, from what gather() read."""
    try:
        tree = json.loads(facts["lsblk"])["blockdevices"]
    except (ValueError, KeyError, TypeError):
        raise Stop("unreadable", "The installer could not read the drives.")
    probed = parse_blkid(facts["blkid"])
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
        raise Stop("no-medium", "The installer cannot tell which drive it is running from.")

    internal = []
    for device in tree:
        name = device.get("kname") or ""
        if (device.get("type") != "disk" or not DISK_NAME.fullmatch(name)
                or flag(device.get("ro")) or flag(device.get("rm"))
                or (device.get("tran") or "") in EXTERNAL_TRANSPORTS
                or name in facts["sd_cards"] or name in facts["external"]
                or not int(device.get("size") or 0)):
            continue
        internal.append(device)
    internal.sort(key=lambda d: (len(d["kname"]), d["kname"]))
    shared = shared_storage(internal)

    disks = []
    for device in internal:
        disk = Disk(device["kname"])
        disk.size = int(device["size"])
        disk.model = clean(device.get("model"))
        disk.serial = re.sub(r"[^A-Za-z0-9._-]", "", clean(device.get("serial"), 64))
        disk.contents = describe(device, probed)
        if disk.name in shared:
            disk.contents += ", shares a volume with another drive"
        disk.path = stable_path(disk.name, facts["links"])
        kinds = [node.get("type") or "" for node in nodes(device)]
        if disk.name in medium:
            disk.refusal = "the installer runs from it"
        elif (any(k.startswith("raid") or k in ("linear", "md", "mpath", "dmraid") for k in kinds)
              or device.get("fstype") == "mpath_member"):
            disk.refusal = "it is in use as part of a RAID or multipath set"
        elif disk.size < MIN_DISK_BYTES:
            disk.refusal = "too small, RuyaOS needs " + size_text(MIN_DISK_BYTES)
        elif disk.path is None:
            disk.refusal = "it has no stable name"
        disks.append(disk)
    return disks


def candidates(disks):
    offered = [d for d in disks if d.refusal is None]
    if not offered:
        reasons = "".join("\n  %s\n%s" % (title(d), wrap(d.refusal + ".")) for d in disks)
        raise Stop("no-disk", "No drive in this computer can take RuyaOS. It needs an internal drive of at\n"
                              "least %s. USB drives are not used.%s" % (size_text(MIN_DISK_BYTES), reasons))
    return offered


def needs_no_choice(disks):
    """Only a computer with exactly one internal drive installs without a question."""
    return len(disks) == 1 and disks[0].refusal is None


def size_text(size):
    if size >= 10**12:
        return "%.1f TB" % (size / 10**12)
    return "%d GB" % round(size / 10**9)


def title(disk):
    return "%s  %s" % (size_text(disk.size), disk.model or "drive with no model name")


def details(disk):
    serial = "serial ends in " + disk.serial_end() if disk.serial else "no serial number, " + disk.name
    return "%s. On it: %s" % (serial, disk.contents)


def wrap(text, indent="      "):
    """Lines that fit the 80 columns of the console."""
    return textwrap.fill(text, width=78, initial_indent=indent, subsequent_indent=indent)


def entry(number, disk):
    return "  %d)  %s\n%s" % (number, title(disk), wrap(details(disk)))


def kickstart(disk):
    """The drive commands for the one chosen drive. ignoredisk hides every other drive from Anaconda."""
    path = disk.path
    if not path or not SAFE_NAME.fullmatch(path.rsplit("/", 1)[-1]):
        raise Stop("no-name", "The drive has no stable name.")
    return "".join(line + "\n" for line in (
        "ignoredisk --only-use=" + path,
        "clearpart --all --initlabel --disklabel=gpt --drives=" + path,
        "bootloader --boot-drive=" + path,
        "reqpart --add-boot",
        "part /boot --fstype=xfs --size=2048 --ondisk=" + path,
        "part / --fstype=xfs --grow --ondisk=" + path,
    ))


def choose(disks, console):
    """Asks until somebody has picked a drive and typed YES. There is no default and no time limit."""
    offered = candidates(disks)
    others = [d for d in disks if d.refusal is not None]
    while True:
        console.show("\n\nRuyaOS installer: choose the drive\n\n"
                     "RuyaOS goes on one drive. Everything on that drive is erased.\n"
                     "The other drives are not touched. USB drives are not listed.\n"
                     "You need a keyboard here. To stop now, turn the computer off.\n")
        for number, disk in enumerate(offered, 1):
            console.show(entry(number, disk))
        for disk in others:
            console.show("  Not possible: %s\n%s\n%s" % (title(disk), wrap(details(disk)),
                                                         wrap("Why: %s." % disk.refusal)))
        mark = " ".join("%d=%s" % (n, d.serial_end() or d.name) for n, d in enumerate(offered, 1))
        answer = console.ask("\nType the number of the drive for RuyaOS, then press Enter: ", "ask " + mark)
        numbers = [str(n) for n in range(1, len(offered) + 1)]
        if answer not in numbers:
            console.show("There is no drive with that number.")
            continue
        disk = offered[int(answer) - 1]
        console.show("\nYou chose:\n" + entry(int(answer), disk) + "\n\nEverything on it is erased.")
        confirmed = console.ask("Type YES in capital letters to erase it, or press Enter to go back: ",
                                "confirm %s %s" % (answer, disk.serial_end() or disk.name))
        if confirmed == "YES":
            return disk


def check_again(chosen, asked, disks):
    """The drive the kickstart will name is still the one that was chosen (sda and sdb can swap)."""
    now = [d for d in disks if d.path == chosen.path and d.refusal is None]
    if (len(now) != 1 or (now[0].size, now[0].serial, now[0].model) != (chosen.size, chosen.serial, chosen.model)
            or (not asked and not needs_no_choice(disks))):
        raise Stop("changed", "The drives changed while the installer was working.")


def run(read_facts, console, output):
    """Decides and writes `output`. Raises Stop, with `output` absent, when nothing may be erased."""
    if os.path.exists(output):
        os.remove(output)
    disks = analyse(read_facts())
    asked = not needs_no_choice(disks)
    if asked:
        chosen = choose(disks, console)
    else:
        chosen = disks[0]
        console.show("\nRuyaOS goes on the only drive of this computer. It is erased.\n" + entry(1, chosen))
        console.mark("auto " + (chosen.serial_end() or chosen.name))
    check_again(chosen, asked, analyse(read_facts()))
    text = kickstart(chosen)
    with open(output + ".new", "w", encoding="ascii", newline="\n") as out:
        out.write(text)
    os.replace(output + ".new", output)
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


def gather():
    """What analyse() needs, read from the running installer. Reads only."""
    subprocess.run(["udevadm", "settle", "--timeout=60"], check=False)
    lsblk = subprocess.run(LSBLK, capture_output=True, encoding="utf-8", errors="replace", check=True).stdout
    # blkid exits 2 when it finds nothing at all.
    blkid = subprocess.run(BLKID, capture_output=True, encoding="utf-8", errors="replace", check=False).stdout
    links = {}
    for folder in ("/dev/disk/by-id", "/dev/disk/by-path"):
        if os.path.isdir(folder):
            for leaf in os.listdir(folder):
                links[folder + "/" + leaf] = os.path.basename(os.path.realpath(folder + "/" + leaf))
    names = os.listdir("/sys/block")
    return {
        "lsblk": lsblk,
        "blkid": blkid,
        "cmdline": read_text("/proc/cmdline"),
        "links": links,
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
            raise Stop("no-keyboard", "The installer cannot read the keyboard.")
        return line.strip()


def halt(console, stop):
    """Says why, and never returns to Anaconda: the computer is restarted or turned off."""
    console.mark("stop " + stop.code)
    text = str(stop)
    if "\n" not in text:
        text = wrap(text, "")
    console.show("\n\nRuyaOS was not installed. Nothing was erased.\n\n%s\n" % text)
    try:
        if console.read("Turn the computer off, or press Enter to restart it.\n"):
            subprocess.run(["systemctl", "reboot"], check=False)
    except (OSError, KeyboardInterrupt):
        pass
    while True:
        time.sleep(3600)


def main():
    console = Console()
    try:
        run(gather, console, OUTPUT)
    except Stop as stop:
        halt(console, stop)
    except BaseException as error:  # whatever went wrong: say so and erase nothing
        halt(console, Stop("error", "The installer failed while looking at the drives: " + clean(repr(error), 200)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
