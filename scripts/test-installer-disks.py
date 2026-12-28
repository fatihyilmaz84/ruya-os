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


def part(name, **more):
    return dict({"kname": name, "type": "part", "mountpoints": [None]}, **more)


def disk(name, size, model="Samsung SSD 970 EVO", serial="S4EVNF0M123456", tran="nvme", children=None, **more):
    node = dict({"kname": name, "type": "disk", "size": size, "ro": False, "rm": False, "tran": tran,
                 "model": model, "serial": serial, "mountpoints": [None]}, **more)
    if children:
        node["children"] = children
    return node


def stick(name="sdz", size=32 * GB):
    """The installer on a USB stick, as dd writes it: the file system on the first partition, mounted."""
    return disk(name, size, "SanDisk Ultra", "4C5300", "usb", rm=True, children=[
        part(name + "1", label=LABEL, mountpoints=["/run/install/repo"]),
        part(name + "2")])


def cdrom():
    return {"kname": "sr0", "type": "rom", "size": 3 * GB, "ro": False, "rm": True, "tran": "sata",
            "label": LABEL, "mountpoints": ["/run/install/repo"]}


def windows(name):
    return [part(name + "p1"), part(name + "p2"), part(name + "p3")]


def sysfs(*tree):
    """Where the kernel has each drive: its port."""
    return {node["kname"]: "/sys/devices/pci0000:00/0000:00:%02x.0/block/%s" % (number, node["kname"])
            for number, node in enumerate(tree)}


