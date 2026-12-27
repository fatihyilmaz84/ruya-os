"""The RuyaOS installer: which one drive is erased (RUY-2404, spec 01-platform section 5.1).

The installer ISO's kickstart runs this file as its %pre script (scripts/bib-iso-config.py puts it
there) and includes the file it writes, OUTPUT. That file is the only place the installer gets a
command that touches a drive. It is written last, and only for a drive that is the computer's one
internal drive and empty, or that somebody was shown and confirmed with YES. A drive is only ever one
of those when everything recognised on it is known to live on one drive: whatever can be part of a
set or a volume with another drive, and whatever is not known here, is refused. When the computer was started in rescue mode the file holds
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
import shlex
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
       "--options", "pv_name,vg_uuid,pv_mda_count,pv_count,vg_missing_pv_count,pv_in_use"]
# Every signature on a device, not only the one blkid settles on. --no-act: it only reads.
WIPEFS = ["wipefs", "--no-act", "--json"]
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

# What may be on a drive that is taken: the formats known to live on one drive, and the partition
# types of Windows, EFI, Linux data and HFS+. Everything else that is recognised refuses the drive.
# ext, xfs, btrfs and LVM are looked into as well: each of them can have a part elsewhere.
ONE_DRIVE_SIGNATURES = ("ext2", "ext3", "ext4", "xfs", "btrfs", "LVM2_member", "crypto_LUKS", "swap",
                        "ntfs", "BitLocker", "vfat", "exfat", "hfsplus", "iso9660")
PARTITION_TABLES = ("gpt", "PMBR", "dos")
ONE_DRIVE_PARTTYPES = (
    GAMES_PARTTYPE,
    # Windows: data, reserved, recovery.
    "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7", "e3c9e316-0b5c-4db8-817d-f92df00215ae",
    "de94bba4-06d1-4d40-a16a-bfd50179d6ac",
    # EFI, and the unformatted partition a BIOS boot loader lives in.
    "c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "21686148-6449-6e6f-744e-656564454649",
    # Linux: data, root, home, srv, var, tmp, usr, boot, swap, LUKS.
    "0fc63daf-8483-4772-8e79-3d69d8477de4", "4f68bce3-e8cd-4db1-96e7-fbcaf984b709",
    "933ac7e1-2eb4-4f13-b844-0e14e2aef915", "3b8f8425-20e0-4f3b-907f-1a25a76f98e8",
    "4d21b016-b534-45c2-a9fb-5c16e091fd2d", "7ec6f557-3bc5-4aca-b293-16ef5df639d1",
    "8484680c-9521-48c6-9c11-b0720656f69e", "bc13c2ff-59e6-4262-a352-b275fd6f7172",
    "0657fd6d-a4ab-43c4-84e5-0933c84b4f4f", "ca7d7ccb-63ed-4c53-861c-1742536059cc",
    # HFS+.
    "48465300-0000-11aa-aa11-00306543ecac",
    # The same on an MBR drive: FAT, NTFS and exFAT, extended, Windows recovery, swap, Linux, HFS+, EFI.
    "0x1", "0x4", "0x6", "0x7", "0xb", "0xc", "0xe", "0x5", "0xf", "0x85", "0x27", "0x82", "0x83", "0xaf", "0xef")
# Microsoft reserved and Windows recovery.
WINDOWS_PARTTYPES = ("e3c9e316-0b5c-4db8-817d-f92df00215ae", "de94bba4-06d1-4d40-a16a-bfd50179d6ac")
WINDOWS_FILESYSTEMS = ("ntfs", "BitLocker", "ReFS")
LINUX_FILESYSTEMS = ("ext2", "ext3", "ext4", "xfs", "btrfs", "LVM2_member", "crypto_LUKS", "swap")
ESP_PARTTYPES = ("c12a7328-f81f-11d2-ba4b-00a0c93ec93b", "0xef")
LINUX_RAID_PARTTYPES = ("a19d880f-05fc-4d3b-a006-743f0f84911e", "0xfd")
LINUX_LVM_PARTTYPES = ("e6d6d379-f507-44c2-a23c-238f2a3df928", "0x8e")

# Why a drive cannot be chosen, in the words of the screen.
RAID = "it is part of a RAID set (several drives working as one)"
MULTIPATH = "it is a multipath drive (one drive wired in two ways)"
ZFS = "it belongs to a ZFS pool (storage over several drives)"
DYNAMIC = "it is a Windows dynamic disk (it can be joined to other drives)"
SPACES = "it belongs to Windows Storage Spaces (drives working as one)"
ELSEWHERE = "part of its file system is on another device"
UNREADABLE = "its %s storage could not be read, so other drives may be part of it"
REACHES = "it holds %s, which can reach over several drives"
LVM_GROUP = "an LVM volume group (Linux storage over several drives)"
BTRFS_VOLUME = "a btrfs volume (Linux files over several drives)"
NAMELESS = "the installer cannot name it safely and might erase another drive"
SIGNATURE_REASONS = {"zfs_member": ZFS, "jbd": ELSEWHERE, "xfs_external_log": ELSEWHERE}
SIGNATURE_NAMES = {
    "stratis": "a Stratis pool", "apfs": "an Apple APFS container", "LVM1_member": "an old LVM volume",
    "drbd": "a DRBD mirror", "ceph_bluestore": "Ceph storage", "oracleasm": "an Oracle ASM disk",
    "bcache": "a bcache cache", "bcachefs": "a bcachefs volume", "VMFS_volume_member": "a VMware datastore",
    "ReFS": "a Windows ReFS volume", "f2fs": "an F2FS file system",
}
PARTTYPE_REASONS = {
    "5808c8aa-7e8f-42e0-85d2-e1e90434cfb3": DYNAMIC,
    "af9b60a0-1431-4f62-bc68-3311714a69ad": DYNAMIC,
    "0x42": DYNAMIC,
    "e75caf8f-f680-4cee-afa3-b001e56efc2d": SPACES,
    "558d43c5-a1ac-43c0-aac8-d1472b2923d1": SPACES,
    "0xe7": SPACES,
    "6a898cc3-1dd2-11b2-99a6-080020736631": ZFS,
    "516e7cba-6ecf-11d6-8ff8-00022d09712b": ZFS,
    "52414944-0000-11aa-aa11-00306543ecac": REACHES % "an Apple RAID set",
    "52414944-5f4f-11aa-aa11-00306543ecac": REACHES % "an Apple RAID set",
    "53746f72-6167-11aa-aa11-00306543ecac": REACHES % "Apple CoreStorage",
    "7c3457ef-0000-11aa-aa11-00306543ecac": REACHES % "an Apple APFS container",
}

# What the person can do about a drive that cannot be chosen.
DO_SIZE = "Put in a drive of at least %d GB." % (MIN_DISK_BYTES // 10**9)
DO_MEDIUM = "Put the installer on a USB stick and start again."
DO_SET = ("Use another drive for RuyaOS. Or copy your files elsewhere, then break up the set in the "
          "system that made it.")
DO_PAIR = ("Turn off, unplug the other drive and start again. If one drive is left, it asks before it "
           "erases.")
DO_PORT = "Connect it to another port in the computer and start again."

# The superblocks looked into, all within the first bytes of a device.
HEAD_SIZE = 0x11000
HEAD_SIGNATURES = ("ext2", "ext3", "ext4", "xfs", "btrfs")
# The btrfs superblock: where it is, its magic, and where the number of devices is.
BTRFS_SUPER, BTRFS_MAGIC = 0x10000, b"_BHRfS_M"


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
        self.contents = ""
        self.path = None      # "disk/by-id/...", as the kickstart names it
        self.names = []       # the names of the volumes on it
        self.empty = False    # no partition table and no signature of any kind
        self.refusal = None   # why it cannot be chosen; None: it can
        self.action = None    # what the person can do about that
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


def filesystem(node, probed):
    return node.get("fstype") or probed.get(node.get("kname"), {}).get("TYPE") or ""


def partition_type(node, probed):
    value = (node.get("parttype") or probed.get(node.get("kname"), {}).get("PART_ENTRY_TYPE") or "").lower()
    # An MBR type is a number: 0x7 and 0x07 are one.
    return "0x%x" % int(value, 16) if re.fullmatch(r"0x[0-9a-f]+", value) else value


def parse_wipefs(text):
    """`wipefs --no-act --json`: every signature, by the device's name. A device with none has no entry."""
    found = {}
    try:
        for signature in json.loads(text)["signatures"]:
            found.setdefault(signature["device"].rsplit("/", 1)[-1], set()).add(signature["type"])
    except (ValueError, KeyError, TypeError, AttributeError):
        raise Stop("unreadable", "The installer could not read the drives. Restart to try again.")
    return found


