"""The RuyaOS installer: which one drive is erased (RUY-2404, spec 01-platform section 5.1).

The installer ISO's kickstart runs this file as its %pre script (scripts/bib-iso-config.py puts it
there) and includes the file it writes, OUTPUT. That file is the only place the installer gets a
command that touches a drive. It is written last, and only for a drive that is the computer's one
internal drive or that somebody chose and confirmed. A drive that is part of a set or a volume with
another drive is never one of those. When the computer was started in rescue mode the file holds
only `rescue --nomount`. In every other case nothing is written: the script waits with a sentence
on the screen, and if it dies, Anaconda finds no file to include and ends. When in doubt it
refuses: failing means erasing nothing.

Everything above gather() is pure (text in, text out) and tested on the host with fixtures
(scripts/test-installer-disks.py). Standard library only: it runs in the installer's Python.
No line of this file may start with a percent sign, which would end the kickstart section.
"""
import glob
import json
import os
import re
import struct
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
# Every device's udev record: the only place that says which names each one claims.
UDEV = ["udevadm", "info", "--export-db"]
# --devicesfile "": every drive is looked at, whatever list the installer's LVM keeps.
PVS = ["pvs", "--devicesfile", "", "--readonly", "--noheadings", "--reportformat", "json",
       "--options", "pv_name,vg_uuid,pv_mda_count,pv_count,vg_missing_pv_count"]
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

