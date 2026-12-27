"""Host tests of image/bib/installer-disks.py and of how scripts/bib-iso-config.py puts it into the
installer's kickstart (RUY-2404). Made-up drives only: nothing here reads or writes a real one.
Standard library only; run by `dev.ps1 test`/`docs` (step Test-InstallerDisks) and CI.
"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import tomllib
import unittest

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = importlib.util.spec_from_file_location("installer_disks", os.path.join(ROOT, "image", "bib", "installer-disks.py"))
disks = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(disks)

GB = 10**9
LABEL = "Fedora-S-dvd-x86_64-44"
CMDLINE = "BOOT_IMAGE=vmlinuz inst.stage2=hd:LABEL=%s inst.ks=hd:LABEL=%s:/osbuild.ks quiet" % (LABEL, LABEL)


def part(name, fstype=None, parttype=None, **more):
    return dict({"kname": name, "type": "part", "fstype": fstype, "parttype": parttype, "mountpoints": [None]}, **more)


def disk(name, size, model="Samsung SSD 970 EVO", serial="S4EVNF0M123456", tran="nvme", children=None, **more):
    node = dict({"kname": name, "type": "disk", "size": size, "ro": False, "rm": False, "tran": tran,
                 "model": model, "serial": serial, "fstype": None, "mountpoints": [None]}, **more)
    if children:
        node["children"] = children
    return node


def stick(name="sdz", size=32 * GB):
    """The installer on a USB stick, as dd writes it: the file system on the first partition, mounted."""
    return disk(name, size, "SanDisk Ultra", "4C5300", "usb", rm=True, children=[
        part(name + "1", "iso9660", label=LABEL, mountpoints=["/run/install/repo"]),
        part(name + "2", "vfat")])


def cdrom():
    return {"kname": "sr0", "type": "rom", "size": 3 * GB, "ro": False, "rm": True, "tran": "sata",
            "fstype": "iso9660", "label": LABEL, "mountpoints": ["/run/install/repo"]}


def windows(name):
    return [part(name + "p1", "vfat", "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"),
            part(name + "p2", None, "e3c9e316-0b5c-4db8-817d-f92df00215ae"),
            part(name + "p3", "ntfs", "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7")]


def claims(tree):
    """What udev records: a by-id name for a drive with a serial number, a by-path name for every drive."""
    names = {}
    for number, node in enumerate(n for n in tree if n["type"] == "disk"):
        name = node["kname"]
        links = ["/dev/disk/by-path/pci-0000:0%d:00.0-port-1" % number]
        if node.get("serial"):
            prefix = {"nvme": "nvme-", "sata": "ata-"}.get(node.get("tran"), "scsi-")
            links.append("/dev/disk/by-id/%sModel_%s" % (prefix, node["serial"]))
        names[name] = links
        names[name + "p1"] = [link + "-part1" for link in links]
    return names


def udev(names):
    """`udevadm info --export-db` of block devices and the names each of them claims."""
    return "\n".join("P: /devices/x/%s\nE: SUBSYSTEM=block\nE: DEVNAME=/dev/%s\nE: DEVLINKS=%s\n" %
                     (name, name, " ".join(links)) for name, links in names.items())


def btrfs_block(fsid, count):
    block = bytearray(disks.BTRFS_SUPER_SIZE)
    block[0x20:0x30] = fsid.ljust(16, b"-")
    block[0x40:0x48] = disks.BTRFS_MAGIC
    block[0x88:0x90] = count.to_bytes(8, "little")
    return bytes(block)


def pvs(*rows):
    """`pvs --reportformat json`: (device, volume group or "", physical volumes in it, missing)."""
    return json.dumps({"report": [{"pv": [
        {"pv_name": "/dev/" + name, "vg_uuid": group, "pv_mda_count": "1", "pv_count": str(count) if group else "",
         "vg_missing_pv_count": str(missing) if group else ""} for name, group, count, missing in rows]}]})


def facts(*tree, **more):
    base = {"lsblk": json.dumps({"blockdevices": list(tree)}), "blkid": "", "cmdline": CMDLINE,
            "udev": udev(claims(tree)), "pvs": "", "btrfs": {}, "sd_cards": set(), "external": set()}
    base.update(more)
    return base


class Console:
    """Answers the questions from a list; when it runs out, the keyboard is gone."""

    def __init__(self, *answers):
        self.answers, self.shown, self.marks, self.asked = list(answers), [], [], 0

    def show(self, text):
        self.shown.append(text)

    def mark(self, text):
        self.marks.append(text)

    def ask(self, prompt, mark):
        self.shown.append(prompt)
        self.marks.append(mark)
        self.asked += 1
        if not self.answers:
            raise disks.Stop("no-keyboard", "The installer cannot read the keyboard.")
        return self.answers.pop(0)

    def text(self):
        return "\n".join(self.shown)


TWO = (disk("nvme0n1", 500 * GB, serial="SERIALAAA111"),
       disk("nvme1n1", 1000 * GB, "WD Blue SN570", "SERIALBBB222", children=windows("nvme1n1")))


class Run(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.output = os.path.join(self.folder.name, "ruya-disk.ks")

    def tearDown(self):
        self.folder.cleanup()

    def install(self, console, *reads):
        """reads: what gather() returns, call by call; the last one repeats."""
        queue = list(reads)
        disks.run(queue[0]["cmdline"], lambda: queue.pop(0) if len(queue) > 1 else queue[0], console, self.output)
        with open(self.output, encoding="ascii") as file:
            return file.read()

    def refused(self, code, console, *reads):
        """Nothing is installed: the file the kickstart includes does not exist."""
        with open(self.output, "w", encoding="ascii") as file:
            file.write("left over from before\n")
        with self.assertRaises(disks.Stop) as stopped:
            self.install(console, *reads)
        self.assertEqual(stopped.exception.code, code)
        self.assertFalse(os.path.exists(self.output), "a refusal left the drive commands behind")
        return str(stopped.exception)

    def assert_only(self, text, path):
        """Only the chosen drive: Anaconda sees no other, and every command that writes names it."""
        self.assertEqual(text.splitlines(), [
            "ignoredisk --only-use=" + path,
            "clearpart --all --initlabel --disklabel=gpt --drives=" + path,
            "bootloader --boot-drive=" + path,
            "reqpart --add-boot",
            "part /boot --fstype=xfs --size=2048 --ondisk=" + path,
            "part / --fstype=xfs --grow --ondisk=" + path])

    # One drive: as automatic as before.

    def test_one_drive_is_taken_without_a_question(self):
        console = Console()
        text = self.install(console, facts(disk("nvme0n1", 500 * GB, children=windows("nvme0n1")), stick()))
        self.assert_only(text, "disk/by-id/nvme-Model_S4EVNF0M123456")
        self.assertEqual(console.asked, 0)
        self.assertIn("auto 123456", console.marks)

    def test_the_vm_of_the_iso_check_virtio_without_serial_and_a_cd(self):
        text = self.install(Console(), facts(disk("vda", 137 * GB, "", None, None), cdrom()))
        self.assert_only(text, "disk/by-path/pci-0000:00:00.0-port-1")

    def test_an_installer_in_a_cd_drive_zram_loop_and_usb_disks_do_not_count_as_drives(self):
        others = [dict(disk("zram0", 8 * GB, None, None, None)), disk("loop0", 90 * GB, None, None, None),
                  disk("sdb", 4000 * GB, "Backup", "USB1", "usb"), disk("sdc", 0, "Reader", None, "sata"),
                  disk("sdd", 500 * GB, "Card", "X", "sata", rm=True), disk("sde", 500 * GB, "Locked", "Y", "sata", ro=True),
                  disk("mmcblk0boot0", 500 * GB, None, None, "mmc"), disk("fd0", 500 * GB, None, None, None)]
        text = self.install(Console(), facts(disk("nvme0n1", 500 * GB), cdrom(), *others))
        self.assert_only(text, "disk/by-id/nvme-Model_S4EVNF0M123456")

    def test_sd_cards_and_thunderbolt_drives_are_not_internal(self):
        one = facts(disk("sda", 500 * GB, serial="INT", tran="sata"), disk("mmcblk0", 256 * GB, None, "SD1", "mmc"),
                    disk("nvme0n1", 2000 * GB, serial="TB"), stick(), sd_cards={"mmcblk0"}, external={"nvme0n1"})
        self.assert_only(self.install(Console(), one), "disk/by-id/ata-Model_INT")

    # The stick is never offered.

    def test_the_stick_is_never_offered_even_when_it_is_the_largest(self):
        console = Console("2", "YES")
        text = self.install(console, facts(stick("sda", 2000 * GB), disk("sdb", 500 * GB, serial="AAA", tran="sata"),
                                           disk("sdc", 500 * GB, serial="BBB", tran="sata")))
        self.assert_only(text, "disk/by-id/ata-Model_BBB")
        self.assertEqual(console.marks[0], "ask 1=AAA 2=BBB")
        self.assertNotIn("SanDisk", console.text())

    def test_the_stick_alone_is_no_target(self):
        self.refused("no-disk", Console("1", "YES"), facts(stick("sda", 2000 * GB)))

    def test_an_installer_on_an_internal_drive_is_not_erased_and_the_other_is_asked_for(self):
        iso_disk = disk("sda", 500 * GB, serial="ISO", tran="sata",
                        children=[part("sda1", "ext4", mountpoints=["/run/install/isodir"])])
        console = Console("1", "YES")
        text = self.install(console, facts(iso_disk, disk("sdb", 500 * GB, serial="OTHER", tran="sata")))
        self.assert_only(text, "disk/by-id/ata-Model_OTHER")
        self.assertEqual(console.marks[0], "ask 1=OTHER")
        self.assertIn("the installer runs from it", console.text())

    def test_an_unknown_installer_medium_stops(self):
        self.refused("no-medium", Console(), facts(disk("nvme0n1", 500 * GB)))
        self.refused("no-medium", Console(), facts(disk("nvme0n1", 500 * GB), cdrom(), cmdline="", lsblk=json.dumps(
            {"blockdevices": [disk("nvme0n1", 500 * GB)]})))

    def test_the_medium_is_found_by_its_label_when_nothing_is_mounted_from_it(self):
        copy = disk("sda", 500 * GB, serial="LBL", tran="sata", children=[part("sda1", "iso9660", label=LABEL)])
        console = Console("1", "YES")
        self.install(console, facts(copy, disk("sdb", 500 * GB, serial="OTHER", tran="sata")))
        self.assertEqual(console.marks[0], "ask 1=OTHER")

    # More than one drive: nothing without a choice.

    def test_two_drives_the_list_and_only_the_chosen_one(self):
        console = Console("1", "YES")
        text = self.install(console, facts(*TWO, stick()))
        self.assert_only(text, "disk/by-id/nvme-Model_SERIALAAA111")
        self.assertIn("500 GB  Samsung SSD 970 EVO", console.text())
        self.assertIn("serial ends in AAA111. On it: nothing found", console.text())
        self.assertIn("1.0 TB  WD Blue SN570", console.text())
        self.assertIn("serial ends in BBB222. On it: Windows or Windows files", console.text())
        self.assertIn("Everything on it is erased.", console.text())

    def test_no_choice_writes_nothing(self):
        two = facts(*TWO, stick())
        for answers in ([], ["", "", "3", "0", "x", "1 "], ["1"], ["1", "yes"], ["1", "Yes", "2", "y"], ["2", ""],
                        ["YES"], ["1", ""], ["1", "YES "[:2]]):
            with self.subTest(answers=answers):
                self.refused("no-keyboard", Console(*answers), two)

    def test_going_back_lists_the_drives_again(self):
        console = Console("1", "", "2", "YES")
        self.assert_only(self.install(console, facts(*TWO, stick())), "disk/by-id/nvme-Model_SERIALBBB222")

    def test_two_drives_of_one_model_are_told_apart_by_serial(self):
        console = Console("2", "YES")
        text = self.install(console, facts(disk("sda", 500 * GB, serial="TWIN000001", tran="sata"),
                                           disk("sdb", 500 * GB, serial="TWIN000002", tran="sata"), stick()))
        self.assert_only(text, "disk/by-id/ata-Model_TWIN000002")

    def test_drives_without_serial_are_named_by_their_port(self):
        console = Console("2", "YES")
        text = self.install(console, facts(disk("sda", 500 * GB, serial=None, tran="sata"),
                                           disk("sdb", 500 * GB, serial=None, tran="sata"), stick()))
        self.assert_only(text, "disk/by-path/pci-0000:01:00.0-port-1")
        self.assertIn("no serial number, sdb", console.text())

    def test_a_drive_with_no_stable_name_is_not_offered(self):
        only = facts(disk("sda", 500 * GB, tran="sata"), stick(), udev="")
        self.assertIn("no stable name", self.refused("no-disk", Console("1", "YES"), only))

    def test_one_drive_that_is_too_small_or_two_of_which_one_is(self):
        small = disk("mmcblk0", 32 * GB, None, "EMMC", "mmc")
        self.assertIn("40 GB", self.refused("no-disk", Console(), facts(small, stick())))
        # A second internal drive, even one that cannot be chosen, means a question.
        console = Console("1", "YES")
        text = self.install(console, facts(disk("nvme0n1", 500 * GB), small, stick()))
        self.assert_only(text, "disk/by-id/nvme-Model_S4EVNF0M123456")
        self.assertEqual(console.asked, 2)
        self.assertIn("too small", console.text())

    # One rule for anything over more than one drive: refused, never offered and never automatic.

    def refusals(self, read):
        return {d.name: d.refusal for d in disks.analyse(read)}

    def assert_set_refused(self, words, member, **more):
        """One internal drive like `member`: stop. Beside a free drive: only that one is offered."""
        screen = self.refused("no-disk", Console("1", "YES"), facts(member, stick(), **more))
        self.assertIn(words, " ".join(screen.split()))
        console = Console("1", "YES")
        free = disk("nvme0n1", 500 * GB, serial="FREE01")
        self.assert_only(self.install(console, facts(member, free, stick(), **more)), "disk/by-id/nvme-Model_FREE01")
        self.assertEqual(console.marks[0], "ask 1=FREE01")

    def test_assembled_raid_and_multipath_members_are_not_offered(self):
        for kind in ("raid1", "raid0", "raid456", "linear", "md", "mpath", "dmraid"):
            with self.subTest(kind=kind):
                array = {"kname": "md0", "type": kind, "fstype": "ext4", "mountpoints": [None]}
                member = disk("sda", 500 * GB, serial="SDA", tran="sata", children=[part("sda1", children=[array])])
                self.assert_set_refused("multipath" if kind == "mpath" else "RAID set", member)

    def test_raid_multipath_zfs_and_other_sets_are_refused_by_their_signature(self):
        for fstype, words in (("linux_raid_member", "RAID set"), ("isw_raid_member", "RAID set"),
                              ("ddf_raid_member", "RAID set"), ("mpath_member", "multipath"), ("zfs_member", "ZFS"),
                              ("bcache", "bcache"), ("bcachefs", "bcachefs"), ("VMFS_volume_member", "VMware"),
                              ("jbd", "journal"), ("xfs_external_log", "journal")):
            with self.subTest(fstype=fstype):
                whole = disk("sda", 500 * GB, serial="SDA", tran="sata", fstype=fstype)
                self.assert_set_refused(words, whole)
                self.assert_set_refused(words, disk("sda", 500 * GB, serial="SDA", tran="sata",
                                                    children=[part("sda1", fstype)]))
                # Seen by blkid only.
                bare = disk("sda", 500 * GB, serial="SDA", tran="sata", children=[part("sda1")])
                self.assert_set_refused(words, bare, blkid="DEVNAME=/dev/sda1\nTYPE=%s\n" % fstype)

    def test_windows_dynamic_disks_storage_spaces_and_zfs_are_refused_by_partition_type(self):
        for parttype, words in (("5808C8AA-7E8F-42E0-85D2-E1E90434CFB3", "dynamic disk"),
                                ("af9b60a0-1431-4f62-bc68-3311714a69ad", "dynamic disk"), ("0x42", "dynamic disk"),
                                ("e75caf8f-f680-4cee-afa3-b001e56efc2d", "Storage Spaces"),
                                ("558d43c5-a1ac-43c0-aac8-d1472b2923d1", "Storage Spaces"), ("0xe7", "Storage Spaces"),
                                ("6a898cc3-1dd2-11b2-99a6-080020736631", "ZFS")):
            with self.subTest(parttype=parttype):
                self.assert_set_refused(words, disk("sda", 500 * GB, serial="SDA", tran="sata",
                                                    children=[part("sda1", None, parttype)]))

    def test_the_other_drive_of_a_raid_or_zfs_set_is_named(self):
        for fstype in ("linux_raid_member", "zfs_member"):
            a, b = (disk(n, 500 * GB, "Red " + n, "SER" + n, "sata", children=[part(n + "1", fstype, uuid="SET")])
                    for n in ("sda", "sdb"))
            found = self.refusals(facts(a, b, disk("sdc", 500 * GB, "Bystander", "C", "sata"), stick()))
            self.assertNotIn("Bystander", found["sda"])
            self.assertIn("also on the 500 GB Red sdb (serial ends in SERsdb)", found["sda"])
            self.assertIn("also on the 500 GB Red sda", found["sdb"])

    @staticmethod
    def lvm(name, tran="sata", size=500 * GB, model="Disk"):
        return disk(name, size, model, "SER" + name, tran, children=[part(name + "1", "LVM2_member")])

    def test_a_volume_group_over_two_drives_is_refused_and_names_the_other(self):
        rows = pvs(("sda1", "vg1", 2, 0), ("sdb1", "vg1", 2, 0))
        found = self.refusals(facts(self.lvm("sda"), self.lvm("sdb"), stick(), pvs=rows))
        self.assertIn("LVM volume group that is also on the 500 GB Disk (serial ends in SERsdb)", found["sda"])
        self.assertIn("SERsda", found["sdb"])
        self.refused("no-disk", Console("1", "YES"), facts(self.lvm("sda"), self.lvm("sdb"), stick(), pvs=rows))

    def test_a_volume_group_shared_with_a_usb_drive_stops_the_one_internal_drive(self):
        read = facts(self.lvm("sda"), self.lvm("sdb", "usb", 4000 * GB, "Backup"), stick(),
                     pvs=pvs(("sda1", "vg1", 2, 0), ("sdb1", "vg1", 2, 0)))
        self.assertIn("also on the 4.0 TB Backup", " ".join(self.refused("no-disk", Console("1", "YES"), read).split()))

    def test_a_volume_group_with_a_missing_member_or_an_unreadable_one_is_refused(self):
        for rows, words in ((pvs(("sda1", "vg1", 2, 1), ("[unknown]", "vg1", 2, 1)), "has a part on a drive that is not here"),
                            (pvs(("sda1", "vg1", 2, 0)), "has a part on a drive that is not here"),
                            ("", "could not be read"), ("pvs: failed", "could not be read"), (pvs(), "could not be read")):
            with self.subTest(rows=rows):
                self.assert_set_refused(words, self.lvm("sda"), pvs=rows)

    def test_a_volume_group_wholly_on_one_drive_is_allowed(self):
        two = disk("sda", 500 * GB, serial="SDA", tran="sata",
                   children=[part("sda1", "LVM2_member"), part("sda2", "LVM2_member")])
        read = facts(two, stick(), pvs=pvs(("sda1", "vg1", 2, 0), ("sda2", "vg1", 2, 0)))
        self.assert_only(self.install(Console(), read), "disk/by-id/ata-Model_SDA")
        # A physical volume of no group spans nothing.
        read = facts(self.lvm("sda"), stick(), pvs=pvs(("sda1", "", 0, 0)))
        self.assert_only(self.install(Console(), read), "disk/by-id/ata-Model_SERsda")

    @staticmethod
    def btrfs(name, tran="sata", uuid="U1", partitions=1):
        return disk(name, 500 * GB, "Disk", "SER" + name, tran,
                    children=[part(name + str(n + 1), "btrfs", uuid=uuid) for n in range(partitions)])

    def test_btrfs_over_two_drives_or_with_a_missing_member_is_refused(self):
        both = {"sda1": btrfs_block(b"f", 2), "sdb1": btrfs_block(b"f", 2)}
        for tran in ("sata", "usb"):
            found = self.refusals(facts(self.btrfs("sda"), self.btrfs("sdb", tran), stick(), btrfs=both))
            self.assertIn("btrfs volume that is also on the 500 GB Disk (serial ends in SERsdb)", found["sda"])
        self.assert_set_refused("has a part on a drive that is not here", self.btrfs("sda"), btrfs={"sda1": btrfs_block(b"f", 2)})
        for block in (b"", bytes(disks.BTRFS_SUPER_SIZE)):
            self.assert_set_refused("could not be read", self.btrfs("sda"), btrfs={"sda1": block})

    def test_btrfs_wholly_on_one_drive_is_allowed(self):
        for partitions, count in ((1, 1), (2, 2)):
            read = facts(self.btrfs("sda", partitions=partitions), stick(),
                         btrfs={"sda%d" % (n + 1): btrfs_block(b"f", count) for n in range(partitions)})
            self.assert_only(self.install(Console(), read), "disk/by-id/ata-Model_SERsda")
        # Two copies of a one-device file system are not one volume.
        found = self.refusals(facts(self.btrfs("sda"), self.btrfs("sdb"), stick(),
                                    btrfs={"sda1": btrfs_block(b"f", 1), "sdb1": btrfs_block(b"f", 1)}))
        self.assertEqual(found, {"sda": None, "sdb": None})

    def test_two_encrypted_drives_may_be_one_volume(self):
        a, b = (disk(n, 500 * GB, "Disk", "SER" + n, "sata", children=[part(n + "1", "crypto_LUKS")])
                for n in ("sda", "sdb"))
        self.assertIn("encrypted and may be one volume with the 500 GB Disk", self.refusals(facts(a, b, stick()))["sda"])
        # One encrypted drive beside a volume group that misses a part.
        found = self.refusals(facts(a, self.lvm("sdb"), stick(), pvs=pvs(("sdb1", "vg1", 2, 1))))
        self.assertIn("encrypted", found["sda"])
        self.assert_only(self.install(Console(), facts(a, stick())), "disk/by-id/ata-Model_SERsda")

    def test_any_other_volume_over_two_drives_is_refused(self):
        volume = {"kname": "dm-0", "type": "crypt", "fstype": "xfs", "mountpoints": [None]}
        a, b = (disk(n, 500 * GB, serial=n.upper(), tran="sata", children=[part(n + "1", children=[volume])])
                for n in ("sda", "sdb"))
        self.assertTrue(all("a volume that is also on" in why for why in self.refusals(facts(a, b, stick())).values()))

    # The name the kickstart uses is one that the drive alone claims.

    def twins(self, shared, *more, **rest):
        """Two drives that both claim the by-id names `shared`; the second one chosen."""
        a = disk("sda", 500 * GB, serial="TWIN01", tran="sata")
        b = disk("sdb", 500 * GB, serial="TWIN01", tran="sata")
        names = claims((a, b) + more)
        for name in ("sda", "sdb"):
            names[name] = [link for link in names[name] if "/by-path/" in link] + shared
        return facts(a, b, *more, stick(), udev=udev(names), **rest)

    def test_a_wwn_or_serial_number_that_two_drives_claim_is_not_used(self):
        for shared in (["/dev/disk/by-id/wwn-0x5000000000000000"], ["/dev/disk/by-id/ata-Model_TWIN01"]):
            with self.subTest(shared=shared):
                console = Console("2", "YES")
                self.assert_only(self.install(console, self.twins(shared)), "disk/by-path/pci-0000:01:00.0-port-1")
                self.assertIn("serial ends in TWIN01 (sdb)", console.text())

    def test_a_shared_wwn_leaves_the_next_name_that_is_its_alone(self):
        a, b = disk("sda", 500 * GB, serial="AAA", tran="sata"), disk("sdb", 500 * GB, serial="BBB", tran="sata")
        names = claims((a, b))
        for name in ("sda", "sdb"):
            names[name].append("/dev/disk/by-id/wwn-0x5000000000000000")
        console = Console("2", "YES")
        self.assert_only(self.install(console, facts(a, b, stick(), udev=udev(names))), "disk/by-id/ata-Model_BBB")

    def test_a_twin_on_usb_or_the_installers_stick_counts(self):
        one = disk("sda", 500 * GB, serial="AAA", tran="sata")
        for twin in (disk("sdb", 500 * GB, serial="AAA", tran="usb"), stick("sdb")):
            with self.subTest(twin=twin["model"]):
                tree = (one, twin) if twin["model"] != "SanDisk Ultra" else (one, twin)
                names = claims(tree)
                names["sdb"].append("/dev/disk/by-id/ata-Model_AAA")
                extra = () if twin["model"] == "SanDisk Ultra" else (stick(),)
                read = facts(*tree, *extra, udev=udev(names))
                self.assert_only(self.install(Console(), read), "disk/by-path/pci-0000:00:00.0-port-1")

    def test_drives_with_no_name_of_their_own_are_refused(self):
        a, b = disk("sda", 500 * GB, tran="sata"), disk("sdb", 500 * GB, tran="sata")
        shared = ["/dev/disk/by-id/wwn-0x5000000000000000", "/dev/disk/by-path/one-path"]
        read = facts(a, b, stick(), udev=udev({"sda": shared, "sdb": shared}))
        self.assertIn("no stable name", self.refused("no-disk", Console("1", "YES"), read))

    def test_a_twin_that_turns_up_before_the_write_stops(self):
        a = disk("sda", 500 * GB, serial="AAA", tran="sata")
        names = claims((a,))
        names["sdb"] = ["/dev/disk/by-id/ata-Model_AAA"]
        other = disk("sdb", 500 * GB, serial="AAA", tran="usb")
        self.refused("changed", Console(), facts(a, stick()), facts(a, other, stick(), udev=udev(names)))

    # Rescue: nothing is asked and nothing is written to a drive; the line keeps an installation away.

    def test_rescue_mode_reads_no_drive_and_asks_nothing(self):
        for words in ("inst.rescue", "inst.rescue=1", "inst.rescue=0 inst.rescue"):
            with self.subTest(words=words):
                def read():
                    self.fail("the drives were read in rescue mode")
                console = Console()
                disks.run(CMDLINE + " " + words, read, console, self.output)
                with open(self.output, encoding="ascii") as file:
                    self.assertEqual(file.read(), "rescue --nomount\n")
                self.assertEqual((console.asked, console.marks), (0, ["rescue"]))

    def test_without_rescue_the_drives_are_looked_at(self):
        for words in ("inst.rescue=0", "inst.rescue inst.rescue=off", "rescue", "inst.rescuex"):
            with self.subTest(words=words):
                self.assertFalse(disks.rescue_asked(CMDLINE + " " + words))

    def test_what_is_on_a_drive(self):
        cases = {
            "RuyaOS games drive": [part("sda1", "xfs", disks.GAMES_PARTTYPE.upper())],
            "Linux": [part("sda1", "vfat", "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"), part("sda2", "btrfs")],
            "only an EFI partition, which may start the system on another drive":
                [part("sda1", "vfat", "c12a7328-f81f-11d2-ba4b-00a0c93ec93b")],
            "Windows or Windows files": [part("sda1", "BitLocker")],
            "part of a RAID set": [part("sda1", "linux_raid_member")],
            "other data": [part("sda1", "exfat")],
            "Windows or Windows files, Linux": [part("sda1", "ntfs"), part("sda2", "ext4")],
            "nothing found": [],
        }
        for words, partitions in cases.items():
            with self.subTest(words=words):
                found = disks.analyse(facts(disk("sda", 500 * GB, tran="sata", children=partitions), stick()))
                self.assertEqual(found[0].contents, words)
        # An unformatted or unknown partition is never "nothing".
        found = disks.analyse(facts(disk("sda", 500 * GB, tran="sata", children=[part("sda1")]), stick()))
        self.assertEqual(found[0].contents, "other data")

    def test_blkid_fills_what_lsblk_does_not_know(self):
        probed = "DEVNAME=/dev/sda1\nUUID=1\nTYPE=ntfs\n\nDEVNAME=/dev/sdb\nTYPE=ext4\n"
        found = disks.analyse(facts(disk("sda", 500 * GB, serial="A", tran="sata", children=[part("sda1")]),
                                    disk("sdb", 500 * GB, serial="B", tran="sata"), stick(), blkid=probed))
        self.assertEqual([d.contents for d in found], ["Windows or Windows files", "Linux"])

    def test_text_from_a_drive_reaches_neither_the_terminal_nor_the_kickstart(self):
        evil = disk("sda", 500 * GB, 'X\x1b[2J"; reboot\n%end\nclearpart', 'S 1\n$(x)`"\\', "sata",
                    children=[part("sda1", "ext4", label='--drives=sdb\n')])
        names = {"sda": ["/dev/disk/by-id/ata-a,b", "/dev/disk/by-id/ata-*", "/dev/disk/by-id/ata-x?",
                         "/dev/disk/by-id/ata-good_1", "/dev/disk/by-id/ata-z$x"], "sdb": ["/dev/disk/by-id/ata-B"]}
        console = Console("1", "YES")
        read = facts(evil, disk("sdb", 500 * GB, serial="B", tran="sata"), stick(), udev=udev(names))
        self.assert_only(self.install(console, read), "disk/by-id/ata-good_1")
        for line in console.text().split("\n"):
            self.assertTrue(all(" " <= c <= "~" for c in line), repr(line))
        self.assertTrue(all(c not in m for m in console.marks for c in '\n\r"$`\\'))

    def test_lines_fit_an_80_column_screen(self):
        long_name = disk("sda", 500 * GB, "M" * 200, "S" * 200, "sata", children=windows("sda") + [part("sda9", "ext4")])
        raid = {"kname": "md0", "type": "raid1", "mountpoints": [None]}
        member = disk("sdc", 500 * GB, "N" * 200, "R" * 200, "sata", children=[part("sdc1", children=[raid])])
        console = Console("9", "1", "")
        other = disk("sdd", 500 * GB, "Q" * 200, "T" * 200, "sata", children=[part("sdd1", "linux_raid_member", uuid="S")])
        member["children"][0].update(fstype="linux_raid_member", uuid="S")
        with self.assertRaises(disks.Stop):
            self.install(console, facts(long_name, disk("sdb", 500 * GB, serial="B", tran="sata"), member, other, stick()))
        self.assertTrue(all(len(line) < 80 for line in console.text().split("\n")), console.text())

    # Between the choice and the erase.

    def test_sda_and_sdb_swapping_keeps_the_chosen_drive(self):
        a, b = disk("sda", 500 * GB, serial="AAA", tran="sata"), disk("sdb", 500 * GB, serial="BBB", tran="sata")
        swapped = facts(dict(b, kname="sda"), dict(a, kname="sdb"), stick())
        self.assert_only(self.install(Console("1", "YES"), facts(a, b, stick()), swapped), "disk/by-id/ata-Model_AAA")

    def test_a_drive_that_changed_before_the_write_stops(self):
        first = facts(*TWO, stick())
        gone = facts(TWO[1], stick())
        other = facts(dict(TWO[0], size=250 * GB), TWO[1], stick())
        names = claims(TWO)
        names["nvme1n1"], names["nvme0n1"] = names["nvme0n1"], names["nvme1n1"]
        stolen = facts(*TWO, stick(), udev=udev(names))
        for second in (gone, other, stolen):
            self.refused("changed", Console("1", "YES"), first, second)

    def test_a_second_drive_that_appears_after_the_automatic_decision_stops(self):
        one = facts(TWO[0], stick())
        self.refused("changed", Console(), one, facts(*TWO, stick()))

    def test_lsblk_is_asked_for_a_tree(self):
        columns = disks.LSBLK[disks.LSBLK.index("--output") + 1].split(",")
        self.assertIn("NAME", columns)  # without it: no children, so no partition belongs to a drive
        for key in ("KNAME", "TYPE", "SIZE", "RO", "RM", "TRAN", "MODEL", "SERIAL", "FSTYPE", "LABEL", "UUID",
                    "PARTTYPE", "MOUNTPOINTS"):
            self.assertIn(key, columns)

    def test_unreadable_lsblk_stops(self):
        self.refused("unreadable", Console(), facts(stick(), lsblk="lsblk: failed"))


class Gather(unittest.TestCase):
    def test_every_read_reaches_the_facts_and_btrfs_superblocks_are_read(self):
        tree = [disk("sda", 500 * GB, tran="sata", children=[part("sda1", "btrfs"), part("sda2")])]
        answers = {"lsblk": json.dumps({"blockdevices": tree}), "blkid": "DEVNAME=/dev/sda2\nTYPE=btrfs\n",
                   "udevadm": "udev records", "pvs": "physical volumes"}
        names = ("output_of", "read_superblock", "read_cmdline", "read_text", "is_external")
        real = {name: getattr(disks, name) for name in names}
        run, listdir = disks.subprocess.run, disks.os.listdir
        disks.output_of = lambda command, check: answers[command[0]]
        disks.read_superblock = lambda name: name.encode()
        disks.read_cmdline = lambda: "quiet"
        disks.read_text = lambda path: ""
        disks.is_external = lambda name: False
        disks.subprocess.run = lambda command, **_: None
        disks.os.listdir = lambda folder: ["sda"]
        try:
            read = disks.gather()
        finally:
            disks.subprocess.run, disks.os.listdir = run, listdir
            for name, value in real.items():
                setattr(disks, name, value)
        self.assertEqual((read["udev"], read["pvs"], read["cmdline"]), ("udev records", "physical volumes", "quiet"))
        self.assertEqual(read["btrfs"], {"sda1": b"sda1", "sda2": b"sda2"})


class Halt(unittest.TestCase):
    def test_a_stop_says_that_nothing_was_erased_and_does_not_return(self):
        class Keyboardless(Console):
            def read(self, prompt, mark=None):
                self.show(prompt)
                return ""

        class Slept(Exception):
            pass

        def sleep(_):
            raise Slept()

        console, real = Keyboardless(), disks.time.sleep
        disks.time.sleep = sleep
        try:
            with self.assertRaises(Slept):
                disks.halt(console, disks.Stop("no-disk", "Why."))
        finally:
            disks.time.sleep = real
        self.assertIn("RuyaOS was not installed. Nothing was erased.", console.text())
        self.assertIn("Why.", console.text())


class Kickstart(unittest.TestCase):
    """What make-disk.sh hands bootc-image-builder."""

    def build(self, config):
        with tempfile.TemporaryDirectory() as folder:
            chosen, out = os.path.join(folder, "config.toml"), os.path.join(folder, "out.toml")
            with open(chosen, "w", encoding="utf-8") as file:
                file.write(config)
            subprocess.run([sys.executable, "-I", os.path.join(ROOT, "scripts", "bib-iso-config.py"), chosen,
                            os.path.join(ROOT, "image", "bib", "iso-kickstart.toml"), out], check=True,
                           capture_output=True)
            with open(out, "rb") as file:
                return tomllib.load(file)["customizations"]["installer"]["kickstart"]["contents"]

    def test_the_script_arrives_byte_for_byte_and_decides_before_the_include(self):
        contents = self.build('[[customizations.user]]\nname = "root"\nkey = "ssh-ed25519 AAAA test"\n')
        with open(os.path.join(ROOT, "image", "bib", "installer-disks.py"), encoding="utf-8") as file:
            script = file.read().rstrip("\n")
        lines = contents.split("\n")
        start = lines.index("%pre --interpreter=/usr/bin/python3 --erroronfail")
        end = lines.index("%end")
        self.assertEqual("\n".join(lines[start + 1:end]), script)
        compile(script, "installer-disks.py", "exec")
        self.assertIn('sshkey --username=root "ssh-ed25519 AAAA test"', lines[:start])
        self.assertEqual(lines[end + 1:end + 3], ["%include " + disks.OUTPUT, "reboot --eject"])


if __name__ == "__main__":
    unittest.main()