def signatures(node, probed, wiped):
    """Everything any reader recognised on a device, partition tables left out."""
    found = {node.get("fstype"), probed.get(node.get("kname"), {}).get("TYPE")} | wiped.get(node.get("kname"), set())
    return sorted(found - {None, ""} - set(PARTITION_TABLES))


def is_empty(device, probed, wiped):
    """No partition table and no signature: there is nothing anybody could miss."""
    name = device.get("kname")
    return not (device.get("children") or wiped.get(name) or filesystem(device, probed)
                or probed.get(name, {}).get("PTTYPE") or partition_type(device, probed))


def describe(device, probed, wiped):
    """What is on a drive, in the words of the list."""
    found, types, others = set(), set(), False
    for node in nodes(device):
        parttype = partition_type(node, probed)
        here = signatures(node, probed, wiped)
        types.add(parttype)
        if parttype == GAMES_PARTTYPE or parttype in ESP_PARTTYPES:
            continue
        found.update(here)
        if not here and node.get("type") == "part" and parttype not in WINDOWS_PARTTYPES:
            others = True
    esp = bool(types & set(ESP_PARTTYPES))
    words = []
    if found & set(WINDOWS_FILESYSTEMS):
        words.append("Windows starts from this drive, and files" if esp else "files saved by Windows")
    elif types & set(WINDOWS_PARTTYPES):
        words.append("a Windows system partition")
    if GAMES_PARTTYPE in types:
        words.append("RuyaOS games drive")
    if any(f.endswith("_raid_member") for f in found):
        words.append("part of a RAID set")
    if found & set(LINUX_FILESYSTEMS):
        words.append("Linux")
    if others or any(f not in WINDOWS_FILESYSTEMS + LINUX_FILESYSTEMS and not f.endswith("_raid_member")
                     for f in found):
        words.append("other files or data")
    if words:
        return ", ".join(words)
    if esp:
        return "only a startup (EFI) partition. It may start a system on another drive"
    return "looks empty (no partitions found)"


