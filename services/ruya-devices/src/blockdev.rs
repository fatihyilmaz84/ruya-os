//! Which disks the running system stands on, and what the kernel says about a disk, from
//! `/proc/self/mountinfo`, `/proc/swaps` and sysfs (RUY-56). udisks cannot tell: its `HintSystem` is
//! false for everything on USB, so for a console that starts from a USB disk this is the only thing
//! that keeps the OS from being offered as a stick.
//!
//! Every mount outside the folder udisks mounts the player's drives in counts, and every swap. A
//! disk is named as sysfs names it (`sda`); a partition leads to its disk, and a device made of others
//! (LUKS, LVM, RAID) to all of them. What cannot be followed makes the whole answer unknown.

use std::collections::BTreeSet;
use std::io;
use std::path::Path;

use ruya_fs::mountinfo::{self, parse_mountinfo, Mount};

/// Where udisks mounts the drives of the user this service runs as.
const MEDIA: &str = "/run/media/ruya-shell";
/// Where the system lives: both have to lead to a disk, or nothing is known.
const SYSTEM: [&str; 2] = ["/sysroot", "/var"];
const BLOCK: &str = "/sys/class/block";

/// The files the answers come from. [`Live`] is the kernel's; the tests have a table.
pub trait Kernel {
    fn read(&self, path: &str) -> io::Result<Vec<u8>>;
    /// The names in a folder.
    fn names(&self, path: &str) -> io::Result<Vec<String>>;
    /// The path with every link followed.
    fn resolve(&self, path: &str) -> io::Result<String>;
}

pub struct Live;

impl Kernel for Live {
    fn read(&self, path: &str) -> io::Result<Vec<u8>> {
        if path == mountinfo::SELF {
            return mountinfo::read_self();
        }
        std::fs::read(path)
    }

    fn names(&self, path: &str) -> io::Result<Vec<String>> {
        std::fs::read_dir(path)?
            .map(|entry| text(entry?.file_name().into_string().ok()))
            .collect()
    }

    fn resolve(&self, path: &str) -> io::Result<String> {
        text(std::fs::canonicalize(path)?.to_str().map(str::to_owned))
    }
}

fn text(name: Option<String>) -> io::Result<String> {
    name.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "a name that is not UTF-8"))
}

/// Whether the running system is on a disk.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SystemUse {
    No,
    Yes,
    /// It could not be found out.
    Unknown,
}

/// The disks of the running system, or why they are not known.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SystemDisks(Result<BTreeSet<String>, String>);

type Found<T> = Result<T, String>;

fn said<T>(path: &str, result: io::Result<T>) -> Found<T> {
    result.map_err(|err| format!("{path}: {err}"))
}

/// The folder's names, none when it is not there.
fn names_if_any(kernel: &dyn Kernel, path: &str) -> Found<Vec<String>> {
    match kernel.names(path) {
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(Vec::new()),
        names => said(path, names),
    }
}