LINUX_FILESYSTEMS = ("ext2", "ext3", "ext4", "xfs", "btrfs", "LVM2_member", "crypto_LUKS", "swap")
WINDOWS_FILESYSTEMS = ("ntfs", "BitLocker", "ReFS")
# Microsoft reserved and Windows recovery.
WINDOWS_PARTTYPES = ("e3c9e316-0b5c-4db8-817d-f92df00215ae", "de94bba4-06d1-4d40-a16a-bfd50179d6ac")
ESP_PARTTYPES = ("c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "0xef")

# Sets that can reach over several drives and whose other members cannot be told from here:
# the reason on the screen, by file system signature and by partition type.
REACHES = ", which can reach over several drives"
DYNAMIC = "it is a Windows dynamic disk" + REACHES
SPACES = "it belongs to Windows Storage Spaces" + REACHES
ZFS = "it belongs to a ZFS pool" + REACHES
SET_FILESYSTEMS = {
    "zfs_member": ZFS,
    "bcache": "it is part of a bcache cache" + REACHES,
    "bcachefs": "it belongs to a bcachefs volume" + REACHES,
    "VMFS_volume_member": "it belongs to a VMware datastore" + REACHES,
    "jbd": "it holds the journal of a file system on another device",
    "xfs_external_log": "it holds the journal of a file system on another device",
}
SET_PARTTYPES = {
    "5808c8aa-7e8f-42e0-85d2-e1e90434cfb3": DYNAMIC,
    "af9b60a0-1431-4f62-bc68-3311714a69ad": DYNAMIC,
    "0x42": DYNAMIC,
    "e75caf8f-f680-4cee-afa3-b001e56efc2d": SPACES,
    "558d43c5-a1ac-43c0-aac8-d1472b2923d1": SPACES,
    "0xe7": SPACES,
    "6a898cc3-1dd2-11b2-99a6-080020736631": ZFS,
    "516e7cba-6ecf-11d6-8ff8-00022d09712b": ZFS,
}
RAID = "it is part of a RAID set" + REACHES
MULTIPATH = "it is one path of a multipath drive"
# The btrfs superblock: where it is, its magic, and where the number of devices is.
BTRFS_SUPER, BTRFS_SUPER_SIZE, BTRFS_MAGIC = 0x10000, 0x1000, b"_BHRfS_M"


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
        self.twin = False     # another drive's serial number ends the same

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


def rescue_asked(cmdline):
    """Whether Anaconda starts its rescue mode: the last inst.rescue counts, as Anaconda reads it."""
    asked = False
    for word in cmdline.split():
        key, _, value = word.partition("=")
        if key == "inst.rescue":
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


def filesystem(node, probed):
    return node.get("fstype") or probed.get(node.get("kname"), {}).get("TYPE") or ""


def partition_type(node, probed):
    return (node.get("parttype") or probed.get(node.get("kname"), {}).get("PART_ENTRY_TYPE") or "").lower()


def describe(device, probed):
    """What is on a drive, in the words of the list."""
    words = []

    def add(word):
        if word not in words:
            words.append(word)

    esp = False
    for node in nodes(device):
        fstype = filesystem(node, probed)
        parttype = partition_type(node, probed)
        if parttype == GAMES_PARTTYPE:
            add("RuyaOS games drive")
        elif parttype in ESP_PARTTYPES:
            esp = True
        elif fstype in WINDOWS_FILESYSTEMS or parttype in WINDOWS_PARTTYPES:
            add("Windows or Windows files")
        elif fstype.endswith("_raid_member"):
            add("part of a RAID set")
        elif fstype in LINUX_FILESYSTEMS:
            add("Linux")
        elif fstype or node.get("type") == "part":
            add("other data")
    if words:
        return ", ".join(words)
    if esp:
        return "only an EFI partition, which may start the system on another drive"
    return "nothing found"


def parse_pvs(text):
    """The physical volumes of `pvs --reportformat json`; none when it cannot be read."""
    try:
        return [row for report in json.loads(text)["report"] for row in report["pv"]]
    except (ValueError, KeyError, TypeError):
        return []


def btrfs_super(block):
    """(file system id, number of devices) from a btrfs superblock; None when it is not one."""
    if len(block) < 0x90 or block[0x40:0x48] != BTRFS_MAGIC:
        return None
    return block[0x20:0x30].hex(), struct.unpack_from("<Q", block, 0x88)[0]


def number(value):
    """A count from LVM; -1, which no rule accepts, when it is none."""
    try:
        return int(value)
    except (TypeError, ValueError):
        return -1


def device_name(device):
    """A drive as a reason names it."""
    disk = Disk(device.get("kname") or "")
    disk.size = int(device.get("size") or 0)
    disk.model = clean(device.get("model"))
    disk.serial = serial_of(device)
    end = "serial ends in " + disk.serial_end() if disk.serial else disk.name
    return "the %s %s (%s)" % (size_text(disk.size), disk.model or "drive with no model name", end)


def serial_of(device):
    return re.sub(r"[^A-Za-z0-9._-]", "", clean(device.get("serial"), 64))


def spanning(tree, probed, pvs, supers):
    """The drives that are part of a set or a volume which is, or may be, on another drive too:
    top-level device name to the reason. Every device counts, USB drives included."""
    drives = {device.get("kname"): device for device in tree}
    everything = [(device.get("kname"), node) for device in tree for node in nodes(device)]
    owners = {}  # a partition or volume, by kernel name and by device-mapper name, to its drives
    for drive, node in everything:
        for name in (node.get("kname"), node.get("name")):
            if name:
                owners.setdefault(name, set()).add(drive)
    reasons = {}

    def refuse(drive, reason):
        reasons.setdefault(drive, reason)

    def refuse_set(what, on, missing):
        """A volume over the drives `on`, `missing` when a part of it is on no drive that is here."""
        for drive in on:
            others = [device_name(drives[other]) for other in sorted(on - {drive})]
            where = ["is also on " + " and ".join(others)] if others else []
            if missing:
                where.append("has a part on a drive that is not here")
            refuse(drive, "it holds part of %s that %s" % (what, " and ".join(where)))

    # Where the other members of a set can be told: RAID and ZFS members carry their set's id, and an
    # assembled array hangs under each of its drives.
    sets = {}
    for drive, node in everything:
        fstype = filesystem(node, probed)
        uuid = node.get("uuid") or probed.get(node.get("kname"), {}).get("UUID")
        if uuid and (fstype.endswith("_raid_member") or fstype == "zfs_member"):
            sets.setdefault((fstype, uuid), set()).add(drive)
    partners = {}
    for on in list(sets.values()) + list(owners.values()):
        for drive in on:
            partners.setdefault(drive, set()).update(on - {drive})

    def also_on(drive, reason):
        others = [device_name(drives[other]) for other in sorted(partners.get(drive, ()))]
        return reason + (", and is also on " + " and ".join(others) if others else "")

    # A signature or a kind of device that is enough by itself, whether or not the others are here.
    for drive, node in everything:
        fstype, parttype, kind = filesystem(node, probed), partition_type(node, probed), node.get("type") or ""
        if fstype == "mpath_member" or kind == "mpath":
            refuse(drive, also_on(drive, MULTIPATH))
        elif fstype.endswith("_raid_member") or kind.startswith("raid") or kind in ("linear", "md", "dmraid"):
            refuse(drive, also_on(drive, RAID))
        elif fstype in SET_FILESYSTEMS:
            refuse(drive, also_on(drive, SET_FILESYSTEMS[fstype]))
        elif parttype in SET_PARTTYPES:
            refuse(drive, SET_PARTTYPES[parttype])

    # LVM: a volume group is allowed only when all its physical volumes are on one drive.
    groups, known, incomplete = {}, set(), set()
    for row in pvs:
        leaf = str(row.get("pv_name", "")).rsplit("/", 1)[-1]
        if row.get("vg_uuid"):
            groups.setdefault(row["vg_uuid"], []).append((leaf, row))
            known.add(leaf)
        elif number(row.get("pv_mda_count")) > 0:
            known.add(leaf)  # a physical volume of no group
    for members in groups.values():
        on = set().union(*[owners.get(leaf, set()) for leaf, _ in members])
        missing = any(leaf not in owners or number(row.get("vg_missing_pv_count")) != 0
                      or number(row.get("pv_count")) != len(members) for leaf, row in members)
        if len(on) > 1 or missing:
            refuse_set("an LVM volume group", on, missing)
        if missing:
            incomplete |= on
    for drive, node in everything:
        if filesystem(node, probed) == "LVM2_member" and not {node.get("kname"), node.get("name")} & known:
            refuse(drive, "its LVM volume group could not be read, so it may reach over several drives")

    # btrfs: the superblock says how many devices the file system has.
    volumes = {}
    for drive, node in everything:
        if filesystem(node, probed) != "btrfs":
            continue
        found = supers.get(node.get("kname"))
        if found is None:
            refuse(drive, "its btrfs volume could not be read, so it may reach over several drives")
        elif found[1] != 1:
            volumes.setdefault(found, {}).setdefault(node.get("kname"), set()).add(drive)
    for (_, count), members in volumes.items():
        on = set().union(*members.values())
        missing = len(members) < count
        if len(on) > 1 or missing:
            refuse_set("a btrfs volume", on, missing)
        if missing:
            incomplete |= on

    # Anything else the kernel has put together from more than one drive.
    for drive, node in everything:
        on = owners[node.get("kname")]
        if node.get("type") not in ("disk", "part") and len(on) > 1:
            refuse_set("a volume", on, False)

    # A locked LUKS container shows nothing of what is in it: it can be one volume with a second
    # container, or the part that another drive's volume misses.
    encrypted = {drive for drive, node in everything if filesystem(node, probed) == "crypto_LUKS"}
    for drive in encrypted:
        others = sorted((encrypted | incomplete) - {drive})
        if others:
            refuse(drive, "it is encrypted and may be one volume with %s" %
                   " and ".join(device_name(drives[other]) for other in others))
    return reasons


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
    supers = {name: btrfs_super(block) for name, block in facts["btrfs"].items()}
    sets = spanning(tree, probed, parse_pvs(facts["pvs"]), supers)
    claims = claimed_names(facts["udev"])

    disks = []
    for device in internal:
        disk = Disk(device["kname"])
        disk.size = int(device["size"])
        disk.model = clean(device.get("model"))
        disk.serial = serial_of(device)
        disk.contents = describe(device, probed)
        disk.path = stable_path(disk.name, claims)
        if disk.name in medium:
            disk.refusal = "the installer runs from it"
        elif disk.name in sets:
            disk.refusal = sets[disk.name]
        elif disk.size < MIN_DISK_BYTES:
            disk.refusal = "too small, RuyaOS needs " + size_text(MIN_DISK_BYTES)
        elif disk.path is None:
            disk.refusal = "it has no stable name, so the installer could erase another drive with it"
        disks.append(disk)
    for disk in disks:
        disk.twin = bool(disk.serial) and sum(d.serial_end() == disk.serial_end() for d in disks) > 1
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
    if disk.twin:
        serial += " (%s)" % disk.name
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
    def identity(disk):
        return (disk.size, disk.serial, disk.model, disk.contents)

    # analyse() names a drive only by a name it alone claims, so a twin that turned up changes the path.
    now = [d for d in disks if d.path == chosen.path and d.refusal is None]
    if (len(now) != 1 or identity(now[0]) != identity(chosen)
            or (not asked and not needs_no_choice(disks))):
        raise Stop("changed", "The drives changed while the installer was working.")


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
    disks = analyse(read_facts())
    asked = not needs_no_choice(disks)
    if asked:
        chosen = choose(disks, console)
    else:
        chosen = disks[0]
        console.show("\nRuyaOS goes on the only drive of this computer. It is erased.\n" + entry(1, chosen))
        console.mark("auto " + (chosen.serial_end() or chosen.name))
    check_again(chosen, asked, analyse(read_facts()))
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


def output_of(command, check):
    return subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace", check=check).stdout


def read_superblock(name):
    """The bytes of a device's btrfs superblock; empty when it cannot be read."""
    try:
        with open("/dev/" + name, "rb") as device:
            device.seek(BTRFS_SUPER)
            return device.read(BTRFS_SUPER_SIZE)
    except OSError:
        return b""


def gather():
    """What analyse() needs, read from the running installer. Reads only."""
    subprocess.run(["udevadm", "settle", "--timeout=60"], check=False)
    lsblk = output_of(LSBLK, True)
    # blkid exits 2 when it finds nothing at all.
    blkid = output_of(BLKID, False)
    udev = output_of(UDEV, True)
    try:
        # A failure leaves no rows, and a drive with an LVM signature is then refused.
        pvs = output_of(PVS, False)
    except OSError:
        pvs = ""
    probed = parse_blkid(blkid)
    btrfs = {node["kname"]: read_superblock(node["kname"])
             for device in json.loads(lsblk)["blockdevices"] for node in nodes(device)
             if filesystem(node, probed) == "btrfs"}
    names = os.listdir("/sys/block")
    return {
        "lsblk": lsblk,
        "blkid": blkid,
        "udev": udev,
        "pvs": pvs,
        "btrfs": btrfs,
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
        run(read_cmdline(), gather, console, OUTPUT)
    except Stop as stop:
        halt(console, stop)
    except BaseException as error:  # whatever went wrong: say so and erase nothing
        halt(console, Stop("error", "The installer failed while looking at the drives: " + clean(repr(error), 200)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