def volume_names(device, probed):
    """The names a person gave the volumes on a drive, at most three."""
    names = []
    for node in nodes(device):
        name = clean(node.get("label") or probed.get(node.get("kname"), {}).get("LABEL"), 20).strip()
        if name and name not in names:
            names.append(name)
    return names[:3]


def parse_pvs(text):
    """The physical volumes of `pvs --reportformat json`; none when it cannot be read."""
    try:
        return [row for report in json.loads(text)["report"] for row in report["pv"]]
    except (ValueError, KeyError, TypeError):
        return []


def btrfs_super(head):
    """(file system id, number of devices) from a btrfs superblock; None when it is not one."""
    block = head[BTRFS_SUPER:BTRFS_SUPER + 0x90]
    if len(block) < 0x90 or block[0x40:0x48] != BTRFS_MAGIC:
        return None
    return block[0x20:0x30].hex(), struct.unpack_from("<Q", block, 0x88)[0]


def ext_elsewhere(head):
    """Whether an ext file system keeps its journal on another device; None when it cannot be told."""
    block = head[0x400:0x800]
    if len(block) < 0x400 or block[0x38:0x3a] != b"\x53\xef":
        return None
    compat = struct.unpack_from("<I", block, 0x5c)[0]
    inode, device = struct.unpack_from("<II", block, 0xe0)
    return device != 0 or bool(compat & 0x4 and inode == 0)  # 0x4: it has a journal


def xfs_elsewhere(head):
    """Whether an xfs keeps its log or a realtime part on another device; None when it cannot be told."""
    if len(head) < 0x38 or head[:4] != b"XFSB":
        return None
    realtime, log_start = struct.unpack_from(">Q", head, 16)[0], struct.unpack_from(">Q", head, 48)[0]
    return realtime != 0 or log_start == 0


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