fn last(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

/// The sysfs folder of the device a mount or a swap names (`/dev/sda3`, `/dev/mapper/root`).
fn folder_of_node(kernel: &dyn Kernel, node: &str) -> Found<String> {
    let name = node
        .strip_prefix("/dev/")
        .ok_or_else(|| format!("{node} is no device"))?;
    if let Some(mapped) = name.strip_prefix("mapper/") {
        for dm in said(BLOCK, kernel.names(BLOCK))? {
            let own = kernel.read(&format!("{BLOCK}/{dm}/dm/name"));
            if own.is_ok_and(|own| own.trim_ascii() == mapped.as_bytes()) {
                return folder_of_node(kernel, &format!("/dev/{dm}"));
            }
        }
        return Err(format!("no device is called {node}"));
    }
    if name.split('/').any(|part| part.is_empty() || part == "..") {
        return Err(format!("{node} is no device"));
    }
    // sysfs has a `!` where a device's name has a `/`.
    let path = format!("{BLOCK}/{}", name.replace('/', "!"));
    said(&path, kernel.resolve(&path))
}

/// The sysfs folder of `8:17`.
fn folder_of_number(kernel: &dyn Kernel, device: &str) -> Found<String> {
    if device.is_empty() {
        return Err("a device without a number".to_owned());
    }
    let path = format!("/sys/dev/block/{device}");
    said(&path, kernel.resolve(&path))
}

/// The disks below a device's sysfs folder: a partition's own disk, and those a mapped device is
/// made of, at any depth. The mapped device is in the answer too.
fn disks_below(kernel: &dyn Kernel, folder: String) -> Found<BTreeSet<String>> {
    let mut disks = BTreeSet::new();
    let mut open = vec![folder];
    while let Some(mut folder) = open.pop() {
        if said(&folder, kernel.names(&folder))?
            .iter()
            .any(|name| name == "partition")
        {
            folder = match folder.rsplit_once('/') {
                Some((disk, _)) => disk.to_owned(),
                None => return Err(format!("{folder} has no disk")),
            };
        }
        if !disks.insert(last(&folder).to_owned()) {
            continue;
        }
        let slaves = format!("{folder}/slaves");
        for slave in names_if_any(kernel, &slaves)? {
            let slave = format!("{slaves}/{slave}");
            open.push(said(&slave, kernel.resolve(&slave))?);
        }
    }
    Ok(disks)
}

/// Every device of the btrfs that `folder`'s device is one of: a mount names one of them only.
fn btrfs_folders(kernel: &dyn Kernel, folder: &str) -> Found<Vec<String>> {
    const ALL: &str = "/sys/fs/btrfs";
    for id in said(ALL, kernel.names(ALL))? {
        // `features` is no file system.
        let devices = names_if_any(kernel, &format!("{ALL}/{id}/devices"))?;
        if devices.iter().any(|d| d == last(folder)) {
            return devices
                .iter()
                .map(|d| folder_of_node(kernel, &format!("/dev/{}", d.replace('!', "/"))))
                .collect();
        }
    }
    Err(format!("no btrfs has the device {folder}"))
}

/// The disks under a mount; none for one without a device (tmpfs, the overlay on `/`).
fn disks_of_mount(kernel: &dyn Kernel, mount: &Mount) -> Found<BTreeSet<String>> {
    if !mount.device.starts_with("0:") {
        return disks_below(kernel, folder_of_number(kernel, &mount.device)?);
    }
    // What libfuse calls the source of a file system without one: no disk.
    if !mount.source.starts_with("/dev/") || mount.source == "/dev/fuse" {
        return Ok(BTreeSet::new());
    }
    let folder = folder_of_node(kernel, &mount.source)?;
    let folders = if mount.fstype == "btrfs" {
        btrfs_folders(kernel, &folder)?
    } else {
        vec![folder]
    };
    let mut disks = BTreeSet::new();
    for folder in folders {
        disks.append(&mut disks_below(kernel, folder)?);
    }
    Ok(disks)
}

/// The mount a path is on: the deepest one, the last of those on one point.
fn mount_of<'a>(mounts: &'a [Mount], path: &str) -> Option<&'a Mount> {
    mounts
        .iter()
        .filter(|m| Path::new(path).starts_with(&m.point))
        .max_by_key(|m| m.point.components().count())
}

fn system_disks(kernel: &dyn Kernel) -> Found<BTreeSet<String>> {
    let mounts = parse_mountinfo(said(mountinfo::SELF, kernel.read(mountinfo::SELF))?);
    let mut disks = BTreeSet::new();
    for mount in mounts.iter().filter(|m| !m.point.starts_with(MEDIA)) {
        disks.append(&mut disks_of_mount(kernel, mount)?);
    }
    for path in SYSTEM {
        let on = mount_of(&mounts, path).ok_or_else(|| format!("{path} is on no mount"))?;
        if disks_of_mount(kernel, on)?.is_empty() {
            return Err(format!("{path} is on no disk"));
        }
    }
    const SWAPS: &str = "/proc/swaps";
    let swaps = match kernel.read(SWAPS) {
        // A kernel without swap.
        Err(err) if err.kind() == io::ErrorKind::NotFound => Vec::new(),
        swaps => said(SWAPS, swaps)?,
    };
    for line in String::from_utf8_lossy(&swaps).lines().skip(1) {
        let mut fields = line.split_whitespace();
        // A swap file is on a mount, which counts already.
        if let (Some(node), Some("partition")) = (fields.next(), fields.next()) {
            disks.append(&mut disks_below(kernel, folder_of_node(kernel, node)?)?);
        }
    }
    Ok(disks)
}