def facts(*tree, **more):
    base = {"lsblk": json.dumps({"blockdevices": list(tree)}), "cmdline": CMDLINE, "sysfs": sysfs(*tree),
            "sd_cards": set(), "external": set()}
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
            raise disks.Stop("no-keyboard", disks.NO_KEYBOARD)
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

    def screen(self, console):
        """What was on the screen, as one line."""
        return " ".join(console.text().split())

    def assert_only(self, text, name):
        """Only the chosen drive: Anaconda sees no other, and every command that writes names it."""
        self.assertEqual(text.splitlines(), [
            "ignoredisk --only-use=" + name,
            "clearpart --all --initlabel --disklabel=gpt --drives=" + name,
            "bootloader --boot-drive=" + name,
            "reqpart --add-boot",
            "part /boot --fstype=xfs --size=2048 --ondisk=" + name,
            "part / --fstype=xfs --grow --ondisk=" + name])

    # It always asks.

    def test_one_drive_is_asked_for_even_when_nothing_is_on_it(self):
        for name, one in (("blank", disk("nvme0n1", 500 * GB)),
                          ("used", disk("nvme0n1", 500 * GB, children=windows("nvme0n1")))):
            with self.subTest(name):
                self.refused("no-keyboard", Console(), facts(one, stick()))
                console = Console("YES")
                self.assert_only(self.install(console, facts(one, stick())), "nvme0n1")
                self.assertEqual(console.marks, ["confirm 1 123456", "chosen 123456"])
                self.assertIn("RuyaOS will be installed on this drive. 500 GB Samsung SSD 970 EVO Serial number ends "
                              "in 123456 Everything on it will be erased. This cannot be undone. If it works together "
                              "with another drive (RAID), the files on both are lost.", self.screen(console))
                self.assertNotIn("1)", console.text())

    def test_nothing_but_yes_installs_on_one_drive(self):
        read = facts(disk("nvme0n1", 500 * GB), stick())
        for answers in ([""], ["1"], ["yes"], ["Yes", "y", ""]):
            with self.subTest(answers=answers):
                self.refused("no-keyboard", Console(*answers), read)
        console = Console("", "yes", "YES")
        self.install(console, read)
        self.assertEqual(console.asked, 3)
        self.assertEqual(console.text().count(disks.NOT_YES), 1)

    def test_two_drives_the_list_and_only_the_chosen_one(self):
        console = Console("2", "YES")
        text = self.install(console, facts(*TWO, stick()))
        self.assert_only(text, "nvme1n1")
        self.assertIn("1) 500 GB Samsung SSD 970 EVO Serial number ends in AAA111 2) 1.0 TB WD Blue SN570",
                      self.screen(console))
        self.assertIn("RuyaOS will be installed on this drive. 1.0 TB WD Blue SN570", self.screen(console))
        self.assertIn("the files on both are lost.", self.screen(console))
        self.assertEqual(console.marks, ["ask 1=AAA111 2=BBB222", "confirm 2 BBB222", "chosen BBB222"])

    def test_no_choice_writes_nothing(self):
        two = facts(*TWO, stick())
        for answers in ([], ["", "", "3", "0", "x", "1 "], ["1"], ["1", "yes"], ["1", "Yes", "2", "y"], ["2", ""],
                        ["YES"], ["1", ""]):
            with self.subTest(answers=answers):
                self.refused("no-keyboard", Console(*answers), two)

    def test_going_back_lists_the_drives_again(self):
        console = Console("1", "", "2", "YES")
        self.assert_only(self.install(console, facts(*TWO, stick())), "nvme1n1")
        self.assertEqual(console.text().count("1)  500 GB"), 2)

    # Which drives are listed.

    def test_the_vm_of_the_iso_check_virtio_without_serial_and_a_cd(self):
        console = Console("YES")
        text = self.install(console, facts(disk("vda", 137 * GB, "", None, None), cdrom()))
        self.assert_only(text, "vda")
        self.assertIn("No serial number. The installer calls it vda.", console.text())

    def test_zram_loop_usb_and_other_non_drives_are_not_listed(self):
        others = [disk("zram0", 80 * GB, None, None, None), disk("loop0", 90 * GB, None, None, None),
                  disk("sdb", 4000 * GB, "Backup", "USB1", "usb"), disk("sdc", 0, "Reader", None, "sata"),
                  disk("sdd", 500 * GB, "Card", "X", "sata", rm=True),
                  disk("sde", 500 * GB, "Locked", "Y", "sata", ro=True),
                  disk("mmcblk0boot0", 500 * GB, None, None, "mmc"), disk("fd0", 500 * GB, None, None, None)]
        read = facts(disk("nvme0n1", 500 * GB), cdrom(), *others)
        self.assertEqual([d.name for d in disks.analyse(read)], ["nvme0n1"])

    def test_sd_cards_and_thunderbolt_drives_are_not_internal(self):
        read = facts(disk("sda", 500 * GB, serial="INT", tran="sata"), disk("mmcblk0", 256 * GB, None, "SD1", "mmc"),
                     disk("nvme0n1", 2000 * GB, serial="TB"), stick(), sd_cards={"mmcblk0"}, external={"nvme0n1"})
        self.assertEqual([d.name for d in disks.analyse(read)], ["sda"])

    def test_the_stick_is_never_listed_even_when_it_is_the_largest(self):
        console = Console("2", "YES")
        text = self.install(console, facts(stick("sda", 2000 * GB), disk("sdb", 500 * GB, serial="AAA", tran="sata"),
                                           disk("sdc", 500 * GB, serial="BBB", tran="sata")))
        self.assert_only(text, "sdc")
        self.assertEqual(console.marks[0], "ask 1=AAA 2=BBB")
        self.assertNotIn("SanDisk", console.text())

    def test_an_installer_on_an_internal_drive_is_not_listed(self):
        for name, medium in (
                ("mounted", disk("sda", 500 * GB, serial="ISO", tran="sata",
                                 children=[part("sda1", mountpoints=["/run/install/isodir"])])),
                ("labelled", disk("sda", 500 * GB, serial="ISO", tran="sata",
                                  children=[part("sda1", label=LABEL)]))):
            with self.subTest(name):
                console = Console("YES")
                text = self.install(console, facts(medium, disk("sdb", 500 * GB, serial="OTHER", tran="sata")))
                self.assert_only(text, "sdb")
                self.assertEqual(console.marks[0], "confirm 1 OTHER")
                self.assertNotIn("ISO", console.text())

    def test_no_internal_drive(self):
        self.assertIn("No internal drive was found for RuyaOS.",
                      self.refused("no-disk", Console("YES"), facts(stick("sda", 2000 * GB))))

    def test_an_unknown_installer_medium_stops(self):
        self.refused("no-medium", Console(), facts(disk("nvme0n1", 500 * GB)))

    def test_a_drive_that_is_too_small(self):
        small = disk("mmcblk0", 32 * GB, None, "EMMC", "mmc")
        text = " ".join(self.refused("no-disk", Console("YES"), facts(small, stick())).split())
        self.assertIn("RuyaOS cannot use any drive in this computer. USB drives are not used.", text)
        self.assertIn("Why: too small, RuyaOS needs 40 GB. What you can do: Put in a drive of at least 40 GB.", text)
        # Beside a drive that can take RuyaOS it is shown, and has no number.
        console = Console("1", "YES")
        self.install(console, facts(disk("nvme0n1", 500 * GB), small, stick()))
        self.assertEqual(console.marks[0], "ask 1=123456")
        self.assertIn("Cannot be chosen, stays as it is:", console.text())

    # The name the kickstart uses is the kernel's.

    def test_two_drives_with_the_same_serial_number_stay_apart(self):
        a = disk("sda", 500 * GB, serial="TWIN01", tran="sata")
        b = disk("sdb", 500 * GB, serial="TWIN01", tran="sata")
        console = Console("2", "YES")
        self.assert_only(self.install(console, facts(a, b, stick())), "sdb")
        self.assertIn("Serial number ends in TWIN01. The installer calls it sdb.", console.text())

    def test_only_letters_and_digits_reach_the_kickstart(self):
        for name in ("sd*", "sda?", "sd[ab]", "sda,sdb", "sda sdb", "sda\nclearpart", "disk/by-path/x", "nvme\u0661n1",
                     "sda1", ""):
            with self.subTest(name=name):
                self.assertEqual([d.name for d in disks.analyse(facts(disk(name, 500 * GB), stick()))], [])
                with self.assertRaises(disks.Stop) as stopped:
                    disks.kickstart(disks.Disk(name))
                self.assertEqual(stopped.exception.code, "no-name")

    def test_text_from_a_drive_reaches_neither_the_terminal_nor_the_kickstart(self):
        evil = disk("sda", 500 * GB, 'X\x1b[2J"; reboot\n%end\nclearpart', 'S 1\n$(x)`"\\', "sata")
        console = Console("1", "YES")
        read = facts(evil, disk("sdb", 500 * GB, serial="B", tran="sata"), stick())
        self.assert_only(self.install(console, read), "sda")
        for line in console.text().split("\n"):
            self.assertTrue(all(" " <= c <= "~" for c in line), repr(line))
        self.assertTrue(all(c not in m for m in console.marks for c in '\n\r"$`\\'))

    # Every screen.

    def stop(self, code):
        """The Stop of that code, as the script raises it."""
        console = Console()
        one = facts(disk("sda", 500 * GB), stick())
        read = {"changed": lambda: self.install(Console("YES"), one, facts(disk("sda", 250 * GB), stick())),
                "unreadable": lambda: self.install(console, facts(stick(), lsblk="x")),
                "no-medium": lambda: self.install(console, facts(disk("sda", 500 * GB))),
                "no-keyboard": lambda: self.install(console, one)}[code]
        with self.assertRaises(disks.Stop) as stopped:
            read()
        self.assertEqual(stopped.exception.code, code)
        return stopped.exception

    def halted(self, stop):
        """The screen halt() leaves, with what it asks."""
        class Slept(Exception):
            pass

        class Screen(Console):
            def read(self, prompt, mark=None):
                self.show(prompt)
                return ""

        def sleep(_):
            raise Slept()

        console, real = Screen(), disks.time.sleep
        disks.time.sleep = sleep
        try:
            with self.assertRaises(Slept):
                disks.halt(console, stop)
        finally:
            disks.time.sleep = real
        return console.text()

    def test_what_a_stop_says(self):
        for code, words in (("changed", "Do not plug in or unplug drives. Restart to try again."),
                            ("unreadable", "Restart to try again."), ("no-medium", "Restart to try again."),
                            ("no-keyboard", "Connect one, then turn the computer off and on.")):
            with self.subTest(code=code):
                screen = " ".join(self.halted(self.stop(code)).split())
                self.assertIn("RuyaOS was not installed. Nothing was erased.", screen)
                self.assertIn(words, screen)
                self.assertEqual("Press Enter to restart, or turn the computer off. Remove the USB stick if you do "
                                 "not want the installer to start again." in screen, code != "no-keyboard")

    def test_lines_fit_an_80_column_screen(self):
        def big(name, size=500 * GB, serial="S" * 200):
            return disk(name, size, "M" * 200, serial, "sata")

        screens = []
        for answers, read in ((("", "yes", "YES"), facts(big("sda"), stick())),
                              (("9", "1", "no", "1", "YES"), facts(big("sda"), big("sdb"), big("sdc", GB), stick())),
                              ((), facts(stick())), ((), facts(big("sda", GB), stick()))):
            console = Console(*answers)
            try:
                self.install(console, read)
            except disks.Stop as stop:
                screens.append(self.halted(stop))
            screens.append(console.text())
        screens += [self.halted(self.stop(code)) for code in ("changed", "unreadable", "no-medium", "no-keyboard")]
        for screen in screens:
            for line in screen.split("\n"):
                self.assertLess(len(line), 80, line)

    # Between the choice and the write.

    def test_a_drive_that_changed_before_the_write_stops(self):
        a, b = disk("sda", 500 * GB, serial="AAA", tran="sata"), disk("sdb", 500 * GB, serial="BBB", tran="sata")
        first = facts(a, b, stick())
        for name, second in (
                ("gone", facts(b, stick())),
                ("swapped", facts(dict(b, kname="sda"), dict(a, kname="sdb"), stick())),
                ("size", facts(dict(a, size=250 * GB), b, stick())),
                ("model", facts(dict(a, model="Other"), b, stick())),
                ("serial", facts(dict(a, serial="CCC"), b, stick())),
                # The same make of drive with no difference to see, on another port under the old name.
                ("port", facts(a, b, stick(), sysfs=dict(first["sysfs"], sda="/sys/devices/pci0000:00/other")))):
            with self.subTest(name):
                self.refused("changed", Console("1", "YES"), first, second)

    # Rescue: nothing is asked and nothing is written to a drive; the line keeps an installation away.

    def test_rescue_mode_reads_no_drive_and_asks_nothing(self):
        for words in ("inst.rescue", "inst.rescue=1", "inst.rescue=0 inst.rescue", "rescue", '"inst.rescue"',
                      "inst.rescue=0 rescue", 'x="a b" inst.rescue', 'rescue x="unclosed'):
            with self.subTest(words=words):
                def read():
                    self.fail("the drives were read in rescue mode")
                console = Console()
                disks.run(CMDLINE + " " + words, read, console, self.output)
                with open(self.output, encoding="ascii") as file:
                    self.assertEqual(file.read(), "rescue --nomount\n")
                self.assertEqual((console.asked, console.marks), (0, ["rescue"]))

    def test_without_rescue_the_drives_are_looked_at(self):
        for words in ("inst.rescue=0", "inst.rescue inst.rescue=off", "rescue=0", "inst.rescuex", 'x="a inst.rescue"'):
            with self.subTest(words=words):
                self.assertFalse(disks.rescue_asked(CMDLINE + " " + words))

    def test_lsblk_is_asked_for_a_tree(self):
        columns = disks.LSBLK[disks.LSBLK.index("--output") + 1].split(",")
        # NAME: without it no children. Nothing about what is on a drive beyond the medium's label.
        self.assertEqual(columns, ["NAME", "KNAME", "TYPE", "SIZE", "RO", "RM", "TRAN", "MODEL", "SERIAL", "LABEL",
                                   "MOUNTPOINTS"])


class Gather(unittest.TestCase):
    def test_only_the_list_and_sysfs_are_read(self):
        asked = []
        names = ("output_of", "read_cmdline", "read_text", "is_external")
        real = {name: getattr(disks, name) for name in names}
        run, listdir = disks.subprocess.run, disks.os.listdir
        disks.output_of = lambda command: (asked.append(command), command[0])[1]
        disks.read_cmdline = lambda: "quiet"
        disks.read_text = lambda path: "SD" if "mmcblk0" in path else ""
        disks.is_external = lambda name: name == "nvme0n1"
        disks.subprocess.run = lambda command, **_: None
        disks.os.listdir = lambda folder: ["sda", "mmcblk0", "nvme0n1"]
        try:
            read = disks.gather()
        finally:
            disks.subprocess.run, disks.os.listdir = run, listdir
            for name, value in real.items():
                setattr(disks, name, value)
        self.assertEqual(asked, [disks.LSBLK])
        self.assertEqual(read, {"lsblk": "lsblk", "cmdline": "quiet", "sd_cards": {"mmcblk0"}, "external": {"nvme0n1"},
                                "sysfs": {n: os.path.realpath("/sys/block/" + n)
                                          for n in ("sda", "mmcblk0", "nvme0n1")}})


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