def spanning(tree, probed, wiped, pvs, heads):
    """The drives that are, or may be, part of something on more than one drive: top-level device name
    to (reason, what to do). Every device counts, USB drives included."""
    drives = {device.get("kname"): device for device in tree}
    everything = [(device.get("kname"), node) for device in tree for node in nodes(device)]
    owners = {}  # a partition or volume, by kernel name and by device-mapper name, to its drives
    for drive, node in everything:
        for name in (node.get("kname"), node.get("name")):
            if name:
                owners.setdefault(name, set()).add(drive)
    reasons = {}

    def refuse(drive, reason, action=DO_SET):
        reasons.setdefault(drive, (reason, action))

    def names_of(others):
        return " and ".join(device_name(drives[other]) for other in sorted(others))

    def refuse_set(what, on, missing):
        """A volume over the drives `on`, `missing` when a part of it is on no drive that is here."""
        for drive in on:
            reason = "it holds part of " + what
            if on - {drive}:
                reason += ", and is also on " + names_of(on - {drive})
            if missing:
                reason += ", and has a part on a drive that is not here"
            refuse(drive, reason)

    # Where the other members of a set can be told: RAID and ZFS members carry their set's id, and an
    # assembled array hangs under each of its drives.
    sets = {}
    for drive, node in everything:
        uuid = node.get("uuid") or probed.get(node.get("kname"), {}).get("UUID")
        for signature in signatures(node, probed, wiped):
            if uuid and (signature.endswith("_raid_member") or signature == "zfs_member"):
                sets.setdefault((signature, uuid), set()).add(drive)
    partners = {}
    for on in list(sets.values()) + list(owners.values()):
        for drive in on:
            partners.setdefault(drive, set()).update(on - {drive})

    def also_on(drive, reason):
        others = partners.get(drive)
        return reason + (", and is also on " + names_of(others) if others else "")

    # A signature, a partition type or a kind of device that is enough by itself.
    incomplete = set()  # drives with storage that may miss a part
    for drive, node in everything:
        found = signatures(node, probed, wiped)
        parttype, kind = partition_type(node, probed), node.get("type") or ""
        if "mpath_member" in found or kind == "mpath":
            refuse(drive, also_on(drive, MULTIPATH))
        if any(f.endswith("_raid_member") for f in found) or kind.startswith("raid") or kind in ("linear", "md", "dmraid"):
            refuse(drive, also_on(drive, RAID))
        for signature in found:
            if signature not in ONE_DRIVE_SIGNATURES:
                what = SIGNATURE_NAMES.get(signature, clean(signature, 20) + " data")
                refuse(drive, also_on(drive, SIGNATURE_REASONS.get(signature, REACHES % what)))
        if parttype in PARTTYPE_REASONS:
            refuse(drive, PARTTYPE_REASONS[parttype])
        if parttype in LINUX_RAID_PARTTYPES:
            refuse(drive, also_on(drive, RAID))
        if parttype in LINUX_LVM_PARTTYPES and "LVM2_member" not in found:
            refuse(drive, UNREADABLE % "LVM")
            incomplete.add(drive)
        if parttype and parttype not in ONE_DRIVE_PARTTYPES + LINUX_LVM_PARTTYPES:
            refuse(drive, REACHES % ("a partition of type " + clean(parttype)))
        for family, elsewhere, names in (("ext", ext_elsewhere, ("ext2", "ext3", "ext4")),
                                         ("xfs", xfs_elsewhere, ("xfs",))):
            if set(found) & set(names):
                answer = elsewhere(heads.get(node.get("kname"), b""))
                if answer is None:
                    refuse(drive, UNREADABLE % family)
                elif answer:
                    refuse(drive, ELSEWHERE)

    # LVM: a volume group is allowed only when all its physical volumes are on one drive.
    groups, grouped, unused = {}, set(), set()
    for row in pvs:
        leaf = str(row.get("pv_name", "")).rsplit("/", 1)[-1]
        if row.get("vg_uuid"):
            groups.setdefault(row["vg_uuid"], []).append((leaf, row))
            grouped.add(leaf)
        elif number(row.get("pv_mda_count")) > 0 and row.get("pv_in_use") == "":
            unused.add(leaf)  # a physical volume that no group has ever taken
    for members in groups.values():
        on = set().union(*[owners.get(leaf, set()) for leaf, _ in members])
        missing = any(leaf not in owners or number(row.get("vg_missing_pv_count")) != 0
                      or number(row.get("pv_count")) != len(members) for leaf, row in members)
        if len(on) > 1 or missing:
            refuse_set(LVM_GROUP, on, missing)
        if missing:
            incomplete |= on
    for drive, node in everything:
        if ("LVM2_member" in signatures(node, probed, wiped)
                and not {node.get("kname"), node.get("name")} & (grouped | unused)):
            refuse(drive, UNREADABLE % "LVM")
            incomplete.add(drive)

    # btrfs: the superblock says how many devices the file system has. None at all is no answer.
    volumes = {}
    for drive, node in everything:
        if "btrfs" not in signatures(node, probed, wiped):
            continue
        found = btrfs_super(heads.get(node.get("kname"), b""))
        if found is None or found[1] == 0:
            refuse(drive, UNREADABLE % "btrfs")
            incomplete.add(drive)
        elif found[1] != 1:
            volumes.setdefault(found, {}).setdefault(node.get("kname"), set()).add(drive)
    for (_, count), members in volumes.items():
        on = set().union(*members.values())
        missing = len(members) < count
        if len(on) > 1 or missing:
            refuse_set(BTRFS_VOLUME, on, missing)
        if missing:
            incomplete |= on

    # Anything else the kernel has put together from more than one drive.
    for drive, node in everything:
        on = owners.get(node.get("kname"), set())
        if node.get("type") not in ("disk", "part") and len(on) > 1:
            refuse_set("a volume over several drives", on, False)

    # A locked LUKS container shows nothing of what is in it: it can be one volume with a second
    # container, or the part that another drive's volume misses.
    encrypted = {drive for drive, node in everything if "crypto_LUKS" in signatures(node, probed, wiped)}
    for drive in encrypted:
        others = (encrypted | incomplete) - {drive}
        if others:
            refuse(drive, "it is encrypted and may be one volume with " + names_of(others), DO_PAIR)
    return reasons