impl SystemDisks {
    pub fn read(kernel: &dyn Kernel) -> Self {
        SystemDisks(system_disks(kernel))
    }

    /// Why the disks are not known.
    pub fn trouble(&self) -> Option<&str> {
        self.0.as_ref().err().map(String::as_str)
    }

    /// Whether the system is on the disk of the device `8:17`.
    pub fn holds(&self, kernel: &dyn Kernel, device: &str) -> SystemUse {
        let Ok(system) = &self.0 else {
            return SystemUse::Unknown;
        };
        let disks = folder_of_number(kernel, device).and_then(|f| disks_below(kernel, f));
        match disks {
            Ok(disks) if disks.is_disjoint(system) => SystemUse::No,
            Ok(_) => SystemUse::Yes,
            Err(_) => SystemUse::Unknown,
        }
    }
}

/// The kernel's number of this attachment of the disk `8:16`: another one each time a disk comes.
pub fn diskseq(kernel: &dyn Kernel, device: &str) -> Option<u64> {
    let path = format!("{}/diskseq", folder_of_number(kernel, device).ok()?);
    let number = kernel.read(&path).ok()?;
    std::str::from_utf8(&number).ok()?.trim().parse().ok()
}

/// Whether a device made of others (LUKS, LVM, RAID) stands on the disk `8:16` or on a partition of it;
/// `None` when that cannot be read.
pub fn held(kernel: &dyn Kernel, device: &str) -> Option<bool> {
    let disk = folder_of_number(kernel, device).ok()?;
    let mut folders = vec![disk.clone()];
    for name in kernel.names(&disk).ok()? {
        let part = format!("{disk}/{name}");
        // Only a partition's folder has that file; most names here are files themselves.
        if name.starts_with(last(&disk)) && kernel.read(&format!("{part}/partition")).is_ok() {
            folders.push(part);
        }
    }
    let mut held = false;
    for folder in folders {
        held |= !kernel.names(&format!("{folder}/holders")).ok()?.is_empty();
    }
    Some(held)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    /// A made-up machine: files, and links from one path to another. A folder is there when a path
    /// goes through it.
    #[derive(Default, Clone)]
    struct Table {
        files: BTreeMap<String, String>,
        links: BTreeMap<String, String>,
    }

    fn not_found(path: &str) -> io::Error {
        io::Error::new(io::ErrorKind::NotFound, path.to_owned())
    }

    impl Kernel for Table {
        fn read(&self, path: &str) -> io::Result<Vec<u8>> {
            let path = self.resolve(path)?;
            let file = self.files.get(&path).ok_or_else(|| not_found(&path))?;
            Ok(file.clone().into_bytes())
        }

        fn names(&self, path: &str) -> io::Result<Vec<String>> {
            let folder = format!("{}/", self.resolve(path)?);
            let names: BTreeSet<String> = self
                .files
                .keys()
                .chain(self.links.keys())
                .filter_map(|p| p.strip_prefix(&folder)?.split('/').next())
                .filter(|name| !name.is_empty())
                .map(str::to_owned)
                .collect();
            Ok(names.into_iter().collect())
        }

        fn resolve(&self, path: &str) -> io::Result<String> {
            let mut path = path.to_owned();
            while let Some((link, to)) = self
                .links
                .iter()
                .find(|(link, _)| path == **link || path.starts_with(&format!("{link}/")))
            {
                path = format!("{to}{}", &path[link.len()..]);
            }
            let folder = format!("{path}/");
            let there = self.files.contains_key(&path)
                || self.files.keys().any(|p| p.starts_with(&folder))
                || self.links.keys().any(|p| p.starts_with(&folder));
            there
                .then_some(path.clone())
                .ok_or_else(|| not_found(&path))
        }
    }

    impl Table {
        fn file(&mut self, path: &str, text: &str) {
            self.files.insert(path.to_owned(), text.to_owned());
        }

        fn link(&mut self, path: &str, to: &str) {
            self.links.insert(path.to_owned(), to.to_owned());
        }

        fn device(&mut self, name: &str, number: &str, folder: &str) {
            self.file(&format!("{folder}/dev"), number);
            self.link(&format!("{BLOCK}/{name}"), folder);
            self.link(&format!("/sys/dev/block/{number}"), folder);
        }

        /// The disk `name`, `major:0`, with `parts` partitions, `major:1` and on.
        fn disk(&mut self, name: &str, major: u32, parts: u32) {
            let folder = format!("/sys/devices/pci/block/{name}");
            self.device(name, &format!("{major}:0"), &folder);
            self.file(&format!("{folder}/slaves/"), "");
            self.file(&format!("{folder}/holders/"), "");
            self.file(&format!("{folder}/diskseq"), "7\n");
            for n in 1..=parts {
                let part = format!("{folder}/{name}{n}");
                self.device(&format!("{name}{n}"), &format!("{major}:{n}"), &part);
                self.file(&format!("{part}/partition"), &n.to_string());
                self.file(&format!("{part}/holders/"), "");
            }
        }

        /// The mapped device `dm-<n>`, `253:<n>`, called `name`, on top of `of`.
        fn mapped(&mut self, n: u32, name: &str, of: &[&str]) {
            let folder = format!("/sys/devices/virtual/block/dm-{n}");
            self.device(&format!("dm-{n}"), &format!("253:{n}"), &folder);
            self.file(&format!("{folder}/dm/name"), &format!("{name}\n"));
            for below in of {
                let below_folder = self.resolve(&format!("{BLOCK}/{below}")).expect("a device");
                self.link(&format!("{folder}/slaves/{below}"), &below_folder);
                self.link(&format!("{below_folder}/holders/dm-{n}"), &folder);
            }
        }

        fn mounts(&mut self, lines: &[(&str, &str, &str, &str)]) {
            let table: String = lines
                .iter()
                .map(|(dev, point, fs, source)| {
                    format!("9 1 {dev} / {point} rw,relatime shared:1 - {fs} {source} rw\n")
                })
                .collect();
            self.file(mountinfo::SELF, &table);
        }
    }

    /// The console as it is (the Dell of 2026-12-27), its disk `8:x`, and a stick `9:x`.
    fn console() -> Table {
        let mut t = Table::default();
        t.disk("sda", 8, 3);
        t.disk("sdb", 9, 1);
        let zram = "/sys/devices/virtual/block/zram0";
        t.device("zram0", "251:0", zram);
        t.mounts(&[
            ("0:39", "/", "overlay", "composefs"),
            ("8:3", "/etc", "xfs", "/dev/sda3"),
            ("8:3", "/sysroot", "xfs", "/dev/sda3"),
            ("0:9", "/dev", "devtmpfs", "devtmpfs"),
            ("0:60", "/run/user/972/doc", "fuse.portal", "/dev/fuse"),
            ("8:3", "/var", "xfs", "/dev/sda3"),
            ("8:2", "/boot", "xfs", "/dev/sda2"),
            ("8:1", "/boot/efi", "vfat", "/dev/sda1"),
            (
                "9:1",
                "/run/media/ruya-shell/4BC3-B32D",
                "vfat",
                "/dev/sdb1",
            ),
        ]);
        let head = "Filename\t\t\t\tType\t\tSize\t\tUsed\t\tPriority\n";
        t.file(
            "/proc/swaps",
            &format!("{head}/dev/zram0                              partition\t3910140\t0\t100\n"),
        );
        t
    }

    fn uses(t: &Table, device: &str) -> SystemUse {
        SystemDisks::read(t).holds(t, device)
    }

    #[test]
    fn the_console_stands_on_its_own_disk_and_not_on_the_stick() {
        let t = console();
        assert_eq!(SystemDisks::read(&t).trouble(), None);
        for device in ["8:0", "8:1", "8:3"] {
            assert_eq!(uses(&t, device), SystemUse::Yes, "{device}");
        }
        assert_eq!(uses(&t, "9:0"), SystemUse::No);
        assert_eq!(uses(&t, "9:1"), SystemUse::No);
        assert_eq!(uses(&t, ""), SystemUse::Unknown);
        assert_eq!(uses(&t, "77:1"), SystemUse::Unknown);
    }

    /// Started from an encrypted disk on USB: `/sysroot` is a mapped device on its third partition.
    #[test]
    fn a_mapped_system_leads_to_the_disk_below_it() {
        let mut t = console();
        t.mapped(0, "luks-root", &["sdb1"]);
        t.mounts(&[
            ("253:0", "/sysroot", "xfs", "/dev/mapper/luks-root"),
            ("253:0", "/var", "xfs", "/dev/mapper/luks-root"),
        ]);
        assert_eq!(uses(&t, "9:0"), SystemUse::Yes);
        assert_eq!(uses(&t, "8:0"), SystemUse::No);
    }

    /// A btrfs mount has no device number and names one of its devices only.
    #[test]
    fn a_btrfs_system_is_on_every_device_it_has() {
        let mut t = console();
        t.disk("sdc", 10, 1);
        t.mounts(&[
            ("0:50", "/sysroot", "btrfs", "/dev/sda3"),
            ("0:50", "/var", "btrfs", "/dev/sda3"),
        ]);
        t.file("/sys/fs/btrfs/features/x", "");
        t.file("/sys/fs/btrfs/1-2/devices/sda3", "");
        t.file("/sys/fs/btrfs/1-2/devices/sdb1", "");
        assert_eq!(uses(&t, "8:0"), SystemUse::Yes);
        assert_eq!(uses(&t, "9:0"), SystemUse::Yes);
        assert_eq!(uses(&t, "10:0"), SystemUse::No);
    }

    #[test]
    fn a_disk_has_a_number_for_each_attachment_and_says_who_stands_on_it() {
        let mut t = console();
        assert_eq!(diskseq(&t, "9:0"), Some(7));
        assert_eq!(diskseq(&t, "77:0"), None);
        assert_eq!(held(&t, "9:0"), Some(false));
        assert_eq!(held(&t, "77:0"), None);
        t.mapped(0, "luks-games", &["sdb1"]);
        assert_eq!(held(&t, "9:0"), Some(true), "on its partition");
        t.mapped(1, "whole", &["sda"]);
        assert_eq!(held(&t, "8:0"), Some(true), "on the disk itself");
    }

    #[test]
    fn a_disk_with_swap_or_mounted_by_somebody_else_is_the_systems() {
        let mut t = console();
        t.file("/proc/swaps", "Filename Type\n/dev/sdb1 partition 1 0 -2\n");
        assert_eq!(uses(&t, "9:0"), SystemUse::Yes);
        let mut t = console();
        t.mounts(&[
            ("8:3", "/sysroot", "xfs", "/dev/sda3"),
            ("8:3", "/var", "xfs", "/dev/sda3"),
            ("9:1", "/mnt/data", "vfat", "/dev/sdb1"),
        ]);
        assert_eq!(uses(&t, "9:0"), SystemUse::Yes);
    }

    #[test]
    fn nothing_is_known_when_a_part_of_the_system_cannot_be_followed() {
        let system = [
            ("8:3", "/sysroot", "xfs", "/dev/sda3"),
            ("8:3", "/var", "xfs", "/dev/sda3"),
        ];
        let with = |lines: &[(&str, &str, &str, &str)]| {
            let mut t = console();
            t.mounts(lines);
            t
        };
        let mut cases = vec![
            (
                "no /var, / is an overlay",
                with(&[("0:39", "/", "overlay", "composefs"), system[0]]),
            ),
            ("no /sysroot", with(&[system[1]])),
            (
                "a device sysfs lacks",
                with(&[system[0], system[1], ("77:1", "/x", "xfs", "/dev/q")]),
            ),
            (
                "a mapped name nobody has",
                with(&[system[0], ("0:5", "/var", "zfs", "/dev/mapper/q")]),
            ),
            (
                "a btrfs sysfs lacks",
                with(&[system[0], ("0:5", "/var", "btrfs", "/dev/sda3")]),
            ),
            ("no mount table", with(&[])),
        ];
        let mut swap = console();
        swap.file("/proc/swaps", "Filename Type\n/dev/gone partition 1 0 -2\n");
        cases.push(("a swap sysfs lacks", swap));
        for (what, t) in cases {
            assert!(SystemDisks::read(&t).trouble().is_some(), "{what}");
            assert_eq!(uses(&t, "9:0"), SystemUse::Unknown, "{what}");
        }
        // The control: the same two lines alone are enough.
        assert_eq!(uses(&with(&system), "9:0"), SystemUse::No);
    }
}