def is_internal(device, sd_cards, external):
    name = device.get("kname") or ""
    return bool(device.get("type") == "disk" and DISK_NAME.fullmatch(name)
                and not flag(device.get("ro")) and not flag(device.get("rm"))
                and (device.get("tran") or "") not in EXTERNAL_TRANSPORTS
                and name not in sd_cards and name not in external and int(device.get("size") or 0))


def analyse(facts):
    """The computer's internal drives, from what gather() read."""
    try:
        tree = json.loads(facts["lsblk"])["blockdevices"]
    except (ValueError, KeyError, TypeError):
        raise Stop("unreadable", "The installer could not read the drives. Restart to try again.")
    probed = parse_blkid(facts["blkid"])
    wiped = parse_wipefs(facts["wipefs"])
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

    internal = [device for device in tree if is_internal(device, facts["sd_cards"], facts["external"])]
    internal.sort(key=lambda d: (len(d["kname"]), d["kname"]))
    sets = spanning(tree, probed, wiped, parse_pvs(facts["pvs"]), facts["heads"])
    claims = claimed_names(facts["udev"])

    disks = []
    for device in internal:
        disk = Disk(device["kname"])
        disk.size = int(device["size"])
        disk.model = clean(device.get("model"))
        disk.serial = serial_of(device)
        disk.contents = describe(device, probed, wiped)
        disk.names = volume_names(device, probed)
        disk.empty = is_empty(device, probed, wiped)
        disk.path = stable_path(disk.name, claims)
        if disk.name in medium:
            disk.refusal, disk.action = "the installer runs from it", DO_MEDIUM
        elif disk.name in sets:
            disk.refusal, disk.action = sets[disk.name]
        elif disk.size < MIN_DISK_BYTES:
            disk.refusal, disk.action = "too small, RuyaOS needs " + size_text(MIN_DISK_BYTES), DO_SIZE
        elif disk.path is None:
            disk.refusal, disk.action = NAMELESS, DO_PORT
        disks.append(disk)
    for disk in disks:
        disk.twin = bool(disk.serial) and sum(d.serial_end() == disk.serial_end() for d in disks) > 1
    return disks


def candidates(disks):
    if not disks:
        raise Stop("no-disk", "No internal drive was found. Turn the computer off and check that\n"
                              "the drive is connected.")
    offered = [d for d in disks if d.refusal is None]
    if not offered:
        raise Stop("no-disk", "RuyaOS cannot use any drive in this computer. USB drives are not used.\n" +
                              "\n".join(refused_entry(d) for d in disks))
    return offered


def needs_no_choice(disks):
    """Only an empty drive that is the computer's one internal drive is taken without a question."""
    return len(disks) == 1 and disks[0].refusal is None and disks[0].empty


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
    """What a person can recognise a drive by: what is on it, the names on it, its serial number."""
    lines = [wrap("On it: " + disk.contents)]
    if disk.names:
        lines.append(wrap("Names on it: " + ", ".join(disk.names)))
    if not disk.serial:
        lines.append(wrap("No serial number. The installer calls it %s." % disk.name))
    else:
        call = ". The installer calls it %s." % disk.name if disk.twin else ""
        lines.append(wrap("Serial number ends in " + disk.serial_end() + call))
    return "\n".join(lines)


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


KEYBOARD = "You need a keyboard here. To stop now, turn the computer off.\n"
SERIAL_HINT = "The serial number is usually printed on the label of the drive.\n"
NOT_YES = "That was not YES in capital letters. Nothing was erased."


def confirm(console, prompt, disk, number):
    """True for YES; anything else that was typed is answered."""
    answer = console.ask(prompt, "confirm %d %s" % (number, disk.serial_end() or disk.name))
    if answer and answer != "YES":
        console.show(NOT_YES)
    return answer == "YES"


def choose(disks, console):
    """Asks until somebody has picked a drive and typed YES. There is no default and no time limit."""
    offered = candidates(disks)
    others = [d for d in disks if d.refusal is not None]
    while True:
        if len(disks) == 1:
            console.show("\n\nRuyaOS installer\n\n"
                         "This computer has one internal drive, and it is not empty.\n"
                         "Everything on this drive will be erased. This cannot be undone.\n"
                         "USB drives are not used.\n" + KEYBOARD + SERIAL_HINT)
            console.show(entry(offered[0]) + "\n")
            if confirm(console, "Type YES in capital letters to erase it, then press Enter: ", offered[0], 1):
                return offered[0]
            continue
        console.show("\n\nRuyaOS installer: choose the drive\n\n"
                     "RuyaOS goes on one drive. Everything on that drive is erased.\n"
                     "This cannot be undone. The other drives stay as they are.\n"
                     "USB drives are not listed.\n" + KEYBOARD + SERIAL_HINT)
        for number, disk in enumerate(offered, 1):
            console.show(entry(disk, number))
        for disk in others:
            console.show(refused_entry(disk))
        mark = " ".join("%d=%s" % (n, d.serial_end() or d.name) for n, d in enumerate(offered, 1))
        answer = console.ask("\nType the number of the drive for RuyaOS, then press Enter: ", "ask " + mark)
        if answer not in [str(n) for n in range(1, len(offered) + 1)]:
            console.show("There is no drive with that number.")
            continue
        disk = offered[int(answer) - 1]
        console.show("\nYou chose:\n" + entry(disk, int(answer)) +
                     "\n\nEverything on this drive will be erased. This cannot be undone.\n"
                     "The other drives stay as they are.")
        if confirm(console, "Type YES in capital letters to erase it, or press Enter to go back: ", disk, int(answer)):
            return disk


def check_again(chosen, asked, disks):
    """The drive the kickstart will name is still the one that was chosen (sda and sdb can swap)."""
    def identity(disk):
        return (disk.size, disk.serial, disk.model, disk.contents, disk.names, disk.empty)

    # analyse() names a drive only by a name it alone claims, so a twin that turned up changes the path.
    now = [d for d in disks if d.path == chosen.path and d.refusal is None]
    if (len(now) != 1 or identity(now[0]) != identity(chosen)
            or (not asked and not needs_no_choice(disks))):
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
    disks = analyse(read_facts())
    asked = not needs_no_choice(disks)
    if asked:
        chosen = choose(disks, console)
    else:
        chosen = disks[0]
        console.show("\n\nThis computer has one internal drive. RuyaOS is installed on it now.\n"
                     "Everything on this drive is erased. This cannot be undone.\n\n" + entry(chosen))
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


def read_head(name):
    """The first bytes of a device, where its superblock is; empty when they cannot be read."""
    try:
        with open("/dev/" + name, "rb") as device:
            return device.read(HEAD_SIZE)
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
    names = os.listdir("/sys/block")
    sd_cards = {n for n in names if read_text("/sys/block/%s/device/type" % n) == "SD"}
    external = {n for n in names if is_external(n)}
    tree = json.loads(lsblk)["blockdevices"]
    mine = sorted({node["kname"] for device in tree if is_internal(device, sd_cards, external)
                   for node in nodes(device) if int(node.get("size") or 0)})
    # One call for all of them; any that cannot be read fails it, and the installer stops.
    wipefs = output_of(WIPEFS + ["/dev/" + name for name in mine], True) if mine else '{"signatures": []}'
    probed, wiped = parse_blkid(blkid), parse_wipefs(wipefs)
    heads = {node["kname"]: read_head(node["kname"]) for device in tree for node in nodes(device)
             if set(signatures(node, probed, wiped)) & set(HEAD_SIGNATURES)}
    return {
        "lsblk": lsblk,
        "blkid": blkid,
        "udev": udev,
        "pvs": pvs,
        "wipefs": wipefs,
        "heads": heads,
        "cmdline": read_cmdline(),
        "sd_cards": sd_cards,
        "external": external,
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
